<p align="center">
  <img src="Resources/AppIcon.png" width="128" alt="Pocketize icon">
</p>

<h1 align="center">Pocketize</h1>

<p align="center">
  <b>Right-click → Optimize for iPhone.</b><br>
  Turns camera footage and RAW photos into small, AirDrop-friendly MP4 and HEIC copies.<br>
  Your originals are never touched.
</p>

<p align="center">
  <img src="docs/screenshot-progress.png" width="560" alt="Pocketize converting a batch of GoPro clips">
</p>

---

A 150 MB GoPro clip becomes about 50 MB. A 6 MB camera JPEG or an 11 MB Nikon RAW becomes a HEIC well under 1 MB.
A few files get their copies right next to them; a whole folder of footage gets a tidy `+iphone` subfolder. Either way they're ready to AirDrop, message or import into Photos.

## Features

- **Videos → MP4** (H.264 or HEVC, 720p / 1080p / 4K) with AAC audio. Rotation is respected and small videos are never upscaled.
- **Photos → HEIC**: JPEG, PNG, TIFF, WebP, HEIC and **camera RAW** (CR2, CR3, NEF, ARW, DNG, RAF, ORF, RW2 and more), developed with macOS's own RAW engine.
- **Keeps what matters:** capture date and container metadata, **EXIF and GPS**, orientation, **Finder tags**, and the original's **file dates**, so copies sort and import into Photos in shooting order.
- **Built into Finder:** a Quick Action in the right-click menu, plus Open With, Dock-icon drops and `open -a`.
- **A proper Mac app:** a live queue with per-file progress, speed and time left. You can add files while it works, and cancel, retry or reveal each file in Finder.
- **Never overwrites your files:** every output is tagged with the original it came from, and only tagged outputs are ever reused or replaced. A name clash gets a new name (`…_iphone-2.mp4`) instead. Results appear only once complete, and re-runs skip copies that are already up to date.
- **Fast:** Apple media-engine (VideoToolbox) HEVC encoding by default on Apple silicon, photos converted several at a time, and RAW files decoded straight to the target size.
- **Honest progress:** the overall bar and time left are based on measured speed (seconds per photo, seconds per second of video), so a mix of quick photos and long videos moves evenly. The Dock icon shows a progress bar too.

## Install

1. **Install ffmpeg** (only needed for videos):
   ```sh
   brew install ffmpeg
   ```
