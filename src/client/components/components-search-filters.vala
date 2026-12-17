/*
 * Copyright © 2026 Gale contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * A row of chips to filter a search with.
 *
 * The query's text is the only place filters are kept. A chip is
 * active if its operator is in the query, no matter how it got
 * there, and using a chip only changes that text.
 */
public class Components.SearchFilters : Adw.Bin {


    // Anything longer is easier to read in the entry
    private const int MAX_CHIP_CHARS = 24;

    private const int SCROLL_STEP = 48;


    /** A popover for choosing the value of an operator. */
    private abstract class FilterPopover : Gtk.Popover {


        /** The chip this is for. */
        public weak ValueChip? chip = null;

        protected Gtk.Box content {
            get; private set;
            default = new Gtk.Box(Gtk.Orientation.VERTICAL, 12);
        }

        protected Gtk.Button remove_button {
            get; private set; default = new Gtk.Button();
        }


        /** Fired when the filter should be removed. */
        public signal void removed();


        construct {
            this.content.margin_top = 6;
            this.content.margin_bottom = 6;
            this.content.margin_start = 6;
            this.content.margin_end = 6;
            this.content.width_request = 250;
            this.child = this.content;

            /// Translators: Button label in the popover of a search
            /// filter, removes the filter from the search
            this.remove_button.label = _("Remove Filter");
            this.remove_button.clicked.connect(() => {
                popdown();
                removed();
            });
        }

        protected static Gtk.ListBox new_list(out Gtk.ScrolledWindow scrolled) {
            var list = new Gtk.ListBox();
            list.selection_mode = NONE;
            list.add_css_class("navigation-sidebar");
            scrolled = new Gtk.ScrolledWindow();
            scrolled.hscrollbar_policy = NEVER;
            scrolled.propagate_natural_height = true;
            scrolled.max_content_height = 260;
            scrolled.child = list;
            return list;
        }

        protected static Gtk.ListBoxRow new_row(string title,
                                                string? subtitle = null) {
            var box = new Gtk.Box(Gtk.Orientation.VERTICAL, 2);
            box.margin_top = 6;
            box.margin_bottom = 6;
            var title_label = new Gtk.Label(title);
            title_label.xalign = 0;
            title_label.ellipsize = END;
            box.append(title_label);
            if (subtitle != null) {
                var subtitle_label = new Gtk.Label(subtitle);
                subtitle_label.xalign = 0;
                subtitle_label.ellipsize = END;
                subtitle_label.add_css_class("caption");
                subtitle_label.add_css_class("dim-label");
                box.append(subtitle_label);
            }
            var row = new Gtk.ListBoxRow();
            row.child = box;
            row.tooltip_text = subtitle ?? title;
            return row;
        }

    }


    /** Lets people enter any text. */
    private class TextPopover : FilterPopover {


        protected Gtk.Entry entry {
            get; private set; default = new Gtk.Entry();
        }

        private Gtk.Button apply_button = new Gtk.Button();


        /** Fired when some text was entered. */
        public signal void entered(string text);


        public TextPopover(string title) {
            var heading = new Gtk.Label(title);
            heading.xalign = 0;
            heading.add_css_class("heading");
            this.content.append(heading);

            this.entry.update_property(Gtk.AccessibleProperty.LABEL, title);
            this.entry.activate.connect(on_apply);
            this.entry.changed.connect(() => {
                this.apply_button.sensitive = (this.entry.text.strip() != "");
            });
            this.content.append(this.entry);

            /// Translators: Button label in the popover of a search
            /// filter, adds the filter to the search
            this.apply_button.label = _("Apply");
            this.apply_button.sensitive = false;
            this.apply_button.add_css_class("suggested-action");
            this.apply_button.clicked.connect(on_apply);

            var buttons = new Gtk.Box(Gtk.Orientation.HORIZONTAL, 6);
            buttons.homogeneous = true;
            buttons.append(this.remove_button);
            buttons.append(this.apply_button);
            this.content.append(buttons);
        }

        public virtual void prepare(string? value) {
            this.entry.text = value ?? "";
            this.entry.select_region(0, -1);
            this.remove_button.visible = (value != null);
        }

        protected void choose(string value) {
            popdown();
            entered(value);
        }

        private void on_apply() {
            string text = this.entry.text.strip();
            if (text != "") {
                choose(text);
            }
        }

    }


    /** Lets people enter any text, or choose one of their contacts. */
    private class ContactPopover : TextPopover {


        private const int MAX_CONTACTS = 8;


        private Gee.Collection<Application.AccountContext> contexts;
        private Gtk.ListBox list;
        private Gtk.ScrolledWindow scrolled;
        private GLib.Cancellable? searching = null;
        private bool is_preparing = false;


