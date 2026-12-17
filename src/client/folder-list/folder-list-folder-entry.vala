/* Copyright 2016 Software Freedom Conservancy Inc.
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later).  See the COPYING file in this distribution.
 */

// A folder of any type in the folder list.
public class FolderList.FolderEntry :
    FolderList.AbstractFolderEntry,
    Sidebar.EmphasizableEntry,
    Sidebar.LabelEntry {


    private Application.FolderContext context;
    private Geary.AccountSupport.Labels? labelled;
    private bool has_new;


    public FolderEntry(Application.FolderContext context) {
        base(context.folder);
        this.context = context;
        this.context.notify.connect(on_context_changed);
        this.has_new = false;
        this.labelled = context.folder.account as Geary.AccountSupport.Labels;
        if (this.labelled != null) {
            this.labelled.labels_changed.connect(on_labels_changed);
        }
        this.folder.properties.notify[Geary.FolderProperties.PROP_NAME_EMAIL_TOTAL].connect(on_counts_changed);
        this.folder.properties.notify[Geary.FolderProperties.PROP_NAME_EMAIL_UNREAD].connect(on_counts_changed);
    }

    ~FolderEntry() {
        this.context.notify.disconnect(on_context_changed);
        if (this.labelled != null) {
            this.labelled.labels_changed.disconnect(on_labels_changed);
        }
        this.folder.properties.notify[Geary.FolderProperties.PROP_NAME_EMAIL_TOTAL].disconnect(on_counts_changed);
        this.folder.properties.notify[Geary.FolderProperties.PROP_NAME_EMAIL_UNREAD].disconnect(on_counts_changed);
    }

    public override string get_sidebar_name() {
        return this.context.display_name;
    }

    public override string? get_sidebar_tooltip() {
        return get_count_description(
            this.folder.properties.email_total,
            this.folder.properties.email_unread
        );
    }

    internal static string get_count_description(int total, int unread) {
        // Translators: Label displaying total number of email
        // messages in a folder. String substitution is the actual
        // number.
        string total_msg = ngettext(
            "%d message", "%d messages", total
        ).printf(total);

        if (unread == 0)
            return total_msg;

        // Translators: Label displaying number of unread email
        // messages in a folder. String substitution is the actual
        // number.
        string unread_msg = ngettext(
            "%d unread", "%d unread", unread
        ).printf(unread);

        // Translators: This string represents the divider between two
        // messages: "n messages" and "n unread", shown in the folder
        // list as a tooltip.  Please use your languages conventions
        // for combining the two, i.e. a comma (",") for English; "6
        // messages, 3 unread"
        return _("%s, %s").printf(total_msg, unread_msg);
    }

    public override string? get_sidebar_icon() {
        return this.context.icon_name;
    }

    public override string to_string() {
        return "FolderEntry: " + get_sidebar_name();
    }

    public Geary.EmailLabel? get_sidebar_label() {
        Geary.EmailLabel? label = (
            this.labelled != null
            ? this.labelled.get_folder_label(this.folder)
            : null
        );
        return label != null && label.is_user_label ? label : null;
    }

    public bool is_emphasized() {
        return has_new;
    }

    public void set_has_new(bool has_new) {
        if (this.has_new == has_new)
            return;

        this.has_new = has_new;
        entry_changed();
    }

    public override int get_count() {
        switch (this.context.displayed_count) {
        case TOTAL:
            return folder.properties.email_total;

        case UNREAD:
            return folder.properties.email_unread;

        default:
            return 0;
        }
    }

    private void on_counts_changed() {
        entry_changed();
    }

    private void on_context_changed() {
        entry_changed();
    }

    private void on_labels_changed() {
        if (get_sidebar_label() != null) {
            entry_changed();
        }
    }

}
