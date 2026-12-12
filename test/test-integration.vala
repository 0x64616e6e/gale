/*
 * Copyright 2019 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */


// 5s is too short for some SMTP servers
private const int TIMEOUT = 10;


public struct Integration.Configuration {

    Gale.Protocol type;
    Gale.ServiceProvider provider;
    Gale.ServiceInformation service;
    Gale.Endpoint target;
    Gale.Credentials credentials;

}


int main(string[] args) {
    /*
     * Initialise all the things.
     */

    // Ensure things like e.g. GLib's formatting routines uses a
    // UTF-8-based locale rather ASCII
    GLib.Intl.setlocale(LocaleCategory.ALL, "C.UTF-8");

    Test.init(ref args);

    Gale.RFC822.init();
    Gale.HTML.init();
    Gale.Logging.init();
    Gale.Logging.log_to(stderr);
    GLib.Log.set_writer_func(Gale.Logging.default_log_writer);

    Integration.Configuration config = load_config(args);

    /*
     * Hook up all tests into appropriate suites
     */

    TestSuite integration = new TestSuite("integration");

    switch (config.type) {
    case IMAP:
        integration.add_suite(new Integration.Imap.ClientSession(config).steal_suite());
        break;

    case SMTP:
        integration.add_suite(new Integration.Smtp.ClientSession(config).steal_suite());
        break;
    }

    /*
     * Run the tests
     */
    unowned TestSuite root = TestSuite.get_root();
    root.add_suite((owned) integration);

    MainLoop loop = new MainLoop();

    int ret = -1;
    Idle.add(() => {
            ret = Test.run();
            loop.quit();
            return false;
        });

    loop.run();
    return ret;
}

private Integration.Configuration load_config(string[] args) {
    int i = 1;
    try {
        Gale.Protocol type = Gale.Protocol.for_value(args[i++]);
        Gale.ServiceProvider provider = Gale.ServiceProvider.for_value(
            args[i++]
        );
        Gale.ServiceInformation service = new Gale.ServiceInformation(
            type, provider
        );

        if (provider == OTHER) {
            service.host = args[i++];
            service.port = service.get_default_port();
        }

        Gale.Credentials credentials = new Gale.Credentials(
            PASSWORD, args[i++], args[i++]
        );

        provider.set_service_defaults(service);

        Gale.Endpoint target = new Gale.Endpoint(
            new NetworkAddress(service.host, service.port),
            service.transport_security,
            TIMEOUT
        );

        return { type, provider, service, target, credentials };
    } catch (GLib.Error err) {
        error(
            "Error loading config: %s",
            (new Gale.ErrorContext(err)).format_full_error()
        );
    }

}
