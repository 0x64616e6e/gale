/*
 * Copyright © 2016 Software Freedom Conservancy Inc.
 * Copyright © 2020 Michael Gratton <mike@vee.net>
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
n */

namespace Util.Migrate {
    private const string GROUP = "AccountInformation";
    private const string PRIMARY_EMAIL_KEY = "primary_email";
    private const string SETTINGS_FILENAME = Accounts.Manager.SETTINGS_FILENAME;
    private const string MIGRATED_FILENAME = ".config_migrated";
    private const string GEARY_SETTINGS_FILENAME = "geary.ini";

    /**
     * Migrates gale.ini to the XDG configuration directory with the account's email address
     *
     * This function iterates through all the account directories in $XDG_DATA_HOME and copies over
     * gale.ini to ~/.config/gale/<account>/gale.ini. Note that it leaves the
     * original file untouched.
     * It also appends a "primary_email" key to the new configuration file to reliaby keep
     * track of the user's email address.
     */
    public static void xdg_config_dir(GLib.File user_config_dir,
                                      GLib.File user_data_dir)
        throws GLib.Error {
        File new_config_dir;
        File old_data_dir;
        File new_config_file;
        File old_config_file;

        // Return if Gale has never been run (~/.local/share/gale does not exist).
        if (!user_data_dir.query_exists())
            return;

        FileEnumerator enumerator;
        enumerator = user_data_dir.enumerate_children ("standard::*",
            FileQueryInfoFlags.NOFOLLOW_SYMLINKS, null);

        FileInfo? info;
        string email;
        File is_migrated;
        while ((info = enumerator.next_file(null)) != null) {
            if (info.get_file_type() != FileType.DIRECTORY)
                continue;

            email = info.get_name();

            // Skip the directory if its name is not a valid email address.
            if (!Gale.RFC822.MailboxAddress.is_valid_address(email))
                continue;

            old_data_dir = user_data_dir.get_child(email);
            new_config_dir = user_config_dir.get_child(email);

            // Skip the directory if ~/.local/share/gale/<account>/gale.ini does not exist.
            old_config_file = old_data_dir.get_child(SETTINGS_FILENAME);
            if (!old_config_file.query_exists())
                continue;

            // Skip the directory if ~/.local/share/gale/<account>/.config_migrated exists.
            is_migrated = old_data_dir.get_child(MIGRATED_FILENAME);
            if (is_migrated.query_exists())
                continue;

            if (!new_config_dir.query_exists()) {
                try {
                    new_config_dir.make_directory_with_parents();
                } catch (Error e) {
                    debug("Cannot make directory, %s", e.message);
                    continue;
                }
            }

            new_config_file = new_config_dir.get_child(SETTINGS_FILENAME);
            if (new_config_file.query_exists())
                continue;

            try {
                old_config_file.copy(new_config_file, FileCopyFlags.NONE);
            } catch (Error err) {
                debug("Error copying over to %s", new_config_dir.get_path());
                continue;
            }
            KeyFile key_file = new KeyFile();
            try {
                key_file.load_from_file(new_config_file.get_path(), KeyFileFlags.NONE);
            } catch (Error err) {
                debug("Error opening %s", new_config_file.get_path());
                continue;
            }

            // Write the primary email key in the new config file.
            key_file.set_value(GROUP, PRIMARY_EMAIL_KEY, email);
            string data = key_file.to_data();
            try {
                new_config_file.replace_contents(data.data, null, false, FileCreateFlags.NONE,
                null);
            } catch (Error e) {
                debug("Error writing email %s to config file", email);
                continue;
            }
            is_migrated.create(FileCreateFlags.PRIVATE);
        }
    }

