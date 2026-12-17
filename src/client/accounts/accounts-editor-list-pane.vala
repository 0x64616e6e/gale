/*
 * Copyright 2018-2019 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later).  See the COPYING file in this distribution.
 */

/**
 * An account editor pane for listing all known accounts.
 */
[GtkTemplate (ui = "/org/gnome/Geary/accounts_editor_list_pane.ui")]
internal class Accounts.EditorListPane : Accounts.EditorPane, CommandPane {


    private static int ordinal_sort(Gtk.ListBoxRow a, Gtk.ListBoxRow b) {
        AccountListRow? account_a = a as AccountListRow;
        AccountListRow? account_b = b as AccountListRow;

        if (account_a == null) {
            return (account_b == null) ? 0 : 1;
        } else if (account_b == null) {
            return -1;
        }

        return Geary.AccountInformation.compare_ascending(
            account_a.account, account_b.account
        );
    }


    /** {@inheritDoc} */
    internal override Application.CommandStack commands {
        get; protected set; default = new Application.CommandStack();
    }

    /** {@inheritDoc} */
    internal override bool is_operation_running { get; protected set; default = false; }

    /** {@inheritDoc} */
    internal override Cancellable? op_cancellable {
        get; protected set; default = null;
    }

    internal Manager accounts { get; private set; }

    /** {@inheritDoc} */
    protected override weak Accounts.Editor editor { get; set; }

    [GtkChild] private unowned Gtk.Button add_button;

    [GtkChild] private unowned Gtk.Stack stack;

    [GtkChild] private unowned Adw.StatusPage welcome_page;

    [GtkChild] private unowned ProviderChooser provider_chooser;

    [GtkChild] private unowned Adw.PreferencesPage accounts_page;

    [GtkChild] private unowned Gtk.ListBox accounts_list;

    private Gee.Map<Geary.AccountInformation,EditorEditPane> edit_pane_cache =
        new Gee.HashMap<Geary.AccountInformation,EditorEditPane>();


    static construct {
        typeof(ProviderChooser).ensure();
    }


    public EditorListPane(Editor editor) {
        this.editor = editor;
        this.welcome_page.icon_name = Config.APP_ID;

        // keep our own copy of this so we can disconnect from its signals
        // without worrying about the editor's lifecycle
        this.accounts = editor.accounts;

        this.accounts_list.set_sort_func(ordinal_sort);
        foreach (Geary.AccountInformation account in this.accounts.iterable()) {
            add_account(account, this.accounts.get_status(account));
        }

        this.accounts.account_added.connect(on_account_added);
        this.accounts.account_status_changed.connect(on_account_status_changed);
        this.accounts.account_removed.connect(on_account_removed);

        this.commands.executed.connect(on_execute);
        this.commands.undone.connect(on_undo);
        this.commands.redone.connect(on_execute);
        connect_command_signals();

        this.provider_chooser.provider_chosen.connect(show_new_account_for);
        update_list();
    }

    public override void dispose() {
        this.commands.executed.disconnect(on_execute);
        this.commands.undone.disconnect(on_undo);
        this.commands.redone.disconnect(on_execute);
        disconnect_command_signals();

        this.accounts.account_added.disconnect(on_account_added);
        this.accounts.account_status_changed.disconnect(on_account_status_changed);
        this.accounts.account_removed.disconnect(on_account_removed);

        this.edit_pane_cache.clear();
        base.dispose();
    }

    internal void show_new_account() {
        this.editor.push_pane(new EditorProviderPane(this.editor));
    }

    private void show_new_account_for(Geary.ServiceProvider provider) {
        this.editor.push_pane(new EditorAddPane(this.editor, provider));
    }

    internal void show_existing_account(Geary.AccountInformation account) {
        EditorEditPane? edit_pane = this.edit_pane_cache.get(account);
        if (edit_pane == null) {
            edit_pane = new EditorEditPane(this.editor, account);
            this.edit_pane_cache.set(account, edit_pane);
        }
        this.editor.push_pane(edit_pane);
    }

