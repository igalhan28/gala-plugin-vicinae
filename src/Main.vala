/*
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Integrates the Vicinae launcher (https://vicinae.com) with Gala:
 *  - exports the D-Bus API of the Vicinae GNOME Shell extension on org.gnome.Shell, which Gala owns,
 *    so Vicinae gets window switching, focus tracking, paste-to-app and clipboard history;
 *  - makes the launcher window behave like a shell overlay: kept above other windows, centered on
 *    the monitor under the pointer, out of the dock, the window switcher and the multitasking view,
 *    and asked to close (closerequested) when the user clicks outside it or focuses another window.
 */

namespace Gala.Plugins.Vicinae {
    public class Utils {
        public const string APP_CLASS = "vicinae";

        /* The launcher: a Vicinae window with a fixed size, which tells it apart from Settings. */
        public static bool is_launcher_window (Meta.Window? window) {
            if (window == null) {
                return false;
            }

            unowned var wm_class = window.get_wm_class ();
            if (wm_class == null || wm_class.down () != APP_CLASS) {
                return false;
            }

            return !window.allows_resize ();
        }

        /* All windows, bottom to top. */
        public static SList<weak Meta.Window> stacked_windows (Meta.Display display) {
            var windows = new SList<Meta.Window> ();
            foreach (unowned var window in display.list_all_windows ()) {
                windows.prepend (window);
            }

            return display.sort_windows_by_stacking (windows);
        }
    }

    public class Plugin : Gala.Plugin {
        private const string WINDOWS_PATH = "/org/gnome/Shell/Extensions/Windows";
        private const string CLIPBOARD_PATH = "/org/gnome/Shell/Extensions/Clipboard";

        private Gala.WindowManager wm;
        private unowned Meta.Display display;
        private DBusConnection? connection = null;
        private uint[] registration_ids = {};

        private WindowsService windows_service;
        private ClipboardService clipboard_service;

        /* Launcher windows on screen; armed once they had keyboard focus. */
        private HashTable<Meta.Window, bool> launchers = new HashTable<Meta.Window, bool> (direct_hash, direct_equal);
        private uint focus_idle_id = 0;
        private ulong captured_event_id = 0;

        public override void initialize (Gala.WindowManager wm) {
            this.wm = wm;
            display = wm.get_display ();

            windows_service = new WindowsService (display);
            clipboard_service = new ClipboardService (display);

            try {
                connection = Bus.get_sync (BusType.SESSION);
                registration_ids += connection.register_object (WINDOWS_PATH, windows_service);
                registration_ids += connection.register_object (CLIPBOARD_PATH, clipboard_service);
            } catch (Error e) {
                critical ("Vicinae: could not export the D-Bus services: %s", e.message);
            }

            display.window_created.connect (on_window_created);
            display.notify["focus-window"].connect (queue_focus_check);

            foreach (unowned var window in display.list_all_windows ()) {
                watch_window (window);
            }
        }

        public override void destroy () {
            if (connection != null) {
                foreach (var id in registration_ids) {
                    connection.unregister_object (id);
                }
            }

            registration_ids = {};
            disarm_click_handler ();
        }

        private void on_window_created (Meta.Window window) {
            watch_window (window);
        }

        /* The size hints that tell the launcher apart are only reliable once the window is shown. */
        private void watch_window (Meta.Window window) {
            if (window.get_compositor_private () != null && window.get_frame_rect ().width > 0) {
                check_launcher (window);
            }

            window.shown.connect (check_launcher);
        }

        private void check_launcher (Meta.Window window) {
            if (!Utils.is_launcher_window (window) || window in launchers) {
                return;
            }

            launchers[window] = false;
            debug ("launcher window %llu shown at %d,%d", window.get_id (), window.get_frame_rect ().x, window.get_frame_rect ().y);

            // keep it out of the dock, the window switcher and the multitasking view
            window.set_type (Meta.WindowType.UTILITY);
            window.make_above ();
            center (window);
            // Mutter may still apply its initial placement after the window is shown
            Idle.add (() => {
                if (window in launchers) {
                    center (window);
                }
                return Source.REMOVE;
            });

            window.size_changed.connect (center);
            window.unmanaging.connect (on_launcher_unmanaging);

            // utility windows are not focused when mapped, so hand the launcher the keyboard ourselves
            if (!window.has_focus ()) {
                window.activate (display.get_current_time_roundtrip ());
            }

            // the launcher may have been focused before we started tracking it
            queue_focus_check ();

            arm_click_handler ();
        }

