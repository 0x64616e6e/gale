/*
 * Copyright © 2022 John Renner <john@jrenner.net>
 * Copyright © 2022 Cédric Bellegarde <cedric.bellegarde@adishatz.org>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Presents the conversations of conversation monitors as a sorted list.
 *
 * If there are several monitors, their conversations are merged.
 */
public class ConversationList.Model : MergedModel {


    // For how long some monitors may keep the others from being shown
    private const uint MAX_WAIT_MSEC = 1500;


    /** Loads conversations from a monitor. */
    private class MonitorSource : MergedModel.Source {

        public Geary.App.ConversationMonitor monitor { get; private set; }

        public bool scanning = false;

        public override bool can_load_more {
            get {
                return this.monitor.is_monitoring && this.monitor.can_load_more;
            }
        }

        public override bool is_loading {
            get {
                return this.scanning || (
                    // It is between two scans
                    this.can_load_more &&
                    this.monitor.should_load_more &&
                    !this.has_failed
                );
            }
        }

        public override GLib.DateTime? loaded_until {
            owned get {
                return this.monitor.base_folder.used_as != SEARCH
                    ? this.monitor.oldest_loaded_date
                    : null;
            }
        }

        public MonitorSource(Geary.App.ConversationMonitor monitor) {
            this.monitor = monitor;
        }

        public override void load_more(int amount) {
            this.has_failed = false;
            this.monitor.min_window_count += amount;
        }

    }


    private uint wait_source = 0;


    internal Model(Geary.App.ConversationMonitor monitor) {
        add_monitor(monitor);
    }

    /**
     * Creates a model for any number of monitors.
     *
     * Call {@link add_monitor} for each of them.
     */
    internal Model.merged() {
        this.wait_source = GLib.Timeout.add(MAX_WAIT_MSEC, () => {
            this.wait_source = 0;
            if (this.is_waiting) {
                stop_waiting();
                conversations_loaded();
            }
            return GLib.Source.REMOVE;
        });
    }

    /** Stops updating the model, after which it must not be used. */
    internal void close() {
        if (this.wait_source != 0) {
            GLib.Source.remove(this.wait_source);
            this.wait_source = 0;
        }
        foreach (var source in this.sources) {
            disconnect_monitor(((MonitorSource) source).monitor);
        }
    }

    /** Emitted when there may be new conversations to select. */
    public signal void conversations_loaded();
    public signal void conversation_updated(Geary.App.Conversation convo);

    /** Adds the conversations of a monitor that isn't running yet. */
    internal void add_monitor(Geary.App.ConversationMonitor monitor) {
        monitor.conversations_added.connect(on_conversations_added);
        monitor.conversation_appended.connect(on_conversation_updated);
        monitor.conversation_trimmed.connect(on_conversation_updated);
        monitor.conversations_removed.connect(on_conversations_removed);
        monitor.scan_started.connect(on_scan_started);
        monitor.scan_completed.connect(on_scan_completed);
        monitor.scan_error.connect(on_scan_error);
        add_source(new MonitorSource(monitor));
    }

    /** Removes a monitor and its conversations. */
    internal void remove_monitor(Geary.App.ConversationMonitor monitor) {
        MonitorSource? source = get_source(monitor);
        if (source != null) {
            disconnect_monitor(monitor);
            remove_source(source);
        }
    }

    protected override int compare(GLib.Object a, GLib.Object b) {
        return Util.Email.compare_conversation_descending(a as Geary.App.Conversation, b as Geary.App.Conversation);
    }

    protected override GLib.DateTime? get_date(GLib.Object item) {
        // The same as what they are sorted by
        Geary.Email? latest = (
            (Geary.App.Conversation) item
        ).get_latest_recv_email(IN_FOLDER_OUT_OF_FOLDER);
        return latest != null && latest.properties != null
            ? latest.properties.date_received
            : null;
    }

    private void disconnect_monitor(Geary.App.ConversationMonitor monitor) {
        monitor.conversations_added.disconnect(on_conversations_added);
        monitor.conversation_appended.disconnect(on_conversation_updated);
        monitor.conversation_trimmed.disconnect(on_conversation_updated);
        monitor.conversations_removed.disconnect(on_conversations_removed);
        monitor.scan_started.disconnect(on_scan_started);
        monitor.scan_completed.disconnect(on_scan_completed);
        monitor.scan_error.disconnect(on_scan_error);
    }

    private MonitorSource? get_source(Geary.App.ConversationMonitor monitor) {
        foreach (var source in this.sources) {
            if (((MonitorSource) source).monitor == monitor) {
                return (MonitorSource) source;
            }
        }
        return null;
    }

    // ------------------------
    //  Scanning and load_more
    // ------------------------

    private void on_scan_started(Geary.App.ConversationMonitor monitor) {
        MonitorSource source = get_source(monitor);
        source.scanning = true;
        source.has_failed = false;
    }

    private void on_scan_completed(Geary.App.ConversationMonitor monitor) {
        MonitorSource source = get_source(monitor);
        source.scanning = false;
        source.is_ready = true;
        update_horizon();
        // The monitor only finds out afterwards if there is any more,
        // or if something went wrong
        GLib.Timeout.add(100, () => {
            if (!source.scanning && source in this.sources) {
                update_horizon();
                if (!this.is_waiting || this.sources.size == 1) {
                    conversations_loaded();
                }
                continue_loading();
            }
            return false;
        });
    }

    private void on_scan_error(Geary.App.ConversationMonitor monitor,
                               GLib.Error err) {
        get_source(monitor).has_failed = true;
    }


    // ------------------------
    // Model
    // ------------------------

    private void on_conversations_added(Geary.App.ConversationMonitor monitor,
                                        Gee.Collection<Geary.App.Conversation> conversations) {
        var added = new Gee.ArrayList<Geary.App.Conversation>();
        foreach (Geary.App.Conversation convo in conversations) {
            // The conversation may be bogus, if so don't do anything
            if (convo.get_latest_recv_email(ANYWHERE) != null) {
                added.add(convo);
            } else {
                debug("Cannot add conversation: last email is null");
            }
        }
        add_items(get_source(monitor), added);

        debug("Added %d/%d conversations.", added.size, conversations.size);
    }

    private void on_conversations_removed(Geary.App.ConversationMonitor monitor,
                                          Gee.Collection<Geary.App.Conversation> conversations) {
        debug("Removing %d conversations.", conversations.size);

        remove_items(get_source(monitor), conversations);
    }

    private void on_conversation_updated(Geary.App.ConversationMonitor sender, Geary.App.Conversation convo, Gee.Collection<Geary.Email> emails) {
        conversation_updated(convo);
        update_item(get_source(sender), convo);
    }
}
