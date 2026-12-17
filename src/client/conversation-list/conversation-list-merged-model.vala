/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * A sorted list of items from one or more sources.
 *
 * Sources load their newest items first and older ones when asked to, so
 * each may have been loaded up to a different date. If there are several,
 * items that are older than what has been loaded from any of the others
 * are held back, since there might be more to come in between.
 *
 * See docs/all-inboxes-design.md for details.
 */
public abstract class ConversationList.MergedModel : GLib.Object, GLib.ListModel {


    /** Something that items are loaded from. */
    public abstract class Source : GLib.Object {

        /** Determines if it is known which items there are at first. */
        public bool is_ready { get; set; default = false; }

        /** Determines if the last attempt to load something failed. */
        public bool has_failed { get; set; default = false; }

        /** Determines if there may be any older items. */
        public abstract bool can_load_more { get; }

        /** Determines if older items are being loaded already. */
        public abstract bool is_loading { get; }

        /**
         * Up to which date items have been loaded.
         *
         * This is null if there are none so far, or if it doesn't
         * matter since all are loaded at once.
         */
        public abstract GLib.DateTime? loaded_until { owned get; }

        // Items that were loaded, but can't be shown yet
        internal Gee.Set<GLib.Object> held = new Gee.HashSet<GLib.Object>();

        // All items that are being shown
        internal Gee.Set<GLib.Object> shown = new Gee.HashSet<GLib.Object>();

        /** Asks for a number of older items. */
        public abstract void load_more(int amount);

    }


    /** Determines if there are older items to be loaded or shown. */
    public bool can_load_more {
        get {
            return Geary.traverse(this.sources).any(
                (s) => (s.can_load_more && !s.has_failed) || !s.held.is_empty
            );
        }
    }

    /**
     * Determines if showing anything has to wait for more sources.
     *
     * Set this if some are known to be added shortly.
     */
    public bool is_awaiting_sources {
        get { return this._is_awaiting_sources; }
        set {
            this._is_awaiting_sources = value;
            update_horizon();
        }
    }
    private bool _is_awaiting_sources = false;

    /** Determines if nothing is shown since sources aren't ready. */
    public bool is_waiting { get; private set; default = true; }

    protected Gee.List<Source> sources = new Gee.ArrayList<Source>();

    // Sorted, newest first
    private GLib.GenericArray<GLib.Object> items =
        new GLib.GenericArray<GLib.Object>();

    // What items are sorted by. Others may have changed already when being
    // told about one of them, so this must not be looked up again.
    private Gee.Map<GLib.Object,GLib.DateTime?> dates =
        new Gee.HashMap<GLib.Object,GLib.DateTime?>();

    // The number of items that have been asked for
    private uint wanted = 0;


    /** Emitted before and after items are removed. */
    public signal void items_removed(bool start);

    /**
     * Emitted before and after an item is moved.
     *
     * For anything displaying the list, it is gone in between.
     */
    public signal void item_moving(GLib.Object item, bool start);


    /** Compares two items with the same date, the first one first. */
    protected abstract int compare(GLib.Object a, GLib.Object b);

    /** Returns the date an item is sorted by. */
    protected abstract GLib.DateTime? get_date(GLib.Object item);


    public GLib.Object? get_item(uint position) {
        return position < this.items.length ? this.items.get(position) : null;
    }

    public GLib.Type get_item_type() {
        return typeof(GLib.Object);
    }

    public uint get_n_items() {
        return this.items.length;
    }

    /** Adds another source, whose items are then to be added. */
    public void add_source(Source source) {
        this.sources.add(source);
    }

    /** Removes a source and all items that were added for it. */
    public void remove_source(Source source) {
        if (this.sources.remove(source)) {
            var shown = new Gee.LinkedList<GLib.Object>();
            shown.add_all(source.shown);
            source.held.clear();
            if (!shown.is_empty) {
                remove_shown(source, shown);
            }
            update_horizon();
        }
    }

    /**
     * Stops waiting for sources that aren't ready.
     *
     * Call this when it has taken too long.
     */
    public void stop_waiting() {
        if (this.is_waiting) {
            this.is_waiting = false;
            show_held();
        }
    }

    /** Adds items that were loaded or are new. */
    public void add_items(Source source,
                          Gee.Collection<GLib.Object> to_add) {
        var to_show = new Gee.ArrayList<GLib.Object>();
        GLib.DateTime? horizon = get_horizon();
        foreach (var item in to_add) {
            if (can_show(item, horizon)) {
                to_show.add(item);
            } else {
                source.held.add(item);
            }
        }
        add_shown(source, to_show);
    }

