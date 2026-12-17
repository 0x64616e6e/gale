/* Copyright 2016 Software Freedom Conservancy Inc.
 *
 * This software is licensed under the GNU Lesser General Public License
 * (version 2.1 or later).  See the COPYING file in this distribution.
 */

namespace Geary.HTML {

// Regex to detect URLs.
// Originally from here: http://daringfireball.net/2010/07/improved_regex_for_matching_urls
public const string URL_REGEX = "(?i)\\b((?:[a-z][\\w-]+:(?:/{1,3}|[a-z0-9%])|www\\d{0,3}[.]|[a-z0-9.\\-]+[.][a-z]{2,4}/)(?:[^\\s()<>]+|\\(([^\\s()<>]+|(\\([^\\s()<>]+\\)))*\\))+(?:\\(([^\\s()<>]+|(\\([^\\s()<>]+\\)))*\\)|[^\\s`!()\\[\\]{};:'\".,<>?«»“”‘’]))";

private Regex WHITESPACE_REGEX;

private int init_count = 0;
private Gee.HashSet<string>? breaking_elements;
private Gee.HashSet<string>? spacing_elements;
private Gee.HashSet<string>? alt_text_elements;
private Gee.HashSet<string>? ignored_elements;

/**
 * Must be called before ''any'' call to the HTML namespace.
 *
 * This will be initialized by the Engine when it's opened; or call this
 * directly to use these functions earlier.
 */
public void init() {
    if (init_count++ != 0)
        return;

    init_element_sets();

    try {
        WHITESPACE_REGEX = new Regex("(\\R|\\t|[ ]+)");
    } catch (GLib.Error err) {
        assert(true);
    }
}

private void init_element_sets() {
    // Organized from <https://en.wikipedia.org/wiki/HTML_element>,
    // <https://html.spec.whatwg.org/multipage> and some custom
    // inference.

    // Block elements and some others that cause new lines to be
    // inserted when converting to text. Not all block elements are
    // included since some (e.g. lists) will have nested breaking
    // children.
    breaking_elements = new Gee.HashSet<string>(Ascii.stri_hash, Ascii.stri_equal);
    breaking_elements.add_all_array({
        "address",
        "blockquote",
        "br", // [1]
        "caption", // [2]
        "center",
        "div",
        "dt",
        "embed",
        "form",
        "h1", "h2", "h3", "h4", "h5", "h6",
        "hr",
        "iframe", // [1]
        "li",
        "map", // [1]
        "menu",
        "noscript", // [2]
        "object", // [1]
        "p",
        "pre",
        "tr",

        // [1]: Not block elements, but still break up the text
        // [2]: Some of these are oddities, but I figure they should break flow
    });

    // Elements that cause spaces to be inserted afterwards when
    // converting to text.
    spacing_elements = new Gee.HashSet<string>(Ascii.stri_hash, Ascii.stri_equal);
    spacing_elements.add_all_array({
        "dt",
        "dd",
        "img",
        "td",
        "th",
    });

    // Elements that may have alt text
    alt_text_elements = new Gee.HashSet<string>(Ascii.stri_hash, Ascii.stri_equal);
    alt_text_elements.add_all_array({
        "img",
    });

    // Elements that should not be included when converting to text
    ignored_elements = new Gee.HashSet<string>(Ascii.stri_hash, Ascii.stri_equal);
    ignored_elements.add_all_array({
        "base",
        "link",
        "meta",
        "head",
        "script",
        "style",
        "template",
    });
}

/** Converts plain text to HTML with reserved characters escaped. */
public inline string escape_markup(string? plain) {
    return (!String.is_empty(plain) && plain.validate())
        ? Markup.escape_text(plain) : "";
}

/** Converts plain text to HTML with whitespace (SP, CR, LF) preserved. */
public string preserve_whitespace(string? text) {
    string preserved = "";
    if (!String.is_empty(text)) {
        try {
            preserved = WHITESPACE_REGEX.replace_eval(
                text, -1, 0, 0, (info, result) => {
                    string match = info.fetch(0);
                    if (match[0] == ' ') {
                        result.append_c(' ');
                        for (int len = match.length - 1; len > 0; len--) {
                            result.append("&nbsp;");
                    }
                    } else if (match == "\t") {
                        result.append(" &nbsp;&nbsp;&nbsp;");
                    } else {
                        result.append("<br>");
                    }
                    return false;
                });
        } catch (Error err) {
            debug("Error preserving whitespace: %s", err.message);
        }
    }
    return preserved;
}

/**
 * Escape reserved HTML entities and preserves whitespace, if needed.
 *
 * Returns a string with reserved HTML entities escaped and
 * whitespace preserved if the given string does not have HTML
 * tags.
 */
public string smart_escape(string? text) {
    string escaped = text ?? "";
    if (text != null) {
        bool is_html = Regex.match_simple(
            "<[A-Z]+ ?(?: [^>]*)?\\/?>", text, RegexCompileFlags.CASELESS
        );
        if (!is_html) {
            escaped = escape_markup(escaped);
            escaped = preserve_whitespace(escaped);
        }
    }
    return escaped;
}

/**
 * Does a very approximate conversion from HTML to text.
 *
 * This does more than stripping tags -- it inserts line breaks where
 * appropriate, decodes entities, etc. Note the full string is parsed
 * by libxml's HTML parser to create a DOM-like tree representation,
 * which is then walked, so this function can be somewhat
 * computationally expensive.
 */
public string html_to_text(string html,
                           bool include_blockquotes = true,
                           string encoding = Geary.RFC822.UTF8_CHARSET) {
    Html.Doc *doc = Html.Doc.read_doc(html, "", encoding, Html.ParserOption.RECOVER |
        Html.ParserOption.NOERROR | Html.ParserOption.NOWARNING | Html.ParserOption.NOBLANKS |
        Html.ParserOption.NONET | Html.ParserOption.COMPACT);

    StringBuilder text = new StringBuilder();
    if (doc != null) {
        recurse_html_nodes_for_text(doc->get_root_element(), include_blockquotes, text);
        delete doc;
    }

    return text.str;
}

/**
 * Removes anything from HTML that can do more than format text.
 *
 * This is for HTML that will be used as a part of another document,
 * e.g. a signature in an email being written. It only keeps known
 * elements, attributes and styles, so there are no scripts, forms,
 * style sheets, or anything that refers to the rest of the document.
 * Images are kept, so loading remote ones needs to be prevented when
 * displaying it.
 */
public string sanitize(string html) {
    Html.Doc *doc = Html.Doc.read_doc(
        html, "", Geary.RFC822.UTF8_CHARSET,
        Html.ParserOption.RECOVER | Html.ParserOption.NOERROR |
        Html.ParserOption.NOWARNING | Html.ParserOption.NONET |
        Html.ParserOption.COMPACT
    );
    var sanitized = new StringBuilder();
    if (doc != null) {
        sanitize_nodes(doc->get_root_element(), sanitized);
        delete doc;
    }
    return sanitized.str;
}

private void sanitize_nodes(Xml.Node? node, StringBuilder html) {
    const string[] ALLOWED = {
        "a", "abbr", "address", "b", "big", "blockquote", "br", "caption",
        "center", "cite", "code", "col", "colgroup", "dd", "del", "div",
        "dl", "dt", "em", "font", "h1", "h2", "h3", "h4", "h5", "h6",
        "hr", "i", "img", "ins", "kbd", "li", "ol", "p", "pre", "q", "s",
        "samp", "small", "span", "strike", "strong", "sub", "sup",
        "table", "tbody", "td", "tfoot", "th", "thead", "tr", "tt", "u",
        "ul", "var"
    };
    const string[] VOID = { "br", "col", "hr", "img" };
    // The text in these isn't part of the content. That of any other
    // unknown elements is kept.
    const string[] DROPPED = {
        "applet", "audio", "base", "button", "canvas", "embed", "frame",
        "frameset", "head", "iframe", "input", "link", "math", "meta",
        "noembed", "noframes", "noscript", "object", "option", "param",
        "plaintext", "script", "select", "style", "svg", "template",
        "textarea", "title", "video", "xmp"
    };

    for (unowned Xml.Node? n = node; n != null; n = n.next) {
        if (n.type == Xml.ElementType.TEXT_NODE) {
            html.append(Markup.escape_text(n.content));
        } else if (n.type == Xml.ElementType.ELEMENT_NODE) {
            string name = n.name.down();
            if (name in DROPPED) {
                continue;
            }
            bool is_allowed = (name in ALLOWED);
            if (is_allowed) {
                html.append_printf("<%s", name);
                for (Xml.Attr *attr = n.properties; attr != null; attr = attr->next) {
                    string? value = sanitize_attribute(
                        name, attr->name.down(), n.get_prop(attr->name) ?? ""
                    );
                    if (value != null) {
                        html.append_printf(
                            " %s=\"%s\"",
                            attr->name.down(),
                            Markup.escape_text(value)
                        );
                    }
                }
                html.append_c('>');
            }
            if (!(name in VOID)) {
                sanitize_nodes(n.children, html);
                if (is_allowed) {
                    html.append_printf("</%s>", name);
                }
            }
        }
    }
}

/** Returns the value to use for an attribute, or null to remove it. */
private string? sanitize_attribute(string element, string name, string value) {
    const string[] ALLOWED = {
        "align", "alt", "bgcolor", "border", "cellpadding",
        "cellspacing", "color", "colspan", "dir", "face", "height",
        "lang", "rowspan", "size", "start", "title", "type", "valign",
        "width"
    };

    if (name in ALLOWED) {
        return value;
    }
    switch (name) {
    case "href":
        return (element == "a" && has_scheme(
                    value, { "http", "https", "mailto", "tel" }
                )) ? value.strip() : null;
    case "src":
        return (element == "img" && (
                    has_scheme(value, { "http", "https" }) ||
                    Regex.match_simple(
                        "^data:image/(gif|jpeg|png|webp);base64,[a-z0-9+/=\\s]*$",
                        value, CASELESS
                    ))) ? value.strip() : null;
    case "style":
        string style = sanitize_style(value);
        return style != "" ? style : null;
    default:
        return null;
    }
}

private bool has_scheme(string uri, string[] schemes) {
    // Parsers of URLs ignore some whitespace, even within the scheme
    string? scheme = Uri.parse_scheme(uri.strip());
    return scheme != null && scheme.down() in schemes;
}

private string sanitize_style(string style) {
    const string PROPERTY = (
        "^(color|background-color|direction|display|letter-spacing|" +
        "line-height|list-style-type|max-width|text-align|" +
        "text-decoration|text-decoration-(color|line|style)|text-indent|" +
        "text-transform|vertical-align|white-space|word-spacing|" +
        "height|width|font(-[a-z]+)*|(border|margin|padding)(-[a-z]+)*)$"
    );
    // No escapes, comments or functions except for colours, so it
    // can't load anything
    const string VALUE = (
        "^([\\w\\s#%.,'\"+-]|\\b(rgb|hsl)a?\\([\\d\\s.,%/deg]*\\))+$"
    );

    string[] declarations = {};
    foreach (string declaration in style.split(";")) {
        string[] parts = declaration.split(":", 2);
        if (parts.length == 2) {
            string name = parts[0].strip().down();
            string value = parts[1].strip();
            if (Regex.match_simple(PROPERTY, name) &&
                Regex.match_simple(VALUE, value, CASELESS)) {
                declarations += "%s: %s".printf(name, value);
            }
        }
    }
    return string.joinv("; ", declarations);
}

private void recurse_html_nodes_for_text(Xml.Node? node,
                                         bool include_blockquotes,
                                         StringBuilder text) {
    for (unowned Xml.Node? n = node; n != null; n = n.next) {
        if (n.type == Xml.ElementType.TEXT_NODE) {
            text.append(n.content);
        } else if (n.type == Xml.ElementType.ELEMENT_NODE) {
            string name = n.name;
            if (include_blockquotes || name != "blockquote") {
                if (name in alt_text_elements) {
                    string? alt_text = node.get_prop("alt");
                    if (alt_text != null) {
                        text.append(alt_text);
                    }
                }

                if (!(name in ignored_elements)) {
                    recurse_html_nodes_for_text(n.children, include_blockquotes, text);
                }

                if (name in spacing_elements) {
                    text.append(" ");
                }

                if (name in breaking_elements) {
                    text.append("\n");
                }
            }
        }
    }
}

}
