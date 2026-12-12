/* Copyright 2016 Software Freedom Conservancy Inc.
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later).  See the COPYING file in this distribution.
 */

private abstract class Gale.App.AsyncFolderOperation : BaseObject {
    public abstract Type folder_type { get; }

    public abstract async Gee.Collection<Gale.EmailIdentifier> execute_async(
        Gale.Folder folder, Gee.Collection<Gale.EmailIdentifier> ids,
        Cancellable? cancellable) throws Error;
}
