/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * org.gnome.Shell.Extensions.Clipboard for Gala, compatible with the API of the
 * Vicinae GNOME Shell extension, which Vicinae's GNOME clipboard server talks to.
 */

[DBus (name = "org.gnome.Shell.Extensions.Clipboard")]
public class Gala.Plugins.Vicinae.ClipboardService : Object {
    private const string TEXT_MIME = "text/plain;charset=utf-8";
    private const string URI_LIST_MIME = "text/uri-list";
    /* Offered next to the text by KeePassXC and other password managers. */
    private const string PASSWORD_HINT_MIME = "x-kde-passwordManagerHint";
    private const size_t MAX_CLIPBOARD_SIZE = 10 * 1024 * 1024;

    private const string[] IMAGE_MIMES = { "image/png", "image/jpeg", "image/gif", "image/webp" };
    private const string[] TEXT_MIMES = { TEXT_MIME, "text/plain", "UTF8_STRING", "STRING", "TEXT" };

    [DBus (visible = false)]
    public unowned Meta.Display display { get; construct; }

    private unowned Meta.Selection selection;
    private bool listening = true;
    /* True while content Vicinae asked to conceal is being set, so its copy is never reported. */
    private bool setting_concealed = false;
    private Cancellable? pending_read = null;

    private string current_text = "";
    private uint last_digest = 0;

    [DBus (name = "ClipboardChanged")]
    public signal void clipboard_changed (uint8[] content, string mime_type, string source_app);

    public ClipboardService (Meta.Display display) {
        Object (display: display);
    }

    construct {
        selection = display.get_selection ();
        selection.owner_changed.connect (on_owner_changed);
    }

    private void on_owner_changed (uint selection_type, Meta.SelectionSource? source) {
        if (selection_type != Meta.SelectionType.SELECTION_CLIPBOARD || setting_concealed || !listening) {
            return;
        }

        if (pending_read != null) {
            pending_read.cancel ();
        }

        pending_read = new Cancellable ();
        capture.begin (pending_read);
    }

    private static string? first_match (List<string> offered, string[] wanted) {
        foreach (var mime in wanted) {
            foreach (unowned var offer in offered) {
                if (offer == mime) {
                    return mime;
                }
            }
        }

        return null;
    }

    private async void capture (Cancellable cancellable) {
        var mimetypes = selection.get_mimetypes (Meta.SelectionType.SELECTION_CLIPBOARD);
        if (mimetypes.length () == 0) {
            return;
        }

        foreach (unowned var mime in mimetypes) {
            // a secret marked by a password manager never reaches the bus or the history
            if (mime == PASSWORD_HINT_MIME) {
                return;
            }
        }

        string? read_mime = first_match (mimetypes, IMAGE_MIMES);
        if (read_mime == null) {
            read_mime = first_match (mimetypes, { URI_LIST_MIME });
        }
        if (read_mime == null) {
            read_mime = first_match (mimetypes, TEXT_MIMES);
        }
        if (read_mime == null) {
            return;
        }

        var source_app = get_source_app ();

        Bytes bytes;
        try {
            var stream = new MemoryOutputStream.resizable ();
            yield selection.transfer_async (Meta.SelectionType.SELECTION_CLIPBOARD, read_mime, -1, stream, cancellable);
            stream.close ();
            bytes = stream.steal_as_bytes ();
        } catch (Error e) {
            if (!(e is IOError.CANCELLED)) {
                warning ("Vicinae: failed to read clipboard as %s: %s", read_mime, e.message);
            }
            return;
        }

        if (cancellable.is_cancelled () || bytes.get_size () == 0 || bytes.get_size () > MAX_CLIPBOARD_SIZE) {
            return;
        }

        var digest = bytes.hash () ^ str_hash (read_mime);
        if (digest == last_digest) {
            return;
        }
        last_digest = digest;

        string report_mime;
        if (read_mime.has_prefix ("image/")) {
            report_mime = read_mime;
        } else if (read_mime == URI_LIST_MIME) {
            report_mime = URI_LIST_MIME;
            current_text = ((string) bytes.get_data ()).make_valid ((ssize_t) bytes.get_size ()).strip ();
            bytes = new Bytes (current_text.data);
        } else {
            current_text = ((string) bytes.get_data ()).make_valid ((ssize_t) bytes.get_size ());
            bytes = new Bytes (current_text.data);
            report_mime = looks_like_html (current_text) ? "text/html" : "text/plain";
        }

        clipboard_changed (bytes.get_data (), report_mime, source_app);
    }

    private static bool looks_like_html (string text) {
        return "<" in text && ">" in text && ("<html" in text || "<div" in text || "<p" in text);
    }

    private string get_source_app () {
        unowned var window = display.focus_window;
        if (window == null) {
            return "gala";
        }

        return window.get_wm_class () ?? window.get_title () ?? "unknown";
    }

    private void set_selection (string mime_type, Bytes content, bool concealed) throws DBusError {
        setting_concealed = concealed;
        try {
            selection.set_owner (Meta.SelectionType.SELECTION_CLIPBOARD, new Meta.SelectionSourceMemory (mime_type, content));
            selection.set_owner (Meta.SelectionType.SELECTION_PRIMARY, new Meta.SelectionSourceMemory (mime_type, content));
        } catch (Error e) {
            throw new DBusError.FAILED ("Could not set clipboard content: %s", e.message);
        } finally {
            setting_concealed = false;
        }

        if (concealed) {
            // a later copy of the same content must be reported again
            last_digest = 0;
        }
    }

    public void listen_to_clipboard_changes () throws DBusError, IOError {
        listening = true;
    }

    public void stop_listening () throws DBusError, IOError {
        listening = false;
    }

    public string[] get_clipboard_mime_types () throws DBusError, IOError {
        return { "text/plain", "text/uri-list", "text/html", "image/png", "image/jpeg", "image/gif", "image/webp" };
    }

    public void trigger_clipboard_change (string content, string source) throws DBusError, IOError {
        clipboard_changed (content.data, "text/plain", source);
    }

    public string get_current_content () throws DBusError, IOError {
        return current_text;
    }

    public void set_content (string content) throws DBusError, IOError {
        set_selection (TEXT_MIME, new Bytes (content.data), false);
    }

    public void set_content_binary (uint8[] content, string mime_type) throws DBusError, IOError {
        set_selection (mime_type, new Bytes (content), false);
    }

    public void set_concealed_content (string content) throws DBusError, IOError {
        set_selection (TEXT_MIME, new Bytes (content.data), true);
    }

    public void set_concealed_content_binary (uint8[] content, string mime_type) throws DBusError, IOError {
        set_selection (mime_type, new Bytes (content), true);
    }
}
