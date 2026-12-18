#!/usr/bin/env python3
# Copyright 2026 Gale contributors
# SPDX-License-Identifier: LGPL-2.1-or-later
"""A small in-memory fake of the Gmail REST API and Google's OAuth pages.

Used by run.py to run the app against realistic mail without a network
connection or a real account. Never point it at real data.

Besides the Gmail API it serves:
  GET  /_test/requests   every API request so far, as JSON
  GET  /_test/state      all accounts' messages and labels, as JSON
  POST /_test/deliver    adds a message: {"account", "from", "subject",
                         "body", "labels": [...], "headers": {...}}
                         or {"account", "raw", "labels": [...]} for a whole
                         RFC 822 message. "{url}" in the HTML or raw text is
                         replaced by this server's URL.
  POST /_test/modify     changes labels as if done elsewhere: {"account",
                         "subject", "add": [...], "remove": [...]}
  POST /_test/churn      makes a number of changes to the newest mail of an
                         account at once, of which about half are new
                         messages: {"account", "count"}
  POST /_test/fail       answers all later requests with an HTTP status,
                         until it is reset: {"status": 401 or null}, if
                         "account" is also given just those for that one
  GET  /_test/raw/LABEL  the RFC 822 source of all messages with a label,
                         e.g. SENT, as JSON
  GET  /_test/image/NAME a PNG image, for remote images in messages
  GET  /_test/images     the names of all images requested so far, as JSON
  GET  /_test/unsubscribe  the port of the unsubscribe server, and every
                         request it got so far, as JSON

The unsubscribe server uses HTTPS with a self-signed certificate. Its paths
starting with /redirect answer with a 307 to the URL in the query, /see-other
with a 303, /fail with a 500 and /slow after 60 seconds.
"""
import base64, email.message, email.policy, email.utils, itertools, json, random, re
import ssl, struct, subprocess, sys, tempfile, threading, time, urllib.parse, zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOCK = threading.RLock()
REQUESTS = []
IMAGES = []
ACCOUNTS = {}
CODES = {}
UNSUBSCRIBES = []
UNSUBSCRIBE_PORT = {"port": None}
FAIL = {"status": None, "account": None}

SYSTEM = ["INBOX", "SENT", "DRAFT", "SPAM", "TRASH", "STARRED", "IMPORTANT",
          "UNREAD", "CHAT", "CATEGORY_PERSONAL", "CATEGORY_SOCIAL",
          "CATEGORY_PROMOTIONS", "CATEGORY_UPDATES", "CATEGORY_FORUMS"]


def b64(data):
    return base64.urlsafe_b64encode(data).decode().rstrip("=")


def unb64(text):
    return base64.urlsafe_b64decode(text + "=" * (-len(text) % 4))


