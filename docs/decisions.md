# Decisions

| Topic | Decision | Reason |
|---|---|---|
| Kernels | Metal source compiled at run time with `CIKernel.kernels(withMetalString:)` | No separate Metal toolchain download is needed to build |
| Recipe | Only values that differ from the default are stored, by name | Small, and unknown sliders of a newer version are kept |
| White balance | Channel gains after decoding, for RAW too | Sliders never trigger a new RAW decode. The same recipe works on RAW, JPEG and later video |
| RAW version | Stored in the recipe | A system update does not change the look of an old edit |
| Straighten and perspective | Zoom automatically until the photo fills the frame | No empty corners, like in Photos |
| Unsaved work | Every step is stored on the device | Nothing is lost when the app is closed |
| Opened files | The edit stays in the app, found by file content | The original is never changed, renaming the file is fine |
| Preset in the recipe | The recipe keeps the preset, its strength and the settings before it | Another preset replaces the first one, also after reopening. Sliders I moved myself stay |
| Built-in presets | Slider values add to my corrections, curves, mixer and grading are replaced | Exposure and white balance of a photo survive a preset |
| Auto | Fixed rules on brightness and color statistics, plus Vision for faces and scenes. It moves the light and color sliders | Works at once on the device, every value is visible. No model to download |
| Auto and color casts | Only a cast that dark and bright areas share is reduced, never at night or at sunset | Evening light is part of the picture |
| Recipe version 2 | Adds curves, mixer, grading and preset | Version 1 opens without changes |
| Named versions | One file per photo in the app's own folder, not in Photos | They survive "Revert" and never count toward the size limit. They do not sync to other devices |
| Edit history | Lists the steps since the photo was opened, at most 200 | Small and fast. States worth keeping are saved as a version |
| Split view | Drawn in the same canvas, the line stays in view while zooming | Both sides always show the same place |
| Batch editing | Groups of 20 photos per save | The system asks once per group, and rendered files do not fill the storage |
| Mac app | No sandbox, no hardened runtime | It is only used locally and never notarized |

## Research

**RAW 9.** Not used by default, the app has to select it. The system may download a model from Apple the first time; no photo leaves the device. Works on macOS 27.4 with a generated DNG. The iOS 27.3 simulator lists it but returns no image, so the app falls back to version 8 there. Not yet tested with a real ProRAW file.

**PhotoKit adjustment data.** The limit is exactly 2 MiB (2,097,152 bytes), measured in the iOS 27.3 simulator. One byte more raises an exception that ends the app. A recipe is under 1 KB today. Layers and painted masks can exceed the limit and then have to stay on the device. Apple's documentation says that an edit can be resumed on another device through iCloud Photos; this still has to be tested on two real devices.

**Personal Team.** Rawly uses no entitlement. Profiles last 7 days.

**Renewal.** Measured on 2026-12-28 with an iPhone 17 Pro Max by cable. Signing alone takes 0.06 s but keeps the old date: only `xcodebuild` can get a new profile from Apple. So the script runs an incremental `xcodebuild` with fixed derived data. Nothing to do: under 0.01 s. Full renewal by hand: 16 s. In the background at low priority: 46 s, and about 3 minutes after the source changed. The expiration date moved and app data stayed.

**Background jobs and external drives.** macOS blocks a LaunchAgent from reading an external drive, except app bundles such as Xcode. The project is on one, so the job has its own copy on the internal disk (about 340 MB) instead of full disk access for the shell.

**Sky masks.** Vision has person and foreground masks but no request for sky in the iOS 27.3 SDK. `CIRAWFilter` offers `semanticSegmentationSkyMatte` when the file contains one. Whether that is enough is decided in Milestone 3.

**Object removal.** LaMa code is Apache 2.0, the original checkpoint is about 195 MB. Core ML conversions exist. The terms of the weights, memory use and speed on iPhone are checked in Milestone 3.

**App icon.** "Before and after" is the standard icon, five others can be chosen in Settings. Apple allows four groups per icon file. macOS cannot store another icon for a signed app, so the choice shows in the Dock only while the app is open.

**Speed on the iPhone 17 Pro Max.** Measured on 2026-12-28 with a generated 48 MP DNG: preview 0.7 to 0.8 s, slider frame 8.6 ms, full HEIC export 3.3 to 3.9 s, memory peak 1.8 GB. The very first start took 10.5 s longer because Apple's RAW 9 model had to load. Repeat with `xcrun devicectl device process launch --device <id> -- app.rawly.editor -speedTest <file in Library/Caches>`.

**Masks.** Subject and people come from Vision's foreground and person requests, tapped objects from `GenerateIterativeSegmentationRequest`, whose model the system loads from Apple once. The found area is stored in the recipe as a gray PNG of at most 1536 pixels, so an edit looks the same on every device and after system updates. Strokes are stored as points and drawn at 1536 pixels. A saved edit over 2 MiB is refused with a message. These requests do not run in the simulator.

**Sky.** There is still no sky request. iPhone photos can carry a sky mask from the camera, which needs a real photo to test. Until then the sky can be selected as a tapped object.

