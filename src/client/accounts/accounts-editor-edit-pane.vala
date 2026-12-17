/*
 * Copyright 2018-2019 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later).  See the COPYING file in this distribution.
 */

/**
 * An account editor pane for editing a specific account's preferences.
 */
[GtkTemplate (ui = "/org/gnome/Geary/accounts_editor_edit_pane.ui")]
internal class Accounts.EditorEditPane : EditorPane, AccountPane, CommandPane {


    /** {@inheritDoc} */
    internal Geary.AccountInformation account { get ; protected set; }

    /** {@inheritDoc} */
    internal Application.CommandStack commands {
        get; protected set; default = new Application.CommandStack();
    }

    /** {@inheritDoc} */
    internal override bool is_operation_running { get; protected set; default = false; }

    /** {@inheritDoc} */
    internal override Cancellable? op_cancellable {
        get; protected set; default = null;
    }

    /** {@inheritDoc} */
    protected override weak Accounts.Editor editor { get; set; }

    [GtkChild] private unowned Adw.EntryRow display_name_row;

    [GtkChild] private unowned Gtk.ListBox senders_list;

    [GtkChild] private unowned Adw.PreferencesGroup signature_group;

    [GtkChild] private unowned Gtk.ListBox service_signature_list;

    [GtkChild] private unowned Adw.SwitchRow service_signature_row;

    private SignatureWebView signature_preview;
    // The signature as last loaded or committed, null if still loading
    private string? signature_html = null;

    [GtkChild] private unowned Adw.ComboRow email_prefetch_row;

    // The number of days for each item in the row above
    private int[] prefetch_periods = { 14, 30, 90, 180, 365, 720, 1461, -1 };

    [GtkChild] private unowned Gtk.Button undo_button;

    [GtkChild] private unowned Adw.PreferencesGroup remove_group;


    /** Returns a label for the number of days email is downloaded for. */
    internal static string get_prefetch_label(int days) {
        switch (days) {
        case -1:
            return _("Everything");

        case 14:
            return _("2 weeks back");

        case 30:
            return _("1 month back");

        case 90:
            return _("3 months back");

        case 180:
            return _("6 months back");

        case 365:
            return _("1 year back");

        case 720:
            return _("2 years back");

        case 1461:
            return _("4 years back");

        default:
            return GLib.ngettext(
                "%d day back",
                "%d days back",
                days
            ).printf(days);
        }
    }


    public EditorEditPane(Editor editor, Geary.AccountInformation account) {
        this.editor = editor;
        this.account = account;

        update_display_name();
        var name_focus = new Gtk.EventControllerFocus();
        name_focus.leave.connect(commit_display_name);
        this.display_name_row.add_controller(name_focus);

        foreach (Geary.RFC822.MailboxAddress sender in
                 account.sender_mailboxes) {
            this.senders_list.append(new_mailbox_row(sender));
        }
        update_senders();

        this.signature_preview = new SignatureWebView(editor.application.config);
        this.signature_preview.add_css_class("card");
        this.signature_preview.overflow = HIDDEN;
        this.signature_preview.height_request = 120;
        this.signature_preview.update_property(
            Gtk.AccessibleProperty.LABEL, this.signature_group.title
        );
        this.signature_preview.content_loaded.connect(on_signature_loaded);
        var signature_focus = new Gtk.EventControllerFocus();
        signature_focus.leave.connect(on_signature_focus_left);
        this.signature_preview.add_controller(signature_focus);
        this.signature_group.add(this.signature_preview);
        this.signature_preview.load_html(
            Geary.HTML.smart_escape(account.signature)
        );
        this.service_signature_list.visible = account.should_use_gmail_api;
        update_service_signature();
        this.service_signature_row.notify["active"].connect(
            on_service_signature_changed
        );

        if (!(account.prefetch_period_days in this.prefetch_periods)) {
            // Set by editing the config file
            this.prefetch_periods += account.prefetch_period_days;
        }
        var periods = new Gtk.StringList(null);
        foreach (int days in this.prefetch_periods) {
            periods.append(get_prefetch_label(days));
        }
        this.email_prefetch_row.model = periods;
        // Update before connecting to the signal to avoid getting a
        // spurious command.
        update_prefetch_period();
        this.email_prefetch_row.notify["selected"].connect(
            on_prefetch_period_changed
        );

        this.remove_group.visible = !editor.accounts.is_goa_account(account);

        account.changed.connect(on_account_changed);
        connect_account_signals();
        connect_command_signals();
    }

