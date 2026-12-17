# All Inboxes

With two or more accounts enabled, the folder list starts with *All
Inboxes*, which shows the conversations of every account's inbox as one
list, newest first. Searching from there searches all accounts. With a
single account none of this exists.

## Why there is no folder for it

`Geary.Folder` belongs to exactly one account, and everything that takes
one relies on that: opening it, commands, notifications, plugins.
`Geary.EmailIdentifier`s are only unique within an account, so two
messages of different accounts can be *equal*. A folder pretending to
contain both would corrupt any map or set of identifiers.

So nothing in the engine is merged. There is one ordinary
`ConversationMonitor` for each inbox and each conversation still knows
its own `base_folder`. Only the list merges them, and whatever acts on
conversations looks at where each of them came from.

**Never put email identifiers of several accounts in one collection.**

## The list

`ConversationList.MergedModel` is a list model for items from a number of
*sources*, and knows nothing about email. `ConversationList.Model` adds
the monitors. A single folder is simply a model with one source, for
which all of the below is skipped.

Each monitor loads its newest conversations and then more on request, so
they reach back to different dates. If one has been loaded back to
Monday and another to January, anything older than Monday could still
have conversations of the first one in between. Hence the **horizon**:
the latest of the dates up to which the sources have been loaded.
Conversations older than that are loaded, but held back.

* Loading more loads from the source that determines the horizon, then
  the next one, until enough have been added.
* A source with nothing older left to load doesn't limit the horizon.
  Neither does one that failed to load or hasn't got anything yet, so an
  account with a problem never hides the mail of others.
* The horizon only ever moves back. What was shown isn't hidden again
  when an account comes back online or is added later. If that account
  hasn't been loaded as far back as the user has scrolled, it is loaded up
  to there (`fill_gaps()`), and its conversations appear in their places.
* At first nothing is shown until all sources have looked at what is in
  their database, but for at most 1.5 s.

Items are kept sorted by the date they had when they were put in place,
since several conversations may have changed already when the model is told
about the first one. One that changed is moved by itself, leaving all other
rows, and hence the selection and focus, alone.

The engine's only addition is `ConversationMonitor.oldest_loaded_date`.
Search folders have no useful order in their monitor, but load all of
their results at once, so these never limit the horizon.

## The window

`MainWindow.merged_view` says if the window shows `INBOXES`, `SEARCH` (of
all accounts) or, as `NONE`, a single folder. In the first two cases
`selected_folder` and `selected_account` are null. Use:

* `shows_folder()` to find out if a folder is being looked at,
* `get_location()` for the folder some conversations are in, which is null
  if there are several,
* `get_action_folders()` to find out what can be done with the selection.

Monitors are added and removed as accounts and their inboxes come and go,
see `update_merged_monitors()`. The whole inbox is shown regardless of the
category last chosen for an account.

`all-inboxes` in the settings is true if *All Inboxes* was the last inbox
chosen, and then is what the app starts with.

## Commands and undo

The controller's methods for conversations take a null location for "where
each of them is", and make one command for each account. If there is just
one, it goes on that account's command stack as always. Otherwise a
`GroupedEmailCommand` runs them at the same time and is put on
`Controller.shared_commands`, so it is undone in one step. If it fails for
some accounts only, the error is reported and the rest can be undone.

While looking at all accounts, undo and redo apply to whatever was done
last in any of them (`CommandStack.get_last_undoable()`). Elsewhere they
apply to the last command involving the selected account, so that can also
be one for several.

Things which belong to an account, i.e. labels and other folders, are
disabled if conversations of several are selected.

## Which account is used

* Replying and forwarding: the one that has the conversation.
* New messages from *All Inboxes*: the first one in the order chosen in the
  accounts dialog. It doesn't depend on the selected conversation, since
  that may have been selected automatically.

## Marking as read

What gets selected automatically is shown but not marked as read. That
includes the next conversation if the open one was removed elsewhere, or
its account was. Only if the user removed it, which is what
`CommandStack.starting` and `ConversationList.View.expect_removal()` are
for, is the next one opened as if it was chosen.
