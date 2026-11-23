# Gmail REST API backend for Geary — design (v1)

Status: v1 implemented on branch `feature/gmail-api`.

## Problem

Geary speaks only IMAP + SMTP. Google Workspace admins can disable IMAP
for a domain, which leaves Geary unable to use the account at all,
although the same account still works with the Gmail REST API (what
Mimestream, the Gmail mobile apps, etc. use).

## Auth: reuse GNOME Online Accounts

Geary already signs Google accounts in via GOA and gets an OAuth2 access
token (`GoaMediator.load_token()` → `Goa.OAuth2Based.call_get_access_token`).
GOA's Google provider requests the `https://mail.google.com/` scope when
"Mail" is enabled for the account, and that scope is the full-access
scope for the Gmail REST API too. So the backend reuses the token GOA
already hands to the IMAP service — no Geary-owned OAuth client ID.

Caveats:

* The GOA account must have **Mail** switched on (that is what grants
  the scope), even though IMAP itself will not be used.
* A Workspace admin may block third-party OAuth apps (GOA's client ID)
  entirely; that would also block this approach, and the only fix is
  admin allow-listing or a Geary-owned client ID (out of scope).
* Verifying from a shell:
  `gdbus call --session --dest org.gnome.OnlineAccounts --object-path /org/gnome/OnlineAccounts/Accounts/<id> --method org.gnome.OnlineAccounts.OAuth2Based.GetAccessToken`
  then `curl -H "Authorization: Bearer …" https://gmail.googleapis.com/gmail/v1/users/me/profile`.
  (Do not paste the token anywhere.)

On HTTP 401 the client re-requests a token from the mediator (GOA
refreshes it) and retries once; a second 401 is reported as an
authentication failure through the normal `ClientService` path, so the
usual "re-authenticate" UI appears.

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
* the environment variable `GEARY_GMAIL_API=1` is set (the launcher does
  this).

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
| `CATEGORY_*`, `CHAT`, hidden  | not shown in v1                                |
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

**Incremental sync** every 60 s while online (and right after any local
change or on network reconnect):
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

## Out of scope for v1

* Push notifications (Pub/Sub `users.watch`); we poll history every 60 s.
* Loading mail older than the download window on scroll.
* Lazy body download (`format=metadata` first). v1 fetches `raw` for
  everything in the window, like Geary's IMAP prefetcher does.
* Creating/renaming/deleting labels from Geary; label colours.
* Gmail categories (Primary/Social/…) as folders; thread-level actions.
* HTTP batch requests (`/batch/gmail/v1`); v1 uses parallel requests.
* Send-as aliases from `users.settings.sendAs` (Geary's own sender
  aliases still work if Gmail accepts them).
* Account-editor UI toggle for the backend (config key / env var only).
* A Geary-owned OAuth client for setups where GOA is blocked.
