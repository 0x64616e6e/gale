#!/usr/bin/env python3
# Copyright 2026 Gale contributors
# SPDX-License-Identifier: LGPL-2.1-or-later
"""Runs the app against fake_gmail.py on a private display and takes screenshots.

Everything is isolated: HOME and all XDG directories are temporary, the
D-Bus session has no activatable services (so no GNOME Online Accounts
except with --goa, keyring or calendars) and the display is a private Xvfb. Many copies
can run at the same time.

  run.py [options] STEP...

Steps run in order once the main window is up:
  size:WxH           resize the main window
  wait:SECONDS       sleep
  key:KEYS           xdotool key, e.g. key:ctrl+comma
  type:TEXT          type text
  click:X,Y          left click in window coordinates (also rclick:, dclick:)
  move:X,Y           move the pointer
  drag:X1,Y1,X2,Y2   drag with the left button
  scroll:X,Y,N       scroll N notches down at a point (negative: up)
  shot:NAME          save OUT/NAME.png of the whole display
  deliver:JSON       deliver a new message (see fake_gmail.py)
  requests:REGEX     print API requests whose "METHOD path" match
  action:NAME        activate an application action over D-Bus, e.g. action:compose
  network:off        take the app offline (network:on: online again)
  cmd:SHELL          run a shell command (GALE_FAKE_URL is set)
  restart:SECONDS    quit the app and start it again, then wait
  idle:SECONDS       wait until the app has nothing left to do, at most this long
  cpu:NAME           print the CPU time the app and its main thread used since
                     the last such step, and how much memory it uses. This
                     includes starting it, if that was in between. Given
                     --app-option=--log-sql, also counts SQL statements.
  signal:NUMBER      send a signal to the app

With --wayland the app runs in a private headless compositor that has a
touchscreen and a touchpad, maximized since there is no way of resizing
windows (use --display-size). Besides click, rclick, move, key, wait, shot,
deliver, requests, action and cmd, it has these steps:
  touch:X1,Y1,X2,Y2[,NAME]   drag a finger, saving NAME.png before letting go
  pan:X,Y,DX,DY[,NAME]       scroll with two fingers on a touchpad

The {IMAP} and {SMTP} placeholders in type: are replaced by the port
numbers of fake_mail.py on localhost. Its autoconfig server knows any
domain starting with "auto".

With --profile DIR the app starts with a copy of the mail and settings in DIR,
or if that doesn't exist yet creates it when done. That saves downloading all
mail again with --large. Use it with the same options each time, and don't
change any mail when creating it.

The exit status is non-zero if the app crashed. The app's log is in
OUT/app.log; CRITICAL and WARNING lines are summarised at the end.
"""
import argparse, collections, json, os, pathlib, re, shlex, shutil, signal
import subprocess, sys, tempfile, threading, time, urllib.request

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent.parent

BUS = """<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-Bus Bus Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
<busconfig><type>session</type><keep_umask/><listen>unix:tmpdir=/tmp</listen>
<auth>EXTERNAL</auth><policy context="default"><allow send_destination="*" eavesdrop="true"/>
<allow eavesdrop="true"/><allow own="*"/></policy></busconfig>"""

ACCOUNT = """[Metadata]
version=1
status=enabled

[Account]
ordinal={ordinal}
label={label}
prefetch_days={days}
save_drafts=true
save_sent=false
use_gmail_api=true
use_signature=false
signature=
service_provider=gmail
sender_mailboxes={name} <{address}>;

[Folders]
archive_folder=
drafts_folder=
sent_folder=
junk_folder=
trash_folder=

[Incoming]
login={address}
remember_password=true

[Outgoing]
remember_password=true
credentials=use-incoming
"""

IMAP_ACCOUNT = """[Metadata]
version=1
status=enabled

[Account]
ordinal=9
label=IMAP
prefetch_days=14
save_drafts=true
save_sent=true
service_provider=other
sender_mailboxes=Robin <robin@imap.example>;

[Folders]
archive_folder=
drafts_folder=
sent_folder=
junk_folder=
trash_folder=

[Incoming]
login=robin@imap.example
remember_password=true
host=localhost
port={imap}
transport_security=transport
credentials=custom

[Outgoing]
remember_password=true
host=localhost
port={smtp}
transport_security=start-tls
credentials=use-incoming
"""