class Account:
    def __init__(self, address, name):
        self.address, self.name = address, name
        self.history_id = 1000
        self.history = []
        self.messages = {}
        self.drafts = {}
        self.ids = itertools.count(1)
        self.labels = {i: {"id": i, "name": i, "type": "system"} for i in SYSTEM}
        self.filters = []
        self.vacation = {"enableAutoReply": False}
        self.send_as = [{
            "sendAsEmail": address, "displayName": name, "isPrimary": True,
            "isDefault": True, "verificationStatus": "accepted",
            "signature": "<div>%s<br><i>Sent from the fake server</i></div>" % name,
        }]

    def add_label(self, name, bg=None, fg=None, **extra):
        id = "Label_%d" % (len(self.labels) + 1)
        self.labels[id] = {"id": id, "name": name, "type": "user",
                           "labelListVisibility": "labelShow",
                           "messageListVisibility": "show", **extra}
        if bg:
            self.labels[id]["color"] = {"backgroundColor": bg, "textColor": fg}
        return self.labels[id]

    def bump(self, kind, message, **extra):
        self.history_id += 1
        message["historyId"] = str(self.history_id)
        item = {"message": {"id": message["id"], "threadId": message["threadId"],
                            "labelIds": list(message["labelIds"])}, **extra}
        self.history.append({"id": str(self.history_id),
                             "messages": [item["message"]], kind: [item]})

    def add(self, raw, labels, thread=None, when=None, msgid=None):
        n = next(self.ids)
        id = "%016x" % (0x18C0000000000000 + n)
        parsed = None
        if msgid is None:
            parsed = email.message_from_bytes(raw, policy=email.policy.default)
            msgid = (parsed.get("Message-ID") or "").strip()
        if thread is None and parsed is not None:
            refs = (parsed.get("References", "") + " " +
                    parsed.get("In-Reply-To", "")).split()
            for m in self.messages.values():
                if m["_msgid"] in refs:
                    thread = m["threadId"]
        self.messages[id] = {
            "id": id, "threadId": thread or id, "labelIds": list(labels),
            "internalDate": str(int((when or time.time()) * 1000)),
            "sizeEstimate": len(raw), "snippet": "", "_raw": raw,
            "_msgid": msgid,
        }
        self.bump("messagesAdded", self.messages[id])
        return self.messages[id]

    def modify(self, id, add, remove):
        m = self.messages[id]
        added = [l for l in add if l not in m["labelIds"]]
        removed = [l for l in remove if l in m["labelIds"]]
        m["labelIds"] = [l for l in m["labelIds"] if l not in removed] + added
        if added:
            self.bump("labelsAdded", m, labelIds=added)
        if removed:
            self.bump("labelsRemoved", m, labelIds=removed)
        return m

    def delete(self, id):
        m = self.messages.pop(id)
        self.bump("messagesDeleted", m)

    def view(self, m, fmt):
        out = {k: v for k, v in m.items() if not k.startswith("_")}
        if fmt == "raw":
            out["raw"] = b64(m["_raw"])
        elif fmt in ("metadata", "full"):
            parsed = email.message_from_bytes(m["_raw"], policy=email.policy.default)
            out["payload"] = {"headers": [
                {"name": k, "value": str(v)} for k, v in parsed.items()]}
        return out

    def search(self, query):
        labels = query.get("labelIds", [])
        trash = query.get("includeSpamTrash", ["false"])[0] == "true"
        q = query.get("q", [""])[0]
        found = []
        for m in sorted(self.messages.values(),
                        key=lambda m: -int(m["internalDate"])):
            if any(l not in m["labelIds"] for l in labels):
                continue
            if not trash and {"SPAM", "TRASH"} & set(m["labelIds"]):
                continue
            if self.evaluate(m, q):
                found.append(m)
        return found

    def evaluate(self, m, q):
        """Evaluates a query with the subset of Gmail's syntax the app uses."""
        tokens = re.findall(r'-?[({]|[)}]|(?:[^\s"(){}]|"[^"]*")+', q)

        def group(is_any):
            units, is_or = [], False
            while tokens and tokens[0] not in ")}":
                token = tokens.pop(0)
                if token == "OR":
                    is_or = True
                    continue
                if token[-1] in "({":
                    result = group(token[-1] == "{") != token.startswith("-")
                else:
                    result = self.matches(m, token)
                if is_or and units:
                    units[-1] = units[-1] or result
                else:
                    units.append(result)
                is_or = False
            if tokens:
                tokens.pop(0)
            return any(units) if is_any else all(units)

        return group(False)

    def matches(self, m, term):
        if term.startswith("-"):
            return not self.matches(m, term[1:])
        op, _, value = term.partition(":")
        value = value.strip('"').lower()
        parsed = email.message_from_bytes(m["_raw"], policy=email.policy.default)
        when = int(m["internalDate"]) / 1000
        def stamp(v):
            if v.isdigit() and len(v) > 8:
                return int(v)
            return time.mktime(time.strptime(v.replace("-", "/"), "%Y/%m/%d"))
        if op in ("after", "newer"):
            return when >= stamp(value)
        if op in ("before", "older"):
            return when < stamp(value)
        if op in ("from", "to", "cc", "subject"):
            return value in str(parsed.get(op, "")).lower()
        if op == "filename":
            return any(value in (a.get_filename() or "").lower()
                       for a in parsed.iter_attachments())
        if op in ("larger", "smaller"):
            return (len(m["_raw"]) > int(value)) == (op == "larger")
        if op == "has" and value == "attachment":
            return any(True for _ in parsed.iter_attachments())
        if op == "is":
            return {"unread": "UNREAD" in m["labelIds"],
                    "read": "UNREAD" not in m["labelIds"],
                    "starred": "STARRED" in m["labelIds"],
                    "important": "IMPORTANT" in m["labelIds"]}.get(value, False)
        if op in ("in", "label", "category"):
            names = [self.labels[l]["name"].lower().replace("category_", "")
                     for l in m["labelIds"]]
            return value == "anywhere" or value in names
        return term.strip('"').lower() in m["_raw"].decode(errors="replace").lower()


def message(sender, to, subject, body, html=None, headers=None, attach=(), when=None):
    m = email.message.EmailMessage()
    m["From"], m["To"], m["Subject"] = sender, to, subject
    m["Date"] = email.utils.formatdate(when or time.time(), localtime=True)
    m["Message-ID"] = email.utils.make_msgid(domain="example.com")
    for k, v in (headers or {}).items():
        m[k] = v
    m.set_content(body)
    if html:
        m.add_alternative(html, subtype="html")
    for name, mime, data in attach:
        main, sub = mime.split("/")
        m.add_attachment(data, maintype=main, subtype=sub, filename=name)
    return m.as_bytes()


