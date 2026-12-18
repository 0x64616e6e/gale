#!/usr/bin/env python3
# Copyright 2026 Gale contributors
# SPDX-License-Identifier: LGPL-2.1-or-later
"""A fake network monitor portal, to take the app offline in UI tests.

It runs only on the private bus run.py creates. The network goes away and
comes back with io.github.dragosboca.Gale.Test.SetAvailable.
"""
from gi.repository import Gio, GLib

XML = """<node>
<interface name="org.freedesktop.portal.NetworkMonitor">
 <method name="GetAvailable"><arg type="b" direction="out"/></method>
 <method name="GetMetered"><arg type="b" direction="out"/></method>
 <method name="GetConnectivity"><arg type="u" direction="out"/></method>
 <method name="GetStatus"><arg type="a{sv}" direction="out"/></method>
 <method name="CanReach"><arg type="s" direction="in"/><arg type="u" direction="in"/>
  <arg type="b" direction="out"/></method>
 <signal name="changed"/>
 <property name="version" type="u" access="read"/>
</interface>
<interface name="io.github.dragosboca.Gale.Test">
 <method name="SetAvailable"><arg type="b" direction="in"/></method>
</interface>
</node>"""
INFO = Gio.DBusNodeInfo.new_for_xml(XML)
PATH = "/org/freedesktop/portal/desktop"
PORTAL, TEST = "org.freedesktop.portal.NetworkMonitor", "io.github.dragosboca.Gale.Test"
state = {"available": True}


def call(conn, sender, path, iface, method, params, inv):
    available = state["available"]
    if method == "SetAvailable":
        state["available"] = params.unpack()[0]
        conn.emit_signal(None, PATH, PORTAL, "changed", None)
        return inv.return_value(None)
    connectivity = 4 if available else 1
    result = {
        "GetMetered": ("(b)", (False,)),
        "GetConnectivity": ("(u)", (connectivity,)),
        "GetStatus": ("(a{sv})", ({
            "available": GLib.Variant("b", available), "metered": GLib.Variant("b", False),
            "connectivity": GLib.Variant("u", connectivity)},))
    }.get(method, ("(b)", (available,)))
    inv.return_value(GLib.Variant(*result))


def ready(conn, name):
    for iface in (PORTAL, TEST):
        conn.register_object(PATH, INFO.lookup_interface(iface), call,
                             lambda *a: GLib.Variant("u", 3), None)


Gio.bus_own_name(Gio.BusType.SESSION, "org.freedesktop.portal.Desktop", 0, ready,
                 lambda *a: print("ready", flush=True), None)
GLib.MainLoop().run()
