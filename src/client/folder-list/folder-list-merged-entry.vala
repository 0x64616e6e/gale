/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/** An entry for something that belongs to several accounts. */
public abstract class FolderList.MergedEntry :
    Geary.BaseObject, Sidebar.Entry, Sidebar.SelectableEntry {

    /** What the entry is for. */
    public abstract Application.MergedView view { get; }

    public abstract string get_sidebar_name();

    public abstract string? get_sidebar_tooltip();

    public abstract string? get_sidebar_icon();

    public abstract int get_count();

    public virtual string to_string() {
        return "MergedEntry: " + get_sidebar_name();
    }

}


/** The entry for the inboxes of all accounts. */
public class FolderList.AllInboxesEntry :
    FolderList.MergedEntry, Sidebar.EmphasizableEntry {

    public override Application.MergedView view {
        get { return INBOXES; }
    }

    private Gee.Set<Geary.Folder> inboxes = new Gee.HashSet<Geary.Folder>();
    private Gee.Set<Geary.Folder> has_new = new Gee.HashSet<Geary.Folder>();


    public void add_inbox(Geary.Folder inbox) {
        if (this.inboxes.add(inbox)) {
            inbox.properties.notify.connect(on_properties_changed);
            entry_changed();
        }
    }

    public void remove_inbox(Geary.Account account) {
        var iter = this.inboxes.iterator();
        while (iter.next()) {
            Geary.Folder inbox = iter.get();
            if (inbox.account == account) {
                inbox.properties.notify.disconnect(on_properties_changed);
                this.has_new.remove(inbox);
                iter.remove();
            }
        }
        entry_changed();
    }

    public void set_has_new(Geary.Folder inbox, bool has_new) {
        if (has_new ? this.has_new.add(inbox) : this.has_new.remove(inbox)) {
            entry_changed();
        }
    }

    public bool is_emphasized() {
        return !this.has_new.is_empty;
    }

    public override string get_sidebar_name() {
        return Util.I18n.get_all_inboxes_name();
    }

    public override string? get_sidebar_tooltip() {
        int total = 0;
        foreach (var inbox in this.inboxes) {
            total += inbox.properties.email_total;
        }
        return FolderEntry.get_count_description(total, get_count());
    }

    public override string? get_sidebar_icon() {
        return "mail-inbox-symbolic";
    }

    public override int get_count() {
        int unread = 0;
        foreach (var inbox in this.inboxes) {
            unread += inbox.properties.email_unread;
        }
        return unread;
    }

    private void on_properties_changed() {
        entry_changed();
    }

}


/** The entry for a search in all accounts. */
public class FolderList.SearchAllEntry : FolderList.MergedEntry {

    public override Application.MergedView view {
        get { return SEARCH; }
    }

    public override string get_sidebar_name() {
        /// Translators: Name of the search results in the folder list, when
        /// searching all accounts
        return _("Search all accounts");
    }

    public override string? get_sidebar_tooltip() {
        return null;
    }

    public override string? get_sidebar_icon() {
        return "edit-find-symbolic";
    }

    public override int get_count() {
        return 0;
    }

}
