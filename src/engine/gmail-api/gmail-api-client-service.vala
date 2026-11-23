/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * The incoming service for Gmail API accounts.
 *
 * This tracks network reachability of the Gmail API and the status
 * of the account's {@link Synchronizer}, so the account's online
 * status and service problems are reported as for IMAP accounts.
 */
internal class Geary.GmailApi.ClientService : Geary.ClientService {

    /** {@inheritDoc} */
    public override string logging_domain {
        get { return LOGGING_DOMAIN; }
    }

    /** The REST client used by this service. */
    public RestClient client { get; private set; }

    /** Fired when the API becomes reachable and syncing may start. */
    public signal void ready();

    /** Fired when the API becomes unreachable. */
    public signal void unavailable();


    public ClientService(AccountInformation account,
                         ServiceInformation configuration,
                         Endpoint remote,
                         RestClient client) {
        base(account, configuration, remote);
        this.client = client;
        this.client.authentication_failed.connect(on_authentication_failed);
    }

    /** {@inheritDoc} */
    public override async void start(GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        notify_started();
    }

    /** {@inheritDoc} */
    public override async void stop(GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        notify_stopped();
        unavailable();
    }

    /** Called by the account when a sync succeeds. */
    internal void sync_succeeded() {
        if (this.current_status != CONNECTED) {
            notify_connected();
        }
    }

    /** Called by the account when a sync fails. */
    internal void sync_failed(GLib.Error err) {
        if (err is ApiError.AUTHENTICATION_FAILED) {
            notify_authentication_failed();
        } else if (err is GLib.IOError || err is GLib.ResolverError ||
                   err is GLib.TlsError || err is ApiError.SERVER_ERROR ||
                   err is ApiError.RATE_LIMITED) {
            notify_connection_failed(new ErrorContext(err));
        } else {
            notify_unrecoverable_error(new ErrorContext(err));
        }
    }

    /** {@inheritDoc} */
    protected override void became_reachable() {
        this.client.reset_token();
        ready();
    }

    /** {@inheritDoc} */
    protected override void became_unreachable() {
        unavailable();
    }

    private void on_authentication_failed() {
        // Handled when the sync fails
    }

}
