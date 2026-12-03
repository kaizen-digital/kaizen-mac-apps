# Kaizen Player: licence and third-party software

**Kaizen Player's own source code** (everything under `source/`) is free software under the
[GNU General Public License, version 3](LICENSE), or any later version. You can use, study, change and
share it under those terms. Copyright © 2026 Kaizen Digital Media.

## Software bundled in the app

The downloadable app contains copies of these libraries (Homebrew builds, version 3 Dec 2026), inside
`Kaizen Player.app/Contents/Frameworks`. FFmpeg is built with `--enable-gpl --enable-version3`, which is why
Kaizen Player is released under the GPL.

| Library | Version | Licence | Source |
|---|---|---|---|
| FFmpeg (libavformat, libavcodec, libavutil, libswresample, libswscale) | 9.0.1 | GPL v3 (this build) | https://ffmpeg.org/releases/ffmpeg-9.0.1.tar.xz |
| x264 | r3222 | GPL v2 or later | https://code.videolan.org/videolan/x264 |
| x265 | 4.2 | GPL v2 or later | https://bitbucket.org/multicoreware/x265_git |
| dav1d | 1.5.4 | BSD 2-clause | https://code.videolan.org/videolan/dav1d |
| SVT-AV1 | 4.2.0 | BSD 3-clause + AOM patent licence | https://gitlab.com/AOMediaCodec/SVT-AV1 |
| libvpx | 1.16.0 | BSD 3-clause | https://chromium.googlesource.com/webm/libvpx |
| Opus | 1.6.1 | BSD 3-clause | https://opus-codec.org |
| LAME (libmp3lame) | 4.0 | LGPL | https://lame.sourceforge.io |
| mpg123 | bundled with FFmpeg's dependencies | LGPL v2.1 | https://www.mpg123.de |
| OpenSSL (libssl, libcrypto) | 3.x | Apache 2.0 | https://www.openssl.org |
| XZ Utils (liblzma) | 5.x | public domain / 0BSD | https://tukaani.org/xz/ |

The exact build recipes are Homebrew's formulae: https://formulae.brew.sh/formula/ffmpeg and the formulae it depends on.

## Getting the source for the exact versions

Everything above is public at the links shown. If you want the exact source for the copy you downloaded,
or have any trouble getting it, email [admin@kaizendigitalmedia.co.in](mailto:admin@kaizendigitalmedia.co.in)
and we'll send it.

## Building Kaizen Player yourself

See [source/BUILDING.md](source/BUILDING.md).