    /** Removes items that no longer exist. */
    public void remove_items(Source source,
                             Gee.Collection<GLib.Object> to_remove) {
        source.held.remove_all(to_remove);
        remove_shown(source, to_remove);
    }

    /** Moves an item to where it belongs after it was changed. */
    public void update_item(Source source, GLib.Object item) {
        if (item in source.held) {
            if (can_show(item, get_horizon())) {
                source.held.remove(item);
                add_shown(source, Geary.Collection.single(item));
            }
            return;
        }

        uint initial_index;
        if (!this.items.find(item, out initial_index)) {
            return;
        }

        // If it is now older than the horizon it is still kept, since
        // things must not disappear while someone is using them
        GLib.DateTime? date = get_date(item);
        GLib.DateTime? previous = this.dates.get(item);
        if (date == previous ||
            (date != null && previous != null && date.equal(previous))) {
            return;
        }
        this.items.remove_index(initial_index);
        int final_index = find_position(item, date);
        if (final_index == initial_index) {
            place(item);
            return;
        }

        // All others stay as they are, so they can be used meanwhile
        this.items.insert((int) initial_index, item);
        item_moving(item, true);
        this.items.remove_index(initial_index);
        this.items_changed(initial_index, 1, 0);
        place(item);
        this.items_changed(final_index, 0, 1);
        item_moving(item, false);
    }

    /**
     * Shows items that were held back, if possible by now.
     *
     * Call this when any of the properties of a source have changed.
     */
    public void update_horizon() {
        if (this.is_waiting) {
            if (!this.is_awaiting_sources &&
                !this.sources.is_empty &&
                (this.sources.size == 1 ||
                 !Geary.traverse(this.sources).any((s) => !s.is_ready))) {
                stop_waiting();
            }
        } else {
            show_held();
        }
    }

    /**
     * Asks for a number of older items to be shown.
     *
     * Returns false if these are being loaded already.
     */
    public bool load_more(int amount) {
        if (this.sources.size == 1) {
            Source only = this.sources[0];
            if (only.is_loading) {
                return false;
            }
            only.load_more(amount);
            return true;
        }

        this.wanted = this.items.length + amount;
        if (this.is_waiting ||
            Geary.traverse(this.sources).any((s) => s.is_loading)) {
            return false;
        }
        Source? next = get_next_to_load(false) ?? get_next_to_load(true);
        if (next != null) {
            next.load_more(amount);
        }
        return next != null;
    }

    /**
     * Continues loading if fewer items than asked for are shown.
     *
     * Call this when loading from a source has finished. Since each time
     * only those from one source are loaded, that may have been too few.
     */
    public void continue_loading() {
        if (this.sources.size > 1 &&
            !this.is_waiting &&
            this.items.length < this.wanted &&
            !Geary.traverse(this.sources).any((s) => s.is_loading)) {
            Source? next = get_next_to_load(false);
            if (next != null) {
                next.load_more((int) (this.wanted - this.items.length));
            } else {
                this.wanted = 0;
            }
        }
    }

    /**
     * Loads items missing among those up to the given position.
     *
     * This is only needed if a source became available after others.
     */
    public void fill_gaps(uint position, int amount) {
        if (this.sources.size < 2 || this.is_waiting || this.items.length == 0) {
            return;
        }
        GLib.DateTime? date = get_date(
            this.items.get(uint.min(position, this.items.length - 1))
        );
        if (date == null) {
            return;
        }
        foreach (var source in this.sources) {
            if (source.can_load_more && !source.has_failed && !source.is_loading) {
                GLib.DateTime? loaded = source.loaded_until;
                if (loaded != null && loaded.compare(date) > 0) {
                    source.load_more(amount);
                }
            }
        }
    }

    /**
     * Returns the date of the oldest items to show, null is for any.
     *
     * This is up to when all sources have been loaded, or the oldest
     * item that is already shown if that is older.
     */
    private GLib.DateTime? get_horizon() {
        GLib.DateTime? horizon = null;
        if (this.sources.size > 1) {
            foreach (var source in this.sources) {
                if (source.can_load_more && !source.has_failed) {
                    GLib.DateTime? loaded = source.loaded_until;
                    if (loaded != null &&
                        (horizon == null || loaded.compare(horizon) > 0)) {
                        horizon = loaded;
                    }
                }
            }
            if (horizon != null && this.items.length > 0) {
                GLib.DateTime? oldest = get_date(
                    this.items.get(this.items.length - 1)
                );
                if (oldest != null && oldest.compare(horizon) < 0) {
                    horizon = oldest;
                }
            }
        }
        return horizon;
    }

