/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * A label that can be applied to email in an account.
 *
 * Unlike folders, an email may have any number of labels. Accounts
 * keep one instance per label for as long as they are open, updating
 * its properties when the label is renamed or re-coloured, so
 * instances may be compared directly and used in property bindings.
 *
 * @see AccountSupport.Labels
 */
public class Geary.EmailLabel : BaseObject, Gee.Comparable<EmailLabel> {


    /** A label's background and text colours, as `#rrggbb` strings. */
    public class Color : BaseObject {

        /** The label's background colour. */
        public string background { get; private set; }

        /** The colour of text on top of the background. */
        public string text { get; private set; }


        public Color(string background, string text) {
            this.background = background.down();
            this.text = text.down();
        }

        /** Determines if both colours are the same as another's. */
        public bool equal_to(Color? other) {
            return (
                other != null &&
                this.background == other.background &&
                this.text == other.text
            );
        }

    }


    /** The label's opaque id, unique within its account. */
    public string id { get; private set; }

    /**
     * The label's full name.
     *
     * Nested labels have a name with each level separated by `/`.
     */
    public string name { get; private set; }

    /** The last component of the label's name. */
    public string display_name { get; private set; }

    /** Determines if the user created this label. */
    public bool is_user_label { get; private set; }

    /**
     * Determines if the label should be displayed next to email.
     *
     * The user may choose to list a label but not to have it shown on
     * the messages that have it.
     */
    public bool is_shown_on_email { get; private set; default = true; }

    /** The label's colours, or null if it has none. */
    public Color? color { get; private set; default = null; }


    public EmailLabel(string id,
                      string name,
                      bool is_user_label,
                      bool is_shown_on_email = true,
                      Color? color = null) {
        this.id = id;
        this.is_user_label = is_user_label;
        this.is_shown_on_email = is_shown_on_email;
        this.color = color;
        update_name(name);
    }

    /** Orders labels by name, ignoring case. */
    public int compare_to(EmailLabel other) {
        if (this == other) {
            return 0;
        }
        int cmp = this.name.casefold().collate(other.name.casefold());
        return cmp != 0 ? cmp : GLib.strcmp(this.id, other.id);
    }

    public string to_string() {
        return "%s (%s)".printf(this.name, this.id);
    }

    /** Updates mutable properties, returning true if any changed. */
    internal bool update(string name, bool is_shown_on_email, Color? color) {
        bool changed = false;
        if (this.name != name) {
            update_name(name);
            changed = true;
        }
        if (this.is_shown_on_email != is_shown_on_email) {
            this.is_shown_on_email = is_shown_on_email;
            changed = true;
        }
        bool same_color = this.color != null
            ? this.color.equal_to(color)
            : color == null;
        if (!same_color) {
            this.color = color;
            changed = true;
        }
        return changed;
    }

    private void update_name(string name) {
        string display_name = name;
        foreach (string part in name.split("/")) {
            if (part != "") {
                display_name = part;
            }
        }
        this.name = name;
        this.display_name = display_name;
    }

}