**Masks in one pass.** Measured on the iPhone 17 Pro Max with a 48 MP DNG and five masks: slider frame 17 ms, full HEIC export 3.0 to 4.6 s, JPEG 2.8 s, memory peak 2.6 GB. Mask areas are kept in memory while sliders move. Exports store three full-size stages and release them at once: without an autorelease pool iOS ended the app at the second export.

**Retouching.** Healing and clone use the same photo as source, no model. The source is searched near the spot in a picture of 200 pixels. Removing large objects needs an inpainting model such as LaMa, which is a separate decision because it has to be downloaded.

**Presets.** 60 built-in looks. Cinematic looks share three rules: few hues that fit together (digital green turns olive or teal), highlights that roll off below white, and colored blacks. Judge them by eye: `RAWLY_GALLERY=<folder> swift test --package-path Packages/RawlyEngine --filter Gallery` renders every preset on the photos in `<folder>/photos` and on skin tones. Changing a built-in preset never changes finished edits, because each edit stores its own values.

**Halation** is a red glow around bright light, as on film without a protective layer. It is an own slider in Effects.

**Better Photo (Beta)** combines Auto, a look for the scene, a cinema crop and a soft light on the subject. It only writes normal settings and is one undo step. The crop comes from `Composer`: Vision finds faces, bodies, animals or what draws attention, then sizes and places are compared. People and animals are never cut; without room the photo keeps its shape. Landscapes prefer 2.39:1, people 1.85:1, upright photos 2:3. Only tilts up to 5 degrees are leveled. A crop made by hand stays. The first six night presets also remove noise.

**Loading the object model** needs a `ProgressManager` that lives as long as the download. With the bridge from `Progress`, Foundation stops the app.

**Video, first step.** One clip with presets, light, color and effects, stored in place like photos, so Photos keeps the original. Every frame runs through `Pipeline.render`; tests compare a frame with a photo. HDR stays HLG with a headroom of 1000/203. Grain moves with every frame. Crop, masks and retouching belong to a still picture and are ignored. Playback computes 1280 pixels, saving uses the full size. Trimming, Apple Log and a timeline follow later.

## Removing people and objects

Taken out in December 2026. LaMa was quick but blurred large gaps, and ObjectClear (3 GB, not for commercial use) still left smears and remains in crowded photos. Clean Up in the Photos app is better, but has no public interface, so Rawly only points to it. Rawly opens the version that Photos edited, so the order is: clean up there first, then edit here.

- Healing and cloning stay for small spots.
- `RetouchSpot.Mode.remove` and `Fill` stay, so photos edited before keep their look. New ones cannot be made.
- The code is no longer in the history, which was put together into one commit.

## Aligning

The crop tool has a second part: frame size, left and right, up and down, and centering the subject. Everything changes `Geometry.crop` only, so the format of the recipe is the same. Near the border, centering makes the frame smaller, to 60 % at most.

## Video

- Crop and trim are part of the recipe (version 5). One crop has to fit the subject in seven moments of the video. Better Video never levels a video, because the camera moves.

## Old-camera effects and Auto

- Grain size, color grain, old lens, light leak and dust are normal sliders. Leaks and dust are sized as parts of the photo, so preview and export match; in videos dust and grain move with every frame.
- The grain pattern changed on 2026-12-28: the old one showed a square grid up close. Edits with grain keep their strength but get the new pattern.
- Auto also sets clarity, dehaze and noise reduction. It never touches sharpness, texture, effects or the crop.

## Leaning buildings

- `UprightDetector` measures the direction of nearly upright edges and looks for the one point where the walls meet. It only answers when at least a quarter of these edges agree. Twelve test photos without buildings reached 19 % at most.
- The button in the crop tool corrects fully. Better Photo corrects 85 %, because completely parallel walls look as if they fell forward.
- Tested with drawn facades only; there was no real photo of a building.

## Sky

- `SkyFinder` picks calm places along the top edge, lets Apple's segmentation model draw the area around them, and keeps areas that lie high, touch the top, and are brighter than the rest or blue. An own flood fill leaked into rocks and water and was dropped.
- Known mistakes: smooth colored areas in drawings, and white water at the top of a photo, can be taken for sky.
- Like tapped objects, the sky needs Apple's model, which the system loads once. It is missing in the simulator.
- Small areas below the horizon are no sky: light clothes in a crowd glowed orange below a sunset. The light on the land follows the chosen sky (85 for stars) until it is set by hand; stored edits keep their value.
- Crops of "Better Photo": attention finds the middle of a building or nothing. `Composer.skyline` looks where the calm sky ends, so towers are kept whole and count as the subject when nothing else is found.

## Occasions

- `Occasion` uses the labels of the system's classifier (at least 25 % sure; it is cautious, the wrong label in the test photos had 9 %) to put two matching looks in front. A wedding at the beach counts as a wedding. The classifier has no label for autumn, rain or parties, so those looks are only in their shelves.
- Suggestions are tried on a small copy of the photo. A look that turns a blue sky gray or gray clouds yellow makes room for a better one, at most three of eight (two of five in Better Photo), so something bold stays. Not in the evening, at night, for portraits and food.

