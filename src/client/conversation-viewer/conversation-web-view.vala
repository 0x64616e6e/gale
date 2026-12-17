/*
 * Copyright © 2016 Software Freedom Conservancy Inc.
 * Copyright © 2017-2020 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later).  See the COPYING file in this distribution.
 */

public class ConversationWebView : Components.WebView {


    private const string DECEPTIVE_LINK_CLICKED = "deceptive_link_clicked";

    // Keys that WebKit would otherwise use for scrolling, but which
    // are used for navigating around in ConversationListBox instead.
    private const uint[] NAVIGATION_KEYVALS = {
        Gdk.Key.space,
        Gdk.Key.KP_Space,
        Gdk.Key.Up,
        Gdk.Key.KP_Up,
        Gdk.Key.Down,
        Gdk.Key.KP_Down,
        Gdk.Key.Page_Up,
        Gdk.Key.KP_Page_Up,
        Gdk.Key.Page_Down,
        Gdk.Key.KP_Page_Down,
        Gdk.Key.Home,
        Gdk.Key.KP_Home,
        Gdk.Key.End,
        Gdk.Key.KP_End
    };

    /** Specifies the type of deceptive link text when clicked. */
    public enum DeceptiveText {
        // Keep this in sync with JS ConversationPageState
        /** No deceptive text found. */
        NOT_DECEPTIVE = 0,
        /** The link had an invalid HREF value. */
        DECEPTIVE_HREF = 1,
        /** The domain of the link's text did not match the HREF. */
        DECEPTIVE_DOMAIN = 2;
    }

    private const uint MAX_FIND_MATCHES = 128;

    private static WebKit.UserStyleSheet? app_stylesheet = null;
    private static WebKit.UserScript? app_script = null;

    public static new void load_resources()
        throws Error {
        ConversationWebView.app_script = Components.WebView.load_app_script(
            "conversation-web-view.js"
        );
        ConversationWebView.app_stylesheet = Components.WebView.load_app_stylesheet(
            "conversation-web-view.css"
        );
    }


    /** The number of highlighted search matches. */
    public uint match_count { get; private set; default = 0; }

    private int current_match = 0;

    /** Emitted when the user clicks on a link with deceptive text. */
    public signal void deceptive_link_clicked(
        DeceptiveText reason, string text, string href, Gdk.Rectangle location
    );


    /**
     * Constructs a new web view for displaying an email message body.
     *
     * A new WebKitGTK WebProcess will be constructed for this view.
     */
    public ConversationWebView(Application.Configuration config, GLib.File? cache_dir) {
        base(config, cache_dir);
        init();

        // These only need to be added when creating a new WebProcess,
        // not when sharing one
        this.user_content_manager.add_script(ConversationWebView.app_script);
        this.user_content_manager.add_style_sheet(ConversationWebView.app_stylesheet);
    }

    /**
     * Constructs a new web view for displaying an email message body.
     *
     * The WebKitGTK WebProcess will be shared with the related view's
     * process.
     */
    internal ConversationWebView.with_related_view(
        Application.Configuration config,
        ConversationWebView related
    ) {
        base.with_related_view(config, related);
        init();
    }

    /**
     * Returns the current selection, for prefill as find text.
     */
    public async string? get_selection_for_find() throws Error{
        return yield call_returning<string?>(
            Util.JS.callable("getSelectionForFind"), null
        );
    }

    /**
     * Returns the current selection, for quoting in a message.
     */
    public async string? get_selection_for_quoting() throws Error {
        return yield call_returning<string?>(
            Util.JS.callable("getSelectionForQuoting"), null
        );
    }

    /**
     * Returns the y value for a element, by its id
     */
    public async int? get_anchor_target_y(string anchor_body)
        throws GLib.Error {
        int? y = yield call_returning<int?>(
            Util.JS.callable("getAnchorTargetY").string(anchor_body), null
        );
        return (y != null && y >= 0) ? to_widget_pixels(y) : y;
    }

    /**
     * Highlights user search terms in the message view.
     *
     * Returns the number of matching search terms.
     */
    public async uint highlight_search_terms(Gee.Collection<string> terms,
                                             GLib.Cancellable cancellable)
        throws GLib.IOError.CANCELLED {
        WebKit.FindController controller = get_find_controller();

        // Remove existing highlights
        unmark_search_terms();

        // XXX WK2 doesn't deal with the multiple highlighting
        // required by search folder matches, only single highlighting
        // for a fine-like interface. For now, just highlight the
        // first term

        uint found = 0;
        bool finished = false;

        SourceFunc callback = this.highlight_search_terms.callback;
        ulong found_handler = controller.found_text.connect((count) => {
                if (!finished) {
                    found = count;
                    callback();
                }
            });
        ulong not_found_handler = controller.failed_to_find_text.connect(() => {
                if (!finished) {
                    callback();
                }
            });
        ulong cancelled_handler = cancellable.cancelled.connect(() => {
                if (!finished) {
                    // Do this at idle since per the docs for
                    // GLib.Cancellable.disconnect, disconnecting a
                    // handler from within a handler causes a deadlock.
                    GLib.Idle.add(() => callback());
                }
            });

        controller.search(
            Geary.Collection.first(terms),
            WebKit.FindOptions.CASE_INSENSITIVE |
            WebKit.FindOptions.WRAP_AROUND,
            MAX_FIND_MATCHES
        );

        yield;

        finished = true;
        controller.disconnect(found_handler);
        controller.disconnect(not_found_handler);
        cancellable.disconnect(cancelled_handler);

        if (cancellable.is_cancelled()) {
            throw new IOError.CANCELLED(
                "ConversationWebView highlight search terms cancelled"
            );
        }

        // WebKit returns uint.MAX if there are more matches than the
        // specified maximum
        found = uint.min(found, MAX_FIND_MATCHES);
        this.match_count = found;
        this.current_match = 0;
        return found;
    }

