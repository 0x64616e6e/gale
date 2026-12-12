/* Copyright 2016 Software Freedom Conservancy Inc.
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later).  See the COPYING file in this distribution.
 */

private class Gale.App.FetchOperation : Gale.App.AsyncFolderOperation {
    public override Type folder_type { get { return typeof(Gale.Folder); } }

    public Gale.Email? result = null;
    public Gale.Email.Field required_fields;
    public Gale.Folder.ListFlags flags;

    public FetchOperation(Gale.Email.Field required_fields, Gale.Folder.ListFlags flags) {
        this.required_fields = required_fields;
        this.flags = flags;
    }

    public override async Gee.Collection<Gale.EmailIdentifier> execute_async(
        Gale.Folder folder, Gee.Collection<Gale.EmailIdentifier> ids,
        Cancellable? cancellable) throws Error {
        assert(result == null);
        Gale.EmailIdentifier? id = Collection.first(ids);
        assert(id != null);

        result = yield folder.fetch_email_async(
            id, required_fields, flags, cancellable);
        return Gale.iterate<Gale.EmailIdentifier>(id).to_array_list();
    }
}