        public ContactPopover(string title,
                              Gee.Collection<Application.AccountContext> contexts) {
            base(title);
            this.contexts = contexts;

            this.list = new_list(out this.scrolled);
            this.list.update_property(
                Gtk.AccessibleProperty.LABEL,
                /// Translators: Accessible label of the list of
                /// contacts to filter a search with
                _("Contacts")
            );
            this.list.row_activated.connect((row) => {
                choose(row.get_data<string>("value"));
            });
            this.content.insert_child_after(this.scrolled, this.entry);

            this.entry.changed.connect(() => {
                if (!this.is_preparing) {
                    this.update_contacts.begin(this.entry.text.strip());
                }
            });
            this.closed.connect(() => {
                if (this.searching != null) {
                    this.searching.cancel();
                }
            });
        }

        public override void prepare(string? value) {
            this.is_preparing = true;
            base.prepare(value);
            this.is_preparing = false;
            // What is there already is not what they are looking for
            this.update_contacts.begin("");
        }

        private async void update_contacts(string text) {
            if (this.searching != null) {
                this.searching.cancel();
            }
            var cancellable = new GLib.Cancellable();
            this.searching = cancellable;

            var rows = new Gee.ArrayList<Gtk.ListBoxRow>();
            if (text == "") {
                /// Translators: The user, in the list of people to
                /// filter a search with
                add_contact(rows, _("Me"), null, "me");
            }
            try {
                // With several accounts, each gets its share of the list
                int max = int.max(1, MAX_CONTACTS / this.contexts.size);
                foreach (var context in this.contexts) {
                    if (text == "") {
                        if (context.account.contact_store == null) {
                            continue;
                        }
                        // Those they are in touch with most
                        foreach (var contact in
                                 yield context.account.contact_store.search(
                                     "%",
                                     Geary.Contact.Importance.RECEIVED_FROM,
                                     max,
                                     cancellable
                                 )) {
                            add_contact(
                                rows,
                                contact.real_name,
                                contact.email,
                                contact.email
                            );
                        }
                    } else {
                        foreach (var contact in
                                 yield context.contacts.search(
                                     text,
                                     Geary.Contact.Importance.SEEN,
                                     max,
                                     cancellable
                                 )) {
                            for (uint i = 0;
                                 i < contact.email_addresses.get_n_items(); i++) {
                                var mailbox = (Geary.RFC822.MailboxAddress)
                                    contact.email_addresses.get_item(i);
                                add_contact(
                                    rows,
                                    contact.display_name,
                                    mailbox.address,
                                    mailbox.address
                                );
                            }
                        }
                    }
                }
            } catch (GLib.IOError.CANCELLED err) {
                return;
            } catch (GLib.Error err) {
                debug("Unable to look for contacts: %s", err.message);
            }

            if (!cancellable.is_cancelled()) {
                this.list.remove_all();
                foreach (var row in rows) {
                    this.list.append(row);
                }
                this.scrolled.visible = !rows.is_empty;
            }
        }

        private void add_contact(Gee.List<Gtk.ListBoxRow> rows,
                                 string? name,
                                 string? address,
                                 string value) {
            bool is_known = Geary.traverse(rows).any(
                // Several accounts may have the same contact
                (row) => row.get_data<string>("value") == value
            );
            if (!is_known && rows.size < MAX_CONTACTS) {
                bool has_name = (
                    !Geary.String.is_empty_or_whitespace(name) && name != address
                );
                var row = new_row(
                    has_name ? name : address, has_name ? address : null
                );
                row.set_data<string>("value", value);
                rows.add(row);
            }
        }

    }


    /** Lets people choose one of an account's labels or folders. */
    private class FolderPopover : FilterPopover {


        private Geary.Account account;
        private Gtk.SearchEntry entry = new Gtk.SearchEntry();
        private Gtk.ListBox list;


        /** Fired when a folder was chosen. */
        public signal void chosen(Geary.Folder folder);


        public FolderPopover(Geary.Account account, string title) {
            this.account = account;

            this.entry.placeholder_text = title;
            this.entry.update_property(Gtk.AccessibleProperty.LABEL, title);
            this.entry.stop_search.connect(() => { popdown(); });
            this.content.append(this.entry);

            Gtk.ScrolledWindow scrolled;
            this.list = new_list(out scrolled);
            this.list.update_property(Gtk.AccessibleProperty.LABEL, title);
            this.list.set_filter_func(filter_row);
            this.list.row_activated.connect((row) => {
                popdown();
                chosen(row.get_data<Geary.Folder>("folder"));
            });
            var placeholder = new Gtk.Label(
                /// Translators: Shown if no label or folder has a name
                /// with what has been entered
                _("None found")
            );
            placeholder.margin_top = 12;
            placeholder.margin_bottom = 12;
            placeholder.add_css_class("dim-label");
            this.list.set_placeholder(placeholder);
            this.content.append(scrolled);
            this.content.append(this.remove_button);

            this.entry.search_changed.connect(() => {
                this.list.invalidate_filter();
            });
            this.entry.activate.connect(() => {
                for (int i = 0; this.list.get_row_at_index(i) != null; i++) {
                    var row = this.list.get_row_at_index(i);
                    if (row.get_child_visible()) {
                        row.activate();
                        break;
                    }
                }
            });
        }

