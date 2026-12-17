# Gmail REST API backend for Gale — design (v1)

Status: v1 implemented on branch `feature/gmail-api`.

## Problem

Gale speaks only IMAP + SMTP. Google Workspace admins can disable IMAP
for a domain, which leaves Gale unable to use the account at all,
although the same account still works with the Gmail REST API (what
Mimestream, the Gmail mobile apps, etc. use).

## Auth: Gale's own Google OAuth client

GOA's Google token cannot be used: Google rejects it for the Gmail
REST API with HTTP 403 "Gmail API has not been used in project
44438659992 before or it is disabled". That is GNOME's own Cloud
project, and only GNOME could enable the API there. So the backend
signs in with its own OAuth client (`GmailApi.OAuthTokenSource`,
`src/engine/gmail-api/gmail-api-oauth.vala`):

* **Client config** comes from one of two places:
  * The **built-in client**, given at build time with
    `meson setup -Dgoogle_oauth_client_id=… -Dgoogle_oauth_client_secret=…`.
    Release builds use the project's verified client this way (see
    `docs/google-oauth-verification.md`). The values are not committed
    to the source tree. Google treats a "Desktop app" client secret as
    non-confidential, since any installed app can be inspected, so
    putting them in a public Flatpak manifest or CI config is
    acceptable.
  * A **user client** in `$XDG_CONFIG_HOME/gale/google-oauth-client.json`.
    This is the JSON the Google Cloud console downloads for a "Desktop
    app" OAuth client
    (`{"installed": {client_id, client_secret, auth_uri, token_uri, …}}`).
    When the file exists it takes priority over the built-in client, so
    developers and users of builds without one can use their own Cloud
    project. With the dev launcher the file goes in
    `~/.local/opt/gale-gmail/profile/config/gale/`. The Cloud project
    needs the Gmail API enabled. An Internal consent screen is enough
    for a Workspace domain. An External one in Testing mode only admits
    its listed test users, and expires their sign-ins after 7 days.

  Refresh tokens are stored per client ID, so switching between the
  two clients means signing in again.
* **Sign-in** uses the installed-app flow:
  * PKCE (S256).
  * A random `state`.
  * A one-shot loopback redirect server on `http://127.0.0.1:<random
    port>/`.
  * The system browser (`AppInfo.launch_default_for_uri`), or the
    command in `GALE_OAUTH_BROWSER` (shell syntax, with the URL
    appended) when that is set. The command gets the account's address
    in `GALE_OAUTH_LOGIN_HINT`, so it can pick the browser profile
    signed in to that account (the dev launcher does this for Chrome).
  * Scopes `https://mail.google.com/ openid email`, with
    `access_type=offline` and `prompt=consent`.
  * `login_hint` set to the account's address.

  The `email` claim of the returned ID token must match the Gale
  account, otherwise the sign-in is rejected. If the user does not
  finish within 15 minutes, the sign-in fails as an authentication
  failure.
* **Refresh tokens** are stored in the session keyring via libsecret.
  The schema is `io.github.dragosboca.Gale.GmailApi.RefreshToken`, keyed by the
  Gale account id and the client id.
* **Access tokens** are cached in memory until 60 s before they
  expire, then refreshed with `grant_type=refresh_token`. If a refresh
  returns `invalid_grant` (revoked or expired), the stored token is
  deleted and the browser sign-in runs again. Only one token request
  runs at a time.
* **HTTP 401** from the API forces a refresh and a single retry. A
  second 401, or a failed sign-in, is reported through the normal
  `ClientService` authentication-failed path. The infobar's retry then
  restarts the service, which signs in again.
* Tokens and the client secret are never logged.
* **Adding an account** signs in before the account is created:
  choosing Gmail in the accounts editor and entering an address calls
  `Engine.sign_in_to_gmail()`, which runs the same browser flow. Only
  if it succeeds is the account saved, with `use_gmail_api` set and the
  refresh token already in the keyring. Without the client file
  (`Engine.can_sign_in_to_gmail` is false) Gmail accounts are added
  through GNOME Online Accounts or by entering the IMAP details.
