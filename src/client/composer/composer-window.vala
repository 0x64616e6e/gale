/*
 * Copyright 2016 Software Freedom Conservancy Inc.
 * Copyright 2019 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * A container for detached composers, i.e. in their own separate window.
 *
 * Adding a composer to this container places it in {@link
 * Widget.PresentationMode.DETACHED} mode.
 */
public class Composer.Window : Adw.ApplicationWindow, Container {


    private const int DEFAULT_WIDTH = 680;
    private const int DEFAULT_HEIGHT = 600;


    /** {@inheritDoc} */
    public Gtk.ApplicationWindow? top_window {
        get { return this; }
    }

    /** {@inheritDoc} */
    public new Application.Client application {
        get { return (Application.Client) base.get_application(); }
        set { base.set_application(value); }
    }

    /** {@inheritDoc} */
    internal Widget composer { get; set; }

    private Adw.ToolbarView toolbar_view;
    private bool is_closing = false;


    public Window(Widget composer, Application.Client application) {
        Object(application: application);
        this.width_request = 360;
        this.height_request = 294;
        load_window_geometry();

        this.composer = composer;
        this.composer.set_mode(DETACHED);

        // Create a new group for the window so attachment file
        // choosers do not block other main windows or composers.
        var group = new Gtk.WindowGroup();
        group.add_window(this);

        // XXX Bug 764622
        set_property("name", "GearyComposerWindow");
        add_css_class("geary-composer-box");

        this.toolbar_view = new Adw.ToolbarView();
        this.toolbar_view.content = this.composer;
        this.content = this.toolbar_view;

        this.composer.update_window_title();
        if (application.config.desktop_environment == UNITY) {
            composer.embed_header();
        } else {
            this.toolbar_view.add_top_bar(this.composer.header);
        }

        notify["is-active"].connect(on_is_active_changed);
        Util.Gtk.keep_alert_dialog_focus(this);

        // GTK would otherwise focus and select the contents of the
        // first entry
        this.composer.set_focus();
        this.present();
    }

    /** {@inheritDoc} */
    public new void close() {
        if (this.application.config.desktop_environment == UNITY) {
            this.composer.free_header();
        } else {
            this.toolbar_view.remove(this.composer.header);
        }
        this.toolbar_view.content = null;
        this.content = null;
        destroy();
    }

    private void on_is_active_changed() {
        if (this.is_active) {
            this.application.controller.window_focus_in();
        } else {
            this.application.controller.window_focus_out();
        }
    }

    private void load_window_geometry() {
        int[] size = this.application.config.get_composer_window_size();

        // Check the stored values are reasonable. It's not known yet
        // which monitor the window will be shown on, so accept
        // anything that fits on one of them.
        GLib.ListModel monitors = get_display().get_monitors();
        for (uint i = 0; i < monitors.get_n_items(); i++) {
            var monitor = (Gdk.Monitor) monitors.get_item(i);
            if (size[0] > 0 && size[0] <= monitor.geometry.width &&
                size[1] > 0 && size[1] <= monitor.geometry.height) {
                set_default_size(size[0], size[1]);
                return;
            }
        }
        set_default_size(DEFAULT_WIDTH, DEFAULT_HEIGHT);
    }

    private void save_window_geometry() {
        if (!this.maximized) {
            Gdk.Display? display = get_display();
            Gdk.Surface? surface = get_surface();
            if (display != null && surface != null) {
                Gdk.Monitor? monitor = display.get_monitor_at_surface(surface);

                // Only store if the values are reasonable-looking.
                if (monitor != null &&
                    this.default_width > 0 && this.default_width <= monitor.geometry.width &&
                    this.default_height > 0 && this.default_height <= monitor.geometry.height) {
                    this.application.config.set_composer_window_size({
                            this.default_width, this.default_height
                        });
                }
            }
        }
    }

    public override bool close_request() {
        save_window_geometry();

        // Use the toolbar_view content instead of the `composer` property
        // so we don't check with the composer if it has already been
        // removed from the container.
        Widget? child = this.toolbar_view.content as Widget;
        if (child != null) {
            if (!this.is_closing) {
                this.is_closing = true;
                child.conditional_close.begin(true, false, (obj, res) => {
                    var status = child.conditional_close.end(res);
                    this.is_closing = false;
                    if (status != CANCELLED &&
                        (this.toolbar_view.content == null || status == READY)) {
                        destroy();
                    }
                });
            }
            return Gdk.EVENT_STOP;
        }
        return Gdk.EVENT_PROPAGATE;
    }

}
