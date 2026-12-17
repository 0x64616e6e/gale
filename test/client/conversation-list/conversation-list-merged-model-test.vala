/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

public class ConversationList.MergedModelTest : TestCase {


    private class Item : GLib.Object {

        public string name { get; private set; }
        public int time { get; set; }

        public Item(string name, int time) {
            this.name = name;
            this.time = time;
        }

    }


    /** An account with a number of items, newest first. */
    private class TestSource : MergedModel.Source {

        public override bool can_load_more {
            get { return this.remaining.size > 0; }
        }

        public override bool is_loading {
            get { return this.requested > 0; }
        }

        public override GLib.DateTime? loaded_until {
            owned get {
                return this.oldest != -1
                    ? new GLib.DateTime.from_unix_utc(this.oldest)
                    : null;
            }
        }

        public int requested = 0;

        private Gee.List<Item> remaining = new Gee.ArrayList<Item>();
        private int oldest = -1;

        public TestSource(string name, int[] times) {
            foreach (int time in times) {
                this.remaining.add(new Item("%s%d".printf(name, time), time));
            }
        }

        public override void load_more(int amount) {
            this.requested += amount;
        }

        /** Loads some items, like a monitor scanning a folder does. */
        public void load(MergedModel model, int amount) {
            var loaded = new Gee.ArrayList<Item>();
            for (int i = 0; i < amount && this.remaining.size > 0; i++) {
                loaded.add(this.remaining.remove_at(0));
            }
            if (!loaded.is_empty) {
                this.oldest = loaded.last().time;
            }
            this.requested = 0;
            this.has_failed = false;
            model.add_items(this, loaded);
            this.is_ready = true;
            model.update_horizon();
        }

        public void load_requested(MergedModel model) {
            load(model, this.requested);
            model.continue_loading();
        }

    }


    private class TestModel : MergedModel {

        // Kept up to date like a list box does, by the signals alone
        public Gee.List<Item> seen = new Gee.ArrayList<Item>();

        public TestModel() {
            this.items_changed.connect((position, removed, added) => {
                    for (uint i = 0; i < removed; i++) {
                        this.seen.remove_at((int) position);
                    }
                    for (uint i = 0; i < added; i++) {
                        this.seen.insert(
                            (int) (position + i),
                            (Item) get_item(position + i)
                        );
                    }
                });
        }

        public string to_string() {
            string[] names = {};
            for (uint i = 0; i < get_n_items(); i++) {
                names += ((Item) get_item(i)).name;
            }
            return string.joinv(" ", names);
        }

        public string seen_to_string() {
            string[] names = {};
            foreach (var item in this.seen) {
                names += item.name;
            }
            return string.joinv(" ", names);
        }

        protected override int compare(GLib.Object a, GLib.Object b) {
            return ((Item) b).time - ((Item) a).time;
        }

        protected override GLib.DateTime? get_date(GLib.Object item) {
            return new GLib.DateTime.from_unix_utc(((Item) item).time);
        }

    }


    private TestModel? model = null;


    public MergedModelTest() {
        base("ConversationList.MergedModelTest");
        add_test("single_source", single_source);
        add_test("ordering", ordering);
        add_test("waits_for_all", waits_for_all);
        add_test("waits_for_expected", waits_for_expected);
        add_test("stops_waiting", stops_waiting);
        add_test("paging_boundary", paging_boundary);
        add_test("load_more", load_more);
        add_test("load_more_continues", load_more_continues);
        add_test("load_more_exhausted", load_more_exhausted);
        add_test("failed_source", failed_source);
        add_test("failed_source_retry", failed_source_retry);
        add_test("late_source", late_source);
        add_test("new_items", new_items);
        add_test("removal", removal);
        add_test("removal_held", removal_held);
        add_test("remove_source", remove_source);
        add_test("remove_source_unblocks", remove_source_unblocks);
        add_test("update_moves", update_moves);
        add_test("update_moves_only_one", update_moves_only_one);
        add_test("update_several", update_several);
        add_test("update_held", update_held);
        add_test("update_keeps_old", update_keeps_old);
    }

    public override void set_up() {
        this.model = new TestModel();
    }

    public override void tear_down() {
        this.model = null;
    }