def main():
    p = argparse.ArgumentParser(description=__doc__,
                                formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--build", default=str(ROOT / "build"))
    p.add_argument("--out", default="/tmp/gale-ui")
    p.add_argument("--display-size", default="1600x1000")
    p.add_argument("--dark", action="store_true")
    p.add_argument("--high-contrast", action="store_true")
    p.add_argument("--rtl", action="store_true", help="force right-to-left layout")
    p.add_argument("--accounts", type=int, default=1, help="0, 1 or 2 accounts")
    p.add_argument("--imap", action="store_true", help="add an IMAP account, see fake_mail.py")
    p.add_argument("--goa", action="store_true",
                   help="add a GNOME Online Accounts account, see fake_goa.py")
    p.add_argument("--wayland", action="store_true",
                   help="use a Wayland compositor with touch input")
    p.add_argument("--no-sign-in", action="store_true",
                   help="don't complete the sign-in to Google in the browser")
    p.add_argument("--setting", action="append", default=[], metavar="KEY=VALUE",
                   help="a GSettings key of the app, VALUE in GVariant text format")
    p.add_argument("--days", type=int, default=-1,
                   help="days of mail to download, default is everything")
    p.add_argument("--more-mail", action="store_true",
                   help="more than a page of mail in some inbox categories, use --settle 18")
    p.add_argument("--large", action="store_true",
                   help="13,500 messages with 60 labels, see --profile. Downloading them "
                        "takes minutes, so use idle:900")
    p.add_argument("--profile", type=pathlib.Path, metavar="DIR",
                   help="start with the mail that was downloaded by an earlier run")
    p.add_argument("--wrapper", default="", metavar="CMD",
                   help="command to run the app with, e.g. valgrind or env")
    p.add_argument("--app-option", action="append", default=[], metavar="OPTION",
                   help="command line option for the app, e.g. --app-option=--log-sql")
    p.add_argument("--settle", type=float, default=6, help="seconds to wait for the first sync")
    p.add_argument("steps", nargs="*")
    a = p.parse_args()

    out = pathlib.Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    home = pathlib.Path(tempfile.mkdtemp(prefix="gale-ui-"))
    procs = []
    try:
        sys.exit(run(a, out, home, procs))
    finally:
        for proc in reversed(procs):
            if proc.poll() is None:
                proc.terminate()
                try:
                    proc.wait(5)
                except subprocess.TimeoutExpired:
                    proc.kill()
        shutil.rmtree(home, ignore_errors=True)


def run(a, out, home, procs):
    build = pathlib.Path(a.build).resolve()
    server = subprocess.Popen([sys.executable, str(HERE / "fake_gmail.py")] +
                              (["--more-mail"] if a.more_mail else []) +
                              (["--large"] if a.large else []),
                              stdout=subprocess.PIPE, text=True)
    procs.append(server)
    url = "http://127.0.0.1:%d/" % int(server.stdout.readline())

    mail = subprocess.Popen([sys.executable, str(HERE / "fake_mail.py")],
                            stdout=subprocess.PIPE, text=True)
    procs.append(mail)
    imap, smtp, autoconfig = map(int, mail.stdout.readline().split())

    r, w = os.pipe()
    xvfb = subprocess.Popen(["Xvfb", "-displayfd", str(w), "-screen", "0",
                             a.display_size + "x24", "-nolisten", "tcp"],
                            pass_fds=[w], stderr=subprocess.DEVNULL)
    procs.append(xvfb)
    os.close(w)
    display = ":" + os.fdopen(r).readline().strip()

    (home / "bus.conf").write_text(BUS)
    bus = subprocess.Popen(["dbus-daemon", "--config-file", str(home / "bus.conf"),
                            "--nofork", "--print-address"],
                           stdout=subprocess.PIPE, text=True)
    procs.append(bus)

    env = {k: v for k, v in os.environ.items()
           if k in ("PATH", "LANG", "LD_LIBRARY_PATH", "USER", "LOGNAME", "XDG_DATA_DIRS")
           or k.startswith("GTK_DEBUG") or k.startswith("G_DEBUG")}
    runtime = home / "run"
    runtime.mkdir(mode=0o700)
    env.update(
        HOME=str(home), DISPLAY=display, GDK_BACKEND="x11",
        DBUS_SESSION_BUS_ADDRESS=bus.stdout.readline().strip(),
        XDG_CONFIG_HOME=str(home / "config"), XDG_DATA_HOME=str(home / "data"),
        XDG_CACHE_HOME=str(home / "cache"), XDG_RUNTIME_DIR=str(runtime),
        XDG_STATE_HOME=str(home / "state"), GSETTINGS_BACKEND="keyfile",
        GTK_A11Y="none", GDK_DISABLE="vulkan", GSK_RENDERER="cairo",
        LIBGL_ALWAYS_SOFTWARE="1", WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS="1",
        WEBKIT_DISABLE_DMABUF_RENDERER="1",
        GALE_GMAIL_API_BASE_URL=url, GALE_FAKE_URL=url,
        GALE_UNSUBSCRIBE_TEST_PORT=str(json.load(
            urllib.request.urlopen(url + "_test/unsubscribe"))["port"]),
        GALE_AUTOCONFIG_BASE_URI="http://127.0.0.1:%d/" % autoconfig,
        GALE_OAUTH_BROWSER="true" if a.no_sign_in else "curl -sSL -o /dev/null",
        ADW_DEBUG_COLOR_SCHEME="prefer-dark" if a.dark else "prefer-light",
        ADW_DEBUG_HIGH_CONTRAST="1" if a.high_contrast else "0",
    )
    if a.rtl:
        env["GTK_DEBUG"] = ",".join(filter(None, [env.get("GTK_DEBUG"), "invert-text-dir"]))
    app_id = "gale-development"
    config = home / "config" / app_id
    if a.profile and a.profile.exists():
        shutil.copytree(a.profile, home, dirs_exist_ok=True)
    config.mkdir(parents=True, exist_ok=True)
    (home / "config" / "gale").mkdir(exist_ok=True)
    (home / "config" / "gale" / "google-oauth-client.json").write_text(json.dumps({"installed": {
        "client_id": "fake", "client_secret": "fake",
        "auth_uri": url + "auth", "token_uri": url + "token"}}))
    for i, (name, address) in enumerate([("Robin Example", "robin@example.com"),
                                         ("Robin E.", "robin.home@example.org")][:a.accounts]):
        d = config / ("account_%02d" % (i + 1))
        d.mkdir(exist_ok=True)
        (d / "gale.ini").write_text(ACCOUNT.format(
            ordinal=i, days=a.days, label=["Work", "Home"][i], name=name, address=address))
    if a.imap:
        d = config / "account_09"
        d.mkdir(exist_ok=True)
        (d / "gale.ini").write_text(IMAP_ACCOUNT.format(imap=imap, smtp=smtp))
    settings = home / "config" / "glib-2.0" / "settings"
    settings.mkdir(parents=True, exist_ok=True)
    (home / "cache" / "gale").mkdir(parents=True)
    if a.wayland:
        a.setting.append("window-maximize=true")
    (settings / "keyfile").write_text(
        "[io/github/dragosboca/Gale]\n" + "".join(s + "\n" for s in a.setting))

    secrets = subprocess.Popen([sys.executable, str(HERE / "fake_secrets.py")],
                               env=env, stdout=subprocess.PIPE, text=True)
    procs.append(secrets)
    secrets.stdout.readline()

    if a.goa:
        goa = subprocess.Popen([sys.executable, str(HERE / "fake_goa.py"), str(imap), str(smtp)],
                               env=env, stdout=subprocess.PIPE, text=True)
        procs.append(goa)
        goa.stdout.readline()
        # Show the panels it was asked to open among the step output
        threading.Thread(target=shutil.copyfileobj, args=(goa.stdout, sys.stdout),
                         daemon=True).start()

    if any(step.startswith("network:") for step in a.steps):
        portal = subprocess.Popen([sys.executable, str(HERE / "fake_portal.py")],
                                  env=env, stdout=subprocess.PIPE, text=True)
        procs.append(portal)
        portal.stdout.readline()
        env.update(GIO_USE_PORTALS="1", GIO_USE_NETWORK_MONITOR="portal",
                   GIO_USE_PROXY_RESOLVER="dummy")

    compositor = None
    if a.wayland:
        from compositor import Compositor
        compositor = Compositor(env, a.display_size, open(out / "compositor.log", "w"), procs)
        env = dict(compositor.env, GDK_BACKEND="wayland", WAYLAND_DISPLAY="gale-ui")

    log = open(out / "app.log", "w")
    def start_app():
        app = subprocess.Popen(["stdbuf", "-oL", *shlex.split(a.wrapper),
                                str(build / "src" / "gale"), "-d", *a.app_option],
                               env=env, stdout=log, stderr=subprocess.STDOUT)
        procs.append(app)
        usage.restart(app)
        return app

    usage = Usage(out / "app.log")
    app = start_app()

    def xdo(*args):
        return subprocess.run(["xdotool", *map(str, args)], env=env,
                              capture_output=True, text=True).stdout.strip()

    if compositor:
        time.sleep(3 + a.settle)
        return finish(a, out, app, log, run_steps(a, out, url, env, app, compositor))

    def find_window(app):
        for _ in range(100):
            found = xdo("search", "--onlyvisible", "--pid", app.pid).split()
            if found:
                xdo("windowmove", found[0], 0, 0)
                xdo("windowfocus", found[0])
                return found[0]
            if app.poll() is not None:
                break
            time.sleep(0.2)
        print("No window appeared. Log:\n" + (out / "app.log").read_text()[-4000:])
        return None

    window = find_window(app)
    if window is None:
        return 1
    time.sleep(a.settle)

    for step in a.steps:
        if app.poll() is not None:
            print("App exited before step", step)
            break
        kind, _, arg = step.partition(":")
        if kind == "size":
            xdo("windowsize", window, *arg.split("x"))
            time.sleep(0.8)
        elif kind == "wait":
            time.sleep(float(arg))
        elif kind == "key":
            xdo("key", "--clearmodifiers", *arg.split())
            time.sleep(0.4)
        elif kind == "type":
            arg = arg.replace("{IMAP}", str(imap)).replace("{SMTP}", str(smtp))
            xdo("type", "--delay", 30, arg)
            time.sleep(0.4)
        elif kind in ("click", "rclick", "dclick"):
            x, y = arg.split(",")
            xdo("mousemove", x, y)
            time.sleep(0.15)
            xdo("click", *(["--repeat", 2, "--delay", 80] if kind == "dclick" else []),
                3 if kind == "rclick" else 1)
            time.sleep(0.6)
        elif kind == "move":
            x, y = map(int, arg.split(","))
            xdo("mousemove", x - 3, y)
            xdo("mousemove", x, y)
            time.sleep(0.5)
        elif kind == "drag":
            x1, y1, x2, y2 = map(int, arg.split(","))
            xdo("mousemove", x1, y1, "mousedown", 1)
            for i in range(1, 13):
                xdo("mousemove", x1 + (x2 - x1) * i // 12, y1 + (y2 - y1) * i // 12)
                time.sleep(0.03)
            xdo("mouseup", 1)
            time.sleep(0.6)
        elif kind == "scroll":
            x, y, n = map(int, arg.split(","))
            xdo("mousemove", x, y)
            xdo("click", "--repeat", abs(n), "--delay", 30, 5 if n > 0 else 4)
            time.sleep(0.5)
        elif kind == "shot":
            subprocess.run(["import", "-window", "root", str(out / (arg + ".png"))],
                           env=env, check=True)
            print("saved", out / (arg + ".png"))
        elif kind == "restart":
            app.terminate()
            app.wait(20)
            app = start_app()
            window = find_window(app)
            if window is None:
                return 1
            time.sleep(float(arg))
        elif kind == "idle":
            usage.wait_idle(float(arg))
        elif kind == "cpu":
            usage.report(arg)
        elif kind == "signal":
            app.send_signal(int(arg))
            time.sleep(1)
        elif kind == "network":
            subprocess.run(["gdbus", "call", "--session", "--dest",
                            "org.freedesktop.portal.Desktop", "--object-path",
                            "/org/freedesktop/portal/desktop", "--method",
                            "io.github.dragosboca.Gale.Test.SetAvailable", str(arg == "on").lower()],
                           env=env, stdout=subprocess.DEVNULL)
            time.sleep(1)
        elif not run_common_step(kind, arg, url, env):
            print("Unknown step", step)
            return 2

    code = finish(a, out, app, log)
    if a.profile and not a.profile.exists():
        for name in ("config", "data"):
            shutil.copytree(home / name, a.profile / name)
    return code


class Usage:
    """Measures the CPU time and memory used by the app."""

    def __init__(self, log):
        self.log, self.log_position = log, 0

    def restart(self, app):
        self.pid, self.last = app.pid, (0, 0)

    def read(self):
        def seconds(path):
            fields = pathlib.Path(path).read_text().rpartition(")")[2].split()
            return (int(fields[11]) + int(fields[12])) / os.sysconf("SC_CLK_TCK")
        return (seconds("/proc/%d/stat" % self.pid),
                seconds("/proc/%d/task/%d/stat" % (self.pid, self.pid)))

    def wait_idle(self, limit):
        # The app may be waiting for the server, so it isn't done as
        # soon as it doesn't do anything
        deadline, quiet, last = time.time() + limit, 0, self.read()[0]
        while quiet < 8 and time.time() < deadline:
            time.sleep(0.25)
            now = self.read()[0]
            quiet = quiet + 1 if now - last <= 0.02 else 0
            last = now
        if quiet < 8:
            print("still busy after", limit, "seconds")

    def report(self, name):
        now = self.read()
        status = pathlib.Path("/proc/%d/status" % self.pid).read_text()
        with open(self.log, errors="replace") as log:
            log.seek(self.log_position)
            n_statements = sum(" GaleDbStatement: " in l for l in log)
            self.log_position = log.tell()
        print("cpu %-24s %6.2f s, main thread %6.2f s, %4d MB%s" % (
            name, now[0] - self.last[0], now[1] - self.last[1],
            int(re.search(r"RssAnon:\s+(\d+)", status)[1]) / 1024,
            ", %5d SQL statements" % n_statements if n_statements else ""), flush=True)
        self.last = now


def run_steps(a, out, url, env, app, compositor):
    for step in a.steps:
        if app.poll() is not None:
            print("App exited before step", step)
            return
        kind, _, arg = step.partition(":")
        save = lambda name: (compositor.screenshot(out / (name + ".png")),
                             print("saved", out / (name + ".png")))
        if kind in ("touch", "pan"):
            *numbers, name = (arg + ("," if arg.count(",") == 3 else "")).split(",")
            getattr(compositor, kind)(
                *map(float, numbers), (lambda: save(name)) if name else None)
            time.sleep(0.8)
        elif kind == "move":
            compositor.move(*map(float, arg.split(",")))
            time.sleep(0.5)
        elif kind in ("click", "rclick"):
            compositor.click(*map(float, arg.split(",")), 3 if kind == "rclick" else 1)
            time.sleep(0.6)
        elif kind == "key":
            for key in arg.split():
                compositor.key(key)
                time.sleep(0.3)
        elif kind == "wait":
            time.sleep(float(arg))
        elif kind == "shot":
            save(arg)
        elif not run_common_step(kind, arg, url, env):
            print("Unknown step", step)
            return


def run_common_step(kind, arg, url, env):
    """Runs a step that doesn't need a display, if it is one."""
    if kind == "deliver":
        urllib.request.urlopen(url + "_test/deliver", data=arg.encode()).read()
    elif kind == "requests":
        for r in json.load(urllib.request.urlopen(url + "_test/requests")):
            if re.search(arg, r["method"] + " " + r["path"]):
                print(json.dumps(r))
    elif kind == "action":
        subprocess.run(["gdbus", "call", "--session", "--dest", "io.github.dragosboca.Gale.Devel",
                        "--object-path", "/io/github/dragosboca/Gale/Devel", "--method",
                        "org.freedesktop.Application.ActivateAction", arg, "[]", "{}"],
                       env=env, stdout=subprocess.DEVNULL)
        time.sleep(0.8)
    elif kind == "cmd":
        subprocess.run(arg, shell=True, env=env)
    else:
        return False
    return True


def finish(a, out, app, log, _=None):
    code = app.poll()
    if code is None:
        app.send_signal(signal.SIGTERM)
        try:
            app.wait(5)
        except subprocess.TimeoutExpired:
            app.kill()
    log.close()
    lines = collections.Counter(
        re.sub(r"0x[0-9a-f]+|\d\d:\d\d:\d\d\S*|:\d{3,}\)", "", l.strip())
        for l in (out / "app.log").read_text(errors="replace").splitlines()
        if "CRITICAL" in l or "WARNING" in l or "ERROR" in l or re.search(r"\[(wrn|crt|err)\]", l))
    for line, n in lines.most_common(40):
        print("%4d  %s" % (n, line[:300]))
    if code is not None:
        print("APP EXITED EARLY with status", code)
        return 1
    return 0


if __name__ == "__main__":
    main()