    ~EditorEditPane() {
        this.account.changed.disconnect(on_account_changed);
        disconnect_account_signals();
        disconnect_command_signals();
    }

    /** Applies any changes that are still being made. */
    internal void commit() {
        commit_display_name();
        commit_signature.begin();
    }

    internal string? get_default_name() {
        string? name = this.account.primary_mailbox.name;

        if (Geary.String.is_empty_or_whitespace(name)) {
            name = this.editor.accounts.get_account_name();
        }

        return name;
    }

    internal MailboxRow new_mailbox_row(Geary.RFC822.MailboxAddress sender) {
        MailboxRow row = new MailboxRow(this.account, sender);
        row.activated.connect(on_sender_row_activated);
        row.move_to.connect(on_sender_row_moved);
        row.dropped.connect(on_sender_row_dropped);
        return row;
    }

    /** {@inheritDoc} */
    protected void command_executed() {
        this.editor.update_command_actions();

        Application.Command next_undo = this.commands.peek_undo();
        this.undo_button.set_tooltip_text(
            (next_undo != null && next_undo.undo_label != null)
            ? next_undo.undo_label : _("Undo")
        );
        update_senders();

        // Ensure the account is notified that is has changed. This
        // might not be 100% correct, but it's close enough.
        this.account.changed();
    }

    private void update_senders() {
        bool is_movable = (this.senders_list.get_row_at_index(1) != null);
        for (int i = 0; true; i++) {
            unowned var row = this.senders_list.get_row_at_index(i) as EditorRow;
            if (row == null)
                break;
            row.is_movable = is_movable;
        }
    }

    private void update_display_name() {
        // Only update if changed to avoid losing the cursor position
        if (this.display_name_row.text != this.account.display_name) {
            this.display_name_row.text = this.account.display_name;
        }
    }

    private void commit_display_name() {
        string value = this.display_name_row.text.strip();
        if (value == "") {
            value = this.account.primary_mailbox.address;
            this.display_name_row.text = value;
        }

        if (value != this.account.display_name) {
            this.commands.execute.begin(
                new Application.PropertyCommand<string?>(
                    this.account,
                    "label",
                    value,
                    // Translators: Tooltip used to undo changing
                    // the name of an account. The string
                    // substitution is the old name of the
                    // account.
                    _("Change account name back to “%s”").printf(
                        // The command formats this again
                        this.account.display_name.replace("%", "%%")
                    )
                ),
                this.op_cancellable
            );
        }
    }

    private async void commit_signature() {
        // The web view only reports changes after a delay, which is too
        // late if this pane is left right after typing. So always get
        // its content and compare that.
        string? html = yield get_signature_html();
        if (this.signature_html != null &&
            html != null &&
            html != this.signature_html) {
            this.signature_html = html;
            this.commands.execute.begin(
                new SignatureChangedCommand(
                    this.signature_preview, this.account, html
                ),
                this.op_cancellable
            );
        }
    }

    private async string? get_signature_html() {
        try {
            return yield this.signature_preview.get_html();
        } catch (GLib.Error err) {
            warning("Could not get signature: %s", err.message);
            return null;
        }
    }

    private void update_prefetch_period() {
        for (int i = 0; i < this.prefetch_periods.length; i++) {
            if (this.prefetch_periods[i] == this.account.prefetch_period_days) {
                this.email_prefetch_row.selected = i;
            }
        }
    }

    private void on_prefetch_period_changed() {
        int days = this.prefetch_periods[this.email_prefetch_row.selected];
        if (days != this.account.prefetch_period_days) {
            this.commands.execute.begin(
                new Application.PropertyCommand<int>(
                    this.account,
                    "prefetch-period-days",
                    days,
                    // Translators: Tooltip for undoing a change
                    // to the length of time that past email
                    // should be downloaded for an account. The
                    // string substitution is the duration,
                    // e.g. "1 month back".
                    _("Change download period back to: %s").printf(
                        get_prefetch_label(this.account.prefetch_period_days)
                    )
                ),
                this.op_cancellable
            );
        }
    }

