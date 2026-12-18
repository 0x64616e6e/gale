# Shipping a verified Google OAuth client

Release builds sign in to Gmail with one OAuth client owned by the
project, compiled in at build time:

    meson setup build \
      -Dgoogle_oauth_client_id=XXXX.apps.googleusercontent.com \
      -Dgoogle_oauth_client_secret=GOCSPX-XXXX

Nothing is committed to the source tree. Google treats the secret of
a "Desktop app" client as non-confidential, since any installed app
can be inspected, so it may go in a public Flatpak manifest or CI
config. Anyone can copy it, though. If abuse shows up under the
project's client, Google may suspend it.

Until the client is verified, at most 100 Google accounts can sign
in, and each sees an "unverified app" warning. Builds without a
built-in client still work with a user's own client file, see
`gmail-api-design.md`.

## Decisions so far

- **App name** on the consent screen and website: **Gale Mail**. The
  app, repository and binary stay "Gale".
- **Homepage**: <https://dragosboca.github.io/gale/>, built from
  `site/` by `.github/workflows/pages.yml`.
- **Privacy policy**: <https://dragosboca.github.io/gale/privacy.html>,
  generated from `PRIVACY.md`. Edit only `PRIVACY.md`.
- **Logo**: `site/logo-120.png` (120×120, Gale's own icon).
- **Authorised domain**: `dragosboca.github.io`. Google wants it
  verified in Search Console. Verifying the whole host needs a file at
  its root, which is served by a repository named
  `dragosboca.github.io`, not by this one. If Google does not accept a
  `github.io` address, attach a custom domain to the same Pages site;
  nothing else changes.

Ready-made answers for the forms are at the end of this file.

## 1. Cloud project

- [ ] Create a dedicated Google Cloud project for the release client,
      owned by a project or organisation account rather than a
      personal one. Add a second owner.
- [ ] Enable the **Gmail API**.
- [ ] Watch the quota page (**APIs & Services → Gmail API →
      Quotas**). All users share the project's per-project quota.

## 2. Branding

- [ ] **App name**: "Gale", or "Gale Mail" to tell it apart from
      Cengage's GALE marks (reference publishing). Google's brand
      review rejects names that suggest another organisation's
      product, so don't mention Geary or GNOME in the name.
- [ ] **Logo**: 120×120 px, Gale's own. Geary's icon belongs to the
      Geary project. Uploading a logo also triggers brand review.
- [ ] **Homepage** on a domain you own, describing the app.
- [ ] **Privacy policy** on the same domain (see below).
- [ ] **Authorised domains**: that domain, verified in Google Search
      Console by a project owner.
- [ ] Support and developer contact email addresses.

## 3. Privacy policy

It must state, accurately:

- [ ] What Google user data the app accesses: the full mailbox (read,
      send, label, delete) and the account's email address.
- [ ] That the data is processed and stored only on the user's
      device: the local mail database, and tokens in the desktop
      keyring. Nothing is sent to the project or to any third party.
      This has to stay true. See the security assessment below.
- [ ] How users revoke access
      (<https://myaccount.google.com/permissions>) and delete local
      data (remove the account in the app).
- [ ] A statement that the app's use of information received from
      Google APIs adheres to the
      [Google API Services User Data Policy](https://developers.google.com/terms/api-services-user-data-policy),
      including the Limited Use requirements.

## 4. Audience and scopes

- [ ] **Audience**: External, **Publish app** (Production).
- [ ] **Data access**: add `https://mail.google.com/` (restricted),
      `openid` and `email` (non-sensitive). These are what
      `GmailApi.OAUTH_SCOPE` requests. Don't add anything else.
- [ ] Scope justification for `https://mail.google.com/`. Google asks
      why a narrower scope won't do. The answer: the app is a
      full-featured email client. It needs to read, organise, send and
      draft mail, which `gmail.modify` would cover. It also needs to
      **permanently delete** messages for Empty Trash and Empty Spam
      (`users.messages.batchDelete`), and only `https://mail.google.com/`
      allows that.

## 5. Demo video

An unlisted YouTube video, in English, showing:

- [ ] The full sign-in flow, with the browser address bar visible so
      the **client ID** can be read in the consent URL.
- [ ] The consent screen showing the app name and the requested
      scopes.
- [ ] Each use of the scope: reading mail, sending, labelling or
      archiving, and Empty Trash (permanent delete).

## 6. Security assessment (CASA)

Google requires an annual third-party security assessment (CASA) for
restricted scopes when the app accesses that data **from or through a
server**. All data here stays on the user's device, so the assessment
should not apply. Confirm this with the verification team when you
submit, and say plainly in the form that there is no server-side
component. Note that Google's wording also covers having the
*capability* to access data through a server.

Anything that sends mail data off the device would bring the
assessment back, along with a yearly fee to an authorised lab. That
includes a sync service, push relays, or telemetry that contains
message data.

## 7. Submit and maintain

- [ ] Submit for verification from **Google Auth Platform →
      Verification Center**. Expect several rounds of email with the
      reviewers over a few weeks.
- [ ] Re-verify when changing scopes, app name, logo, homepage or
      privacy policy domain.
- [ ] Keep the project's contact email monitored. Google sends policy
      notices and re-verification requests there, and ignoring them
      can get the client disabled.

## Texts for the forms

**App name**: Gale Mail

**Application home page**: https://dragosboca.github.io/gale/

**Privacy policy link**: https://dragosboca.github.io/gale/privacy.html

**What the app does** (short description):

> Gale Mail is a free, open-source desktop email client for Linux
> (GNOME). Users add their Gmail account and read, search, organise,
> write and send their mail in the app. It is a native application
> that runs on the user's computer. There is no server component:
> the app talks directly to the Gmail API, and all mail and tokens
> are stored only on the user's device.

**Justification for `https://mail.google.com/`**:

> Gale Mail is a full email client, and email is its only function.
> It needs to read messages, threads, labels and settings (send-as
> addresses and signatures) to display the mailbox; to create, update
> and send drafts and messages; to modify labels for archiving,
> starring, marking as read, labelling and moving to Trash; and to
> permanently delete messages when the user empties the Trash or Spam
> folder (users.messages.batchDelete) or deletes a message from
> Trash. Permanent deletion is not possible with gmail.modify or any
> narrower scope, which is why the app requests
> https://mail.google.com/. The data is used only to provide these
> user-facing email features. It is stored only on the user's device
> and is never transferred to the developer or any third party.

**Justification for `openid` and `email`**:

> Used once at sign-in, to check that the Google account the user
> signed in to is the account they are adding in the app.

**Security assessment (CASA) question**:

> The application is a native desktop app distributed as source code
> and Linux packages. It has no backend. Google user data is accessed
> only from the user's own device and stored only there (a local
> SQLite database for mail, the desktop keyring for OAuth tokens).
> The developer operates no server that can access, receive or store
> Google user data.

**Demo video script** (unlisted YouTube video, English, 2 to 3
minutes; record the whole screen):

1. Show the Gale Mail homepage and the privacy policy link.
2. Start Gale Mail with no accounts. Choose Add Account → Gmail,
   type the address, press Next.
3. The browser opens Google's sign-in. Keep the address bar visible
   and pause on it so the `client_id` in the URL can be read. Sign in.
4. Pause on the consent screen showing "Gale Mail" and the requested
   access. Allow.
5. Back in the app: the inbox loads. Open a conversation (reading).
6. Search for a word (reading).
7. Write and send a message to yourself (sending).
8. Apply a label to a conversation, then archive one (modifying).
9. Move a conversation to Trash, open Trash, choose Empty Trash and
   confirm (permanent deletion, the reason for the full scope).
10. Say or caption that all data stays on this computer and that
    there is no server.
