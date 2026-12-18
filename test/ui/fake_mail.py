#!/usr/bin/env python3
# Copyright 2026 Gale contributors
# SPDX-License-Identifier: LGPL-2.1-or-later
"""A minimal fake IMAP and SMTP server with a self-signed certificate.

Used by run.py to test adding and editing accounts that don't use the
Gmail API. Its inbox has two messages, the other folders are empty; only
reading, copying, moving and flagging work. Any login works, as long as the
password is "secret". Both services support TLS, STARTTLS and neither.

Prints the IMAP, SMTP and autoconfig (HTTP) port numbers. The latter
serves an autoconfig file for any domain starting with "auto".
"""
import base64, pathlib, re, select, socketserver, ssl, subprocess, sys
import tempfile, threading, time
from email import message_from_string
from email.utils import formatdate, parseaddr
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


def plain_password(text):
    return base64.b64decode(text).split(b"\0")[-1].decode()


FOLDERS = {"INBOX": "", "Sent": "\\Sent", "Drafts": "\\Drafts",
           "Trash": "\\Trash", "Junk": "\\Junk", "Archive": "\\Archive"}


class Mailbox:
    """The messages of a folder: UID to [flags, message]."""

    def __init__(self, *texts):
        self.messages = {}
        self.next_uid = 1
        for text in texts:
            self.add(set(), text)

    def add(self, flags, text):
        self.messages[self.next_uid] = [set(flags), text]
        self.next_uid += 1


def new_mailboxes():
    now = time.time()
    return {name: Mailbox(*([
        "From: %s\r\nTo: robin@imap.example\r\nSubject: %s\r\nDate: %s\r\n"
        "Message-ID: <imap-%d@example.net>\r\nMIME-Version: 1.0\r\n"
        "Content-Type: text/plain; charset=utf-8\r\n\r\n%s\r\n"
        % (sender, subject, formatdate(now - age), age, body)
        for sender, subject, age, body in (
            ("Garden Club <garden@example.net>", "Seed swap on Saturday", 90000,
             "Bring the seeds you can spare."),
            ("Ines Laurent <ines@example.net>", "Your library card", 1800,
             "The new card is ready at the desk."))
    ] if name == "INBOX" else [])) for name in FOLDERS}


def in_set(number, text, last):
    for part in text.split(","):
        ends = [last if n == "*" else int(n) for n in part.split(":")]
        if min(ends) <= number <= max(ends):
            return True
    return False