    private void update_service_signature() {
        // The account's own signature is always preferred
        bool is_active = (
            this.account.should_use_gmail_api &&
            this.account.use_service_signature &&
            !this.account.use_signature
        );
        this.signature_preview.visible = !is_active;
        this.service_signature_row.active = is_active;
    }

    private void on_service_signature_changed() {
        bool is_active = this.service_signature_row.active;
        if (is_active == this.signature_preview.visible) {
            this.commands.execute.begin(
                new ServiceSignatureCommand(this.account, is_active),
                this.op_cancellable
            );
        }
    }

    private void on_account_changed() {
        update_service_signature();
        update_display_name();
        update_prefetch_period();
    }

    private void on_signature_focus_left() {
        commit_signature.begin();
    }

    private void on_signature_loaded() {
        // Only enable editability after the content has fully loaded to
        // avoid the WebProcess crashing.
        make_signature_editable.begin();
    }

    private async void make_signature_editable() {
        this.signature_html = yield get_signature_html();
        try {
            yield this.signature_preview.set_editable(true, this.op_cancellable);
        } catch (GLib.Error err) {
            warning("Could not make signature editable: %s", err.message);
        }
    }

    private void on_sender_row_activated(Adw.ActionRow activated) {
        var row = (MailboxRow) activated;
        var dialog = new MailboxEditorDialog.for_existing(
            this.account,
            row.mailbox
        );
        dialog.apply.connect((mailbox) => {
            this.commands.execute.begin(
                new UpdateMailboxCommand(row, mailbox),
                this.op_cancellable
            );
        });
        dialog.remove_address.connect(() => {
            this.commands.execute.begin(
                new RemoveMailboxCommand(row),
                this.op_cancellable
            );
        });
        dialog.present(this);
    }

    private void on_sender_row_moved(EditorRow source, int new_position) {
        this.commands.execute.begin(
            new ReorderMailboxCommand(
                (MailboxRow) source,
                new_position,
                this.account,
                this.senders_list
            ),
            this.op_cancellable
        );
    }

    private void on_sender_row_dropped(EditorRow source, EditorRow target) {
        this.commands.execute.begin(
            new ReorderMailboxCommand(
                (MailboxRow) source,
                target.get_index(),
                this.account,
                this.senders_list
            ),
            this.op_cancellable
        );
    }

    [GtkCallback]
    private void on_server_settings_clicked() {
        this.editor.push_pane(new EditorServersPane(this.editor, this.account));
    }

    [GtkCallback]
    private void on_display_name_activated() {
        commit_display_name();
    }

    [GtkCallback]
    private void on_remove_account_activated() {
        confirm_removal.begin();
    }

    private async void confirm_removal() {
        var dialog = new Adw.AlertDialog(
            // Translators: Dialog title for confirming removing an
            // account
            _("Remove Account?"),
            // Translators: Dialog text for confirming removing an
            // account. The string substitution is an email address.
            _("This will remove %s from Geary and delete locally cached email data from your computer. Nothing will be deleted from your service provider.").printf(
                this.account.primary_mailbox.address
            )
        );
        dialog.add_response("cancel", _("_Cancel"));
        dialog.add_response("remove", _("_Remove"));
        dialog.set_response_appearance("remove", DESTRUCTIVE);
        dialog.default_response = "cancel";
        dialog.close_response = "cancel";

        if ((yield dialog.choose(this, null)) == "remove") {
            this.editor.remove_account(this.account);
        }
    }

    [GtkCallback]
    private void on_add_mailbox_clicked() {
        var dialog = new MailboxEditorDialog.for_new(
            this.account, get_default_name()
        );
        dialog.apply.connect((mailbox) => {
            this.commands.execute.begin(
                new AppendMailboxCommand(
                    this.senders_list,
                    new_mailbox_row(mailbox)
                ),
                this.op_cancellable
            );
        });
        dialog.present(this);
    }

}


private class Accounts.MailboxRow : EditorRow {


    public Geary.AccountInformation account { get; construct set; }

    public Geary.RFC822.MailboxAddress mailbox { get; construct set; }


