Privacy policy
==============

Gale Mail ("Gale") is an email application that runs on your
computer. This policy describes what it does with your data. It
applies to builds made from Gale's source code without changes.

In short: your mail goes between your computer and your mail
provider, and nowhere else. The Gale project runs no servers and
receives no data from the app.

What Gale accesses
------------------

When you add a Gmail account, you sign in with Google in your web
browser and grant Gale these permissions:

 * **Read, compose, send and permanently delete all your email from
   Gmail** (`https://mail.google.com/`). Gale uses this to show your
   mail, labels and settings such as aliases and signatures, to send
   mail and save drafts, to archive, label, star and trash messages,
   and to permanently delete them when you empty Trash or Spam.
 * **Your email address** (`openid`, `email`). Gale uses this to
   check that you signed in to the account you were adding.

For other accounts, Gale uses the user name and password you give it
to reach your provider's IMAP and SMTP servers.

Where your data is kept
-----------------------

 * Your mail, attachments, contacts collected from your mail, and
   the search index are stored in a database in your home directory
   (`~/.local/share/gale`), so that Gale works offline and searches
   quickly.
 * Sign-in tokens and passwords are stored in your desktop's keyring
   (the Secret Service), not in files.
 * Account settings are stored in `~/.config/gale`.

None of this is encrypted by Gale itself. Anyone with access to your
user account on the computer can read it, as with other desktop mail
applications.

What Gale sends, and to whom
----------------------------

 * To **Google** (`googleapis.com`, `accounts.google.com`), for Gmail
   accounts: the requests needed to sign in and to read, change and
   send your mail.
 * To **your other mail providers**: the same, over IMAP and SMTP.
   When you add such an account, Gale may also look up its server
   settings from the provider's domain and from Mozilla's
   autoconfiguration database (`autoconfig.thunderbird.net`), which
   reveals the domain of your address, not the address itself.
 * To **servers named in a message**, only when you ask: loading
   remote images after you allow them for a message or sender,
   opening a link, or confirming an unsubscribe request.

Gale does not send your data to the Gale project or to any other
third party. It contains no telemetry, analytics, advertising or
crash reporting. It does not use your data to train machine learning
models, and no person other than you reads it.

Google API Services User Data Policy
------------------------------------

Gale's use and transfer of information received from Google APIs
adheres to the
[Google API Services User Data Policy](https://developers.google.com/terms/api-services-user-data-policy),
including the Limited Use requirements.

How long data is kept
---------------------

Gale keeps your mail on your computer for as long as the account is
set up in Gale, within the period chosen under "Download Mail" in the
account's settings; older mail is removed from your computer, not
from your mail provider. Since the Gale project receives no data,
it keeps none.

Removing your data and revoking access
--------------------------------------

 * Removing an account in Gale deletes its local mail database and
   its sign-in token.
 * You can revoke Gale's access to your Google account at any time at
   <https://myaccount.google.com/permissions>.

Removing an account in Gale does not delete anything from your mail
provider.

Changes and contact
-------------------

Changes to this policy are made in this file, and its history is
public in the source code repository. Questions can be asked at
<https://github.com/dragosboca/gale/issues>.
