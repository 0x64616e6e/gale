"""A private, headless Wayland compositor with a touchscreen and a touchpad.
# Copyright 2026 Gale contributors
# SPDX-License-Identifier: LGPL-2.1-or-later

Used by run.py --wayland, since the X server it uses otherwise has neither.
Needs mutter, pipewire, wireplumber and the GStreamer plugin of pipewire.
"""
import subprocess, time

from gi.repository import Gio, GLib

RD = "org.gnome.Mutter.RemoteDesktop"
SC = "org.gnome.Mutter.ScreenCast"

AXIS_FINISH, AXIS_FINGER = 1, 4
BUTTONS = {1: 0x110, 2: 0x112, 3: 0x111}
MODIFIERS = {"ctrl": 0xffe3, "shift": 0xffe1, "alt": 0xffe9}
KEYS = {"Tab": 0xff09, "Return": 0xff0d, "Escape": 0xff1b, "Delete": 0xffff,
        "Left": 0xff51, "Up": 0xff52, "Right": 0xff53, "Down": 0xff54,
        "space": 0x20, "Menu": 0xff67, "F10": 0xffc7, "comma": 0x2c}


class Compositor:

    def __init__(self, env, size, log, procs):
        # Must not find the user's own session
        self.env = dict(env, DBUS_SYSTEM_BUS_ADDRESS="unix:path=/nonexistent")
        self.env.pop("DISPLAY", None)
        for command in (["pipewire"], ["wireplumber", "-p", "policy"],
                        ["mutter", "--headless", "--wayland", "--no-x11",
                         "--virtual-monitor", size, "--wayland-display", "gale-ui"]):
            procs.append(subprocess.Popen(command, env=self.env, stdout=log, stderr=log))
            time.sleep(1)
        self.bus = Gio.DBusConnection.new_for_address_sync(
            env["DBUS_SESSION_BUS_ADDRESS"],
            Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT |
            Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION, None, None)
        for _ in range(50):
            try:
                self.session, = self.call(RD, "/org/gnome/Mutter/RemoteDesktop", RD, "CreateSession")
                break
            except GLib.Error:
                time.sleep(0.2)
        id, = self.call(RD, self.session, "org.freedesktop.DBus.Properties", "Get",
                        "(ss)", RD + ".Session", "SessionId")
        cast, = self.call(SC, "/org/gnome/Mutter/ScreenCast", SC, "CreateSession", "(a{sv})",
                          {"remote-desktop-session-id": GLib.Variant("s", id)})
        self.stream, = self.call(SC, cast, SC + ".Session", "RecordMonitor", "(sa{sv})",
                                 "Meta-0", {})
        self.node = None
        self.bus.signal_subscribe(SC, SC + ".Stream", "PipeWireStreamAdded", self.stream,
                                  None, Gio.DBusSignalFlags.NONE, self._on_stream)
        self.input("Start")
        while self.node is None:
            GLib.MainContext.default().iteration(True)

    def _on_stream(self, bus, sender, path, interface, name, params, *args):
        self.node, = params.unpack()

    def call(self, name, path, interface, method, signature=None, *args):
        return self.bus.call_sync(
            name, path, interface, method,
            GLib.Variant(signature, args) if signature else None,
            None, Gio.DBusCallFlags.NONE, 10000, None).unpack()

    def input(self, method, signature=None, *args):
        self.call(RD, self.session, RD + ".Session", method, signature, *args)

    def move(self, x, y):
        self.input("NotifyPointerMotionAbsolute", "(sdd)", self.stream, x, y)

    def click(self, x, y, button=1):
        self.move(x, y)
        time.sleep(0.1)
        for state in (True, False):
            self.input("NotifyPointerButton", "(ib)", BUTTONS[button], state)
            time.sleep(0.05)

    def key(self, name):
        *modifiers, key = name.split("+")
        syms = [MODIFIERS[m] for m in modifiers] + [KEYS[key] if key in KEYS else ord(key)]
        for sym in syms:
            self.input("NotifyKeyboardKeysym", "(ub)", sym, True)
        for sym in reversed(syms):
            self.input("NotifyKeyboardKeysym", "(ub)", sym, False)

    def touch(self, x1, y1, x2, y2, hold=None, steps=15):
        """Drags a finger, calling hold before letting go."""
        self.input("NotifyTouchDown", "(sudd)", self.stream, 0, x1, y1)
        time.sleep(0.03)
        for i in range(1, steps + 1):
            if (x1, y1) != (x2, y2):
                self.input("NotifyTouchMotion", "(sudd)", self.stream, 0,
                           x1 + (x2 - x1) * i / steps, y1 + (y2 - y1) * i / steps)
            time.sleep(0.02)
        if hold:
            time.sleep(0.3)
            hold()
        self.input("NotifyTouchUp", "(u)", 0)

    def pan(self, x, y, dx, dy, hold=None, steps=15):
        """Scrolls with two fingers on a touchpad, calling hold before letting go."""
        self.move(x, y)
        time.sleep(0.1)
        for i in range(steps):
            self.input("NotifyPointerAxis", "(ddu)", dx / steps, dy / steps, AXIS_FINGER)
            time.sleep(0.02)
        if hold:
            time.sleep(0.3)
            hold()
        self.input("NotifyPointerAxis", "(ddu)", 0.0, 0.0, AXIS_FINGER | AXIS_FINISH)

    def screenshot(self, path):
        subprocess.run(["gst-launch-1.0", "-q", "pipewiresrc", "path=%d" % self.node,
                        "num-buffers=1", "!", "videoconvert", "!", "pngenc", "!",
                        "filesink", "location=%s" % path],
                       env=self.env, check=True, timeout=30,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
