/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/** Properties of a Gmail API folder. */
internal class Geary.GmailApi.FolderProperties : Geary.FolderProperties {

    public FolderProperties(int total, int unread, bool is_openable) {
        base(
            total, unread,
            Trillian.UNKNOWN, // has children
            Trillian.FALSE,   // supports children
            Trillian.from_boolean(is_openable),
            false,            // is local only
            false,            // is virtual
            false             // create never returns id
        );
    }

    public void set_total(int total) {
        if (this.email_total != total) {
            this.email_total = total;
        }
    }

    public void set_unread(int unread) {
        if (this.email_unread != unread) {
            this.email_unread = unread;
        }
    }

    public void set_has_children(bool has_children) {
        this.has_children = Trillian.from_boolean(has_children);
    }

}