## Slider speed with masks

- Measured on the iPhone 17 Pro Max with a 12 MP photo: 13.8 ms per frame, 22.5 ms with one mask, 23.9 ms with five. With masks that is under 60 frames per second.
- Most of it is the two blurs for sharpness and texture: `clampedToExtent` makes Core Image compute the photo twice. Kernels that clamp by themselves and blur at half size took 25 % less time, but previews matched the export less well (error 0.8 instead of 0.07), so they were not kept. `Benchmarks/masks` and `Gallery/sharpness` measure both sides.

## Crooked photos, background, enlarging

- "Straighten Automatically" looks for leaning walls first and levels the horizon otherwise. "Curved Lines" corrects the bend of a lens by hand, before the perspective. It never leaves empty corners.
- `Recipe.background` holds the subject and what is behind it. It comes last, after all effects, so grain and vignette stay on the subject. HEIC, PNG and TIFF keep transparency, JPEG and edits stored in Photos get white. Another photo never gets it by pasting.
- Enlarging uses Apple's super resolution (`VTFrameProcessor`), not an own model: no license, nothing to ship. It only knows 4x and pieces up to 1920 x 1440, so the photo is cut into overlapping pieces, and 2x is 4x scaled down. The result may have 52 megapixels at most. The system loads the model once. It is an option of the export and has no HDR.
- The pieces are 640 x 480: with 1280 x 960, iOS ended the app for its memory, and the Mac needed 10 s instead of 2 s for 24 megapixels. Measured on the iPhone 17 Pro Max: 12 to 48 megapixels in 11 s.

## Portrait, look of a photo, sky, noise

- Portrait tools use Apple's face points and draw a map for skin, eyes and teeth. They only smooth and brighten, they never change the shape of a face.
- "Copy Look of a Photo" compares brightness and color of both photos and makes a normal preset from it: curve, color grading and saturation. Every step is limited, otherwise a dark photo ruins a bright one.
- Skies are computed, not photos: no license, no file size, any resolution. An own photo works too. The land gets some light of the new sky.
- Pictures for skies and layers are copied into the app's folder, the recipe only holds a name made from the content. A picture that is missing on another device is left out.
- AI noise reduction scales the photo to half its size and lets Apple's super resolution bring the details back. It beats the filter clearly with strong noise (35.7 against 32.8 dB) and is stored in the cache.
- While a slider moves, only the pixels that fit on the screen are computed. Five masks went from 24 to 8 ms per frame on the iPhone 17 Pro Max.
- Removing power lines automatically is not wanted.

## Merging photos

- Photos are compared by local contrast, not brightness, so different exposures match. Empty corners must not count: they matched each other and faked a perfect fit.
- Exposures: every pixel takes the best exposed photos. Whatever moved comes from one photo only. The result keeps highlights above white (HDR).
- Panorama: projection on a cylinder, focal length from the photo. Colors blend wide, details come from the photo whose border is farther away, so nothing looks doubled.
- The result is a new photo. The originals stay as they are.

## Stabilizing and slow motion

- Own stabilizer: nine places in every frame tell moves and turns of the camera from people walking by. A line through the neighbors keeps calm pans. At most a quarter of the picture is cut off; if that is not enough, it follows the camera more closely.
- Slow motion adds frames with Apple's `VTFrameRateConversion` until there are 24 or more per second, but only when saving. If a device cannot do it, each frame stays longer. Faster clips have at most 60 frames per second.

## Layers

- `Recipe.layers`: pictures, text, shapes. Position and size are parts of the cropped photo, so they fit every size. Text uses fonts that iOS and macOS both contain.
- Layers can go behind the subject, which is found once per photo.
- Only the selected layer takes drags and pinches, so a large layer does not block zooming. A tap selects the top layer, another tap the one below.
- Up to five different pictures as layers. More do not stay in memory and would be read again for every frame.
- An edit whose picture is only on another device can be opened but not saved to Photos or exported, otherwise the layer would be missing without a word.
- When enlarging, layers are drawn after the model, so text stays sharp.
- Engine tests run optimized (`-c release`): 7 s instead of minutes.

## Checked with real city photos

- Upright walls: only edges that run on straight for 25 pixels (of 640) count. Before, stones, people and leaves outvoted the walls and no real photo was corrected. Buildings reach a share of 0.35 to 0.54, a set table 0.13. Landscapes have too few such edges. Stronger perspective than the slider allows is corrected as far as possible.
- Crops: without a face, people at the border and groups of more than four are passers-by, not the subject. Every suggestion shows at least half of the subject, so none is empty sky.
- Auto at night: the brightest percent is lifted towards 0.7 stops, so lit buildings are visible. The sky stays black.
- Large removals: gaps up to 2 % of the long edge inside a selection are closed, and it reaches 0.6 % further down. Dark dots left between legs or below wheels were painted on as shadows.
- **What a crop keeps.** Other crops never cut a subject that would fit. Without a clear subject the first crop is 3:2, because what fills the whole photo, such as a cathedral, is not found. A "tower" that begins at the upper border is a cloud or a tree. A cut-out that reaches into a lower corner is a passer-by.