        // Static so that the list doesn't hold a reference to the
        // popover, which would then never be released
        private static bool filter_row(Gtk.ListBoxRow row) {
            var popover = row.get_ancestor(
                typeof(FolderPopover)
            ) as FolderPopover;
            return (
                popover == null ||
                popover.entry.text.strip().casefold() in
                row.get_data<string>("name").casefold()
            );
        }

        public void prepare(bool is_active) {
            this.entry.text = "";
            this.remove_button.visible = is_active;
            this.list.remove_all();
            foreach (var folder in list_folders(this.account)) {
                string name = get_folder_name(folder);
                var row = new_row(name);
                row.set_data<string>("name", name);
                row.set_data<Geary.Folder>("folder", folder);
                this.list.append(row);
            }
        }

    }


    /** Lets people choose a range of dates. */
    private class DatePopover : FilterPopover {


        private const string[] PRESETS = {
            "newer_than:7d", "newer_than:30d", "newer_than:12m", "older_than:1y"
        };


        private Adw.ToggleGroup comparison = new Adw.ToggleGroup();
        private Gtk.Calendar calendar = new Gtk.Calendar();
        private Util.Email.SearchToken? since = null;
        private Util.Email.SearchToken? until = null;


        /** Fired when an operator for a date has been chosen. */
        public signal void chosen(string operator, bool is_only);


        public DatePopover(Util.Email.SearchExpressionFactory factory) {
            Gtk.ScrolledWindow scrolled;
            var presets = new_list(out scrolled);
            presets.update_property(
                Gtk.AccessibleProperty.LABEL,
                /// Translators: Accessible label of the list of common
                /// ranges of dates to filter a search with
                _("Common ranges")
            );
            foreach (string preset in PRESETS) {
                presets.append(
                    new_row(get_label(factory.tokenise(preset)[0]))
                );
            }
            presets.row_activated.connect((row) => {
                popdown();
                chosen(PRESETS[row.get_index()], true);
            });
            this.content.append(scrolled);

            var after = new Adw.Toggle();
            after.name = "after";
            /// Translators: Choice in the date filter of a search, for
            /// mail from the date chosen below or later
            after.label = C_("Search filter", "After");
            this.comparison.add(after);
            var before = new Adw.Toggle();
            before.name = "before";
            /// Translators: Choice in the date filter of a search, for
            /// mail from before the date chosen below
            before.label = C_("Search filter", "Before");
            this.comparison.add(before);
            this.comparison.homogeneous = true;
            this.content.append(this.comparison);

            this.comparison.notify["active-name"].connect(update_calendar);
            this.content.append(this.calendar);

            // Not applied when selecting a day, since the calendar
            // doesn't tell if that is the one that already was, so it
            // would be impossible to choose today
            var apply_button = new Gtk.Button();
            apply_button.label = _("Apply");
            apply_button.add_css_class("suggested-action");
            apply_button.clicked.connect(() => {
                popdown();
                chosen(
                    this.comparison.active_name + ":" +
                    this.calendar.get_date().format("%Y-%m-%d"),
                    false
                );
            });

            var buttons = new Gtk.Box(Gtk.Orientation.HORIZONTAL, 6);
            buttons.homogeneous = true;
            buttons.append(this.remove_button);
            buttons.append(apply_button);
            this.content.append(buttons);
        }

        public void prepare(Util.Email.SearchToken? since,
                            Util.Email.SearchToken? until) {
            this.since = since;
            this.until = until;
            this.remove_button.visible = (since != null || until != null);
            // They are likely to want to add the other one
            this.comparison.active_name = (
                since != null && until == null ? "before" : "after"
            );
            update_calendar();
        }

        /** Shows the date already in use, or today. */
        private void update_calendar() {
            var token = (
                this.comparison.active_name == "after" ? this.since : this.until
            );
            GLib.DateTime? date = null;
            if (token != null) {
                date = (
                    Util.Email.SearchExpressionFactory.parse_date(token.value) ??
                    Util.Email.SearchExpressionFactory.parse_age(token.value)
                );
            }
            this.calendar.set_date(date ?? new GLib.DateTime.now_local());
        }

    }


    /** A chip with a popover for choosing a value. */
    private class ValueChip : Adw.Bin {


        /** The name of the operator to add. */
        public string operator { get; construct; }

        public string title { get; construct; }

