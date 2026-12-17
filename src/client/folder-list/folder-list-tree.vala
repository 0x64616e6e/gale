/* Copyright 2016 Software Freedom Conservancy Inc.
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later).  See the COPYING file in this distribution.
 */

public class FolderList.Tree : Sidebar.Tree, Geary.BaseInterface {


    private const int ALL_INBOXES_ORDINAL = -3; // First account branch is zero
    private const int INBOX_ORDINAL = -2;
    private const int SEARCH_ORDINAL = -1;


    public signal void folder_selected(Geary.Folder? folder);
    public signal void folder_activated(Geary.Folder? folder);
    /** Fired when an entry for all accounts was selected. */
    public signal void merged_view_selected(Application.MergedView view);
    /** Fired when an entry for all accounts was activated. */
    public signal void merged_view_activated(Application.MergedView view);
    public signal void copy_conversation(Geary.Folder folder);
    public signal void move_conversation(Geary.Folder folder);
    /** Fired when a colour was chosen for a label, null is for none. */
    public signal void label_color_chosen(Geary.AccountSupport.Labels account,
                                          Geary.EmailLabel label,
                                          Geary.EmailLabel.Color? color);

    public Geary.Folder? selected { get ; private set; default = null; }

    /**
     * Where the selected conversations are, if no folder is selected.
     *
     * This is null if they are in folders of several accounts.
     */
    public Geary.Folder? conversations_location { get; set; default = null; }

    private Gee.HashMap<Geary.Account, AccountBranch> account_branches
        = new Gee.HashMap<Geary.Account, AccountBranch>();
    private AllInboxesEntry all_inboxes_entry = new AllInboxesEntry();
    private Sidebar.Branch all_inboxes_branch;
    private InboxesBranch inboxes_branch = new InboxesBranch();
    private SearchBranch? search_branch = null;


    public Tree() {
        base(typeof(ConversationList.View),
             Gdk.DragAction.COPY | Gdk.DragAction.MOVE);
        base_ref();
        this.all_inboxes_branch = new Sidebar.RootOnlyBranch(
            this.all_inboxes_entry
        );
        entry_selected.connect(on_entry_selected);
        entry_activated.connect(on_entry_activated);

        this.visible = true;
    }

    ~Tree() {
        base_unref();
    }

    public void set_has_new(Geary.Folder folder, bool has_new) {
        FolderEntry? entry = get_folder_entry(folder);
        if (entry != null) {
            entry.set_has_new(has_new);
        }

        if (folder.used_as == INBOX &&
            has_branch(inboxes_branch)) {
            entry = inboxes_branch.get_entry_for_account(folder.account);
            if (entry != null) {
                entry.set_has_new(has_new);
            }
            this.all_inboxes_entry.set_has_new(folder, has_new);
        }
    }

    /** Shows or hides the entry for the inboxes of all accounts. */
    public void set_all_inboxes_visible(bool is_visible) {
        if (is_visible && !has_branch(this.all_inboxes_branch)) {
            graft(this.all_inboxes_branch, ALL_INBOXES_ORDINAL);
        } else if (!is_visible && has_branch(this.all_inboxes_branch)) {
            if (is_selected(this.all_inboxes_entry)) {
                unselect_all();
            }
            prune(this.all_inboxes_branch);
        }
    }

    /** Selects the entry for the inboxes of all accounts. */
    public void select_all_inboxes() {
        place_cursor(this.all_inboxes_entry, false);
    }

    private FolderEntry? get_folder_entry(Geary.Folder folder) {
        AccountBranch? account_branch = account_branches.get(folder.account);
        return (account_branch == null ? null :
            account_branch.get_entry_for_path(folder.path));
    }

    public override bool accept_cursor_changed() {
        var parent = get_root() as Application.MainWindow;
        if (parent != null) {
            parent.close_composer.begin(false);
        }
        return true;
    }

    /** Determines if the selected conversations can be dropped on an entry. */
    protected override bool accepts_drop(Sidebar.Entry entry) {
        var folder_entry = entry as FolderEntry;
        Geary.Folder? location = this.selected ?? this.conversations_location;
        return (
            folder_entry != null &&
            location != null &&
            folder_entry.folder != location &&
            folder_entry.folder.account == location.account &&
            !folder_entry.folder.properties.is_local_only &&
            !folder_entry.folder.properties.is_virtual &&
            folder_entry.folder.used_as != DRAFTS
        );
    }

