# Gmail REST API backend for Geary — design (v1)

Status: v1 implemented on branch `feature/gmail-api`.

## Problem

Geary speaks only IMAP + SMTP. Google Workspace admins can disable IMAP
for a domain, which leaves Geary unable to use the account at all,
although the same account still works with the Gmail REST API (what
Mimestream, the Gmail mobile apps, etc. use).

## Auth: Geary's own Google OAuth client

GOA's Google token cannot be used: Google rejects it for the Gmail
REST API with HTTP 403 "Gmail API has not been used in project
44438659992 before or it is disabled". That is GNOME's own Cloud
project, and only GNOME could enable the API there. So the backend
signs in with its own OAuth client (`GmailApi.OAuthTokenSource`,
`src/engine/gmail-api/gmail-api-oauth.vala`):

* **Client config** is read at runtime from
  `$XDG_CONFIG_HOME/geary/google-oauth-client.json`. This is the JSON
  the Google Cloud console downloads for a "Desktop app" OAuth client
  (`{"installed": {client_id, client_secret, auth_uri, token_uri, …}}`).
  No client ID or secret is compiled in or committed. With the dev
  launcher the file goes in
  `~/.local/opt/geary-gmail/profile/config/geary/`. The Cloud project
  needs the Gmail API enabled. An Internal consent screen is enough for
  a Workspace domain.
* **Sign-in** uses the installed-app flow:
  * PKCE (S256).
  * A random `state`.
  * A one-shot loopback redirect server on `http://127.0.0.1:<random
    port>/`.
  * The system browser (`AppInfo.launch_default_for_uri`), or the
    command in `GEARY_OAUTH_BROWSER` (shell syntax, with the URL
    appended) when that is set. The command gets the account's address
    in `GEARY_OAUTH_LOGIN_HINT`, so it can pick the browser profile
    signed in to that account (the dev launcher does this for Chrome).
  * Scopes `https://mail.google.com/ openid email`, with
    `access_type=offline` and `prompt=consent`.
  * `login_hint` set to the account's address.

  The `email` claim of the returned ID token must match the Geary
  account, otherwise the sign-in is rejected. If the user does not
  finish within 15 minutes, the sign-in fails as an authentication
  failure.
* **Refresh tokens** are stored in the session keyring via libsecret.
  The schema is `org.gnome.Geary.GmailApi.RefreshToken`, keyed by the
  Geary account id and the client id.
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
3. **New account type `Geary.GmailApi.Account : Geary.Account`** that
   keeps the existing local store (`ImapDB.Account` / `ImapDB.Folder`:
   messages, attachments, full text search, contacts, GC) and only
   replaces the remote side. **Chosen.**

The UI only talks to `Geary.Account`/`Geary.Folder`/`FolderSupport.*`,
plus `Smtp.ClientService` for the outbox/undo-send, so option 3 needs
no client changes beyond account selection.

