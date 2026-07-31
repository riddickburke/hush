# Hush

Mute the swearing in a video. Drop it in, answer one question if it needs asking, done.

A macOS 26 front end for [cleanvid](https://github.com/mmguero/cleanvid).

<!-- screenshot goes here — see "A note on screenshots" below -->

## How it works

1. Drop a video on the window (or a folder full of them).
2. If Hush can't find subtitles, it asks you for an `.srt`. If it can, it doesn't ask.
3. It writes a cleaned copy next to the original and leaves the original alone.

Several videos clean at once — pick how many from the toolbar menu. Everything else has a
sensible default, and the machine-level bits live in one Setup sheet you can ignore.

## Install

Download the `.dmg` from [releases](https://github.com/riddickburke/hush/releases) and drag
**Hush** to Applications. First launch, right-click → Open (it's ad-hoc signed, not notarised).

Open Setup and press **Install cleanvid**. You also need ffmpeg; Setup will install it with
Homebrew if you have it, or you can point Hush at a copy you already have.

Requires macOS 26 (Tahoe) — it uses Liquid Glass throughout. For macOS 14+, or if you'd
rather have a keyboard-driven terminal-style interface, see the sibling app below.

### From source

Command Line Tools are enough — no Xcode.

```
git clone https://github.com/riddickburke/hush
cd hush
./build.sh run
```

## Its sibling: scrub

[scrub](https://github.com/riddickburke/scrub) is the same app with a completely different
face: a monospace, keyboard-driven, terminal-style interface with fifteen themes, vim
bindings, and every cleanvid flag exposed. It runs on macOS 14+.

The two share `Core/` **byte for byte** — the queue, the subprocess handling, the subtitle
resolution, the updater. Only the UI layer and one `AppIdentity.swift` differ. `tools/sync-core.sh`
copies and verifies it:

```
tools/sync-core.sh --check     # report drift, non-zero exit if any
tools/sync-core.sh             # copy the canonical Core across
```

scrub is canonical: logic changes land there and sync into here. The script also refuses to
sync if anything in `Core/` mentions either app by name, since that is exactly how the two
would quietly drift apart.

## What it does under the hood

cleanvid reads a video's subtitles, matches them against a word list, and has ffmpeg mute the
audio across those timestamps while copying the video through untouched.

Two things Hush handles that the command line doesn't:

- **Your media folder stays clean.** Left alone, cleanvid drops `<video>.eng.srt`,
  `<subs>_utf8.srt` and `<subs>_clean.srt` beside your files. Hush extracts and cleans
  subtitles in its own scratch directory, so the only new file next to your video is the
  cleaned one.
- **Every outcome is a distinct state.** *No subtitles* is not the same as *not loaded yet*,
  which is not the same as *only image-based subtitle tracks*, which is not the same as
  *nothing in this video needed muting*. All four look different.

## About the progress bars

cleanvid runs ffmpeg with `-nostats -loglevel error` and blocks on it, so there is no progress
channel to read. The bar tracks bytes written to the output against the input's size — a
measured number, but an approximation, which is why the row says "About 60%". Turn on
re-encoding and that relationship disappears, so Hush shows a spinner rather than inventing a
percentage.

## Word list

By default, jobs use the list that ships inside cleanvid; Hush carries none of its own. Setup →
Words will copy cleanvid's into an editable file if you want to change it. Lines are `word` or
`word|replacement`.

## The icon

Both apps share one mark: five bars with the middle one silenced, in pure black and white.

It ships in two variants — `AppIcon-black.icns` and `AppIcon-white.icns` — and the Dock icon
swaps between them with the system appearance. The choice is made on **contrast, not
matching**: the Dock is light in light mode, so the black tile is what stands out there, and
the white tile is what stands out on a dark Dock. The Finder's icon comes from
`CFBundleIconFile` and stays the black one.

Geometry is measured from Apple's own macOS 26 icons rather than guessed — the tile is 79.7%
of the canvas with a corner radius of 20.6% of the tile, drawn as a superellipse (n = 6.1)
because Apple's corners have continuous curvature, not a circular arc. macOS does not add the
margin or mask the corners for you; even on 26, system apps ship the squircle drawn in.

Every size is rounded to whole pixels, and all five bars are kept even at 16pt — an earlier
version dropped to three bars there and it read as a letter H.

```
swift tools/make-icon.swift out
iconutil -c icns -o assets/AppIcon-black.icns out/AppIcon-black.iconset
iconutil -c icns -o assets/AppIcon-white.icns out/AppIcon-white.iconset
cp assets/AppIcon-black.icns assets/AppIcon.icns
```

## Development

```
./build.sh              build dist/Hush.app
./build.sh run          build and launch
./release.sh            build the .dmg and the updater .zip
./release.sh publish    …then tag and create the GitHub release
```

The version lives in `VERSION` and nowhere else: `build.sh` stamps it into `Info.plist` and the
app reads its own bundle.

### A note on screenshots

`HUSH_SHOT_DIR=/tmp/shots open -a Hush …` walks the app and snapshots each surface. Be aware of
what it cannot see: Liquid Glass and `List` are composited by the window server rather than
drawn into the view's layer, so they come out blank. It is useful for checking layout and copy,
not materials. The APIs that would capture them need Screen Recording permission.

## Credits

All the actual video work is [cleanvid](https://github.com/mmguero/cleanvid) by
[mmguero](https://github.com/mmguero), with ffmpeg underneath.
