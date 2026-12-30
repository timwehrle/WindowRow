---
title: Settings
description: Customize tiling, scrolling, the focus ring, and how Window Row handles individual apps.
---

Open the Window Row menu in the menu bar and choose **Settings…**. Changes apply immediately and save automatically.

## Layout

- Set **Default width** to **50%** for two windows side by side or **33%** for three. The preview updates as you change the width, gap, or screen padding.
- **Width presets** are the sizes you cycle through with the [width shortcuts](/docs/shortcuts/). Any size you add also appears under **Default width**.
- Turn on **Expand single window** to fill the available space when only one tiled window is visible.
- **Scroll modifier** lets you choose which key to hold while scrolling. Turn on **Free scrolling** to move smoothly along the row. Leave it off to move one window at a time.

## Applications

If the app isn’t listed, click **Add Application…** and select it. You can do this even when the app is closed.

Choose how Window Row handles the app’s windows.

- **Automatic** lets Window Row decide.
- **Always Float** keeps windows outside the row so you can move them freely.
- **Always Tile** puts windows in the row whenever possible.

To float just one window, focus it and press <kbd>Option</kbd>&nbsp;<kbd>F</kbd>.

## Appearance

Choose **Border** to highlight the active window. You can change the border’s color, width, and opacity. It follows the window’s corners automatically. Choose **Native** to use the app’s own highlight.

## Configuration file

In **General**, click **Open Config…** under **Advanced**. This opens `~/.config/windowrow/config.toml` in a text editor. Save your changes and restart Window Row.

Under `[layout]`, choose a default width.

- Use `column_width = "50%"` for half the available space. You can use any whole percentage from 1 to 100.
- Use `column_width = 700` for a fixed width of 700 points. Choosing a percentage in Settings replaces this value.

The file also lets you change how often Window Row checks for changes (`poll_interval_ms`). Under `[focus]`, you can set how long the border takes to fade in (`duration`) and how rounded its corners are (`radius`).
