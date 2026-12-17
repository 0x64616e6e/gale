/* Copyright 2016 Software Freedom Conservancy Inc.
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later).  See the COPYING file in this distribution.
 */

/**
 * The header bar for a composer.
 *
 * Depending on the composer's presentation mode, this is either used
 * as a window's header bar or displayed inside the composer itself.
 */
[GtkTemplate (ui = "/org/gnome/Geary/composer-header.ui")]
public class Composer.Header : Adw.Bin {


    public bool show_save_and_close {
        get { return this.save_and_close_button.visible; }
        set { this.save_and_close_button.visible = value; }
    }

    public bool show_send {
        get { return this.send_button.visible; }
        set { this.send_button.visible = value; }
    }

    private Application.Configuration config;
    private Widget.PresentationMode mode = NONE;

    [GtkChild] private unowned Adw.BreakpointBin breakpoint_bin;

    [GtkChild] private unowned Adw.HeaderBar headerbar;

    [GtkChild] private unowned Adw.WindowTitle window_title;
    [GtkChild] private unowned Gtk.Button recipients_button;
    [GtkChild] private unowned Gtk.Label recipients_label;

    [GtkChild] private unowned Gtk.Button detach_button;
    [GtkChild] private unowned Gtk.Button save_and_close_button;
    [GtkChild] private unowned Gtk.Button send_button;

    /** Fired when the user wants to expand a compact composer. */
    public signal void expand_composer();


    public Header(Application.Configuration config) {
        this.config = config;
        this.breakpoint_bin.notify["current-breakpoint"].connect(
            update_visibility
        );
    }

    public void set_title(string title) {
        this.window_title.title = title;
    }

    public void set_recipients(string label, string tooltip) {
        this.recipients_label.label = label;
        this.recipients_button.tooltip_text = tooltip;
    }

    internal void set_mode(Widget.PresentationMode mode) {
        this.mode = mode;
        update_visibility();

        this.headerbar.show_start_title_buttons = (
            mode == Widget.PresentationMode.DETACHED
        );
        this.headerbar.show_end_title_buttons = (
            mode == Widget.PresentationMode.DETACHED ||
            (mode == Widget.PresentationMode.PANED &&
             this.config.desktop_environment != UNITY)
        );
    }

    private void update_visibility() {
        // Make space for the title buttons when there isn't much. The
        // title isn't much use then, since it would be ellipsized
        // after a few letters.
        bool is_narrow = (this.breakpoint_bin.current_breakpoint != null);
        bool has_title = (this.mode == DETACHED || this.mode == PANED);

        this.window_title.visible = has_title && !is_narrow;
        this.recipients_button.visible = (this.mode == INLINE_COMPACT);
        this.detach_button.visible = (
            this.mode != DETACHED && !(this.mode == PANED && is_narrow)
        );
    }

    [GtkCallback]
    private void on_recipients_button_clicked() {
        expand_composer();
    }

}