    /**
     * Migrates account configuration from Geary, which Gale was forked from.
     *
     * If and only if the current config directory is empty, copies
     * the first of the given Geary config directories that contains
     * any accounts to it, and renames each account's `geary.ini` to
     * Gale's settings file name. The Geary directory is left
     * untouched, so Geary keeps working if it is still installed.
     * Mail is not copied: it is downloaded again from the server.
     */
    public static void geary_config(GLib.File[] geary_dirs,
                                    GLib.File config_dir)
        throws GLib.Error {
        if (!is_directory_empty(config_dir)) {
            return;
        }
        foreach (GLib.File source in geary_dirs) {
            if (source.equal(config_dir) || !has_geary_accounts(source)) {
                continue;
            }
            debug(
                "Migrating Geary config from %s to %s",
                source.get_path(),
                config_dir.get_path()
            );
            recursive_copy(source, config_dir);

            GLib.FileEnumerator children = config_dir.enumerate_children(
                GLib.FileAttribute.STANDARD_NAME + "," +
                GLib.FileAttribute.STANDARD_TYPE,
                NOFOLLOW_SYMLINKS
            );
            GLib.FileInfo? child = null;
            while ((child = children.next_file()) != null) {
                if (child.get_file_type() != DIRECTORY) {
                    continue;
                }
                GLib.File account = config_dir.get_child(child.get_name());
                GLib.File old_file = account.get_child(GEARY_SETTINGS_FILENAME);
                GLib.File new_file = account.get_child(SETTINGS_FILENAME);
                if (old_file.query_exists() && !new_file.query_exists()) {
                    old_file.move(new_file, NONE);
                }
            }
            children.close();
            break;
        }
    }

    private bool has_geary_accounts(GLib.File dir) {
        bool found = false;
        try {
            GLib.FileEnumerator children = dir.enumerate_children(
                GLib.FileAttribute.STANDARD_NAME + "," +
                GLib.FileAttribute.STANDARD_TYPE,
                NOFOLLOW_SYMLINKS
            );
            GLib.FileInfo? child = null;
            while (!found && (child = children.next_file()) != null) {
                found = (
                    child.get_file_type() == DIRECTORY &&
                    dir.get_child(child.get_name()).get_child(
                        GEARY_SETTINGS_FILENAME
                    ).query_exists()
                );
            }
            children.close();
        } catch (GLib.IOError.NOT_FOUND err) {
            // fine
        } catch (GLib.Error err) {
            debug(
                "Error looking for Geary accounts in %s: %s",
                dir.get_path(),
                err.message
            );
        }
        return found;
    }

    /**
     * Migrates configuration from release build locations.
     *
     * This will migrate configuration from release build locations to
     * the current config directory, if and only if the current config
     * directory is empty. For example, from the standard
     * distro-package config location to the current Flatpak location,
     * or from either to a development config location.
     */
    public static void release_config(GLib.File[] search_path,
                                      GLib.File config_dir)
        throws GLib.Error {
        if (is_directory_empty(config_dir)) {
            GLib.File? most_recent = null;
            GLib.DateTime most_recent_modified = null;
            foreach (var source in search_path) {
                if (!source.equal(config_dir)) {
                    GLib.DateTime? src_modified = null;
                    try {
                        GLib.FileInfo? src_info = source.query_info(
                            GLib.FileAttribute.TIME_MODIFIED, 0
                        );
                        if (src_info != null) {
                            src_modified =
                                src_info.get_modification_date_time();
                        }
                    } catch (GLib.IOError.NOT_FOUND err) {
                        // fine
                    } catch (GLib.Error err) {
                        debug(
                            "Error querying release config dir %s: %s",
                            source.get_path(),
                            err.message
                        );
                    }
                    if (most_recent_modified == null ||
                        (src_modified != null &&
                         most_recent_modified.compare(src_modified) < 0)) {
                        most_recent = source;
                        most_recent_modified = src_modified;
                    }
                }
            }

            if (most_recent != null) {
                try {
                    debug(
                        "Migrating release config from %s to %s",
                        most_recent.get_path(),
                        config_dir.get_path()
                    );
                    recursive_copy(most_recent, config_dir);
                } catch (GLib.Error err) {
                    debug("Error migrating release config: %s", err.message);
                }
            }
        }
    }

