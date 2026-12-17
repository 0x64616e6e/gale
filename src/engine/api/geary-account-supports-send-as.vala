/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * Indicates an {@link Account} knows which addresses it can send from.
 *
 * Only some accounts implement this, so check for it with `account as
 * Geary.AccountSupport.SendAs`. This is information from the service
 * only: the user's own choices are in {@link
 * AccountInformation.sender_mailboxes} and {@link
 * AccountInformation.signature}, which are not updated from it.
 */
public interface Geary.AccountSupport.SendAs : Geary.Account {

    /** Fired when the addresses, or any of their details, change. */
    public signal void send_as_addresses_changed();

    /**
     * Returns the addresses the account may send email from.
     *
     * Addresses still waiting to be verified are not included. The
     * primary address is first. These are available as soon as the
     * account is open, before it has been synchronised, unless it has
     * never been.
     */
    public abstract Gee.List<SendAsAddress> list_send_as_addresses();

}
