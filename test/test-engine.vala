/*
 * Copyright 2016-2018 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

int main(string[] args) {
    /*
     * Initialise all the things.
     */

    GLib.Intl.setlocale(LocaleCategory.ALL, "C.UTF-8");

    Test.init(ref args);

    Gale.RFC822.init();
    Gale.HTML.init();
    Gale.Logging.init();
    if (GLib.Test.verbose()) {
        GLib.Log.set_writer_func(Gale.Logging.default_log_writer);
        Gale.Logging.log_to(GLib.stdout);
    }

    /*
     * Hook up all tests into appropriate suites
     */

    TestSuite engine = new TestSuite("engine");

    engine.add_suite(new Gale.AccountInformationTest().steal_suite());
    engine.add_suite(new Gale.AttachmentTest().steal_suite());
    engine.add_suite(new Gale.ContactHarvesterImplTest().steal_suite());
    engine.add_suite(new Gale.EngineTest().steal_suite());
    engine.add_suite(new Gale.FolderPathTest().steal_suite());
    engine.add_suite(new Gale.IdleManagerTest().steal_suite());
    engine.add_suite(new Gale.Logging.SourceTest().steal_suite());
    engine.add_suite(new Gale.TimeoutManagerTest().steal_suite());
    engine.add_suite(new Gale.TlsNegotiationMethodTest().steal_suite());
    engine.add_suite(new Gale.App.ConversationTest().steal_suite());
    engine.add_suite(new Gale.App.ConversationSetTest().steal_suite());
    // Depends on ConversationTest and ConversationSetTest passing
    engine.add_suite(new Gale.App.ConversationMonitorTest().steal_suite());
    engine.add_suite(new Gale.Ascii.Test().steal_suite());
    engine.add_suite(new Gale.ConfigFileTest().steal_suite());
    engine.add_suite(new Gale.Db.DatabaseTest().steal_suite());
    engine.add_suite(new Gale.Db.VersionedDatabaseTest().steal_suite());
    engine.add_suite(new Gale.HTML.UtilTest().steal_suite());
    engine.add_suite(new Gale.GmailApi.UtilTest().steal_suite());
    engine.add_suite(new Gale.GmailApi.OAuthTest().steal_suite());
    engine.add_suite(new Gale.GmailApi.AccountTest().steal_suite());

    // Other IMAP tests rely on these working, so test them first
    engine.add_suite(new Gale.Imap.DataFormatTest().steal_suite());

    engine.add_suite(new Gale.Imap.CreateCommandTest().steal_suite());
    engine.add_suite(new Gale.Imap.FetchCommandTest().steal_suite());
    engine.add_suite(new Gale.Imap.FetchDataDecoderTest().steal_suite());
    engine.add_suite(new Gale.Imap.ListParameterTest().steal_suite());
    engine.add_suite(new Gale.Imap.MailboxSpecifierTest().steal_suite());
    engine.add_suite(new Gale.Imap.NamespaceResponseTest().steal_suite());

    // Depends on IMAP commands working
    engine.add_suite(new Gale.Imap.DeserializerTest().steal_suite());
    engine.add_suite(new Gale.Imap.ClientConnectionTest().steal_suite());
    engine.add_suite(new Gale.Imap.ClientSessionTest().steal_suite());

    engine.add_suite(new Gale.ImapDB.AccountTest().steal_suite());
    engine.add_suite(new Gale.ImapDB.AttachmentTest().steal_suite());
    engine.add_suite(new Gale.ImapDB.AttachmentIoTest().steal_suite());
    engine.add_suite(new Gale.ImapDB.DatabaseTest().steal_suite());
    engine.add_suite(new Gale.ImapDB.EmailIdentifierTest().steal_suite());
    engine.add_suite(new Gale.ImapDB.FolderTest().steal_suite());

    // Depends on ImapDB working
    engine.add_suite(new Gale.FtsSearchQueryTest().steal_suite());

    engine.add_suite(new Gale.ImapEngine.AccountProcessorTest().steal_suite());
    engine.add_suite(new Gale.ImapEngine.GenericAccountTest().steal_suite());

    // Depends on ImapDb.Database working correctly
    engine.add_suite(new Gale.ContactStoreImplTest().steal_suite());

    engine.add_suite(new Gale.Inet.Test().steal_suite());
    engine.add_suite(new Gale.Mime.ContentTypeTest().steal_suite());
    engine.add_suite(new Gale.Outbox.EmailIdentifierTest().steal_suite());
    engine.add_suite(new Gale.RFC822.ListUnsubscribeTest().steal_suite());
    engine.add_suite(new Gale.RFC822.MailboxAddressTest().steal_suite());
    engine.add_suite(new Gale.RFC822.MailboxAddressesTest().steal_suite());
    engine.add_suite(new Gale.RFC822.MessageDataTest().steal_suite());
    engine.add_suite(new Gale.RFC822.PartTest().steal_suite());
    engine.add_suite(new Gale.RFC822.Utils.Test().steal_suite());
    // Message requires all of the rest of the package working, so put
    // last
    engine.add_suite(new Gale.RFC822.MessageTest().steal_suite());
    engine.add_suite(new Gale.String.Test().steal_suite());
    engine.add_suite(new Gale.EmailTest().steal_suite());
    engine.add_suite(new Gale.ComposedEmailTest().steal_suite());

    /*
     * Run the tests
     */
    unowned TestSuite root = TestSuite.get_root();
    root.add_suite((owned) engine);

    MainLoop loop = new MainLoop ();

    int ret = -1;
    Idle.add(() => {
            ret = Test.run();
            loop.quit();
            return false;
        });

    loop.run();
    return ret;
}