        public FilterPopover? popover {
            get { return (FilterPopover?) this.button.popover; }
            set {
                this.button.popover = value;
                if (value != null) {
                    value.chip = this;
                }
            }
        }

        /** The active token, if any. */
        public Util.Email.SearchToken? token = null;

        /** The text shown for what is active, if any. */
        public string? active_text { get; private set; default = null; }

        private Gtk.MenuButton button = new Gtk.MenuButton();
        private Gtk.Label label = new Gtk.Label(null);


        public ValueChip(string operator, string title) {
            Object(operator: operator, title: title);
        }

        construct {
            this.label.ellipsize = END;
            this.label.max_width_chars = MAX_CHIP_CHARS;
            var box = new Gtk.Box(Gtk.Orientation.HORIZONTAL, 4);
            box.append(this.label);
            box.append(new Gtk.Image.from_icon_name("pan-down-symbolic"));
            this.button.child = box;
            this.child = this.button;
            set_value(null);
        }

        public void set_value(string? text) {
            this.active_text = text;
            this.label.label = text ?? this.title;
            this.tooltip_text = (
                text != null && text.char_count() > MAX_CHIP_CHARS ? text : null
            );
            set_active_class(this.button, text != null);
        }

    }


    /** A chip for an operator that has only one value. */
    private class ToggleChip : Gtk.ToggleButton {


        public string operator { get; construct; }

        /** The active token, if any. */
        public Util.Email.SearchToken? token = null;


        public ToggleChip(string operator, string title) {
            Object(operator: operator);
            this.label = title;
        }

    }


    /** The text of the query. */
    public string query { get; private set; default = ""; }

    /** Determines if any filter is active. */
    public bool has_active {
        get { return this.active_labels.length > 0; }
    }

    private Application.Configuration config;
    private Geary.Account? account = null;
    private Util.Email.SearchExpressionFactory? factory = null;
    private string[] active_labels = {};

    // Labels on Gmail, folders elsewhere
    private bool has_labels = false;

    private Gtk.ScrolledWindow scrolled = new Gtk.ScrolledWindow();
    private Gtk.Box chips = new Gtk.Box(Gtk.Orientation.HORIZONTAL, 6);

    // Chips for what the others can't show, in front of those
    private Gee.List<string> extra_labels = new Gee.ArrayList<string>();
    private Gtk.Box extra_chips = new Gtk.Box(Gtk.Orientation.HORIZONTAL, 6);

    private ValueChip from;
    private ValueChip to;
    private ValueChip subject;
    private ValueChip label;
    private ValueChip folder;
    private ValueChip date;
    private Util.Email.SearchToken? until = null;
    private ToggleChip[] toggles = {};

    // What chips showed the last time, null if not active
    private Gee.Map<Gtk.Widget,string?> shown_values =
        new Gee.HashMap<Gtk.Widget,string?>();
    private Gtk.Widget? chip_to_show = null;


    /** Fired when a chip was used to change the query. */
    public signal void query_changed(string query);


    public SearchFilters(Application.Configuration config) {
        this.config = config;

        add_css_class("geary-search-filters");
        /// Translators: Accessible label of the row of buttons to
        /// filter a search with
        this.chips.update_property(
            Gtk.AccessibleProperty.LABEL, _("Search filters")
        );

        this.extra_chips.visible = false;
        this.chips.append(this.extra_chips);

        /// Translators: Button label, filters a search by sender
        this.from = new ValueChip("from", C_("Search filter", "From"));
        this.chips.append(this.from);
        /// Translators: Button label, filters a search by recipient
        this.to = new ValueChip("to", C_("Search filter", "To"));
        this.chips.append(this.to);
        /// Translators: Button label, filters a search by subject
        this.subject = new ValueChip("subject", C_("Search filter", "Subject"));
        var subject_popover = new TextPopover(this.subject.title);
        subject_popover.entered.connect(on_text_entered);
        this.subject.popover = subject_popover;
        connect_popover(this.subject);
        this.chips.append(this.subject);

        /// Translators: Button label, filters a search to show only
        /// messages with attachments
        add_toggle("has:attachment", C_("Search filter", "Has Attachment"));
        /// Translators: Button label, filters a search to show only
        /// unread messages
        add_toggle("is:unread", C_("Search filter", "Unread"));
        /// Translators: Button label, filters a search to show only
        /// starred messages
        add_toggle("is:starred", C_("Search filter", "Starred"));

        /// Translators: Button label, filters a search by label
        this.label = new ValueChip("label", C_("Search filter", "Label"));
        this.chips.append(this.label);
        /// Translators: Button label, filters a search by folder
        this.folder = new ValueChip("in", C_("Search filter", "Folder"));
        this.chips.append(this.folder);
        /// Translators: Button label, filters a search by date
        this.date = new ValueChip("after", C_("Search filter", "Date"));
        this.chips.append(this.date);

        // No scrollbar since it would cover the chips. Being able to
        // scroll is shown at the edges instead.
        this.scrolled.hscrollbar_policy = EXTERNAL;
        this.scrolled.vscrollbar_policy = NEVER;
        this.scrolled.propagate_natural_width = true;
        this.scrolled.add_css_class("undershoot-start");
        this.scrolled.add_css_class("undershoot-end");
        // Otherwise the labels would be as short as possible
        var viewport = new Gtk.Viewport(null, null);
        viewport.hscroll_policy = NATURAL;
        viewport.child = this.chips;
        this.scrolled.child = viewport;
        this.child = this.scrolled;

        // Most mice can only scroll vertically
        var scroll = new Gtk.EventControllerScroll(VERTICAL);
        scroll.scroll.connect(on_scroll);
        this.chips.add_controller(scroll);

        update_chips();
    }

