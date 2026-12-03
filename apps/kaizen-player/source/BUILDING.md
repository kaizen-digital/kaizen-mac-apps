# Building Kaizen Player

You need a Mac with Apple Silicon, macOS 26, Xcode (for the Swift toolchain), and Homebrew's FFmpeg:

```bash
brew install ffmpeg
```

Then, from this folder:

```bash
./build.sh                 # builds dist.noindex/Kaizen Player.app
./build.sh /path/to/media  # also runs the format self-test on a folder of test files
```

`build.sh` compiles the Swift package (`Sources/KPCore` is a small C layer over FFmpeg, `Sources/KaizenPlayer`
is the app), then copies the Homebrew libraries the app needs into `Contents/Frameworks`
(`tools/bundle_dylibs.py`) so it keeps working if you later upgrade FFmpeg. The app is signed ad hoc, so macOS
asks you to confirm the first time you open it.

`tools/make_icon.py` regenerates the app icon.

Kaizen Player is licensed under the GPL v3. See [../LICENSE](../LICENSE) and [../NOTICE.md](../NOTICE.md).
