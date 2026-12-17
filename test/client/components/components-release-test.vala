/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/** Ensures that widgets with callbacks to themselves are released. */
public class Components.ReleaseTest : TestCase {


    private Application.Configuration? config = null;


    public ReleaseTest() {
        base("Components.ReleaseTest");
        add_test("label_popover", label_popover);
        add_test("folder_popover", folder_popover);
        add_test("folder_list", folder_list);
        add_test("conversation_list", conversation_list);
        add_test("search_bar", search_bar);
    }

    public override void set_up() {
        this.config = new Application.Configuration(Application.Client.SCHEMA_ID);
    }

    public override void tear_down() {
        this.config = null;
    }

    public void label_popover() throws GLib.Error {
        Gtk.Widget? widget = new LabelPopover();
        assert_released((owned) widget);
    }

    public void folder_popover() throws GLib.Error {
        Gtk.Widget? widget = new FolderPopover(this.config);
        assert_released((owned) widget);
    }

    public void folder_list() throws GLib.Error {
        Gtk.Widget? widget = new FolderList.Tree();
        assert_released((owned) widget);
    }

    public void conversation_list() throws GLib.Error {
        var list = new ConversationList.View(this.config);
        list.set_monitor(null);
        Gtk.Widget? widget = list;
        list = null;
        assert_released((owned) widget);
    }

    public void search_bar() throws GLib.Error {
        Gtk.Widget? widget = new SearchBar(
            new Geary.Engine(GLib.File.new_for_path("/tmp")), this.config
        );
        assert_released((owned) widget);
    }

    private void assert_released(owned Gtk.Widget? widget) throws GLib.Error {
        widget.ref_sink();
        widget.unref();
        GLib.WeakRef released = GLib.WeakRef(widget);
        widget = null;
        assert_true(released.get() == null, "Widget was not released");
    }

}
