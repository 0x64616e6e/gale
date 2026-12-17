/*
 * Copyright © 2026 Dragos Boca
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

public class Components.EntryUndoTest : TestCase {


    public EntryUndoTest() {
        base("Components.EntryUndoTest");
        add_test("undo_redo", undo_redo);
        add_test("undo_replacement", undo_replacement);
        add_test("does_not_keep_entry", does_not_keep_entry);
    }

    public void undo_redo() throws GLib.Error {
        var entry = new Gtk.Entry();
        var undo = new EntryUndo(entry);
        insert(entry, "one");
        insert(entry, " ");
        insert(entry, "two");
        assert_equal<string>(entry.text, "one two");

        activate(entry, Action.Edit.UNDO);
        assert_equal<string>(entry.text, "one ");
        activate(entry, Action.Edit.UNDO);
        activate(entry, Action.Edit.UNDO);
        assert_equal<string>(entry.text, "");
        activate(entry, Action.Edit.REDO);
        assert_equal<string>(entry.text, "one");

        undo.reset();
        activate(entry, Action.Edit.UNDO);
        assert_equal<string>(entry.text, "one");
    }

    public void undo_replacement() throws GLib.Error {
        var entry = new Adw.EntryRow();
        var undo = new EntryUndo(entry);
        insert(entry, "ad");
        // As when completing a contact
        entry.delete_text(0, 2);
        insert(entry, "Ada Moreau");
        assert_equal<string>(entry.text, "Ada Moreau");

        activate(entry, Action.Edit.UNDO);
        assert_equal<string>(entry.text, "ad");
        undo.reset();
    }

    public void does_not_keep_entry() throws GLib.Error {
        var entry = new Gtk.Entry();
        entry.set_data<EntryUndo>("undo", new EntryUndo(entry));
        insert(entry, "one");
        activate(entry, Action.Edit.UNDO);

        GLib.WeakRef weak_entry = GLib.WeakRef(entry);
        entry = null;
        assert_true(weak_entry.get() == null);
    }

    private void insert(Gtk.Editable entry, string text) {
        int position = entry.text.char_count();
        entry.insert_text(text, -1, ref position);
    }

    private void activate(Gtk.Widget entry, string action) {
        entry.activate_action_variant(Action.Edit.prefix(action), null);
    }

}
