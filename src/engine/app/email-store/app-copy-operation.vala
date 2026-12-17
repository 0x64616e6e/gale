/* Copyright 2016 Software Freedom Conservancy Inc.
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later).  See the COPYING file in this distribution.
 */

private class Gale.App.CopyOperation : Gale.App.AsyncFolderOperation {
    public override Type folder_type { get { return typeof(Gale.FolderSupport.Copy); } }

    public Gale.FolderPath destination;

    public CopyOperation(Gale.FolderPath destination) {
        this.destination = destination;
    }

    public override async Gee.Collection<Gale.EmailIdentifier> execute_async(
        Gale.Folder folder, Gee.Collection<Gale.EmailIdentifier> ids,
        Cancellable? cancellable) throws Error {
        Gale.FolderSupport.Copy? copy = folder as Gale.FolderSupport.Copy;
        assert(copy != null);

        yield copy.copy_email_async(
            Collection.copy(ids), destination, cancellable
        );
        return ids;
    }
}
