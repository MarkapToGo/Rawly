# Rawly

Photo and video editor for iOS, iPadOS and macOS 27. Swift 6, SwiftUI, Core Image, Metal. No third-party packages.

## Commands

- `scripts/build.sh` builds iOS and macOS and runs the engine tests, all in parallel. Run it after every change; it must show no warning.
- `scripts/check-strings.py` lists texts without German translation (after a build).
- `scripts/make-icons.py` draws all app icons (needs `DEVELOPER_DIR`). The files can also be edited in Icon Composer.
- `scripts/pictures.sh` draws the pictures of the GitHub page from `scripts/pictures`.
- `scripts/test-renew.sh` tests the renewal script with stand-ins for Apple's tools.
- After moving the tag `stable`, run `scripts/renew.sh --publish`: the background job uses a copy in `~/Library/Application Support/app.rawly.renew`.
- `RAWLY_BENCH=$PWD/build/samples swift test --package-path Packages/RawlyEngine --filter Benchmarks` writes sample photos and measures a 48 MP RAW file.
- Engine tests on iOS: in `Packages/RawlyEngine`, `xcodebuild test -scheme RawlyEngine -destination 'platform=iOS Simulator,name=…'`.
- Set `DEVELOPER_DIR` when `xcode-select` points to the command line tools. `scripts/xcode.sh` does this.

Debug builds accept `-openFile <path> -recipeFile <path> -tool presets|light|color|detail|effects|masks|retouch|layers|crop -spot <x,y> -mask <kind,kind> -maskExposure <value> -page curves|mixer|grading -background transparent|color|blur|depth -sky clouds|golden|sunset|storm|stars -layers <photo> -merge exposures|panorama -files <path:path> -portrait YES -align YES -center YES -copyLook <photo> -auto YES -upright YES -look <preset id> -select YES -split YES -zoom <factor> -sheet export|settings|history`. `-icon <file name>` changes the app icon. `-sheet history` replaces the versions of the opened photo, so use it only with sample files. `-photosTest <path>`, `-batchTest <path>` and `-videoTest <path>` add photos or videos to the library and edit them: use them only in a simulator.

## Architecture

- `Packages/RawlyEngine`: recipe, migrations, undo, decoding, pipeline, export, drafts. No UI code.
- `Rawly/Video`: editor for one video. `VideoRenderer` in the engine runs `Pipeline.render` for every frame.
- `Rawly/Library`: PhotoKit. `Rawly/Editor`: `EditorModel`, canvas, controls. `Rawly/Settings`.
- `CompactEditorView` is iPhone, `WideEditorView` is Mac and iPad. Both use `PhotoCanvas` and `EditorModel`.
- The app target isolates everything to the main actor by default. Closures that PhotoKit calls on other threads need `@Sendable`.

## Rules

- Originals are only read. Every edit is a `Recipe`.
- Never rename a raw value of `Adjustment` or a stored key without a migration and a test with the old text.
- Preview and export both use `Pipeline.render`. Describe changes of the order in `docs/color-pipeline.md`.
- Each kernel is its own library: start it with `// ---` in `Kernels.swift`.
- Adjustment data for Photos must stay within `RecipeCoder.photosLimit`, otherwise the app crashes.
- Check APIs in the SDK headers. Never invent one.
- No placeholder features. Every text needs English and German.
- Never commit signing data, a team ID or personal photos. `Config/Local.xcconfig` stays local.
- Only the commit tagged `stable` reaches the devices.
- Note decisions in `docs/decisions.md`.