    /**
     * Sets the accounts to search.
     *
     * With more than one, there is no chip for labels and folders, since
     * each account has its own.
     */
    public void set_accounts(Gee.Collection<Application.AccountContext> contexts) {
        if (this.account != null) {
            this.account.folders_available_unavailable.disconnect(
                on_folders_changed
            );
        }
        this.account = null;
        this.factory = null;
        if (!contexts.is_empty) {
            var first = Geary.Collection.first(contexts).account;
            this.factory = new Util.Email.SearchExpressionFactory(
                this.config.get_search_strategy(), first.information, first
            );
            set_contact_popover(this.from, contexts);
            set_contact_popover(this.to, contexts);
            if (contexts.size == 1) {
                this.account = first;
                first.folders_available_unavailable.connect(on_folders_changed);
                this.has_labels = (first is Geary.AccountSupport.Labels);
                set_folder_popover(this.label);
                set_folder_popover(this.folder);
            } else {
                this.label.popover = null;
                this.folder.popover = null;
            }

            var date_popover = new DatePopover(this.factory);
            date_popover.chosen.connect(on_date_chosen);
            date_popover.removed.connect(on_date_removed);
            date_popover.map.connect(() => {
                ((DatePopover) this.date.popover).prepare(
                    this.date.token, this.until
                );
            });
            this.date.popover = date_popover;
        } else {
            // They would keep the account alive
            foreach (var chip in new ValueChip[] {
                    this.from, this.to, this.label, this.folder, this.date
                }) {
                chip.popover = null;
            }
        }
        update_chips();
    }

    /** Updates the chips for a query, such as when typing. */
    public void update(string query) {
        if (this.query != query) {
            this.query = query;
            update_chips();
        }
    }

    /** Returns the labels of all active filters. */
    public string[] get_active_labels() {
        return this.active_labels;
    }

    /** Returns the query without any of its filters. */
    public string get_unfiltered_query() {
        string query = this.query;
        while (this.factory != null) {
            var filters = list_filters(query);
            if (filters.is_empty) {
                break;
            }
            query = this.factory.replace_token(query, filters[0], null);
        }
        return query;
    }

    /** Returns the tokens in a query that chips are shown for. */
    private Gee.List<Util.Email.SearchToken> list_filters(string query) {
        var filters = new Gee.ArrayList<Util.Email.SearchToken>();
        int depth = 0;
        foreach (var token in this.factory.tokenise(query)) {
            switch (token.kind) {
            case GROUP_START:
            case ANY_GROUP_START:
                depth++;
                break;
            case GROUP_END:
                depth = int.max(0, depth - 1);
                break;
            case OPERATOR:
                // What is in a group might mean the opposite of what
                // a chip for it would say
                if (depth == 0 && this.factory.is_supported(token)) {
                    filters.add(token);
                }
                break;
            default:
                break;
            }
        }
        return filters;
    }

    private void update_chips() {
        var extras = new Gee.ArrayList<Util.Email.SearchToken>();
        ValueChip[] value_chips = {
            this.from, this.to, this.subject, this.label, this.folder, this.date
        };
        foreach (var chip in value_chips) {
            chip.token = null;
        }
        foreach (var chip in this.toggles) {
            chip.token = null;
        }
        this.until = null;
        string[] labels = {};

        bool has_folders = (
            this.account != null && !list_folders(this.account).is_empty
        );
        this.label.visible = has_folders && this.has_labels;
        this.folder.visible = has_folders && !this.has_labels;

        if (this.factory != null) {
            foreach (var token in list_filters(this.query)) {
                if (!set_token(token)) {
                    extras.add(token);
                }
                labels += get_label(token);
            }
        }
        this.active_labels = labels;

        foreach (var chip in value_chips) {
            chip.set_value(chip.token != null ? get_label(chip.token) : null);
        }
        if (this.until != null) {
            this.date.set_value(
                this.date.token == null
                ? get_label(this.until)
                /// Translators: Label for a date filter of a search
                /// with a range, for example "After 1/1/2026, before
                /// 2/1/2026"
                : _("%s, %s").printf(
                    get_label(this.date.token), get_label(this.until)
                )
            );
        }
        foreach (var chip in this.toggles) {
            chip.active = (chip.token != null);
            set_active_class(chip, chip.active);
        }
        update_extra_chips(extras);

        Gtk.Widget? added = null;
        foreach (var chip in value_chips) {
            if (update_shown(chip, chip.active_text)) {
                added = chip;
            }
        }
        foreach (var chip in this.toggles) {
            if (update_shown(chip, chip.token != null ? chip.operator : null)) {
                added = chip;
            }
        }
        if (added != null) {
            show_chip(added);
        } else if (labels.length == 0 && this.get_focus_child() == null) {
            scroll_to_start();
        }

        this.sensitive = (this.factory != null);
    }

