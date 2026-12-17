/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Displays a label as a chip that can be activated and removed.
 *
 * For displaying labels only, see {@link LabelStrip}.
 */
public class Components.LabelChip : Gtk.Box {


    /** The label being displayed. */
    public Geary.EmailLabel label { get; private set; }

    private Gtk.Button name_button = new Gtk.Button();
    private Gtk.Label name_label = new Gtk.Label(null);
    private Gtk.Button remove_button = new Gtk.Button.from_icon_name(
        "window-close-symbolic"
    );
    private string? color_class = null;


    /** Fired when the user wants to see other email with the label. */
    public signal void activated();

    /** Fired when the user wants to remove the label. */
    public signal void removed();


    public LabelChip(Geary.EmailLabel label) {
        this.label = label;
        this.valign = CENTER;
        add_css_class("geary-label-chip");

        this.name_label.ellipsize = END;
        this.name_label.max_width_chars = 24;
        this.name_button.child = this.name_label;
        this.name_button.add_css_class("flat");
        this.name_button.clicked.connect(() => activated());
        append(this.name_button);

        this.remove_button.add_css_class("flat");
        this.remove_button.clicked.connect(() => removed());
        append(this.remove_button);

        update();
    }

    /** Updates the chip after the label was changed. */
    public void update() {
        this.name_label.label = this.label.display_name;

        /// Translators: Tooltip for a label of a conversation, clicking
        /// it shows all conversations that have it. The substitution is
        /// the label's name.
        string show = _("Show “%s”").printf(this.label.name);
        this.name_button.tooltip_text = show;
        this.name_button.update_property(
            Gtk.AccessibleProperty.LABEL, show, -1
        );
        /// Translators: Tooltip for a button that removes a label from
        /// a conversation. The substitution is the label's name.
        string remove = _("Remove “%s”").printf(this.label.name);
        this.remove_button.tooltip_text = remove;
        this.remove_button.update_property(
            Gtk.AccessibleProperty.LABEL, remove, -1
        );

        if (this.color_class != null) {
            remove_css_class(this.color_class);
            remove_css_class("colored");
            this.color_class = null;
        }
        if (this.label.color != null) {
            this.color_class = Util.Label.get_color_classes(
                Geary.Collection.single(this.label.color)
            )[0];
            add_css_class(this.color_class);
            add_css_class("colored");
        }
    }

}
