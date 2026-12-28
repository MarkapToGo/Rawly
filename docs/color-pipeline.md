# Color pipeline

Working space: extended linear Display P3, 16-bit float. "Extended" means that values below 0 and above 1 survive, so wide-gamut colors and HDR are not cut off. Preview and export both call `Pipeline.render`.

## Order

1. **Decode** (`PhotoSource`). RAW: `CIRAWFilter`, version 9 when it works on this system, else the newest older version, `extendedDynamicRangeAmount = 1`. The version is stored in the recipe. Other photos: `CIImage` with `expandToHDR`. The result is rendered into memory once.
2. **Retouching** (`Retoucher`), spot by spot. Only the painted areas are computed and stored as small pictures. Healing adds the smooth difference between the borders of spot and source, so light and color fit.
3. **AI noise reduction** (`Cleaner`): mixes in a clean copy that is computed once. Without it the filter of step 4 stands in.
4. **Noise reduction** in Oklab, luminance and color separately. The radius is 6 full-size pixels.
5. **New sky** (`Sky`), then **portrait tools** (`Portrait`), so all later colors apply to them as well.
6. **Tone and color**, one kernel, in this order: white balance and exposure as channel gains, dehaze, highlights and shadows, brilliance, clarity, contrast, whites, blacks, soft highlight roll-off, vibrance and saturation in Oklab.
7. **Color mixer** in Oklab. Eight hue ranges blend into each other; a table holds the change for every half degree. Nearly gray pixels stay as they are.
8. **Curves** on display brightness (sRGB curve), first red, green and blue, then all channels. The curve is monotone cubic, so it never overshoots. Values above white continue in proportion, so HDR stays.
9. **Color grading** in Oklab: shadows, midtones, highlights and global, each with a color offset and brightness. Blending sets how far the zones overlap, balance moves them.
10. **Texture and sharpening**, on brightness only.
11. **Masks**, all in one pass: every pixel gets the sum of the values of its masks, then noise reduction, tone and color, texture and sharpening run with these amounts. One pass per mask took 32 ms with five masks on the iPhone, and the 48 MP export ran out of memory. Brightness and color ranges read the decoded photo, so moving a slider never changes a mask. Positions belong to the photo before the crop.
12. **HDR to SDR** with `CIToneMapHeadroom`, only for SDR output of an HDR photo.
13. **Geometry**: flip, quarter turns, perspective, straighten, automatic zoom so no empty corner appears, crop.
14. **Bloom, halation, vignette, fade, grain**, relative to the cropped photo.
15. **Background**: transparent, a color or blurred, evenly or by distance.
16. **Layers** (`LayerRenderer`), from the lowest to the top. They blend with values as the eye sees them (gamma 2.2), like other photo apps. Parts brighter than white stay as far as the blend keeps white bright. The crop tool hides them.
17. **Export only**: resize, then conversion to the chosen color space.

An untouched photo passes through without any change.

## Why preview and export agree

- Radii are stored relative to the full photo and scaled with the preview.
- Highlights, shadows, brilliance, clarity and dehaze share one edge-aware brightness map (guided filter). It is computed at no more than 768 pixels in both cases.
- `previewMatchesExport` compares both. Measured on generated images: 0.07 % mean difference.
- Sharpening, texture, grain and noise reduction act on single pixels. They can only be judged at 100 % zoom, where the app uses the full photo.

## Two Core Image traps

- Kernels compiled from one shared source string get mixed up when the graph is optimized. Every kernel is therefore its own library.
- The brightness map must be scaled down by at least half. Without a scaling step Core Image reuses the buffer of the photo and corrupts it.

## Removed areas

Removed people and objects belong to retouching and run at the same place, before all other steps. The stored picture is SDR in Display P3. Like healing it is adapted to the light around the area, and it gets the grain measured there.

## Order of the effects

Old lens, bloom, halation, light leak and dust, then vignette, fade and grain. Grain comes last, so nothing softens it.

## Videos

Every frame is stabilized first (move, turn, enlarge), then it runs through the same steps. Masks, retouching, sky, portrait tools and background are left out. New frames for slow motion are computed from the untouched video, before any color.

## How far the effects go

Grain, grain size, fade, bloom, halation, old lens and dust reach 200, light leak 150, vignette -200...200, clarity and texture -100...200. Up to 100 nothing changed, so older edits and presets look the same. Above 100, grain, bloom, halation and the old lens grow twice as fast. Strong grain also adds a little to black, where multiplying shows nothing.
