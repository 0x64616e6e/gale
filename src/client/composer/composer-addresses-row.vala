/*
 * Copyright © 2016 Software Freedom Conservancy Inc.
 * Copyright © 2025 Niels De Graef <nielsdegraef@gmail.com>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * A widget that allows a user to create a list of email addresses
 * (for example a "CC" row).
 */
public class Composer.AddressesRow : Adw.EntryRow, Geary.BaseInterface {


    private const uint SEARCH_TIMEOUT_MSEC = 100;
    private const int MAX_POPOVER_WIDTH = 400;


    /**
     * The list of email addresses.
     *
     * Check the "is-valid" property to see if they are actually valid.
     *
     * Manually setting this property will override any text that was there before.
     */
    public Geary.RFC822.MailboxAddresses addresses {
        get { return this._addresses; }
        set {
            this.text = value.to_full_display();
            this.undo.reset();
        }
    }
    private Geary.RFC822.MailboxAddresses _addresses = new Geary.RFC822.MailboxAddresses();

    /** Determines if the entry contains only valid email addresses (and is not empty) */
    public bool is_valid { get; private set; default = false; }

    /** Determines if nothing has been entered. */
    public bool is_empty {
        get { return Geary.String.is_empty_or_whitespace(this.text); }
    }

    /** Contacts to suggest addresses from, if any. */
    public Application.ContactStore? contacts { get; set; default = null; }

    private Components.EntryUndo undo;
    private AddressSuggestionPopover popover;
    private Geary.TimeoutManager search_timer;
    private GLib.Cancellable? search_cancellable = null;
    private bool is_inserting = false;


    construct {
        base_ref();

        this.undo = new Components.EntryUndo(this);
        this.search_timer = new Geary.TimeoutManager.milliseconds(
            SEARCH_TIMEOUT_MSEC, on_search_timeout
        );

        this.popover = new AddressSuggestionPopover();
        this.popover.selected_address.connect(insert_address_at_cursor);
        this.popover.set_parent(this);

        this.changed.connect(on_changed);
        get_delegate().notify["cursor-position"].connect(on_cursor_moved);

        var focus = new Gtk.EventControllerFocus();
        focus.enter.connect(on_focus_enter);
        focus.leave.connect(on_focus_leave);
        ((Gtk.Widget) this).add_controller(focus);

        var key = new Gtk.EventControllerKey();
        // Need to see these before the text does, since it would
        // otherwise handle them itself
        key.propagation_phase = CAPTURE;
        key.key_pressed.connect(on_key_pressed);
        ((Gtk.Widget) this).add_controller(key);

        // Text entries copy text dragged from other entries, but
        // addresses should be moved when dragged between rows
        var drop = new Gtk.DropTarget(typeof(string), MOVE);
        drop.propagation_phase = CAPTURE;
        drop.accept.connect(is_drag_from_other_row);
        drop.drop.connect(on_addresses_dropped);
        ((Gtk.Widget) this).add_controller(drop);
    }

    public AddressesRow(string title) {
        Object(title: title);
    }

    ~AddressesRow() {
        base_unref();
    }

    public override void dispose() {
        clear_suggestions();
        if (this.popover.parent != null) {
            this.popover.unparent();
        }
        base.dispose();
    }

    public override void size_allocate(int width, int height, int baseline) {
        base.size_allocate(width, height, baseline);
        if (this.popover.visible) {
            this.popover.present();
        }
    }

    /** Forgets about any changes made, so they can't be undone. */
    internal void reset_undo() {
        this.undo.reset();
    }

    /**
     * Hides any address suggestions being displayed.
     *
     * Returns true if there were any.
     */
    internal bool hide_suggestions() {
        bool was_visible = this.popover.visible;
        clear_suggestions();
        return was_visible;
    }

    private void clear_suggestions() {
        this.search_timer.reset();
        cancel_search();
        if (this.popover.visible) {
            this.popover.popdown();
        }
    }

    private bool has_text_focus() {
        return ((Gtk.Widget) get_delegate()).has_focus;
    }

    // Finds the offsets in characters of the address the cursor is
    // at, not including any separating commas
    private void find_current_address(out int start, out int end) {
        int cursor = get_position();
        start = 0;
        end = -1;

        int offset = 0;
        int index = 0;
        unichar c = 0;
        bool in_quote = false;
        string text = this.text;
        while (end < 0 && text.get_next_char(ref index, out c)) {
            if (c == '"') {
                in_quote = !in_quote;
            } else if (c == ',' && !in_quote) {
                if (offset < cursor) {
                    start = offset + 1;
                } else {
                    end = offset;
                }
            }
            offset++;
        }
        if (end < 0) {
            end = offset;
        }
    }