def png(width=240, height=80, rgb=(0x2e, 0xc2, 0x7e)):
    def chunk(kind, data):
        return (struct.pack(">I", len(data)) + kind + data +
                struct.pack(">I", zlib.crc32(kind + data)))
    return (b"\x89PNG\r\n\x1a\n" +
            chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)) +
            chunk(b"IDAT", zlib.compress((b"\0" + bytes(rgb) * width) * height)) +
            chunk(b"IEND", b""))


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def reply(self, obj=None, status=200):
        data = b"" if obj is None else json.dumps(obj).encode()
        self.send_response(status if data or status != 200 else 204)
        self.send_header("Content-Type", "application/json")
        if data:
            self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def error(self, status, message):
        self.reply({"error": {"code": status, "message": message}}, status)

    def do_GET(self):
        self.handle_any("GET")

    def do_POST(self):
        self.handle_any("POST")

    def do_PUT(self):
        self.handle_any("PUT")

    def do_PATCH(self):
        self.handle_any("PATCH")

    def do_DELETE(self):
        self.handle_any("DELETE")

    def handle_any(self, method):
        url = urllib.parse.urlsplit(self.path)
        query = urllib.parse.parse_qs(url.query)
        data = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        with LOCK:
            try:
                self.route(method, url.path, query, data)
            except KeyError as err:
                self.error(404, "Not found: %s" % err)

    def route(self, method, path, query, data):
        if path == "/auth":
            code = "code-%d" % len(CODES)
            CODES[code] = query.get("login_hint", [next(iter(ACCOUNTS))])[0]
            self.send_response(302)
            self.send_header("Location", query["redirect_uri"][0] + "?" +
                             urllib.parse.urlencode(
                                 {"code": code, "state": query["state"][0]}))
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if path == "/token":
            form = urllib.parse.parse_qs(data.decode())
            refreshed = form.get("refresh_token", [""])[0].partition(":")[2]
            if FAIL["status"] and FAIL["account"] in (None, refreshed):
                return self.reply({"error": "invalid_grant"}, 400)
            if form["grant_type"][0] == "authorization_code":
                address = CODES[form["code"][0]]
            else:
                address = form["refresh_token"][0].partition(":")[2]
            claims = b64(json.dumps({"email": address}).encode())
            return self.reply({
                "access_token": "access:" + address, "expires_in": 3600,
                "refresh_token": "refresh:" + address, "token_type": "Bearer",
                "scope": "https://mail.google.com/ openid email "
                         "https://www.googleapis.com/auth/gmail.settings.basic",
                "id_token": "e30.%s.x" % claims})
        if path == "/_test/requests":
            return self.reply(REQUESTS)
        if path.startswith("/_test/image/"):
            IMAGES.append(path.rpartition("/")[2])
            data = png()
            self.send_response(200)
            self.send_header("Content-Type", "image/png")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        if path == "/_test/images":
            return self.reply(IMAGES)
        if path == "/_test/unsubscribe":
            return self.reply(dict(UNSUBSCRIBE_PORT, requests=UNSUBSCRIBES))
        if path.startswith("/_test/raw/"):
            label = path.rpartition("/")[2]
            return self.reply([m["_raw"].decode(errors="replace")
                               for a in ACCOUNTS.values()
                               for m in a.messages.values()
                               if label in m["labelIds"]])
        if path == "/_test/state":
            return self.reply({a.address: {
                "labels": list(a.labels.values()), "filters": a.filters,
                "vacation": a.vacation,
                "messages": [dict(a.view(m, "minimal"), subject=str(
                    email.message_from_bytes(
                        m["_raw"], policy=email.policy.default)["Subject"]))
                    for m in a.messages.values()]} for a in ACCOUNTS.values()})
        if path == "/_test/fail":
            FAIL.update({"account": None, **json.loads(data)})
            return self.reply(FAIL)
        if path == "/_test/deliver":
            url = "http://127.0.0.1:%d/" % self.server.server_address[1]
            body = {k: v.replace("{url}", url) if k in ("html", "raw") else v
                    for k, v in json.loads(data).items()}
            a = ACCOUNTS[body["account"]]
            m = a.add(body["raw"].encode() if "raw" in body else
                      message(body["from"], a.address, body["subject"],
                              body.get("body", ""), body.get("html"),
                              body.get("headers")),
                      body.get("labels", ["INBOX", "UNREAD", "CATEGORY_PERSONAL"]))
            return self.reply(a.view(m, "minimal"))
        if path == "/_test/modify":
            body = json.loads(data)
            a = ACCOUNTS[body["account"]]
            for m in list(a.messages.values()):
                parsed = email.message_from_bytes(m["_raw"], policy=email.policy.default)
                if parsed["Subject"] == body["subject"]:
                    a.modify(m["id"], body.get("add", []), body.get("remove", []))
            return self.reply({})

        if path == "/_test/churn":
            body = json.loads(data)
            churn(ACCOUNTS[body["account"]], body["count"])
            return self.reply({})

        token = self.headers.get("Authorization", "").removeprefix("Bearer ")
        if FAIL["status"] and FAIL["account"] in (None, token.partition(":")[2]):
            return self.error(FAIL["status"], "Failing as requested")
        if not token.startswith("access:"):
            return self.error(401, "Invalid credentials")
        a = ACCOUNTS[token.partition(":")[2]]
        upload = path.startswith("/upload/")
        path = path.removeprefix("/upload").removeprefix("/gmail/v1/users/me/")
        body = {}
        if data and not upload:
            body = json.loads(data)
        REQUESTS.append({"account": a.address, "method": method, "path": path,
                         "query": query, "body": body if not upload else None})
        self.api(a, method, path.split("/"), query, body, data if upload else None)

    def api(self, a, method, parts, query, body, upload):
        fmt = query.get("format", ["full"])[0]
        match (method, parts):
            case ("GET", ["profile"]):
                self.reply({"emailAddress": a.address,
                            "historyId": str(a.history_id)})
            case ("GET", ["labels"]):
                self.reply({"labels": list(a.labels.values())})
            case ("POST", ["labels"]):
                if body["name"] in [l["name"] for l in a.labels.values()]:
                    return self.error(409, "Label name exists or conflicts")
                self.reply(a.add_label(**{k: v for k, v in body.items()
                                          if k not in ("id", "type")}))
            case ("GET", ["labels", id]):
                found = [m for m in a.messages.values() if id in m["labelIds"]]
                unread = [m for m in found if "UNREAD" in m["labelIds"]]
                self.reply(dict(
                    a.labels[id], messagesTotal=len(found),
                    messagesUnread=len(unread),
                    threadsTotal=len({m["threadId"] for m in found}),
                    threadsUnread=len({m["threadId"] for m in unread})))
            case ("PATCH" | "PUT", ["labels", id]):
                a.labels[id].update(body)
                a.labels[id] = {k: v for k, v in a.labels[id].items() if v is not None}
                self.reply(a.labels[id])
            case ("DELETE", ["labels", id]):
                del a.labels[id]
                self.reply()
            case ("GET", ["messages"]):
                found = a.search(query)
                start = int(query.get("pageToken", ["0"])[0])
                size = int(query.get("maxResults", ["100"])[0])
                out = {"resultSizeEstimate": len(found)}
                if found[start:start + size]:
                    out["messages"] = [
                        {"id": m["id"], "threadId": m["threadId"]}
                        for m in found[start:start + size]]
                if found[start + size:]:
                    out["nextPageToken"] = str(start + size)
                self.reply(out)
            case ("POST", ["messages", "batchModify"]):
                for id in body["ids"]:
                    if id in a.messages:
                        a.modify(id, body.get("addLabelIds", []),
                                 body.get("removeLabelIds", []))
                self.reply()
            case ("POST", ["messages", "batchDelete"]):
                for id in body["ids"]:
                    a.messages.pop(id, None) and None
                self.reply()
            case ("POST", ["messages", "send"]):
                raw = upload or unb64(body["raw"])
                sent = a.add(raw, ["SENT"])
                recipients = email.message_from_bytes(
                    raw, policy=email.policy.default)["To"]
                for address in recipients.addresses if recipients else ():
                    other = ACCOUNTS.get(address.addr_spec)
                    if other is not None and other is not a:
                        other.add(raw, ["INBOX", "UNREAD", "CATEGORY_PERSONAL"])
                self.reply(a.view(sent, "minimal"))
            case ("GET", ["messages", id]):
                self.reply(a.view(a.messages[id], fmt))
            case ("DELETE", ["messages", id]):
                a.delete(id)
                self.reply()
            case ("POST", ["messages", id, "modify"]):
                self.reply(a.view(a.modify(id, body.get("addLabelIds", []),
                                           body.get("removeLabelIds", [])), "minimal"))
            case ("POST", ["messages", id, "trash"]):
                self.reply(a.view(a.modify(id, ["TRASH"], ["INBOX"]), "minimal"))
            case ("POST", ["messages", id, "untrash"]):
                self.reply(a.view(a.modify(id, [], ["TRASH"]), "minimal"))
            case ("GET", ["history"]):
                start = int(query["startHistoryId"][0])
                out = {"historyId": str(a.history_id)}
                new = [h for h in a.history if int(h["id"]) > start]
                if new:
                    out["history"] = new
                self.reply(out)
            case ("GET", ["drafts"]):
                out = {}
                if a.drafts:
                    out["drafts"] = [{"id": d, "message": {"id": m}}
                                     for d, m in a.drafts.items()]
                self.reply(out)
            case ("POST", ["drafts"]):
                m = a.add(upload or unb64(body["message"]["raw"]), ["DRAFT"])
                id = "r%s" % m["id"]
                a.drafts[id] = m["id"]
                self.reply({"id": id, "message": a.view(m, "minimal")})
            case ("DELETE", ["drafts", id]):
                a.delete(a.drafts.pop(id))
                self.reply()
            case ("GET", ["settings", "sendAs"]):
                url = "http://127.0.0.1:%d/" % self.server.server_address[1]
                self.reply({"sendAs": [
                    dict(s, signature=s["signature"].replace("{url}", url))
                    for s in a.send_as]})
            case ("GET", ["settings", "vacation"]):
                self.reply(a.vacation)
            case ("PUT", ["settings", "vacation"]):
                a.vacation = body
                self.reply(body)
            case ("GET", ["settings", "filters"]):
                self.reply({"filter": a.filters} if a.filters else {})
            case ("POST", ["settings", "filters"]):
                a.filters.append(dict(body, id="filter-%d" % len(a.filters)))
                self.reply(a.filters[-1])
            case ("DELETE", ["settings", "filters", id]):
                a.filters[:] = [f for f in a.filters if f["id"] != id]
                self.reply()
            case _:
                self.error(501, "Not faked: %s %s" % (method, "/".join(parts)))


class UnsubscribeHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def handle_any(self):
        data = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        UNSUBSCRIBES.append({"method": self.command, "path": self.path,
                             "headers": self.headers.items(),
                             "body": data.decode(errors="replace")})
        path, _, query = self.path.partition("?")
        status = 200
        if path.startswith("/redirect"):
            status = 307
        elif path.startswith("/see-other"):
            status = 303
        elif path.startswith("/fail"):
            status = 500
        elif path.startswith("/slow"):
            time.sleep(60)
        self.send_response(status)
        if status in (303, 307):
            self.send_header("Location", urllib.parse.unquote(query))
        self.send_header("Set-Cookie", "tracking=1; Secure")
        self.send_header("Content-Length", "0")
        self.end_headers()

    do_GET = do_POST = do_HEAD = handle_any


def serve_unsubscribe():
    server = ThreadingHTTPServer(("127.0.0.1", 0), UnsubscribeHandler)
    server.daemon_threads = True
    with tempfile.TemporaryDirectory() as d:
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                        "-subj", "/CN=shop.example", "-days", "2",
                        "-keyout", d + "/key.pem", "-out", d + "/cert.pem"],
                       check=True, stderr=subprocess.DEVNULL)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(d + "/cert.pem", d + "/key.pem")
    server.socket = context.wrap_socket(server.socket, server_side=True)
    UNSUBSCRIBE_PORT["port"] = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()