class Imap(Handler):
    mailbox = None

    def fetch(self, seq, uid, items):
        flags, text = self.mailbox.messages[uid]
        head, _, body = text.partition("\r\n\r\n")
        out = ["UID %d" % uid]
        for item, section, start, length in re.findall(
                r"([\w.]+)(?:\[([^\]]*)\])?(?:<(\d+)\.(\d+)>)?", items):
            item = item.upper()
            if item == "FLAGS":
                out.append("FLAGS (%s)" % " ".join(sorted(flags)))
            elif item == "ENVELOPE":
                fields = message_from_string(head)
                quote = lambda text: '"%s"' % text if text else "NIL"
                people = lambda name: "((%s NIL %s %s))" % tuple(map(quote, (
                    lambda name, address: (name, *address.split("@"))
                )(*parseaddr(fields[name])))) if fields[name] else "NIL"
                sender = people("From")
                out.append("ENVELOPE (%s %s %s %s %s %s NIL NIL NIL %s)" % (
                    quote(fields["Date"]), quote(fields["Subject"]), sender,
                    sender, sender, people("To"), quote(fields["Message-ID"])))
            elif item == "INTERNALDATE":
                date = re.search(r"Date: \w+, (\d+) (\w+) (\d+) (\S+)", head)
                out.append('INTERNALDATE "%02d-%s-%s %s +0000"'
                           % (int(date[1]), date[2], date[3], date[4]))
            elif item == "RFC822.SIZE":
                out.append("RFC822.SIZE %d" % len(text))
            elif item in ("RFC822.HEADER", "RFC822.TEXT"):
                data = head + "\r\n\r\n" if item == "RFC822.HEADER" else body
                out.append("%s {%d}\r\n%s" % (item, len(data), data))
            elif item.startswith("BODY") and section:
                if section.upper().startswith("HEADER.FIELDS"):
                    names = section.upper().partition("(")[2].strip(")").split()
                    data = "".join(l + "\r\n" for l in head.split("\r\n")
                                   if l.partition(":")[0].upper() in names) + "\r\n"
                else:
                    data = {"HEADER": head + "\r\n\r\n", "TEXT": body, "1": body,
                            "1.MIME": "Content-Type: text/plain; charset=utf-8\r\n\r\n",
                            }.get(section.upper(), text)
                if start:
                    data = data[int(start):int(start) + int(length)]
                    start = "<%s>" % start
                out.append("BODY[%s]%s {%d}\r\n%s" % (section, start, len(data), data))
        self.send("* %d FETCH (%s)" % (seq, " ".join(out)))

    def on_messages(self, command, args):
        """Handles a command for a set of messages, usually by UID."""
        by_uid = command == "UID"
        if by_uid:
            command, _, args = args.partition(" ")
            command = command.upper()
        messages = self.mailbox.messages
        if command == "SEARCH":
            self.send("* SEARCH " + " ".join(map(str, messages)))
            return "OK done"
        numbers, _, args = args.partition(" ")
        last = max(messages, default=0) if by_uid else len(messages)
        removed = []
        copied = []
        for seq, uid in enumerate(list(messages), 1):
            if not in_set(uid if by_uid else seq, numbers, last):
                continue
            if command == "FETCH":
                self.fetch(seq, uid, args)
            elif command == "STORE":
                # Flags are not case-sensitive
                change = {"\\" + f[1:].capitalize() if f[0] == "\\" else f for f in
                          re.findall(r"\\?\w+", args.partition(" ")[2])}
                flags = messages[uid][0]
                flags.difference_update(change) if args[0] == "-" else flags.update(change)
                self.fetch(seq, uid, "FLAGS")
            elif command in ("COPY", "MOVE"):
                target = self.server.mailboxes[args.strip('"')]
                copied.append((uid, target.next_uid))
                target.add(*messages[uid])
            if command == "MOVE" or (command == "EXPUNGE" and "\\Deleted" in messages[uid][0]):
                removed.append((seq, uid))
        for seq, uid in reversed(removed):
            del messages[uid]
            self.send("* %d EXPUNGE" % seq)
        if copied:
            # Moving can't be undone without this
            return "OK [COPYUID 1 %s %s] done" % tuple(
                ",".join(map(str, uids)) for uids in zip(*copied))
        return "OK done"

    def serve(self):
        self.send("* OK fake IMAP server")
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
                    # None of the folders has children
                    parent, _, pattern = args.rstrip().rpartition(" ")
                    pattern = (parent.strip('"') + pattern.strip('"'))
                    self.send(*('* LIST (%s) "/" %s' % (flags, name)
                                for name, flags in FOLDERS.items()
                                if pattern in ("*", "%", name)))
            elif command == "STATUS":
                name = args.partition(" (")[0]
                mailbox = self.server.mailboxes[name.strip('"')]
                unseen = sum("\\Seen" not in m[0] for m in mailbox.messages.values())
                self.send("* STATUS %s (MESSAGES %d RECENT 0 UNSEEN %d UIDNEXT %d UIDVALIDITY 1)"
                          % (name, len(mailbox.messages), unseen, mailbox.next_uid))
            elif command in ("SELECT", "EXAMINE"):
                self.mailbox = self.server.mailboxes[args.strip('"')]
                self.send("* %d EXISTS" % len(self.mailbox.messages), "* 0 RECENT",
                          "* FLAGS (\\Seen \\Flagged \\Deleted)",
                          "* OK [PERMANENTFLAGS (\\Seen \\Flagged \\Deleted \\*)] ok",
                          "* OK [UIDVALIDITY 1] ok",
                          "* OK [UIDNEXT %d] ok" % self.mailbox.next_uid)
                ok = "OK [READ-WRITE] done"
            elif command in ("UID", "FETCH", "STORE", "SEARCH"):
                ok = self.on_messages(command, args)
            elif command == "IDLE":
                self.send("+ idling")
                count = len(self.mailbox.messages) if self.mailbox else 0
                while not select.select([self.request], [], [], 0.3)[0]:
                    if self.mailbox and len(self.mailbox.messages) > count:
                        count = len(self.mailbox.messages)
                        self.send("* %d EXISTS" % count)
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
    imap.mailboxes = new_mailboxes()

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
