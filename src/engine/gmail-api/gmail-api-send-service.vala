/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * The outgoing service for Gmail API accounts.
 *
 * This re-uses the SMTP service's outbox and queue handling, so
 * undo-send, retrying and sent notifications work as for SMTP, but
 * delivers messages with `users.messages.send`. Gmail saves sent
 * messages in Sent itself.
 */
internal class Geary.GmailApi.SendService : Smtp.ClientService {

    private RestClient client;


    public SendService(AccountInformation account,
                       ServiceInformation configuration,
                       Endpoint remote,
                       RestClient client) {
        base(account, configuration, remote);
        this.client = client;
    }

    /** {@inheritDoc} */
    protected override async GMime.EncodingConstraint
        get_encoding_constraint(GLib.Cancellable? cancellable) {
        // Gmail supports 8BITMIME
        return GMime.EncodingConstraint.8BIT;
    }

    /** {@inheritDoc} */
    protected override async bool load_credentials(GLib.Cancellable? cancellable)
        throws GLib.Error {
        // The client gets access tokens by itself when needed. There
        // is nothing for the mediator to load when signed in to Google
        // using the browser.
        return true;
    }

    /** {@inheritDoc} */
    protected override async void send_email_internal(RFC822.Message rfc822,
                                                      GLib.Cancellable? cancellable)
        throws GLib.Error {
        this.sending_monitor.notify_start();
        try {
            // Use the native format so Bcc headers are included;
            // Gmail removes them and delivers to the Bcc recipients.
            yield this.client.upload_message(
                "POST", "messages/send", rfc822.get_rfc822_buffer(), cancellable
            );
        } catch (ApiError.AUTHENTICATION_FAILED err) {
            throw new SmtpError.AUTHENTICATION_FAILED(err.message);
        } catch (ApiError.BAD_REQUEST err) {
            throw new SmtpError.SERVER_ERROR(err.message);
        } finally {
            this.sending_monitor.notify_finish();
        }
    }

}
