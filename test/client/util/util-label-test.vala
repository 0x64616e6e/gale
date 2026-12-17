/*
 * Copyright 2026 Geary contributors
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later). See the COPYING file in this distribution.
 */

public class Util.Label.Test : TestCase {


    public Test() {
        base("Util.Label.Test");
        add_test("contrast", contrast);
        add_test("text_color", text_color);
        add_test("color_name", color_name);
    }

    public void contrast() throws GLib.Error {
        var black = parse_color("#000000");
        var white = parse_color("#ffffff");
        assert_true(Math.fabs(get_contrast(black, white) - 21) < 0.01);
        assert_true(Math.fabs(get_contrast(white, black) - 21) < 0.01);
        assert_true(Math.fabs(get_contrast(white, white) - 1) < 0.01);
    }

    public void text_color() throws GLib.Error {
        // Readable, so kept
        assert_text_color("#ffdeb5", "#7a4706", "#7a4706");
        // Hard to read on a light and on a dark background
        assert_text_color("#ffad46", "#ffffff", "#000000");
        assert_text_color("#662e37", "#000000", "#ffffff");
    }

    public void color_name() throws GLib.Error {
        assert_color_name("#ffffff", "White");
        assert_color_name("#000000", "Black");
        assert_color_name("#4986e7", "Blue");
        assert_color_name("#b6cff5", "Light Blue");
    }

    private void assert_text_color(string background,
                                   string text,
                                   string expected)
        throws GLib.Error {
        var color = get_text_color(new Geary.EmailLabel.Color(background, text));
        assert_equal(color.to_string(), parse_color(expected).to_string());
    }

    private void assert_color_name(string background, string expected)
        throws GLib.Error {
        assert_equal(
            get_color_name(new Geary.EmailLabel.Color(background, "#000000")),
            expected
        );
    }

}
