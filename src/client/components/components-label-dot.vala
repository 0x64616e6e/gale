/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Displays a label's colour as a dot, for use in place of an icon.
 */
public class Components.LabelDot : Gtk.Widget {


    private const int SIZE = 16;
    private const float RADIUS = 5.5f;


    /** The colour to display, or null for a neutral one. */
    public Geary.EmailLabel.Color? color {
        get { return this._color; }
        set {
            if (this._color != value) {
                this._color = value;
                queue_draw();
            }
        }
    }
    private Geary.EmailLabel.Color? _color = null;


    static construct {
        set_css_name("label-dot");
        set_accessible_role(PRESENTATION);
    }

    public LabelDot(Geary.EmailLabel.Color? color = null) {
        this.color = color;
        this.valign = CENTER;
    }

    public override void measure(Gtk.Orientation orientation,
                                 int for_size,
                                 out int minimum,
                                 out int natural,
                                 out int minimum_baseline,
                                 out int natural_baseline) {
        minimum = natural = SIZE;
        minimum_baseline = natural_baseline = -1;
    }

    public override void snapshot(Gtk.Snapshot snapshot) {
        Gdk.RGBA foreground = get_color();
        Gdk.RGBA fill = foreground;
        if (this.color != null) {
            fill = Util.Label.parse_color(this.color.background);
        } else {
            fill.alpha *= 0.35f;
        }
        // Some colours are close to that of the background
        Gdk.RGBA border = foreground;
        border.alpha *= 0.3f;

        var bounds = Graphene.Rect();
        bounds.init(
            get_width() / 2f - RADIUS, get_height() / 2f - RADIUS,
            RADIUS * 2, RADIUS * 2
        );
        var outline = Gsk.RoundedRect();
        outline.init_from_rect(bounds, RADIUS);
        snapshot.push_rounded_clip(outline);
        snapshot.append_color(fill, bounds);
        snapshot.pop();
        if (this.color != null) {
            snapshot.append_border(
                outline, { 1, 1, 1, 1 }, { border, border, border, border }
            );
        }
    }

}
