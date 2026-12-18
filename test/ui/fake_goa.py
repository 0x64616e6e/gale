#!/usr/bin/env python3
# Copyright 2026 Gale contributors
# SPDX-License-Identifier: LGPL-2.1-or-later
"""A minimal GNOME Online Accounts and GNOME Settings for UI tests.

Offers one account with password based mail, on the servers of
fake_mail.py, and prints the panels GNOME Settings was asked to open.
It runs only on the private bus run.py creates.

  fake_goa.py IMAP_PORT SMTP_PORT

Writing the MailDisabled property turns the mail service of the
account off and on again.
"""
import sys
from gi.repository import Gio, GLib

XML = """<node>
<interface name="org.freedesktop.DBus.ObjectManager">
 <method name="GetManagedObjects"><arg type="a{oa{sa{sv}}}" direction="out"/></method>
</interface>
<interface name="org.gnome.OnlineAccounts.Account">
 <method name="EnsureCredentials"><arg type="i" direction="out"/></method>
 <property name="ProviderType" type="s" access="read"/><property name="ProviderName" type="s" access="read"/>
 <property name="Id" type="s" access="read"/><property name="Identity" type="s" access="read"/>
 <property name="PresentationIdentity" type="s" access="read"/>
 <property name="MailDisabled" type="b" access="readwrite"/>
</interface>
<interface name="org.gnome.OnlineAccounts.PasswordBased">
 <method name="GetPassword"><arg type="s" direction="in"/><arg type="s" direction="out"/></method>
</interface>
<interface name="org.gnome.OnlineAccounts.Mail">
 <property name="EmailAddress" type="s" access="read"/><property name="Name" type="s" access="read"/>
 <property name="ImapSupported" type="b" access="read"/><property name="ImapHost" type="s" access="read"/>
 <property name="ImapUserName" type="s" access="read"/>
 <property name="ImapUseSsl" type="b" access="read"/><property name="ImapUseTls" type="b" access="read"/>
 <property name="SmtpSupported" type="b" access="read"/><property name="SmtpHost" type="s" access="read"/>
 <property name="SmtpUserName" type="s" access="read"/><property name="SmtpUseAuth" type="b" access="read"/>
 <property name="SmtpUseSsl" type="b" access="read"/><property name="SmtpUseTls" type="b" access="read"/>
</interface>
<interface name="org.gtk.Actions">
 <method name="Activate"><arg type="s" direction="in"/><arg type="av" direction="in"/>
  <arg type="a{sv}" direction="in"/></method>
</interface>
</node>"""

INFO = Gio.DBusNodeInfo.new_for_xml(XML)
GOA = "org.gnome.OnlineAccounts."
ROOT, PATH = "/org/gnome/OnlineAccounts", "/org/gnome/OnlineAccounts/Accounts/account_1"
ADDRESS = "robin@goa.example"
string, boolean = (lambda v: GLib.Variant("s", v)), (lambda v: GLib.Variant("b", v))
objects = {
    GOA + "Account": {
        "ProviderType": string("imap_smtp"), "ProviderName": string("IMAP and SMTP"),
        "Id": string("account_1"), "Identity": string(ADDRESS),
        "PresentationIdentity": string(ADDRESS), "MailDisabled": boolean(False)},
    GOA + "PasswordBased": {},
    GOA + "Mail": {
        "EmailAddress": string(ADDRESS), "Name": string("Robin Example"),
        "ImapSupported": boolean(True), "ImapHost": string("localhost:" + sys.argv[1]),
        "ImapUserName": string(ADDRESS),
        "ImapUseSsl": boolean(True), "ImapUseTls": boolean(False),
        "SmtpSupported": boolean(True), "SmtpHost": string("localhost:" + sys.argv[2]),
        "SmtpUserName": string(ADDRESS), "SmtpUseAuth": boolean(True),
        "SmtpUseSsl": boolean(False), "SmtpUseTls": boolean(True)}}


def call(conn, sender, path, iface, method, params, inv):
    if method == "GetManagedObjects":
        inv.return_value(GLib.Variant("(a{oa{sa{sv}}})", ({PATH: objects},)))
    elif method == "EnsureCredentials":
        inv.return_value(GLib.Variant("(i)", (3600,)))
    elif method == "GetPassword":
        inv.return_value(GLib.Variant("(s)", ("secret",)))
    elif method == "Activate":
        print("GNOME Settings:", params.unpack(), flush=True)
        inv.return_value(None)


def get(conn, sender, path, iface, name):
    return objects[iface][name]


def set_(conn, sender, path, iface, name, value):
    objects[iface][name] = value
    conn.emit_signal(None, path, "org.freedesktop.DBus.Properties", "PropertiesChanged",
                     GLib.Variant("(sa{sv}as)", (iface, {name: value}, [])))
    return True


def ready(conn, name):
    register = lambda path, iface: conn.register_object(
        path, INFO.lookup_interface(iface), call, get, set_)
    register(ROOT, "org.freedesktop.DBus.ObjectManager")
    for iface in objects:
        register(PATH, iface)
    register("/org/gnome/Settings", "org.gtk.Actions")


Gio.bus_own_name(Gio.BusType.SESSION, "org.gnome.OnlineAccounts", 0, ready,
                 lambda *a: Gio.bus_own_name(Gio.BusType.SESSION, "org.gnome.Settings", 0, None,
                                             lambda *b: print("ready", flush=True), None), None)
GLib.MainLoop().run()