def signed(domain, **headers):
    """Returns headers as if mail from a domain had a valid DKIM signature."""
    return {"Authentication-Results": "mx.google.com; dkim=pass header.i=@%s header.s=s1 "
                                      "header.b=AbCdEfGh; spf=pass smtp.mailfrom=x@%s" % (domain, domain),
            "DKIM-Signature": "v=1; a=rsa-sha256; d=%s; s=s1; h=from:to:subject:list-unsubscribe:"
                              "list-unsubscribe-post; bh=Zm9v; b=AbCdEfGhIjKl" % domain,
            **{k.replace("_", "-"): v for k, v in headers.items()}}


def populate(more_mail=False):
    now = time.time()
    hour, day = 3600, 86400
    work = ACCOUNTS["robin@example.com"] = Account("robin@example.com", "Robin Example")
    home = ACCOUNTS["robin.home@example.org"] = Account("robin.home@example.org", "Robin E.")

    project = work.add_label("Projects", "#4a86e8", "#ffffff")["id"]
    launch = work.add_label("Projects/Launch", "#16a766", "#ffffff")["id"]
    travel = work.add_label("Travel", "#fad165", "#594c05")["id"]
    receipts = work.add_label("Receipts", "#f691b3", "#711a36")["id"]
    waiting = work.add_label("Waiting for a reply from somebody")["id"]
    # Hard to read in these colours, and the same as the light background
    urgent = work.add_label("Urgent", "#ffad46", "#ffffff")["id"]
    paper = work.add_label("Paper", "#ffffff", "#c2c2c2")["id"]
    work.add_label("Old stuff", labelListVisibility="labelHide")
    work.send_as.append({
        "sendAsEmail": "hello@example.com", "displayName": "Example Support",
        "isPrimary": False, "isDefault": False, "verificationStatus": "accepted",
        # Includes what must not end up in the composer
        "signature": "<script>document.body.append('script ran')</script>"
                     "<table><tr><td><img src='{url}_test/image/signature' alt='Logo' "
                     "onerror='document.body.append(1)'></td>"
                     "<td><b style='color:#b03060'>The support team</b><br>"
                     "<a href='https://support.example/'>support.example</a></td></tr></table>"})
    work.send_as.append({
        "sendAsEmail": "billing@example.com", "displayName": "Billing",
        "isPrimary": False, "isDefault": False, "verificationStatus": "accepted",
        "signature": "Bills &amp; Receipts"})
    work.send_as.append({
        "sendAsEmail": "pending@example.com", "displayName": "Not verified",
        "isPrimary": False, "isDefault": False, "verificationStatus": "pending",
        "signature": ""})

    def put(a, ago, sender, subject, body, labels, to=None, **kw):
        when = now - ago
        return a.add(message(sender, to or "%s <%s>" % (a.name, a.address),
                             subject, body, when=when, **kw), labels, when=when)

    P, S, M, U, F = ("CATEGORY_PERSONAL", "CATEGORY_SOCIAL", "CATEGORY_PROMOTIONS",
                     "CATEGORY_UPDATES", "CATEGORY_FORUMS")
    root = put(work, 5 * hour, "Ada Moreau <ada@example.net>", "Launch checklist for Thursday",
               "Hi Robin,\n\nHere is the checklist. Could you look at the last two items?\n\n"
               "- Release notes\n- Screenshots\n- Flathub submission\n\nThanks,\nAda",
               ["INBOX", P, "IMPORTANT", project, launch],
               attach=[("checklist.pdf", "application/pdf", b"%PDF-1.4 fake"),
                       ("plan.txt", "text/plain", b"Plan\n")])
    mine = put(work, 4 * hour, "Robin Example <robin@example.com>", "Re: Launch checklist for Thursday",
               "Looks good, I'll take the screenshots.\n\nRobin\n\n> Here is the checklist.",
               ["SENT"], to="Ada Moreau <ada@example.net>",
               headers={"In-Reply-To": root["_msgid"], "References": root["_msgid"]})
    put(work, 20 * 60, "Ada Moreau <ada@example.net>", "Re: Launch checklist for Thursday",
        "Great, thank you! I have moved the Flathub item to Friday.\n\nAda",
        ["INBOX", "UNREAD", P, "IMPORTANT", project, launch],
        headers={"In-Reply-To": mine["_msgid"],
                 "References": root["_msgid"] + " " + mine["_msgid"]})
    start = time.strftime("%Y%m%dT150000Z", time.gmtime(now + 2 * day))
    end = time.strftime("%Y%m%dT153000Z", time.gmtime(now + 2 * day))
    ics = ("BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//fake//EN\r\nMETHOD:REQUEST\r\n"
           "BEGIN:VEVENT\r\nUID:sync-1@example.com\r\nDTSTAMP:%s\r\nDTSTART:%s\r\nDTEND:%s\r\n"
           "SUMMARY:Design sync\r\nLOCATION:Room 4\r\nSEQUENCE:0\r\n"
           "ORGANIZER;CN=Kofi Mensah:mailto:kofi@example.net\r\n"
           "ATTENDEE;CN=Robin Example;PARTSTAT=NEEDS-ACTION;RSVP=TRUE:mailto:robin@example.com\r\n"
           "END:VEVENT\r\nEND:VCALENDAR\r\n" % (start, start, end)).encode()
    put(work, 1 * hour, "Kofi Mensah <kofi@example.net>", "Invitation: Design sync",
        "Kofi has invited you to Design sync.",
        ["INBOX", "UNREAD", P, waiting, urgent, paper, travel, project],
        attach=[("invite.ics", "text/calendar", ics)])
    put(work, 2 * day, "Sky Rail <tickets@rail.example>", "Your tickets to Lyon",
        "Coach 12, seats 41 and 42.\nDeparts 08:14.", ["INBOX", U, travel, receipts, "STARRED"])
    html = ("<html><body style='background:#f4f4f4'><table width='100%'><tr><td align='center'>"
            "<h1 style='color:#b03060'>Autumn sale</h1><p>30% off all kettles until Sunday.</p>"
            "<p><img src='https://shop.example/banner.png' width='400' height='120'></p>"
            "<p><a href='https://shop.example/sale'>Shop now</a></p></td></tr></table></body></html>")
    put(work, 3 * hour, "Kettle & Co <news@shop.example>", "30% off all kettles this week",
        "30% off all kettles until Sunday.", ["INBOX", "UNREAD", M], html=html,
        headers=signed("shop.example",
                       List_Unsubscribe="<https://news.shop.example/unsubscribe?u=1>, <mailto:leave@shop.example?subject=unsubscribe>",
                       List_Unsubscribe_Post="List-Unsubscribe=One-Click",
                       List_Id="Kettle news <news.shop.example>"))
    put(work, 26 * hour, "Cinema Club <hello@cinema.example>", "This month's programme",
        "Twelve films, two previews and a quiz.", ["INBOX", M],
        headers={"List-Unsubscribe": "<mailto:leave@cinema.example?subject=unsubscribe>"})
    put(work, 6 * hour, "Photo Circle <notify@photos.example>", "Mei commented on your photo",
        "Mei: \"Lovely light!\"", ["INBOX", "UNREAD", S])
    put(work, 7 * hour, "Build Bot <ci@example.net>", "[gale] Build 482 passed",
        "All 7 suites passed in 4m 12s.", ["INBOX", U])
    put(work, 9 * hour, "Desktop List <list@lists.example>", "[desktop] Adaptive dialogs",
        "Has anybody tried this with a narrow window?", ["INBOX", "UNREAD", F],
        headers={"List-Id": "Desktop <desktop.lists.example>",
                 "List-Unsubscribe": "<mailto:desktop-leave@lists.example>"})
    put(work, 8 * hour, "Wen Zhao <wen@example.net>", "Cannot find my invoice",
        "Hello,\n\nWhere can I download it?\n\nWen", ["INBOX", P],
        to="Example Support <hello@example.com>")
    people = ["Noor Haddad", "Lucia Ferri", "Tom\u00e1\u0161 Dvo\u0159\u00e1k", "Yuki Sato", "Ines Costa",
              "Samuel Okafor", "Greta Lind", "Pavel Novak"]
    subjects = ["Lunch next week?", "Draft budget for review", "Notes from today's call",
                "Question about the API", "Photos from the offsite",
                "A rather long subject line that certainly will not fit in a narrow conversation list column",
                "Contract renewal", "Re-scheduling our one-to-one"]
    for i in range(48):
        who = people[i % len(people)]
        put(work, (i + 1) * 0.8 * day + hour,
            "%s <%s@example.net>" % (who, who.split()[0].lower().encode("ascii", "ignore").decode()),
            subjects[i % len(subjects)] + ("" if i < 8 else " (%d)" % (i // 8 + 1)),
            "Hello Robin,\n\nThis is message number %d. It has a couple of sentences, so "
            "the preview has something to show.\n\nBest,\n%s" % (i + 1, who),
            ["INBOX", P] + (["UNREAD"] if i % 5 == 0 else []) +
            ([receipts] if i % 7 == 0 else []) + (["STARRED"] if i % 11 == 3 else []))
    # More than one page (50 conversations) of some categories. This takes
    # a while to sync, so only do it if asked to.
    for label, count, every, senders, titles in (
            (M, 110, 0.4, ["Kettle & Co <news@shop.example>",
                           "Cinema Club <hello@cinema.example>",
                           "Garden Supplies <offers@garden.example>"],
             ["Weekend offers", "New this week", "Last chance to save", "Members' evening"]),
            (U, 60, 0.7, ["Build Bot <ci@example.net>",
                          "Parcel Service <tracking@parcels.example>",
                          "City Power <billing@power.example>"],
             ["Build report", "Your parcel is on its way", "Your monthly statement"]),
            (S, 25, 1.6, ["Photo Circle <notify@photos.example>",
                          "Book Friends <hello@books.example>"],
             ["New photos for you", "Somebody liked your review"]),
            (F, 25, 1.7, ["Desktop List <list@lists.example>"],
             ["[desktop] Weekly summary", "[desktop] Request for comments"])):
        for i in range(count if more_mail else 0):
            put(work, (2.2 + i * every) * day, senders[i % len(senders)],
                "%s (%d)" % (titles[i % len(titles)], i + 1),
                "This is automatic message number %d." % (i + 1),
                ["INBOX", label] + (["UNREAD"] if i % 9 == 0 else []))
    # A conversation in two categories
    order = put(work, 50 * hour, "Parcel Service <tracking@parcels.example>",
                "Question about your parcel", "We couldn't find your address.",
                ["INBOX", U])
    put(work, 49 * hour, "Yuki Sato <yuki@example.net>", "Re: Question about your parcel",
        "I have told them where to find us.\n\nYuki", ["INBOX", P],
        headers={"In-Reply-To": order["_msgid"], "References": order["_msgid"]})
    put(work, 3 * day, "Prince of Somewhere <prince@spam.example>", "You have won",
        "Please send your details.", ["SPAM", "UNREAD"])
    put(work, 4 * day, "Old News <old@example.net>", "Last year's calendar",
        "No longer needed.", ["TRASH"])

    family = home.add_label("Family", "#ffad47", "#7a2e0b")["id"]
    put(home, 2 * hour, "Mum <mum@example.org>", "Sunday lunch", "Are you coming on Sunday?",
        ["INBOX", "UNREAD", P, family])
    put(home, 30 * hour, "City Library <loans@library.example>", "Two books are due soon",
        "Please return them by Friday.", ["INBOX", U],
        headers={"List-Unsubscribe": "<https://library.example/mail?id=7>"})
    # A page of these goes back much further than one of the other account
    for i in range(80 if more_mail else 0):
        put(home, (2.5 + i * 1.3) * day, "Aunt Vera <vera@example.org>",
            "Postcard (%d)" % (i + 1), "This is postcard number %d." % (i + 1),
            ["INBOX", P])


WORDS = ("agenda answer archive autumn balance battery blanket bridge budget button camera "
         "candle carpet ceiling chapter coffee column compass concert copper cotton courier "
         "cushion deadline delivery desk diagram draft drawer engine estimate evening fabric "
         "feather ferry filter folder forecast garden glass granite hammer handle harbour "
         "invoice island kitchen ladder lantern launch letter library lighthouse machine margin "
         "market meadow meeting mirror mountain notebook number orchard outline package paper "
         "parcel pattern pencil picture pillow planet platform pocket printer project quarter "
         "railway recipe record repair report river saddle sample schedule season signal sketch "
         "station storage summary surface table teapot ticket timber tunnel umbrella update "
         "valley velvet version village violin weather wheel window winter workshop").split()


def scribble(rng, count):
    return " ".join(rng.choices(WORDS, k=count)).capitalize()


def add_generated(a, rng, when, labels, subject, sender, refs=()):
    """Adds a message without the cost of really composing one."""
    msgid = "<generated-%d@example.com>" % rng.getrandbits(48)
    text = "\n\n".join(scribble(rng, rng.choice((8, 20, 40, 90))) + "."
                       for _ in range(rng.randint(1, 5)))
    recipient = "%s <%s>" % (a.name, a.address)
    headers = ["From: " + sender, "To: " + recipient, "Subject: " + subject,
               "Date: " + email.utils.formatdate(when), "Message-ID: " + msgid,
               "MIME-Version: 1.0"]
    if refs:
        headers += ["In-Reply-To: " + refs[-1], "References: " + "\n ".join(refs[-10:])]
    if rng.random() < 0.4:
        headers.append('Content-Type: multipart/alternative; boundary="=b"')
        content = ("--=b\nContent-Type: text/plain; charset=utf-8\n\n%s\n--=b\n"
                   "Content-Type: text/html; charset=utf-8\n\n<html><body><div>%s</div>"
                   "</body></html>\n--=b--\n" % (text, text.replace("\n\n", "</div><div>")))
    else:
        headers.append("Content-Type: text/plain; charset=utf-8")
        content = text + "\n"
    return a.add(("\n".join(headers) + "\n\n" + content).encode(), labels,
                 thread=a.by_msgid[refs[0]]["threadId"] if refs else None,
                 when=when, msgid=msgid)


def populate_large():
    """Adds about 10,000 messages to one account and 3,500 to the other.

    It is always the same mail, and spread over four years. About half
    of it is in conversations, some of them long.
    """
    rng = random.Random(1)
    now = time.time()
    first = ["Noor", "Lucia", "Yuki", "Ines", "Samuel", "Greta", "Pavel", "Wen", "Ada", "Kofi"]
    last = ["Haddad", "Ferri", "Sato", "Costa", "Okafor", "Lind", "Novak", "Zhao", "Moreau",
            "Mensah", "Berg", "Silva"]
    people = ["%s %s <%s.%s@example.net>" % (f, l, f.lower(), l.lower())
              for f in first for l in last]
    lists = ["%s %s <news-%d@%s.example>" % (a.capitalize(), b, i, a) for i, (a, b) in
             enumerate(itertools.product(WORDS[:40], ("News", "Weekly")))]
    for address, total, label_count in (("robin@example.com", 10000, 45),
                                        ("robin.home@example.org", 3500, 15)):
        a = ACCOUNTS[address]
        colours = [("#4a86e8", "#ffffff"), ("#16a766", "#ffffff"), ("#fad165", "#594c05"),
                   ("#f691b3", "#711a36"), (None, None)]
        labels = [a.add_label("Area %d/%s" % (i // 5 + 1, WORDS[i * 2].capitalize())
                              if i % 3 else WORDS[i * 2].capitalize(), *colours[i % 5])["id"]
                  for i in range(label_count)]
        a.by_msgid = {m["_msgid"]: m for m in a.messages.values()}
        conversations = []
        while len(a.messages) + sum(map(len, conversations)) < total:
            size = rng.choices((1, 2, 4, 8, 40), (70, 14, 10, 5, 0.3))[0]
            start = now - rng.random() ** 1.5 * 4 * 365 * 86400 - 600
            times = [start]
            for _ in range(size - 1):
                times.append(min(now - 60, times[-1] + rng.expovariate(1 / 20000)))
            conversations.append(times)
        for times in conversations:
            is_list = len(times) == 1 and rng.random() < 0.7
            category = (rng.choice(("SOCIAL", "PROMOTIONS", "PROMOTIONS", "UPDATES", "UPDATES",
                                    "FORUMS")) if is_list else "PERSONAL")
            common = ["CATEGORY_" + category]
            if rng.random() < 0.45:
                common.append("INBOX")
            if rng.random() < 0.5:
                common += rng.sample(labels, rng.choice((1, 1, 1, 2, 3)))
            subject = scribble(rng, rng.randint(2, 9))
            who = rng.sample(lists if is_list else people, 1 if is_list else 4)
            refs = []
            for n, when in enumerate(times):
                is_mine = n % 3 == 1
                own = ["SENT"] if is_mine else list(common)
                if not is_mine and rng.random() < 0.12:
                    own.append("UNREAD")
                if rng.random() < 0.02:
                    own.append("STARRED")
                m = add_generated(a, rng, when, own, "Re: " + subject if n else subject,
                                  "%s <%s>" % (a.name, a.address) if is_mine
                                  else who[n % len(who)], refs)
                a.by_msgid[m["_msgid"]] = m
                refs.append(m["_msgid"])


def churn(a, count):
    """Makes changes of all kinds to the newest mail of an account."""
    rng = random.Random(a.history_id)
    a.by_msgid = {m["_msgid"]: m for m in a.messages.values()}
    inbox = sorted((m for m in a.messages.values() if "INBOX" in m["labelIds"]),
                   key=lambda m: -int(m["internalDate"]))[:count]
    user_labels = [id for id, l in a.labels.items() if l["type"] == "user"]
    for i in range(count):
        kind = i % 10
        if kind < 4:
            add_generated(a, rng, time.time(), ["INBOX", "UNREAD", "CATEGORY_PERSONAL"],
                          scribble(rng, 5), "Noor Haddad <noor.haddad@example.net>")
        elif kind < 5:
            add_generated(a, rng, time.time(), ["INBOX", "UNREAD", "CATEGORY_PERSONAL"],
                          "Re: " + scribble(rng, 5), "Wen Zhao <wen.zhao@example.net>",
                          [inbox[i]["_msgid"]])
        elif kind < 7:
            is_unread = "UNREAD" in inbox[i]["labelIds"]
            a.modify(inbox[i]["id"], [] if is_unread else ["UNREAD"],
                     ["UNREAD"] if is_unread else [])
        elif kind < 9:
            a.modify(inbox[i]["id"], [rng.choice(user_labels)], [])
        else:
            a.modify(inbox[i]["id"], [], ["INBOX"])


if __name__ == "__main__":
    args = sys.argv[1:]
    populate("--more-mail" in args)
    if "--large" in args:
        populate_large()
    serve_unsubscribe()
    ports = [int(a) for a in args if a.isdigit()]
    server = ThreadingHTTPServer(("127.0.0.1", ports[0] if ports else 0), Handler)
    print(server.server_address[1], flush=True)
    server.serve_forever()
