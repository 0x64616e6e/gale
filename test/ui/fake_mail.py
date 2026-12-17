#!/usr/bin/env python3
"""A minimal fake IMAP and SMTP server with a self-signed certificate.

Used by run.py to test adding and editing accounts that don't use the
Gmail API. Its mailbox is always empty. Any login works, as long as the
password is "secret". Both services support TLS, STARTTLS and neither.

Prints the IMAP, SMTP and autoconfig (HTTP) port numbers. The latter
serves an autoconfig file for any domain starting with "auto".
"""
import base64, pathlib, re, select, socketserver, ssl, subprocess, sys
import tempfile, threading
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


class Imap(Handler):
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
                    self.send(*('* LIST (%s) "/" %s' % f for f in (
                        ("", "INBOX"), ("\\Sent", "Sent"), ("\\Drafts", "Drafts"),
                        ("\\Trash", "Trash"), ("\\Junk", "Junk"), ("\\Archive", "Archive"))))
            elif command == "STATUS":
                self.send("* STATUS %s (MESSAGES 0 RECENT 0 UNSEEN 0 UIDNEXT 1 UIDVALIDITY 1)"
                          % args.partition(" (")[0])
            elif command in ("SELECT", "EXAMINE"):
                self.send("* 0 EXISTS", "* 0 RECENT", "* FLAGS (\\Seen \\Flagged)",
                          "* OK [PERMANENTFLAGS (\\Seen \\Flagged \\*)] ok",
                          "* OK [UIDVALIDITY 1] ok", "* OK [UIDNEXT 1] ok")
                ok = "OK [READ-WRITE] done"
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
