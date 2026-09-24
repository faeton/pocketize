<p align="center">
  <img src="Resources/AppIcon.png" width="128" alt="Pocketize icon">
</p>

<h1 align="center">Pocketize</h1>

<p align="center">
  Right-click videos and photos in Finder → get small, iPhone-friendly copies.<br>
  Camera footage and RAW photos in, AirDrop-sized MP4 and HEIC out. Originals are never touched.
</p>

<p align="center">
  <img src="docs/screenshot-progress.png" width="520" alt="Pocketize converting a batch of GoPro clips">
</p>

## What it does

| In | Out | Typical saving |
|---|---|---|
| GoPro / camera / screen-recording video (MP4, MOV, MKV, AVI, MTS…) | H.264 or HEVC `.mp4`, 1080p by default | 70–90% |
| JPEG, PNG, TIFF, HEIC, WebP | HEIC, 4032 px by default | 80–90% |
| Camera RAW (CR2, CR3, NEF, ARW, DNG, RAF, ORF, RW2…) | HEIC, developed with macOS's RAW engine | 90%+ |

Copies land in a `+iphone` subfolder next to the originals (configurable) and keep:

- **audio** (AAC) and container metadata, including the capture date
- **EXIF / GPS** for photos, with orientation baked in
- the original's **Finder tags** and **file dates**, so copies sort and import into Photos in shooting order

Videos are scaled to fit, never upscaled, and rotation from phones and action cams is respected.
Re-running on a folder skips files that already have a good copy.

## Install

1. Install ffmpeg (needed for video only):
   ```sh
   brew install ffmpeg
   ```
2. Download `Pocketize-x.y.z.zip` from [Releases](../../releases), unzip, and move **Pocketize.app** to Applications.
3. The app isn't notarized yet, so the first time, right-click it → **Open** (or run `xattr -dr com.apple.quarantine /Applications/Pocketize.app`).

Or build from source (needs Xcode or the Command Line Tools):

```sh
git clone https://github.com/faeton/pocketize && cd pocketize
make install          # builds and installs to ~/Applications
make quick-action     # optional, see below
```

## Use

- **Finder:** select files or folders → right-click → **Services → Optimize for iPhone**.
  Run `make quick-action` to also get it under **Quick Actions**, which is one level shallower.
- **Drag** files or folders onto the window or the Dock icon.
- **Terminal:** `open -a Pocketize ~/Movies/trip/*.MP4`

While it's working you can add more files, cancel or retry individual items (hover a row), and
double-click a row to reveal it in Finder. When started from Finder, the window closes by itself
once everything succeeds.

## Settings

<img src="docs/screenshot-settings.png" width="380" align="right" alt="Settings window">

- **Quality:** Best / Balanced / Smallest (x264 CRF 18/20/24, x265 CRF 22/24/28, HEIC 0.9/0.8/0.65)
- **Resolution:** 720p, 1080p or 4K bounding box
- **Codec:** H.264 (plays everywhere) or HEVC (about 40% smaller)
- **Hardware encoding:** Apple VideoToolbox, several times faster, slightly larger files
- **Photo size:** full resolution, 4032 px or 2048 px on the long edge
- **Output:** subfolder name, or next to the original; filename suffix
- **Quit when finished**

<br clear="right">

## How it works

Pocketize is a small native SwiftUI app (macOS 14+).

- Video goes through `ffmpeg`, found in Homebrew, MacPorts, Nix or `$PATH`. Progress comes from ffmpeg's `-progress` stream.
- Photos go through ImageIO. RAW is decoded at the target size, so a 45 MP file converts in well under a second.
- Output is written to a hidden `.partial` file and renamed into place only on success, so a crash or cancel never leaves a half-written file that looks finished.
- Log: `~/Library/Logs/Pocketize.log` (Help → Open Log File).

## Known limitations

- HDR video (iPhone HLG / Dolby Vision, 10-bit) is converted to 8-bit SDR without tone mapping, so colours can look flat.
- Photos are converted one at a time; a folder of thousands of RAWs works but isn't parallelised yet.
- Not notarized; see Install.

## License

MIT
