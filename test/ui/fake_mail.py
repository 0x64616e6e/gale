#!/usr/bin/env python3
"""A minimal fake IMAP and SMTP server with a self-signed certificate.

Used by run.py to test adding and editing accounts that don't use the
Gmail API. Has a few messages that can be fetched and flagged, but not
moved. Any login works, as long as the password is "secret". Both services support TLS, STARTTLS and neither.

Prints the IMAP, SMTP and autoconfig (HTTP) port numbers. The latter
serves an autoconfig file for any domain starting with "auto".
"""
import base64, email.message, email.utils, pathlib, re, select, socketserver
import ssl, subprocess, sys, tempfile, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PASSWORD = "secret"
AUTOCONFIG = """<clientConfig version="1.1"><emailProvider id="%s">
<incomingServer type="pop3"><hostname>localhost</hostname></incomingServer>
<incomingServer type="imap"><hostname>localhost</hostname><port>%d</port>
<socketType>SSL</socketType></incomingServer>
<outgoingServer type="smtp"><hostname>localhost</hostname><port>%d</port>
<socketType>STARTTLS</socketType></outgoingServer>
</emailProvider></clientConfig>"""


def new_tls_context():
    with tempfile.TemporaryDirectory() as d:
        d = pathlib.Path(d)
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                        "-keyout", d / "key", "-out", d / "cert", "-days", "2",
                        "-subj", "/CN=localhost",
                        "-addext", "subjectAltName=DNS:localhost"],
                       check=True, stderr=subprocess.DEVNULL)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(d / "cert", d / "key")
        return context


class Handler(socketserver.BaseRequestHandler):
    def handle(self):
        try:
            # Clients using TLS from the start speak first
            if select.select([self.request], [], [], 0.2)[0]:
                self.start_tls()
            else:
                self.open()
            self.serve()
        except (OSError, ValueError):
            pass

    def open(self):
        self.lines = self.request.makefile("rb")

    def start_tls(self):
        self.request = self.server.tls.wrap_socket(self.request, server_side=True)
        self.open()

    def send(self, *lines):
        self.request.sendall("".join(l + "\r\n" for l in lines).encode())

    def receive(self):
        line = self.lines.readline()
        if not line:
            raise ValueError("closed")
        return line.decode().rstrip("\r\n")


def message(days, sender, subject, body, flags=(), attach=None):
    when = time.time() - days * 86400
    m = email.message.EmailMessage()
    m["From"], m["To"], m["Subject"] = sender, "Robin <robin@imap.example>", subject
    m["Date"] = email.utils.formatdate(when)
    m["Message-ID"] = email.utils.make_msgid(domain="imap.example")
    m.set_content(body)
    if attach:
        m.add_attachment(b"data", maintype="application", subtype="pdf", filename=attach)
    return {"raw": m.as_bytes(policy=m.policy.clone(linesep="\r\n")),
            "when": when, "flags": set(flags)}


FOLDERS = {
    "INBOX": ("", [
        message(400, "Yuki Sato <yuki@example.net>", "Minutes of last year", "Old notes."),
        message(20, "Ines Costa <ines@example.net>", "Plan 2026",
                "The numbers are attached.", ["\\Seen"], "plan-2026.pdf"),
        message(3, "Yuki Sato <yuki@example.net>", "Lunch on Friday?", "At noon?",
                ["\\Seen", "\\Flagged"]),
        message(0.1, "Ines Costa <ines@example.net>", "Re: Plan 2026", "Looks good.")]),
    "Sent": ("\\Sent", []), "Drafts": ("\\Drafts", []), "Trash": ("\\Trash", []),
    "Junk": ("\\Junk", [
        message(1, "Prize Draw <win@spam.example>", "Plan your win", "Click here.")]),
    "Archive": ("\\Archive", []),
    "Projects": ("", []),
    "Projects/Big move": ("", [
        message(8, "Noor Haddad <noor@example.net>", "Boxes", "We need more boxes.",
                ["\\Seen"])])}


