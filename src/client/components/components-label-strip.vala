/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Displays any number of labels as chips on a single line.
 *
 * Labels that don't fit the available space are replaced by their
 * number. This draws the chips itself rather than having a widget for
 * each, since there may be thousands in a conversation list. For chips
 * that can be interacted with, see {@link LabelChip}.
 *
 * The labels are not part of the accessibility tree, so widgets using
 * this need to mention them in their description.
 */
public class Components.LabelStrip : Gtk.Widget {


    private const int SPACING = 4;
    private const int PADDING_X = 6;
    private const int PADDING_Y = 1;
    private const int MIN_CHIP_WIDTH = 40;
    private const int MAX_CHIP_WIDTH = 130;


    /** A label with the position of its chip. */
    private class Chip {

        public Geary.EmailLabel label;
        public Pango.Layout layout;
        public int natural_width = 0;
        public int x = 0;
        public int width = 0;

        public Chip(Geary.EmailLabel label, Pango.Layout layout) {
            this.label = label;
            this.layout = layout;
        }

    }


    private Gee.List<Chip> chips = new Gee.ArrayList<Chip>();
    private int n_visible = 0;

    // Shows the number of labels that don't fit
    private Pango.Layout more_layout;
    private int more_x = 0;
    private int more_width = 0;


    static construct {
        set_css_name("label-strip");
        set_accessible_role(PRESENTATION);
    }

    public LabelStrip() {
        this.valign = CENTER;
        this.has_tooltip = true;
        this.more_layout = create_pango_layout(null);
    }

    /** Sets the labels to be displayed. */
    public void set_labels(Gee.Collection<Geary.EmailLabel> labels) {
        this.chips.clear();
        foreach (var label in labels) {
            var layout = create_pango_layout(label.display_name);
            layout.set_single_paragraph_mode(true);
            this.chips.add(new Chip(label, layout));
        }
        this.n_visible = 0;
        queue_resize();
        queue_draw();
    }

    public override void measure(Gtk.Orientation orientation,
                                 int for_size,
                                 out int minimum,
                                 out int natural,
                                 out int minimum_baseline,
                                 out int natural_baseline) {
        minimum = natural = 0;
        minimum_baseline = natural_baseline = -1;
        if (this.chips.is_empty) {
            return;
        }
        if (orientation == HORIZONTAL) {
            update_natural_widths();
            foreach (var chip in this.chips) {
                natural += chip.natural_width + SPACING;
            }
            natural -= SPACING;
            minimum = int.min(this.chips[0].natural_width, MIN_CHIP_WIDTH);
            if (this.chips.size > 1) {
                minimum += SPACING + get_more_width(this.chips.size - 1);
            }
        } else {
            int height;
            this.chips[0].layout.get_pixel_size(null, out height);
            minimum = natural = height + PADDING_Y * 2;
        }
    }

    public override void size_allocate(int width, int height, int baseline) {
        update_natural_widths();
        int remaining = -SPACING;
        foreach (var chip in this.chips) {
            remaining += chip.natural_width + SPACING;
        }

        int x = 0;
        this.n_visible = 0;
        foreach (var chip in this.chips) {
            int available = width - x;
            int hidden = this.chips.size - this.n_visible - 1;
            if (remaining > available && hidden > 0) {
                available -= SPACING + get_more_width(hidden);
            }
            if (available < int.min(chip.natural_width, MIN_CHIP_WIDTH)) {
                break;
            }
            chip.x = x;
            chip.width = int.min(chip.natural_width, available);
            x += chip.width + SPACING;
            remaining -= chip.natural_width + SPACING;
            this.n_visible++;
        }

        int n_hidden = this.chips.size - this.n_visible;
        this.more_x = x;
        this.more_width = n_hidden > 0 ? get_more_width(n_hidden) : 0;
        if (this.more_x + this.more_width > width) {
            this.more_width = 0;
        }

        // Any space that is not enough for another chip goes to the
        // start, as this is for the end of a line
        int used = x - SPACING;
        if (this.more_width > 0) {
            used = this.more_x + this.more_width;
        }
        int offset = int.max(width - used, 0);
        foreach (var chip in this.chips) {
            chip.x += offset;
        }
        this.more_x += offset;
    }

    public override void snapshot(Gtk.Snapshot snapshot) {
        Gdk.RGBA foreground = get_color();
        Gdk.RGBA neutral = foreground;
        neutral.alpha *= 0.12f;

        for (int i = 0; i < this.n_visible; i++) {
            var chip = this.chips[i];
            var color = chip.label.color;
            snapshot_chip(
                snapshot, chip.layout, chip.x, chip.width,
                color != null
                ? Util.Label.parse_color(color.background)
                : neutral,
                color != null
                ? Util.Label.get_text_color(color)
                : foreground
            );
        }
        if (this.more_width > 0) {
            // Also used, and hence changed, when measuring
            get_more_width(this.chips.size - this.n_visible);
            snapshot_chip(
                snapshot, this.more_layout, this.more_x, this.more_width,
                neutral, foreground
            );
        }
    }

    public override bool query_tooltip(int x,
                                       int y,
                                       bool keyboard,
                                       Gtk.Tooltip tooltip) {
        if (this.chips.is_empty) {
            return false;
        }
        string[] names = {};
        foreach (var chip in this.chips) {
            names += chip.label.name;
        }
        tooltip.set_text(string.joinv("\n", names));
        return true;
    }

    private void snapshot_chip(Gtk.Snapshot snapshot,
                               Pango.Layout layout,
                               int x,
                               int width,
                               Gdk.RGBA background,
                               Gdk.RGBA text) {
        int height = get_height();
        if (get_direction() == RTL) {
            x = get_width() - x - width;
        }

        var bounds = Graphene.Rect();
        bounds.init(x, 0, width, height);
        var outline = Gsk.RoundedRect();
        outline.init_from_rect(bounds, height / 2f);
        snapshot.push_rounded_clip(outline);
        snapshot.append_color(background, bounds);
        snapshot.pop();

        // For colours that are close to that of the row
        Gdk.RGBA border = text;
        border.alpha *= Adw.StyleManager.get_default().high_contrast ? 0.8f : 0.2f;
        snapshot.append_border(
            outline, { 1, 1, 1, 1 }, { border, border, border, border }
        );

        int text_width, text_height;
        layout.set_width((width - PADDING_X * 2) * Pango.SCALE);
        layout.set_ellipsize(END);
        // The width would otherwise be used to align RTL text
        layout.set_alignment(
            get_direction() == RTL
            ? Pango.Alignment.RIGHT
            : Pango.Alignment.LEFT
        );
        layout.set_auto_dir(false);
        layout.get_pixel_size(out text_width, out text_height);
        snapshot.save();
        snapshot.translate({ x + PADDING_X, (height - text_height) / 2 });
        snapshot.append_layout(layout, text);
        snapshot.restore();
    }

    private void update_natural_widths() {
        foreach (var chip in this.chips) {
            chip.natural_width = int.min(
                get_text_width(chip.layout) + PADDING_X * 2, MAX_CHIP_WIDTH
            );
        }
    }

    private int get_more_width(int count) {
        /// Translators: Shown after a conversation's first labels if
        /// there's no space for them all, the substitution is the
        /// number of labels not shown
        string text = _("+%d").printf(count);
        // The sign would otherwise go to the other side in RTL layouts
        this.more_layout.set_text("\u200e" + text, -1);
        return get_text_width(this.more_layout) + PADDING_X * 2;
    }

    private int get_text_width(Pango.Layout layout) {
        int width;
        layout.set_width(-1);
        layout.get_pixel_size(out width, null);
        return width;
    }

}
