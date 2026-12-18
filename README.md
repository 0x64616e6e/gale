Gale: Send and receive email
============================

![Gale icon](icons/hicolor/scalable/apps/io.github.dragosboca.Gale.svg)

Gale is an email application for the GNOME desktop, built around
conversations and with first-class support for Gmail. It talks to
Gmail through the Gmail API instead of IMAP and SMTP, so labels,
categories, aliases and search work the way they do in Gmail itself,
and accounts also work where a Google Workspace administrator has
disabled IMAP.

![Gale showing an inbox with category tabs, label chips and a meeting invitation](docs/screenshots/main.png)

Website: <https://gale.cloudsolutions.consulting/>

Gale is a fork of [Geary](https://gitlab.gnome.org/GNOME/geary), the
GNOME email application. It is not affiliated with or endorsed by the
GNOME Foundation or the Geary developers. Please report problems with
Gale [here](https://github.com/dragosboca/gale/issues), not to the
Geary project.

Features
--------

 * Gmail accounts through the Gmail API: no IMAP, no app passwords
 * Gmail labels, with their colours, as chips on conversations, and a
   picker to apply several at once
 * Inbox category tabs: Primary, Social, Promotions, Updates, Forums
 * All Inboxes: one list for the inboxes of all your accounts
 * Search with filter chips and Gmail's search operators, also on the
   server for mail that is not downloaded yet
 * Archive, trash, star and mark as read from the conversation list,
   by pointing or swiping, with undo
 * Gmail's aliases and signatures in the composer
 * One-click unsubscribe from mailing lists
 * Meeting invitations, answered with your calendars
 * A GTK 4 and libadwaita interface that adapts to narrow windows,
   with dark mode

Other IMAP and SMTP accounts keep working as they do in Geary.

![All Inboxes in dark mode](docs/screenshots/all-inboxes-dark.png)

Status
------

Gale is under active development and has had no release yet. It is
used daily by its developers, but expect rough edges.

Signing in to Gmail needs a Google OAuth client. Release builds will
include one, once Google has verified it. Until then you need to
create your own client in the Google Cloud console and save its JSON
file as `~/.config/gale/google-oauth-client.json`. This takes a few
minutes and is described in [BUILDING.md](./BUILDING.md#gmail-sign-in).

Privacy
-------

Your mail is downloaded to your computer and stays there. Gale talks
only to your mail providers. It has no server of its own, no
telemetry and no analytics. See [PRIVACY.md](./PRIVACY.md).

Moving from Geary
-----------------

On its first run Gale copies your Geary accounts and settings, and
reuses the passwords Geary saved in the keyring. Geary is left
untouched. Mail is downloaded again from the server.

Building & Licensing
--------------------

Gale is free software, licensed under the GNU Lesser General Public
License, version 2.1 or later. Please consult the
[BUILDING.md](./BUILDING.md) and [COPYING](./COPYING) files for more
information about building Gale and the licence granted by its
copyright holders for redistribution.

Contributing
------------

Bug reports and pull requests are welcome on
[GitHub](https://github.com/dragosboca/gale/issues). See
[CONTRIBUTING.md](./CONTRIBUTING.md). To report a security problem,
see [SECURITY.md](./SECURITY.md).

---
Copyright © 2016 Software Freedom Conservancy Inc.
Copyright © 2017-2020 Michael Gratton <mike@vee.net>
Copyright © 2026 Gale contributors
