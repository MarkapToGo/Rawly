<div align="center">

<img src="docs/icon.png" width="128" alt="Rawly's icon: a circle, gray on the left and colorful on the right, with a white slider between the halves">

# Rawly

**A calm photo and video editor for iPhone, iPad and Mac.**<br>
It feels like an Apple app and leaves every original as it was.

<img src="docs/pictures/hero.png" width="900" alt="Rawly on three iPhones: presets, color grading with before and after, and aligning a photo in its frame">

</div>

Rawly opens your photos right from the Photos library. Everything runs on the device: no account, no cloud, no tracking. It speaks English and German.

> [!IMPORTANT]
> Rawly is a personal hobby project that I build for myself. I don't plan to update it often, and there is no support.

## What it can do

<img src="docs/pictures/features.png" width="100%" alt="The features of Rawly: seven shown as pictures, nine more with an icon. The list below has the same as text.">

<details>
<summary>The same as text</summary>

- **Nothing is ever lost:** Every edit is a recipe. The original stays as it was.
- **Looks that fit:** Cinema, travel, night and old film. Rawly suggests what suits the photo.
- **Light and color:** Sliders, curves, color mixer and grading.
- **Masks:** Change only the sky, a person or whatever you tap.
- **Crop and align:** Straighten, fix leaning walls, or center the subject with one tap.
- **Layers:** Photos, text and shapes above your picture.
- **Video too:** The same colors for clips. Steady shaky ones, slow them down, trim them.
- **RAW and HDR:** Bright light stays bright.
- **Better Photo (beta):** Light, look and crop at once.
- **Panorama:** Joins overlapping photos.
- **Merge exposures:** Detail in dark and light.
- **Less noise:** With a model on your device.
- **Enlarge:** Twice or four times the size.
- **Background:** Remove, color or blur it.
- **New sky:** Clouds, sunset or stars.
- **History:** Go back, or keep versions.

</details>

> [!NOTE]
> Rawly does not remove people or objects. Clean Up in Apple's Photos app does that better. Use it first, then open the photo in Rawly.

## Install

<img src="docs/pictures/install.png" width="100%" alt="Three steps: get the code, build it, and let your Mac renew the app over Wi-Fi">

You need a Mac with Apple silicon, Xcode 27, and iOS, iPadOS or macOS 27. A free Apple account is enough.

```bash
git clone https://github.com/MarkapToGo/Rawly.git
cd Rawly
cp Config/Local.example.xcconfig Config/Local.xcconfig
open Rawly.xcodeproj
```

Enter your team ID and your own bundle ID in `Config/Local.xcconfig`. Then choose your device in Xcode and press ⌘R.

<details>
<summary>Keep it on the iPhone with a free account</summary>

Apps signed with a free account stop after seven days. Your Mac can renew Rawly by itself, also while the iPhone is locked, as long as both are in the same Wi-Fi.

1. Connect the iPhone once by cable and turn on Developer Mode.
2. Mark the version you want with `git tag -f stable`.
3. Run `scripts/renew.sh --setup`, then `scripts/install-agent.sh`.

The Mac looks every 30 minutes and installs over the old copy, so your edits stay. `scripts/remove-agent.sh` stops it.

</details>

<details>
<summary>More for developers</summary>

| Command | What it does |
|:--|:--|
| `scripts/build.sh` | Builds for Mac and iPhone and runs all tests |
| `scripts/check-strings.py` | Finds texts without a German translation |
| `scripts/make-icons.py` | Draws the app icons |
| `scripts/pictures.sh` | Draws the pictures on this page |
| `scripts/renew.sh --status` | Shows how long the installed app still works |

The engine is a Swift package without any interface: [`Packages/RawlyEngine`](Packages/RawlyEngine). How colors are processed is in [`docs/color-pipeline.md`](docs/color-pipeline.md), why things are the way they are in [`docs/decisions.md`](docs/decisions.md). No third-party packages.

</details>

---

<sub>Rawly isn't connected to Apple. The landscape on this page is drawn.</sub>
