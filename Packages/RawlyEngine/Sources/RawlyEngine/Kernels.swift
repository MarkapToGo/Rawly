import CoreImage
import simd

/// Core Image kernels, compiled from source on first use so no extra Metal toolchain is needed to build the app.
/// All colors are extended linear Display P3. `L` is stops above or below middle gray.
enum Kernels {
    static let all: [String: CIKernel] = {
        do {
            // One library per kernel: Core Image confuses kernels that share a source string.
            let parts = source.components(separatedBy: "// ---")
            let kernels = try parts.dropFirst().flatMap { try CIKernel.kernels(withMetalString: parts[0] + "extern \"C\" {" + $0 + "}") }
            return Dictionary(uniqueKeysWithValues: kernels.map { ($0.name, $0) })
        } catch {
            fatalError("Rawly kernels do not compile: \(error)")
        }
    }()

    static func color(_ name: String, _ extent: CGRect, _ arguments: [Any]) -> CIImage {
        guard let kernel = all[name] as? CIColorKernel, let image = kernel.apply(extent: extent, arguments: arguments)
        else { fatalError("Kernel \(name) is missing or has wrong arguments") }
        return image
    }

    /// A kernel with a one-line lookup table as second input.
    static func lookup(_ name: String, _ image: CIImage, _ table: CIImage) -> CIImage {
        guard let kernel = all[name],
              let output = kernel.apply(extent: image.extent, roiCallback: { index, r in index == 0 ? r : table.extent }, arguments: [image, table])
        else { fatalError("Kernel \(name) is missing or has wrong arguments") }
        return output
    }

    static func general(_ name: String, _ extent: CGRect, reach: CGFloat, _ arguments: [Any]) -> CIImage {
        guard let kernel = all[name],
              let image = kernel.apply(extent: extent, roiCallback: { _, r in r.insetBy(dx: -reach, dy: -reach) }, arguments: arguments)
        else { fatalError("Kernel \(name) is missing or has wrong arguments") }
        return image
    }

    // MARK: Linear Display P3 to the cone response of Oklab

    private static func toXYZ(red: SIMD2<Double>, green: SIMD2<Double>, blue: SIMD2<Double>) -> simd_double3x3 {
        func xyz(_ c: SIMD2<Double>) -> SIMD3<Double> { SIMD3(c.x / c.y, 1, (1 - c.x - c.y) / c.y) }
        let m = simd_double3x3(columns: (xyz(red), xyz(green), xyz(blue)))
        return m * simd_double3x3(diagonal: m.inverse * xyz([0.3127, 0.3290]))
    }

    static let toLMS: simd_double3x3 = {
        let p3 = toXYZ(red: [0.68, 0.32], green: [0.265, 0.69], blue: [0.15, 0.06])
        let sRGB = toXYZ(red: [0.64, 0.33], green: [0.3, 0.6], blue: [0.15, 0.06])
        let oklab = simd_double3x3(rows: [[0.4122214708, 0.5363325363, 0.0514459929],
                                          [0.2119034982, 0.6806995451, 0.1073969566],
                                          [0.0883024619, 0.2817188376, 0.6299787005]])
        return oklab * sRGB.inverse * p3
    }()

    private static func metal(_ m: simd_double3x3) -> String {
        "float3x3(" + (0..<3).map { "float3(\(m[$0].x), \(m[$0].y), \(m[$0].z))" }.joined(separator: ", ") + ")"
    }