    /** Removes an account from the list. */
    internal void remove_account(Geary.AccountInformation account) {
        AccountListRow? row = get_account_row(account);
        if (row != null) {
            this.commands.execute.begin(
                new RemoveAccountCommand(account, this.accounts),
                this.op_cancellable
            );
        }
    }

    private void add_account(Geary.AccountInformation account,
                             Manager.Status status) {
        AccountListRow row = new AccountListRow(account, status);
        row.move_to.connect(on_account_row_moved);
        row.dropped.connect(on_editor_row_dropped);
        this.accounts_list.append(row);
    }

    private void update_list() {
        bool is_empty = (this.accounts_list.get_row_at_index(0) == null);
        this.stack.visible_child = is_empty
            ? (Gtk.Widget) this.welcome_page
            : (Gtk.Widget) this.accounts_page;
        this.add_button.visible = !is_empty;

        bool is_movable = (this.accounts_list.get_row_at_index(1) != null);
        for (int i = 0; true; i++) {
            unowned var row = this.accounts_list.get_row_at_index(i) as EditorRow;
            if (row == null)
                break;
            row.is_movable = is_movable;
        }
    }

    private AccountListRow? get_account_row(Geary.AccountInformation account) {
        for (int i = 0; true; i++) {
            unowned var row = this.accounts_list.get_row_at_index(i) as AccountListRow;
            if (row == null)
                break;
            if (row.account == account)
                return row;
        }
        return null;
    }

    private void on_account_added(Geary.AccountInformation account,
                                  Manager.Status status) {
        add_account(account, status);
        update_list();
    }

    private void on_account_status_changed(Geary.AccountInformation account,
                                           Manager.Status status) {
        AccountListRow? row = get_account_row(account);
        if (row != null) {
            row.update_status(status);
        }
    }

    private void on_account_row_moved(EditorRow source, int new_position) {
        this.commands.execute.begin(
            new ReorderAccountCommand(
                (AccountListRow) source, new_position, this.accounts
            ),
            this.op_cancellable
        );
    }

    private void on_editor_row_dropped(EditorRow source, EditorRow target) {
        this.commands.execute.begin(
            new ReorderAccountCommand(
                (AccountListRow) source, target.get_index(), this.accounts
            ),
            this.op_cancellable
        );
    }

    private void on_account_removed(Geary.AccountInformation account) {
        AccountListRow? row = get_account_row(account);
        if (row != null) {
            this.accounts_list.remove(row);
            this.edit_pane_cache.unset(account);
            update_list();
        }
    }

    private void on_execute(Application.Command command) {
        if (command.executed_label != null) {
            var toast = new Adw.Toast(command.executed_label);
            toast.button_label = _("Undo");
            toast.action_name = Action.Edit.prefix(Action.Edit.UNDO);
            if (command.executed_notification_brief)
                toast.timeout = this.editor.application.config.brief_notification_duration;
            this.editor.add_toast(toast);
        }
    }

    private void on_undo(Application.Command command) {
        if (command.undone_label != null) {
            var toast = new Adw.Toast(command.undone_label);
            toast.button_label = _("Redo");
            toast.action_name = Action.Edit.prefix(Action.Edit.REDO);
            this.editor.add_toast(toast);
        }
    }

    [GtkCallback]
    private void on_row_activated(Gtk.ListBoxRow row) {
        unowned var account_row = row as AccountListRow;
        if (account_row == null)
            return;

        Manager manager = this.accounts;
        if (manager.is_goa_account(account_row.account) &&
            manager.get_status(account_row.account) != Manager.Status.ENABLED) {
            // GOA account but it's disabled, so just take people
            // directly to the GOA panel
            this.editor.show_goa_account.begin(
                account_row.account, this.op_cancellable
            );
        } else {
            show_existing_account(account_row.account);
        }
    }

    [GtkCallback]
    private void on_add_button_clicked() {
        show_new_account();
    }
}


private class Accounts.AccountListRow : EditorRow {


    public Geary.AccountInformation account { get; construct set; }

    private Gtk.Image unavailable_icon;