    private bool is_directory_empty(GLib.File dir) {
        bool is_empty = true;
        GLib.FileEnumerator? existing = null;
        try {
            existing = dir.enumerate_children(
                GLib.FileAttribute.STANDARD_TYPE, 0
            );
        } catch (GLib.IOError.NOT_FOUND err) {
            // fine
        } catch (GLib.Error err) {
            debug(
                "Error enumerating directory %s: %s",
                dir.get_path(),
                err.message
            );
        }

        if (existing != null) {
            try {
                is_empty = existing.next_file() == null;
            } catch (GLib.Error err) {
                debug(
                    "Error getting next child in directory %s: %s",
                    dir.get_path(),
                    err.message
                );
            }

            try {
                existing.close();
            } catch (GLib.Error err) {
                debug(
                    "Error closing directory enumeration %s: %s",
                    dir.get_path(),
                    err.message
                );
            }
        }

        return is_empty;
    }

    private static void recursive_copy(GLib.File src,
                                       GLib.File dest,
                                       GLib.Cancellable? cancellable = null
    ) throws GLib.Error {
        switch (src.query_file_type(NONE, cancellable)) {
        case DIRECTORY:
            try {
                dest.make_directory(cancellable);
            } catch (GLib.IOError.EXISTS err) {
                // fine
            }
            try {
                src.copy_attributes(dest, NONE, cancellable);
            } catch (GLib.IOError.NOT_SUPPORTED err) {
                // Some attributes can't be set on some file systems,
                // and the directory is usable without them
                debug(
                    "Could not copy attributes of %s: %s",
                    src.get_path(),
                    err.message
                );
            }

            GLib.FileEnumerator children = src.enumerate_children(
                GLib.FileAttribute.STANDARD_NAME,
                NONE,
                cancellable
            );
            GLib.FileInfo? child = children.next_file(cancellable);
            while (child != null) {
                recursive_copy(
                    src.get_child(child.get_name()),
                    dest.get_child(child.get_name())
                );
                child = children.next_file(cancellable);
            }
            break;

        case REGULAR:
            src.copy(dest, NONE, cancellable);
            break;

        default:
            // no-op
            break;
        }
    }

    public const string OLD_APP_ID = "org.yorba.geary";
    /** GSettings schema of Geary, which Gale was forked from. */
    public const string GEARY_APP_ID = "org.gnome.Geary";
    private const string MIGRATED_CONFIG_KEY = "migrated-config";

    /**
     * Copies settings from the first of the given schemas installed.
     *
     * This happens only once, the first time the application runs.
     */
    public static void old_app_config(Settings newSettings,
                                      string[] old_app_ids = {
                                          GEARY_APP_ID, OLD_APP_ID
                                      }) {
        if (newSettings.get_boolean(MIGRATED_CONFIG_KEY))
            return;

        SettingsSchemaSource? defaultSource = SettingsSchemaSource.get_default();
        SettingsSchemaSource? schemaSource = defaultSource;
        if (Config.GSETTINGS_DIR != null) {
            try {
                schemaSource = new SettingsSchemaSource.from_directory(
                    Config.GSETTINGS_DIR, defaultSource, false
                );
            } catch (Error e) {
                // If it didn't work, do nothing (i.e. use the default GSettings dir)
            }
        }
        SettingsSchema? oldSettingsSchema = null;
        if (schemaSource != null) {
            foreach (string old_app_id in old_app_ids) {
                oldSettingsSchema = schemaSource.lookup(old_app_id, true);
                if (oldSettingsSchema != null) {
                    break;
                }
            }
        }

        if (oldSettingsSchema != null) {
            Settings oldSettings = new Settings.full(oldSettingsSchema, null, null);
            foreach (string key in newSettings.settings_schema.list_keys()) {
                if (oldSettingsSchema.has_key(key)) {
                    newSettings.set_value(key, oldSettings.get_value(key));
                }
            }
        }

        newSettings.set_boolean(MIGRATED_CONFIG_KEY, true);
    }


}