def envelope(head):
    """Returns the ENVELOPE for a message's header."""
    parsed = email.message_from_bytes(head)

    def quoted(text):
        return '"%s"' % text.replace("\\", "\\\\").replace('"', '\\"') if text else "NIL"

    def addresses(name):
        found = email.utils.getaddresses(parsed.get_all(name, []))
        return "(%s)" % "".join(
            "(%s NIL %s %s)" % (quoted(n), *map(quoted, a.split("@")))
            for n, a in found) if found else "NIL"

    sender = addresses("From")
    return "(%s)" % " ".join((
        quoted(parsed["Date"]), quoted(parsed["Subject"]), sender, sender, sender,
        addresses("To"), addresses("Cc"), addresses("Bcc"),
        quoted(parsed["In-Reply-To"]), quoted(parsed["Message-ID"])))


def fetch(number, m, items):
    """Returns a FETCH response for a message."""
    head, _, text = m["raw"].partition(b"\r\n\r\n")
    head += b"\r\n\r\n"
    parts = []
    for item in re.findall(r"[A-Z0-9.]+(?:\[[^\]]*\])?(?:<[\d.]+>)?", items.upper()):
        if item in ("UID", "FLAGS", "INTERNALDATE", "RFC822.SIZE", "ENVELOPE"):
            parts.append(("%s %s" % (item, {
                "UID": number, "FLAGS": "(%s)" % " ".join(m["flags"]),
                "INTERNALDATE": '"%s"' % time.strftime(
                    "%d-%b-%Y %H:%M:%S +0000", time.gmtime(m["when"])),
                "RFC822.SIZE": len(m["raw"]), "ENVELOPE": envelope(head)}[item])).encode())
        elif item in ("RFC822.HEADER", "RFC822.TEXT"):
            data = head if item == "RFC822.HEADER" else text
            parts.append(b"%s {%d}\r\n%s" % (item.encode(), len(data), data))
        elif item.startswith("BODY"):
            section = item[item.index("[") + 1:item.index("]")]
            data = {"HEADER": head, "TEXT": text, "1": text, "1.MIME": b"\r\n",
                    "": m["raw"]}.get(section, b"")
            if section.startswith("HEADER.FIELDS"):
                names = section[section.index("(") + 1:].rstrip(")").split()
                data = b"".join(
                    line + b"\r\n" for line in re.split(rb"\r\n(?![ \t])", head)
                    if line.partition(b":")[0].decode().upper() in names) + b"\r\n"
            partial = re.search(r"<(\d+)\.(\d+)>", item)
            name = "BODY[%s]" % section
            if partial:
                start, count = int(partial[1]), int(partial[2])
                data, name = data[start:start + count], name + "<%d>" % start
            parts.append(b"%s {%d}\r\n%s" % (name.encode(), len(data), data))
    return b"* %d FETCH (%s)\r\n" % (number, b" ".join(parts))


def plain_password(text):
    return base64.b64decode(text).split(b"\0")[-1].decode()


