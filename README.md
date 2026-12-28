# Window Row

A scrolling window manager for macOS.

## Floating windows

Press **⌥F** to float the focused window or return it to its previous column.
Floating leaves the window at its current size and position. You can move and
resize it freely. The shortcut is customizable in Settings → Shortcuts.

In **Settings → Applications**, choose Automatic, Always Float, or Always Tile
for a running app. Automatic keeps width-limited windows tiled and floats those
that repeatedly reject the column height or preserve an aspect ratio across
distinct sizes while rejecting the requested width. Use Always
Float to avoid even the initial resize attempts. Dialogs, full-screen windows
and windows that cannot be moved or resized stay outside the strip.

The shortcut overrides the app rule for one window until it closes, the rule
changes, or Window Row quits. App rules persist in [config.toml](Config/config.example.toml).
