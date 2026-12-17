/*
 * Copyright 2019 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Displays technical details when a problem has been reported.
 */
[GtkTemplate (ui = "/io/github/dragosboca/Gale/problem-details-dialog.ui")]
public class Dialogs.ProblemDetailsDialog : Adw.Dialog {


    private const string ACTION_SEARCH_ACTIVATE = "activate-search";

    private const ActionEntry[] EDIT_ACTIONS = {
        { Action.Edit.COPY,  on_copy_clicked },
    };

    private const ActionEntry[] WINDOW_ACTIONS = {
        { ACTION_SEARCH_ACTIVATE, on_logs_search_activated },
    };

    public static void add_accelerators(Application.Client app) {
        app.add_window_accelerators(ACTION_SEARCH_ACTIVATE, { "<Ctrl>F" } );
    }


    [GtkChild] private unowned Adw.ViewStack stack;

    [GtkChild] private unowned Gtk.Button copy_button;

    [GtkChild] private unowned Gtk.ToggleButton search_button;

    private Components.InspectorErrorView error_pane;
    private Components.InspectorLogView log_pane;
    private Components.InspectorSystemView system_pane;

    private Gale.ErrorContext error;
    private Gale.AccountInformation? account;
    private Gale.ServiceInformation? service;


    public ProblemDetailsDialog(Application.Client application,
                                Gale.ProblemReport report) {
        Gale.AccountProblemReport? account_report =
            report as Gale.AccountProblemReport;
        Gale.ServiceProblemReport? service_report =
            report as Gale.ServiceProblemReport;

        this.error = report.error;
        this.account = (account_report != null) ? account_report.account : null;
        this.service = (service_report != null) ? service_report.service : null;

        // Edit actions
        GLib.SimpleActionGroup edit_actions = new GLib.SimpleActionGroup();
        edit_actions.add_action_entries(EDIT_ACTIONS, this);
        insert_action_group(Action.Edit.GROUP_NAME, edit_actions);

        // Window actions
        GLib.SimpleActionGroup window_actions = new GLib.SimpleActionGroup();
        window_actions.add_action_entries(WINDOW_ACTIONS, this);
        insert_action_group(Action.Window.GROUP_NAME, window_actions);

        this.error_pane = new Components.InspectorErrorView(
            error, account, service
        );

        this.log_pane = new Components.InspectorLogView(account);
        this.log_pane.load(report.earliest_log, report.latest_log);
        this.log_pane.record_selection_changed.connect(
            on_logs_selection_changed
        );

        this.system_pane = new Components.InspectorSystemView(
            application
        );

        /// Translators: Title for problem report dialog error
        /// information pane
        this.stack.add_titled_with_icon(
            this.error_pane, "error_pane", _("Details"),
            "dialog-error-symbolic"
        );
        /// Translators: Title for problem report dialog logs pane
        this.stack.add_titled_with_icon(
            this.log_pane, "log_pane", _("Logs"),
            "view-list-symbolic"
        );
        /// Translators: Title for problem report system information
        /// pane
        this.stack.add_titled_with_icon(
            this.system_pane, "system_pane", _("System"),
            "computer-symbolic"
        );
        update_ui();
    }

    [GtkCallback]
    private bool on_key_pressed(Gtk.EventControllerKey controller,
                                uint keyval,
                                uint keycode,
                                Gdk.ModifierType state) {
        if (this.log_pane.search_mode_enabled &&
            keyval == Gdk.Key.Escape) {
            // Only close the search, not the dialog
            this.search_button.active = false;
            return Gdk.EVENT_STOP;
        }

        // Start searching when typing anywhere in the dialog. This does
        // nothing if the logs are not visible, or the search entry
        // already has the focus.
        bool ret = controller.forward(this.log_pane);
        // Keep the button in sync if that started the search
        this.search_button.active = this.log_pane.search_mode_enabled;
        return ret;
    }

    private async void save(GLib.File dest,
                            GLib.Cancellable? cancellable)
        throws GLib.Error {
        GLib.FileIOStream dest_io = yield dest.replace_readwrite_async(
            null,
            false,
            GLib.FileCreateFlags.NONE,
            GLib.Priority.DEFAULT,
            cancellable
        );
        GLib.DataOutputStream out = new GLib.DataOutputStream(
            new GLib.BufferedOutputStream(dest_io.get_output_stream())
        );

        this.error_pane.save(
            @out, Components.Inspector.TextFormat.PLAIN, cancellable
        );
        out.put_string("\n");
        this.system_pane.save(
            @out, Components.Inspector.TextFormat.PLAIN, cancellable
        );
        out.put_string("\n");
        this.log_pane.save(
            @out, Components.Inspector.TextFormat.PLAIN, true, cancellable
        );

        yield out.close_async();
        yield dest_io.close_async();
    }

    private void update_ui() {
        bool logs_visible = this.stack.visible_child == this.log_pane;
        uint logs_selected = this.log_pane.count_selected_records();
        this.copy_button.set_sensitive(!logs_visible || logs_selected > 0);
        this.search_button.set_visible(logs_visible);
    }

    [GtkCallback]
    private void on_visible_child_changed() {
        update_ui();
    }

    private void on_copy_clicked() {
        GLib.MemoryOutputStream bytes = new GLib.MemoryOutputStream.resizable();
        GLib.DataOutputStream out = new GLib.DataOutputStream(bytes);
        try {
            if (this.stack.visible_child == this.error_pane) {
                this.error_pane.save(
                    @out, Components.Inspector.TextFormat.MARKDOWN, null
                );
            } else if (this.stack.visible_child == this.log_pane) {
                this.log_pane.save(
                    @out, Components.Inspector.TextFormat.MARKDOWN, false, null
                );
            } else if (this.stack.visible_child == this.system_pane) {
                this.system_pane.save(
                    @out, Components.Inspector.TextFormat.MARKDOWN, null
                );
            }

            // Ensure the data is a valid string
            out.put_byte(0, null);
        } catch (GLib.Error err) {
            warning(
                "Error saving inspector data for clipboard: %s",
                err.message
            );
        }

        string clipboard_value = (string) bytes.get_data();
        if (!Gale.String.is_empty(clipboard_value)) {
            get_clipboard().set_text(clipboard_value);
        }
    }

    [GtkCallback]
    private void on_save_as_clicked() {
        save_as.begin();
    }

    private async void save_as() {
        var dialog = new Gtk.FileDialog();
        dialog.title = _("Save As");
        dialog.accept_label = _("_Save");
        dialog.initial_name = new DateTime.now_local().format(
            "Gale Problem Report - %F %T.txt"
        );

        try {
            File? file = yield dialog.save(get_root() as Gtk.Window, null);
            if (file != null)
                yield this.save(file, null);
        } catch (Gtk.DialogError.DISMISSED err) {
            // All good, the user changed their mind
        } catch (Error err) {
            warning("Failed to save problem report data: %s", err.message);
        }
    }

    private void on_logs_selection_changed() {
        update_ui();
    }

    [GtkCallback]
    private void on_search_button_toggled() {
        this.log_pane.search_mode_enabled = this.search_button.active;
    }

    private void on_logs_search_activated() {
        this.stack.visible_child = this.log_pane;
        this.search_button.active = true;
    }

}