class Imap(Handler):
    def serve(self):
        self.send("* OK fake IMAP server")
        selected = []
        while True:
            tag, _, rest = self.receive().partition(" ")
            command, _, args = rest.partition(" ")
            command = command.upper()
            ok = "OK done"
            if command == "CAPABILITY":
                self.send("* CAPABILITY IMAP4rev1 STARTTLS AUTH=PLAIN NAMESPACE IDLE UIDPLUS")
            elif command == "STARTTLS":
                self.send(tag + " OK go")
                self.start_tls()
                continue
            elif command in ("LOGIN", "AUTHENTICATE"):
                if command == "LOGIN":
                    password = re.findall(r'"([^"]*)"|(\S+)', args)[-1]
                    password = password[0] or password[1]
                else:
                    parts = args.split(" ")
                    if len(parts) < 2:
                        self.send("+ ")
                        parts.append(self.receive())
                    password = plain_password(parts[1])
                if password != PASSWORD:
                    ok = "NO [AUTHENTICATIONFAILED] wrong password"
            elif command == "NAMESPACE":
                self.send('* NAMESPACE (("" "/")) NIL NIL')
            elif command in ("LIST", "LSUB"):
                if args.rstrip().endswith('""'):
                    self.send('* LIST (\\Noselect) "/" ""')
                else:
                    pattern = re.escape(re.findall(r'"[^"]*"|\S+', args)[-1].strip('"'))
                    pattern = pattern.replace("%", "[^/]*").replace("\\*", ".*")
                    self.send(*('* LIST (%s) "/" "%s"' % (f[0], name)
                                for name, f in FOLDERS.items()
                                if re.fullmatch(pattern, name)))
            elif command == "STATUS":
                name = args.partition(" (")[0].strip('"')
                count = len(FOLDERS[name][1])
                self.send('* STATUS "%s" (MESSAGES %d RECENT 0 UNSEEN %d UIDNEXT %d UIDVALIDITY 1)'
                          % (name, count, sum("\\Seen" not in m["flags"]
                                              for m in FOLDERS[name][1]), count + 1))
            elif command in ("SELECT", "EXAMINE"):
                selected = FOLDERS[args.strip().strip('"')][1]
                self.send("* %d EXISTS" % len(selected), "* 0 RECENT",
                          "* FLAGS (\\Seen \\Flagged)",
                          "* OK [PERMANENTFLAGS (\\Seen \\Flagged \\*)] ok",
                          "* OK [UIDVALIDITY 1] ok", "* OK [UIDNEXT %d] ok" % (len(selected) + 1))
                ok = "OK [READ-WRITE] done"
            elif command in ("FETCH", "UID"):
                # Sequence numbers and UIDs are the same
                if command == "UID":
                    command, _, args = args.partition(" ")
                numbers, _, items = args.partition(" ")
                if command.upper() in ("FETCH", "STORE"):
                    for part in numbers.split(","):
                        ends = [int(n.replace("*", str(len(selected)))) for n in part.split(":")]
                        for number in range(min(ends), min(max(ends), len(selected)) + 1):
                            m = selected[number - 1]
                            if command.upper() == "FETCH":
                                self.request.sendall(fetch(number, m, "UID " + items))
                                continue
                            flags = set(re.findall(r"\\\w+", items))
                            m["flags"] = (m["flags"] - flags if items.startswith("-")
                                          else m["flags"] | flags)
                            self.request.sendall(fetch(number, m, "UID FLAGS"))
                elif command.upper() == "SEARCH":
                    self.send("* SEARCH " + " ".join(
                        str(i + 1) for i in range(len(selected))))
            elif command == "IDLE":
                self.send("+ idling")
                self.receive()
            elif command == "LOGOUT":
                self.send("* BYE", tag + " OK bye")
                return
            self.send(tag + " " + ok)


class Smtp(Handler):
    def serve(self):
        self.send("220 fake SMTP server")
        while True:
            command, _, args = self.receive().partition(" ")
            command = command.upper()
            if command == "EHLO":
                self.send("250-localhost", "250-STARTTLS", "250 AUTH PLAIN")
            elif command == "STARTTLS":
                self.send("220 go")
                self.start_tls()
            elif command == "AUTH":
                parts = args.split(" ")
                if len(parts) < 2:
                    self.send("334 ")
                    parts.append(self.receive())
                self.send("235 ok" if plain_password(parts[1]) == PASSWORD
                          else "535 wrong password")
            elif command == "QUIT":
                self.send("221 bye")
                return
            else:
                self.send("250 ok")


class Server(socketserver.ThreadingTCPServer):
    daemon_threads = True

    def __init__(self, handler, tls):
        super().__init__(("127.0.0.1", 0), handler)
        self.tls = tls
        self.port = self.server_address[1]
        threading.Thread(target=self.serve_forever, daemon=True).start()


def main():
    tls = new_tls_context()
    imap, smtp = Server(Imap, tls), Server(Smtp, tls)

    class Autoconfig(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            domain = self.path.rpartition("/")[2]
            found = domain.startswith("auto")
            self.send_response(200 if found else 404)
            self.end_headers()
            if found:
                self.wfile.write((AUTOCONFIG % (domain, imap.port, smtp.port)).encode())

    web = ThreadingHTTPServer(("127.0.0.1", 0), Autoconfig)
    print(imap.port, smtp.port, web.server_port, flush=True)
    web.serve_forever()


if __name__ == "__main__":
    main()