    /** Returns true if a chip is active, but wasn't the same before. */
    private bool update_shown(Gtk.Widget chip, string? value) {
        bool is_new = (value != null && this.shown_values.get(chip) != value);
        this.shown_values.set(chip, value);
        return is_new;
    }

    /** Scrolls to a chip, since typed ones may not be visible. */
    private void show_chip(Gtk.Widget chip) {
        bool is_waiting = (this.chip_to_show != null);
        this.chip_to_show = chip;
        if (!is_waiting) {
            // Its size changes with its label, but only after this is
            // called for the next frame, so wait for the one after that
            bool is_next = false;
            add_tick_callback((widget, clock) => {
                if (!is_next) {
                    is_next = true;
                    return GLib.Source.CONTINUE;
                }
                var filters = (SearchFilters) widget;
                ((Gtk.Viewport) filters.scrolled.child).scroll_to(
                    filters.chip_to_show, null
                );
                filters.chip_to_show = null;
                return GLib.Source.REMOVE;
            });
        }
    }

    private void scroll_to_start() {
        var adjustment = this.scrolled.hadjustment;
        adjustment.value = (
            get_direction() == RTL ? adjustment.upper : adjustment.lower
        );
    }

    /** Has a chip show a token, returns false if none can. */
    private bool set_token(Util.Email.SearchToken token) {
        if (token.is_negated || token.is_group) {
            return false;
        }
        ValueChip? chip = null;
        switch (token.name) {
        case "from":
            chip = this.from;
            break;
        case "to":
            chip = this.to;
            break;
        case "subject":
            chip = this.subject;
            break;
        case "label":
            chip = this.has_labels ? this.label : this.folder;
            break;
        case "in":
            chip = this.has_labels ? null : this.folder;
            break;
        case "after":
        case "newer_than":
            chip = this.date;
            break;
        case "before":
        case "older_than":
            if (this.until == null) {
                this.until = token;
                return true;
            }
            return false;
        case "has":
        case "is":
            string operator = "%s:%s".printf(token.name, token.value.down());
            foreach (var toggle in this.toggles) {
                if (toggle.operator == operator && toggle.token == null) {
                    toggle.token = token;
                    return true;
                }
            }
            return false;
        }
        if (chip == null || !chip.visible || chip.token != null) {
            return false;
        }
        chip.token = token;
        return true;
    }

    private void update_extra_chips(Gee.List<Util.Email.SearchToken> tokens) {
        var labels = new Gee.ArrayList<string>();
        foreach (var token in tokens) {
            labels.add(get_label(token));
        }
        bool is_changed = (
            labels.size != this.extra_labels.size ||
            !labels.contains_all(this.extra_labels)
        );
        this.extra_labels = labels;

        int focused = -1;
        int index = 0;
        Gtk.Widget? child = this.extra_chips.get_first_child();
        while (child != null) {
            if (child.has_focus) {
                focused = index;
            }
            index++;
            child = child.get_next_sibling();
        }
        if (focused >= 0) {
            // Removing it would move the focus to the entry
            this.from.child_focus(TAB_FORWARD);
        }
        while ((child = this.extra_chips.get_first_child()) != null) {
            this.extra_chips.remove(child);
        }

        foreach (var token in tokens) {
            string title = get_label(token);
            var label = new Gtk.Label(title);
            label.ellipsize = END;
            label.max_width_chars = MAX_CHIP_CHARS;
            var box = new Gtk.Box(Gtk.Orientation.HORIZONTAL, 4);
            box.append(label);
            box.append(new Gtk.Image.from_icon_name("window-close-symbolic"));
            var button = new Gtk.Button();
            button.child = box;
            button.add_css_class("active");
            /// Translators: Tooltip of a button for a search filter,
            /// the string is the filter, for example "From: jane"
            button.tooltip_text = _("Remove “%s”").printf(title);
            button.clicked.connect(() => { replace(token, null); });
            this.extra_chips.append(button);
            if (focused >= 0 && focused-- == 0) {
                button.grab_focus();
            }
        }
        this.extra_chips.visible = !tokens.is_empty;

        if (is_changed && this.get_focus_child() == null) {
            // Show those just added
            scroll_to_start();
        }
    }