    construct {
        this.title_lines = 1;

        this.unavailable_icon = new Gtk.Image.from_icon_name(
            "dialog-warning-symbolic"
        );
        this.unavailable_icon.visible = false;
        add_suffix(this.unavailable_icon);
        add_suffix(new Gtk.Image.from_icon_name("go-next-symbolic"));

        this.account.changed.connect(on_account_changed);
        update();
    }

    public AccountListRow(Geary.AccountInformation account,
                          Manager.Status status) {
        Object(account: account);
        update_status(status);
    }

    ~AccountListRow() {
        this.account.changed.disconnect(on_account_changed);
    }

    public void update() {
        string name = this.account.display_name;
        if (Geary.String.is_empty(name)) {
            name = account.primary_mailbox.to_address_display("", "");
        }
        this.title = GLib.Markup.escape_text(name);

        string? details = this.account.service_label;
        switch (account.service_provider) {
        case Geary.ServiceProvider.GMAIL:
            details = _("Gmail");
            break;

        case Geary.ServiceProvider.OUTLOOK:
            details = _("Outlook.com");
            break;

        case Geary.ServiceProvider.OTHER:
            // no-op: Use the generated label
            break;
        }
        this.subtitle = GLib.Markup.escape_text(details ?? "");
    }

    public void update_status(Manager.Status status) {
        switch (status) {
        case ENABLED:
            remove_css_class("dimmed");
            this.tooltip_text = null;
            this.unavailable_icon.visible = false;
            break;

        case DISABLED:
            // Translators: Tooltip for accounts that have been
            // loaded but disabled by the user.
            this.tooltip_text = _("This account has been disabled");
            add_css_class("dimmed");
            this.unavailable_icon.visible = true;
            break;

        case UNAVAILABLE:
            // Translators: Tooltip for accounts that have been loaded but
            // because of some error are not able to be used.
            this.tooltip_text = _("This account has encountered a problem and is unavailable");
            add_css_class("dimmed");
            this.unavailable_icon.visible = true;
            break;

        case REMOVED:
            // Nothing to do - account is gone
            break;
        }

    }

    private void on_account_changed() {
        update();
        Gtk.ListBox? parent = get_parent() as Gtk.ListBox;
        if (parent != null) {
            parent.invalidate_sort();
        }
    }

}


internal class Accounts.ReorderAccountCommand : Application.Command {


    private AccountListRow source;
    private int source_index;
    private int target_index;

    private Manager manager;


    public ReorderAccountCommand(AccountListRow source,
                                 int target_index,
                                 Manager manager) {
        this.source = source;
        this.source_index = source.get_index();
        this.target_index = target_index;

        this.manager = manager;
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
        Gee.List<Geary.AccountInformation> accounts =
            this.manager.iterable().to_linked_list();
        accounts.sort(Geary.AccountInformation.compare_ascending);
        accounts.remove(this.source.account);
        accounts.insert(destination, this.source.account);

        int ord = 0;
        foreach (Geary.AccountInformation account in accounts) {
            if (account.ordinal != ord) {
                account.ordinal = ord;
                account.changed();
            }
            ord++;
        }

        this.source.grab_focus();
    }

}


internal class Accounts.RemoveAccountCommand : Application.Command {


    private Geary.AccountInformation account;
    private Manager manager;


    public RemoveAccountCommand(Geary.AccountInformation account,
                                Manager manager) {
        this.account = account;
        this.manager = manager;

        // Translators: Notification shown after removing an
        // account. The string substitution is the name of the
        // account.
        this.executed_label = _("Account “%s” removed").printf(
            account.display_name
        );

        // Translators: Notification shown after removing an account
        // is undone. The string substitution is the name of the
        // account.
        this.undone_label = _("Account “%s” restored").printf(
            account.display_name
        );
    }

    public async override void execute(GLib.Cancellable? cancellable)
        throws GLib.Error {
        yield this.manager.remove_account(this.account, cancellable);
    }

    public async override void undo(GLib.Cancellable? cancellable)
        throws GLib.Error {
        yield this.manager.restore_account(this.account, cancellable);
    }

}