2. **Download** the latest `Pocketize-x.y.z.zip` from [Releases](https://github.com/faeton/pocketize/releases), unzip it, and drag **Pocketize.app** into Applications.
3. **Open it once** and click **Install** on the "Add to Finder" banner.
   If **Quick Actions › Optimize for iPhone** doesn't appear in Finder, turn it on in
   **System Settings › General › Login Items & Extensions › Finder**.

Requires macOS 14 Sonoma or later, on Apple silicon or Intel.

### Build from source

```sh
git clone https://github.com/faeton/pocketize && cd pocketize
make install        # builds and copies Pocketize.app to ~/Applications
```

Needs Xcode 15+ or the Command Line Tools. `make run` builds and launches it without installing.

## Using it

| From | How |
|---|---|
| **Finder** | Select videos, photos or folders → right-click → **Quick Actions › Optimize for iPhone** |
| **Finder (no Quick Action)** | Right-click → **Services › Open in Pocketize** |
| **Dock / window** | Drag files or folders onto the Pocketize icon or window |
| **Terminal** | `open -a Pocketize ~/Movies/trip/*.MP4` |

Folders are searched recursively, and Pocketize's own output folders are ignored.
When a batch was started from Finder and everything succeeds, the window closes by itself a second later.
If something fails, the window stays open with the log.

## The Finder Quick Action

Quick Actions are the best way to hook a tool into Finder. They sit directly in the right-click menu and also appear in the Preview pane, the Touch Bar and **System Settings › Keyboard › Keyboard Shortcuts › Services**, where you can give them a shortcut.

### Installing it

Use any of these; they all install the same workflow:

- the **Install** button on Pocketize's start screen
- **Pocketize › Install Finder Quick Action…**
- **Settings › Finder › Quick Action**
- `make quick-action` from a clone

The workflow is copied to `~/Library/Services/Optimize for iPhone.workflow`.
To remove it, click **Remove** in Settings (it goes to the Trash).

If it doesn't show up, open **System Settings › General › Login Items & Extensions › Finder**
(on older macOS: **Extensions › Finder**) and make sure **Optimize for iPhone** is ticked.

### How it's built, and how to make your own

A Quick Action is an Automator workflow saved to `~/Library/Services`. The right design is a
**thin launcher**: the workflow does nothing except hand the selected files to the app.
All the real work, progress UI and error handling live in the app.

Pocketize's workflow ([`extras/Optimize for iPhone.workflow`](extras/Optimize%20for%20iPhone.workflow)) is exactly that:

```sh
open -b io.github.faeton.pocketize "$@" \
  || osascript -e 'display alert "Pocketize isn't installed" …'
```

To build the same thing by hand in Automator:

1. **Automator › New Document › Quick Action**.
2. At the top, set **Workflow receives current** *files or folders* **in** *Finder*.
   Pick an **Image** (for example "Action") so it gets an icon in the Preview pane.
3. Add **Run Shell Script**, set **Pass input** to **as arguments**, and enter:
   ```sh
   open -b io.github.faeton.pocketize "$@"
   ```
4. Save it as **Optimize for iPhone**.

Why it's built this way:

- **Pass files with `open -b <bundle id>`, not a path** to a binary or script. It finds the app wherever
  the user installed it, reuses the running instance (so a second right-click adds to the current queue
  instead of starting a second encoder), and returns immediately, so Automator's spinning gear doesn't
  sit in the menu bar for the whole encode.
- **Don't do the work inside the workflow.** A long `ffmpeg` loop in *Run Shell Script* has no progress
  UI and no cancel button, keeps Automator's gear spinning for the whole encode and, with Finder's
  minimal `PATH`, often can't even find `ffmpeg`. That was this project's origin story: the first version was a shell script
  whose `-map 0:v:0` quietly dropped every video's audio.
- **Accept "files or folders"** rather than "movie files", and filter in the app. Filtering in the app
  lets one action handle mixed selections and whole folders.
- **Fail loudly.** If the app is missing, show an alert instead of silently doing nothing.

The app also registers a classic **Service** (`NSServices` in `Info.plist`), so it works even
without the Quick Action installed. It's named *Open in Pocketize* so it doesn't show up as a duplicate
next to the Quick Action.

## Settings

| Setting | Options |
|---|---|
| Quality | Best / **Balanced** / Smallest |
| Video resolution | 720p / **1080p** / 4K (bounding box, never upscales) |
| Video codec | H.264 (plays everywhere) / **HEVC** (~40% smaller, plays on every iPhone since the 7) |
| Hardware encoding | **On on Apple silicon** (VideoToolbox: several times faster, slightly larger files) / Off |
| Photo size | Full / 4032 px / **2048 px** on the long edge |
| Output | **Automatic**, subfolder (`+iphone`) or next to the original, plus a filename suffix (`_iphone`) |
| Quit when finished | **On**: only for Finder-started batches that fully succeeded |

**Output placement.** *Automatic* puts copies next to the original, or into the subfolder when that
folder holds 5 or more photos and videos. It counts the folder's originals on disk, not how many you
selected, so re-running one file from a big folder still finds its copy in the subfolder. Whatever the
mode, an up-to-date copy in the other place is reused instead of encoding a second one. The suffix may
be empty inside the subfolder (`+iphone/GX010042.mp4`); next to the original it falls back to `_iphone`.

Settings you've changed are kept; the defaults above only apply to settings you never touched.

Under the hood, *Balanced* is x264 CRF 20 / x265 CRF 24 / VideoToolbox quality 65 / HEIC quality 0.8.

## How it works

- **Video:** `ffmpeg` (found in Homebrew, MacPorts, Nix or `$PATH`, because Finder-launched apps get a minimal `PATH`).
  The app reads live progress from ffmpeg's `-progress` stream, maps the first real video stream (cover art is skipped)
  and the first audio stream (downmixed to stereo), and respects rotation from both display-matrix side data and older
  `rotate` tags. It scales with `min(iw, box)` so nothing is upscaled, and uses `+faststart` so files stream and preview instantly.
- **Photos:** ImageIO. `CGImageSourceCreateThumbnailAtIndex` decodes, including RAW, straight to the target size
  with orientation applied. All metadata (EXIF, GPS, IPTC, XMP) is copied into the HEIC, with orientation and
  pixel dimensions updated. Multi-image HEIF files use their primary image.
- **Safety:**
  - **Provenance:** every output carries an extended attribute (`io.github.faeton.pocketize.source`) recording its original, that file's size, date and a hash of its first and last 64 KB, and the settings used.
  - **Reuse and replacement:** an existing file is reused only if the tag matches, and replaced only if it's Pocketize's own output of the same original (settings or the original changed). A folder moved or copied elsewhere is recognised by the original's name, size, date and content hash, so its copies aren't redone.
  - **Everything else is never touched:** your files, symlinks, and outputs of other originals, such as `IMG_1.CR3` next to `IMG_1.JPG`. The new copy gets the next free name instead.
  - **Temp files:** encodes go to a randomly named hidden `.partial` file, and ffmpeg is told never to overwrite. The finished file is moved into place only after a final ownership check.
  - **Stopping:** cancel, quit or `SIGTERM` stops ffmpeg and removes the temp file. Photos mid-conversion finish first, because ImageIO can't be interrupted.
- **Sleep:** while converting, the app holds off idle system sleep (the display can still sleep), and lets go when the batch ends.
- **Log:** `~/Library/Logs/Pocketize.log` (**Help › Open Log File**).

Code map: `EncodeQueue.swift` (queue, parallel photos, progress and time left), `Output.swift` (provenance
tags, picking the output name), `Files.swift` (scanning, Automatic placement), `Settings.swift`,
`FFmpeg.swift` (probe, arguments, the running process), `PhotoEncoder.swift` (ImageIO), `Dock.swift`
(Dock progress bar), `QuickAction.swift`, `AppDelegate.swift` (entry points, menus), `Views.swift`,
`SettingsView.swift`.

## Known limitations

- HDR video (iPhone HLG / Dolby Vision, 10-bit) is converted to 8-bit SDR without tone mapping, so it can look flat.
- Videos are encoded one at a time (x264/x265 and the media engine already use the whole machine); photos run several at a time.
- No Mac App Store version: the app isn't sandboxed because it writes next to your files and runs your own ffmpeg.

## Releasing

Signed, notarized builds are made locally with `make release` and published with `make publish`, which checks the zip before creating the GitHub release; CI only builds and checks. See [docs/RELEASING.md](docs/RELEASING.md).

## License

[MIT](LICENSE)
