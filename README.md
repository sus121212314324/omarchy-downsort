# Download Sorter

A bar widget for [Omarchy](https://omarchy.org/) that sorts new downloads as they land:

- videos → `~/Videos`
- photos → `~/Pictures`
- documents → `~/Documents`
- archives and extracted folders → `~/Archives`
- plus categories of your own, such as *Books: epub, fb2, mobi* → `~/Books`

<img src="assets/panel.png" alt="The settings panel: an on/off switch, the watched folder, the built-in categories with their folders, a custom Books category, and the form for adding a category" width="280">

## Install

```bash
omarchy plugin add https://github.com/sus121212314324/omarchy-downsort.git --enable
```

Nothing else is needed: it uses `inotifywait` and `flock`, which come with Omarchy.

## Use

- **Left click** the folder icon to open the settings, **right click** to turn sorting on or off. **Esc** closes the panel.
- Sorting starts **off**. Turning it on also sorts what is already in the watched folder.
- Every folder can be changed, and every category switched off, in the panel.
- Your own categories are checked before the built-in ones, so *Books: epub* takes those files away from Documents.

## Safety

- Files still downloading (`.part`, `.crdownload`, …) and folders still being extracted are left alone until they are done.
- Nothing is overwritten: a taken name becomes `name (1).ext`.
- Every move is logged in `~/.local/state/sus.downsort/moves.log` (the *Move log* button).
- When it is off, nothing runs and downloads stay where they land. If sorting fails three times in a row, or the folder cannot be watched, it turns itself off, the icon turns red, and a notification says so.

The interface is in English and Russian.

## License

MIT, see [LICENSE](LICENSE).