    private void add_toggle(string operator, string title) {
        var chip = new ToggleChip(operator, title);
        chip.clicked.connect(on_toggle_clicked);
        this.toggles += chip;
        this.chips.append(chip);
    }

    private void set_contact_popover(ValueChip chip,
                                     Gee.Collection<Application.AccountContext> contexts) {
        var popover = new ContactPopover(chip.title, contexts);
        popover.entered.connect(on_text_entered);
        chip.popover = popover;
        connect_popover(chip);
    }

    private void set_folder_popover(ValueChip chip) {
        var popover = new FolderPopover(this.account, chip.title);
        popover.chosen.connect(on_folder_chosen);
        chip.popover = popover;
        connect_popover(chip);
    }

    private void set_text_operator(ValueChip chip, string value) {
        replace(
            chip.token,
            "%s:%s".printf(
                chip.operator, Util.Email.SearchExpressionFactory.quote_value(value)
            )
        );
    }

    private void replace(Util.Email.SearchToken? token, string? replacement) {
        change_query(
            this.factory.replace_token(this.query, token, replacement)
        );
    }

    private void change_query(string query) {
        this.query = query;
        update_chips();
        query_changed(query);
    }

    /** Returns the folders to offer, sorted by name. */
    private static Gee.List<Geary.Folder> list_folders(Geary.Account account) {
        bool is_gmail = (account is Geary.AccountSupport.Labels);
        var folders = new Gee.ArrayList<Geary.Folder>();
        foreach (var folder in account.list_folders()) {
            if (folder.used_as == NONE ||
                (!is_gmail &&
                 folder.used_as != SEARCH &&
                 folder.used_as != OUTBOX)) {
                folders.add(folder);
            }
        }
        folders.sort((a, b) => {
                return get_folder_name(a).collate(get_folder_name(b));
            });
        return folders;
    }

    private static string get_folder_name(Geary.Folder folder) {
        return (folder.used_as != NONE)
            ? Util.I18n.to_folder_display_name(folder)
            : Util.Email.SearchExpressionFactory.get_folder_search_name(folder);
    }

    private static string get_folder_value(Geary.Folder folder) {
        switch (folder.used_as) {
        case INBOX:
            return "inbox";
        case SENT:
            return "sent";
        case DRAFTS:
            return "drafts";
        case JUNK:
            return "spam";
        case TRASH:
            return "trash";
        case ARCHIVE:
            return "archive";
        default:
            return Util.Email.SearchExpressionFactory.get_folder_search_name(
                folder
            );
        }
    }

    /** Returns a description of an operator and its value. */
    private static string get_label(Util.Email.SearchToken token) {
        string value = token.value;
        string label = value;
        switch (token.name) {
        case "from":
            /// Translators: Label for a search filter, the string is
            /// an email address or a name
            label = _("From: %s").printf(value);
            break;
        case "to":
            /// Translators: Label for a search filter, the string is
            /// an email address or a name
            label = _("To: %s").printf(value);
            break;
        case "cc":
            /// Translators: Label for a search filter, the string is
            /// an email address or a name
            label = _("Cc: %s").printf(value);
            break;
        case "bcc":
            /// Translators: Label for a search filter, the string is
            /// an email address or a name
            label = _("Bcc: %s").printf(value);
            break;
        case "subject":
            /// Translators: Label for a search filter, the string is
            /// some text
            label = _("Subject: %s").printf(value);
            break;
        case "body":
            /// Translators: Label for a search filter, the string is
            /// some text to look for in the body of messages
            label = _("Body: %s").printf(value);
            break;
        case "attachment":
            /// Translators: Label for a search filter, the string is
            /// the name of an attachment
            label = _("File name: %s").printf(value);
            break;
        case "label":
            /// Translators: Label for a search filter, the string is
            /// the name of a label
            label = _("Label: %s").printf(value);
            break;
        case "in":
            /// Translators: Label for a search filter, the string is
            /// the name of a folder
            label = _("In: %s").printf(value);
            break;
        case "larger":
            /// Translators: Label for a search filter, the string is
            /// a size such as "10M"
            label = _("Larger than %s").printf(value);
            break;
        case "smaller":
            /// Translators: Label for a search filter, the string is
            /// a size such as "10M"
            label = _("Smaller than %s").printf(value);
            break;
        case "before":
            /// Translators: Label for a search filter, the string is
            /// a date
            label = _("Before %s").printf(get_date_label(value));
            break;
        case "after":
            /// Translators: Label for a search filter, the string is
            /// a date
            label = _("After %s").printf(get_date_label(value));
            break;
        case "newer_than":
            /// Translators: Label for a search filter, the string is
            /// a period of time such as "7 days"
            label = _("Last %s").printf(get_age_label(value));
            break;
        case "older_than":
            /// Translators: Label for a search filter, the string is
            /// a period of time such as "7 days"
            label = _("Older than %s").printf(get_age_label(value));
            break;
        case "has":
            label = C_("Search filter", "Has Attachment");
            break;
        case "is":
            switch (value.down()) {
            case "unread":
                label = C_("Search filter", "Unread");
                break;
            case "read":
                /// Translators: Label for a search filter, for
                /// messages that are not unread
                label = C_("Search filter", "Read");
                break;
            case "starred":
                label = C_("Search filter", "Starred");
                break;
            case "important":
                /// Translators: Label for a search filter, for
                /// messages marked as important
                label = C_("Search filter", "Important");
                break;
            }
            break;
        }
        if (token.is_negated) {
            /// Translators: Label for a search filter that excludes
            /// what it matches, the string is the filter, for example
            /// "From: jane"
            label = _("Not %s").printf(label);
        }
        return label;
    }

