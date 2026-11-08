# gala-plugin-vicinae

Gala (elementary OS / Pantheon) plugin that integrates the [Vicinae](https://vicinae.com) launcher.

* Exports `org.gnome.Shell.Extensions.Windows` and `org.gnome.Shell.Extensions.Clipboard` on
  `org.gnome.Shell` (owned by Gala), the same API as the
  [Vicinae GNOME extension](https://github.com/dagimg-dot/vicinae-gnome-extension). Vicinae uses it for
  window switching, focus tracking / paste-to-app and clipboard history.
* Makes the launcher window behave like a shell overlay: utility type (no dock icon, not in the window
  switcher or multitasking view), kept above, centered on the monitor under the pointer, focused when
  shown, and `closerequested` is emitted when the user clicks outside it or focuses another window
  (Vicinae closes if `close_on_focus_loss` is enabled; otherwise the launcher drops behind).

Needs a Vicinae build that recognises Pantheon (`XDG_CURRENT_DESKTOP=Pantheon`).

## Build

    meson setup build --prefix=/usr --libdir=lib/aarch64-linux-gnu
    ninja -C build
    sudo ninja -C build install   # then log out and back in to restart Gala

The vapis in `vapi/` are copied from Gala (mutter 50) and libgala-dev.