```
                Geary client (unchanged)
                         │
        Geary.Account / Geary.Folder / FolderSupport.*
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
* the environment variable `GEARY_GMAIL_API=1` is set (the dev
  launcher `geary-gmail-dev` does this), or
* the Google OAuth client file above exists.

Everything else — including Gmail accounts without the flag — still
uses `ImapEngine.GmailAccount`, so IMAP users are unaffected. The API
backend keeps its database in a `gmail-api/` sub-directory of the
account's data directory, so its synthetic UIDs never mix with IMAP
UIDs and switching backends back and forth is safe.

## Data model mapping

| Gmail                         | Geary                                         |
|-------------------------------|-----------------------------------------------|
| message (id, threadId)        | ImapDB `MessageTable` row; `GmailApiMessageTable` maps id ↔ row |
| label                         | `ImapDB.Folder` + `GmailApi.Folder`            |
| `INBOX` / `SENT` / `DRAFT` / `SPAM` / `TRASH` | `INBOX`, `Sent`, `Drafts`, `Spam`, `Trash` with special uses |
| (no label, not spam/trash)    | virtual `All Mail` folder (`ALL_MAIL`)         |
| `STARRED`, `IMPORTANT`        | `Starred`, `Important` folders                 |
| user label `A/B`              | nested folder `A` → `B`                        |
| `UNREAD` label                | absence of `\Seen` (Geary UNREAD flag)         |
| `STARRED` label               | `\Flagged` (Geary FLAGGED / starred)           |
| `CATEGORY_*` (inbox tabs)     | never shown as folders (`Label.is_category`)   |
| `CHAT`, hidden user labels    | not shown                                      |
| threadId                      | not used; Geary threads by References headers as usual |

ImapDB orders messages in a folder by an IMAP UID. The API has no UIDs,
so each location gets a synthetic UID = `internalDate` in seconds
(fits a 32-bit UID until 2106), probing upwards on collision within a
folder. This keeps “newest first” ordering that the conversation list
relies on, and is stable across restarts because it is stored.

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
   (8 in flight, stored in chunks of 40), parsed with GMime into a full `Geary.Email`
   (headers, body, attachments, preview), stored once in ImapDB.
5. Reconcile every folder: associate missing ids, detach extras.
   Flags come from the `UNREAD` / `STARRED` listings.
6. Save `historyId`.

The window is the account's existing “Download mail” setting
(`prefetch_period_days`).

**Incremental sync** polls while online: every 10 s while a Geary
window has focus, every 60 s otherwise (`Account.set_user_active`,
driven by the controller's window focus tracking with a 2 s grace
period so moving between Geary's own windows doesn't flap), and at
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
Each sync is:
`users.history.list?startHistoryId=…` (all pages). Each record's
`messagesAdded` / `labelsAdded` / `labelsRemoved` mark ids as changed;
`messagesDeleted` ids are removed locally. Changed ids are re-read with
`format=minimal` (labels only); unknown ones are fetched `format=raw`.
Each message is then reconciled (folder membership + flags), folder
signals fire, and the response `historyId` is saved. A 404 means the
start id is too old → full sync.

**Local actions** are applied to the local store first (so the UI is
instant), then sent to the API, then a history sync picks up the
server's truth:

| Geary action                          | Gmail API call |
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
back-off. `GEARY_GMAIL_API_TRACE=1` logs each request's method, URL
and status, never headers or bodies.

Folder unread counts come from Gmail (`labels.get` `messagesUnread`
for each label folder, after each sync that changed something and at
least every 10 minutes), with local read/unread changes applied on top
immediately. Only part of a label may be stored locally, so local counts
would understate unread mail.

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
on demand: `messages.list?labelIds=L&q=before:<oldest>` and the missing
messages are downloaded, as the IMAP backend does.

## Code

* `src/engine/gmail-api/` — the backend (`GmailApi.*`).
* `src/engine/api/geary-engine.vala` — backend selection.
* `src/engine/smtp/smtp-client-service.vala` — `send_email_internal()`
  and `get_encoding_constraint()` made `protected virtual`.
* `src/engine/imap-db/imap-db-folder.vala` — small internal helpers to
  file an existing message into another folder at a synthetic UID.
* `test/engine/gmail-api/` — unit tests, plus end-to-end tests against
  an in-process fake Gmail API (`Soup.Server`) covering full and
  incremental sync, history expiry, paging, nested labels,
  read/star/archive/undo, trash/delete/empty, failure rollback, token
  refresh, drafts, sending (incl. Bcc) and offline restart.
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
  `GEARY_AUTOCONFIG_BASE_URI`) and a fake GNOME Online Accounts
  (`fake_goa.py`, `--goa`). `--accounts 0` starts with the welcome page
  and `--no-sign-in` leaves the browser sign-in unfinished.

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
* Loading mail older than the download window on scroll.
* Lazy body download (`format=metadata` first). v1 fetches `raw` for
  everything in the window, like Geary's IMAP prefetcher does.
* Creating/renaming/deleting labels from Geary; label colours.
* Thread-level actions.
* HTTP batch requests (`/batch/gmail/v1`); v1 uses parallel requests.
* Send-as aliases from `users.settings.sendAs` (Geary's own sender
  aliases still work if Gmail accepts them).
* Account-editor UI toggle for the backend of an existing account
  (config key / env var only). Accounts added with the Google sign-in
  always use the API.
  Server Settings shows "Mail access: Gmail API" instead of the unused
  IMAP/SMTP rows. A failed Google sign-in is not retried automatically.
  A "Google sign-in needed" info bar with a Sign In button asks the
  user instead.
* An in-app UI for choosing the OAuth client (the file is placed by hand).
