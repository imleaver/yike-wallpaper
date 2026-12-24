# Yike Wallpaper

A Mac app that rotates your photos from 一刻相册 (photo.baidu.com) as the desktop wallpaper. It gets the photos through
[yike](https://github.com/imleaver/yike-cli), and chooses and crops them on your Mac with Apple's Vision.
This is an unofficial project, not affiliated with or endorsed by Baidu.

- Changes as often as you like: any number of minutes, hours, days or weeks, or never.
- Picks landscape photos with a clear face from the albums you tick, and crops them around the faces.
- Looks for new photos once a day and swaps some of the old ones out.
- Lets you add photos yourself, from any album or your whole library. Those are pinned and never swapped out.
- Only reads from 一刻相册. "Never show" is remembered on your Mac and deletes nothing.

## Install

Needs macOS 15 or later on a Mac with Apple silicon (M1 or later). In Terminal:

```sh
curl -fsSL https://github.com/imleaver/yike-wallpaper/releases/latest/download/install.sh | sh
~/.local/bin/yike login
```

This puts `Yike Wallpaper.app` in `~/Applications`, starts it now and at every login, and adds the
[yike](https://github.com/imleaver/yike-cli) command if you do not have it. Open **Yike Wallpaper** from Spotlight, tick an album
and press **Sync Now**. The first photos take a few minutes.

Run the same line again to update. To take the app away and keep your photos and settings:

```sh
curl -fsSL https://github.com/imleaver/yike-wallpaper/releases/latest/download/install.sh | sh -s remove
```

The app is not signed with an Apple developer certificate, so macOS blocks a copy downloaded in a browser until you allow it in
System Settings, Privacy & Security.

To build it yourself you need Apple's command line tools (`xcode-select --install`): clone this repository and run `./install.sh`.

## Use

The window shows the current photo, the whole rotation, how often it changes and which albums are used. Closing it keeps the
rotation going. Right-click a photo or an album for more, such as **Never Use This Album**: nothing in that album is then picked
automatically, even if the same photo is also in another album.

There is a photo icon in the menu bar as well (macOS may tuck it behind the hidden items arrow), and a command:

```sh
yike-wallpaper next               # another photo now
yike-wallpaper hide               # never show the current one again
yike-wallpaper every 30 minutes   # or: 2 weeks, never
yike-wallpaper pause              # and: resume
yike-wallpaper sync
yike-wallpaper status
```

An album called `Wallpaper` or `壁纸` is always used in full, tall photos too.

## Privacy

Other people see your desktop. The automatic choice skips screens, documents, bathrooms, bedrooms, swimwear and hospitals as far as
Vision recognises them. It is not perfect, so choose your albums with that in mind.

Photos are kept in `~/Pictures/Yike Wallpaper`. Settings and the log are in `~/Library/Application Support/yike-wallpaper`.
The app talks only to Baidu, using the login saved by `yike`.

## Development

`YIKE_WALLPAPER_HOME=/some/folder .../yike-wallpaper agent window` runs a separate copy with its own settings and photos that leaves
the desktop alone.

## License

MIT, see [LICENSE](LICENSE).
