/*
 * Copyright © 2016 Software Freedom Conservancy Inc.
 * Copyright © 2016, 2019-2021 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Specifies what a main window shows from several accounts, if it does.
 *
 * See docs/all-inboxes-design.md.
 */
public enum Application.MergedView {
    /** Just a single folder, if any. */
    NONE,
    /** The inboxes of all accounts. */
    INBOXES,
    /** Search results from all accounts. */
    SEARCH;
}


[GtkTemplate (ui = "/io/github/dragosboca/Gale/application-main-window.ui")]
public class Application.MainWindow :
    Adw.ApplicationWindow, Gale.BaseInterface {


    // Named actions.
    public const string ACTION_ARCHIVE_CONVERSATION = "archive-conversation";
    public const string ACTION_CONVERSATION_DOWN = "down-conversation";
    public const string ACTION_CANCEL_SELECTION = "cancel-selection";
    public const string ACTION_CONVERSATION_UP = "up-conversation";
    public const string ACTION_DELETE_CONVERSATION = "delete-conversation";
    public const string ACTION_FIND_IN_CONVERSATION = "find-in-conversation";
    public const string ACTION_FIND_NEXT = "find-next";
    public const string ACTION_FIND_PREVIOUS = "find-previous";
    public const string ACTION_FORWARD_CONVERSATION = "forward-conversation";
    public const string ACTION_MARK_AS_READ = "mark-conversation-read";
    public const string ACTION_MARK_AS_STARRED = "mark-conversation-starred";
    public const string ACTION_MARK_AS_UNREAD = "mark-conversation-unread";
    public const string ACTION_MARK_AS_UNSTARRED = "mark-conversation-unstarred";
    public const string ACTION_NEXT_INBOX_CATEGORY = "next-inbox-category";
    public const string ACTION_PREVIOUS_INBOX_CATEGORY = "previous-inbox-category";
    public const string ACTION_REPLY_ALL_CONVERSATION = "reply-all-conversation";
    public const string ACTION_REPLY_CONVERSATION = "reply-conversation";
    public const string ACTION_SEARCH = "search";
    public const string ACTION_SELECT_ALL = "select-all-conversations";
    public const string ACTION_SELECT_ALL_INBOXES = "select-all-inboxes";
    public const string ACTION_SELECT_INBOX = "select-inbox";
    public const string ACTION_SHOW_COPY_MENU = "show-copy-menu";
    public const string ACTION_SHOW_MOVE_MENU = "show-move-menu";
    public const string ACTION_TOGGLE_JUNK = "toggle-conversation-junk";
    public const string ACTION_TRASH_CONVERSATION = "trash-conversation";
    public const string ACTION_ZOOM = "zoom";

    private const ActionEntry[] EDIT_ACTIONS = {
        { Action.Edit.UNDO, on_undo },
        { Action.Edit.REDO, on_redo },
    };

    private const ActionEntry[] WINDOW_ACTIONS = {
        { Action.Window.CLOSE, on_close },
        { Action.Window.SHOW_MENU, on_show_window_menu },

        { ACTION_FIND_IN_CONVERSATION, on_find_in_conversation_action },
        { ACTION_FIND_NEXT, on_find_next_action },
        { ACTION_FIND_PREVIOUS, on_find_previous_action },
        { ACTION_SEARCH, on_search_activated },
        { ACTION_SELECT_ALL, on_select_all },
        { ACTION_CANCEL_SELECTION, on_cancel_selection },
        { ACTION_SELECT_ALL_INBOXES, on_select_all_inboxes },
        { ACTION_SELECT_INBOX, on_select_inbox, "i" },
        { ACTION_NEXT_INBOX_CATEGORY, on_next_inbox_category },
        { ACTION_PREVIOUS_INBOX_CATEGORY, on_previous_inbox_category },

        // Message actions
        { ACTION_REPLY_CONVERSATION, on_reply_conversation },
        { ACTION_REPLY_ALL_CONVERSATION, on_reply_all_conversation },
        { ACTION_FORWARD_CONVERSATION, on_forward_conversation },
        { ACTION_ARCHIVE_CONVERSATION, on_archive_conversation },
        { ACTION_TRASH_CONVERSATION, on_trash_conversation },
        { ACTION_DELETE_CONVERSATION, on_delete_conversation },
        { ACTION_SHOW_COPY_MENU, on_show_copy_menu },
        { ACTION_SHOW_MOVE_MENU, on_show_move_menu },
        { ACTION_CONVERSATION_UP, on_conversation_up },
        { ACTION_CONVERSATION_DOWN, on_conversation_down },
        // Message marking actions
        { ACTION_MARK_AS_READ, on_mark_as_read },
        { ACTION_MARK_AS_UNREAD, on_mark_as_unread },
        { ACTION_MARK_AS_STARRED, on_mark_as_starred },
        { ACTION_MARK_AS_UNSTARRED, on_mark_as_unstarred },
        { ACTION_TOGGLE_JUNK, on_mark_as_junk_toggle },
        // Message viewer
        { ACTION_ZOOM, on_zoom, "s" },
    };

    private const int UPDATE_UI_INTERVAL = 60;

    private const int MIN_CONVERSATION_COUNT = 50;

    // Names of the pages of the window's stacks
    private const string PAGE_WELCOME = "welcome";
    private const string PAGE_MAIL = "mail";
    private const string PAGE_LIST = "list";
    private const string PAGE_LOADING = "loading";
    private const string PAGE_EMPTY_FOLDER = "empty-folder";
    private const string PAGE_EMPTY_SEARCH = "empty-search";
    private const string PAGE_ACTIONS = "actions";
    private const string PAGE_SELECTION = "selection";

    /** The account problems that are shown as a banner. */
    private enum BannerStatus { NONE, OFFLINE, AUTH_PROBLEM, CERT_PROBLEM; }

    public static void add_accelerators(Client owner) {
        for (int i = 1; i <= 9; i++) {
            owner.add_window_accelerators(
                ACTION_SELECT_INBOX+("(%d)".printf(i - 1)), { "<ALT>%d".printf(i) }
            );
        }

        owner.add_window_accelerators(
            ACTION_SELECT_ALL_INBOXES, { "<ALT>0" }
        );

        owner.add_window_accelerators(ACTION_SEARCH, { "<Ctrl>S" });

        // Zoom
        owner.add_window_accelerators(
            ACTION_ZOOM+("('in')"), { "<Ctrl>equal", "<Ctrl>plus" }
        );
        owner.add_window_accelerators(
            ACTION_ZOOM+("('out')"), { "<Ctrl>minus" }
        );
        owner.add_window_accelerators(
            ACTION_ZOOM+("('normal')"), { "<Ctrl>0" }
        );
    }


    private enum ConversationCount {
        NONE, SINGLE, MULTIPLE;

        public static ConversationCount for_size(int size) {
            return (
                size == 0
                ? NONE
                : size == 1
                ? SINGLE
                : MULTIPLE
            );
        }
    }


    /** Returns the window's associated client application instance. */
    public new Client application {
        get { return (Client) base.get_application(); }
        set { base.set_application(value); }
    }

    /**
     * Currently selected account, null if none selected.
     *
     * This is also null when looking at all accounts, see {@link
     * merged_view}.
     */
    public Gale.Account? selected_account { get; private set; default = null; }

    /**
     * Currently selected folder, null if none selected.
     *
     * This is also null when looking at all accounts, see {@link
     * merged_view}.
     */
    public Gale.Folder? selected_folder { get; private set; default = null; }

    /** What is being shown from all accounts instead of a folder. */
    public MergedView merged_view { get; private set; default = NONE; }

    /**
     * The folder that is selected in the folder list, null if none.
     *
     * This is the same as {@link selected_folder} except when that is a
     * category of an inbox. Use this for anything that only depends on
     * which folder is being looked at.
     */
    public Gale.Folder? selected_actual_folder {
        owned get {
            return Gale.InboxCategoryFolder.get_actual_folder(
                this.selected_folder
            );
        }
    }

    /** Conversations for the current folder, null if none selected */
    public Gale.App.ConversationMonitor? conversations {
        get; private set; default = null;
    }

    /** Specifies if the conversation list is currently displayed. */
    public bool is_folder_list_shown {
        get {
            return (
                (!this.outer_view.collapsed || !this.outer_view.show_content)
                &&
                (!this.inner_view.collapsed || !this.inner_view.show_content)
            );
        }
    }

    /** Specifies if the conversation list is currently displayed. */
    public bool is_conversation_list_shown {
        get {
            return (
                (!this.outer_view.collapsed || !this.outer_view.show_content)
                &&
                (!this.inner_view.collapsed || this.inner_view.show_content)
            );
        }
    }

    /** Specifies if the conversation viewer is currently displayed. */
    public bool is_conversation_viewer_shown {
        get {
            return (
                !this.outer_view.collapsed || this.outer_view.show_content
            );
        }
    }

    /** The attachment manager for this window. */
    public AttachmentManager attachments { get; private set; }

    /** Determines if conversations in the selected folder can be trashed. */
    public bool selected_folder_supports_trash {
        get {
            return is_action_supported(Controller.does_folder_support_trash);
        }
    }

    /**
     * Determines if conversations in the selected folder can be labelled.
     *
     * Unlike copying, this is also possible for search results.
     */
    private bool can_label_conversations {
        get {
            Gale.Folder? location = get_location(
                this.conversation_list_view.selected
            );
            return (
                location != null &&
                location.used_as != OUTBOX &&
                location.account is Gale.AccountSupport.Labels
            );
        }
    }

    /** Determines if a composer is currently open in this window. */
    public bool has_composer {
        get {
            return (this.conversation_viewer.current_composer != null);
        }
    }

    /** Specifies if the Shift key is currently being held. */
    public bool is_shift_down { get; private set; default = false; }

    // Used to save/load the window state between sessions.
    public int window_width { get; set; }
    public int window_height { get; set; }

    // Widget descendants
    public FolderList.Tree folder_list { get; private set; default = new FolderList.Tree(); }
    public SearchBar search_bar { get; private set; }
    public ConversationList.View conversation_list_view  { get; private set; }
    public ConversationViewer conversation_viewer { get; private set; }

    public Components.InfoBarStack conversation_list_info_bars {
        get; private set; default = new Components.InfoBarStack(PRIORITY_QUEUE);
    }

    private Components.InboxCategoryBar inbox_category_bar = new Components.InboxCategoryBar();

    private Controller controller;

    private Gee.Set<AccountContext> accounts = new Gee.HashSet<AccountContext>();

    private GLib.SimpleActionGroup edit_actions = new GLib.SimpleActionGroup();

    // Set while updating the conversation list's selection to match
    // the conversations being shown
    private bool is_selecting_conversations = false;

    // Conversations that something is being done to from their row
    // while they are not selected, once for each of these actions
    private Gee.MultiSet<Gale.App.Conversation> unselected_targets =
        new Gee.HashMultiSet<Gale.App.Conversation>();

    // Set when the conversation list should have been focused, but had
    // nothing in it yet
    private bool is_list_focus_pending = false;

    // Set when the search entry should be focused after switching to
    // the page that it is on
    private bool is_search_focus_pending = false;

    // Caches the last non-search folder so it can be re-selected on
    // the search folder closing
    private Gale.Folder? previous_non_search_folder = null;
    private bool was_merged_before_search = false;

    // One for each folder that is part of the merged view
    private Gee.List<Gale.App.ConversationMonitor> merged_monitors =
        new Gee.ArrayList<Gale.App.ConversationMonitor>();

    private Gale.AggregateProgressMonitor progress_monitor = new Gale.AggregateProgressMonitor();

    private GLib.Cancellable action_update_cancellable = new GLib.Cancellable();
    private GLib.Cancellable folder_open = new GLib.Cancellable();

    private Gale.TimeoutManager update_ui_timeout;
    private int64 update_ui_last = 0;

    [GtkChild] private unowned Gtk.ShortcutController conversation_shortcuts;
    [GtkChild] private unowned Gtk.ShortcutController single_key_shortcuts;

    [GtkChild] private unowned Gtk.Stack main_stack;
    [GtkChild] private unowned Adw.StatusPage welcome_page;
    [GtkChild] private unowned Gtk.MenuButton welcome_menu_button;

    [GtkChild] private unowned Gtk.Button compose_button;
    [GtkChild] private unowned Gtk.ToggleButton search_button;
    [GtkChild] private unowned Gtk.ToggleButton selection_button;
    [GtkChild] private unowned Gtk.ToggleButton bottom_search_button;
    [GtkChild] private unowned Gtk.ToggleButton bottom_selection_button;
    [GtkChild] private unowned Gtk.MenuButton app_menu_button;
    [GtkChild] private unowned MonitoredSpinner headerbar_spinner;

    [GtkChild] private unowned Adw.WindowTitle conversation_list_title;

    // Outer and inner split are [[ folder_box | conversation_list ] | conversation_viewer ]
    [GtkChild] private unowned Adw.NavigationSplitView outer_view;
    [GtkChild] private unowned Adw.NavigationSplitView inner_view;

    [GtkChild] private unowned Gtk.ScrolledWindow folder_list_scrolled;

    [GtkChild] private unowned Adw.NavigationPage conversation_list_page;
    [GtkChild] private unowned Adw.ToolbarView conversation_list_toolbar_view;
    [GtkChild] private unowned Gtk.Stack conversation_list_stack;
    [GtkChild] private unowned Adw.StatusPage empty_search_page;
    [GtkChild] private unowned Gtk.Button clear_filters_button;
    [GtkChild] private unowned Adw.StatusPage empty_folder_page;
    [GtkChild] private unowned Adw.Bin conversation_list_bin;
    [GtkChild] private unowned Gtk.Stack conversation_list_bottom_stack;
    [GtkChild] private unowned Components.ConversationActions conversation_list_actions;

    [GtkChild] private unowned Adw.NavigationPage conversation_viewer_page;

    [GtkChild] private unowned Adw.ToastOverlay overlay;

    [GtkChild] private unowned Adw.Banner status_banner;
    [GtkChild] private unowned Components.InfoBarStack info_bars;

    [GtkChild] private unowned Adw.Breakpoint medium_breakpoint;
    [GtkChild] private unowned Adw.Breakpoint narrow_breakpoint;

    private Components.ConversationActions[] folder_conversation_actions = {};

    private BannerStatus banner_status = NONE;
    private bool offline_banner_dismissed = false;
    private Components.ProblemReportInfoBar? service_problem_infobar = null;

    // The toast for the last command, if it is still being shown
    private Adw.Toast? command_toast = null;
    private bool is_closing = false;

    /** Fired when the user requests an account status be retried. */
    public signal void retry_service_problem(Gale.ClientService.Status problem);


    internal MainWindow(Client application) {
        Object(
            application: application,
            show_menubar: false
        );
        base_ref();

        // Keep a ref on the current controller so that even if the
        // application has been shut down, any async tasks that are
        // running (and presumably being cancelled) can still complete
        // without a warning.
        this.controller = application.controller;

        // Create a new group for the window so attachment file
        // choosers (save attachments & composer attach files) do not
        // block other main windows or composers.
        var group = new Gtk.WindowGroup();
        group.add_window(this);

        load_config(application.config);
        Util.Gtk.keep_alert_dialog_focus(this);

        if (Config.PROFILE != Client.PROFILE_RELEASE) {
            add_css_class("devel");
        }

        // Edit actions
        this.edit_actions.add_action_entries(EDIT_ACTIONS, this);
        insert_action_group(Action.Edit.GROUP_NAME, this.edit_actions);

        // Window actions
        add_action_entries(MainWindow.WINDOW_ACTIONS, this);

        setup_layout(application.config);

        update_command_actions();
        update_conversation_actions(NONE);
        on_selection_mode_changed();

        this.attachments = new AttachmentManager(this);

        this.update_ui_timeout = new Gale.TimeoutManager.seconds(
            UPDATE_UI_INTERVAL, on_update_ui_timeout
        );
        this.update_ui_timeout.repetition = FOREVER;

        // Add future and existing accounts to the main window
        this.controller.account_available.connect(
            on_account_available
        );
        this.controller.account_unavailable.connect(
            on_account_unavailable
        );
        foreach (AccountContext context in
                 this.controller.get_account_contexts()) {
            add_account(context);
        }
        this.controller.shared_commands.starting.connect(on_command_starting);
        this.controller.shared_commands.executed.connect(on_command_execute);
        this.controller.shared_commands.undone.connect(on_command_undo);
        this.controller.shared_commands.redone.connect(on_command_redo);
        // Also changes when an account is removed
        this.controller.shared_commands.notify["can-undo"].connect(
            update_command_actions
        );
        this.controller.shared_commands.notify["can-redo"].connect(
            update_command_actions
        );

        this.application.engine.account_available.connect(
            on_engine_accounts_changed
        );
        this.application.engine.account_unavailable.connect(
            on_engine_accounts_changed
        );
        on_engine_accounts_changed();

        add_list_shortcuts(this.folder_list);
        add_list_shortcuts(this.conversation_list_view);

        this.map.connect(() => {
            this.folder_list.grab_focus();
        });
    }

    ~MainWindow() {
        base_unref();
    }

    /** Updates the window's title and headerbar titles. */
    public void update_title() {
        AccountContext? account = get_selected_account_context();
        FolderContext? folder = (
            account != null && this.selected_folder != null
            ? account.get_folder(this.selected_actual_folder)
            : null
        );
        if (this.merged_view != NONE) {
            string name = (
                this.merged_view == INBOXES
                ? Util.I18n.get_all_inboxes_name()
                : _("Search")
            );
            this.title = name;
            this.conversation_list_page.title = name;
            update_conversation_list_title();
            return;
        }
        string title = _("Gale");
        string? account_name = null;
        string? folder_name = null;
        if (account != null && folder != null) {
            account_name = account.account.information.display_name;
            folder_name = folder.display_name;
            /// Translators: Main window title, first string
            /// substitution being the currently selected folder name,
            /// the second being the selected account name.
            title = _("%s — %s").printf(folder_name, account_name);
        }
        this.title = title;
        if (folder_name == null &&
            this.selected_folder != null &&
            this.selected_folder.used_as == SEARCH) {
            // Not known to the account context
            folder_name = Util.I18n.to_folder_display_name(this.selected_folder);
        }
        this.conversation_list_page.title = folder_name ?? _("Conversations");
        update_conversation_list_title();
    }

    private void update_conversation_list_title() {
        string title = this.conversation_list_page.title;
        string subtitle = (
            this.selected_account != null
            ? this.selected_account.information.display_name
            : ""
        );
        if (this.merged_view == SEARCH) {
            /// Translators: Subtitle of the list of search results if all
            /// accounts are being searched
            subtitle = _("All accounts");
        }

        if (this.conversation_list_view != null &&
            this.conversation_list_view.selection_mode_enabled) {
            int count = this.conversation_list_view.selected.size;
            subtitle = title;
            title = (
                count == 0
                /// Translators: Title shown while choosing which
                /// conversations to select
                ? _("Select Conversations")
                /// Translators: Title shown while selecting
                /// conversations, the substitution is their number
                : ngettext("%d Selected", "%d Selected", count).printf(count)
            );
        } else if (this.merged_view == INBOXES) {
            int unread = 0;
            foreach (var monitor in this.merged_monitors) {
                unread += monitor.base_folder.properties.email_unread;
            }
            if (unread > 0) {
                title = _("%s (%d)").printf(title, unread);
            }
        } else if (this.selected_folder != null) {
            // Current folder's name followed by its unread count,
            // i.e. "Inbox (42)" except for Drafts and Outbox, where
            // we show total count
            int count;
            Gale.FolderProperties properties =
                this.selected_actual_folder.properties;
            switch (this.selected_folder.used_as) {
            case DRAFTS:
            case OUTBOX:
                count = properties.email_total;
                break;

            default:
                count = properties.email_unread;
                break;
            }

            if (count > 0) {
                title = _("%s (%d)").printf(title, count);
            }
        }

        this.conversation_list_title.title = title;
        this.conversation_list_title.subtitle = subtitle;
    }

    private void update_main_page() {
        this.main_stack.visible_child_name = (
            this.application.engine.has_accounts ? PAGE_MAIL : PAGE_WELCOME
        );
    }

    private void show_banner(BannerStatus status,
                             string title,
                             string description,
                             string button) {
        this.banner_status = status;
        this.status_banner.title = "%s\n<span weight=\"normal\">%s</span>".printf(
            GLib.Markup.escape_text(title),
            GLib.Markup.escape_text(description)
        );
        this.status_banner.button_label = button;
        this.status_banner.revealed = true;

        if (this.selected_folder == null) {
            // Nothing could be loaded yet, so in a narrow window only
            // the folder list is visible, and that doesn't say why
            this.inner_view.show_content = true;
        }
    }

    private void hide_banner() {
        this.banner_status = NONE;
        this.status_banner.revealed = false;
    }

    /** Updates the window's account status info bars. */
    public void update_account_status(Gale.Account.Status status,
                                      bool has_auth_error,
                                      bool needs_google_sign_in,
                                      bool has_cert_error,
                                      Gale.Account? problem_source) {
        // Only ever show one problem at a time. Offline is primary
        // since nothing else can happen when offline. Service
        // problems are secondary since auth and cert problems can't
        // be resolved when the service isn't talking to the
        // server. Cert problems are tertiary since you can't auth if
        // you can't connect.
        if (status.is_online()) {
            this.offline_banner_dismissed = false;
        }
        if (!status.is_online()) {
            this.info_bars.remove_all();
            if (this.offline_banner_dismissed) {
                hide_banner();
            } else {
                show_banner(
                    OFFLINE,
                    // Translators: A banner's status label
                    _("Working offline"),
                    // Translators: A banner's description label
                    _("You will not be able to send or receive email until re-connected."),
                    // Translators: A banner's button label, hides the banner
                    _("Dismiss")
                );
            }
        } else if (status.has_service_problem()) {
            // This has two actions, so it can't be a banner
            hide_banner();
            Gale.ClientService? service = (
                problem_source.incoming.last_error != null
                ? problem_source.incoming
                : problem_source.outgoing
            );
            this.service_problem_infobar = new Components.ProblemReportInfoBar(
                new Gale.ServiceProblemReport(
                    problem_source.information,
                    service.configuration,
                    service.last_error.thrown
                )
            );
            this.service_problem_infobar.retry.connect(on_service_problem_retry);
            this.info_bars.add(this.service_problem_infobar);
        } else if (has_cert_error) {
            this.info_bars.remove_all();
            show_banner(
                CERT_PROBLEM,
                // Translators: A banner's status label
                _("Security problem"),
                // Translators: A banner's description label
                _("An account has reported an untrusted server."),
                // Translators: A banner's button label, shows the
                // security details for the connection
                _("Check")
            );
        } else if (has_auth_error && needs_google_sign_in) {
            this.info_bars.remove_all();
            show_banner(
                AUTH_PROBLEM,
                // Translators: A banner's status label, shown when an
                // account using the Gmail API needs the user to sign
                // in to Google again
                _("Google sign-in needed"),
                // Translators: A banner's description label
                _("Sign in to Google again to keep receiving and sending email."),
                // Translators: A banner's button label, opens the
                // Google sign-in page in the web browser
                _("Sign In")
            );
        } else if (has_auth_error) {
            this.info_bars.remove_all();
            show_banner(
                AUTH_PROBLEM,
                // Translators: A banner's status label
                _("Login problem"),
                // Translators: A banner's description label
                _("An account has reported an incorrect login or password."),
                // Translators: A banner's button label, asks for the
                // password again
                _("Login")
            );
        } else {
            hide_banner();
            this.info_bars.remove_all();
        }
    }

    /**
     * Selects and open the given folder.
     *
     * If is_interactive is true, the selection is treated as being
     * caused directly by human request (e.g. clicking on a folder in
     * the folder list), as opposed to some side effect.
     */
    public async void select_folder(Gale.Folder? to_select,
                                    bool is_interactive,
                                    bool inhibit_autoselect = false) {
        if (this.selected_folder != to_select || this.merged_view != NONE) {
            bool is_leaving_search = (
                to_select != null &&
                to_select.used_as != SEARCH &&
                this.is_search_shown
            );
            close_selected();
            var cancellable = this.folder_open;

            // With everything disposed of, update existing window
            // state

            select_account(to_select != null ? to_select.account : null);
            this.selected_folder = to_select;
            this.inbox_category_bar.show_folder(to_select);

            // Ensure that the folder is selected in the UI if
            // this was called by something other than the
            // selection changed callback. That will check to
            // ensure that we're not setting it again.
            if (to_select != null) {
                // Prefer the inboxes branch if it is a thing, but
                // only for non-interactive calls
                if (is_interactive ||
                    (to_select.used_as != INBOX ||
                     !this.folder_list.select_inbox(to_select.account))) {
                    this.folder_list.select_folder(this.selected_actual_folder);
                }
            } else {
                this.folder_list.deselect_folder();
            }

            update_for_selected();

            debug("Folder selected: %s",
                  (to_select != null) ? to_select.to_string() : "(null)");

            // Finally, hook up the new folder if any and start
            // loading conversations.

            if (to_select != null) {
                this.progress_monitor.add(to_select.opening_monitor);
                this.selected_actual_folder.properties.notify.connect(update_headerbar);

                this.conversations = new_conversation_monitor(to_select);
                this.progress_monitor.add(this.conversations.progress_monitor);

                if (inhibit_autoselect) {
                    this.conversation_list_view.inhibit_next_autoselect();
                }
                this.conversation_list_view.set_monitor(this.conversations);
                if (is_leaving_search) {
                    close_search_bar();
                }

                yield open_conversation_monitor(this.conversations, cancellable);
                yield this.controller.process_pending_composers();
            }
        }

        this.outer_view.show_content = false;
        this.inner_view.show_content = true;
        update_headerbar();
    }

    /**
     * Shows something from all accounts instead of a single folder.
     *
     * See {@link select_folder} about the parameters.
     */
    public async void select_merged_view(MergedView to_select,
                                         bool inhibit_autoselect = false)
        requires (to_select != NONE) {
        if (this.merged_view != to_select) {
            bool is_leaving_search = (
                to_select != SEARCH && this.is_search_shown
            );
            close_selected();

            select_account(null);
            this.merged_view = to_select;
            update_search_accounts();
            this.inbox_category_bar.show_folder(null);
            if (to_select == INBOXES) {
                this.folder_list.select_all_inboxes();
            } else {
                this.folder_list.set_search_all();
            }

            if (inhibit_autoselect) {
                this.conversation_list_view.inhibit_next_autoselect();
            }
            this.conversation_list_view.set_merged_monitors();
            update_for_selected();
            debug("Merged view selected: %s", to_select.to_string());

            update_merged_monitors();
            if (is_leaving_search) {
                close_search_bar();
            }

            yield this.controller.process_pending_composers();
        }

        this.outer_view.show_content = false;
        this.inner_view.show_content = true;
        update_headerbar();
    }

    /**
     * Closes the search bar after something else was selected.
     *
     * Otherwise the filters would seem to apply to that. It stays open if
     * the query was only deleted to enter another one.
     */
    private void close_search_bar() {
        if (this.search_bar.entry.text != "") {
            this.search_bar.search_mode_enabled = false;
        }
    }

    /** Determines if a folder is selected or part of the merged view. */
    public bool shows_folder(Gale.Folder folder) {
        return (
            this.selected_folder == folder ||
            this.selected_actual_folder == folder ||
            get_merged_monitor(folder) != null
        );
    }

    /** Closes whatever is being shown, so something else can be. */
    private void close_selected() {
        // Cancel any existing folder loading
        this.folder_open.cancel();
        this.folder_open = new GLib.Cancellable();

        this.conversation_list_view.selection_mode_enabled = false;

        // Dispose of all existing objects for the currently
        // selected model.

        if (this.selected_folder != null) {
            this.progress_monitor.remove(this.selected_folder.opening_monitor);
            this.selected_actual_folder.properties.notify.disconnect(update_headerbar);
            this.selected_folder = null;
        }
        if (this.conversations != null) {
            this.progress_monitor.remove(this.conversations.progress_monitor);
            close_conversation_monitor(this.conversations);
            this.conversations = null;
            this.conversation_list_view.set_monitor(null);
        }
        if (this.merged_view != NONE) {
            this.merged_view = NONE;
            this.conversation_list_view.set_monitor(null);
            foreach (var monitor in this.merged_monitors) {
                close_merged_monitor(monitor);
            }
            this.merged_monitors.clear();
            this.folder_list.conversations_location = null;
        }

        this.conversation_list_info_bars.remove_all();
    }

    /** Updates the window after something else was selected. */
    private void update_for_selected() {
        update_title();
        update_command_actions();
        update_conversation_actions(NONE);
        update_trash_action();

        this.conversation_viewer.show_loading();
        this.conversation_viewer.headerbar.show_title = false;
        this.conversation_list_stack.visible_child_name = PAGE_LIST;
        this.empty_folder_page.description = (
            this.merged_view == NONE
            ? _("This folder does not contain any conversations.")
            /// Translators: Sub-title label for placeholder when no
            /// conversations exist in the inboxes of all accounts
            : _("The inboxes of all accounts are empty.")
        );
        this.selection_button.sensitive = true;
        this.bottom_selection_button.sensitive = true;
    }

    private Gale.App.ConversationMonitor
        new_conversation_monitor(Gale.Folder folder) {
        return new Gale.App.ConversationMonitor(
            folder,
            // Include fields for the conversation viewer as well so
            // conversations can be displayed without having to go
            // back to the db
            ConversationList.View.REQUIRED_FIELDS |
            ConversationListBox.REQUIRED_FIELDS |
            ConversationEmail.REQUIRED_FOR_CONSTRUCT,
            MIN_CONVERSATION_COUNT
        );
    }

    private Gale.App.ConversationMonitor?
        get_merged_monitor(Gale.Folder folder) {
        return Gale.traverse(this.merged_monitors).first_matching(
            (monitor) => monitor.base_folder == folder
        );
    }

    /**
     * Adds and removes folders of the merged view as needed.
     *
     * Call this when an account or its inbox has come or gone.
     */
    private void update_merged_monitors(AccountContext? removed = null) {
        if (this.merged_view == NONE) {
            return;
        }

        bool is_awaiting = false;
        var folders = new Gee.LinkedList<Gale.Folder>();
        foreach (var context in this.accounts) {
            if (context != removed) {
                Gale.Folder? folder = (
                    this.merged_view == INBOXES ? context.inbox : context.search
                );
                if (folder != null) {
                    folders.add(folder);
                } else {
                    is_awaiting = true;
                }
            }
        }

        foreach (var monitor in this.merged_monitors.to_array()) {
            if (!folders.remove(monitor.base_folder)) {
                this.merged_monitors.remove(monitor);
                this.conversation_list_view.remove_merged_monitor(monitor);
                close_merged_monitor(monitor);
            }
        }
        // Just those that are new are left. All need to be known to the
        // list before any of them starts.
        var added = new Gee.LinkedList<Gale.App.ConversationMonitor>();
        foreach (var folder in folders) {
            var monitor = new_conversation_monitor(folder);
            this.merged_monitors.add(monitor);
            added.add(monitor);
            this.progress_monitor.add(folder.opening_monitor);
            this.progress_monitor.add(monitor.progress_monitor);
            folder.properties.notify.connect(update_headerbar);
            this.conversation_list_view.add_merged_monitor(monitor);
        }
        this.conversation_list_view.set_awaiting_monitors(is_awaiting);
        foreach (var monitor in added) {
            open_conversation_monitor.begin(monitor, this.folder_open);
        }
        update_headerbar();
        update_trash_action();
        update_conversation_actions(
            ConversationCount.for_size(this.conversation_list_view.selected.size)
        );
    }

    private void close_merged_monitor(Gale.App.ConversationMonitor monitor) {
        Gale.Folder folder = monitor.base_folder;
        this.progress_monitor.remove(folder.opening_monitor);
        this.progress_monitor.remove(monitor.progress_monitor);
        folder.properties.notify.disconnect(update_headerbar);
        close_conversation_monitor(monitor);
    }

    /**
     * Returns the folder that conversations being shown are in.
     *
     * When looking at all accounts, this is null if there are none or if
     * these are in different ones. Commands can deal with the latter.
     */
    private Gale.Folder?
        get_location(Gee.Collection<Gale.App.Conversation> conversations) {
        if (this.merged_view == NONE) {
            return this.selected_folder;
        }
        Gale.Folder? location = null;
        foreach (var conversation in conversations) {
            if (location == null) {
                location = conversation.base_folder;
            } else if (location != conversation.base_folder) {
                return null;
            }
        }
        return location;
    }

    /** Returns the folder that the selected conversations are in. */
    private Gale.Folder? get_selected_location() {
        return get_location(this.conversation_list_view.selected);
    }

    private Gale.Account? get_location_account(Gale.Folder? location) {
        return location != null ? location.account : null;
    }

    /**
     * Returns the folders of all selected conversations.
     *
     * If there are none, then it is all those that are being shown.
     */
    private Gee.Collection<Gale.Folder> get_action_folders() {
        var folders = new Gee.HashSet<Gale.Folder>();
        if (this.selected_folder != null) {
            folders.add(this.selected_folder);
        } else if (this.merged_view != NONE) {
            foreach (var conversation in this.conversation_list_view.selected) {
                folders.add(conversation.base_folder);
            }
            if (folders.is_empty) {
                foreach (var monitor in this.merged_monitors) {
                    folders.add(monitor.base_folder);
                }
            }
        }
        return folders;
    }

    /** Determines if something can be done for all selected conversations. */
    private bool is_action_supported(Gee.Predicate<Gale.Folder> is_supported) {
        var folders = get_action_folders();
        bool is_supported_by_all = !folders.is_empty;
        foreach (var folder in folders) {
            is_supported_by_all &= is_supported(folder);
        }
        return is_supported_by_all;
    }

    private static bool is_marking_supported(Gale.Folder folder) {
        // Search results may be from any folder, but can still be marked
        return (
            folder is Gale.FolderSupport.Mark || folder.used_as == SEARCH
        );
    }

    /** Selects the given account, folder and conversations. */
    public async void show_conversations(Gale.Folder location,
                                         Gee.Collection<Gale.App.Conversation> to_show,
                                         bool is_interactive) {
        bool show_viewer = is_interactive || this.is_conversation_viewer_shown;
        yield select_location(location, is_interactive);
        // The folder may have changed again by the type the async
        // call returns, so only continue if still current
        if (shows_folder(location) && show_viewer) {
            this.outer_view.show_content = true;

            // Since conversation ids don't persist between
            // conversation monitor instances, need to load
            // conversations based on their messages.
            var latest_email = new Gee.HashSet<Gale.EmailIdentifier>();
            foreach (var stale in to_show) {
                Gale.Email? first = stale.get_latest_recv_email(IN_FOLDER);
                if (first != null) {
                    latest_email.add(first.id);
                }
            }
            var loaded = yield load_conversations_for_email(
                location, latest_email
            );
            if (!loaded.is_empty) {
                yield select_conversations(
                    loaded,
                    Gee.Collection.empty<Gale.EmailIdentifier>(),
                    is_interactive
                );
            }
        }
    }

    /** Selects conversations that a command was applied to together. */
    private async void show_merged_conversations(GroupedEmailCommand command) {
        bool show_viewer = this.is_conversation_viewer_shown;
        yield select_merged_view(INBOXES, this.merged_view != INBOXES);
        if (show_viewer) {
            var loaded = new Gee.HashSet<Gale.App.Conversation>();
            foreach (var part in command.commands) {
                loaded.add_all(
                    yield load_conversations_for_email(part.location, part.email)
                );
            }
            if (this.merged_view == INBOXES && !loaded.is_empty) {
                this.outer_view.show_content = true;
                yield select_conversations(
                    loaded,
                    Gee.Collection.empty<Gale.EmailIdentifier>(),
                    false
                );
            }
        }
    }

    /**
     * Selects a folder unless it is already part of what is shown.
     *
     * Conversations from it should be selected next.
     */
    private async void select_location(Gale.Folder location,
                                       bool is_interactive) {
        if (this.merged_view != NONE && shows_folder(location)) {
            yield select_merged_view(this.merged_view);
        } else {
            yield select_folder(
                location, is_interactive, location != this.selected_folder
            );
        }
    }

    /** Selects the given account, folder and email. */
    public async void show_email(Gale.Folder folder,
                                 Gee.Collection<Gale.EmailIdentifier> to_show,
                                 bool is_interactive) {
        Gale.Folder location = folder;
        var category = this.selected_folder as Gale.InboxCategoryFolder;
        if (category != null && category.inbox == folder) {
            // Stay in the current category of the inbox if possible
            try {
                var found = yield category.contains_identifiers(to_show);
                if (found.size == to_show.size) {
                    location = category;
                }
            } catch (GLib.Error err) {
                debug("Error looking for email in category: %s", err.message);
            }
        }
        bool show_viewer = is_interactive || this.is_conversation_viewer_shown;
        yield select_location(location, is_interactive);
        // The folder may have changed again by the type the async
        // call returns, so only continue if still current
        if (shows_folder(location) && show_viewer) {
            var loaded = yield load_conversations_for_email(location, to_show);

            this.outer_view.show_content = true;
            if (loaded.size == 1) {
                // A single conversation was loaded, so ensure we
                // scroll to the email in the conversation.
                Gale.App.Conversation? target = Gale.Collection.first(loaded);
                ConversationListBox? current_list =
                    this.conversation_viewer.current_list;
                if (current_list != null &&
                    current_list.conversation == target) {
                    // The target conversation is already loaded, just
                    // scroll to the messages.
                    //
                    // XXX this is actually racy, since the view may
                    // still be in the middle of loading the messages
                    // obtained from the conversation monitor when
                    // this call is made.
                    current_list.scroll_to_messages(to_show);
                } else {
                    // The target conversation is not loaded, select
                    // it and scroll to the messages.
                    yield select_conversations(loaded, to_show, is_interactive);
                }
            } else if (!loaded.is_empty) {
                // Multiple conversations found, just select those
                yield select_conversations(
                    loaded,
                    Gee.Collection.empty<Gale.EmailIdentifier>(),
                    is_interactive
                );
            }
        }
    }

    /** Shows the appropriate window menu, if any. */
    public void show_window_menu() {
        if (this.main_stack.visible_child_name == PAGE_WELCOME) {
            this.welcome_menu_button.active = true;
            return;
        }
        this.outer_view.show_content = false;
        this.inner_view.show_content = false;
        this.app_menu_button.active = true;
    }

    /** Displays and focuses the search bar for the window. */
    public void show_search_bar(string? text = null) {
        this.is_search_focus_pending = (
            this.outer_view.collapsed && !this.is_conversation_list_shown
        );
        this.outer_view.show_content = false;
        this.inner_view.show_content = true;

        this.search_bar.start_search();
        if (text != null) {
            this.search_bar.entry.text = text;
        }
    }

    /** Displays an infobar in the window. */
    public void show_info_bar(Components.InfoBar info_bar) {
        if (!this.info_bars.has_current) {
            this.info_bars.add(info_bar);
        }
    }

    /**
     * Displays a composer in the window if possible, else in a new window.
     */
    internal void show_composer(Composer.Widget composer) {
        if (this.has_composer) {
            composer.detach(this.application);
        } else {
            // See if the currently displayed conversation contains
            // any of the composer's referred emails (preferring the
            // latest), and if so add it inline, otherwise add it full
            // paned.
            Gale.Email? latest_referred = null;
            if (this.conversation_viewer.current_list != null) {
                Gee.Collection<Gale.EmailIdentifier>? referrants =
                    composer.get_referred_ids();
                Gale.App.Conversation selected =
                    this.conversation_viewer.current_list.conversation;
                // Email of other accounts may have equal identifiers
                if (selected.base_folder.account ==
                    composer.sender_context.account) {
                    latest_referred = selected.get_emails(
                        RECV_DATE_DESCENDING
                    ).first_match(
                        (email) => email.id in referrants
                    );
                }
            }

            if (latest_referred != null) {
                this.conversation_viewer.do_compose_embedded(
                    composer, latest_referred
                );
            } else {
                this.conversation_viewer.do_compose(composer);
            }
            // Show the correct view
            this.outer_view.show_content = true;
        }
    }

    /**
     * Closes any open composers, after prompting the user if requested.
     *
     * Returns true if none were open or the user approved closing
     * them.
     */
    internal async bool close_composer(bool should_prompt,
                                       bool is_shutdown = false) {
        bool closed = true;
        Composer.Widget? composer = this.conversation_viewer.current_composer;
        if (composer != null &&
            (yield composer.conditional_close(should_prompt, is_shutdown)) == CANCELLED) {
            closed = false;
        }
        return closed;
    }

    internal void start_search(string query_text, bool is_interactive) {
        if (this.merged_view != NONE) {
            start_merged_search(query_text);
            return;
        }
        var context = get_selected_account_context();
        if (context != null) {
            // If the current folder is not the search folder, save it
            // so it can be re-selected later when search is closed
            if (this.previous_non_search_folder == null &&
                this.selected_folder != null &&
                this.selected_folder.used_as != SEARCH) {
                this.previous_non_search_folder = this.selected_folder;
            }

            try {
                var query = new_search_query(context, query_text);
                if (query == null) {
                    return;
                }
                this.folder_list.set_search(
                    this.application.engine, context.search
                );
                this.conversation_list_view.search_changed();
                context.search.update_query(query);
            } catch (GLib.Error error) {
                handle_error(context.account.information, error);
            }
        }
    }

    /** Searches all accounts. */
    private void start_merged_search(string query_text) {
        var queries = new Gee.HashMap<AccountContext,Gale.SearchQuery>();
        foreach (var context in this.accounts) {
            try {
                var query = new_search_query(context, query_text);
                if (query != null) {
                    queries.set(context, query);
                }
            } catch (GLib.Error error) {
                handle_error(context.account.information, error);
            }
        }
        if (queries.is_empty) {
            return;
        }

        if (this.merged_view == INBOXES) {
            this.was_merged_before_search = true;
            this.previous_non_search_folder = null;
        }
        this.conversation_list_view.search_changed();
        this.select_merged_view.begin(SEARCH);
        foreach (var context in this.accounts) {
            if (queries.has_key(context) && context.account.is_open()) {
                context.search.update_query(queries.get(context));
            }
        }
    }

    /**
     * Searches again if accounts or folders have been added meanwhile.
     *
     * This does nothing for accounts where that doesn't change anything.
     */
    private void update_search_queries() {
        if (this.merged_view != SEARCH) {
            return;
        }
        foreach (var context in this.accounts) {
            if (!context.account.is_open()) {
                // Done once it has its folders
                continue;
            }
            try {
                var query = new_search_query(
                    context, this.search_bar.entry.text
                );
                if (query != null) {
                    context.search.update_query(query);
                }
            } catch (GLib.Error error) {
                handle_error(context.account.information, error);
            }
        }
    }

    /**
     * Returns a query for an account, or null if it is empty.
     *
     * That is so if there is nothing to look for yet, such as when
     * typing the name of an operator.
     */
    private Gale.SearchQuery? new_search_query(AccountContext context,
                                                string query_text)
        throws GLib.Error {
        var expr_factory = new Util.Email.SearchExpressionFactory(
            this.application.config.get_search_strategy(),
            context.account.information,
            context.account
        );
        var expression = expr_factory.parse_query(query_text);
        return (
            !expression.is_empty
            ? context.account.new_search_query(expression, query_text)
            : null
        );
    }

    internal void stop_search(bool is_interactive) {
        // If the search folder is current selected, deselect and
        // re-select any previously selected folder
        bool was_merged = this.was_merged_before_search;
        this.was_merged_before_search = false;
        if (this.merged_view == INBOXES) {
            // Never left
        } else if (was_merged &&
                   this.merged_view == SEARCH &&
                   this.can_merge_accounts) {
            this.previous_non_search_folder = null;
            this.select_merged_view.begin(INBOXES);
        } else if (this.selected_folder == null ||
                   this.selected_folder.used_as == SEARCH) {
            var to_select = this.previous_non_search_folder;
            if (to_select == null) {
                var account = get_selected_account_context();
                if (account != null) {
                    to_select = get_preferred_folder(account.inbox);
                }

            }
            if (to_select != null) {
                this.select_folder.begin(
                    to_select, is_interactive
                );
            } else {
                select_first_inbox(is_interactive);
            }
        }
        // Another folder may have been selected since then
        this.previous_non_search_folder = null;
        this.folder_list.remove_search();

        foreach (var context in this.controller.get_account_contexts()) {
            context.search.clear_query();
        }
    }

    internal bool select_first_inbox(bool is_interactive) {
        if (this.application.config.all_inboxes && this.can_merge_accounts) {
            this.select_merged_view.begin(INBOXES);
            return true;
        }
        bool success = false;
        Gale.Folder? inbox = get_preferred_folder(get_first_inbox());
        if (inbox != null) {
            this.select_folder.begin(inbox, is_interactive);
            success = true;
        }
        return success;
    }

    private void add_account(AccountContext to_add) {
        if (!this.accounts.contains(to_add)) {
            this.folder_list.set_user_folders_root_name(
                to_add.account, _("Labels")
            );

            this.progress_monitor.add(to_add.account.background_progress);
            Gale.Smtp.ClientService? smtp = (
                to_add.account.outgoing as Gale.Smtp.ClientService
            );
            if (smtp != null) {
                this.progress_monitor.add(smtp.sending_monitor);
            }

            to_add.folders_available.connect(on_folders_available);
            to_add.folders_unavailable.connect(on_folders_unavailable);
            to_add.commands.starting.connect(on_command_starting);
            to_add.commands.executed.connect(on_command_execute);
            to_add.commands.undone.connect(on_command_undo);
            to_add.commands.redone.connect(on_command_redo);

            // Sort the folders so FolderListTree adds them all
            // correctly
            var added = new Gee.TreeSet<FolderContext>();
            added.add_all(to_add.get_folders());

            add_folders(added);
            this.accounts.add(to_add);
            update_search_accounts();
            update_merged_monitors();
            update_search_queries();
        }
    }

    /**
     * Removes the given account from the main window.
     *
     * If `to_select` is not null, the given folder will be selected,
     * otherwise no folder will be.
     */
    private async void remove_account(AccountContext to_remove,
                                      Gale.Folder? to_select) {
        if (this.accounts.contains(to_remove)) {
            // Explicitly unset the selected folder if it belongs to the
            // account so we block until it's gone. This also clears the
            // previous search folder, so it won't try to re-load that
            // that when the account is gone.
            if (this.selected_folder != null &&
                this.selected_folder.account == to_remove.account) {
                bool is_account_search_active = (
                    this.selected_folder.used_as == SEARCH
                );

                yield select_folder(to_select, false);

                if (is_account_search_active) {
                    this.search_bar.entry.text = "";
                    this.search_bar.search_mode_enabled = false;
                }
            }

            if (this.previous_non_search_folder != null &&
                this.previous_non_search_folder.account == to_remove.account) {
                this.previous_non_search_folder = null;
            }

            if (this.merged_view != NONE) {
                if (this.accounts.size > 2 || to_select == null) {
                    update_merged_monitors(to_remove);
                } else {
                    // There's just one left
                    bool is_search_active = (this.merged_view == SEARCH);
                    yield select_folder(get_preferred_folder(to_select), false);
                    if (is_search_active) {
                        this.search_bar.entry.text = "";
                        this.search_bar.search_mode_enabled = false;
                    }
                }
            }

            to_remove.commands.starting.disconnect(on_command_starting);
            to_remove.commands.executed.disconnect(on_command_execute);
            to_remove.commands.undone.disconnect(on_command_undo);
            to_remove.commands.redone.disconnect(on_command_redo);
            to_remove.folders_available.disconnect(on_folders_available);
            to_remove.folders_unavailable.disconnect(on_folders_unavailable);

            this.progress_monitor.remove(to_remove.account.background_progress);
            Gale.Smtp.ClientService? smtp = (
                to_remove.account.outgoing as Gale.Smtp.ClientService
            );
            if (smtp != null) {
                this.progress_monitor.remove(smtp.sending_monitor);
            }

            // Finally, remove the account and its folders
            remove_folders(to_remove.get_folders(), false);
            this.folder_list.remove_account(to_remove.account);
            this.accounts.remove(to_remove);
            update_search_accounts();
        }
    }

    /** Adds a folder to the window. */
    private void add_folders(Gee.Collection<FolderContext> to_add) {
        // Build map between path and display name for
        // special directories
        var map = new Gee.HashMap<string,string>();
        foreach (var context in to_add) {
            var folder = context.folder;
            if (folder.used_as == Gale.Folder.SpecialUse.NONE)
                continue;
            map.set(
                folder.path.to_string().substring(1),
                context.display_name
            );
        }
        foreach (var context in to_add) {
            this.folder_list.add_folder(context);
            context.folder.use_changed.connect(on_use_changed);
        }
        update_merged_monitors();
    }

    /** Removes a folder from the window. */
    private void remove_folders(Gee.Collection<FolderContext> to_remove,
                                bool update_selecton) {
        foreach (var context in to_remove) {
            Gale.Folder folder = context.folder;
            if (this.selected_actual_folder == folder) {
                var account = get_selected_account_context();
                if (account != null) {
                    this.select_folder.begin(account.inbox, true);
                }
            }

            folder.use_changed.disconnect(on_use_changed);
            this.folder_list.remove_folder(context);
        }
    }

    /** Determines if the results of a search are shown. */
    private bool is_search_shown {
        get {
            return (
                this.merged_view == SEARCH ||
                (this.selected_folder != null &&
                 this.selected_folder.used_as == SEARCH)
            );
        }
    }

    /** Determines if there are several accounts to be shown together. */
    private bool can_merge_accounts {
        get { return this.application.engine.accounts_count > 1; }
    }

    private AccountContext? get_selected_account_context() {
        AccountContext? context = null;
        if (this.selected_account != null) {
            context = this.controller.get_context_for_account(
                this.selected_account.information
            );
        }
        return context;
    }

    private Gale.Folder? get_first_inbox() {
        Gale.Folder? inbox = null;
        try {
            Gale.Account? first = Gale.Collection.first<Gale.Account>(
                this.application.engine.get_accounts()
            );
            if (first != null) {
                inbox = first.get_special_folder(INBOX);
            }
        } catch (GLib.Error error) {
            debug("Error getting inbox for first account");
        }
        return inbox;
    }

    /**
     * Returns the part of a folder that should be shown when opened.
     *
     * For an inbox, this is the category that was last chosen for its
     * account. Any other folder is returned as it is.
     */
    private Gale.Folder? get_preferred_folder(Gale.Folder? folder) {
        if (folder == null || folder.used_as != INBOX) {
            return folder;
        }
        if (this.selected_actual_folder == folder) {
            // Already open
            return this.selected_folder;
        }
        string? id = this.application.config.get_inbox_category(
            folder.account.information.id
        );
        if (id != null) {
            foreach (var category in
                     Components.InboxCategoryBar.list_categories(folder.account)) {
                if (Components.InboxCategoryBar.get_category_id(category.category) == id) {
                    return category;
                }
            }
        }
        return folder;
    }

    private void load_config(Configuration config) {
        // This code both loads AND saves the pane positions with live updating. This is more
        // resilient against crashes because the value in dconf changes *immediately*, and
        // stays saved in the event of a crash.
        config.bind(Configuration.WINDOW_WIDTH_KEY, this, "window-width");
        config.bind(Configuration.WINDOW_HEIGHT_KEY, this, "window-height");
        config.bind(Configuration.WINDOW_MAXIMIZE_KEY, this, "maximized");
        set_default_size(this.window_width, this.window_height);
    }

    public override bool close_request() {
        if (!this.is_closing) {
            this.is_closing = true;
            this.close_composer.begin(true, false, (obj, res) => {
                if (this.close_composer.end(res)) {
                    this.window_width = this.default_width;
                    this.window_height = this.default_height;

                    if (this.application != null) {
                        this.controller.account_available.disconnect(
                            on_account_available
                        );
                        this.controller.account_unavailable.disconnect(
                            on_account_unavailable
                        );
                        this.application.engine.account_available.disconnect(
                            on_engine_accounts_changed
                        );
                        this.application.engine.account_unavailable.disconnect(
                            on_engine_accounts_changed
                        );
                    }
                    this.update_ui_timeout.reset();

                    this.sensitive = false;
                    this.select_folder.begin(
                        null,
                        false,
                        true,
                        (obj, res) => {
                            this.select_folder.end(res);
                            destroy();
                        }
                    );
                } else {
                    this.is_closing = false;
                }
            });
        }
        return Gdk.EVENT_STOP;
    }

    public void add_toast(Adw.Toast toast) {
        // May have names in it, such as that of a label
        toast.use_markup = false;
        Util.Gtk.wrap_toast_title(toast, this.overlay);
        this.overlay.add_toast(toast);
    }

    private void setup_layout(Configuration config) {
        this.notify["has-toplevel-focus"].connect(on_has_toplevel_focus);
        this.notify["focus-widget"].connect(update_shortcuts);
        this.notify["visible-dialog"].connect(update_shortcuts);
        config.notify[Configuration.SINGLE_KEY_SHORTCUTS].connect(
            update_shortcuts
        );
        update_shortcuts();

        this.welcome_page.icon_name = Config.APP_ID;

        // Search bar
        this.search_bar = new SearchBar(
            this.application.engine, this.application.config
        );
        this.search_bar.search_text_changed.connect(on_search);
        this.search_bar.focus_results.connect(on_focus_results);
        this.search_bar.notify["search-mode-enabled"].connect(
            on_search_mode_changed
        );
        this.search_bar.notify["is-searching-server"].connect(
            update_empty_search_page
        );
        // There's no other signal if there were no results before either
        this.search_bar.results_updated.connect(update_empty_search_page);
        this.conversation_list_toolbar_view.add_top_bar(this.search_bar);

        // Folder list
        this.folder_list.folder_selected.connect(on_folder_selected);
        this.folder_list.move_conversation.connect(on_move_conversation);
        this.folder_list.copy_conversation.connect(on_copy_conversation);
        this.folder_list.folder_activated.connect(on_folder_activated);
        this.folder_list.merged_view_selected.connect(on_merged_view_selected);
        this.folder_list.merged_view_activated.connect(on_merged_view_activated);
        this.folder_list.label_color_chosen.connect(on_label_color_chosen);
        this.folder_list_scrolled.child = this.folder_list;

        // Conversation list
        this.conversation_list_toolbar_view.add_top_bar(
            this.conversation_list_info_bars
        );

        // Inbox categories
        this.inbox_category_bar.folder_chosen.connect(on_inbox_category_chosen);
        this.inbox_category_bar.notify["has-categories"].connect(
            on_has_inbox_categories_changed
        );
        this.conversation_list_toolbar_view.add_top_bar(this.inbox_category_bar);
        on_has_inbox_categories_changed();
        add_inbox_category_shortcuts();

        this.conversation_list_view = new ConversationList.View(this.application.config);
        this.conversation_list_view.row_action.connect(on_row_action);
        this.conversation_list_view.mark_conversations.connect(on_mark_conversations);
        this.conversation_list_view.conversations_selected.connect(on_conversations_selected);
        this.conversation_list_view.conversation_activated.connect(on_conversation_activated);
        this.conversation_list_view.merged_conversations_loaded.connect(
            on_merged_conversations_loaded
        );
        this.conversation_list_view.visible_conversations.notify.connect(on_visible_conversations_changed);
        this.conversation_list_view.vexpand = true;
        this.conversation_list_view.notify["selection-mode-enabled"].connect(
            on_selection_mode_changed
        );

        this.conversation_list_bin.child = this.conversation_list_view;

        // Conversation viewer
        this.conversation_viewer = new ConversationViewer(
            this.application.config
        );
        this.conversation_viewer.conversation_added.connect(
            on_conversation_view_added
        );

        this.conversation_viewer.label_activated.connect(on_label_activated);
        this.conversation_viewer.label_removed.connect(on_label_removed);

        this.conversation_viewer.hexpand = true;
        this.conversation_viewer_page.child = this.conversation_viewer;

        foreach (var button in new Gtk.ToggleButton[] {
                this.selection_button, this.bottom_selection_button }) {
            button.bind_property(
                "active",
                this.conversation_list_view, "selection-mode-enabled",
                SYNC_CREATE | BIDIRECTIONAL
            );
        }
        foreach (var button in new Gtk.ToggleButton[] {
                this.search_button, this.bottom_search_button }) {
            button.bind_property(
                "active",
                this.search_bar, "search-mode-enabled",
                SYNC_CREATE | BIDIRECTIONAL
            );
        }

        // These can't be set up in the UI file since the viewer
        // doesn't exist yet when it is loaded
        this.medium_breakpoint.add_setter(
            this.conversation_viewer.headerbar.left_actions,
            "show-other-responses",
            false
        );
        this.narrow_breakpoint.add_setter(
            this.conversation_viewer, "compact", true
        );
        // Not the breakpoint's signals, since when these are emitted
        // its setters may not have been applied or undone yet
        this.compose_button.notify["visible"].connect(
            update_conversation_list_bottom_bar
        );

        this.headerbar_spinner.set_progress_monitor(progress_monitor);

        this.folder_conversation_actions = {
            this.conversation_viewer.headerbar.left_actions,
            this.conversation_viewer.headerbar.right_actions,
            this.conversation_list_actions,
            this.conversation_viewer.bottom_actions
        };

        foreach (var actions in this.folder_conversation_actions) {
            actions.init(this.application.config);
        }

        foreach (var actions in this.folder_conversation_actions) {
            connect_folder_popover(actions.copy_move_popover);
            connect_label_popover(actions.label_popover);
        }
    }

    private void connect_folder_popover(FolderPopover popover) {
        popover.copy_conversation.connect(on_copy_conversation);
        popover.move_conversation.connect(on_move_conversation);
    }

    private void connect_label_popover(Components.LabelPopover popover) {
        popover.load_requested.connect(on_label_popover_load);
        popover.apply.connect(on_label_conversations);
    }

    // GTK's list widgets have their own, less useful bindings for some
    // of the window's shortcuts, so these need to be handled earlier.
    private void add_list_shortcuts(Gtk.Widget list) {
        var controller = new Gtk.ShortcutController();
        controller.propagation_phase = CAPTURE;
        add_list_shortcut(controller, Gdk.Key.a, ACTION_SELECT_ALL);
        add_list_shortcut(controller, Gdk.Key.Page_Up, ACTION_CONVERSATION_UP);
        add_list_shortcut(controller, Gdk.Key.Page_Down, ACTION_CONVERSATION_DOWN);
        list.add_controller(controller);
    }

    private void add_list_shortcut(Gtk.ShortcutController controller,
                                   uint keyval,
                                   string action_name) {
        controller.add_shortcut(
            new Gtk.Shortcut(
                new Gtk.KeyvalTrigger(keyval, CONTROL_MASK),
                new Gtk.NamedAction(Action.Window.prefix(action_name))
            )
        );
    }

    /** Determines if a key should act on the selected conversations. */
    private void update_shortcuts() {
        Gtk.Widget? focus = get_focus();
        // Key events in a dialog, popover or composer get here if
        // unused by them, but must not do things to the conversations
        // behind.
        bool enabled = (
            this.visible_dialog == null &&
            (focus == null ||
             (focus.get_native() == this &&
              focus.get_ancestor(typeof(Composer.Widget)) == null))
        );
        this.conversation_shortcuts.propagation_phase = (
            enabled ? Gtk.PropagationPhase.BUBBLE : Gtk.PropagationPhase.NONE
        );
        this.single_key_shortcuts.propagation_phase = (
            enabled && this.application.config.single_key_shortcuts
            ? Gtk.PropagationPhase.BUBBLE
            : Gtk.PropagationPhase.NONE
        );
    }

    private void update_conversation_list_bottom_bar() {
        // When the viewer isn't next to the list, neither are its
        // actions, so need to show them in the list when selecting.
        bool is_selecting = (
            this.conversation_list_view.selection_mode_enabled &&
            this.outer_view.collapsed
        );
        this.conversation_list_bottom_stack.visible_child_name = (
            is_selecting ? PAGE_SELECTION : PAGE_ACTIONS
        );
        bool is_narrow = !this.compose_button.visible;
        this.conversation_list_toolbar_view.reveal_bottom_bars = (
            is_selecting || is_narrow
        );

        // Keep toasts from covering the bottom bars
        if (is_narrow) {
            this.overlay.add_css_class("narrow");
        } else {
            this.overlay.remove_css_class("narrow");
        }
    }

    [GtkCallback]
    private bool on_key_pressed(Gtk.EventControllerKey controller,
                                uint keyval,
                                uint keycode,
                                Gdk.ModifierType state) {
        check_shift_event(keyval, true);
        return false;
    }

    [GtkCallback]
    private void on_key_released(uint keyval, uint keycode, Gdk.ModifierType state) {
        check_shift_event(keyval, false);
    }

    internal async bool prompt_empty_folder(Gale.Folder folder) {
        var folder_name = Util.I18n.to_folder_display_name(folder);
        var dialog = new Adw.AlertDialog(
            _("Empty all email from your %s folder?").printf(folder_name),
            _("This removes the email from Gale and your email server.") +
            "  <b>" + _("This cannot be undone.") + "</b>");
        dialog.body_use_markup = true;
        dialog.add_response("cancel", _("_Cancel"));
        dialog.add_response("confirm", _("Empty %s").printf(folder_name));
        dialog.default_response = "cancel";
        dialog.close_response = "cancel";
        dialog.set_response_appearance("confirm", Adw.ResponseAppearance.DESTRUCTIVE);
        string response = yield dialog.choose(this, null);
        return (response == "confirm");
    }

    /** Un-does the last executed application command, if any. */
    private async void undo(CommandStack? selected) {
        if (selected != null) {
            AccountContext? context =
                this.controller.get_context_for_commands(selected);
            selected.undo.begin(
                context != null ? context.cancellable : null,
                (obj, res) => {
                    try {
                        selected.undo.end(res);
                    } catch (GLib.Error err) {
                        handle_error(
                            context != null ? context.account.information : null,
                            err
                        );
                    }
                }
            );
        }
    }

    /** Re-does the last undone application command, if any. */
    private async void redo(CommandStack? selected) {
        if (selected != null) {
            AccountContext? context =
                this.controller.get_context_for_commands(selected);
            selected.redo.begin(
                context != null ? context.cancellable : null,
                (obj, res) => {
                    try {
                        selected.redo.end(res);
                    } catch (GLib.Error err) {
                        handle_error(
                            context != null ? context.account.information : null,
                            err
                        );
                    }
                }
            );
        }
    }

    /**
     * Returns the stack whose command should be un- or re-done next.
     *
     * That is the selected account's, or the shared one if its last
     * command was also for that account. When looking at all accounts,
     * it is the one of them with the last command.
     */
    private CommandStack? get_command_stack(bool is_redo) {
        CommandStack shared = this.controller.shared_commands;
        var stacks = new Gee.LinkedList<CommandStack>();
        if (this.merged_view == NONE) {
            AccountContext? selected = get_selected_account_context();
            if (selected != null) {
                stacks.add(selected.commands);
                var grouped = (
                    is_redo ? shared.peek_redo() : shared.peek_undo()
                ) as GroupedEmailCommand;
                if (grouped != null && grouped.is_for(selected.account)) {
                    stacks.add(shared);
                }
            }
        } else {
            stacks.add(shared);
            foreach (var context in this.controller.get_account_contexts()) {
                stacks.add(context.commands);
            }
        }
        return (
            is_redo
            ? CommandStack.get_last_redoable(stacks)
            : CommandStack.get_last_undoable(stacks)
        );
    }

    private void update_command_actions() {
        CommandStack? to_undo = get_command_stack(false);
        CommandStack? to_redo = get_command_stack(true);
        get_edit_action(Action.Edit.UNDO).set_enabled(
            to_undo != null && to_undo.can_undo
        );
        get_edit_action(Action.Edit.REDO).set_enabled(
            to_redo != null && to_redo.can_redo
        );
    }

    private async bool prompt_delete_conversations(int count) {
        var dialog = new Adw.AlertDialog(
            /// Translators: Primary text for a confirmation dialog
            ngettext(
                "Do you want to permanently delete this conversation?",
                "Do you want to permanently delete these conversations?",
                count
            ),
            null
        );
        dialog.add_response("cancel", _("_Cancel"));
        dialog.add_response("delete", _("_Delete"));
        dialog.default_response = "cancel";
        dialog.close_response = "cancel";
        dialog.set_response_appearance("delete", Adw.ResponseAppearance.DESTRUCTIVE);
        string response = yield dialog.choose(this, null);
        return (response == "delete");
    }

    private async bool prompt_delete_messages(int count) {
        var dialog = new Adw.AlertDialog(
            /// Translators: Primary text for a confirmation dialog
            ngettext(
                "Do you want to permanently delete this message?",
                "Do you want to permanently delete these messages?",
                count
            ),
            null
        );
        dialog.add_response("cancel", _("_Cancel"));
        dialog.add_response("delete", _("_Delete"));
        dialog.default_response = "cancel";
        dialog.close_response = "cancel";
        dialog.set_response_appearance("delete", Adw.ResponseAppearance.DESTRUCTIVE);
        string response = yield dialog.choose(this, null);
        return (response == "delete");
    }

    private async Gee.Collection<Gale.App.Conversation>
        load_conversations_for_email(
            Gale.Folder location,
            Gee.Collection<Gale.EmailIdentifier> to_load) {
        bool was_loaded = false;
        // Can't assume the conversation monitor is valid, so check
        // it first.
        var monitor = get_conversation_monitor(location);
        if (monitor != null) {
            try {
                yield monitor.load_email(to_load, this.folder_open);
                was_loaded = true;
            } catch (GLib.Error err) {
                debug("Error loading conversations to show them: %s",
                      err.message);
            }
        }

        // Conversation monitor may have changed since resuming from
        // the last async statement, so check it's still valid again.
        var loaded = new Gee.HashSet<Gale.App.Conversation>();
        monitor = get_conversation_monitor(location);
        if (was_loaded && monitor != null) {
            foreach (var id in to_load) {
                Gale.App.Conversation? conversation =
                    monitor.get_by_email_identifier(id);
                if (conversation != null) {
                    loaded.add(conversation);
                }
            }
        }
        return loaded;
    }

    /** Returns the monitor for a folder being shown, if there is one. */
    private Gale.App.ConversationMonitor?
        get_conversation_monitor(Gale.Folder location) {
        return (
            this.conversations != null &&
            this.conversations.base_folder == location
            ? this.conversations
            : get_merged_monitor(location)
        );
    }

    private inline void handle_error(Gale.AccountInformation? account,
                                     GLib.Error error) {
        Gale.ProblemReport? report = (account != null)
            ? new Gale.AccountProblemReport(account, error)
            : new Gale.ProblemReport(error);
        this.controller.report_problem(report);
    }

    /** Reports an error for a command, see get_location(). */
    private void handle_command_error(Gale.Folder? location,
                                      GLib.Error error) {
        handle_error(
            location != null ? location.account.information : null, error
        );
    }

    private void update_ui() {
        // Only update if we haven't done so within the last while
        int64 now = GLib.get_monotonic_time() / (1000 * 1000);
        if (this.update_ui_last + UPDATE_UI_INTERVAL < now) {
            this.update_ui_last = now;

            if (this.conversation_viewer.current_list != null) {
                this.conversation_viewer.current_list.update_display();
            }

            this.conversation_list_view.refresh_times();
        }
    }

    /** Updates which accounts the search bar is for. */
    private void update_search_accounts() {
        var contexts = new Gee.ArrayList<AccountContext>();
        if (this.merged_view != NONE) {
            contexts.add_all(this.accounts);
        } else {
            var context = get_selected_account_context();
            if (context != null) {
                contexts.add(context);
            }
        }
        this.search_bar.set_account(this.selected_account, contexts);
    }

    private void select_account(Gale.Account? account) {
        if (this.selected_account != account) {
            this.selected_account = account;
            update_search_accounts();

            if (account != null) {
                foreach (var actions in this.folder_conversation_actions) {
                    actions.account = account;
                }
            }

            update_command_actions();
        }
    }

    private async void select_conversations(Gee.Collection<Gale.App.Conversation> to_select,
                                            Gee.Collection<Gale.EmailIdentifier> scroll_to,
                                            bool is_interactive) {
        // Ensure that the conversations are selected in the UI if
        // this was called by something other than the selection
        // changed callback. That must not load them a second time, or
        // treat this as if it was requested by the user.
        this.is_selecting_conversations = true;
        this.conversation_list_view.select_conversations(to_select);
        this.is_selecting_conversations = false;
        update_conversation_list_title();

        foreach (var actions in this.folder_conversation_actions) {
            actions.selected_conversations = to_select.size;
        }
        update_conversation_title(to_select);

        if ((this.selected_folder != null || this.merged_view != NONE) &&
            !this.has_composer) {
            switch(to_select.size) {
            case 0:
                update_conversation_actions(NONE);
                this.conversation_viewer.show_none_selected();
                break;

            case 1:
                update_conversation_actions(SINGLE);
                Gale.App.Conversation? convo = Gale.Collection.first(to_select);

                // It's possible for a conversation with zero email to
                // be selected, when it has just evaporated after its
                // last email was removed but the conversation monitor
                // hasn't signalled its removal yet. In this case,
                // just don't load it since it will soon disappear.
                AccountContext? context = this.controller.get_context_for_account(
                    convo.base_folder.account.information
                );
                if (context != null && convo.get_count() > 0) {
                    try {
                        yield this.conversation_viewer.load_conversation(
                            convo,
                            scroll_to,
                            context.emails,
                            context.contacts,
                            is_interactive
                        );
                    } catch (Gale.EngineError.NOT_FOUND err) {
                        // The first interesting email from the
                        // conversation wasn't found.
                        // This happens:
                        // - in the drafts folder, there is a race between the
                        // composer being discarded and the draft
                        // itself disappearing
                        // - when message has been removed while being loaded
                        debug("Ignoring not found error: %s", err.message);
                    } catch (GLib.IOError.CANCELLED err) {
                        // All good
                    } catch (GLib.Error err) {
                        handle_error(convo.base_folder.account.information, err);
                    }
                }
                break;

            default:
                update_conversation_actions(MULTIPLE);
                this.conversation_viewer.show_multiple_selected(to_select.size);
                break;
            }
        }
    }

    private void update_conversation_title(Gee.Collection<Gale.App.Conversation> selected) {
        string? title = null;
        if (selected.size == 1) {
            Gale.Email? latest = Gale.Collection.first(
                selected
            ).get_latest_recv_email(ANYWHERE);
            if (latest != null) {
                title = Util.Email.strip_subject_prefixes(latest);
                if (Gale.String.is_empty_or_whitespace(title)) {
                    /// Translators: Title for a conversation whose
                    /// email has no subject
                    title = _("No Subject");
                }
            }
        }
        this.conversation_viewer_page.title = title ?? _("Conversation");
        this.conversation_viewer.headerbar.show_title = (title != null);
    }

    private async void open_conversation_monitor(Gale.App.ConversationMonitor to_open,
                                                 GLib.Cancellable cancellable) {
        to_open.scan_completed.connect(on_scan_completed);
        to_open.scan_error.connect(on_scan_error);

        // Nothing is listed yet if others need to be loaded first, see
        // on_merged_conversations_loaded()
        to_open.scan_completed.connect(on_conversation_count_changed);
        to_open.conversations_added.connect(on_conversation_count_changed);
        to_open.conversations_removed.connect(on_conversation_count_changed);
        to_open.email_flags_changed.connect(on_email_flags_changed);
        to_open.base_folder.account.background_progress.finish.connect(
            update_conversation_list_page
        );

        to_open.start_monitoring.begin(
            NO_DELAY,
            cancellable,
            (obj, res) => {
                try {
                    to_open.start_monitoring.end(res);
                } catch (GLib.Error err) {
                    handle_error(to_open.base_folder.account.information, err);
                }
            }
        );
    }

    private void close_conversation_monitor(Gale.App.ConversationMonitor to_close) {
        to_close.scan_completed.disconnect(on_scan_completed);
        to_close.scan_error.disconnect(on_scan_error);

        to_close.scan_completed.disconnect(on_conversation_count_changed);
        to_close.conversations_added.disconnect(on_conversation_count_changed);
        to_close.conversations_removed.disconnect(on_conversation_count_changed);
        to_close.email_flags_changed.disconnect(on_email_flags_changed);
        to_close.base_folder.account.background_progress.finish.disconnect(
            update_conversation_list_page
        );

        to_close.stop_monitoring.begin(
            null,
            (obj, res) => {
                try {
                    to_close.stop_monitoring.end(res);
                } catch (GLib.Error err) {
                    warning(
                        "Error closing conversation monitor %s: %s",
                        to_close.base_folder.to_string(),
                        err.message
                    );
                }
            }
        );
    }

    private async void create_composer(Gale.Account send_context,
                                       Composer.Widget.ContextType type,
                                       Gale.Email context,
                                       string? quote) {
        var composer = yield this.controller.compose_with_context(
            this.controller.get_context_for_account(send_context.information),
            type,
            context,
            quote ?? ""
        );
        if (composer != null) {
            this.controller.present_composer(composer);
        }
    }

    private async void create_composer_from_viewer(Composer.Widget.ContextType type) {
        Gale.Account? account = null;
        ConversationEmail? email_view = null;
        ConversationListBox? list_view = this.conversation_viewer.current_list;
        if (list_view != null) {
            account = list_view.conversation.base_folder.account;
            email_view = list_view.get_reply_target();
        }
        if (account != null && email_view != null) {
            string? quote = yield email_view.get_selection_for_quoting();
            yield create_composer(account, type, email_view.email, quote);
        }
    }

    private void on_conversations_selected(Gee.Set<Gale.App.Conversation> selected,
                                           bool is_automatic) {
        if (this.is_selecting_conversations) {
            // Already being handled
            return;
        }

        if (!this.outer_view.collapsed) {
            // Keep showing a conversation when the window gets too
            // small for both panes, but only if someone opened it
            this.outer_view.show_content = (
                selected.size == 1 &&
                !is_automatic &&
                !this.conversation_list_view.selection_mode_enabled
            );
        }

        if (selected.size > 1 || this.is_conversation_viewer_shown) {
            // If nobody asked for this conversation, seeing it
            // doesn't mean it was read. That's also the case if it just
            // happens to be the only one selected for doing something.
            select_conversations.begin(
                selected,
                Gee.Collection.empty(),
                !is_automatic &&
                !this.conversation_list_view.selection_mode_enabled
            );
            if (selected.is_empty &&
                this.outer_view.collapsed &&
                !this.has_composer) {
                // There's nothing left to see there, e.g. since the
                // last conversation was archived
                this.outer_view.show_content = false;
            }
        } else {
            // Only the list is shown, so loading the conversation is
            // handled by activating it
            foreach (var actions in this.folder_conversation_actions) {
                actions.selected_conversations = selected.size;
            }
            update_conversation_actions(
                ConversationCount.for_size(selected.size)
            );
        }
        update_conversation_list_title();
    }

    private void on_conversation_activated(Gale.App.Conversation activated, uint button) {
        if (button == Gdk.BUTTON_PRIMARY) {
            if (this.outer_view.collapsed) {
                this.outer_view.show_content = true;
                select_conversations.begin(
                    Gale.Collection.single(activated),
                    Gee.Collection.empty(),
                    true
                );
            } else {
                this.outer_view.show_content = true;
                var current = this.conversation_viewer.current_list;
                if (current != null && current.conversation == activated) {
                    // It may have been opened automatically and hence
                    // not been marked as read
                    current.mark_visible_read();
                }
            }
        } else if (this.merged_view != NONE) {
            this.application.new_window.begin(
                activated.base_folder, Gale.Collection.single(activated)
            );
        } else if (this.selected_folder != null) {
            if (this.selected_folder.used_as != DRAFTS) {
                this.application.new_window.begin(
                    this.selected_folder,
                    this.conversation_list_view.selected
                    );
            } else {
                // TODO: Determine how to map between conversations
                // and drafts correctly.
                Gale.Email draft = activated.get_latest_recv_email(IN_FOLDER);
                this.create_composer.begin(
                    this.selected_folder.account,
                    EDIT,
                    draft,
                    null
                );
            }
        }
    }

    private void on_conversation_count_changed() {
        // Only update the UI if we don't currently have a composer,
        // so we don't clobber it
        if (!this.has_composer) {
            if (this.conversation_list_view.conversation_count == 0) {
                if (this.conversation_list_view.is_waiting_for_monitors) {
                    return;
                }
                // The list explains why
                this.conversation_viewer.show_nothing();
                this.conversation_viewer.headerbar.show_title = false;
                update_conversation_actions(NONE);
            } else {
                // When not doing autoselect, we never get
                // conversations_selected firing from the convo list,
                // so we need to stop the loading spinner here.
                if (!this.conversation_list_view.should_autoselect &&
                    this.conversation_list_view.selected.size == 0) {
                    this.conversation_viewer.show_none_selected();
                    update_conversation_actions(NONE);
                }
            }
        }

        update_conversation_list_page();
    }

    /** Lets the user know if there's no available conversations. */
    private void update_conversation_list_page() {
        if (this.merged_view != NONE) {
            update_merged_list_page();
            return;
        }
        if (this.conversations == null || this.selected_folder == null) {
            return;
        }

        string page = PAGE_LIST;
        if (this.conversations.size == 0) {
            Gale.Folder folder = this.selected_folder;
            switch (folder.used_as) {
            case SEARCH:
                page = PAGE_EMPTY_SEARCH;
                update_empty_search_page();
                break;

            case OUTBOX:
                page = PAGE_EMPTY_FOLDER;
                break;

            default:
                // A folder that is empty while syncing might just not
                // have been filled yet, but if already known to be
                // empty don't flash up the spinner on each sync.
                page = (
                    folder.account.background_progress.is_in_progress &&
                    this.conversation_list_stack.visible_child_name !=
                    PAGE_EMPTY_FOLDER
                    ? PAGE_LOADING
                    : PAGE_EMPTY_FOLDER
                );
                break;
            }
        }
        show_conversation_list_page(
            page, this.selected_folder.account.background_progress.is_in_progress
        );
    }

    private void update_merged_list_page() {
        bool is_syncing = Gale.traverse(this.merged_monitors).any(
            (m) => m.base_folder.account.background_progress.is_in_progress
        );
        string page = PAGE_LIST;
        if (this.conversation_list_view.conversation_count == 0) {
            if (this.merged_view == SEARCH) {
                page = PAGE_EMPTY_SEARCH;
                update_empty_search_page();
            } else {
                page = (
                    (is_syncing ||
                     this.conversation_list_view.is_waiting_for_monitors) &&
                    this.conversation_list_stack.visible_child_name !=
                    PAGE_EMPTY_FOLDER
                    ? PAGE_LOADING
                    : PAGE_EMPTY_FOLDER
                );
            }
        }
        show_conversation_list_page(page, is_syncing);
    }

    private void show_conversation_list_page(string page, bool is_syncing) {
        this.conversation_list_stack.visible_child_name = page;
        bool has_list = (page == PAGE_LIST);
        // While syncing, the first conversation to arrive isn't the
        // newest, and the list would stay scrolled to it
        if (has_list &&
            this.is_list_focus_pending &&
            !is_syncing) {
            this.is_list_focus_pending = false;
            if (this.outer_view.collapsed) {
                // The list gets updated after this
                GLib.Idle.add(() => {
                    focus_visible_list();
                    return GLib.Source.REMOVE;
                });
            }
        }
        this.selection_button.sensitive = has_list;
        this.bottom_selection_button.sensitive = has_list;
    }

    private void on_email_flags_changed(Gale.App.Conversation conversation,
                                        Gale.Email email) {
        if (conversation in this.conversation_list_view.selected) {
            update_mark_actions(
                is_action_supported(is_marking_supported)
            );
        }
    }

    private void update_headerbar() {
        update_title();
    }

    private void update_conversation_actions(ConversationCount count) {
        bool sensitive = (count != NONE);
        bool multiple = (count == MULTIPLE);

        // Labels and folders are those of an account, so can't be used if
        // the conversations are from several
        Gale.Folder? location = get_selected_location();
        if (this.merged_view != NONE) {
            this.folder_list.conversations_location = location;
            Gale.Account? account = get_location_account(
                location ?? Gale.Collection.first(get_action_folders())
            );
            foreach (var actions in this.folder_conversation_actions) {
                if (account != null && actions.account != account) {
                    actions.account = account;
                }
            }
            update_trash_action();
        }

        bool find_in_enabled = (
            sensitive && !multiple && this.is_conversation_viewer_shown
        );
        get_window_action(ACTION_FIND_IN_CONVERSATION).set_enabled(find_in_enabled);
        get_window_action(ACTION_FIND_NEXT).set_enabled(find_in_enabled);
        get_window_action(ACTION_FIND_PREVIOUS).set_enabled(find_in_enabled);

        bool reply_sensitive = (
            sensitive &&
            !multiple &&
            location != null &&
            location.used_as != DRAFTS
        );
        get_window_action(ACTION_REPLY_CONVERSATION).set_enabled(reply_sensitive);
        get_window_action(ACTION_REPLY_ALL_CONVERSATION).set_enabled(reply_sensitive);
        get_window_action(ACTION_FORWARD_CONVERSATION).set_enabled(reply_sensitive);

        bool copy_enabled = (
            sensitive &&
            (location is Gale.FolderSupport.Copy ||
             this.can_label_conversations)
        );
        // Without labels, moving is part of the copy menu
        bool move_enabled = (
            (get_location_account(location) is Gale.AccountSupport.Labels)
            ? sensitive && location is Gale.FolderSupport.Move
            : copy_enabled
        );
        get_window_action(ACTION_SHOW_COPY_MENU).set_enabled(copy_enabled);
        get_window_action(ACTION_SHOW_MOVE_MENU).set_enabled(move_enabled);
        foreach (var actions in this.folder_conversation_actions) {
            actions.set_copy_sensitive(copy_enabled);
            actions.set_move_sensitive(move_enabled);
        }

        bool mark_enabled = (
            sensitive &&
            is_action_supported(is_marking_supported)
        );
        foreach (var actions in this.folder_conversation_actions) {
            actions.set_menu_sensitive(sensitive);
        }
        update_mark_actions(mark_enabled);

        get_window_action(ACTION_ARCHIVE_CONVERSATION).set_enabled(
            sensitive &&
            is_action_supported((f) => f is Gale.FolderSupport.Archive)
        );
        get_window_action(ACTION_TRASH_CONVERSATION).set_enabled(
            sensitive && this.selected_folder_supports_trash
        );
        get_window_action(ACTION_DELETE_CONVERSATION).set_enabled(
            sensitive &&
            is_action_supported((f) => f is Gale.FolderSupport.Remove)
        );

        this.update_context_dependent_actions.begin(sensitive);
    }

    private void update_trash_action() {
        var show_trash = (
            !this.is_shift_down &&
            this.selected_folder_supports_trash
        );
        foreach (var actions in this.folder_conversation_actions) {
            actions.update_trash_button(show_trash);
        }
    }

    private async void update_context_dependent_actions(bool sensitive) {
        // Cancel any existing update that is running
        this.action_update_cancellable.cancel();
        GLib.Cancellable cancellable = new Cancellable();
        this.action_update_cancellable = cancellable;

        Gee.MultiMap<Gale.EmailIdentifier, Type>? selected_operations = null;
        Gale.Folder? location = get_selected_location();
        if (location != null) {
            AccountContext? context =
                this.controller.get_context_for_account(
                    location.account.information
                );
            if (context != null) {
                Gee.Collection<Gale.EmailIdentifier> ids =
                    new Gee.LinkedList<Gale.EmailIdentifier>();
                foreach (Gale.App.Conversation convo in
                         this.conversation_list_view.selected) {
                    ids.add_all(convo.get_email_ids());
                }
                try {
                    selected_operations = yield context.emails.get_supported_operations_async(
                        ids, cancellable
                    );
                } catch (GLib.Error e) {
                    debug("Error checking for what operations are supported in the selected conversations: %s",
                          e.message);
                }
            }
        }

        if (!cancellable.is_cancelled()) {
            Gee.HashSet<Type> supported_operations = new Gee.HashSet<Type>();
            if (selected_operations != null) {
                supported_operations.add_all(selected_operations.get_values());
            }

            bool copy_enabled = (
                sensitive &&
                (supported_operations.contains(typeof(Gale.FolderSupport.Copy)) ||
                 this.can_label_conversations)
            );
            get_window_action(ACTION_SHOW_COPY_MENU).set_enabled(copy_enabled);
            if (!(get_location_account(location) is Gale.AccountSupport.Labels)) {
                get_window_action(ACTION_SHOW_MOVE_MENU).set_enabled(copy_enabled);
            }
        }
    }

    private void set_shift_key_down(bool down) {
        this.is_shift_down = down;
        update_trash_action();
    }

    private inline void check_shift_event(uint keyval, bool is_key_press) {
        // Tracked so that trash buttons become delete buttons while
        // Shift is being held.
        //
        // FIXME: it's possible the user will press two shift keys.  We want
        // the shift key to report as released when they release ALL of them.
        // There doesn't seem to be an easy way to do this in Gdk.
        if (keyval == Gdk.Key.Shift_L || keyval == Gdk.Key.Shift_R) {
            Gtk.Widget? focus = get_focus();
            if (focus == null ||
                (!(focus is Gtk.Editable) && !(focus is Composer.WebView))) {
                set_shift_key_down(is_key_press);
            }
        }
    }

    private SimpleAction get_window_action(string name) {
        return (SimpleAction) lookup_action(name);
    }

    private SimpleAction get_edit_action(string name) {
        return (SimpleAction) this.edit_actions.lookup_action(name);
    }

    private void reply_conversation(Composer.Widget.ContextType context_type) {
        if (!this.is_conversation_viewer_shown) {
            this.conversation_list_view.activate_selected();
            // This is a lot of async actions, delay composer creation
            GLib.Timeout.add(500, () => {
              this.create_composer_from_viewer.begin(context_type);
              return Source.REMOVE;
            });
        } else {
            this.create_composer_from_viewer.begin(context_type);
        }
    }

    private void on_scan_completed(Gale.App.ConversationMonitor monitor) {
        // Done scanning.  Check if we have enough messages to fill
        // the conversation list; if not, trigger a load_more();
        Gtk.Scrollbar? scrollbar = (
            this.conversation_list_view.scrolled_window.get_vscrollbar() as Gtk.Scrollbar
        );
        if (is_visible() &&
            (scrollbar == null || !scrollbar.get_visible()) &&
            monitor == this.conversations &&
            monitor.can_load_more) {
            debug("Not enough messages, loading more for folder %s",
                  this.selected_folder.to_string());
            this.conversation_list_view.load_more(MIN_CONVERSATION_COUNT);
        }
    }

    /**
     * Called when conversations of any account were loaded.
     *
     * Unlike when scanning has completed, by now it is known if there
     * are any more.
     */
    private void on_merged_conversations_loaded() {
        if (this.merged_view == NONE) {
            return;
        }
        on_conversation_count_changed();
        Gtk.Scrollbar? scrollbar = (
            this.conversation_list_view.scrolled_window.get_vscrollbar() as Gtk.Scrollbar
        );
        if (is_visible() &&
            (scrollbar == null || !scrollbar.get_visible()) &&
            this.conversation_list_view.can_load_more) {
            this.conversation_list_view.load_more(MIN_CONVERSATION_COUNT);
        }
    }

    private void on_scan_error(Gale.App.ConversationMonitor monitor,
                               GLib.Error err) {
        Gale.AccountInformation account =
            monitor.base_folder.account.information;
        this.controller.report_problem(
            new Gale.ServiceProblemReport(account, account.incoming, err)
        );
    }

    [GtkCallback]
    private void on_map() {
        this.update_ui_timeout.start();
        update_ui();
    }

    [GtkCallback]
    private void on_unmap() {
        this.update_ui_timeout.reset();
    }

    [GtkCallback]
    private void on_focus_enter(Gtk.EventControllerFocus controller) {
        set_shift_key_down(false);
        application.controller.window_focus_in();
    }

    [GtkCallback]
    private void on_focus_leave(Gtk.EventControllerFocus controller) {
        set_shift_key_down(false);
        application.controller.window_focus_out();
    }

    [GtkCallback]
    private void on_outer_view_collapsed_changed() {
        // Don't hide a composer just because the window got smaller
        if (this.outer_view.collapsed && this.has_composer) {
            this.outer_view.show_content = true;
        }
        on_view_changed();

        if (this.has_composer) {
            // The panes get moved to another parent, which drops the
            // focus, so typing would get interrupted
            GLib.Idle.add(() => {
                if (this.has_composer && get_focus() == null) {
                    this.conversation_viewer.current_composer.set_focus();
                }
                return GLib.Source.REMOVE;
            });
        } else if (!this.outer_view.collapsed) {
            // Now there is a viewer, so show something in it
            var selected = this.conversation_list_view.selected;
            var current = this.conversation_viewer.current_list;
            if (selected.is_empty) {
                this.conversation_list_view.autoselect_first();
            } else if (selected.size > 1 ||
                       current == null ||
                       !(current.conversation in selected)) {
                // Not if already being shown, since that would lose
                // the scroll position
                select_conversations.begin(
                    selected,
                    Gee.Collection.empty<Gale.EmailIdentifier>(),
                    false
                );
            }
        }
    }

    [GtkCallback]
    private void on_view_changed() {
        if (this.conversation_list_view == null) {
            // Still loading the template
            return;
        }

        this.conversation_list_view.autoselect = this.is_conversation_viewer_shown;
        update_conversation_actions(
            ConversationCount.for_size(this.conversation_list_view.selected.size)
        );
        update_conversation_list_bottom_bar();

        if (this.outer_view.collapsed) {
            // Ensure something useful gets the keyboard focus. The
            // split view moves it when done switching pages, so that
            // has to be waited for.
            GLib.Idle.add(() => {
                focus_visible_list();
                return GLib.Source.REMOVE;
            });

            // Close any open composer that is no longer visible
            if (this.has_composer && !this.is_conversation_viewer_shown) {
                close_composer.begin(false, false);
            }
        }
    }

    private void focus_visible_list() {
        if (this.is_search_focus_pending) {
            this.is_search_focus_pending = false;
            if (this.is_conversation_list_shown) {
                this.search_bar.start_search();
                return;
            }
        }
        Gtk.Widget? focus = get_focus();
        if (this.is_closing ||
            this.app_menu_button.active ||
            (focus != null && focus.get_mapped() && focus is Gtk.Editable)) {
            // Something else was requested at the same time
            return;
        }
        if (this.is_conversation_list_shown) {
            this.is_list_focus_pending = (
                this.conversation_list_view.conversation_count == 0
            );
            if (!this.conversation_list_view.get_mapped() ||
                !this.conversation_list_view.grab_focus()) {
                // The folder is empty, but without any focus the
                // split view doesn't get its shortcuts for going back
                this.conversation_list_toolbar_view.child_focus(TAB_FORWARD);
            }
        } else if (this.is_folder_list_shown) {
            this.folder_list.grab_focus();
        }
    }

    private void on_selection_mode_changed() {
        // Otherwise the shortcut would swallow Escape
        get_window_action(ACTION_CANCEL_SELECTION).set_enabled(
            this.conversation_list_view.selection_mode_enabled
        );
        update_conversation_list_bottom_bar();
        update_conversation_list_title();
    }

    private void on_engine_accounts_changed() {
        update_main_page();
        this.folder_list.set_all_inboxes_visible(this.can_merge_accounts);
        get_window_action(ACTION_SELECT_ALL_INBOXES).set_enabled(
            this.can_merge_accounts
        );
        if (this.merged_view != NONE &&
            !this.can_merge_accounts &&
            !this.is_closing) {
            // The other account never got opened, so it wasn't closed
            // like any other
            select_first_inbox(false);
        }
    }

    [GtkCallback]
    private void on_status_banner_clicked() {
        var status = this.banner_status;
        hide_banner();
        switch (status) {
        case OFFLINE:
            this.offline_banner_dismissed = true;
            break;

        case AUTH_PROBLEM:
            retry_service_problem(
                Gale.ClientService.Status.AUTHENTICATION_FAILED
            );
            break;

        case CERT_PROBLEM:
            retry_service_problem(
                Gale.ClientService.Status.TLS_VALIDATION_FAILED
            );
            break;

        default:
            break;
        }
    }

    private void on_service_problem_retry() {
        this.info_bars.remove(this.service_problem_infobar);
        this.service_problem_infobar = null;
        retry_service_problem(Gale.ClientService.Status.CONNECTION_FAILED);
    }

    private void on_update_ui_timeout() {
        update_ui();
    }

    private void on_account_available(AccountContext account) {
        add_account(account);
    }

    private void on_account_unavailable(AccountContext account,
                                        bool is_shutdown) {
        // If we're not shutting down, select the inbox of the first
        // account so that we show something other than empty
        // conversation list/viewer.
        Gale.Folder? to_select = null;
        if (!is_shutdown) {
            to_select = get_first_inbox();
            if (this.merged_view != NONE) {
                foreach (var other in this.accounts) {
                    // The engine still has the one being removed
                    if (other != account && other.inbox != null) {
                        to_select = other.inbox;
                        break;
                    }
                }
            }
        }
        this.remove_account.begin(account, to_select);
    }

    private void on_folders_available(Gee.Collection<FolderContext> available) {
        add_folders(available);
        // The query may be for one of these
        update_search_queries();
    }

    private void on_folders_unavailable(Gee.Collection<FolderContext> unavailable) {
        remove_folders(unavailable, true);
        update_merged_monitors();
    }

    private void on_use_changed(Gale.Folder folder,
                                Gale.Folder.SpecialUse old_type,
                                Gale.Folder.SpecialUse new_type) {
        // Update the main window
        AccountContext? context = this.controller.get_context_for_account(
            folder.account.information
        );
        if (context != null) {
            FolderContext? folder_context = context.get_folder(folder);
            if (folder_context != null) {
                this.folder_list.remove_folder(folder_context);
                this.folder_list.add_folder(folder_context);

                // Since removing the folder will also remove its children
                // from the folder list, we need to check for any and re-add
                // them. See issue #11.
                try {
                    foreach (Gale.Folder child in
                             folder.account.list_matching_folders(folder.path)) {
                        FolderContext? child_context = context.get_folder(child);
                        if (child_context != null) {
                            this.folder_list.add_folder(child_context);
                        }
                    }
                } catch (Error err) {
                    // Oh well
                }
            }
        }
    }

    private void on_command_starting(CommandStack stack, Command command) {
        var grouped = command as GroupedEmailCommand;
        var email = command as EmailCommand;
        if (grouped != null) {
            var all = new Gee.LinkedList<Gale.App.Conversation>();
            foreach (var part in grouped.commands) {
                all.add_all(part.conversations);
            }
            this.conversation_list_view.expect_removal(all);
        } else if (email != null) {
            this.conversation_list_view.expect_removal(email.conversations);
        }
    }

    private void on_command_execute(CommandStack stack, Command command) {
        EmailCommand? email = command as EmailCommand;
        if (email != null &&
            email.conversations.size == 1 &&
            Gale.Collection.first(
                email.conversations
            ) in this.unselected_targets) {
            email.is_selection = false;
        }
        // Commands that shouldn't be notified about have no label
        on_command_redo(stack, command);
    }

    private void on_command_undo(CommandStack stack, Command command) {
        update_command_actions();
        EmailCommand? email = command as EmailCommand;
        GroupedEmailCommand? grouped = command as GroupedEmailCommand;
        if (grouped != null) {
            EmailCommand? shown = Gale.traverse(
                grouped.commands
            ).first_matching(
                (part) => this.selected_actual_folder == part.location
            );
            if (shown != null) {
                // No need to go anywhere else to see the result
                this.show_conversations.begin(
                    this.selected_folder, shown.conversations, false
                );
            // Search results may be those of another query by now
            } else if (this.can_merge_accounts &&
                !Gale.traverse(grouped.commands).any(
                    (part) => part.location.used_as != INBOX
                )) {
                this.show_merged_conversations.begin(grouped);
            }
        } else if (email != null) {
            Gale.Folder location = email.location;
            Gale.Folder actual =
                Gale.InboxCategoryFolder.get_actual_folder(location);
            if (this.selected_folder == actual ||
                get_merged_monitor(actual) != null) {
                // Any category is also part of the whole inbox
                location = actual;
            }
            if (!email.is_selection && shows_folder(location)) {
                // It wasn't selected before, so leave that alone
            } else if (location.used_as == SEARCH && !shows_folder(location)) {
                // The search was closed, so there is nothing to see there
            } else if (email.conversations.size > 1) {
                this.show_conversations.begin(
                    location, email.conversations, false
                );
            } else {
                this.show_email.begin(location, email.email, false);
            }
        }
        Adw.Toast? toast = null;
        if (command.undone_label != null) {
            toast = new Adw.Toast(command.undone_label);
            toast.button_label = _("Redo");
            toast.button_clicked.connect(() => {
                this.redo.begin(stack);
            });
        }
        show_command_toast(toast);
    }

    private void on_command_redo(CommandStack stack, Command command) {
        update_command_actions();
        Adw.Toast? toast = null;
        if (command.executed_label != null) {
            toast = new Adw.Toast(command.executed_label);
            if (command.can_undo) {
                // Otherwise this would undo the command before it
                toast.button_label = _("Undo");
                toast.button_clicked.connect(() => {
                    this.undo.begin(stack);
                });
            }
            if (command.executed_notification_brief)
                toast.timeout = application.config.brief_notification_duration;
        }
        show_command_toast(toast);
    }

    /**
     * Shows a toast for a command, replacing that of the previous one.
     *
     * Undo and redo apply to the last command only, so the button of
     * any older toast would do something else than what it says. Hence
     * also call this with null for commands without a toast. The
     * buttons don't use the window's undo and redo actions since those
     * are for the selected account, but the command may be another's.
     */
    private void show_command_toast(Adw.Toast? toast) {
        if (this.command_toast != null) {
            this.command_toast.dismiss();
        }
        this.command_toast = toast;
        if (toast != null) {
            toast.dismissed.connect(on_command_toast_dismissed);
            add_toast(toast);
        }
    }

    private void on_command_toast_dismissed(Adw.Toast toast) {
        if (this.command_toast == toast) {
            this.command_toast = null;
        }
    }

    private void on_conversation_view_added(ConversationListBox list) {
        list.email_loaded.connect(on_email_loaded);
        list.mark_email.connect(on_email_mark);
        list.reply_to_all_email.connect(on_email_reply_to_all);
        list.reply_to_sender_email.connect(on_email_reply_to_sender);
        list.forward_email.connect(on_email_forward);
        list.trash_email.connect(on_email_trash);
        list.delete_email.connect(on_email_delete);
    }

    // Window-level action callbacks

    private void on_undo() {
        this.undo.begin(get_command_stack(false));
    }

    private void on_redo() {
        this.redo.begin(get_command_stack(true));
    }

    private void on_close() {
        close();
    }

    // this signal does not necessarily indicate that the application
    // previously didn't have focus and now it does
    private void on_has_toplevel_focus() {
        clear_new_messages();
    }

    private void clear_new_messages() {
        var visible = this.conversation_list_view.visible_conversations;
        if (this.selected_folder != null) {
            this.controller.clear_new_messages(this.selected_folder, visible);
        } else if (this.merged_view == INBOXES) {
            foreach (var monitor in this.merged_monitors) {
                // Email of other accounts may have equal identifiers
                this.controller.clear_new_messages(
                    monitor.base_folder,
                    Gale.traverse(visible).filter(
                        (c) => c.base_folder == monitor.base_folder
                    ).to_hash_set()
                );
            }
        }
    }

    private void on_folder_selected(Gale.Folder? folder) {
        if (folder != null &&
            folder.used_as == INBOX &&
            this.selected_actual_folder != folder) {
            this.application.config.all_inboxes = false;
        }
        this.select_folder.begin(get_preferred_folder(folder), true);
    }

    private void on_merged_view_selected(MergedView view) {
        if (view == INBOXES && this.merged_view != INBOXES) {
            this.application.config.all_inboxes = true;
        }
        this.select_merged_view.begin(view);
    }

    private void on_merged_view_activated(MergedView view) {
        this.inner_view.show_content = true;
    }

    private void on_inbox_category_chosen(Gale.Folder folder) {
        var category = folder as Gale.InboxCategoryFolder;
        this.application.config.set_inbox_category(
            folder.account.information.id,
            category != null
            ? Components.InboxCategoryBar.get_category_id(category.category)
            : null
        );
        // As when selecting another folder
        close_composer.begin(false);
        this.select_folder.begin(folder, true);
    }

    private void on_has_inbox_categories_changed() {
        bool has_categories = this.inbox_category_bar.has_categories;
        this.inbox_category_bar.visible = has_categories;
        get_window_action(ACTION_NEXT_INBOX_CATEGORY).set_enabled(
            has_categories
        );
        get_window_action(ACTION_PREVIOUS_INBOX_CATEGORY).set_enabled(
            has_categories
        );
    }

    /**
     * Adds the shortcuts for changing category.
     *
     * These are handled first since scrolled windows use the same ones
     * for moving the focus out of them. That is left alone in composers.
     */
    private void add_inbox_category_shortcuts() {
        var controller = new Gtk.ShortcutController();
        controller.propagation_phase = CAPTURE;
        controller.add_shortcut(
            new_inbox_category_shortcut("<Control>Tab|<Control>KP_Tab", 1)
        );
        controller.add_shortcut(
            new_inbox_category_shortcut(
                "<Control><Shift>Tab|<Control><Shift>ISO_Left_Tab|<Control><Shift>KP_Tab",
                -1
            )
        );
        ((Gtk.Widget) this).add_controller(controller);
    }

    private Gtk.Shortcut new_inbox_category_shortcut(string trigger, int step) {
        var shortcut = new Gtk.Shortcut(
            Gtk.ShortcutTrigger.parse_string(trigger),
            new Gtk.CallbackAction(on_inbox_category_shortcut)
        );
        shortcut.arguments = new GLib.Variant.int32(step);
        return shortcut;
    }

    // Static since the action would otherwise keep the window alive
    private static bool on_inbox_category_shortcut(Gtk.Widget widget,
                                                   GLib.Variant? args) {
        var main = (MainWindow) widget;
        if (!main.inbox_category_bar.has_categories ||
            (main.focus_widget != null &&
             main.focus_widget.get_ancestor(typeof(Composer.Widget)) != null)) {
            return Gdk.EVENT_PROPAGATE;
        }
        main.choose_next_inbox_category(args.get_int32());
        return Gdk.EVENT_STOP;
    }

    private void on_next_inbox_category() {
        choose_next_inbox_category(1);
    }

    private void on_previous_inbox_category() {
        choose_next_inbox_category(-1);
    }

    private void choose_next_inbox_category(int step) {
        // Going somewhere that can't be seen would be surprising
        if (this.is_conversation_list_shown) {
            this.inbox_category_bar.choose_next(step);
        }
    }

    private void on_select_all_inboxes() {
        this.application.config.all_inboxes = true;
        close_composer.begin(false);
        this.select_merged_view.begin(INBOXES);
    }

    private void on_select_inbox(SimpleAction action, Variant? parameter) {
        if (parameter != null) {
            int account_number = parameter.get_int32();
            try {
                Gee.Collection<Gale.Account> accounts =
                    this.application.engine.get_accounts();
                if (account_number < accounts.size) {
                    Gale.Account account = accounts.to_array()[account_number];
                    Gale.Folder inbox = account.get_special_folder(INBOX);
                    this.application.config.all_inboxes = false;
                    this.select_folder.begin(get_preferred_folder(inbox), true);
                }
            } catch (GLib.Error error) {
                debug("Error getting accounts");
            }
        }
    }

    /** Lets the user know what was looked for but not found. */
    private void update_empty_search_page() {
        string[] labels = this.search_bar.filters.get_active_labels();
        string filters = string.joinv(", ", labels);
        string text = this.search_bar.filters.get_unfiltered_query();
        string description = "";
        if (labels.length == 0) {
            /// Translators: Sub-title label for placeholder when no
            /// conversations were found, the string is what the user
            /// is searching for
            description = _("Nothing matches “%s”.").printf(text);
        } else if (text == "") {
            /// Translators: Sub-title label for placeholder when no
            /// conversations were found, the string is a list of
            /// filters, for example "From: jane, Unread"
            description = _("Nothing matches these filters: %s.").printf(filters);
        } else {
            /// Translators: Sub-title label for placeholder when no
            /// conversations were found. The first string is what the
            /// user is searching for, the second one a list of
            /// filters, for example "From: jane, Unread"
            description = _("Nothing matches “%s” with these filters: %s.").printf(
                text, filters
            );
        }

        if (this.search_bar.is_searching_server) {
            this.empty_search_page.paintable = new Adw.SpinnerPaintable(
                this.empty_search_page
            );
            /// Translators: Title label for placeholder while a server
            /// is being asked for mail not stored on this computer
            this.empty_search_page.title = _("Looking for Older Mail");
            /// Translators: Sub-title label for placeholder while a
            /// server is being asked for mail
            description = _(
                "Nothing was found on this computer, so the server is being searched."
            );
        } else {
            this.empty_search_page.paintable = null;
            this.empty_search_page.icon_name = "edit-find-symbolic";
            /// Translators: Title label for placeholder when no
            /// conversations were found in a search
            this.empty_search_page.title = _("No Results Found");
        }
        this.empty_search_page.description = GLib.Markup.escape_text(description);
        this.clear_filters_button.visible = (labels.length > 0);
    }

    [GtkCallback]
    private void on_clear_filters_clicked() {
        this.search_bar.clear_filters();
        this.search_bar.entry.grab_focus();
    }

    private void on_search(string text) {
        if (Gale.String.is_empty_or_whitespace(text)) {
            stop_search(true);
        } else {
            this.start_search(text, true);
        }
    }

    private void on_focus_results() {
        if (this.conversation_list_view.conversation_count > 0) {
            this.conversation_list_view.grab_focus();
        }
    }

    private void on_search_mode_changed() {
        if (!this.search_bar.search_mode_enabled &&
            this.is_conversation_list_shown) {
            focus_visible_list();
        }
    }

    private void on_visible_conversations_changed() {
        clear_new_messages();
    }

    private void on_folder_activated(Gale.Folder? folder) {
        if (folder != null) {
            this.inner_view.show_content = true;
        }
    }

    private void on_find_in_conversation_action() {
        this.conversation_viewer.enable_find();
    }

    private void on_find_next_action() {
        this.conversation_viewer.find_next_match(true);
    }

    private void on_find_previous_action() {
        this.conversation_viewer.find_next_match(false);
    }

    private void on_search_activated() {
        // The accelerator for this is also the attachment list's
        // for saving the selected attachments, which takes priority
        // while the list has the focus.
        Gtk.Widget? focus = get_focus();
        if (focus != null &&
            focus.get_ancestor(typeof(Components.AttachmentPane)) != null &&
            focus.activate_action("cap.save-selected", null)) {
            return;
        }
        show_search_bar();
    }

    private void on_zoom(SimpleAction action, Variant? parameter) {
        ConversationListBox? view = this.conversation_viewer.current_list;
        if (view != null && parameter != null) {
            string zoom_action = parameter.get_string();
            if (zoom_action == "in")
                view.zoom_in();
            else if (zoom_action == "out")
                view.zoom_out();
            else
                view.zoom_reset();
        }
    }

    private void on_reply_conversation() {
        reply_conversation(REPLY_SENDER);
    }

    private void on_reply_all_conversation() {
        reply_conversation(REPLY_ALL);
    }

    private void on_forward_conversation() {
        reply_conversation(FORWARD);
    }

    private void on_show_window_menu() {
        show_window_menu();
    }

    private void on_select_all() {
        // Selecting things that can't be seen would be surprising
        if (this.is_conversation_list_shown) {
            this.conversation_list_view.select_all();
        }
    }

    private void on_cancel_selection() {
        this.conversation_list_view.selection_mode_enabled = false;
    }

    private void on_show_copy_menu() {
        foreach (var actions in this.folder_conversation_actions) {
            if (actions.can_show_copy_menu) {
                restore_focus_after(
                    this.can_label_conversations
                    ? (Gtk.Popover) actions.label_popover
                    : actions.copy_move_popover
                );
                actions.show_copy_menu();
                return;
            }
        }
        // There's no button when only the list is being shown
        if (this.can_label_conversations) {
            var popover = new Components.LabelPopover();
            connect_label_popover(popover);
            show_list_popover(popover);
        } else {
            show_folder_list_popover(false);
        }
    }

    private void on_show_move_menu() {
        if (!(get_location_account(get_selected_location())
              is Gale.AccountSupport.Labels)) {
            on_show_copy_menu();
            return;
        }
        foreach (var actions in this.folder_conversation_actions) {
            if (actions.can_show_move_menu) {
                restore_focus_after(actions.copy_move_popover);
                actions.show_move_menu();
                return;
            }
        }
        show_folder_list_popover(true);
    }

    /**
     * Focuses the current widget again once a button's popover is closed.
     *
     * GTK would focus the button, which for someone using a shortcut is
     * not where they were.
     */
    private void restore_focus_after(Gtk.Popover popover) {
        var focus = GLib.WeakRef(get_focus());
        ulong handler = 0;
        handler = popover.closed.connect(() => {
            popover.disconnect(handler);
            GLib.Idle.add(() => {
                var widget = focus.get() as Gtk.Widget;
                if (widget != null && widget.get_mapped()) {
                    widget.grab_focus();
                }
                return GLib.Source.REMOVE;
            });
        });
    }

    private void show_folder_list_popover(bool move_only) {
        var popover = new FolderPopover(this.application.config);
        popover.account = get_location_account(get_selected_location());
        popover.move_only = move_only;
        connect_folder_popover(popover);
        show_list_popover(popover);
    }

    private void show_list_popover(Gtk.Popover popover) {
        if (!this.conversation_list_view.show_popover(popover)) {
            error_bell();
        }
    }

    private void on_conversation_up() {
        this.conversation_list_view.scroll(Gtk.ScrollType.STEP_UP);
    }

    private void on_conversation_down() {
        this.conversation_list_view.scroll(Gtk.ScrollType.STEP_DOWN);
    }

    /**
     * Enables only those marking actions that would change something.
     */
    private void update_mark_actions(bool is_supported) {
        bool unread_selected = false;
        bool read_selected = false;
        bool starred_selected = false;
        bool unstarred_selected = false;
        foreach (Gale.App.Conversation conversation in
                 this.conversation_list_view.selected) {
            if (conversation.is_unread())
                unread_selected = true;

            // Only check the messages that "Mark as Unread" would mark, so we
            // don't add the menu option and have it not do anything.
            //
            // Sort by Date: field to correspond with ConversationViewer ordering
            Gale.Email? latest = conversation.get_latest_sent_email(
                Gale.App.Conversation.Location.IN_FOLDER_OUT_OF_FOLDER);
            if (latest != null && latest.email_flags != null
                && !latest.email_flags.contains(Gale.EmailFlags.UNREAD))
                read_selected = true;

            if (conversation.is_flagged()) {
                starred_selected = true;
            } else {
                unstarred_selected = true;
            }
        }
        get_window_action(ACTION_MARK_AS_READ).set_enabled(
            is_supported && unread_selected
        );
        get_window_action(ACTION_MARK_AS_UNREAD).set_enabled(
            is_supported && read_selected
        );
        get_window_action(ACTION_MARK_AS_STARRED).set_enabled(
            is_supported && unstarred_selected
        );
        get_window_action(ACTION_MARK_AS_UNSTARRED).set_enabled(
            is_supported && starred_selected
        );

        // If we're in Drafts/Outbox, we also shouldn't set a message as junk
        get_window_action(ACTION_TOGGLE_JUNK).set_enabled(
            !this.conversation_list_view.selected.is_empty &&
            is_action_supported((f) => (
                f is Gale.FolderSupport.Move &&
                f.used_as != DRAFTS &&
                f.used_as != OUTBOX
            ))
        );
    }

    private void on_mark_conversations(Gee.Collection<Gale.App.Conversation> conversations,
                                       Gale.NamedFlag flag) {
        Gale.Folder? location = get_location(conversations);
        if (location != null || this.merged_view != NONE) {
            this.controller.mark_conversations.begin(
                location,
                conversations,
                flag,
                true,
                (obj, res) => {
                    try {
                        this.controller.mark_conversations.end(res);
                    } catch (GLib.Error err) {
                        handle_command_error(location, err);
                    }
                }
            );
        }
    }

    /** Acts on a single conversation, leaving the selection alone. */
    private void on_row_action(Gale.App.Conversation target,
                               ConversationList.RowAction action) {
        do_row_action.begin(target, action);
    }

    private async void do_row_action(Gale.App.Conversation target,
                                     ConversationList.RowAction action) {
        Gale.Folder location = target.base_folder;
        var conversations = new Gee.LinkedList<Gale.App.Conversation>();
        conversations.add(target);
        bool is_unselected = !(
            target in this.conversation_list_view.selected
        );
        if (is_unselected) {
            this.unselected_targets.add(target);
        }
        try {
            switch (action) {
            case TOGGLE_READ:
                yield this.controller.mark_conversations(
                    location,
                    conversations,
                    Gale.EmailFlags.UNREAD,
                    !target.is_unread()
                );
                break;

            case TOGGLE_STAR:
                yield this.controller.mark_conversations(
                    location,
                    conversations,
                    Gale.EmailFlags.FLAGGED,
                    !target.is_flagged()
                );
                break;

            case ARCHIVE:
            case TRASH:
                yield this.controller.move_conversations_special(
                    location,
                    action == ARCHIVE
                    ? Gale.Folder.SpecialUse.ARCHIVE
                    : Gale.Folder.SpecialUse.TRASH,
                    conversations
                );
                break;

            case DELETE:
                var removable = location as Gale.FolderSupport.Remove;
                if (removable != null &&
                    yield prompt_delete_conversations(1)) {
                    yield this.controller.delete_conversations(
                        removable, conversations
                    );
                }
                break;
            }
        } catch (GLib.Error err) {
            handle_error(location.account.information, err);
        }
        if (is_unselected) {
            this.unselected_targets.remove(target);
        }
    }

    private void on_mark_as_read() {
        Gale.Folder? location = get_location(
            this.conversation_list_view.selected
        );
        if (location != null || this.merged_view != NONE) {
            this.controller.mark_conversations.begin(
                location,
                this.conversation_list_view.selected,
                Gale.EmailFlags.UNREAD,
                false,
                (obj, res) => {
                    try {
                        this.controller.mark_conversations.end(res);
                    } catch (GLib.Error err) {
                        handle_command_error(location, err);
                    }
                }
            );
        }
        this.conversation_list_view.selection_mode_enabled = false;
    }

    private void on_mark_as_unread() {
        Gale.Folder? location = get_location(
            this.conversation_list_view.selected
        );
        if (location != null || this.merged_view != NONE) {
            this.controller.mark_conversations.begin(
                location,
                this.conversation_list_view.selected,
                Gale.EmailFlags.UNREAD,
                true,
                (obj, res) => {
                    try {
                        this.controller.mark_conversations.end(res);
                    } catch (GLib.Error err) {
                        handle_command_error(location, err);
                    }
                }
            );
        }
        this.conversation_list_view.selection_mode_enabled = false;
    }

    private void on_mark_as_starred() {
        Gale.Folder? location = get_location(
            this.conversation_list_view.selected
        );
        if (location != null || this.merged_view != NONE) {
            this.controller.mark_conversations.begin(
                location,
                this.conversation_list_view.selected,
                Gale.EmailFlags.FLAGGED,
                true,
                (obj, res) => {
                    try {
                        this.controller.mark_conversations.end(res);
                    } catch (GLib.Error err) {
                        handle_command_error(location, err);
                    }
                }
            );
        }
        this.conversation_list_view.selection_mode_enabled = false;
    }

    private void on_mark_as_unstarred() {
        Gale.Folder? location = get_location(
            this.conversation_list_view.selected
        );
        if (location != null || this.merged_view != NONE) {
            this.controller.mark_conversations.begin(
                location,
                this.conversation_list_view.selected,
                Gale.EmailFlags.FLAGGED,
                false,
                (obj, res) => {
                    try {
                        this.controller.mark_conversations.end(res);
                    } catch (GLib.Error err) {
                        handle_command_error(location, err);
                    }
                }
            );
        }
        this.conversation_list_view.selection_mode_enabled = false;
    }

    private void on_mark_as_junk_toggle() {
        Gale.Folder? source = get_selected_location();
        if (source != null || this.merged_view != NONE) {
            Gale.Folder.SpecialUse destination =
                (source == null || source.used_as != JUNK)
                ? Gale.Folder.SpecialUse.JUNK
                : Gale.Folder.SpecialUse.INBOX;
            this.controller.move_conversations_special.begin(
                source,
                destination,
                this.conversation_list_view.selected,
                (obj, res) => {
                    try {
                        this.controller.move_conversations_special.end(res);
                    } catch (GLib.Error err) {
                        handle_command_error(source, err);
                    }
                }
            );
        }
        this.conversation_list_view.selection_mode_enabled = false;
    }

    private void on_move_conversation(Gale.Folder destination) {
        Gale.FolderSupport.Move source =
            get_selected_location() as Gale.FolderSupport.Move;
        if (source != null && source.account == destination.account) {
            this.controller.move_conversations.begin(
                source,
                destination,
                this.conversation_list_view.selected,
                (obj, res) => {
                    try {
                        this.controller.move_conversations.end(res);
                    } catch (GLib.Error err) {
                        handle_error(source.account.information, err);
                    }
                }
            );

        }
        this.conversation_list_view.selection_mode_enabled = false;
    }

    private void on_label_popover_load(Components.LabelPopover popover) {
        var account = (
            get_location_account(get_selected_location())
            as Gale.AccountSupport.Labels
        );
        if (account != null) {
            popover.load(account, this.conversation_list_view.selected);
        }
    }

    private void on_label_conversations(Gee.Collection<Gale.App.Conversation> conversations,
                                        Gee.Collection<Gale.EmailLabel> to_add,
                                        Gee.Collection<Gale.EmailLabel> to_remove) {
        Gale.Folder? location = get_location(conversations);
        if (location != null) {
            this.controller.label_conversations.begin(
                location,
                conversations,
                to_add,
                to_remove,
                (obj, res) => {
                    try {
                        this.controller.label_conversations.end(res);
                    } catch (GLib.Error err) {
                        handle_error(location.account.information, err);
                    }
                }
            );
        }
        this.conversation_list_view.selection_mode_enabled = false;
    }

    private void on_label_removed(Gale.App.Conversation conversation,
                                  Gale.EmailLabel label) {
        on_label_conversations(
            Gale.Collection.single(conversation),
            Gee.Collection.empty<Gale.EmailLabel>(),
            Gale.Collection.single(label)
        );
    }

    private void on_label_activated(Gale.EmailLabel label) {
        ConversationListBox? current = this.conversation_viewer.current_list;
        var account = (
            current != null ? current.conversation.base_folder.account : null
        ) as Gale.AccountSupport.Labels;
        Gale.Folder? folder = (
            account != null ? account.get_label_folder(label) : null
        );
        if (folder != null) {
            this.select_folder.begin(folder, true);
        }
    }

    private void on_label_color_chosen(Gale.AccountSupport.Labels account,
                                       Gale.EmailLabel label,
                                       Gale.EmailLabel.Color? color) {
        account.set_label_color.begin(
            label,
            color,
            null,
            (obj, res) => {
                try {
                    account.set_label_color.end(res);
                } catch (GLib.Error err) {
                    handle_error(account.information, err);
                }
            }
        );
    }

    private void on_copy_conversation(Gale.Folder destination) {
        var labelled = destination.account as Gale.AccountSupport.Labels;
        Gale.EmailLabel? label = (
            labelled != null ? labelled.get_folder_label(destination) : null
        );
        if (label != null &&
            label.is_user_label &&
            destination.account == get_location_account(get_selected_location())) {
            // Unlike copying, this can be undone
            on_label_conversations(
                this.conversation_list_view.selected,
                Gale.Collection.single(label),
                Gee.Collection.empty<Gale.EmailLabel>()
            );
            return;
        }

        Gale.FolderSupport.Copy source =
            get_selected_location() as Gale.FolderSupport.Copy;
        if (source != null && source.account == destination.account) {
            this.controller.copy_conversations.begin(
                source,
                destination,
                this.conversation_list_view.selected,
                (obj, res) => {
                    try {
                        this.controller.copy_conversations.end(res);
                    } catch (GLib.Error err) {
                        handle_error(source.account.information, err);
                    }
                }
            );

        }
        this.conversation_list_view.selection_mode_enabled = false;
    }

    private void on_archive_conversation() {
        Gale.Folder? source = get_selected_location();
        if (source != null || this.merged_view != NONE) {
            this.controller.move_conversations_special.begin(
                source,
                ARCHIVE,
                this.conversation_list_view.selected,
                (obj, res) => {
                    try {
                        this.controller.move_conversations_special.end(res);
                    } catch (GLib.Error err) {
                        handle_command_error(source, err);
                    }
                }
            );
        }
        this.conversation_list_view.selection_mode_enabled = false;
    }

    private void on_trash_conversation() {
        Gale.Folder? source = get_selected_location();
        if (source != null || this.merged_view != NONE) {
            this.controller.move_conversations_special.begin(
                source,
                TRASH,
                this.conversation_list_view.selected,
                (obj, res) => {
                    try {
                        this.controller.move_conversations_special.end(res);
                    } catch (GLib.Error err) {
                        handle_command_error(source, err);
                    }
                }
            );
        }
        // No need to disable selection mode, handled by model change
    }

    private void on_delete_conversation() {
        do_delete_conversation.begin();
    }

    private async void do_delete_conversation() {
        var target = get_selected_location() as Gale.FolderSupport.Remove;
        if (target == null && this.merged_view == NONE)
            return;

        Gee.Collection<Gale.App.Conversation> conversations =
            this.conversation_list_view.selected;
        if (!yield prompt_delete_conversations(conversations.size))
            return;

        try {
            yield this.controller.delete_conversations(
                target,
                conversations);
        } catch (GLib.Error err) {
            handle_command_error(target, err);
        }

        // No need to disable selection mode, handled by model change
    }

    private void on_email_loaded(ConversationListBox view,
                                 Gale.Email loaded) {
        this.controller.email_loaded(
            view.conversation.base_folder.account.information,
            loaded
        );
    }

    private void on_email_mark(ConversationListBox view,
                               Gee.Collection<Gale.EmailIdentifier> messages,
                               Gale.NamedFlag? to_add,
                               Gale.NamedFlag? to_remove) {
        Gale.Folder? location = get_location(
            Gale.Collection.single(view.conversation)
        );
        if (location != null) {
            Gale.EmailFlags add_flags = null;
            if (to_add != null) {
                add_flags = new Gale.EmailFlags();
                add_flags.add(to_add);
            }
            Gale.EmailFlags remove_flags = null;
            if (to_remove != null) {
                remove_flags = new Gale.EmailFlags();
                remove_flags.add(to_remove);
            }
            this.controller.mark_messages.begin(
                location,
                Gale.Collection.single(view.conversation),
                messages,
                add_flags,
                remove_flags,
                null,
                (obj, res) => {
                    try {
                        this.controller.mark_messages.end(res);
                    } catch (GLib.Error err) {
                        handle_error(location.account.information, err);
                    }
                }
            );
        }
        this.conversation_list_view.selection_mode_enabled = false;
    }

    private void on_email_reply_to_sender(ConversationListBox view,
                                          Gale.Email target,
                                          string? quote) {
        this.create_composer.begin(
            view.conversation.base_folder.account, REPLY_SENDER, target, quote
        );
        this.conversation_list_view.selection_mode_enabled = false;
    }

    private void on_email_reply_to_all(ConversationListBox view,
                                       Gale.Email target,
                                       string? quote) {
        this.create_composer.begin(
            view.conversation.base_folder.account, REPLY_ALL, target, quote
        );
        this.conversation_list_view.selection_mode_enabled = false;
    }

    private void on_email_forward(ConversationListBox view,
                                  Gale.Email target,
                                  string? quote) {
        this.create_composer.begin(
            view.conversation.base_folder.account, FORWARD, target, quote
        );
        this.conversation_list_view.selection_mode_enabled = false;
    }

    private void on_email_trash(ConversationListBox view, Gale.Email target) {
        do_trash_email.begin(view, target);
    }

    private async void do_trash_email(ConversationListBox view, Gale.Email target) {
        Gale.Folder? source = get_location(
            Gale.Collection.single(view.conversation)
        );
        if (source == null)
            return;

        try {
            yield this.controller.move_messages_special(
                source,
                TRASH,
                Gale.Collection.single(view.conversation),
                Gale.Collection.single(target.id));
        } catch (GLib.Error err) {
            handle_error(source.account.information, err);
        }
    }

    private void on_email_delete(ConversationListBox view, Gale.Email target) {
        do_delete_email.begin(view, target);
    }

    private async void do_delete_email(ConversationListBox view, Gale.Email target) {
        Gale.FolderSupport.Remove? source =
            get_location(
                Gale.Collection.single(view.conversation)
            ) as Gale.FolderSupport.Remove;
        if (source == null || !yield prompt_delete_messages(1))
            return;

        try {
            yield this.controller.delete_messages(
                source,
                Gale.Collection.single(view.conversation),
                Gale.Collection.single(target.id));
        } catch (GLib.Error err) {
            handle_error(source.account.information, err);
        }
    }
}