    private static let source = """
    #include <CoreImage/CoreImage.h>
    using namespace metal;

    constant float3 kLuma = float3(0.22897, 0.69174, 0.07929);
    constant float3x3 kToLMS = \(metal(toLMS));
    constant float3x3 kFromLMS = \(metal(toLMS.inverse));
    constant float3x3 kToLab = float3x3(float3(0.2104542553, 1.9779984951, 0.0259040371), float3(0.7936177850, -2.4285922050, 0.7827717662), float3(-0.0040720468, 0.4505937099, -0.8086757660));
    constant float3x3 kFromLab = float3x3(float3(1.0, 1.0, 1.0), float3(0.3963377774, -0.1055613458, -0.0894841775), float3(0.2158037573, -0.0638541728, -1.2914855480));

    static float luma(float3 c) { return dot(c, kLuma); }
    static float stops(float y) { return log2(max(y, 1e-5) / 0.18); }
    static float3 toLab(float3 c) { float3 l = kToLMS * c; return kToLab * (sign(l) * pow(abs(l), 1.0 / 3.0)); }
    static float3 fromLab(float3 c) { float3 l = kFromLab * c; return kFromLMS * (l * l * l); }
    static float hash(float2 p) { float3 q = fract(float3(p.xyx) * 0.1031); q += dot(q, q.yzx + 33.33); return fract((q.x + q.y) * q.z); }
    static float valueNoise(float2 p) {
        float2 i = floor(p), f = fract(p); f = f * f * (3.0 - 2.0 * f);
        return mix(mix(hash(i), hash(i + float2(1, 0)), f.x), mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), f.x), f.y) - 0.5;
    }

    // Grain without a visible grid: two layers, turned by angles that never line up with the pixels or with each other.
    static float grainNoise(float2 p) {
        float2 a = float2(p.x * 0.8290 + p.y * 0.5592, p.y * 0.8290 - p.x * 0.5592);
        float2 b = float2(p.x * 0.3420 - p.y * 0.9397, p.y * 0.3420 + p.x * 0.9397) * 1.37 + 31.7;
        float2 c = float2(p.x * 0.9703 - p.y * 0.2419, p.y * 0.9703 + p.x * 0.2419) * 2.31 + 73.1;
        return valueNoise(a) * 0.85 + valueNoise(b) * 0.75 + valueNoise(c) * 0.55;
    }

    static float3 toned(float3 c, float3 g, float4 light, float4 mid, float4 color) {
        if (mid.w > 0.0) {
            float veil = min(mid.w * 0.75 * g.b, 0.85);
            c = (c - veil) / (1.0 - veil);
        } else if (mid.w < 0.0) {
            c = mix(c, float3(0.75), -mid.w * 0.4);
        }
        float l0 = stops(luma(c)), base = g.r * l0 + g.g;
        float high = smoothstep(0.0, 2.2, base), low = 1.0 - smoothstep(-5.0, 0.0, base);
        float l = l0;
        l += light.x * 1.2 * high + light.y * 1.6 * low;
        l += mid.y * (0.7 * low - 0.45 * high);
        l += (l0 - base) * exp(-base * base / 6.0) * (mid.z * 0.8 + mid.y * 0.25);
        l += mid.x * 0.5 * l * exp(-l * l / 8.0);
        l += light.z * 0.8 * smoothstep(0.8, 2.5, l);
        l += light.w * 1.5 * (1.0 - smoothstep(-6.0, -1.5, l));
        c *= exp2(l - l0);

        if (color.z > 0.0) {
            float m = color.w, k = 0.7 * m, top = max(c.r, max(c.g, c.b));
            if (top > k) {
                float rolled = k + (m - k) * (1.0 - exp(-(top - k) / (m - k)));
                c *= mix(1.0, rolled / top, color.z);
            }
        }
        if (color.x != 0.0 || color.y != 0.0) {
            float3 lab = toLab(c);
            float chroma = length(lab.yz);
            float skin = chroma > 1e-4 ? smoothstep(0.75, 0.97, dot(lab.yz / chroma, normalize(float2(0.6, 0.8)))) : 0.0;
            float muted = 1.0 - smoothstep(0.03, 0.25, chroma);
            float vibrance = color.x * (color.x > 0.0 ? muted * (1.0 - 0.6 * skin) : 0.4 + 0.4 * muted);
            lab.yz *= max((1.0 + color.y) * (1.0 + vibrance), 0.0);
            c = fromLab(lab);
        }
        return c;
    }

    // The input goes on past the border, and Core Image does not cut the result by itself.
    static bool inside(float4 box, float2 p) { return all(p >= box.xy) && all(p <= box.xy + box.zw); }

    static float4 denoised(coreimage::sampler src, float2 amount, float radius, float2 p) {
        float4 s = src.sample(src.transform(p));
        float3 lab = toLab(max(s.rgb, 0.0));
        float ls = 0.004 + 0.05 * amount.x, cs = 0.01 + 0.12 * amount.y;
        float lSum = lab.x, lWeight = 1.0, cWeight = 1.0;
        float2 cSum = lab.yz;
        for (int i = 0; i < 20; i++) {
            float r = radius * sqrt((float(i) + 0.5) / 20.0), a = float(i) * 2.3999632;
            float3 n = toLab(max(src.sample(src.transform(p + float2(cos(a), sin(a)) * r)).rgb, 0.0));
            float dl = n.x - lab.x, dc = length(n.yz - lab.yz);
            float fall = exp(-r * r / (radius * radius));
            float wl = fall * exp(-dl * dl / (2.0 * ls * ls));
            float wc = fall * exp(-dl * dl / 0.02 - dc * dc / (2.0 * cs * cs));
            lSum += n.x * wl; lWeight += wl; cSum += n.yz * wc; cWeight += wc;
        }
        lab.x = mix(lab.x, lSum / lWeight, amount.x);
        lab.yz = mix(lab.yz, cSum / cWeight, amount.y);
        return float4(fromLab(lab), s.a);
    }

    static float4 detailed(float4 s, float4 fine, float4 wide, float2 amount) {
        float g = sqrt(max(luma(s.rgb), 0.0));
        float df = g - sqrt(max(luma(fine.rgb), 0.0)), dw = g - sqrt(max(luma(wide.rgb), 0.0));
        float edge = smoothstep(0.002, 0.012, abs(df));
        float add = clamp(df * edge * amount.x * 1.8, -0.12, 0.12) + clamp(dw, -0.08, 0.08) * amount.y * 0.9;
        float target = max(g + add, 0.0);
        return float4(g > 1e-4 ? s.rgb * (target * target) / (g * g) : s.rgb, s.a);
    }

    // Guided filter, step 1: statistics of the balanced photo.
    // ---
    [[ stitchable ]] float4 guideStats(coreimage::sample_t s, float3 gains) {
        float3 c = max(s.rgb * gains, 0.0);
        float l = clamp(stops(luma(c)), -9.0, 5.0);
        return float4(l, l * l, clamp(min(c.r, min(c.g, c.b)), 0.0, 1.0), 1.0);
    }
    // Step 2: edge-aware line per pixel. Flat areas give a = 0, edges a = 1.
    // ---
    [[ stitchable ]] float4 guideLine(coreimage::sample_t s) {
        float variance = max(s.g - s.r * s.r, 0.0);
        float a = variance / (variance + 0.25);
        return float4(a, s.r * (1.0 - a), s.b, 1.0);
    }

    // light: highlights, shadows, whites, blacks. mid: contrast, brilliance, clarity, dehaze.
    // color: vibrance, saturation, shoulder strength, headroom.
    // ---
    [[ stitchable ]] float4 tone(coreimage::sample_t s, coreimage::sample_t g, float3 gains, float4 light, float4 mid, float4 color) {
        return float4(toned(s.rgb * gains, g.rgb, light, mid, color), s.a);
    }

    // ---
    // Color mixer. The table holds hue, saturation and luminance changes for every half degree.
    [[ stitchable ]] float4 mixer(coreimage::sampler src, coreimage::sampler table, coreimage::destination dest) {
        float4 s = src.sample(src.transform(dest.coord()));
        float3 lab = toLab(s.rgb);
        float chroma = length(lab.yz);
        if (chroma < 1e-4) { return s; }
        float hue = atan2(lab.z, lab.y) * 57.2957795;
        hue = hue < 0.0 ? hue + 360.0 : hue;
        float3 v = table.sample(table.transform(float2(clamp(hue * 2.0 + 0.5, 0.5, 719.5), 0.5))).rgb;
        // Gray has no reliable hue and stays as it is.
        float sure = smoothstep(0.01, 0.05, chroma);
        float angle = v.r * sure * 0.5236, c = cos(angle), n = sin(angle);
        float2 ab = float2(lab.y * c - lab.z * n, lab.y * n + lab.z * c) * max(1.0 + v.g * sure, 0.0);
        return float4(fromLab(float3(lab.x * (1.0 + 0.3 * v.b * sure * smoothstep(0.0, 0.15, chroma)), ab)), s.a);
    }

    // ---
    [[ stitchable ]] float4 curves(coreimage::sampler src, coreimage::sampler table, coreimage::destination dest) {
        float4 s = src.sample(src.transform(dest.coord()));
        float3 out;
        for (int i = 0; i < 3; i++) {
            float v = max(s[i], 0.0), e = v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1.0 / 2.4) - 0.055;
            float t = table.sample(table.transform(float2(min(e, 1.0) * 1023.0 + 0.5, 0.5)))[i];
            float d = t <= 0.04045 ? t / 12.92 : pow((t + 0.055) / 1.055, 2.4);
            out[i] = s[i] < 0.0 ? s[i] + d : (v > 1.0 ? d * v : d);
        }
        // Empty pixels around the photo stay empty, even with raised blacks.
        return float4(out * s.a, s.a);
    }

    // ---
    // Each wheel: color offset in Oklab and brightness. range: blending, balance.
    [[ stitchable ]] float4 grading(coreimage::sample_t s, float3 shadows, float3 mids, float3 highs, float3 all, float2 range) {
        float3 lab = toLab(s.rgb);
        float l = clamp(lab.x, 0.0, 1.0), width = 0.12 + 0.33 * range.x, shift = -0.2 * range.y;
        float low = 1.0 - smoothstep(0.35 + shift - width, 0.35 + shift + width, l);
        float high = smoothstep(0.68 + shift - width, 0.68 + shift + width, l) * (1.0 - low);
        float3 v = shadows * low + highs * high + mids * (1.0 - low - high) + all;
        lab.yz += v.xy * smoothstep(0.0, 0.2, lab.x);
        // Brightness bends the tones, black and white stay in place.
        lab.x += v.z * 0.35 * l * (1.0 - l) * 1.6;
        return float4(fromLab(lab), s.a);
    }

    // ---
    // Masks: one number per pixel, 0 leaves the photo alone.
    [[ stitchable ]] float4 maskLinear(float2 from, float2 to, coreimage::destination dest) {
        float2 d = to - from;
        float m = 1.0 - smoothstep(0.0, 1.0, dot(dest.coord() - from, d) / max(dot(d, d), 1e-6));
        return float4(m, m, m, 1.0);
    }

    // ---
    [[ stitchable ]] float4 maskRadial(float2 center, float2 radii, float angle, float feather, coreimage::destination dest) {
        float2 p = dest.coord() - center;
        float c = cos(angle), n = sin(angle);
        float d = length(float2(p.x * c + p.y * n, p.y * c - p.x * n) / max(radii, 1e-3));
        float m = 1.0 - smoothstep(1.0 - max(feather, 0.002), 1.0, d);
        return float4(m, m, m, 1.0);
    }

    // ---
    // range: low, high, softness
    [[ stitchable ]] float4 maskLuminance(coreimage::sample_t s, float3 range) {
        float l = clamp(toLab(s.rgb).x, 0.0, 1.0), soft = max(range.z, 0.004);
        float m = (range.x <= 0.0 ? 1.0 : smoothstep(range.x - soft, range.x, l)) * (range.y >= 1.0 ? 1.0 : 1.0 - smoothstep(range.y, range.y + soft, l));
        return float4(m, m, m, 1.0);
    }

    // ---
    // reference in Oklab. range: tolerance, softness
    [[ stitchable ]] float4 maskColor(coreimage::sample_t s, float3 reference, float2 range) {
        float d = length((toLab(s.rgb) - reference) * float3(0.35, 1.0, 1.0));
        float m = 1.0 - smoothstep(range.x, range.x + max(range.y, 0.004), d);
        return float4(m, m, m, 1.0);
    }

    // ---
    // mode: 0 add, 1 subtract, 2 intersect
    [[ stitchable ]] float4 maskCombine(coreimage::sample_t a, coreimage::sample_t b, float mode, float inverted) {
        float n = inverted > 0.5 ? 1.0 - b.r : b.r;
        float m = mode < 0.5 ? max(a.r, n) : mode < 1.5 ? a.r * (1.0 - n) : a.r * n;
        return float4(m, m, m, 1.0);
    }

    // ---
    [[ stitchable ]] float4 maskInvert(coreimage::sample_t a) { float m = 1.0 - a.r; return float4(m, m, m, 1.0); }

    // ---
    // Adds the values of one mask to the sum of all masks.
    [[ stitchable ]] float4 maskAdd(coreimage::sample_t sum, coreimage::sample_t m, float4 values) { return sum + values * m.r; }

    // ---
    // Masks change each pixel by its own amount. gains: stops for red, green, blue.
    [[ stitchable ]] float4 localGain(coreimage::sample_t s, coreimage::sample_t gains) { return float4(s.rgb * exp2(gains.rgb), s.a); }

    // ---
    // color: vibrance, saturation, exposure
    [[ stitchable ]] float4 localTone(coreimage::sample_t s, coreimage::sample_t g, coreimage::sample_t light, coreimage::sample_t mid, coreimage::sample_t color, float headroom) {
        float4 l = clamp(light, -1.0, 1.0), m = clamp(mid, -1.0, 1.0), c = clamp(color, -1.0, 1.0);
        float push = min(max(color.z, 0.0) + max(l.z, 0.0) + max(m.x, 0.0) + max(l.x, 0.0), 1.0);
        return float4(toned(s.rgb, g.rgb, l, m, float4(c.xy, push, headroom)), s.a);
    }

    // ---
    // extra: sharpening, texture, luminance noise, color noise
    [[ stitchable ]] float4 localDetail(coreimage::sample_t s, coreimage::sample_t fine, coreimage::sample_t wide, coreimage::sample_t extra) {
        return detailed(s, fine, wide, clamp(extra.xy, -1.0, 1.0));
    }

    // ---
    [[ stitchable ]] float4 localDenoise(coreimage::sampler src, coreimage::sampler extra, float radius, float4 box, coreimage::destination dest) {
        if (!inside(box, dest.coord())) return float4(0.0);
        float2 amount = clamp(extra.sample(extra.transform(dest.coord())).zw, 0.0, 1.0);
        if (amount.x + amount.y <= 0.0) { return src.sample(src.transform(dest.coord())); }
        return denoised(src, amount, radius, dest.coord());
    }

    // ---
    // Healing, step 1: difference between photo and source around the spot. Alpha counts the known pixels.
    [[ stitchable ]] float4 healDifference(coreimage::sample_t photo, coreimage::sample_t source, coreimage::sample_t m) {
        float known = m.r < 0.004 ? 1.0 : 0.0;
        return float4((photo.rgb - source.rgb) * known, known);
    }

    // ---
    // Step 2: fills the spot from its border, from wide to narrow blurs.
    [[ stitchable ]] float4 healFill(coreimage::sample_t wide, coreimage::sample_t narrow, float isFirst) {
        float3 own = narrow.rgb / max(narrow.a, 1e-5);
        float sure = isFirst > 0.5 ? 1.0 : smoothstep(0.02, 0.35, narrow.a);
        return float4(mix(wide.rgb, own, sure), 1.0);
    }

    // ---
    [[ stitchable ]] float4 healBlend(coreimage::sample_t photo, coreimage::sample_t source, coreimage::sample_t change, coreimage::sample_t m, float2 amount) {
        float3 c = source.rgb + change.rgb * amount.x;
        // A spot never gets darker than black.
        c = mix(c, max(c, 0.0), step(0.0, source.rgb));
        return float4(mix(photo.rgb, c, clamp(m.r * amount.y, 0.0, 1.0)), photo.a);
    }

    // ---
    [[ stitchable ]] float4 matteUnion(coreimage::sample_t a, coreimage::sample_t b) { return float4(float3(max(a.r, b.r)), 1.0); }

    // ---
    // Where something is removed, without what stays.
    [[ stitchable ]] float4 matteHole(coreimage::sample_t gone, coreimage::sample_t kept) { return float4(float3(smoothstep(0.2, 0.6, gone.r) * (1.0 - smoothstep(0.3, 0.7, kept.r))), 1.0); }

    // ---
    [[ stitchable ]] float4 matteBlend(coreimage::sample_t a, coreimage::sample_t b, coreimage::sample_t m) { return float4(mix(a.rgb, b.rgb, clamp(m.r, 0.0, 1.0)), 1.0); }

    // ---
    // Fine structure outside (x, weight y) and inside (z, weight w). The root keeps a few strong edges from counting as grain. Relative to brightness.
    [[ stitchable ]] float4 grainAmount(coreimage::sample_t s, coreimage::sample_t smooth, coreimage::sample_t m) {
        float base = max(luma(smooth.rgb), 0.0), fine = sqrt(abs(luma(s.rgb) - base) / (sqrt(base) + 0.02));
        float outside = m.r < 0.004 ? 1.0 : 0.0, inside = m.r > 0.9 ? 1.0 : 0.0;
        return float4(fine * outside, outside, fine * inside, inside);
    }

    // ---
    [[ stitchable ]] float4 grainFill(coreimage::sample_t s, float strength, float size, coreimage::destination dest) {
        float2 p = floor(dest.coord()), q = dest.coord() / size;
        float2 i = floor(q), f = fract(q);
        // Fine noise, and in large photos also coarser one in the size of the missing detail.
        float fine = hash(p) + hash(p + 71.3) - 1.0;
        float2 u = f * f * (3.0 - 2.0 * f);
        float coarse = mix(mix(hash(i + 17.0), hash(i + float2(18.0, 17.0)), u.x), mix(hash(i + float2(17.0, 18.0)), hash(i + 18.0), u.x), u.y) * 2.0 - 1.0;
        float noise = size > 1.01 ? fine * 0.9 + coarse * 2.0 : fine * 2.4;
        return float4(s.rgb + noise * strength * (sqrt(max(luma(s.rgb), 0.0)) + 0.02), s.a);
    }

    // ---
    [[ stitchable ]] float4 maskOverlay(coreimage::sample_t s, coreimage::sample_t m) {
        return float4(mix(s.rgb, float3(0.85, 0.03, 0.04) * (0.35 + 0.65 * clamp(luma(s.rgb), 0.0, 1.0)), 0.6 * clamp(m.r, 0.0, 1.0)) * s.a, s.a);
    }

    // Edge-preserving noise reduction: luminance and color separately.
    // ---
    [[ stitchable ]] float4 denoise(coreimage::sampler src, float2 amount, float radius, float4 box, coreimage::destination dest) {
        if (!inside(box, dest.coord())) return float4(0.0);
        return denoised(src, amount, radius, dest.coord());
    }

    // Sharpening and texture work on brightness only, so no color fringes appear.
    // ---
    [[ stitchable ]] float4 detail(coreimage::sample_t s, coreimage::sample_t fine, coreimage::sample_t wide, float2 amount) {
        return detailed(s, fine, wide, amount);
    }

    // ---
    [[ stitchable ]] float4 withoutSubject(coreimage::sample_t s, coreimage::sample_t m) { return s * (1.0 - smoothstep(0.02, 0.6, m.r)); }

    // ---
    // Alpha says how much background was near. Far inside the subject there is none, but nobody sees that.
    [[ stitchable ]] float4 filled(coreimage::sample_t around, coreimage::sample_t s) { return around.a > 0.0005 ? float4(around.rgb / around.a, 1.0) * s.a : s; }

    // ---
    [[ stitchable ]] float4 cutOut(coreimage::sample_t s, coreimage::sample_t m, coreimage::sample_t behind) {
        // The outermost, half transparent rim still has the color of the old background.
        return mix(behind, s, smoothstep(0.15, 0.95, m.r));
    }

    // ---
    // A computed sky. `place`: middle, horizon, width, height. `look`: cover, stars, direction, position.
    static float cloudNoise(float2 p) {
        float v = 0.0, a = 0.5;
        for (int i = 0; i < 7; i++) { v += a * valueNoise(p); p = float2(p.x * 1.62 + p.y * 1.18, p.y * 1.62 - p.x * 1.18) + 17.3; a *= 0.52; }
        return v + 0.5;
    }
    [[ stitchable ]] float4 sky(float4 place, float3 zenith, float3 horizon, float3 lit, float3 shade, float3 sun, float4 look, coreimage::destination dest) {
        float2 q = float2((dest.coord().x - place.x) / place.z * look.z, max((dest.coord().y - place.y) / place.w, 0.0));
        float3 c = mix(horizon, zenith, pow(smoothstep(0.0, 1.05, q.y), 0.62));
        float glow = exp(-length((q - float2(0.22, 0.02)) * float2(1.6, 2.6)) * 2.4);
        c += sun * glow;
        if (look.y > 0.0) {
            float2 g = q * float2(place.z / place.w, 1.0) * 150.0, cell = floor(g);
            float r = hash(cell + 3.7), size = mix(0.05, 0.16, pow(hash(cell + 9.1), 6.0));
            float2 spot = float2(hash(cell + 1.3), hash(cell + 5.9)) * 0.6 + 0.2;
            float star = smoothstep(size, size * 0.3, distance(fract(g), spot)) * step(0.86, r) * (0.25 + 0.75 * hash(cell + 2.2));
            float band = exp(-pow((q.y - 0.55 - q.x * 0.7) * 3.2, 2.0)) * (0.5 + cloudNoise(q * float2(5.0, 6.0) + 40.0));
            c += (star * float3(0.85, 0.9, 1.0) + band * float3(0.045, 0.05, 0.075)) * look.y * smoothstep(0.0, 0.3, q.y);
        }
        // Clouds lie on a flat ceiling: far away, at the horizon, they get smaller and closer.
        float depth = 1.0 / (q.y * 1.25 + 0.2);
        float2 p = float2(q.x * depth * 2.1 * min(place.z / place.w, 2.2) * 0.6 + look.w * 3.0, depth * 1.7 + 11.0);
        float2 warp = float2(cloudNoise(p * 0.7 + 5.2), cloudNoise(p * 0.7 + 31.7)) - 0.5;
        p += warp * 1.1;
        float n = cloudNoise(p), cover = 0.53 - look.x * 0.75;
        float d = smoothstep(cover, cover + 0.2, n);
        // Seen against the light a little further, a cloud is bright at its edge and dark inside.
        float thick = smoothstep(cover + 0.02, cover + 0.42, cloudNoise(p + float2(0.16, 0.2)));
        float3 cloud = mix(lit, shade, clamp(thick * 0.95 + (n - cover) * 0.5 - 0.1, 0.0, 1.0)) + sun * glow * 0.6;
        float far = smoothstep(0.0, 0.22, q.y);
        c = mix(c, mix(horizon, cloud, 0.35 + 0.65 * far), d * (0.25 + 0.7 * far));
        return float4(c, 1.0);
    }

    // ---
    // Takes the difference between the photo and its clean copy away. Retouched places have no such noise and stay.
    [[ stitchable ]] float4 cleaned(coreimage::sample_t s, coreimage::sample_t photo, coreimage::sample_t clean, float amount) {
        float3 change = abs(s.rgb - photo.rgb);
        float same = 1.0 - smoothstep(0.002, 0.012, max(change.r, max(change.g, change.b)));
        // The copy ends at white, brighter light has no visible noise.
        float3 noise = clean.rgb - min(photo.rgb, 1.0);
        float bright = max(photo.r, max(photo.g, photo.b));
        return float4(max(s.rgb + noise * amount * same * (1.0 - smoothstep(0.95, 1.05, bright)), min(s.rgb, 0.0)), s.a);
    }

    // ---
    // Lines and edges of a photo on middle gray, without its brightness.
    [[ stitchable ]] float4 drawing(coreimage::sample_t s, coreimage::sample_t around) {
        if (s.a < 0.99) { return float4(0.5, 0.5, 0.5, 1.0); }
        float v = clamp(0.5 + 0.22 * (log2(max(luma(s.rgb), 0.002)) - log2(max(luma(around.rgb) / max(around.a, 1e-3), 0.002))), 0.0, 1.0);
        return float4(v, v, v, 1.0);
    }

    // ---
    [[ stitchable ]] float4 addAll(coreimage::sample_t a, coreimage::sample_t b) { return a + b; }

    // ---
    [[ stitchable ]] float4 divided(coreimage::sample_t s) { return s.a > 1e-6 ? float4(s.rgb / s.a, 1.0) : float4(0.0, 0.0, 0.0, 1.0); }

    // ---
    // One exposure for `Merger`: rgb times weight, and the weight. `v`: gain, brightest value, is the reference, brightest value of the reference.
    [[ stitchable ]] float4 exposure(coreimage::sample_t s, coreimage::sample_t soft, coreimage::sample_t reference, float4 v) {
        if (s.a < 0.99) { return float4(0.0); }
        float top = max(soft.r, max(soft.g, soft.b)) / v.y, peak = max(s.r, max(s.g, s.b)) / v.y;
        // More light means less noise, until it burns out.
        float w = (1.0 - smoothstep(0.7, 0.97, max(top, peak))) / max(v.x, 1e-3);
        if (v.z < 0.5) {
            // Something moved: here only the reference counts. Where that is burnt out or black it cannot tell.
            float r = max(luma(reference.rgb), 1e-4), o = max(luma(soft.rgb) * v.x, 1e-4), burnt = max(reference.r, max(reference.g, reference.b)) / v.w;
            float reliable = smoothstep(0.004, 0.02, r) * (1.0 - smoothstep(0.75, 0.95, burnt)) * (1.0 - smoothstep(0.75, 0.95, top));
            w *= 1.0 - smoothstep(0.22, 0.5, abs(log2(o / r))) * reliable;
            // Burnt out everywhere: the darkest photo wins.
            w += 2e-3 * v.x * step(1.0, v.x);
        } else { w += 5e-4; }
        return float4(s.rgb * v.x * w, w);
    }

    // ---
    // A flat photo on a cylinder around the camera. `p`: middle of the photo, middle of the result, focal length in pixels.
    [[ stitchable ]] float4 cylinder(coreimage::sampler src, float4 p, float2 size, coreimage::destination dest) {
        float a = (dest.coord().x - p.z) / p.w;
        float2 q = float2(p.x + tan(a) * p.w, p.y + (dest.coord().y - p.y) / cos(a));
        if (q.x < 0.5 || q.y < 0.5 || q.x > size.x - 0.5 || q.y > size.y - 0.5) { return float4(0.0); }
        return float4(src.sample(src.transform(q)).rgb, 1.0);
    }

    // ---
    // Alpha becomes the distance to the border, 0...1.
    [[ stitchable ]] float4 edgeWeight(coreimage::sample_t s, float2 size, float gain, coreimage::destination dest) {
        float2 d = min(dest.coord(), size - dest.coord()) / (min(size.x, size.y) * 0.5);
        float w = s.a > 0.99 ? clamp(min(d.x, d.y * 3.0), 0.002, 1.0) : 0.0;
        return float4(s.rgb * gain * w, w);
    }

    // ---
    // `fine` 1: what differs from the blurred photo, with a sharp border. 0: the blurred photo with a wide border.
    [[ stitchable ]] float4 panoramaPart(coreimage::sample_t s, coreimage::sample_t blurred, float fine) {
        if (s.a < 0.0005) { return float4(0.0); }
        float3 c = s.rgb / s.a, wide = blurred.a > 1e-5 ? blurred.rgb / blurred.a : c;
        return fine > 0.5 ? float4(c - wide, s.a) : float4(wide * s.a, s.a);
    }

    // ---
    // The photo whose border is farther away wins, with a narrow change in between.
    [[ stitchable ]] float4 nearest(coreimage::sample_t a, coreimage::sample_t b) { return float4(mix(a.rgb, b.rgb, smoothstep(-0.015, 0.015, b.a - a.a) * step(1e-5, b.a)), max(a.a, b.a)); }

    // ---
    // Blends like other photo apps: with values as the eye sees them. Brighter than white is added back, as far as the blend keeps white bright.
    static float3 seen(float3 c) { return sign(c) * pow(abs(c), float3(1.0 / 2.2)); }
    static float3 light(float3 c) { return sign(c) * pow(abs(c), float3(2.2)); }
    static float gray(float3 c) { return dot(c, float3(0.299, 0.587, 0.114)); }
    static float3 withGray(float3 c, float l) {
        c += l - gray(c);
        float low = min(c.r, min(c.g, c.b)), high = max(c.r, max(c.g, c.b));
        if (low < 0.0) { c = l + (c - l) * l / max(l - low, 1e-5); }
        if (high > 1.0) { c = l + (c - l) * (1.0 - l) / max(high - l, 1e-5); }
        return c;
    }
    [[ stitchable ]] float4 layer(coreimage::sample_t below, coreimage::sample_t above, float2 how) {
        float as = clamp(above.a * how.y, 0.0, 1.0), ab = below.a;
        if (as <= 0.0) { return below; }
        float3 under = ab > 0.0 ? below.rgb / ab : float3(0.0), extra = max(under - 1.0, 0.0);
        float3 b = seen(under - extra), s = seen(above.rgb / above.a), m = s;
        int mode = int(how.x + 0.5);
        if (mode == 1) { m = b * s; }
        else if (mode == 2) { m = b + s - b * s; }
        else if (mode == 3) { m = mix(2.0 * b * s, 1.0 - 2.0 * (1.0 - b) * (1.0 - s), step(0.5, b)); }
        else if (mode == 4) {
            float3 d = mix(((16.0 * b - 12.0) * b + 4.0) * b, sqrt(max(b, 0.0)), step(0.25, b));
            m = mix(b - (1.0 - 2.0 * s) * b * (1.0 - b), b + (2.0 * s - 1.0) * (d - b), step(0.5, s));
        }
        else if (mode == 5) { m = min(b, s); }
        else if (mode == 6) { m = max(b, s); }
        else if (mode == 7) { m = withGray(s, gray(b)); }
        else if (mode == 8) { m = withGray(b, gray(s)); }
        float a = as + ab * (1.0 - as);
        float3 c = (s * as * (1.0 - ab) + b * ab * (1.0 - as) + m * as * ab) / a;
        float3 kept = mode == 0 ? float3(0.0) : clamp(light(m) / max(light(b), 1e-4), 0.0, 1.0);
        return float4((light(c) + extra * mix(float3(1.0), kept, as)) * a, a);
    }

    // ---
    [[ stitchable ]] float4 panoramaSum(coreimage::sample_t wide, coreimage::sample_t fine) {
        if (wide.a < 1e-4) { return float4(0.0); }
        return float4(max(wide.rgb / wide.a + (fine.rgb), 0.0), 1.0);
    }

    // ---
    [[ stitchable ]] float4 onlySky(coreimage::sample_t s, coreimage::sample_t m) { return float4(s.rgb, 1.0) * m.r; }

    // ---
    // `old`: the old sky, spread a little over its border. Its alpha says how near it is.
    [[ stitchable ]] float4 newSky(coreimage::sample_t s, coreimage::sample_t sky, coreimage::sample_t m, coreimage::sample_t old, float3 light, float2 amount) {
        float a = smoothstep(0.12, 0.88, m.r);
        // Next to the border everything as bright as the old sky was part of it: gaps between leaves, light rims.
        float like = smoothstep(0.35, 0.9, luma(s.rgb) / max(luma(old.rgb) / max(old.a, 1e-3), 1e-3));
        a = max(a, like * smoothstep(0.02, 0.2, old.a)) * amount.x;
        float3 land = s.rgb * mix(float3(1.0), light, amount.y * amount.x);
        return float4(mix(land, sky.rgb, a), 1.0) * s.a;
    }

    // ---
    // How blurred a place is: the difference in disparity to the subject. Close to its distance everything stays sharp.
    [[ stitchable ]] float4 depthAmount(coreimage::sample_t depth, float focus, float range) {
        float a = clamp((abs(depth.r - focus) - 0.04) / (range - 0.04), 0.0, 1.0);
        return float4(a, a, a, 1.0);
    }

    // ---
    // Without a depth map: the ground gets farther away above the feet of the subject, and nearer below.
    [[ stitchable ]] float4 groundAmount(float ground, float span, coreimage::destination dest) {
        float d = (dest.coord().y - ground) / span, a = ground < 0.0 ? 1.0 : (d > 0.0 ? smoothstep(-0.1, 1.0, d) : min(-d * 0.8, 1.0));
        return float4(a, a, a, 1.0);
    }

    // ---
    [[ stitchable ]] float4 depthMix(coreimage::sample_t s, coreimage::sample_t a, coreimage::sample_t b, coreimage::sample_t c, coreimage::sample_t amount) {
        float t = clamp(amount.r, 0.0, 1.0);
        float3 r = t < 0.25 ? mix(s.rgb, a.rgb, t * 4.0) : (t < 0.5 ? mix(a.rgb, b.rgb, t * 4.0 - 1.0) : mix(b.rgb, c.rgb, t * 2.0 - 1.0));
        return float4(r, 1.0) * s.a;
    }

    // ---
    // `map`: red skin, green eyes, blue teeth. `amount`: skin, eyes, teeth, shine.
    [[ stitchable ]] float4 portrait(coreimage::sample_t s, coreimage::sample_t fine, coreimage::sample_t wide, coreimage::sample_t map, float3 tone, float4 amount) {
        float3 c = s.rgb;
        // Hair and glasses inside the outline have another color than skin.
        float3 own = wide.rgb / max(luma(wide.rgb), 1e-4), skin = tone / max(luma(tone), 1e-4);
        float isSkin = map.r * (1.0 - smoothstep(0.35, 0.9, distance(own, skin)));
        float l = max(luma(fine.rgb), 1e-4), lw = max(luma(wide.rgb), 1e-4);
        // Strong steps are the nose or the edge of the face and stay.
        float keep = 1.0 - smoothstep(0.18, 0.55, abs(log2(l / lw)));
        c -= (fine.rgb - wide.rgb) * isSkin * amount.x * keep * 0.85;
        // Shine: brighter than its surroundings and paler than skin.
        float lc = max(luma(c), 1e-4), limit = lw * 1.06;
        float paler = smoothstep(0.02, 0.2, (skin.r - skin.b) - (fine.r - fine.b) / l);
        float over = max(lc - limit, 0.0) * isSkin * amount.w * mix(0.55, 1.0, paler);
        float3 calm = mix(c / lc, own, 0.5 * isSkin * amount.w * smoothstep(0.0, 0.3, over / lc)) * (lc - over * 0.85);
        c = mix(c, calm, step(1e-6, over));
        // Eyes: more light, more drawing, whites without red.
        float le = max(luma(c), 1e-4);
        float3 eye = c + (c - fine.rgb) * 0.6;
        eye = mix(eye, float3(luma(eye)), 0.35 * smoothstep(0.6, 1.4, le / lw));
        c = mix(c, max(eye, 0.0) * 1.55, map.g * amount.y);
        // Teeth: bright and yellowish, but not red like the gums.
        float lt = max(luma(c), 1e-4), red = (c.r - c.g) / lt;
        float isTooth = map.b * (1.0 - smoothstep(0.35, 0.75, red)) * smoothstep(0.25, 0.7, lt / lw);
        c = mix(c, mix(c, float3(lt), 0.75) * 1.22, isTooth * amount.z);
        return float4(c, s.a);
    }

    // ---
    // Straightens lines that the lens bends. `lens`: middle, half diagonal, strength.
    [[ stitchable ]] float4 lens(coreimage::sampler src, float4 lens, float size, coreimage::destination dest) {
        float2 d = (dest.coord() - lens.xy) / lens.z;
        return src.sample(src.transform(lens.xy + d * (1.0 + lens.w * dot(d, d)) / size * lens.z));
    }

    // ---
    [[ stitchable ]] float4 bright(coreimage::sample_t s) {
        return float4(max(s.rgb, 0.0) * smoothstep(0.45, 1.0, luma(s.rgb)), 1.0);
    }
    // ---
    [[ stitchable ]] float4 glow(coreimage::sample_t s, coreimage::sample_t b, float amount) {
        return float4(s.rgb + b.rgb * s.a * amount * 0.6 * (1.0 - 0.5 * clamp(s.rgb, 0.0, 1.0)), s.a);
    }

    // ---
    // On film, bright light comes back from the base and exposes the red layer around it.
    [[ stitchable ]] float4 halo(coreimage::sample_t s, coreimage::sample_t b, float amount) {
        float own = smoothstep(0.35, 0.95, luma(s.rgb));
        return float4(s.rgb + float3(1.0, 0.22, 0.05) * luma(b.rgb) * (1.0 - own) * s.a * amount * 0.9, s.a);
    }

    // ---
    [[ stitchable ]] float4 oldLens(coreimage::sampler src, coreimage::sampler soft, float4 box, float amount, coreimage::destination dest) {
        float2 p = dest.coord();
        if (!inside(box, p)) { return float4(0.0); }
        float2 middle = box.xy + box.zw * 0.5, way = p - middle;
        float far = dot(way, way) / dot(box.zw * 0.5, box.zw * 0.5);
        // Red is drawn a little larger than blue.
        float shift = 0.005 * amount * far;
        float4 s = src.sample(src.transform(p)), b = soft.sample(soft.transform(p));
        float red = src.sample(src.transform(p - way * shift)).r, blue = src.sample(src.transform(p + way * shift)).b;
        float redSoft = soft.sample(soft.transform(p - way * shift)).r, blueSoft = soft.sample(soft.transform(p + way * shift)).b;
        float blur = smoothstep(0.12, 0.9, far) * min(amount * 1.6, 1.0);
        float3 c = mix(float3(red, s.g, blue), float3(redSoft, b.g, blueSoft), blur);
        return float4(c, 1.0) * (s.a > 0.99 ? 1.0 : 0.0) + (s.a > 0.99 ? float4(0.0) : s);
    }

    // Light that fell on the film (x), dust and scratches (y). All sizes are parts of the photo, so every size of it looks the same.
    // ---
    [[ stitchable ]] float4 aged(coreimage::sample_t s, float2 amount, float2 size, float time, coreimage::destination dest) {
        float3 c = s.rgb;
        float2 p = dest.coord(), q = p / size;
        if (amount.x > 0.0) {
            float wave = valueNoise(float2(q.y * 2.3 + 4.0, 1.7)) + 0.5 * valueNoise(float2(q.y * 5.1, q.x * 2.0 + 9.0));
            float side = exp(-max(1.0 - q.x + wave * 0.22 - 0.02, 0.0) * 7.0), corner = exp(-length((q - float2(0.0, 1.0)) * float2(1.0, 0.8)) * 6.0) * 0.6;
            float light = clamp((side * (0.75 + wave * 0.7) + corner) * amount.x * 1.25, 0.0, 1.0);
            // Deep red at the border of the light, then orange, nearly white in the middle.
            float3 glow = float3(1.0, 0.16, 0.03) * smoothstep(0.0, 0.45, light) + float3(0.1, 0.42, 0.1) * smoothstep(0.25, 0.85, light) + float3(0.0, 0.2, 0.4) * smoothstep(0.7, 1.0, light);
            c = c + glow * max(1.0 - c * 0.6, 0.0) * 0.85;
        }
        if (amount.y > 0.0) {
            float2 u = p / max(size.x, size.y);
            float mark = 0.0;
            for (int layer = 0; layer < 2; layer++) {
                float cells = layer == 0 ? 34.0 : 13.0;
                float2 g = u * cells + float2(layer) * 7.3 + time * float2(3.7, 1.9), id = floor(g), f = fract(g) - 0.5;
                float chance = hash(id + 3.1);
                if (chance < amount.y * (layer == 0 ? 0.30 : 0.16)) {
                    float2 place = (float2(hash(id + 11.0), hash(id + 23.0)) - 0.5) * 0.6, way = f - place;
                    if (layer == 0) {
                        float radius = 0.018 + 0.05 * pow(hash(id + 41.0), 3.0);
                        mark = max(mark, (1.0 - smoothstep(radius * 0.5, radius, length(way))) * (0.5 + 0.5 * hash(id + 5.0)));
                    } else {
                        // A short bent hair.
                        float angle = hash(id + 57.0) * 6.283, bend = (hash(id + 61.0) - 0.5) * 5.0;
                        float2 t = float2(way.x * cos(angle) + way.y * sin(angle), way.y * cos(angle) - way.x * sin(angle));
                        float distance = abs(t.y - bend * t.x * t.x);
                        mark = max(mark, (1.0 - smoothstep(0.004, 0.011, distance)) * (1.0 - smoothstep(0.10, 0.16, abs(t.x))) * 0.7);
                    }
                }
            }
            // Fine lines along the film.
            float column = floor(u.x * 420.0 + time * 13.0), line = hash(float2(column, 8.0));
            if (line < amount.y * 0.012) { mark = max(mark, 0.35 * smoothstep(-0.1, 0.25, valueNoise(float2(column, u.y * 4.0)))); }
            c = mix(c, float3(0.86, 0.83, 0.76), clamp(mark * min(amount.y * 1.5, 0.9), 0.0, 1.0));
        }
        return float4(c * s.a, s.a);
    }

    // look: vignette, grain, fade. size: photo size. cell: pixels per grain cell, color of the grain.
    // ---
    [[ stitchable ]] float4 finish(coreimage::sample_t s, float3 look, float4 size, float2 cell, coreimage::destination dest) {
        float unit = cell.x;
        float3 c = s.rgb;
        float2 p = dest.coord();
        if (look.x != 0.0) {
            float d = length((p / size.xy - 0.5) * 2.0) / 1.41421;
            c *= exp2(look.x * 2.2 * smoothstep(0.25, 1.05, d));
        }
        if (look.z > 0.0) { c = c * (1.0 - 0.16 * look.z) + 0.035 * look.z; }
        if (look.y > 0.0) {
            float n = grainNoise(p / unit + size.zw);
            float amount = look.y * 0.9 * (1.0 - 0.7 * sqrt(clamp(luma(c), 0.0, 1.0)));
            float3 grain = float3(n);
            if (cell.y > 0.0) {
                float3 own = float3(n, grainNoise(p / unit + 131.0 + size.zw), grainNoise(p / unit + 277.0 + size.zw)) * float3(1.0, 1.1, 1.3);
                grain = mix(grain, own, cell.y);
            }
            c *= exp2(grain * amount);
            // Strong grain also shows in black, where there is nothing to multiply.
            c += grain * 0.012 * max(look.y - 1.0, 0.0);
        }
        // Empty pixels around the photo stay empty.
        return float4(c * s.a, s.a);
    }

    // Red marks lost highlights, blue marks lost shadows.
    // ---
    [[ stitchable ]] float4 clipping(coreimage::sample_t s, float limit) {
        float top = max(s.r, max(s.g, s.b));
        if (top >= limit * 0.997) { return float4(1.0, 0.1, 0.1, 1.0); }
        if (top <= 0.0004) { return float4(0.1, 0.3, 1.0, 1.0); }
        return s;
    }
    """
}