    protected override void drop_received(Sidebar.Entry entry,
                                          Gdk.DragAction action) {
        var folder_entry = entry as FolderEntry;
        if (folder_entry != null) {
            // These say something about a conversation rather than
            // where it is, so it should stay where it was
            bool is_marker = (
                folder_entry.folder.used_as == FLAGGED ||
                folder_entry.folder.used_as == IMPORTANT
            );
            if (action == MOVE && !is_marker) {
                move_conversation(folder_entry.folder);
            } else {
                copy_conversation(folder_entry.folder);
            }
        }
    }

    protected override Gtk.Popover? create_context_menu(Sidebar.Entry entry) {
        var folder_entry = entry as FolderEntry;
        Geary.EmailLabel? label = (
            folder_entry != null ? folder_entry.get_sidebar_label() : null
        );
        if (label == null) {
            return null;
        }

        var actions = new GLib.SimpleActionGroup();
        var change_color = new GLib.SimpleAction("change-color", null);
        change_color.activate.connect(() => show_label_colors(folder_entry));
        actions.add_action(change_color);

        var model = new GLib.Menu();
        /// Translators: Context menu item of a label in the folder list
        model.append(_("Change _Color…"), "label.change-color");
        var menu = new Gtk.PopoverMenu.from_model(model);
        menu.insert_action_group("label", actions);

        // GtkPopoverMenu loses the focus if it wraps around from its
        // only item to the same one
        var keys = new Gtk.EventControllerKey();
        keys.propagation_phase = CAPTURE;
        keys.key_pressed.connect(on_context_menu_key_pressed);
        ((Gtk.Widget) menu).add_controller(keys);
        return menu;
    }

    private bool on_context_menu_key_pressed(Gtk.EventControllerKey keys,
                                             uint keyval,
                                             uint keycode,
                                             Gdk.ModifierType state) {
        return (
            (keyval == Gdk.Key.Up || keyval == Gdk.Key.Down) &&
            keys.widget.get_focus_child() != null
        );
    }

    private void show_label_colors(FolderEntry entry) {
        var account = entry.folder.account as Geary.AccountSupport.Labels;
        Geary.EmailLabel? label = entry.get_sidebar_label();
        if (account != null && label != null) {
            var popover = new Components.LabelColorPopover(
                label, account.list_label_colors()
            );
            popover.color_chosen.connect((color) => {
                    label_color_chosen(account, label, color);
                });
            show_popover(entry, popover);
        }
    }

    private void on_entry_selected(Sidebar.SelectableEntry selectable) {
        AbstractFolderEntry? entry = selectable as AbstractFolderEntry;
        if (entry != null) {
            this.selected = entry.folder;
            folder_selected(entry.folder);
        }
        MergedEntry? merged = selectable as MergedEntry;
        if (merged != null) {
            this.selected = null;
            merged_view_selected(merged.view);
        }
    }

    private void on_entry_activated(Sidebar.SelectableEntry selectable) {
        AbstractFolderEntry? entry = selectable as AbstractFolderEntry;
        if (entry != null) {
            folder_activated(entry.folder);
        }
        MergedEntry? merged = selectable as MergedEntry;
        if (merged != null) {
            merged_view_activated(merged.view);
        }
    }

    public void set_user_folders_root_name(Geary.Account account, string name) {
        if (account_branches.has_key(account))
            account_branches.get(account).user_folder_group.rename(name);
    }

    public void add_folder(Application.FolderContext context) {
        Geary.Folder folder = context.folder;
        Geary.Account account = folder.account;

        if (!account_branches.has_key(account)) {
            this.account_branches.set(account, new AccountBranch(account));
            account.information.notify["ordinal"].connect(on_ordinal_changed);
        }

        var account_branch = this.account_branches.get(account);
        if (!has_branch(account_branch))
            graft(account_branch, account.information.ordinal);

        if (account_branches.size > 1 && !has_branch(inboxes_branch))
            graft(inboxes_branch, INBOX_ORDINAL); // The Inboxes branch comes first.
        if (folder.used_as == INBOX) {
            inboxes_branch.add_inbox(context);
            this.all_inboxes_entry.add_inbox(folder);
        }

        account_branch.add_folder(context);
    }