    public void single_source() throws GLib.Error {
        var a = add_source("a", { 9, 7, 5, 3 });

        // Nothing to wait for, and nothing to be held back
        this.model.add_items(a, Geary.Collection.single(new Item("new", 1)));
        assert_shown("new");
        a.load(this.model, 2);
        assert_shown("a9 a7 new");
        assert_true(this.model.can_load_more);
        assert_true(this.model.load_more(2));
        assert_equal<int?>(a.requested, 2);
        assert_false(this.model.load_more(2), "already loading");
        a.load_requested(this.model);
        assert_shown("a9 a7 a5 a3 new");
        assert_false(this.model.can_load_more);
    }

    public void ordering() throws GLib.Error {
        var a = add_source("a", { 9, 6, 3 });
        var b = add_source("b", { 8, 7, 1 });
        a.load(this.model, 3);
        b.load(this.model, 3);
        assert_shown("a9 b8 b7 a6 a3 b1");
    }

    public void waits_for_all() throws GLib.Error {
        var a = add_source("a", { 9, 6 });
        var b = add_source("b", { 8 });
        a.load(this.model, 2);
        assert_shown("");
        assert_true(this.model.is_waiting);
        assert_false(this.model.load_more(5));
        b.load(this.model, 1);
        assert_shown("a9 b8 a6");
        assert_false(this.model.is_waiting);
    }

    public void waits_for_expected() throws GLib.Error {
        this.model.is_awaiting_sources = true;
        var a = add_source("a", { 9, 6 });
        a.load(this.model, 2);
        assert_shown("");
        this.model.is_awaiting_sources = false;
        assert_shown("a9 a6");
    }

    public void stops_waiting() throws GLib.Error {
        var a = add_source("a", { 9, 6 });
        var b = add_source("b", { 8 });
        a.load(this.model, 2);
        this.model.stop_waiting();
        assert_shown("a9 a6");
        b.load(this.model, 1);
        assert_shown("a9 b8 a6");
    }

    public void paging_boundary() throws GLib.Error {
        var a = add_source("a", { 90, 80, 70, 60 });
        var b = add_source("b", { 85, 40, 30, 20 });
        a.load(this.model, 2);
        b.load(this.model, 2);

        // There might be anything between a80 and b40
        assert_shown("a90 b85 a80");
        assert_true(this.model.can_load_more);

        a.load(this.model, 1);
        assert_shown("a90 b85 a80 a70");

        // Now that is all of them, but b may have more
        a.load(this.model, 1);
        assert_shown("a90 b85 a80 a70 a60 b40");
    }

    public void load_more() throws GLib.Error {
        var a = add_source("a", { 90, 80, 70, 60 });
        var b = add_source("b", { 85, 40, 30, 20 });
        a.load(this.model, 2);
        b.load(this.model, 2);

        // Only what limits the list needs to be loaded
        assert_true(this.model.load_more(2));
        assert_equal<int?>(a.requested, 2);
        assert_equal<int?>(b.requested, 0);
        assert_false(this.model.load_more(2), "already loading");
        a.load_requested(this.model);
        assert_shown("a90 b85 a80 a70 a60 b40");
        assert_equal<int?>(b.requested, 0);

        assert_true(this.model.load_more(2));
        assert_equal<int?>(b.requested, 2);
        b.load_requested(this.model);
        assert_shown("a90 b85 a80 a70 a60 b40 b30 b20");
        assert_false(this.model.can_load_more);
        assert_false(this.model.load_more(2));
    }

    public void load_more_continues() throws GLib.Error {
        var a = add_source("a", { 90, 30, 10 });
        var b = add_source("b", { 80, 75, 74, 73, 72, 71 });
        a.load(this.model, 1);
        b.load(this.model, 1);
        assert_shown("a90");

        assert_true(this.model.load_more(2));
        assert_equal<int?>(a.requested, 2);
        a.load_requested(this.model);
        assert_shown("a90 b80");
        // That was too few, and the other one is what limits it now
        assert_equal<int?>(b.requested, 1);
        b.load_requested(this.model);
        assert_shown("a90 b80 b75");
        assert_equal<int?>(b.requested, 0);
    }

