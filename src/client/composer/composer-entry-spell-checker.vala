/*
 * Copyright 2026 Dragos Boca
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Underlines misspelled words in an entry row.
 *
 * Suggestions for the word at the text cursor are added to the
 * entry's context menu.
 */
public class Composer.EntrySpellChecker : Geary.BaseObject {


    private const string ACTION_GROUP = "spl";
    private const string ACTION_CORRECT = "correct";
    private const string ACTION_LEARN = "learn";
    private const int MAX_SUGGESTIONS = 6;


    /** The code of the language to check, or null to disable checking. */
    public string? language {
        get { return this._language; }
        set {
            this._language = value;
            this.checker = (value != null)
                ? new Spelling.Checker(Spelling.Provider.get_default(), value)
                : null;
            queue_update();
        }
    }
    private string? _language = null;

    // Updates are run when idle, by then the entry may be gone already
    private GLib.WeakRef entry;
    private weak Gtk.Text? text;
    private Spelling.Checker? checker = null;
    private GLib.SimpleActionGroup actions = new GLib.SimpleActionGroup();
    private uint update_id = 0;

    // The misspelled word at the cursor, if any, and its position in
    // characters
    private string? current_word = null;
    private int word_start = 0;
    private int word_end = 0;


    public EntrySpellChecker(Adw.EntryRow entry) {
        this.entry = GLib.WeakRef(entry);
        this.text = entry.get_delegate() as Gtk.Text;

        var correct = new GLib.SimpleAction(ACTION_CORRECT, VariantType.STRING);
        correct.activate.connect(on_correct);
        this.actions.add_action(correct);
        var learn = new GLib.SimpleAction(ACTION_LEARN, VariantType.STRING);
        learn.activate.connect(on_learn);
        this.actions.add_action(learn);
        entry.insert_action_group(ACTION_GROUP, this.actions);

        entry.changed.connect(queue_update);
        if (this.text != null) {
            this.text.notify["cursor-position"].connect(queue_update);

            // Clicking to open the context menu doesn't move the
            // cursor, but should show suggestions for the word clicked
            var click = new Gtk.GestureClick();
            click.button = Gdk.BUTTON_SECONDARY;
            click.propagation_phase = CAPTURE;
            click.pressed.connect(on_secondary_click);
            this.text.add_controller(click);
        }
    }

    ~EntrySpellChecker() {
        if (this.update_id != 0) {
            GLib.Source.remove(this.update_id);
        }
    }

    private void queue_update() {
        // The cursor is moved only after the text has changed, so
        // wait until both are up to date
        if (this.update_id == 0) {
            this.update_id = GLib.Idle.add(() => {
                    this.update_id = 0;
                    update();
                    return GLib.Source.REMOVE;
                });
        }
    }

    private void update() {
        var entry = this.entry.get() as Adw.EntryRow;
        if (entry == null) {
            return;
        }

        var attributes = new Pango.AttrList();
        string? current = null;
        if (this.checker != null) {
            string extra_chars = this.checker.get_extra_word_chars() ?? "";
            string value = entry.text;
            int cursor = entry.get_position();

            int offset = 0;      // in characters
            int index = 0;       // in bytes
            int start_offset = -1;
            int start_index = 0;
            unichar c = 0;
            bool more = true;
            while (more) {
                int next = index;
                more = value.get_next_char(ref next, out c);
                bool is_word = more && (
                    c.isalnum() || extra_chars.index_of_char(c) >= 0
                );
                if (is_word && start_offset < 0) {
                    start_offset = offset;
                    start_index = index;
                } else if (!is_word && start_offset >= 0) {
                    string word = value.slice(start_index, index);
                    if (!is_correct(word)) {
                        bool at_cursor = (
                            start_offset <= cursor && cursor <= offset
                        );
                        if (at_cursor) {
                            current = word;
                            this.word_start = start_offset;
                            this.word_end = offset;
                        }
                        // Don't nag about words still being typed
                        if (!at_cursor || cursor != offset || more) {
                            add_underline(attributes, start_index, index);
                        }
                    }
                    start_offset = -1;
                }
                index = next;
                offset++;
            }
        }
        entry.attributes = attributes;
        update_menu(current);
    }

    private bool is_correct(string word) {
        // Don't check words without letters, such as dates
        bool has_letters = false;
        int index = 0;
        unichar c = 0;
        while (word.get_next_char(ref index, out c)) {
            if (c.isalpha()) {
                has_letters = true;
                break;
            }
        }
        return !has_letters || this.checker.check_word(word, -1);
    }

    private void add_underline(Pango.AttrList attributes, uint start, uint end) {
        Pango.Attribute underline = Pango.attr_underline_new(ERROR);
        underline.start_index = start;
        underline.end_index = end;
        attributes.insert((owned) underline);

        // Same as used by WebKit in the body
        Pango.Attribute color = Pango.attr_underline_color_new(
            uint16.MAX, 0, 0
        );
        color.start_index = start;
        color.end_index = end;
        attributes.insert((owned) color);
    }

    private void update_menu(string? word) {
        // Setting the menu closes it if it is open
        if (this.text == null || word == this.current_word) {
            return;
        }
        this.current_word = word;
        GLib.Menu? menu = null;
        if (word != null) {
            menu = new GLib.Menu();
            var suggestions = new GLib.Menu();
            int count = 0;
            foreach (unowned string suggestion in
                     this.checker.list_corrections(word)) {
                if (count++ == MAX_SUGGESTIONS) {
                    break;
                }
                var item = new GLib.MenuItem(suggestion, null);
                item.set_action_and_target_value(
                    ACTION_GROUP + "." + ACTION_CORRECT,
                    new GLib.Variant.string(suggestion)
                );
                suggestions.append_item(item);
            }
            menu.append_section(null, suggestions);

            var learn = new GLib.MenuItem(
                /// Translators: Context menu item for a misspelled
                /// word in a message's subject
                _("Add to _Dictionary"), null
            );
            learn.set_action_and_target_value(
                ACTION_GROUP + "." + ACTION_LEARN,
                new GLib.Variant.string(word)
            );
            var section = new GLib.Menu();
            section.append_item(learn);
            menu.append_section(null, section);
        }
        this.text.extra_menu = menu;
    }

    private void on_secondary_click(int n_press, double x, double y) {
        if (this.text.get_selection_bounds(null, null)) {
            return;
        }
        int length = this.text.text.char_count();
        int closest = 0;
        double distance = double.MAX;
        for (int i = 0; i <= length; i++) {
            Graphene.Rect cursor;
            this.text.compute_cursor_extents(i, out cursor, null);
            double current = Math.fabs(cursor.get_x() - x);
            if (current < distance) {
                distance = current;
                closest = i;
            }
        }
        this.text.set_position(closest);
        update();
    }

    private void on_correct(GLib.SimpleAction action, GLib.Variant? param) {
        var entry = this.entry.get() as Adw.EntryRow;
        if (entry != null) {
            int position = this.word_start;
            entry.delete_text(this.word_start, this.word_end);
            entry.insert_text(param.get_string(), -1, ref position);
            entry.set_position(position);
        }
    }

    private void on_learn(GLib.SimpleAction action, GLib.Variant? param) {
        if (this.checker != null) {
            this.checker.add_word(param.get_string());
            queue_update();
        }
    }

}