        private void on_launcher_unmanaging (Meta.Window window) {
            window.size_changed.disconnect (center);
            window.unmanaging.disconnect (on_launcher_unmanaging);
            launchers.remove (window);

            if (launchers.size () == 0) {
                disarm_click_handler ();
            }
        }

        /* Same placement as Vicinae itself uses where it can position its window. */
        private void center (Meta.Window window) {
            var frame = window.get_frame_rect ();
            if (frame.width <= 0 || frame.height <= 0) {
                return;
            }

            var monitor = display.get_current_monitor ();
            var area = window.get_work_area_for_monitor (monitor);

            var x = area.x + (area.width - frame.width) / 2;
            var y = area.y + (area.height - frame.height) / 3;

            if (x != frame.x || y != frame.y) {
                debug ("centering launcher %llu: %d,%d -> %d,%d", window.get_id (), frame.x, frame.y, x, y);
                window.move_frame (false, x, y);
            }
        }

        private void queue_focus_check () {
            if (launchers.size () == 0) {
                return;
            }

            if (focus_idle_id != 0) {
                Source.remove (focus_idle_id);
            }

            focus_idle_id = Idle.add (() => {
                focus_idle_id = 0;
                on_focus_changed ();
                return Source.REMOVE;
            });
        }

        private void on_focus_changed () {
            unowned var focus_window = display.focus_window;

            if (Utils.is_launcher_window (focus_window)) {
                if (focus_window in launchers) {
                    launchers[focus_window] = true;
                    focus_window.make_above ();
                }

                return;
            }

            // Another window (or none) took focus. Ask Vicinae to close; if its settings keep it open,
            // let it fall behind the focused window instead of staying on top of everything.
            launchers.foreach ((launcher, armed) => {
                if (armed) {
                    launcher.unmake_above ();
                }
            });
            request_close ();
        }

        private void arm_click_handler () {
            if (captured_event_id != 0) {
                return;
            }

            captured_event_id = wm.stage.captured_event.connect (on_captured_event);
        }

        private void disarm_click_handler () {
            if (captured_event_id != 0) {
                wm.stage.disconnect (captured_event_id);
                captured_event_id = 0;
            }
        }

        private bool on_captured_event (Clutter.Event event) {
            if (event.get_type () != Clutter.EventType.BUTTON_PRESS) {
                return Clutter.EVENT_PROPAGATE;
            }

            float px, py;
            event.get_coords (out px, out py);

            // topmost window under the pointer
            Meta.Window? clicked = null;
            var windows = Utils.stacked_windows (display);
            windows.reverse ();
            foreach (unowned var window in windows) {
                if (window.minimized || !window.showing_on_its_workspace ()) {
                    continue;
                }

                var rect = window.get_frame_rect ();
                if (px >= rect.x && px < rect.x + rect.width && py >= rect.y && py < rect.y + rect.height) {
                    clicked = window;
                    break;
                }
            }

            if (!Utils.is_launcher_window (clicked)) {
                request_close ();
            }

            return Clutter.EVENT_PROPAGATE;
        }

        private void request_close () {
            launchers.foreach ((launcher, armed) => {
                if (armed) {
                    windows_service.closerequested (launcher.get_id ().to_string ());
                }
            });
        }
    }
}

public Gala.PluginInfo register_plugin () {
    return Gala.PluginInfo () {
        name = "Vicinae",
        author = "Vicinae integration for Gala",
        plugin_type = typeof (Gala.Plugins.Vicinae.Plugin),
        provides = Gala.PluginFunction.ADDITION,
        load_priority = Gala.LoadPriority.IMMEDIATE
    };
}
