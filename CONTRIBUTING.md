Contribute to Gale
------------------

Want to help improve Gale? There are a number of ways you can contribute:

 * [Bug reporting](https://github.com/dragosboca/gale/issues): report
   new bugs or request new features. Please check first whether the
   problem also happens in [Geary](https://gitlab.gnome.org/GNOME/geary);
   if it does, it may be better reported there.
 * Translating: Gale's translations live in `po/` (user interface) and
   `help/` (user manual). Pull requests with updated `.po` files are
   welcome.
 * Development: fix bugs and add new features. See
   [BUILDING.md](./BUILDING.md) to get started, then open a pull
   request.

Everyone taking part is expected to follow the
[code of conduct](./CODE_OF_CONDUCT.md).

Security problems should not be reported in public issues. See
[SECURITY.md](./SECURITY.md).

Pull requests
-------------

 * Open pull requests against the `main` branch.
 * Keep each pull request to one change. Separate refactoring from
   changes in behaviour where you can.
 * Run the tests before you push: `meson test -C build`. Add a test
   for what you fixed or added where that is practical. The engine,
   including the Gmail backend, is tested against fake servers in
   `test/engine`.
 * For changes to the user interface, include before and after
   screenshots. `test/ui/run.py` takes them with made-up mail, so
   nothing private ends up in them. See BUILDING.md.
 * Never include real mail, addresses, tokens or OAuth client secrets
   in commits, logs or screenshots.
 * Follow the style of the code around your change: four spaces, no
   tabs, and a blank line between methods. Vala code follows the
   conventions already used by Geary.
 * Write commit messages as `area: What changed`, such as
   `Gmail API: Retry the batch when one part is rate limited`, and
   say why in the body.

By contributing you agree that your work is licensed under the GNU
Lesser General Public License, version 2.1 or later, like the rest of
Gale. Add yourself to the copyright header of files you change
substantially if you wish.

What belongs here and what belongs in Geary
-------------------------------------------

Gale regularly merges changes from Geary (see
[docs/merging-upstream.md](docs/merging-upstream.md)). The less the
shared code differs, the easier that stays. Fixes to code Gale shares
with Geary, such as the IMAP engine or message parsing, are best sent
to Geary first; they then reach Gale with the next merge. Anything to
do with the Gmail API backend, labels, categories, All Inboxes or the
GTK 4 interface belongs here.

Scope
-----

Gale requests only the Google permissions it needs to be an email
client. Features that would need further OAuth scopes, or that would
send mail data anywhere but the user's own mail provider, need a
discussion in an issue before any code.
