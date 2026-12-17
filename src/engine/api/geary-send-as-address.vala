/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * An address a service allows email to be sent from.
 *
 * @see AccountSupport.SendAs
 */
public class Geary.SendAsAddress : BaseObject {


    /** The address and the display name to use with it, if any. */
    public RFC822.MailboxAddress mailbox { get; private set; }

    /** The signature for this address as HTML, or null if it has none. */
    public string? signature { get; private set; }

    /** Determines if this is the account's own address. */
    public bool is_primary { get; private set; }

    /** Determines if new email should be sent from this address. */
    public bool is_default { get; private set; }


    public SendAsAddress(RFC822.MailboxAddress mailbox,
                         string? signature,
                         bool is_primary,
                         bool is_default) {
        this.mailbox = mailbox;
        this.signature = signature;
        this.is_primary = is_primary;
        this.is_default = is_default;
    }

    /** Determines if all properties are the same as another's. */
    public bool equal_to(SendAsAddress other) {
        return (
            this.mailbox.address == other.mailbox.address &&
            this.mailbox.name == other.mailbox.name &&
            this.signature == other.signature &&
            this.is_primary == other.is_primary &&
            this.is_default == other.is_default
        );
    }

}
