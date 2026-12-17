/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Indicates an {@link Account} can search email it has not downloaded.
 *
 * Only some accounts implement this, so check for it with `account as
 * Geary.AccountSupport.RemoteSearch`. {@link App.SearchFolder} uses it
 * to add to the results found locally.
 */
public interface Geary.AccountSupport.RemoteSearch : Geary.Account {

    /**
     * Determines if a search may find email that is not stored locally.
     *
     * This is false if the account is offline, if it downloads all
     * email anyway, or if the query can't be evaluated by the server.
     */
    public abstract bool can_search_remote(SearchQuery query);

    /**
     * Downloads email matching the given query that isn't stored yet.
     *
     * The newest email is fetched first, and at most about the given
     * number. To continue, pass the page returned by the last call with
     * the same query. No page is returned if there is no more.
     *
     * The server's idea of what matches is not quite the same as that
     * of {@link Account.local_search_async}, so use the latter to find
     * out what does after this returns.
     */
    public abstract async void fetch_matching_email(
        SearchQuery query,
        int count,
        string? page,
        GLib.Cancellable? cancellable,
        out string? next_page
    ) throws GLib.Error;

}