    // Returns the part of the current address before the cursor
    private string get_search_key() {
        int start, end;
        find_current_address(out start, out end);
        return get_chars(start, get_position()).replace("\"", "").strip();
    }

    private void insert_address_at_cursor(Geary.RFC822.MailboxAddress mailbox) {
        int start, end;
        find_current_address(out start, out end);

        // Keep anything that is already an address after the cursor
        int position = get_position();
        string formatted = mailbox.to_full_display();
        if ("@" in get_chars(position, end)) {
            end = position;
            formatted = formatted + ", ";
        }
        if (start > 0) {
            formatted = " " + formatted;
        }

        // Take care to do a delete then an insert here so that
        // Component.EntryUndo can combine the two into a single
        // undoable command.
        this.is_inserting = true;
        if (start < end) {
            delete_text(start, end);
        }
        insert_text(formatted, -1, ref start);
        set_position(start);
        this.is_inserting = false;

        clear_suggestions();
    }

    private bool is_drag_from_other_row(Gdk.Drop drop) {
        // The text being dragged is always the focused one's selection
        Gtk.Widget? focus = get_root().get_focus();
        var source = (
            focus != null ? focus.get_ancestor(typeof(AddressesRow)) : null
        );
        return (
            drop.drag != null &&
            source != null &&
            source != this &&
            MOVE in drop.actions &&
            drop.formats.contain_gtype(typeof(string))
        );
    }

    private bool on_addresses_dropped(GLib.Value value, double x, double y) {
        string dropped = value.get_string().strip();
        while (dropped.has_prefix(",") || dropped.has_suffix(",")) {
            dropped = dropped.has_prefix(",")
                ? dropped.substring(1) : dropped.slice(0, -1);
            dropped = dropped.strip();
        }
        if (dropped == "") {
            return false;
        }

        string current = this.text.chomp();
        if (current != "" && !current.has_suffix(",")) {
            current += ",";
        }
        if (current != "") {
            current += " ";
        }
        this.is_inserting = true;
        this.text = current + dropped;
        this.is_inserting = false;
        return true;
    }

    private void on_changed() {
        var addresses = new Geary.RFC822.MailboxAddresses();
        if (!this.is_empty) {
            try {
                addresses = new Geary.RFC822.MailboxAddresses.from_rfc822_string(
                    this.text
                );
            } catch (Geary.RFC822.Error err) {
                // Leave the list empty, and hence not valid
            }
        }

        bool is_valid = !addresses.is_empty;
        foreach (Geary.RFC822.MailboxAddress address in addresses) {
            if (!address.is_valid()) {
                is_valid = false;
                break;
            }
        }

        this._addresses = addresses;
        this.is_valid = is_valid;
        notify_property("addresses");
        notify_property("is-empty");

        // Only show errors when done with editing, but clear them as
        // soon as they have been fixed
        if (is_valid || this.is_empty || !has_text_focus()) {
            update_error_style();
        }

        if (!this.is_inserting && has_text_focus()) {
            this.search_timer.start();
        }
    }

    private void update_error_style() {
        if (this.is_valid || this.is_empty) {
            remove_css_class("error");
            this.tooltip_text = null;
        } else {
            add_css_class("error");
            this.tooltip_text =
                /// Translators: Tooltip for the composer's To, Cc and
                /// similar fields
                _("This contains an invalid email address");
        }
    }

    private async void search_contacts() {
        cancel_search();
        string key = get_search_key();
        if (key == "" || this.contacts == null) {
            clear_suggestions();
            return;
        }

        var cancellable = new GLib.Cancellable();
        this.search_cancellable = cancellable;
        bool has_results = yield this.popover.search_contacts(
            this.contacts, key, cancellable
        );
        if (!cancellable.is_cancelled()) {
            this.search_cancellable = null;
            if (has_results && get_mapped() && has_text_focus()) {
                this.popover.set_size_request(
                    int.min(get_width(), MAX_POPOVER_WIDTH), -1
                );
                this.popover.popup();
            } else {
                this.popover.popdown();
            }
        }
    }

    private void cancel_search() {
        if (this.search_cancellable != null) {
            this.search_cancellable.cancel();
            this.search_cancellable = null;
        }
    }

    private void on_search_timeout() {
        this.search_contacts.begin();
    }

