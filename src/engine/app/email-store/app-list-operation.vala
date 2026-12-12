/* Copyright 2016 Software Freedom Conservancy Inc.
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later).  See the COPYING file in this distribution.
 */

private class Gale.App.ListOperation : Gale.App.AsyncFolderOperation {
    public override Type folder_type { get { return typeof(Gale.Folder); } }

    public Gee.HashSet<Gale.Email> results;
    public Gale.Email.Field required_fields;
    public Gale.Folder.ListFlags flags;

    public ListOperation(Gale.Email.Field required_fields, Gale.Folder.ListFlags flags) {
        results = new Gee.HashSet<Gale.Email>();
        this.required_fields = required_fields;
        this.flags = flags;
    }

    public override async Gee.Collection<Gale.EmailIdentifier> execute_async(
        Gale.Folder folder, Gee.Collection<Gale.EmailIdentifier> ids,
        Cancellable? cancellable) throws Error {
        Gee.List<Gale.Email>? list = yield folder.list_email_by_sparse_id_async(
            ids, required_fields, flags, cancellable);
        if (list != null)
            results.add_all(list);
        return ids;
    }
}
