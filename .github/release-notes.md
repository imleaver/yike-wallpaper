A Mac app that rotates your photos from 一刻相册 (photo.baidu.com) as the desktop wallpaper. Unofficial, not affiliated with Baidu.

Needs macOS 15 or later on a Mac with Apple silicon (M1 or later). In Terminal:

```sh
curl -fsSL https://github.com/imleaver/yike-wallpaper/releases/latest/download/install.sh | sh
~/.local/bin/yike login
```

Then open **Yike Wallpaper** from Spotlight, tick an album and press **Sync Now**. The first photos take a few minutes.
The installer also adds the [yike](https://github.com/imleaver/yike-cli) command if you do not have it.

The app is not signed with an Apple developer certificate. The installer above works without a warning; if you download the zip in a
browser instead, macOS will block the first launch until you allow it in System Settings, Privacy & Security.

New in v1.1.0: Apple silicon only. Intel Macs can still use [v1.0.0](https://github.com/imleaver/yike-wallpaper/releases/tag/v1.0.0), which gets no further updates.
