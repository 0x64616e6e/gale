/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

public class ConversationList.RowActionTest : TestCase {


    /** A folder that supports everything the actions are about. */
    private class TestFolder : Mock.Folder,
        Geary.FolderSupport.Archive,
        Geary.FolderSupport.Mark,
        Geary.FolderSupport.Move,
        Geary.FolderSupport.Remove {

        public TestFolder(Geary.Folder.SpecialUse used_as) {
            base(null, null, null, used_as, null);
        }

        public async Geary.Revokable? archive_email_async(
            Gee.Collection<Geary.EmailIdentifier> email_ids,
            GLib.Cancellable? cancellable = null
        ) throws GLib.Error {
            return null;
        }

        public async void mark_email_async(
            Gee.Collection<Geary.EmailIdentifier> email_ids,
            Geary.EmailFlags? flags_to_add,
            Geary.EmailFlags? flags_to_remove,
            GLib.Cancellable? cancellable = null
        ) throws GLib.Error {
        }

        public async Geary.Revokable? move_email_async(
            Gee.Collection<Geary.EmailIdentifier> to_move,
            Geary.FolderPath destination,
            GLib.Cancellable? cancellable = null
        ) throws GLib.Error {
            return null;
        }

        public async void remove_email_async(
            Gee.Collection<Geary.EmailIdentifier> email_ids,
            GLib.Cancellable? cancellable = null
        ) throws GLib.Error {
        }

    }


    public RowActionTest() {
        base("ConversationList.RowActionTest");
        add_test("list_for_folder", list_for_folder);
        add_test("list_for_unsupported", list_for_unsupported);
    }

    public void list_for_folder() throws GLib.Error {
        assert_actions(INBOX, "read star archive trash ");
        assert_actions(NONE, "read star archive trash ");
        // Archiving would do nothing, or only remove the star
        assert_actions(ARCHIVE, "read star trash ");
        assert_actions(ALL_MAIL, "read star trash ");
        assert_actions(FLAGGED, "read star trash ");
        // There is nowhere else to move it
        assert_actions(TRASH, "read star archive delete ");
    }

    public void list_for_unsupported() throws GLib.Error {
        assert_equal<int?>(
            RowAction.list_for_folder(
                new Mock.Folder(null, null, null, NONE, null)
            ).length,
            0
        );
    }

    private void assert_actions(Geary.Folder.SpecialUse used_as,
                                string expected) throws GLib.Error {
        var actual = new GLib.StringBuilder();
        foreach (var action in RowAction.list_for_folder(new TestFolder(used_as))) {
            switch (action) {
            case TOGGLE_READ:
                actual.append("read ");
                break;
            case TOGGLE_STAR:
                actual.append("star ");
                break;
            case ARCHIVE:
                actual.append("archive ");
                break;
            case TRASH:
                actual.append("trash ");
                break;
            case DELETE:
                actual.append("delete ");
                break;
            }
        }
        assert_equal(actual.str, expected);
    }

}