* **Removing an account** deletes its refresh token from the keyring
  (`Engine.sign_out_of_gmail()`), once the accounts editor was closed
  and the removal can no longer be undone.

Without the client file, the backend falls back to asking the account's
credentials mediator (GOA) for a token
(`GmailApi.MediatorTokenSource`). That only works for setups where the
GOA client has Gmail API access.

## Where it plugs in

Options considered:

1. *Replace the remote layer under `ImapEngine.GenericAccount`.*
   `GenericAccount`, `MinimalFolder`, the replay queue and all replay
   operations are written directly against `Imap.ClientSession` /
   `Imap.FolderSession` (UIDs, EXPUNGE positions, IDLE, COPY/MOVE).
   Faking those with REST calls would be a large, leaky shim.
2. *A local IMAP/SMTP ↔ Gmail API bridge process.* Works with any
   client but is a separate daemon, and still maps Gmail's
   message+labels model onto IMAP folders badly.
3. **New account type `Gale.GmailApi.Account : Gale.Account`** that
   keeps the existing local store (`ImapDB.Account` / `ImapDB.Folder`:
   messages, attachments, full text search, contacts, GC) and only
   replaces the remote side. **Chosen.**

The UI only talks to `Gale.Account`/`Gale.Folder`/`FolderSupport.*`
(and `AccountSupport.*`, see "Labels, categories and send-as" below),
plus `Smtp.ClientService` for the outbox/undo-send, so option 3 needs
no client changes beyond account selection.

```
                Gale client (unchanged)
                         │
        Gale.Account / Gale.Folder / FolderSupport.*
                         │
 ┌───────────────────────┴───────────────────────────┐
 │ GmailApi.Account                                  │
 │  ├─ GmailApi.Folder  (one per materialised label) │
 │  ├─ GmailApi.Synchronizer (full + history sync)   │
 │  ├─ GmailApi.ClientService (incoming, REST)       │
 │  └─ GmailApi.SendService : Smtp.ClientService     │
 │        (outbox/undo-send reused, transport = API) │
 └───────┬──────────────────────────────┬────────────┘
         │                              │
   ImapDB.Account (local SQLite store)  GmailApi.RestClient (libsoup3 + json-glib)
   + GmailApiMessageTable (gmail id ↔ local message row)
```

### Selection

`Engine.add_account()` builds a `GmailApi.Account` for
`ServiceProvider.GMAIL` accounts when either

* the account config has `use_gmail_api=true` in `[Account]`
  (`AccountInformation.use_gmail_api`), or
* the environment variable `GALE_GMAIL_API=1` is set (the dev
  launcher `gale-gmail-dev` does this), or
* a Google OAuth client is available, either built in or from the
  file above (`GmailApi.OAuthClient.is_configured()`).

