/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

/**
 * An account editor pane for choosing the kind of account to add.
 */
[GtkTemplate (ui = "/io/github/dragosboca/Gale/accounts_editor_provider_pane.ui")]
internal class Accounts.EditorProviderPane : EditorPane {


    /** {@inheritDoc} */
    internal override bool is_operation_running {
        get; protected set; default = false;
    }

    /** {@inheritDoc} */
    internal override GLib.Cancellable? op_cancellable {
        get; protected set; default = null;
    }

    /** {@inheritDoc} */
    protected override weak Accounts.Editor editor { get; set; }


    static construct {
        typeof(ProviderChooser).ensure();
    }


    internal EditorProviderPane(Editor editor) {
        this.editor = editor;
    }

    [GtkCallback]
    private void on_provider_chosen(Gale.ServiceProvider provider) {
        this.editor.push_pane(new EditorAddPane(this.editor, provider));
    }

}


/**
 * Lists the kinds of accounts that can be added.
 */
[GtkTemplate (ui = "/io/github/dragosboca/Gale/accounts-provider-chooser.ui")]
internal class Accounts.ProviderChooser : Adw.PreferencesGroup {


    /** Fired when the user has chosen an email provider. */
    public signal void provider_chosen(Gale.ServiceProvider provider);


    [GtkCallback]
    private void on_gmail_activated() {
        provider_chosen(GMAIL);
    }

    [GtkCallback]
    private void on_other_activated() {
        provider_chosen(OTHER);
    }

}