    public void load_more_exhausted() throws GLib.Error {
        var a = add_source("a", { 90 });
        var b = add_source("b", { 80, 70 });
        a.load(this.model, 1);
        b.load(this.model, 1);
        assert_shown("a90 b80");
        assert_true(this.model.load_more(10));
        assert_equal<int?>(a.requested, 0);
        b.load_requested(this.model);
        assert_shown("a90 b80 b70");
        assert_equal<int?>(b.requested, 0, "there is no more");
    }

    public void failed_source() throws GLib.Error {
        var a = add_source("a", { 90, 80, 70 });
        var b = add_source("b", { 85, 40, 30 });
        a.load(this.model, 1);
        b.load(this.model, 2);
        assert_shown("a90");

        // Offline, so the other one goes on without it
        a.has_failed = true;
        this.model.update_horizon();
        assert_shown("a90 b85 b40");
        assert_true(this.model.load_more(1));
        assert_equal<int?>(a.requested, 0);
        assert_equal<int?>(b.requested, 1);
        b.load_requested(this.model);
        assert_shown("a90 b85 b40 b30");
    }

    public void failed_source_retry() throws GLib.Error {
        var a = add_source("a", { 90, 80, 70 });
        var b = add_source("b", { 85 });
        a.load(this.model, 1);
        b.load(this.model, 1);
        a.has_failed = true;
        this.model.update_horizon();
        assert_shown("a90 b85");
        assert_false(this.model.can_load_more, "not by itself");

        // The user scrolling further down tries it again
        assert_true(this.model.load_more(2));
        assert_equal<int?>(a.requested, 2);
        a.load_requested(this.model);
        assert_shown("a90 b85 a80 a70");
    }

    public void late_source() throws GLib.Error {
        var a = add_source("a", { 90, 80, 70, 60, 50 });
        a.load(this.model, 4);
        assert_shown("a90 a80 a70 a60");
        var b = add_source("b", { 85, 75, 65, 55 });
        assert_shown("a90 a80 a70 a60");
        b.load(this.model, 1);
        assert_shown("a90 b85 a80 a70 a60");

        // What can be seen is completed, and no more than that
        this.model.fill_gaps(0, 2);
        assert_equal<int?>(b.requested, 0);
        this.model.fill_gaps(uint.MAX, 2);
        assert_equal<int?>(a.requested, 0);
        assert_equal<int?>(b.requested, 2);
        b.load_requested(this.model);
        assert_shown("a90 b85 a80 b75 a70 b65 a60");
    }

    public void new_items() throws GLib.Error {
        var a = add_source("a", { 90, 80, 70 });
        var b = add_source("b", { 85, 40, 30 });
        a.load(this.model, 2);
        b.load(this.model, 2);
        this.model.add_items(b, Geary.Collection.single(new Item("new", 99)));
        assert_shown("new a90 b85 a80");
        // Also if older than what can be shown yet
        this.model.add_items(b, Geary.Collection.single(new Item("old", 75)));
        assert_shown("new a90 b85 a80");
        a.load(this.model, 1);
        assert_shown("new a90 b85 a80 old a70 b40");
    }

    public void removal() throws GLib.Error {
        var a = add_source("a", { 9, 7, 5, 3 });
        var b = add_source("b", { 8, 6, 4 });
        a.load(this.model, 4);
        b.load(this.model, 3);
        assert_shown("a9 b8 a7 b6 a5 b4 a3");

        int started = 0;
        int ended = 0;
        this.model.items_removed.connect((start) => {
                if (start) {
                    started++;
                } else {
                    ended++;
                }
            });
        var removed = new Gee.ArrayList<GLib.Object>();
        removed.add(this.model.get_item(6));
        removed.add(this.model.get_item(0));
        removed.add(this.model.get_item(2));
        this.model.remove_items(a, removed);
        assert_shown("b8 b6 a5 b4");
        assert_equal<int?>(started, 1);
        assert_equal<int?>(ended, 1);

        // Again, e.g. if reported by the server later on
        this.model.remove_items(a, removed);
        assert_shown("b8 b6 a5 b4");
        assert_equal<int?>(started, 1);
    }

    public void removal_held() throws GLib.Error {
        var a = add_source("a", { 90, 80, 70 });
        var b = add_source("b", { 85 });
        var held = new Item("held", 75);
        a.load(this.model, 2);
        b.load(this.model, 1);
        this.model.add_items(b, Geary.Collection.single(held));
        assert_shown("a90 b85 a80");
        this.model.remove_items(b, Geary.Collection.single(held));
        a.load(this.model, 1);
        assert_shown("a90 b85 a80 a70");
    }