    construct {
        add_suffix(new Gtk.Image.from_icon_name("document-edit-symbolic"));

        this.notify["mailbox"].connect(update);
        update();
    }

    public MailboxRow(Geary.AccountInformation account,
                      Geary.RFC822.MailboxAddress mailbox) {
        Object(account: account, mailbox: mailbox);
    }

    private void update() {
        this.title = GLib.Markup.escape_text(this.mailbox.address.strip());

        string? name = this.mailbox.name;
        if (Geary.String.is_empty_or_whitespace(name)) {
            // Translators: Label used to indicate the user has
            // provided no display name for one of their sender
            // email addresses in their account settings.
            name = _("Name not set");
        }
        this.subtitle = GLib.Markup.escape_text(name);
    }

}


internal class Accounts.AppendMailboxCommand : Application.Command {


    private Gtk.ListBox senders_list;
    private MailboxRow new_row = null;

    private int mailbox_index;


    public AppendMailboxCommand(Gtk.ListBox senders_list, MailboxRow new_row) {
        this.senders_list = senders_list;
        this.new_row = new_row;

        this.mailbox_index = new_row.account.sender_mailboxes.size;

        // Translators: Label used as the undo tooltip after adding an
        // new sender email address to an account. The string
        // substitution is the email address added.
        this.undo_label = _("Remove “%s”").printf(new_row.mailbox.address);
    }

    public async override void execute(GLib.Cancellable? cancellable) {
        this.senders_list.insert(this.new_row, this.mailbox_index);
        this.new_row.account.append_sender(this.new_row.mailbox);
        this.new_row.account.changed();
    }

    public async override void undo(GLib.Cancellable? cancellable) {
        this.senders_list.remove(this.new_row);
        this.new_row.account.remove_sender(this.new_row.mailbox);
        this.new_row.account.changed();
    }

}


internal class Accounts.UpdateMailboxCommand : Application.Command {


    private MailboxRow row;
    private Geary.RFC822.MailboxAddress new_mailbox;

    private Geary.RFC822.MailboxAddress old_mailbox;
    private int mailbox_index;


    public UpdateMailboxCommand(MailboxRow row,
                                Geary.RFC822.MailboxAddress new_mailbox) {
        this.row = row;
        this.new_mailbox = new_mailbox;

        this.old_mailbox = row.mailbox;
        this.mailbox_index =
            row.account.sender_mailboxes.index_of(this.old_mailbox);

        // Translators: Label used as the undo tooltip after editing a
        // sender address for an account. The string substitution is
        // the email address edited.
        this.undo_label = _("Undo changes to “%s”").printf(
            this.old_mailbox.address
        );
    }

    public async override void execute(GLib.Cancellable? cancellable) {
        this.row.mailbox = this.new_mailbox;
        this.row.account.replace_sender(this.mailbox_index, this.new_mailbox);
        this.row.account.changed();
    }

    public async override void undo(GLib.Cancellable? cancellable) {
        this.row.mailbox = this.old_mailbox;
        this.row.account.replace_sender(this.mailbox_index, this.old_mailbox);
        this.row.account.changed();
    }

}


internal class Accounts.ReorderMailboxCommand : Application.Command {


    private MailboxRow source;
    private int source_index;
    private int target_index;

    private Geary.AccountInformation account;
    private Gtk.ListBox list;


    public ReorderMailboxCommand(MailboxRow source,
                                 int target_index,
                                 Geary.AccountInformation account,
                                 Gtk.ListBox list) {
        this.source = source;
        this.source_index = source.get_index();
        this.target_index = target_index;

        this.account = account;
        this.list = list;
    }

    public async override void execute(GLib.Cancellable? cancellable)
        throws GLib.Error {
        move_source(this.target_index);
    }

    public async override void undo(GLib.Cancellable? cancellable)
        throws GLib.Error {
        move_source(this.source_index);
    }

    private void move_source(int destination) {
        this.account.remove_sender(this.source.mailbox);
        this.account.insert_sender(destination, this.source.mailbox);

        this.list.remove(this.source);
        this.list.insert(this.source, destination);

        this.source.grab_focus();
    }

}


internal class Accounts.RemoveMailboxCommand : Application.Command {


