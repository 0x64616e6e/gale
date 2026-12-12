/* Copyright 2016 Software Freedom Conservancy Inc.
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later).  See the COPYING file in this distribution.
 */

private class Gale.App.MarkOperation : Gale.App.AsyncFolderOperation {
    public override Type folder_type { get { return typeof(Gale.FolderSupport.Mark); } }

    public Gale.EmailFlags? flags_to_add;
    public Gale.EmailFlags? flags_to_remove;

    public MarkOperation(Gale.EmailFlags? flags_to_add, Gale.EmailFlags? flags_to_remove) {
        this.flags_to_add = flags_to_add;
        this.flags_to_remove = flags_to_remove;
    }

    public override async Gee.Collection<Gale.EmailIdentifier> execute_async(
        Gale.Folder folder, Gee.Collection<Gale.EmailIdentifier> ids,
        Cancellable? cancellable) throws Error {
        Gale.FolderSupport.Mark? mark = folder as Gale.FolderSupport.Mark;
        assert(mark != null);

        yield mark.mark_email_async(
            Collection.copy(ids), flags_to_add, flags_to_remove, cancellable
        );
        return ids;
    }
}
