/*
 * Copyright © 2017 Software Freedom Conservancy Inc.
 * Copyright © 2021 Michael Gratton <mike@vee.net>
 * Copyright © 2022 Cédric Bellegarde <cedric.bellegarde@adishatz.org>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */


/**
 * The conversations headerbar.
 *
 * @see Application.MainWindow
 */
[GtkTemplate (ui = "/io/github/dragosboca/Gale/components-headerbar-conversation.ui")]
public class Components.ConversationHeaderBar : Adw.Bin {

    /** Determines if only the menu is shown, for when space is tight. */
    public bool compact { get; set; default = false; }

    /** Determines if the title of the navigation page is shown. */
    public bool show_title { get; set; default = false; }

    [GtkChild] public unowned ConversationActions left_actions;
    [GtkChild] public unowned ConversationActions right_actions;

    [GtkChild] private unowned Adw.HeaderBar conversation_header;
    // Keep a strong ref when it's temporarily removed
    private Adw.HeaderBar? _conversation_header = null;

    public override void dispose() {
        this._conversation_header = null;
        base.dispose();
    }

    public void set_conversation_header(Gtk.Widget header)
            requires (header.parent == null) {
        if (this._conversation_header == null) {
            this._conversation_header = this.conversation_header;
        }
        header.hexpand = true;
        this.child = header;
    }

    public void remove_conversation_header(Gtk.Widget header) {
        if (this._conversation_header != null) {
            this.child = this._conversation_header;
            this._conversation_header = null;
        }
    }
}
