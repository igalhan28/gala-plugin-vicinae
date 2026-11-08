/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * org.gnome.Shell.Extensions.Windows for Gala, compatible with the API of the
 * Vicinae GNOME Shell extension (https://github.com/dagimg-dot/vicinae-gnome-extension),
 * which Vicinae's GNOME window manager backend talks to.
 */

[DBus (name = "org.gnome.Shell.Extensions.Windows")]
public class Gala.Plugins.Vicinae.WindowsService : Object {
    [DBus (visible = false)]
    public unowned Meta.Display display { get; construct; }

    /* Last window that had focus and is not the launcher: Vicinae pastes into it. */
    private uint64 previous_focus_id = 0;
    private uint focus_idle_id = 0;
    private HashTable<uint64?, string> window_states = new HashTable<uint64?, string> (int64_hash, int64_equal);

    [DBus (name = "openwindow")]
    public signal void openwindow (string window_address, string workspace_name, string wm_class, string title);
    [DBus (name = "closewindow")]
    public signal void closewindow (string window_address);
    [DBus (name = "closerequested")]
    public signal void closerequested (string window_address);
    [DBus (name = "focuswindow")]
    public signal void focuswindow (string window_address);
    [DBus (name = "movewindow")]
    public signal void movewindow (string window_address, int x, int y, uint width, uint height);
    [DBus (name = "statewindow")]
    public signal void statewindow (string window_address, string state);
    [DBus (name = "workspacechanged")]
    public signal void workspacechanged (string workspace_id);
    [DBus (name = "monitorlayoutchanged")]
    public signal void monitorlayoutchanged ();

    public WindowsService (Meta.Display display) {
        Object (display: display);
    }

    construct {
        display.window_created.connect (on_window_created);
        display.notify["focus-window"].connect (on_focus_changed);
        display.get_workspace_manager ().active_workspace_changed.connect (() => {
            workspacechanged (display.get_workspace_manager ().get_active_workspace ().index ().to_string ());
        });
        display.get_context ().get_backend ().get_monitor_manager ().monitors_changed.connect (() => monitorlayoutchanged ());

        foreach (unowned var window in display.list_all_windows ()) {
            track_window (window);
        }
    }

    private void on_window_created (Meta.Window window) {
        track_window (window);
        // Wayland clients set their app id and title after the window exists: announce it once shown
        window.shown.connect (announce_window);
    }

    private void announce_window (Meta.Window window) {
        window.shown.disconnect (announce_window);

        if (!is_listed (window)) {
            return;
        }

        var workspace = window.get_workspace ();
        openwindow (
            window.get_id ().to_string (),
            (workspace != null ? workspace.index () : -1).to_string (),
            window.get_wm_class () ?? "",
            window.get_title () ?? ""
        );
    }

    private void track_window (Meta.Window window) {
        var id = window.get_id ();

        window.size_changed.connect (on_geometry_changed);
        window.position_changed.connect (on_geometry_changed);
        window.notify["minimized"].connect (on_state_changed);
        window.notify["fullscreen"].connect (on_state_changed);
        window.notify["maximized-horizontally"].connect (on_state_changed);
        window.notify["maximized-vertically"].connect (on_state_changed);
        window.unmanaged.connect (() => {
            window_states.remove (id);
            if (previous_focus_id == id) {
                previous_focus_id = 0;
            }
            closewindow (id.to_string ());
        });
    }

    private void on_geometry_changed (Meta.Window window) {
        if (!is_listed (window)) {
            return;
        }

        var rect = window.get_frame_rect ();
        movewindow (window.get_id ().to_string (), rect.x, rect.y, rect.width, rect.height);
    }

    private void on_state_changed (Object obj, ParamSpec pspec) {
        var window = (Meta.Window) obj;
        var state = get_window_state (window);
        var id = window.get_id ();

        if (window_states[id] == state) {
            return;
        }

        window_states[id] = state;
        statewindow (id.to_string (), state);
    }

    private void on_focus_changed () {
        if (focus_idle_id != 0) {
            Source.remove (focus_idle_id);
        }

        focus_idle_id = Idle.add (() => {
            focus_idle_id = 0;

            unowned var focus_window = display.focus_window;
            if (focus_window != null) {
                // only app windows: panels, the dock and the launcher are not paste targets
                if (is_listed (focus_window)) {
                    previous_focus_id = focus_window.get_id ();
                }

                focuswindow (focus_window.get_id ().to_string ());
            }

            return Source.REMOVE;
        });
    }

    /* Windows a user would switch to: no shell surfaces, popups or the launcher itself. */
    private static bool is_listed (Meta.Window window) {
        if (window.is_override_redirect () || window.is_skip_taskbar () || Utils.is_launcher_window (window)) {
            return false;
        }

        switch (window.window_type) {
            case Meta.WindowType.NORMAL:
            case Meta.WindowType.DIALOG:
            case Meta.WindowType.MODAL_DIALOG:
            case Meta.WindowType.UTILITY:
                return true;
            default:
                return false;
        }
    }

    private static string get_window_state (Meta.Window window) {
        if (window.is_fullscreen ()) {
            return "fullscreen";
        }

        if (window.minimized) {
            return "minimized";
        }

        if (window.is_maximized ()) {
            return "maximized";
        }

        return "normal";
    }

    private Meta.Window? find_window (uint64 id) {
        if (id == 0) {
            return null;
        }

        foreach (unowned var window in display.list_all_windows ()) {
            if (window.get_id () == id) {
                return window;
            }
        }

        return null;
    }

    private Meta.Window get_window (uint winid) throws DBusError {
        var window = find_window (winid);
        if (window == null) {
            throw new DBusError.INVALID_ARGS ("Window not found");
        }

        return window;
    }

    private Json.Node window_to_json (Meta.Window window) {
        var frame = window.get_frame_rect ();
        var workspace = window.get_workspace ();
        var active_workspace = display.get_workspace_manager ().get_active_workspace ();

        var builder = new Json.Builder ();
        builder.begin_object ();
        builder.set_member_name ("id").add_int_value ((int64) window.get_id ());
        builder.set_member_name ("title").add_string_value (window.get_title () ?? "");
        builder.set_member_name ("wm_class").add_string_value (window.get_wm_class () ?? "");
        builder.set_member_name ("wm_class_instance").add_string_value (window.get_wm_class_instance () ?? "");
        builder.set_member_name ("pid").add_int_value (window.get_pid ());
        builder.set_member_name ("maximized").add_boolean_value (window.is_maximized ());
        builder.set_member_name ("frame_type").add_int_value (window.get_frame_type ());
        builder.set_member_name ("window_type").add_int_value (window.window_type);
        builder.set_member_name ("layer").add_int_value (window.get_layer ());
        builder.set_member_name ("monitor").add_int_value (window.get_monitor ());
        builder.set_member_name ("role").add_string_value (window.get_role () ?? "");
        builder.set_member_name ("width").add_int_value (frame.width);
        builder.set_member_name ("height").add_int_value (frame.height);
        builder.set_member_name ("x").add_int_value (frame.x);
        builder.set_member_name ("y").add_int_value (frame.y);
        builder.set_member_name ("in_current_workspace").add_boolean_value (window.located_on_workspace (active_workspace));
        builder.set_member_name ("canclose").add_boolean_value (window.can_close ());
        builder.set_member_name ("canmaximize").add_boolean_value (window.can_maximize ());
        builder.set_member_name ("canminimize").add_boolean_value (window.can_minimize ());
        builder.set_member_name ("canshade").add_boolean_value (false);
        builder.set_member_name ("moveable").add_boolean_value (window.allows_move ());
        builder.set_member_name ("resizeable").add_boolean_value (window.allows_resize ());
        builder.set_member_name ("has_focus").add_boolean_value (window.has_focus ());
        builder.set_member_name ("focus").add_boolean_value (window.has_focus ());
        builder.set_member_name ("workspace").add_int_value (workspace != null ? workspace.index () : -1);
        builder.end_object ();

        return builder.get_root ();
    }

    private Json.Node? workspace_to_json (int index) {
        unowned var manager = display.get_workspace_manager ();
        unowned var workspace = manager.get_workspace_by_index (index);
        if (workspace == null) {
            return null;
        }

        var windows = workspace.list_windows ();
        var has_fullscreen = false;
        foreach (unowned var window in windows) {
            if (window.is_maximized () || window.is_fullscreen ()) {
                has_fullscreen = true;
                break;
            }
        }

        var builder = new Json.Builder ();
        builder.begin_object ();
        builder.set_member_name ("index").add_int_value (index);
        builder.set_member_name ("name").add_string_value ("Workspace %d".printf (index + 1));
        builder.set_member_name ("isActive").add_boolean_value (workspace == manager.get_active_workspace ());
        builder.set_member_name ("windowCount").add_int_value (windows.length ());
        builder.set_member_name ("monitor").add_int_value (windows.length () > 0 ? windows.first ().data.get_monitor () : 0);
        builder.set_member_name ("hasfullscreen").add_boolean_value (has_fullscreen);
        builder.end_object ();

        return builder.get_root ();
    }

    private static string to_string (Json.Node? node) {
        if (node == null) {
            return "null";
        }

        var generator = new Json.Generator ();
        generator.set_root (node);
        return generator.to_data (null);
    }

    private string list_windows (int workspace_index = -2) {
        var array = new Json.Array ();

        // stacking order, bottom to top, like the window actors GNOME Shell lists
        foreach (unowned var window in Utils.stacked_windows (display)) {
            if (!is_listed (window)) {
                continue;
            }

            if (workspace_index != -2) {
                var workspace = window.get_workspace ();
                if ((workspace != null ? workspace.index () : -1) != workspace_index) {
                    continue;
                }
            }

            array.add_element (window_to_json (window));
        }

        var node = new Json.Node (Json.NodeType.ARRAY);
        node.set_array (array);
        return to_string (node);
    }

    public string list () throws DBusError, IOError {
        return list_windows ();
    }

    public string details (uint winid) throws DBusError, IOError {
        return to_string (window_to_json (get_window (winid)));
    }

    public string get_title (uint winid) throws DBusError, IOError {
        return get_window (winid).get_title () ?? "";
    }

    private string frame_rect_json (uint winid, bool wrap) throws DBusError {
        var frame = get_window (winid).get_frame_rect ();
        var json = "{\"x\":%d,\"y\":%d,\"width\":%d,\"height\":%d}".printf (frame.x, frame.y, frame.width, frame.height);
        return wrap ? "{\"frame_bounds\":%s}".printf (json) : json;
    }

    public string get_frame_rect (uint winid) throws DBusError, IOError {
        return frame_rect_json (winid, false);
    }

    public string get_frame_bounds (uint winid) throws DBusError, IOError {
        return frame_rect_json (winid, true);
    }

    public void move_to_workspace (uint winid, uint workspace_num) throws DBusError, IOError {
        get_window (winid).change_workspace_by_index ((int) workspace_num, false);
    }

    public void move_resize (uint winid, int x, int y, uint width, uint height) throws DBusError, IOError {
        var window = get_window (winid);
        if (window.is_maximized ()) {
            window.unmaximize ();
        }

        window.move_resize_frame (true, x, y, (int) width, (int) height);
    }

    public void resize (uint winid, uint width, uint height) throws DBusError, IOError {
        var window = get_window (winid);
        if (window.is_maximized ()) {
            window.unmaximize ();
        }

        var frame = window.get_frame_rect ();
        window.move_resize_frame (true, frame.x, frame.y, (int) width, (int) height);
    }

    public new void move (uint winid, int x, int y) throws DBusError, IOError {
        var window = get_window (winid);
        if (window.is_maximized ()) {
            window.unmaximize ();
        }

        window.move_frame (true, x, y);
    }

    public void maximize (uint winid) throws DBusError, IOError {
        get_window (winid).maximize ();
    }

    public void minimize (uint winid) throws DBusError, IOError {
        get_window (winid).minimize ();
    }

    public void unmaximize (uint winid) throws DBusError, IOError {
        get_window (winid).unmaximize ();
    }

    public void unminimize (uint winid) throws DBusError, IOError {
        get_window (winid).unminimize ();
    }

    public void activate (uint winid) throws DBusError, IOError {
        var window = get_window (winid);
        var time = display.get_current_time_roundtrip ();
        var workspace = window.get_workspace ();

        if (workspace != null) {
            workspace.activate_with_focus (window, time);
        } else {
            window.activate (time);
        }
    }

    public void close (uint winid) throws DBusError, IOError {
        get_window (winid).delete (display.get_current_time_roundtrip ());
    }

    public string list_workspaces () throws DBusError, IOError {
        var array = new Json.Array ();
        for (var i = 0; i < display.get_workspace_manager ().get_n_workspaces (); i++) {
            var node = workspace_to_json (i);
            if (node != null) {
                array.add_element (node);
            }
        }

        var node = new Json.Node (Json.NodeType.ARRAY);
        node.set_array (array);
        return to_string (node);
    }

    public string get_active_workspace () throws DBusError, IOError {
        var index = display.get_workspace_manager ().get_active_workspace_index ();
        return to_string (workspace_to_json (index));
    }

    public string get_workspace_windows (uint workspace_index) throws DBusError, IOError {
        return list_windows ((int) workspace_index);
    }

    /* The focused window, or the one focused before the launcher while it has focus. */
    public string get_focused_window_sync () throws DBusError, IOError {
        unowned var focus_window = display.focus_window;
        if (focus_window == null) {
            return "null";
        }

        if (Utils.is_launcher_window (focus_window)) {
            var previous = find_window (previous_focus_id);
            return previous != null ? to_string (window_to_json (previous)) : "null";
        }

        return to_string (window_to_json (focus_window));
    }
}
