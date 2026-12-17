/*
 * Copyright 2017 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

public class Mock.Folder : Gale.Folder,
    ValaUnit.TestAssertions,
    ValaUnit.MockObject {


    public override Gale.Account account {
        get { return this._account; }
    }

    public override Gale.FolderProperties properties {
        get { return this._properties; }
    }

    public override Gale.FolderPath path {
        get { return this._path; }
    }

    public override Gale.Folder.SpecialUse used_as {
        get { return this._used_as; }
    }

    public override Gale.ProgressMonitor opening_monitor {
        get { return this._opening_monitor; }
    }

    protected Gee.Queue<ValaUnit.ExpectedCall> expected {
        get; set; default = new Gee.LinkedList<ValaUnit.ExpectedCall>();
    }


    private Gale.Account _account;
    private Gale.FolderProperties _properties;
    private Gale.FolderPath _path;
    private Gale.Folder.SpecialUse _used_as;
    private Gale.ProgressMonitor _opening_monitor;


    public Folder(Gale.Account? account,
                  Gale.FolderProperties? properties,
                  Gale.FolderPath? path,
                  Gale.Folder.SpecialUse used_as,
                  Gale.ProgressMonitor? monitor) {
        this._account = account;
        this._properties = properties ?? new FolderPoperties();
        this._path = path;
        this._used_as = used_as;
        this._opening_monitor = monitor;
    }

    public override Gale.Folder.OpenState get_open_state() {
        return Gale.Folder.OpenState.CLOSED;
    }

    public override async bool open_async(Gale.Folder.OpenFlags open_flags,
                                          GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        return yield boolean_call_async(
            "open_async",
            { int_arg(open_flags), cancellable },
            false
        );
    }

    public override async bool close_async(GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        return yield boolean_call_async(
            "close_async", { cancellable }, false
        );
    }

    public override async void wait_for_close_async(GLib.Cancellable? cancellable = null)
    throws GLib.Error {
        throw new Gale.EngineError.UNSUPPORTED("Mock method");
    }

    public override async void synchronise_remote(GLib.Cancellable? cancellable)
        throws GLib.Error {
        void_call("synchronise_remote", { cancellable });
    }

    public override async Gee.Collection<Gale.EmailIdentifier> contains_identifiers(
        Gee.Collection<Gale.EmailIdentifier> ids,
        GLib.Cancellable? cancellable = null)
    throws GLib.Error {
        return yield object_call_async<Gee.Collection<Gale.EmailIdentifier>>(
            "contains_identifiers",
            {ids, cancellable},
            new Gee.LinkedList<Gale.EmailIdentifier>()
        );
    }

    public override async Gee.List<Gale.Email>?
        list_email_by_id_async(Gale.EmailIdentifier? initial_id,
                               int count,
                               Gale.Email.Field required_fields,
                               Gale.Folder.ListFlags flags,
                               GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        return yield object_call_async<Gee.List<Gale.Email>?>(
            "list_email_by_id_async",
            {initial_id, int_arg(count), box_arg(required_fields), box_arg(flags), cancellable},
            null
        );
    }

    public override async Gee.List<Gale.Email>?
        list_email_by_sparse_id_async(Gee.Collection<Gale.EmailIdentifier> ids,
                                      Gale.Email.Field required_fields,
                                      Gale.Folder.ListFlags flags,
                                      GLib.Cancellable? cancellable = null)
        throws GLib.Error {
        return yield object_call_async<Gee.List<Gale.Email>?>(
            "list_email_by_sparse_id_async",
            {ids, box_arg(required_fields), box_arg(flags), cancellable},
            null
        );
    }

    public override async Gale.Email
        fetch_email_async(Gale.EmailIdentifier email_id,
                          Gale.Email.Field required_fields,
                          Gale.Folder.ListFlags flags,
                          GLib.Cancellable? cancellable = null)
    throws GLib.Error {
        throw new Gale.EngineError.UNSUPPORTED("Mock method");
    }

    public override void set_used_as_custom(bool enabled)
        throws Gale.EngineError.UNSUPPORTED {
        throw new Gale.EngineError.UNSUPPORTED("Mock method");
    }

}