    private MailboxRow row;

    private Geary.RFC822.MailboxAddress mailbox;
    private int mailbox_index;
    private Gtk.ListBox list;


    public RemoveMailboxCommand(MailboxRow row) {
        this.row = row;

        this.mailbox = row.mailbox;
        this.mailbox_index =
            row.account.sender_mailboxes.index_of(mailbox);
        this.list = (Gtk.ListBox) row.get_parent();

        // Translators: Label used as the undo tooltip after removing
        // a sender address from an account. The string substitution
        // is the email address edited.
        this.undo_label = _("Add “%s” back").printf(this.mailbox.address);
    }

    public async override void execute(GLib.Cancellable? cancellable) {
        this.list.remove(this.row);
        this.row.account.remove_sender(this.mailbox);
        this.row.account.changed();
    }

    public async override void undo(GLib.Cancellable? cancellable) {
        this.list.insert(this.row, this.mailbox_index);
        this.row.account.insert_sender(this.mailbox_index, this.mailbox);
        this.row.account.changed();
    }

}


internal class Accounts.SignatureChangedCommand : Application.Command {


    private Components.WebView signature_view;
    private Geary.AccountInformation account;

    private string old_value;
    private bool old_enabled;
    private bool old_service_enabled;

    private string new_value;
    private bool new_enabled;


    public SignatureChangedCommand(Components.WebView signature_view,
                                   Geary.AccountInformation account,
                                   string new_value) {
        this.signature_view = signature_view;
        this.account = account;

        this.old_value = Geary.HTML.smart_escape(account.signature);
        this.old_enabled = account.use_signature;
        this.old_service_enabled = account.use_service_signature;

        this.new_value = new_value;
        this.new_enabled = !Geary.String.is_empty_or_whitespace(
            Geary.HTML.html_to_text(new_value)
        );

        // Translators: Label used as the undo tooltip after removing
        // a sender address from an account. The string substitution
        // is the email address edited.
        this.undo_label = _("Undo signature changes");
    }

    public async override void execute(GLib.Cancellable? cancellable)
        throws GLib.Error {
        // After removing the signature there should be none, rather than
        // the one from the service
        update_account_signature(this.new_value, this.new_enabled, false);
    }

    public async override void undo(GLib.Cancellable? cancellable) {
        this.signature_view.load_html(this.old_value);
        update_account_signature(
            this.old_value, this.old_enabled, this.old_service_enabled
        );
    }

    public async override void redo(GLib.Cancellable? cancellable) {
        this.signature_view.load_html(this.new_value);
        update_account_signature(this.new_value, this.new_enabled, false);
    }

    private inline void update_account_signature(string sig,
                                                 bool enabled,
                                                 bool service_enabled) {
        this.account.signature = sig;
        this.account.use_signature = enabled;
        this.account.use_service_signature = service_enabled;
        this.account.changed();
    }

}


internal class Accounts.ServiceSignatureCommand : Application.Command {


    private Geary.AccountInformation account;

    private bool old_service_enabled;
    private bool old_enabled;

    private bool new_service_enabled;
    private bool new_enabled;


    public ServiceSignatureCommand(Geary.AccountInformation account,
                                   bool enable) {
        this.account = account;

        this.old_service_enabled = account.use_service_signature;
        this.old_enabled = account.use_signature;

        this.new_service_enabled = enable;
        this.new_enabled = (
            !enable && !Geary.String.is_empty_or_whitespace(
                Geary.HTML.html_to_text(
                    Geary.HTML.smart_escape(account.signature)
                )
            )
        );

        // Translators: Label used as the undo tooltip after changing
        // whether the signature from Gmail is used for an account
        this.undo_label = _("Undo signature changes");
    }

    public async override void execute(GLib.Cancellable? cancellable)
        throws GLib.Error {
        update_account(this.new_service_enabled, this.new_enabled);
    }

    public async override void undo(GLib.Cancellable? cancellable) {
        update_account(this.old_service_enabled, this.old_enabled);
    }

    private void update_account(bool service_enabled, bool enabled) {
        this.account.use_service_signature = service_enabled;
        this.account.use_signature = enabled;
        this.account.changed();
    }

}