    private static string get_date_label(string value) {
        GLib.DateTime? date = Util.Email.SearchExpressionFactory.parse_date(value);
        return date != null ? date.format("%x") : value;
    }

    private static string get_age_label(string value) {
        int number = int.parse(value);
        switch (value.get_char(value.index_of_nth_char(value.char_count() - 1)).tolower()) {
        case 'd':
            /// Translators: A period of time, for example in "Last 7
            /// days" or "Older than 7 days". Same for those below.
            return ngettext("%d day", "%d days", number).printf(number);
        case 'w':
            return ngettext("%d week", "%d weeks", number).printf(number);
        case 'm':
            return ngettext("%d month", "%d months", number).printf(number);
        case 'y':
            return ngettext("%d year", "%d years", number).printf(number);
        default:
            return value;
        }
    }

    private static void set_active_class(Gtk.Widget widget, bool is_active) {
        if (is_active) {
            widget.add_css_class("active");
        } else {
            widget.remove_css_class("active");
        }
    }

    private void connect_popover(ValueChip chip) {
        chip.popover.removed.connect(on_filter_removed);
        chip.popover.map.connect(on_popover_map);
    }

    // These are not lambdas, since ones using a chip would keep it and
    // this widget alive

    private void on_toggle_clicked(Gtk.Button button) {
        var chip = (ToggleChip) button;
        if (this.factory != null && chip.active != (chip.token != null)) {
            replace(chip.token, chip.active ? chip.operator : null);
        }
    }

    private void on_text_entered(TextPopover popover, string text) {
        set_text_operator(popover.chip, text);
    }

    private void on_folder_chosen(FolderPopover popover, Geary.Folder folder) {
        set_text_operator(popover.chip, get_folder_value(folder));
    }

    private void on_filter_removed(FilterPopover popover) {
        if (popover.chip.token != null) {
            replace(popover.chip.token, null);
        }
    }

    private void on_popover_map(Gtk.Widget popover) {
        var chip = ((FilterPopover) popover).chip;
        var text = popover as TextPopover;
        if (text != null) {
            text.prepare(chip.token != null ? chip.token.value : null);
        } else {
            ((FolderPopover) popover).prepare(chip.token != null);
        }
    }

    private void on_date_chosen(string operator, bool is_only) {
        string query = this.query;
        if (is_only) {
            query = remove_dates(query);
            change_query(this.factory.replace_token(query, null, operator));
        } else if (operator.has_prefix("before:")) {
            replace(this.until, operator);
        } else {
            replace(this.date.token, operator);
        }
    }

    private void on_date_removed() {
        change_query(remove_dates(this.query));
    }

    /** Removes the operators that are shown by the chip for dates. */
    private string remove_dates(string query) {
        string removed = query;
        Util.Email.SearchToken?[] tokens = { this.date.token, this.until };
        if (tokens[0] != null && tokens[1] != null &&
            tokens[0].start < tokens[1].start) {
            // From the end, so that offsets stay the same
            tokens = { this.until, this.date.token };
        }
        foreach (var token in tokens) {
            if (token != null) {
                removed = this.factory.replace_token(removed, token, null);
            }
        }
        return removed;
    }

    private void on_folders_changed() {
        update_chips();
    }

    private bool on_scroll(double dx, double dy) {
        var adjustment = this.scrolled.hadjustment;
        double value = adjustment.value;
        bool is_rtl = (get_direction() == RTL);
        adjustment.value += (is_rtl ? -dy : dy) * SCROLL_STEP;
        return adjustment.value != value;
    }

}
