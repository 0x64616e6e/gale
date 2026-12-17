/*
 * Copyright 2016 Software Freedom Conservancy Inc.
 * Copyright 2019 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * A container for composers displayed inline in a conversation.
 *
 * Adding a composer to this container places it in {@link
 * Widget.PresentationMode.INLINE} or {@link
 * Widget.PresentationMode.INLINE_COMPACT} mode.
 */
public class Composer.Embed : Adw.Bin, Container {

    // The body grows along with its content from this height, until
    // the composer fills the whole conversation viewer
    private const int MIN_BODY_HEIGHT = 200;


    static construct {
        set_css_name("geary-composer-embed");
    }


    /** {@inheritDoc} */
    public Gtk.ApplicationWindow? top_window {
        get { return get_root() as Gtk.ApplicationWindow; }
    }

    /** The email this composer was originally a reply to. */
    public Geary.Email referred { get; private set; }

    /** {@inheritDoc} */
    internal Widget composer { get; set; }

    private Gtk.ScrolledWindow outer_scroller;
    private Gtk.EventControllerScroll body_scroll;


    /** Emitted when the container is closed. */
    public signal void vanished();


    public Embed(Geary.Email referred,
                 Widget composer,
                 Gtk.ScrolledWindow outer_scroller) {
        this.referred = referred;
        this.composer = composer;
        this.composer.embed_header();

        Widget.PresentationMode mode = INLINE_COMPACT;
        if (composer.context_type == FORWARD ||
            composer.has_multiple_from_addresses ||
            composer.has_modified_recipients) {
            mode = INLINE;
        }
        composer.set_mode(mode);

        this.outer_scroller = outer_scroller;

        add_css_class("geary-composer-embed");
        this.halign = Gtk.Align.FILL;
        this.vexpand = true;
        this.vexpand_set = true;

        this.child = composer;

        WebView body = composer.editor.body;
        body.height_request = MIN_BODY_HEIGHT;
        body.notify["preferred-height"].connect(update_body_height);
        outer_scroller.vadjustment.notify["page-size"].connect(
            update_body_height
        );

        this.body_scroll = new Gtk.EventControllerScroll(VERTICAL);
        this.body_scroll.propagation_phase = CAPTURE;
        this.body_scroll.scroll.connect(on_body_scroll);
        body.add_controller(this.body_scroll);
    }

    /** {@inheritDoc} */
    public void close() {
        // The composer may be about to be moved to a window
        WebView body = this.composer.editor.body;
        body.notify["preferred-height"].disconnect(update_body_height);
        body.remove_controller(this.body_scroll);
        body.height_request = -1;
        this.outer_scroller.vadjustment.notify["page-size"].disconnect(
            update_body_height
        );
        this.composer.free_header();
        this.child = null;

        // This must come last, since it causes the embed to be removed
        // from its parent, which may well hold the only reference to it
        vanished();
    }

    private void update_body_height() {
        WebView body = this.composer.editor.body;
        int max = MIN_BODY_HEIGHT;
        if (body.get_height() > 0) {
            int others = get_height() - body.get_height();
            max = (int) this.outer_scroller.vadjustment.page_size - others;
        }
        body.height_request = int.max(
            MIN_BODY_HEIGHT, int.min(body.preferred_height, max)
        );
    }

    // Diverts scroll events destined for the body to the
    // conversation's scrolled window where appropriate.
    //
    // The aim is to let the user scroll through the conversation
    // itself, and also scroll the composer's body, in a reasonably
    // natural way.
    private bool on_body_scroll(Gtk.EventControllerScroll controller,
                                double dx,
                                double dy) {
        Gdk.ModifierType state = controller.get_current_event_state();
        if (dy == 0.0 || CONTROL_MASK in state) {
            return Gdk.EVENT_PROPAGATE;
        }

        Graphene.Rect bounds;
        if (!compute_bounds(this.outer_scroller, out bounds)) {
            return Gdk.EVENT_PROPAGATE;
        }
        Gtk.Adjustment adjustment = this.outer_scroller.vadjustment;
        double top = bounds.get_y();
        double bottom = top + bounds.get_height() - adjustment.page_size;

        double delta = dy;
        if (controller.get_unit() == WHEEL) {
            // Same as GtkScrolledWindow
            delta *= Math.pow(adjustment.page_size, 2.0 / 3.0);
        }

        WebView body = this.composer.editor.body;
        if (body.preferred_height > body.get_height()) {
            // The body itself can be scrolled, so let it do so when
            // all of the composer is visible.
            if (dy > 0.0 && (top > 0.0 || bottom > 0.0)) {
                delta = Math.fmin(delta, Math.fmax(top, bottom));
            } else if (dy < 0.0 && (top < 0.0 || bottom < 0.0)) {
                delta = Math.fmax(delta, Math.fmin(top, bottom));
            } else {
                return Gdk.EVENT_PROPAGATE;
            }
        }
        adjustment.value += delta;
        return Gdk.EVENT_STOP;
    }

}
