/*
 * Copyright © 2017-2020 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

public class Mock.Account : Gale.Account,
    ValaUnit.TestAssertions,
    ValaUnit.MockObject {


    protected Gee.Queue<ValaUnit.ExpectedCall> expected {
        get; set; default = new Gee.LinkedList<ValaUnit.ExpectedCall>();
    }


    public Account(Gale.AccountInformation config) {
        base(config,
             new ClientService(
                 config,
                 config.incoming,
                 new Gale.Endpoint(
                     new GLib.NetworkAddress(
                         config.incoming.host, config.incoming.port
                     ),
                     0, 0
                 )
             ),
             new ClientService(
                 config,
                 config.outgoing,
                 new Gale.Endpoint(
                     new GLib.NetworkAddress(
                         config.outgoing.host, config.outgoing.port
                     ),
                     0, 0
                 )
             )
        );
    }

    public override async void open_async(GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        void_call("open_async", { cancellable });
    }

    public override async void close_async(GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        void_call("close_async", { cancellable });
    }

    public override bool is_open() {
        try {
            return boolean_call("is_open", {}, false);
        } catch (GLib.Error err) {
            return false;
        }
    }

    public override void cancel_remote_update() {
        try {
            void_call("cancel_remote_update", {});
        } catch (GLib.Error err) {
        }
    }

    public override async void rebuild_async(GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        void_call("rebuild_async", { cancellable });
    }

    public override Gee.Collection<Gale.Folder>
        list_matching_folders(Gale.FolderPath? parent) {
        try {
            return object_call<Gee.Collection<Gale.Folder>>(
                "get_containing_folders_async",
                {parent},
                Gee.List.empty<Gale.Folder>()
            );
        } catch (GLib.Error err) {
            return Gee.Collection.empty<Gale.Folder>();
        }
    }

    public override async Gale.Folder create_personal_folder(
        string name,
        Gale.Folder.SpecialUse use = NONE,
        GLib.Cancellable? cancellable = null
    ) throws GLib.Error {
        return object_call<Folder>(
            "create_personal_folder",
            { box_arg(name), box_arg(use), cancellable },
            new Folder(null, null, null, use, null)
        );
    }

    /** {@inheritDoc} */
    public override void register_local_folder(Gale.Folder local)
        throws GLib.Error {
        void_call("register_local_folder", { local });
    }

    /** {@inheritDoc} */
    public override void deregister_local_folder(Gale.Folder local)
        throws GLib.Error {
        void_call("deregister_local_folder", { local });
    }

    public override Gale.EmailIdentifier to_email_identifier(GLib.Variant serialised)
        throws Gale.EngineError.BAD_PARAMETERS {
        try {
            return object_or_throw_call<Gale.EmailIdentifier>(
                "to_email_identifier",
                { box_arg(serialised) },
                new Gale.EngineError.BAD_PARAMETERS("Mock error")
            );
        } catch (Gale.EngineError.BAD_PARAMETERS err) {
            throw err;
        } catch (GLib.Error err) {
            return new EmailIdentifer(0);
        }
    }

    public override Gale.FolderPath to_folder_path(GLib.Variant serialised)
        throws Gale.EngineError.BAD_PARAMETERS {
        try {
            return object_or_throw_call<Gale.FolderPath>(
                "to_folder_path",
                { box_arg(serialised) },
                new Gale.EngineError.BAD_PARAMETERS("Mock error")
            );
        } catch (Gale.EngineError.BAD_PARAMETERS err) {
            throw err;
        } catch (GLib.Error err) {
            return new Gale.FolderRoot("#mock", false);
        }
    }

    public override Gale.Folder get_folder(Gale.FolderPath path)
        throws Gale.EngineError.NOT_FOUND {
        try {
            return object_or_throw_call<Folder>(
                "get_folder",
                { path },
                new Gale.EngineError.NOT_FOUND("Mock error")
            );
        } catch (Gale.EngineError.NOT_FOUND err) {
            throw err;
        } catch (GLib.Error err) {
            return new Folder(null, null, null, NONE, null);
        }
    }

    public override Gee.Collection<Gale.Folder> list_folders() {
        try {
            return object_call<Gee.Collection<Gale.Folder>>(
                "list_folders", {}, Gee.List.empty<Gale.Folder>()
            );
        } catch (GLib.Error err) {
            return Gee.List.empty<Gale.Folder>();
        }
    }

    public override Gale.Folder? get_special_folder(Gale.Folder.SpecialUse special) {
        try {
            return object_call<Gale.Folder?>(
                "get_special_folder", {box_arg(special)}, null
            );
        } catch (GLib.Error err) {
            return null;
        }
    }

    public override async Gale.Folder
        get_required_special_folder_async(Gale.Folder.SpecialUse special,
                                          GLib.Cancellable? cancellable = null)
    throws GLib.Error {
        return object_or_throw_call<Gale.Folder>(
            "get_required_special_folder_async",
            { box_arg(special), cancellable },
            new Gale.EngineError.NOT_FOUND("Mock call")
        );
    }

    public override async Gee.MultiMap<Gale.Email,Gale.FolderPath?>?
        local_search_message_id_async(Gale.RFC822.MessageID message_id,
                                      Gale.Email.Field requested_fields,
                                      bool partial_ok,
                                      Gee.Collection<Gale.FolderPath?>? folder_blacklist,
                                      Gale.EmailFlags? flag_blacklist,
                                      GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        return object_call<Gee.MultiMap<Gale.Email,Gale.FolderPath?>?>(
            "local_search_message_id_async",
            {
                message_id,
                box_arg(requested_fields),
                box_arg(partial_ok),
                folder_blacklist,
                flag_blacklist,
                cancellable
            },
            null
        );
    }

    public override async Gee.List<Gale.Email> list_local_email_async(
        Gee.Collection<Gale.EmailIdentifier> ids,
        Gale.Email.Field required_fields,
        GLib.Cancellable? cancellable = null
    ) throws GLib.Error {
        return object_or_throw_call<Gee.List<Gale.Email>>(
            "list_local_email_async",
            {ids, box_arg(required_fields), cancellable},
            new Gale.EngineError.NOT_FOUND("Mock call")
        );
    }

    public override async Gale.Email
        local_fetch_email_async(Gale.EmailIdentifier email_id,
                                Gale.Email.Field required_fields,
                                GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        return object_or_throw_call<Gale.Email>(
            "local_fetch_email_async",
            {email_id, box_arg(required_fields), cancellable},
            new Gale.EngineError.NOT_FOUND("Mock call")
        );
    }

    public override Gale.SearchQuery new_search_query(
        Gee.List<Gale.SearchQuery.Term> expression,
        string text
    ) throws GLib.Error {
        return new SearchQuery(expression, text);
    }

    public override async Gee.Collection<Gale.EmailIdentifier>?
        local_search_async(Gale.SearchQuery query,
                           int limit = 100,
                           int offset = 0,
                           Gee.Collection<Gale.FolderPath?>? folder_blacklist = null,
                           Gee.Collection<Gale.EmailIdentifier>? search_ids = null,
                           GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        return object_call<Gee.Collection<Gale.EmailIdentifier>?>(
            "local_search_async",
            {
                query,
                box_arg(limit),
                box_arg(offset),
                folder_blacklist,
                search_ids,
                cancellable
            },
            null
        );
    }

    public override async Gee.Set<string>?
        get_search_matches_async(Gale.SearchQuery query,
                                 Gee.Collection<Gale.EmailIdentifier> ids,
                                 GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        return object_call<Gee.Set<string>?>(
            "get_search_matches_async", {query, ids, cancellable}, null
        );
    }

    public override async Gee.MultiMap<Gale.EmailIdentifier,Gale.FolderPath>?
        get_containing_folders_async(Gee.Collection<Gale.EmailIdentifier> ids,
                                     GLib.Cancellable? cancellable)
        throws GLib.Error {
        return object_call<Gee.MultiMap<Gale.EmailIdentifier, Gale.FolderPath>?>(
            "get_containing_folders_async", {ids, cancellable}, null
        );
    }

    public override async void cleanup_storage(GLib.Cancellable? cancellable) {
        try {
            void_call("cleanup_storage", {cancellable});
        } catch (GLib.Error err) {
            // fine
        }
    }

}
