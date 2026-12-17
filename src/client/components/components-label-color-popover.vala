/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Lets the user choose one of the colours available for a label.
 */
public class Components.LabelColorPopover : Gtk.Popover {


    private const int COLUMNS = 6;

    private Gtk.FlowBox swatches = new Gtk.FlowBox();
    private Gee.List<Geary.EmailLabel.Color> colors;


    /** Fired when a colour was chosen, null is for having none. */
    public signal void color_chosen(Geary.EmailLabel.Color? color);


    public LabelColorPopover(Geary.EmailLabel label,
                             Gee.List<Geary.EmailLabel.Color> colors) {
        this.colors = colors;

        this.swatches.selection_mode = NONE;
        this.swatches.homogeneous = true;
        this.swatches.min_children_per_line = COLUMNS;
        this.swatches.max_children_per_line = COLUMNS;
        this.swatches.update_property(
            /// Translators: Accessible name for the list of colours to
            /// choose from for a label
            Gtk.AccessibleProperty.LABEL, _("Label color"), -1
        );
        string[] classes = Util.Label.get_color_classes(colors);
        for (int i = 0; i < colors.size; i++) {
            bool is_current = colors[i].equal_to(label.color);
            var swatch = new Gtk.Image();
            swatch.add_css_class("geary-label-swatch");
            swatch.add_css_class(classes[i]);
            swatch.halign = CENTER;
            swatch.valign = CENTER;
            if (is_current) {
                swatch.icon_name = "object-select-symbolic";
            }

            string name = Util.Label.get_color_name(colors[i]);
            var child = new Gtk.FlowBoxChild();
            child.child = swatch;
            child.tooltip_text = name;
            child.update_property(Gtk.AccessibleProperty.LABEL, name, -1);
            child.update_state(
                Gtk.AccessibleState.SELECTED, is_current, -1
            );
            this.swatches.append(child);
        }
        this.swatches.child_activated.connect((child) => {
                choose(this.colors[child.get_index()]);
            });

        /// Translators: Button label, makes a label have no colour
        var none = new Gtk.Button.with_mnemonic(_("_No Color"));
        none.sensitive = (label.color != null);
        none.add_css_class("flat");
        none.clicked.connect(() => choose(null));

        var box = new Gtk.Box(VERTICAL, 6);
        box.append(this.swatches);
        box.append(none);
        this.child = box;
    }

    private void choose(Geary.EmailLabel.Color? color) {
        popdown();
        color_chosen(color);
    }

}
