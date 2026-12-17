/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/** Helpers for displaying an account's labels. */
namespace Util.Label {

    /** The minimum contrast WCAG asks for text of normal size. */
    private const double MIN_CONTRAST = 4.5;

    private global::Gtk.CssProvider? color_provider = null;
    private Gee.Map<string,string>? color_rules = null;

    /** Returns the colour for a `#rrggbb` string. */
    public Gdk.RGBA parse_color(string color) {
        var rgba = Gdk.RGBA();
        if (!rgba.parse(color)) {
            rgba.parse("#808080");
        }
        return rgba;
    }

    /**
     * Returns the colour for text on top of a label's background.
     *
     * Gmail lets people combine any two colours, and some of those it
     * offers itself are hard to read, so these are replaced.
     */
    public Gdk.RGBA get_text_color(Geary.EmailLabel.Color color) {
        var background = parse_color(color.background);
        var text = parse_color(color.text);
        if (get_contrast(text, background) < MIN_CONTRAST) {
            Gdk.RGBA black = { 0, 0, 0, 1 };
            Gdk.RGBA white = { 1, 1, 1, 1 };
            text = (
                get_contrast(black, background) > get_contrast(white, background)
                ? black
                : white
            );
        }
        return text;
    }

    /** Returns the WCAG contrast ratio of two opaque colours. */
    public double get_contrast(Gdk.RGBA a, Gdk.RGBA b) {
        double first = get_luminance(a);
        double second = get_luminance(b);
        return (
            (double.max(first, second) + 0.05) /
            (double.min(first, second) + 0.05)
        );
    }

    private double get_luminance(Gdk.RGBA color) {
        return (
            0.2126 * to_linear(color.red) +
            0.7152 * to_linear(color.green) +
            0.0722 * to_linear(color.blue)
        );
    }

    private double to_linear(double channel) {
        return (
            channel <= 0.04045
            ? channel / 12.92
            : Math.pow((channel + 0.055) / 1.055, 2.4)
        );
    }

    /**
     * Returns CSS classes that make a label's colours available.
     *
     * These define the variables `--label-bg-color` and
     * `--label-fg-color`. The result has one class for each of the
     * given colours. Adding new ones causes all styles to be updated,
     * so if many are needed get them at once.
     */
    public string[] get_color_classes(Gee.Collection<Geary.EmailLabel.Color> colors) {
        if (color_provider == null) {
            color_provider = new global::Gtk.CssProvider();
            color_rules = new Gee.HashMap<string,string>();
            // Valac warns about this, but only the rest of the class is
            // deprecated
            global::Gtk.StyleContext.add_provider_for_display(
                Gdk.Display.get_default(),
                color_provider,
                global::Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION
            );
        }

        string[] classes = {};
        bool is_changed = false;
        foreach (var color in colors) {
            var background = parse_color(color.background);
            var text = get_text_color(color);
            string name = "geary-label-%s-%s".printf(
                to_hex(background), to_hex(text)
            );
            classes += name;
            if (!color_rules.has_key(name)) {
                color_rules.set(
                    name,
                    ".%s { --label-bg-color: #%s; --label-fg-color: #%s; }\n".printf(
                        name, to_hex(background), to_hex(text)
                    )
                );
                is_changed = true;
            }
        }
        if (is_changed) {
            var css = new GLib.StringBuilder();
            foreach (string rule in color_rules.values) {
                css.append(rule);
            }
            color_provider.load_from_string(css.str);
        }
        return classes;
    }

    private string to_hex(Gdk.RGBA color) {
        return "%02x%02x%02x".printf(
            (uint) Math.round(color.red * 255),
            (uint) Math.round(color.green * 255),
            (uint) Math.round(color.blue * 255)
        );
    }

    /** Returns the full names of labels, separated by commas. */
    public string join_names(Gee.Collection<Geary.EmailLabel> labels) {
        string[] names = {};
        foreach (var label in labels) {
            names += label.name;
        }
        return string.joinv(", ", names);
    }

    /** Returns an approximate name of a label's background colour. */
    public string get_color_name(Geary.EmailLabel.Color color) {
        var rgba = parse_color(color.background);
        float hue, saturation, value;
        global::Gtk.rgb_to_hsv(
            rgba.red, rgba.green, rgba.blue,
            out hue, out saturation, out value
        );
        double luminance = get_luminance(rgba);

        string name;
        if (saturation < 0.08) {
            if (luminance > 0.9) {
                /// Translators: Name of a label's colour
                return C_("Label color", "White");
            }
            if (luminance < 0.01) {
                /// Translators: Name of a label's colour
                return C_("Label color", "Black");
            }
            /// Translators: Name of a label's colour
            name = C_("Label color", "Gray");
        } else if (hue < 0.03 || hue >= 0.97) {
            /// Translators: Name of a label's colour
            name = C_("Label color", "Red");
        } else if (hue < 0.11) {
            /// Translators: Name of a label's colour
            name = C_("Label color", "Orange");
        } else if (hue < 0.18) {
            /// Translators: Name of a label's colour
            name = C_("Label color", "Yellow");
        } else if (hue < 0.46) {
            /// Translators: Name of a label's colour
            name = C_("Label color", "Green");
        } else if (hue < 0.54) {
            /// Translators: Name of a label's colour
            name = C_("Label color", "Turquoise");
        } else if (hue < 0.69) {
            /// Translators: Name of a label's colour
            name = C_("Label color", "Blue");
        } else if (hue < 0.83) {
            /// Translators: Name of a label's colour
            name = C_("Label color", "Purple");
        } else {
            /// Translators: Name of a label's colour
            name = C_("Label color", "Pink");
        }

        if (luminance > 0.5) {
            /// Translators: Name of a light shade of a label's colour,
            /// the substitution is the colour's name, e.g. "Blue"
            name = C_("Label color", "Light %s").printf(name);
        } else if (luminance < 0.15) {
            /// Translators: Name of a dark shade of a label's colour,
            /// the substitution is the colour's name, e.g. "Blue"
            name = C_("Label color", "Dark %s").printf(name);
        }
        return name;
    }

}