So in a build with a built-in client every Gmail account uses the API.
Only builds with neither client fall back to `ImapEngine.GmailAccount`
(IMAP and SMTP with GOA's token) for Gmail accounts without the flag. The API
backend keeps its database in a `gmail-api/` sub-directory of the
account's data directory, so its synthetic UIDs never mix with IMAP
UIDs and switching backends back and forth is safe.

## Data model mapping

| Gmail                         | Gale                                         |
|-------------------------------|-----------------------------------------------|
| message (id, threadId)        | ImapDB `MessageTable` row; `GmailApiMessageTable` maps id ↔ row |
| label                         | `ImapDB.Folder` + `GmailApi.Folder`            |
| `INBOX` / `SENT` / `DRAFT` / `SPAM` / `TRASH` | `INBOX`, `Sent`, `Drafts`, `Spam`, `Trash` with special uses |
| (no label, not spam/trash)    | virtual `All Mail` folder (`ALL_MAIL`)         |
| `STARRED`, `IMPORTANT`        | `Starred`, `Important` folders                 |
| user label `A/B`              | nested folder `A` → `B`                        |
| `UNREAD` label                | absence of `\Seen` (Gale UNREAD flag)         |
| `STARRED` label               | `\Flagged` (Gale FLAGGED / starred)           |
| `CATEGORY_*` (inbox tabs)     | never shown as folders (`Label.is_category`); views of the inbox (`InboxCategoryFolder`) |
| `CHAT`, hidden user labels    | not shown                                      |
| threadId                      | not used; Gale threads by References headers as usual |

ImapDB orders messages in a folder by an IMAP UID. The API has no UIDs,
so each location gets a synthetic UID = `internalDate` in seconds
(fits a 32-bit UID until 2106), probing upwards on collision within a
folder. This keeps “newest first” ordering that the conversation list
relies on, and is stable across restarts because it is stored.

## Labels, categories and send-as

Only Gmail API accounts have these, so they are optional interfaces in
`src/engine/api/`, used like `FolderSupport.*`: the client casts the
account (`account as Gale.AccountSupport.Labels`) and gets null for
IMAP accounts. Nothing in them refers to `GmailApi` types.

| Interface                          | Provides |
|------------------------------------|----------|
| `AccountSupport.Labels`            | the user's labels with colours, labels of email, changing them with undo, creating and colouring labels |
| `AccountSupport.InboxCategories`   | category of email, and a view of the inbox per category |
| `AccountSupport.SendAs`            | verified send-as addresses with name and HTML signature |
| `AccountSupport.RemoteSearch`      | downloading email that matches a search |

**Labels.** `EmailLabel` is the public form of a label. The account
keeps one instance per label while it is open and updates it in place,
so instances can be compared and bound to. `list_labels()` has only
user labels that are not hidden; system labels can only be looked up
by id. `get_label_folder()` and `get_folder_label()` map between a label
and the folder showing it. Gmail's "hide in message list" setting is
`EmailLabel.is_shown_on_email`. `list_label_colors()` are the
combinations Gmail's own colour picker has, since the API rejects any
colour outside of its palette. Labels are kept in `GmailApiLabelTable`
and are loaded before the account's `opened` signal.

**Labels of email.** `get_email_labels()` takes any number of ids and
is one query. The conversation list doesn't need it though: labels
follow the same path as email flags. `App.ConversationMonitor` looks up
the labels of each batch of email it loads, sets `Email.labels`, and
keeps them up to date from `email_labels_changed`.
`Conversation.get_labels()` is then just a union in memory, and
`Conversation.labels_changed` is fired if it may be different,
including when a label's name or colour changes.

Every change to a message's labels, local or not, goes through
`Synchronizer.reconcile()`, `store_new()` or `remove_local()`. These
record the labels before and after in the `ChangeSet`, from which both
`email_labels_changed` and the categories' signals are derived when it
is flushed. That happens even if a sync is interrupted or cancelled,
since changes already stored would not be noticed again.

**Changing labels.** `change_email_labels()` is one
`messages.batchModify` (per 1000 messages) for any number of labels and
email, leaving out email it makes no difference to. Like other local
actions it is applied locally first and reverted if it fails. The
returned `Revokable` restores the labels each message had, rather than
applying the opposite change to all of them: undoing "add Work" must
not remove Work from a message that already had it. That also works
after the change was committed. Likewise, a change
that is refused only has its own labels undone, so anything else that
was changed while waiting for the server is kept. Since the client
commits a command's `Revokable` at once, committing it provides another
one that can still be revoked.

**Categories.** A message has the category of its first `CATEGORY_*`
label in the order Social, Promotions, Updates, Forums, and is primary
if it has none of those. `CATEGORY_PERSONAL` is ignored, as many
messages Gmail shows as primary do not have it. The category is worked
out from the stored `label_ids` by each query
(`Labels.category_sql()`), so it can't disagree with them.

`get_category_folder()` returns a `GmailApi.CategoryFolder`, a
`Gale.Folder` that shows only one category of the inbox and can be
the base folder of a `ConversationMonitor`:

* It has no local folder. It lists the inbox's local folder joined with
  the labels, so a page is always full of mail from the category no
  matter how little of the inbox that is.
* Its path is a child of the inbox's, which does not exist in the
  database. A conversation is in the category if any of its messages
  is, so this has to be told apart from being in the inbox. The monitor
  asks the folder which email it contains, since
  `get_containing_folders_async()` knows only actual folders.
* It is not in `list_folders()` and the account's signals are not fired
  for it, so mail is not reported twice.
* Operations are passed on to the inbox.
* `properties.email_unread` is kept up to date whether or not it is
  open. This is the number of unread messages stored locally, plus the
  ids of unread messages in the inbox from before the download window.
  The latter are listed once per session, then the history says when
  any of them is read or removed. (Gmail's own count for a category
  label can't be used, as it includes archived mail.)

**Send-as.** Taken from `settings/sendAs` and kept in
`GmailApiSendAsTable`. Addresses waiting for verification are left out.
The account's own sender list and signature are never changed from
this, apart from the sender name as described below.

## Sync

All sync is account-wide (Gmail has one message store; labels are just
sets), run by `GmailApi.Synchronizer`, serialised on one queue.

**Full sync** (first run, or history expired):

1. `users.getProfile` → remember `historyId` *before* listing.
2. `users.labels.list` → create/update/remove folders.
3. For each materialised label, plus All Mail:
   `users.messages.list?labelIds=L&q=after:<window>` (500 ids/page) →
   the set of ids that should be in that folder.
4. Ids not stored locally → `users.messages.get?format=raw`
   (8 in flight, stored in chunks of 40), parsed with GMime into a full `Gale.Email`
   (headers, body, attachments, preview), stored once in ImapDB.
5. Reconcile every folder: associate missing ids, detach extras.
   Flags come from the `UNREAD` / `STARRED` listings, and categories
   from listings of `CATEGORY_SOCIAL`, `_PROMOTIONS`, `_UPDATES` and
   `_FORUMS`, so that messages that have moved to another category are
   noticed. Other labels that aren't folders (hidden ones, for example)
   are not compared, and are left as they were. Messages stored from
   before the window are not in these listings, so the newest 1000 of
   them are read one by one with `format=minimal`.
6. Save `historyId`.

The window is the account's existing “Download mail” setting
(`prefetch_period_days`).

**Incremental sync** polls while online: every 10 s while a Gale
window has focus, every 60 s otherwise (`Account.set_user_active`,
driven by the controller's window focus tracking with a 2 s grace
period so moving between Gale's own windows doesn't flap), and at
once when a window gains focus (unless a sync started in the last
5 s), after any local change, on network reconnect and on resume from
suspend (the client service is restarted; a restart during a sync
syncs again straight away). The next poll is scheduled only after a
sync finishes, so polls never overlap, and consecutive failures double
the interval up to 5 minutes on top of the per-request rate-limit
back-off. A poll that finds nothing is one `history.list` request
(2 quota units, about 12 units a minute per account while focused) with
no local writes and no progress indicator; label counts are refetched
only for labels of changed messages, plus all of them every 10 minutes.
The labels themselves and the send-as addresses are refetched then too,
and when the account is first synced after opening it, since changes to
them (such as colours) are not in the history.
Each sync is:
`users.history.list?startHistoryId=…` (all pages). Each record's
`messagesAdded` / `labelsAdded` / `labelsRemoved` mark ids as changed;
`messagesDeleted` ids are removed locally. Changed ids are re-read with
`format=minimal` (labels only); unknown ones are fetched `format=raw`.
Only those in `messagesAdded` are announced as new mail, the others are
older messages that had not been downloaded.
Each message is then reconciled (folder membership + flags), folder
signals fire, and the response `historyId` is saved. A 404 means the
start id is too old → full sync.

**Local actions** are applied to the local store first (so the UI is
instant), then sent to the API, then a history sync picks up the
server's truth:

| Gale action                          | Gmail API call |
|---------------------------------------|----------------|
| mark read/unread                      | `messages.batchModify` ±`UNREAD` |
| star/unstar                           | `messages.batchModify` ±`STARRED` |
| archive (from Inbox or a label)       | remove that folder's label (`INBOX` / label id) |
| move to Trash                         | `messages.trash` |
| delete from Trash/Spam                | `messages.delete` |
| move to label / Spam / Inbox          | add target label, remove source label |
| copy to label (add label)             | add target label |
| save draft                            | `drafts.create` (media upload, RFC 822) |
| discard draft                         | `drafts.delete` (lookup via `drafts.list`), else `messages.delete` |
| send                                  | `messages.send` (media upload, raw RFC 822 incl. Bcc; Gmail strips Bcc and files the copy in Sent) |

Sending reuses `Smtp.ClientService` (outbox folder, undo-send delay,
retry on reconnect, “sent” notification) through a subclass that
overrides only the wire transport (`send_email_internal` is now
`protected virtual`). Gmail files the sent copy itself, so
`save_sent` stays off as for IMAP Gmail.

Requests are limited to 8 in flight. Gmail's quotas are mostly per
user per minute, so a rate-limit response (429, or 403
`rateLimitExceeded`) pauses *all* requests with exponential back-off
of 2–64 s, honouring `Retry-After`, for up to about 4 minutes before
the sync fails. Server errors are retried 5 times with a short
back-off. `GALE_GMAIL_API_TRACE=1` logs each request's method, URL
and status, never headers or bodies.

Folder unread counts come from Gmail (`labels.get` `messagesUnread`
for each label folder, after each sync that changed something and at
least every 10 minutes), with local read/unread changes applied on top
immediately. Only part of a label may be stored locally, so local counts
would understate unread mail.

When a folder is added for a label that stored messages already have,
because it was renamed or was created elsewhere and applied before it
was known here, those messages are added to it at once.

The sender name is taken once from Gmail's send-as settings
(`settings/sendAs`: the primary address's `displayName`, else the
default's), after the first successful sync, and only when the
account has no name. Gmail often leaves that name empty and sends
with the Google account's name, which needs the `profile` scope to
read; then the From name on the newest of the account's sent mail
(up to 10 `SENT` messages, `format=metadata`) from its own address is
used. A name the user set, or later clears, is left alone
(`sender_name_done` in `GmailApiStateTable`). The client
shows the junk folder as "Spam", as Gmail does.

Writes to the local store are serialised with one lock, held only
while the local store is changed (never across message downloads), so
user actions stay responsive during a large first sync.

Scrolling past the oldest local message in a folder fetches older mail
on demand: `messages.list?labelIds=L&q=before:<window start>` is paged
through and messages that are missing are downloaded, until enough have
been added to the folder. It starts from the download window rather
than the oldest message, as that may be much older than the rest (a
message is stored if it changes, whatever its age). For categories the
category's label is added to the request, or for primary
`-category:social` and so on to the query.
Each listing of a folder fetches at most the number of messages asked
for, even if those turn out to be newer than where the listing started;
the conversation monitor asks again if it needs more.
`Folder.may_have_older_email` tells the conversation monitor that it
should keep asking even though it has everything in the folder's total.
It is false if the account downloads all mail, or there is no more.

If a request for older mail fails, the folder stops asking until the
next sync succeeds. It then notifies `may_have_older_email`, and the
conversation monitor carries on.

## Search

The client parses what the user enters into a `SearchQuery`
(`Util.Email.SearchExpressionFactory`), whose terms don't depend on the
kind of account. It is always evaluated by the local store first
(`ImapDB.SearchQuery`), from the full text index where possible. The
index has no partial words for addresses and file names, and no words
that end in a digit, so these are looked for in the stored text.

If the account only downloads recent mail, `App.SearchFolder` then asks
the account for more through `AccountSupport.RemoteSearch`.
`GmailApi.Account` translates the terms to Gmail's syntax, requests
`messages.list?q=`, and downloads what is missing, as for older mail.
Then the local search is run again, so it alone decides what matches:
everything shown is found the same way, offline too, and only what is
missing locally costs a request. The server is asked 750 ms after the
last change of the query, for 50 messages at a time and up to 10 times
as the user scrolls down. Failures are not reported, as there are local
results.

## Schema

The backend's tables are created by `Store.open()`. Their version is
the `schema_version` entry in `GmailApiStateTable`:

1. (No entry.) `GmailApiMessageTable`, `GmailApiLabelTable` with only
   id, name and type, `GmailApiStateTable`.
2. Colours and message list visibility in `GmailApiLabelTable`, and
   `GmailApiSendAsTable`. Existing labels have no colours until the
   next sync, which does not need to be a full one. Messages with an
   empty body get an empty preview, without which they were not listed.

To change it, add a step to `Store.do_upgrade()`. New databases run the
same steps.

## Code

* `src/engine/gmail-api/` — the backend (`GmailApi.*`).
* `src/engine/api/gale-engine.vala` — backend selection.
* `src/engine/smtp/smtp-client-service.vala` — `send_email_internal()`
  and `get_encoding_constraint()` made `protected virtual`.
* `src/engine/imap-db/imap-db-folder.vala` — small internal helpers to
  file an existing message into another folder at a synthetic UID.
* `test/engine/gmail-api/` — unit tests, plus end-to-end tests against
  an in-process fake Gmail API (`Soup.Server`) covering full and
  incremental sync, history expiry, paging, nested labels,
  read/star/archive/undo, trash/delete/empty, failure rollback, token
  refresh, drafts, sending (incl. Bcc) and offline restart, as well as
  labels, inbox categories, fetching older mail, send-as addresses and
  upgrading the tables.
  `gmail-api-oauth-test.vala` covers the OAuth flow against a fake
  token endpoint and a fake browser:
  * the RFC 7636 PKCE vector and client-file parsing;
  * sign-in, caching, expiry and refresh;
  * revoked refresh token → re-sign-in;
  * wrong account, access denied, forged `state` and timeout;
  * a 401 from the API forcing a refresh;
  * the sign-in of an account that is being added.
* `test/ui/run.py` — runs the app on a private display and takes
  screenshots. Besides the fake Gmail server it has an IMAP, SMTP and
  autoconfig server (`fake_mail.py`, use `--imap` to start with such an
  account; the app finds the autoconfig server through
  `GALE_AUTOCONFIG_BASE_URI`) and a fake GNOME Online Accounts
  (`fake_goa.py`, `--goa`). `--accounts 0` starts with the welcome page
  and `--no-sign-in` leaves the browser sign-in unfinished. The steps
  `network:off` and `network:on` take the app offline and back, using a
  fake network monitor portal (`fake_portal.py`).

## Out of scope for v1

* Push notifications. `users.watch` needs a Cloud Pub/Sub topic that
  `gmail-api-push@system.gserviceaccount.com` may publish to, and the
  client then needs a subscriber: a pull subscription would need the
  user's credentials to have Pub/Sub IAM on that project (not true of
  ordinary Gmail users), so in practice it would need a small relay
  service holding the subscription and pushing to clients (e.g. over a
  WebSocket), plus re-calling `watch` at least every 7 days. A push
  would just trigger the same history sync, so polling stays as the
  fallback. Until then, focused polling every 10 s gives near-instant
  pickup.
* Lazy body download (`format=metadata` first). v1 fetches `raw` for
  everything in the window, like Gale's IMAP prefetcher does.
* Renaming and deleting labels from Gale.
* Thread-level actions.
* HTTP batch requests (`/batch/gmail/v1`); v1 uses parallel requests.
* Using send-as addresses without the user adding them (Gale's own
  sender aliases still work if Gmail accepts them).
* Account-editor UI toggle for the backend of an existing account
  (config key / env var only). Accounts added with the Google sign-in
  always use the API.
  Server Settings shows "Mail access: Gmail API" instead of the unused
  IMAP/SMTP rows. A failed Google sign-in is not retried automatically.
  A "Google sign-in needed" info bar with a Sign In button asks the
  user instead.
* An in-app UI for choosing the OAuth client (the file is placed by hand).
