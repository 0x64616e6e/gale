/*
 * Copyright 2026 Gale contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

public class Util.Migrate.Test : TestCase {

    private GLib.File? tmp = null;


    public Test() {
        base("UtilMigrateTest");
        add_test("geary_config", geary_config_test);
        add_test("geary_config_not_empty", geary_config_not_empty);
        add_test("geary_config_skips_without_accounts",
                 geary_config_skips_without_accounts);
    }

    public override void set_up() throws GLib.Error {
        this.tmp = GLib.File.new_for_path(
            GLib.DirUtils.make_tmp("gale-util-migrate-test-XXXXXX")
        );
    }

    public override void tear_down() throws GLib.Error {
        Gale.Files.recursive_delete_async.begin(this.tmp, GLib.Priority.DEFAULT, null, this.async_completion);
        Gale.Files.recursive_delete_async.end(async_result());
        this.tmp = null;
    }

    public void geary_config_test() throws GLib.Error {
        GLib.File geary = this.tmp.get_child("geary-development");
        write(geary.get_child("account_1").get_child("geary.ini"), "[Account]\n");
        write(geary.get_child("google-oauth-client.json"), "{}");
        GLib.File gale = make_dir(this.tmp.get_child("gale-development"));

        geary_config(
            { this.tmp.get_child("missing"), geary }, gale
        );

        GLib.File account = gale.get_child("account_1");
        assert_true(account.get_child("gale.ini").query_exists());
        assert_false(account.get_child("geary.ini").query_exists());
        assert_true(gale.get_child("google-oauth-client.json").query_exists());
        // Geary's own config is left alone
        assert_true(
            geary.get_child("account_1").get_child("geary.ini").query_exists()
        );
    }

    public void geary_config_not_empty() throws GLib.Error {
        GLib.File geary = this.tmp.get_child("geary");
        write(geary.get_child("account_1").get_child("geary.ini"), "");
        GLib.File gale = this.tmp.get_child("gale");
        write(gale.get_child("account_2").get_child("gale.ini"), "");

        geary_config({ geary }, gale);

        assert_false(gale.get_child("account_1").query_exists());
    }

    public void geary_config_skips_without_accounts() throws GLib.Error {
        // A Geary dir holding only the OAuth client file, as the dev
        // profile's ~/.config/geary did, must not win over the one
        // with the accounts.
        GLib.File client_only = this.tmp.get_child("geary");
        write(client_only.get_child("google-oauth-client.json"), "{}");
        GLib.File geary = this.tmp.get_child("geary-development");
        write(geary.get_child("account_1").get_child("geary.ini"), "");
        GLib.File gale = make_dir(this.tmp.get_child("gale"));

        geary_config({ client_only, geary }, gale);

        assert_true(
            gale.get_child("account_1").get_child("gale.ini").query_exists()
        );
    }

    private GLib.File make_dir(GLib.File dir) throws GLib.Error {
        dir.make_directory_with_parents();
        return dir;
    }

    private void write(GLib.File file, string contents) throws GLib.Error {
        GLib.File parent = file.get_parent();
        if (!parent.query_exists()) {
            parent.make_directory_with_parents();
        }
        file.replace_contents(contents.data, null, false, NONE, null);
    }

}