    public void remove_folder(Application.FolderContext context) {
        Geary.Folder folder = context.folder;
        Geary.Account account = folder.account;

        var account_branch = this.account_branches.get(account);

        // If this is the current folder, unselect it.
        var entry = account_branch.get_entry_for_path(folder.path);

        // if not found or found but not selected, see if the folder is in the Inboxes branch
        if (has_branch(this.inboxes_branch) && (entry == null || !is_selected(entry))) {
            var inbox_entry = this.inboxes_branch.get_entry_for_account(account);
            if (inbox_entry != null && inbox_entry.folder == folder)
                entry = inbox_entry;
        }

        // if found and selected, report nothing is selected in preparation for its removal
        if (entry != null && is_selected(entry)) {
            deselect_folder();
        }

        // if Inbox, remove from inboxes branch, selected or not
        if (folder.used_as == INBOX) {
            inboxes_branch.remove_inbox(account);
            this.all_inboxes_entry.remove_inbox(account);
        }

        account_branch.remove_folder(folder.path);
    }

    public void remove_account(Geary.Account account) {
        account.information.notify["ordinal"].disconnect(on_ordinal_changed);

        // If a folder on this account is selected, unselect it.
        if (this.selected != null &&
            this.selected.account == account) {
            deselect_folder();
        }

        AccountBranch? account_branch = account_branches.get(account);
        if (account_branch != null) {
            if (has_branch(account_branch))
                prune(account_branch);
            account_branches.unset(account);
        }

        inboxes_branch.remove_inbox(account);
        this.all_inboxes_entry.remove_inbox(account);

        if (account_branches.size <= 1 && has_branch(inboxes_branch))
            prune(inboxes_branch);
    }

    public void select_folder(Geary.Folder to_select) {
        if (this.selected != to_select) {
            bool selected = false;
            if (to_select.used_as == INBOX) {
                selected = select_inbox(to_select.account);
            }

            if (!selected) {
                FolderEntry? entry = get_folder_entry(to_select);
                if (entry != null) {
                    place_cursor(entry, false);
                }
            }
        }
    }

    public bool select_inbox(Geary.Account account) {
        if (!has_branch(inboxes_branch))
            return false;

        InboxFolderEntry? entry = inboxes_branch.get_entry_for_account(account);
        if (entry == null)
            return false;

        place_cursor(entry, false);
        return true;
    }

    public void deselect_folder() {
        unselect_all();
        this.selected = null;
        folder_selected(null);
    }

    public void set_search(Geary.Engine engine,
                           Geary.App.SearchFolder search_folder) {
        if (search_branch != null && has_branch(search_branch)) {
            // We already have a search folder.  If it's the same one, just
            // select it.  If it's a new search folder, remove the old one and
            // continue.
            if (search_folder == search_branch.get_search_folder()) {
                place_cursor(search_branch.get_root(), false);
                return;
            } else {
                remove_search();
            }
        }

        search_branch = new SearchBranch(search_folder, engine);
        graft(search_branch, SEARCH_ORDINAL);
        place_cursor(search_branch.get_root(), false);
    }

    /** Shows and selects the entry for searching all accounts. */
    public void set_search_all() {
        if (this.search_branch == null ||
            this.search_branch.get_search_folder() != null) {
            remove_search();
            this.search_branch = new SearchBranch.for_all();
            graft(this.search_branch, SEARCH_ORDINAL);
        }
        place_cursor(this.search_branch.get_root(), false);
    }

    public void remove_search() {
        if (search_branch != null) {
            prune(search_branch);
            search_branch = null;
        }
    }
    private void on_ordinal_changed() {
        if (account_branches.size <= 1)
            return;

        // Remove branches where the ordinal doesn't match the graft position.
        Gee.ArrayList<AccountBranch> branches_to_reorder = new Gee.ArrayList<AccountBranch>();
        foreach (AccountBranch branch in account_branches.values) {
            if (get_position_for_branch(branch) != branch.account.information.ordinal) {
                prune(branch);
                branches_to_reorder.add(branch);
            }
        }

        // Re-add branches with new positions.
        foreach (AccountBranch branch in branches_to_reorder)
            graft(branch, branch.account.information.ordinal);
    }

}
