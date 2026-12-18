#!/usr/bin/env python3
# Copyright 2026 Gale contributors
# SPDX-License-Identifier: LGPL-2.1-or-later
"""A minimal in-memory org.freedesktop.secrets service for UI tests.

Supports what libsecret needs with plain (unencrypted) sessions. It
runs only on the private bus run.py creates. Never use it for real
secrets.
"""
import itertools
from gi.repository import Gio, GLib

XML = """<node>
<interface name="org.freedesktop.Secret.Service">
 <method name="OpenSession"><arg type="s" direction="in"/><arg type="v" direction="in"/>
  <arg type="v" direction="out"/><arg type="o" direction="out"/></method>
 <method name="SearchItems"><arg type="a{ss}" direction="in"/>
  <arg type="ao" direction="out"/><arg type="ao" direction="out"/></method>
 <method name="Unlock"><arg type="ao" direction="in"/><arg type="ao" direction="out"/><arg type="o" direction="out"/></method>
 <method name="GetSecrets"><arg type="ao" direction="in"/><arg type="o" direction="in"/>
  <arg type="a{o(oayays)}" direction="out"/></method>
 <method name="ReadAlias"><arg type="s" direction="in"/><arg type="o" direction="out"/></method>
 <property name="Collections" type="ao" access="read"/>
</interface>
<interface name="org.freedesktop.Secret.Collection">
 <method name="SearchItems"><arg type="a{ss}" direction="in"/><arg type="ao" direction="out"/></method>
 <method name="CreateItem"><arg type="a{sv}" direction="in"/><arg type="(oayays)" direction="in"/>
  <arg type="b" direction="in"/><arg type="o" direction="out"/><arg type="o" direction="out"/></method>
 <property name="Items" type="ao" access="read"/><property name="Label" type="s" access="read"/>
 <property name="Locked" type="b" access="read"/><property name="Created" type="t" access="read"/>
 <property name="Modified" type="t" access="read"/>
</interface>
<interface name="org.freedesktop.Secret.Item">
 <method name="Delete"><arg type="o" direction="out"/></method>
 <method name="GetSecret"><arg type="o" direction="in"/><arg type="(oayays)" direction="out"/></method>
 <property name="Locked" type="b" access="read"/><property name="Attributes" type="a{ss}" access="read"/>
 <property name="Label" type="s" access="read"/><property name="Created" type="t" access="read"/>
 <property name="Modified" type="t" access="read"/>
</interface>
<interface name="org.freedesktop.Secret.Session"><method name="Close"/></interface>
</node>"""

INFO = Gio.DBusNodeInfo.new_for_xml(XML)
ROOT, COLLECTION = "/org/freedesktop/secrets", "/org/freedesktop/secrets/collection/login"
ALIAS = "/org/freedesktop/secrets/aliases/default"
SESSION = "/org/freedesktop/secrets/session/s1"
items, ids = {}, itertools.count(1)


def find(attrs):
    return [p for p, i in items.items()
            if all(i["attrs"].get(k) == v for k, v in attrs.items())]


def call(conn, sender, path, iface, method, params, inv):
    args = params.unpack()
    ret = lambda sig, *v: inv.return_value(GLib.Variant(sig, v))
    secret = lambda p: (SESSION, b"", items[p]["value"], "text/plain")
    if method == "OpenSession":
        if args[0] != "plain":
            return inv.return_dbus_error("org.freedesktop.DBus.Error.NotSupported", "plain only")
        return ret("(vo)", GLib.Variant("s", ""), SESSION)
    if method == "SearchItems":
        found = find(args[0])
        return ret("(aoao)", found, []) if iface.endswith("Service") else ret("(ao)", found)
    if method == "Unlock":
        return ret("(aoo)", args[0], "/")
    if method == "GetSecrets":
        return ret("(a{o(oayays)})", {p: secret(p) for p in args[0] if p in items})
    if method == "ReadAlias":
        return ret("(o)", COLLECTION)
    if method == "CreateItem":
        props, (_, _, value, _), replace = args
        attrs = props.get("org.freedesktop.Secret.Item.Attributes", {})
        path = (find(attrs) if replace else []) or ["%s/%d" % (COLLECTION, next(ids))]
        path = path[0]
        if path not in items:
            conn.register_object(path, INFO.lookup_interface("org.freedesktop.Secret.Item"),
                                 call, get, None)
        items[path] = {"attrs": attrs, "value": bytes(value),
                       "label": props.get("org.freedesktop.Secret.Item.Label", "")}
        return ret("(oo)", path, "/")
    if method == "Delete":
        items.pop(path, None)
        return ret("(o)", "/")
    if method == "GetSecret":
        return ret("((oayays))", secret(path))
    inv.return_value(None)


def get(conn, sender, path, iface, name):
    item = items.get(path, {})
    return {"Collections": lambda: GLib.Variant("ao", [COLLECTION]),
            "Items": lambda: GLib.Variant("ao", list(items)),
            "Attributes": lambda: GLib.Variant("a{ss}", item.get("attrs", {})),
            "Label": lambda: GLib.Variant("s", item.get("label", "Login")),
            "Locked": lambda: GLib.Variant("b", False)}.get(
                name, lambda: GLib.Variant("t", 0))()


def ready(conn, name):
    for path, iface in ((ROOT, "Service"), (COLLECTION, "Collection"),
                        (ALIAS, "Collection"), (SESSION, "Session")):
        conn.register_object(
            path, INFO.lookup_interface("org.freedesktop.Secret." + iface), call, get, None)


Gio.bus_own_name(Gio.BusType.SESSION, "org.freedesktop.secrets", 0, ready,
                 lambda *a: print("ready", flush=True), None)
GLib.MainLoop().run()