    public void remove_source() throws GLib.Error {
        var a = add_source("a", { 9, 7, 5 });
        var b = add_source("b", { 8, 6, 4 });
        a.load(this.model, 3);
        b.load(this.model, 3);
        this.model.remove_source(a);
        assert_shown("b8 b6 b4");
        this.model.remove_source(b);
        assert_shown("");
        assert_false(this.model.can_load_more);
    }

    public void remove_source_unblocks() throws GLib.Error {
        var a = add_source("a", { 90, 80, 70 });
        var b = add_source("b", { 85, 40, 30 });
        b.load(this.model, 2);
        assert_shown("");
        // Such as when it fails to open
        this.model.remove_source(a);
        assert_shown("b85 b40");
    }

    public void update_moves() throws GLib.Error {
        var a = add_source("a", { 9, 7, 5 });
        var b = add_source("b", { 8, 6, 4 });
        a.load(this.model, 3);
        b.load(this.model, 3);
        var item = (Item) this.model.get_item(4);
        item.time = 10;
        this.model.update_item(a, item);
        assert_shown("a5 a9 b8 a7 b6 b4");
        item.time = 1;
        this.model.update_item(a, item);
        assert_shown("a9 b8 a7 b6 b4 a5");
    }

    public void update_moves_only_one() throws GLib.Error {
        var a = add_source("a", { 9, 7, 5, 3 });
        a.load(this.model, 4);
        string log = "";
        this.model.items_changed.connect((position, removed, added) => {
                log += "%u-%u+%u ".printf(position, removed, added);
            });
        var item = (Item) this.model.get_item(2);
        item.time = 10;
        this.model.update_item(a, item);
        assert_shown("a5 a9 a7 a3");
        // The others may be selected or focused
        assert_equal(log, "2-1+0 0-0+1 ");

        // No need to move
        log = "";
        item.time = 11;
        this.model.update_item(a, item);
        assert_equal(log, "");
    }

    public void update_several() throws GLib.Error {
        var a = add_source("a", { 9, 7, 5, 3, 1 });
        a.load(this.model, 5);
        var first = (Item) this.model.get_item(1);
        var second = (Item) this.model.get_item(3);

        // Changes of several items, and new ones, are only notified one
        // after the other
        first.time = 2;
        second.time = 10;
        this.model.add_items(a, Geary.Collection.single(new Item("new", 8)));
        assert_shown("a9 new a7 a5 a3 a1");
        this.model.update_item(a, first);
        assert_shown("a9 new a5 a3 a7 a1");
        this.model.update_item(a, second);
        assert_shown("a3 a9 new a5 a7 a1");
        this.model.remove_items(a, Geary.Collection.single(first));
        assert_shown("a3 a9 new a5 a1");
    }

    public void update_held() throws GLib.Error {
        var a = add_source("a", { 90, 80, 70 });
        var b = add_source("b", { 85 });
        var held = new Item("held", 20);
        a.load(this.model, 2);
        b.load(this.model, 1);
        this.model.add_items(b, Geary.Collection.single(held));
        assert_shown("a90 b85 a80");
        // A reply to an old conversation that isn't listed yet
        held.time = 95;
        this.model.update_item(b, held);
        assert_shown("held a90 b85 a80");
    }

    public void update_keeps_old() throws GLib.Error {
        var a = add_source("a", { 90, 80, 70 });
        var b = add_source("b", { 85, 60, 50 });
        a.load(this.model, 2);
        b.load(this.model, 1);
        assert_shown("a90 b85");
        // E.g. when its latest message got deleted
        var item = (Item) this.model.get_item(0);
        item.time = 10;
        this.model.update_item(a, item);
        assert_shown("b85 a90");
    }

    private TestSource add_source(string name, int[] times) {
        var source = new TestSource(name, times);
        this.model.add_source(source);
        return source;
    }

    private void assert_shown(string expected) throws GLib.Error {
        assert_equal(this.model.to_string(), expected);
        assert_equal(this.model.seen_to_string(), expected, "signals");
    }

}
