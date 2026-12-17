/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

class Accounts.AutoConfigTest : TestCase {


    private const string CONFIG = """<?xml version="1.0"?>
<clientConfig version="1.1">
  <emailProvider id="%s">
    <domain>example.com</domain>
    <incomingServer type="pop3">
      <hostname>pop.example.com</hostname>
      <port>995</port>
      <socketType>SSL</socketType>
    </incomingServer>
    <incomingServer type="imap">
      <hostname> imap.example.com </hostname>
      <port>1993</port>
      <socketType>SSL</socketType>
    </incomingServer>
    <outgoingServer type="smtp">
      <hostname>smtp.example.com</hostname>
      <socketType>STARTTLS</socketType>
    </outgoingServer>
  </emailProvider>
</clientConfig>""";


    private AutoConfig? test_article = null;


    public AutoConfigTest() {
        base("Accounts.AutoConfigTest");
        add_test("parse", parse);
        add_test("provider", provider);
        add_test("invalid", invalid);
        add_test("is_gmail_address", is_gmail_address);
    }

    public override void set_up() {
        this.test_article = new AutoConfig(new GLib.Cancellable());
    }

    public override void tear_down() {
        this.test_article = null;
    }

    public void parse() throws GLib.Error {
        AutoConfigValues values = this.test_article.get_config_for_xml(
            CONFIG.printf("example.com")
        );

        var imap = new Geary.ServiceInformation(Geary.Protocol.IMAP, OTHER);
        values.apply_to(imap);
        assert_equal(imap.host, "imap.example.com");
        assert_equal<uint?>(imap.port, 1993);
        assert_true(imap.transport_security == TRANSPORT);

        // Has no port, so the default should be used
        var smtp = new Geary.ServiceInformation(Geary.Protocol.SMTP, OTHER);
        values.apply_to(smtp);
        assert_equal(smtp.host, "smtp.example.com");
        assert_equal<uint?>(smtp.port, 587);
        assert_true(smtp.transport_security == START_TLS);
    }

    public void provider() throws GLib.Error {
        assert_true(get_provider("example.com") == OTHER);
        assert_true(get_provider("googlemail.com") == GMAIL);
        assert_true(get_provider("hotmail.com") == OUTLOOK);
    }

    public void invalid() throws GLib.Error {
        // Many web servers have a page for everything
        string[] documents = {
            "nope",
            "<html><body><p>Welcome!</body></html>",
            "<html><body><p>Welcome!</p></body></html>",
            "<clientConfig/>",
            "<clientConfig><emailProvider/></clientConfig>"
        };
        foreach (string document in documents) {
            try {
                this.test_article.get_config_for_xml(document);
                assert_not_reached();
            } catch (AutoConfigError err) {
                // all good
            }
        }
    }

    public void is_gmail_address() throws GLib.Error {
        assert_true(EditorAddPane.is_gmail_address("test@gmail.com"));
        assert_true(EditorAddPane.is_gmail_address("test@GoogleMail.com"));
        assert_false(EditorAddPane.is_gmail_address("test@example.com"));
        assert_false(EditorAddPane.is_gmail_address("gmail.com@example.com"));
        assert_false(EditorAddPane.is_gmail_address("test@notgmail.com"));
    }

    private Geary.ServiceProvider get_provider(string id) throws GLib.Error {
        return this.test_article.get_config_for_xml(
            CONFIG.printf(id)
        ).provider;
    }

}