    private void on_cursor_moved() {
        if (this.popover.visible && !this.is_inserting) {
            this.search_timer.start();
        }
    }

    private void on_focus_enter() {
        remove_css_class("error");
    }

    private void on_focus_leave() {
        clear_suggestions();
        update_error_style();
    }

    private bool on_key_pressed(uint keyval,
                                uint keycode,
                                Gdk.ModifierType state) {
        Gdk.ModifierType modifiers = (
            state & Gtk.accelerator_get_default_mod_mask()
        );
        if (!this.popover.visible || modifiers != 0) {
            return Gdk.EVENT_PROPAGATE;
        }

        switch (keyval) {
        case Gdk.Key.Down:
        case Gdk.Key.KP_Down:
            this.popover.select_next();
            return Gdk.EVENT_STOP;

        case Gdk.Key.Up:
        case Gdk.Key.KP_Up:
            this.popover.select_previous();
            return Gdk.EVENT_STOP;

        case Gdk.Key.Return:
        case Gdk.Key.KP_Enter:
        case Gdk.Key.ISO_Enter:
            this.popover.activate_selected();
            return Gdk.EVENT_STOP;

        case Gdk.Key.Tab:
            // Complete the address, but not if it has been typed out
            // completely. Either way, also move on to the next widget
            if (!("@" in get_search_key())) {
                this.popover.activate_selected();
            }
            return Gdk.EVENT_PROPAGATE;

        case Gdk.Key.Escape:
            clear_suggestions();
            return Gdk.EVENT_STOP;
        }
        return Gdk.EVENT_PROPAGATE;
    }

}

/**
 * A helper object to list not just the addresses but also their related contact
 */
public class ContactAddressItem : GLib.Object {
    public Application.Contact contact { get; construct set; }
    public Geary.RFC822.MailboxAddress address { get; construct set; }

    /** The text that was searched for, as entered by the user. */
    public string query { get; construct set; }

    public ContactAddressItem(Application.Contact contact,
                              Geary.RFC822.MailboxAddress address,
                              string query) {
        Object(contact: contact, address: address, query: query);
    }
}

/**
 * Displays a list of addresses that match what is being entered.
 *
 * This never takes the keyboard focus, so that the user can continue
 * typing. The widget with the focus should use the methods here to
 * let the user navigate the list.
 */
public class AddressSuggestionPopover : Gtk.Popover {

    // Minimum visibility for the contact to appear in autocompletion.
    private const Geary.Contact.Importance VISIBILITY_THRESHOLD =
        Geary.Contact.Importance.RECEIVED_FROM;
    private const uint MAX_RESULTS = 20;

    private GLib.ListStore model;
    private Gtk.SingleSelection selection;
    private Gtk.ListView list;
    private Gtk.ScrolledWindow scroller;

    /**
     * Fired when the user has selected an address suggestion
     */
    public signal void selected_address(Geary.RFC822.MailboxAddress address);

    construct {
        this.autohide = false;
        this.can_focus = false;
        this.has_arrow = false;
        this.position = BOTTOM;
        this.halign = START;

        var factory = new Gtk.SignalListItemFactory();
        factory.setup.connect(on_setup_item);
        factory.bind.connect(on_bind_item);

        this.model = new GLib.ListStore(typeof(ContactAddressItem));
        this.selection = new Gtk.SingleSelection(this.model);

        this.list = new Gtk.ListView(this.selection, factory);
        this.list.single_click_activate = true;
        this.list.activate.connect(on_activate);

        this.scroller = new Gtk.ScrolledWindow();
        this.scroller.hscrollbar_policy = NEVER;
        this.scroller.propagate_natural_height = true;
        this.scroller.max_content_height = 300;
        this.scroller.child = this.list;
        this.child = this.scroller;
    }

    public void select_next() {
        select(this.selection.selected + 1);
    }

    public void select_previous() {
        if (this.selection.selected > 0) {
            select(this.selection.selected - 1);
        }
    }

    public void activate_selected() {
        on_activate(this.list, this.selection.selected);
    }