    /**
     * Selects the given highlighted search match.
     *
     * Returns the position of the top of the match in the view, or
     * -1 if it is not known.
     */
    public async int show_match(int index) throws GLib.Error {
        // WebKit only lets us step through matches, so work out how
        // far away the match is from the current one.
        WebKit.FindController controller = get_find_controller();
        while (this.current_match < index) {
            controller.search_next();
            this.current_match++;
        }
        while (this.current_match > index) {
            controller.search_previous();
            this.current_match--;
        }
        int? y = yield call_returning<int?>(
            Util.JS.callable("getSelectionY"), null
        );
        return (y != null && y >= 0) ? to_widget_pixels(y) : -1;
    }

    /**
     * Unmarks any search terms highlighted in the message view.
     */
    public void unmark_search_terms() {
        this.match_count = 0;
        this.current_match = 0;
        get_find_controller().search_finish();
    }

    private bool on_key_pressed(Gtk.EventControllerKey controller,
                                uint keyval,
                                uint keycode,
                                Gdk.ModifierType state) {
        // Pass these on to the list directly, since neither stopping
        // nor propagating the event would let the list have them.
        bool ret = Gdk.EVENT_PROPAGATE;
        Gdk.ModifierType modifiers = (
            state & Gtk.accelerator_get_default_mod_mask()
        );
        if ((modifiers == 0 || modifiers == SHIFT_MASK) &&
            keyval in NAVIGATION_KEYVALS) {
            var list = get_ancestor(typeof(Gtk.ListBox));
            if (list != null) {
                ret = controller.forward(list);
            }
        }
        return ret;
    }

    public override void measure(Gtk.Orientation orientation,
                                 int for_size,
                                 out int minimum,
                                 out int natural,
                                 out int minimum_baseline,
                                 out int natural_baseline) {
        if (orientation == Gtk.Orientation.HORIZONTAL) {
            // We always want the view to be sized according to the available
            // space in the parent, not by the width of the web view.
            minimum = natural = 0;
        } else {
            // XXX clamp height to something not too outrageous so we
            // don't get an XServer error trying to allocate a massive
            // window.
            const uint max_pixels = 8 * 1024 * 1024;
            int width = get_width();
            int height = this.preferred_height;
            if (height * width > max_pixels) {
                height = (int) Math.floor(max_pixels / (double) width);
            }

            minimum = natural = height;
        }

        minimum_baseline = natural_baseline = -1;
    }

    private void init() {
        register_message_callback(
            DECEPTIVE_LINK_CLICKED, on_deceptive_link_clicked
        );

        this.notify["preferred-height"].connect(() => queue_resize());

        Gtk.EventControllerKey controller = new Gtk.EventControllerKey();
        controller.propagation_phase = CAPTURE;
        controller.key_pressed.connect(on_key_pressed);
        add_controller(controller);
    }

    private void on_deceptive_link_clicked(GLib.Variant? parameters) {
        var dict = new GLib.VariantDict(parameters);
        uint reason = (uint) dict.lookup_value(
            "reason", GLib.VariantType.DOUBLE
        ).get_double();

        string href = dict.lookup_value(
            "href", GLib.VariantType.STRING
        ).get_string();

        string text = dict.lookup_value(
            "text", GLib.VariantType.STRING
        ).get_string();

        Gdk.Rectangle location = Gdk.Rectangle();
        var location_dict = new GLib.VariantDict(
            dict.lookup_value("location", GLib.VariantType.VARDICT)
        );
        location.x = to_widget_pixels(
            location_dict.lookup_value(
                "x", GLib.VariantType.DOUBLE
            ).get_double()
        );
        location.y = to_widget_pixels(
            location_dict.lookup_value(
                "y", GLib.VariantType.DOUBLE
            ).get_double()
        );
        location.width = to_widget_pixels(
            location_dict.lookup_value(
                "width", GLib.VariantType.DOUBLE
            ).get_double()
        );
        location.height = to_widget_pixels(
            location_dict.lookup_value(
                "height", GLib.VariantType.DOUBLE
            ).get_double()
        );

        deceptive_link_clicked(
            (DeceptiveText) reason, text, href, location
        );
    }

}
