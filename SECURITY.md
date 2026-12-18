Security policy
===============

Reporting a vulnerability
-------------------------

Please do not report security problems in public issues.

Report them privately through GitHub: on the repository's **Security**
tab choose **Report a vulnerability**
(<https://github.com/dragosboca/gale/security/advisories/new>). We aim
to answer within a week.

Please include the version or commit you used, what an attacker needs
in order to exploit the problem (for example, "the victim opens a
crafted message"), and steps to reproduce it. Never include real mail
or credentials. `test/ui/run.py` can reproduce most problems with
made-up mail.

Problems that also affect [Geary](https://gitlab.gnome.org/GNOME/geary),
which Gale is forked from, should be reported to the Geary project as
well, following GNOME's
[security policy](https://security.gnome.org/).

Supported versions
------------------

Gale has had no release yet. Only the `main` branch is supported.

What counts
-----------

Of particular interest:

 * Anything a received message can do beyond being displayed: loading
   remote content without consent, running script, reading local
   files, or making Gale send requests.
 * Leaks of OAuth tokens or passwords, to logs, to disk outside the
   keyring, or over the network.
 * One-click unsubscribe or link handling that can be abused to make
   requests on the user's behalf.
 * Flaws in the Gmail sign-in flow (the loopback redirect, PKCE and
   state handling).

The OAuth client secret of a "Desktop app" client is not confidential
by Google's design, and being able to extract it from a build is not
a vulnerability.
