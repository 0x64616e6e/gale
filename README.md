Gale: Send and receive email
============================

![Gale icon](icons/hicolor/scalable/apps/io.github.dragosboca.Gale.svg)

Gale is an email application built around conversations, with
first-class support for Gmail through the Gmail REST API. It allows
you to read, find and send email with a straight-forward, modern
interface.

Gale is a fork of [Geary](https://gitlab.gnome.org/GNOME/geary), the
GNOME email application. It is not affiliated with or endorsed by the
GNOME Foundation or the Geary developers. Please report problems with
Gale here, not to the Geary project.

Gmail
-----

Gmail accounts are added in GNOME Settings → Online Accounts and use
the Gmail API instead of IMAP and SMTP, so they also work where a
Google Workspace administrator has disabled IMAP. See
[docs/gmail-api-design.md](docs/gmail-api-design.md) for how this
works, including how to use your own Google OAuth client.

Moving from Geary
-----------------

On its first run Gale copies your Geary accounts and settings, and
reuses the passwords Geary saved in the keyring. Geary is left
untouched. Mail is downloaded again from the server.

Building & Licensing
--------------------

Please consult the [BUILDING.md](./BUILDING.md) and
[COPYING](./COPYING) files for more information about building Gale
and the licence granted by its copyright holders for redistribution.

Contributing
------------

Bug reports and pull requests are welcome on
[GitHub](https://github.com/dragosboca/gale/issues). See
[CONTRIBUTING.md](./CONTRIBUTING.md).

---
Copyright © 2016 Software Freedom Conservancy Inc.
Copyright © 2017-2020 Michael Gratton <mike@vee.net>