    /**
     * Updates the list for the given query.
     *
     * Returns true if there is anything to suggest.
     */
    public async bool search_contacts(Application.ContactStore contacts,
                                      string query,
                                      GLib.Cancellable? cancellable) {
        Gee.Collection<Application.Contact>? results = null;
        try {
            results = yield contacts.search(
                query,
                VISIBILITY_THRESHOLD,
                MAX_RESULTS,
                cancellable
            );
        } catch (GLib.IOError.CANCELLED err) {
            // All good
        } catch (GLib.Error err) {
            debug("Error searching contacts for completion: %s", err.message);
        }

        if (cancellable == null || !cancellable.is_cancelled()) {
            this.model.remove_all();
            if (results != null) {
                foreach (Application.Contact contact in results) {
                    for (uint i = 0; i < contact.email_addresses.get_n_items(); i++) {
                        var addr = (Geary.RFC822.MailboxAddress) contact.email_addresses.get_item(i);
                        this.model.append(
                            new ContactAddressItem(contact, addr, query)
                        );
                    }
                }
            }
            if (this.model.get_n_items() == 1) {
                // No use suggesting what has already been entered
                var item = (ContactAddressItem) this.model.get_item(0);
                if (item.address.address.down() == query.down()) {
                    this.model.remove_all();
                }
            }
            // A scrollbar needs more space than a single row does
            this.scroller.vscrollbar_policy = (
                this.model.get_n_items() > 1 ? Gtk.PolicyType.AUTOMATIC : Gtk.PolicyType.NEVER
            );
            if (this.model.get_n_items() > 0) {
                select(0);
            }
        }
        return this.model.get_n_items() > 0;
    }

    private void select(uint position) {
        if (position < this.model.get_n_items()) {
            this.list.scroll_to(position, SELECT, null);
        }
    }

    private void on_setup_item(Object object) {
        unowned var item = (Gtk.ListItem) object;
        item.focusable = false;
        item.child = new AddressSuggestionRow();
    }

    private void on_bind_item(Object object) {
        unowned var item = (Gtk.ListItem) object;
        unowned var row = (AddressSuggestionRow) item.child;
        row.update((ContactAddressItem) item.item);
    }

    private void on_activate(Gtk.ListView list, uint position) {
        var item = this.model.get_item(position) as ContactAddressItem;
        if (item != null) {
            selected_address(item.address);
        }
    }

}

private class AddressSuggestionRow : Gtk.Box {

    private Adw.Avatar avatar;
    private Gtk.Label name_label;
    private Gtk.Label address_label;
    private Gtk.Image favourite;

    construct {
        this.orientation = HORIZONTAL;
        this.spacing = 12;

        this.avatar = new Adw.Avatar(32, null, true);
        append(this.avatar);

        var names = new Gtk.Box(VERTICAL, 0);
        names.valign = CENTER;
        names.hexpand = true;
        append(names);

        this.name_label = new Gtk.Label("");
        this.name_label.ellipsize = END;
        this.name_label.xalign = 0;
        names.append(this.name_label);

        this.address_label = new Gtk.Label("");
        this.address_label.ellipsize = END;
        this.address_label.xalign = 0;
        this.address_label.add_css_class("dimmed");
        this.address_label.add_css_class("caption");
        names.append(this.address_label);

        this.favourite = new Gtk.Image.from_icon_name("starred-symbolic");
        this.favourite.tooltip_text =
            /// Translators: Tooltip for a suggested email address
            _("Favourite contact");
        append(this.favourite);
    }

    public void update(ContactAddressItem item) {
        string? name = item.contact.display_name;
        if (Geary.String.is_empty_or_whitespace(name) ||
            name == item.address.address ||
            item.address.is_spoofed()) {
            name = null;
        }
        this.avatar.text = name;
        this.avatar.show_initials = (name != null);
        this.name_label.set_markup(highlight(name ?? "", item.query));
        this.name_label.visible = (name != null);
        this.address_label.set_markup(
            highlight(item.address.address, item.query)
        );
        this.favourite.visible = item.contact.is_favourite;
    }

    // Returns markup with any words starting with the query in bold
    private string highlight(string text, string query) {
        string value = text.normalize() ?? "";
        try {
            var regex = new GLib.Regex(
                "\\b" + GLib.Regex.escape_string(query.normalize() ?? ""),
                CASELESS
            );
            GLib.MatchInfo match;
            var markup = new GLib.StringBuilder();
            int last = 0;
            regex.match(value, 0, out match);
            while (match.matches()) {
                int start, end;
                match.fetch_pos(0, out start, out end);
                markup.append(GLib.Markup.escape_text(value.slice(last, start)));
                markup.append("<b>");
                markup.append(GLib.Markup.escape_text(value.slice(start, end)));
                markup.append("</b>");
                last = end;
                match.next();
            }
            markup.append(GLib.Markup.escape_text(value.substring(last)));
            return markup.str;
        } catch (GLib.RegexError err) {
            debug("Error matching contact: %s", err.message);
        }
        return GLib.Markup.escape_text(value);
    }

}