    /** Returns the source to load so that more items can be shown. */
    private Source? get_next_to_load(bool has_failed) {
        Source? next = null;
        GLib.DateTime? latest = null;
        foreach (var source in this.sources) {
            if (source.can_load_more && source.has_failed == has_failed) {
                GLib.DateTime? loaded = source.loaded_until;
                if (next == null ||
                    (loaded != null &&
                     (latest == null || loaded.compare(latest) > 0))) {
                    next = source;
                    latest = loaded;
                }
            }
        }
        return next;
    }

    private bool can_show(GLib.Object item, GLib.DateTime? horizon) {
        if (this.sources.size < 2 && !this.is_awaiting_sources) {
            return true;
        }
        if (this.is_waiting) {
            return false;
        }
        if (horizon == null) {
            return true;
        }
        GLib.DateTime? date = get_date(item);
        return date == null || date.compare(horizon) >= 0;
    }

    private void show_held() {
        GLib.DateTime? horizon = get_horizon();
        foreach (var source in this.sources) {
            if (!source.held.is_empty) {
                var to_show = new Gee.ArrayList<GLib.Object>();
                foreach (var item in source.held) {
                    if (can_show(item, horizon)) {
                        to_show.add(item);
                    }
                }
                source.held.remove_all(to_show);
                add_shown(source, to_show);
            }
        }
    }

    private void add_shown(Source source,
                           Gee.Collection<GLib.Object> to_add) {
        if (!to_add.is_empty) {
            foreach (var item in to_add) {
                place(item);
            }
            source.shown.add_all(to_add);
            update_added(get_indexes(to_add));
        }
    }

    private void remove_shown(Source source,
                              Gee.Collection<GLib.Object> to_remove) {
        GLib.GenericArray<uint> indexes = get_indexes(to_remove);
        if (indexes.length == 0 && this.sources.size > 1) {
            // Only some that were being held back
            return;
        }

        items_removed(true);

        foreach (var item in to_remove) {
            this.items.remove(item);
            this.dates.unset(item);
            source.shown.remove(item);
        }
        update_removed(indexes);

        items_removed(false);
    }

    /** Adds an item to where it belongs. */
    private void place(GLib.Object item) {
        GLib.DateTime? date = get_date(item);
        this.items.insert(find_position(item, date), item);
        this.dates.set(item, date);
    }

    private int find_position(GLib.Object item, GLib.DateTime? date) {
        int start = 0;
        int end = this.items.length;
        while (start < end) {
            int middle = (start + end) / 2;
            GLib.Object other = this.items.get(middle);
            GLib.DateTime? other_date = this.dates.get(other);
            int order = 0;
            if (date != null && other_date != null) {
                order = date.compare(other_date);
            } else if (date != null || other_date != null) {
                order = date != null ? 1 : -1;
            }
            if (order == 0) {
                order = compare(other, item);
            }
            if (order <= 0) {
                start = middle + 1;
            } else {
                end = middle;
            }
        }
        return start;
    }

    private GLib.GenericArray<uint>
        get_indexes(Gee.Collection<GLib.Object> items) {
        var indexes = new GLib.GenericArray<uint>();
        uint index;
        foreach (var item in items) {
            if (this.items.find(item, out index)) {
                indexes.add(index);
            }
        }
        return indexes;
    }

    private void update_added(GLib.GenericArray<uint> indexes) {
        indexes.sort((a, b) => {
            return (int) (a > b) - (int) (a < b);
        });

        while (indexes.length > 0) {
            uint? last_index = null;
            uint count = 0;
            foreach (unowned uint index in indexes) {
                if (last_index != null && index > last_index + 1) {
                    break;
                }
                last_index = (int) index;
                count++;
            }
            this.items_changed(indexes[0], 0, count);
            indexes.remove_range(0, count);
        }
    }

    private void update_removed(GLib.GenericArray<uint> indexes) {
        indexes.sort((a, b) => {
            return (int) (a < b) - (int) (a > b);
        });

        while (indexes.length > 0) {
            uint? last_index = null;
            uint count = 0;
            foreach (unowned uint index in indexes) {
                if (last_index != null && index < last_index - 1) {
                    break;
                }
                last_index = index;
                count++;
            }
            this.items_changed(last_index, count, 0);
            indexes.remove_range(0, count);
        }
    }

}
