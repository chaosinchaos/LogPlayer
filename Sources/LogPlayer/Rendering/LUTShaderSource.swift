import Foundation

/// Metal Shading Language source compiled at runtime via `MTLDevice.makeLibrary(source:options:)`.
/// Embedding MSL avoids `.metallib` packaging fragility in SwiftPM while keeping full GPU speed.
public enum LUTShaderSource {
    public static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexOut {
        float4 position [[position]];
        float2 texCoord;
        float2 viewUV; // 0..1 across rendered video rect for split-screen wipe
    };

    struct VertexUniforms {
        float2 scale;     // Aspect-fit scale in NDC
        int rotation;     // 0, 90, 180, 270 degrees clockwise
        int flipX;
    };

    struct FragmentUniforms {
        float4 domainMin;     // xyz = domainMin, w = unused
        float4 domainMax;     // xyz = domainMax, w = unused
        int colorMatrix;      // 0 = BT.709, 1 = BT.2020, 2 = BT.601
        int isFullRange;      // 1 = Full Range (0..1023), 0 = Video Range (64..940 / 16..235)
        int is10Bit;          // 1 = 10-bit MSB-aligned in 16-bit unorm, 0 = 8-bit unorm
        int lutEnabled;       // 1 = apply 3D LUT, 0 = bypass
        float lutIntensity;   // 0.0 .. 1.0
        int lutSize;          // e.g. 33
        int splitEnabled;     // 1 = split-screen before/after compare
        float splitPosition;  // 0.0 .. 1.0 (left = original N-Log, right = LUT)
        float exposureEV;     // -2.0 .. +2.0 subtle post-LUT exposure trim
        float viewportWidth;  // pixel width for crisp 1.5px divider line
    };

    vertex VertexOut videoVertexShader(
        uint vid [[vertex_id]],
        constant VertexUniforms &u [[buffer(0)]]
    ) {
        // Full-screen triangle strip (4 vertices)
        constexpr float2 positions[4] = {
            float2(-1.0, -1.0),
            float2( 1.0, -1.0),
            float2(-1.0,  1.0),
            float2( 1.0,  1.0)
        };
        constexpr float2 uvs[4] = {
            float2(0.0, 1.0),
            float2(1.0, 1.0),
            float2(0.0, 0.0),
            float2(1.0, 0.0)
        };

        float2 pos = positions[vid] * u.scale;
        float2 uv = uvs[vid];
        float2 viewUV = float2(uv.x, uv.y);

        if (u.flipX != 0) {
            uv.x = 1.0 - uv.x;
        }

        // Rotate texture coordinates for portrait/upside-down videos
        if (u.rotation == 90) {
            uv = float2(uv.y, 1.0 - uv.x);
        } else if (u.rotation == 180) {
            uv = float2(1.0 - uv.x, 1.0 - uv.y);
        } else if (u.rotation == 270) {
            uv = float2(1.0 - uv.y, uv.x);
        }

        VertexOut out;
        out.position = float4(pos, 0.0, 1.0);
        out.texCoord = uv;
        out.viewUV = viewUV;
        return out;
    }

    static inline float3 ycbcrToRGB(float yRaw, float2 cbcrRaw, constant FragmentUniforms &u) {
        float y, cb, cr;

        if (u.isFullRange != 0) {
            if (u.is10Bit != 0) {
                // Apple 10-bit biplanar stores 0..1023 in upper 10 bits of UInt16 (0..65472)
                constexpr float scale10 = 65535.0 / 65472.0;
                constexpr float mid10 = 32768.0 / 65535.0; // 512 << 6
                y  = yRaw * scale10;
                cb = (cbcrRaw.x - mid10) * scale10;
                cr = (cbcrRaw.y - mid10) * scale10;
            } else {
                y  = yRaw;
                cb = cbcrRaw.x - (128.0 / 255.0);
                cr = cbcrRaw.y - (128.0 / 255.0);
            }
        } else {
            if (u.is10Bit != 0) {
                // 10-bit Video Range: Y in 64..940 (<<6 = 4096..60160), CbCr in 64..960 (<<6 = 4096..61440, mid=32768)
                constexpr float yOffset = 4096.0 / 65535.0;
                constexpr float yScale  = 65535.0 / 56064.0;
                constexpr float cMid    = 32768.0 / 65535.0;
                constexpr float cScale  = 65535.0 / 57344.0;
                y  = (yRaw - yOffset) * yScale;
                cb = (cbcrRaw.x - cMid) * cScale;
                cr = (cbcrRaw.y - cMid) * cScale;
            } else {
                // 8-bit Video Range: Y in 16..235, CbCr in 16..240
                y  = (yRaw - (16.0 / 255.0)) * (255.0 / 219.0);
                cb = (cbcrRaw.x - (128.0 / 255.0)) * (255.0 / 224.0);
                cr = (cbcrRaw.y - (128.0 / 255.0)) * (255.0 / 224.0);
            }
        }

        float3 rgb;
        if (u.colorMatrix == 1) {
            // ITU-R BT.2020 NCL
            rgb.r = y + 1.4746 * cr;
            rgb.g = y - 0.1645531268 * cb - 0.5713531268 * cr;
            rgb.b = y + 1.8814 * cb;
        } else if (u.colorMatrix == 2) {
            // ITU-R BT.601
            rgb.r = y + 1.402 * cr;
            rgb.g = y - 0.344136 * cb - 0.714136 * cr;
            rgb.b = y + 1.772 * cb;
        } else {
            // ITU-R BT.709 (default; used by Nikon Z8/Z9/Z6III H.265 N-Log)
            rgb.r = y + 1.5748 * cr;
            rgb.g = y - 0.1873242729 * cb - 0.4681242729 * cr;
            rgb.b = y + 1.8556 * cb;
        }

        return clamp(rgb, 0.0, 1.0);
    }

    static inline float3 applyLUTAndCompare(
        float3 rawRGB,
        float2 viewUV,
        texture3d<float, access::sample> lutTex,
        constant FragmentUniforms &u
    ) {
        constexpr sampler lutSampler(
            coord::normalized,
            address::clamp_to_edge,
            filter::linear
        );

        float3 outRGB = rawRGB;
        bool applyOnThisPixel = (u.lutEnabled != 0) && (u.lutSize >= 2);
        if (u.splitEnabled != 0 && viewUV.x < u.splitPosition) {
            applyOnThisPixel = false;
        }

        if (applyOnThisPixel) {
            float3 dMin = u.domainMin.xyz;
            float3 dMax = u.domainMax.xyz;
            float3 denom = max(dMax - dMin, float3(1e-6));
            float3 norm = clamp((rawRGB - dMin) / denom, 0.0, 1.0);
            float fSize = float(u.lutSize);
            float3 lutCoord = (norm * (fSize - 1.0) + 0.5) / fSize;
            float3 graded = lutTex.sample(lutSampler, lutCoord).rgb;
            outRGB = mix(rawRGB, graded, clamp(u.lutIntensity, 0.0, 1.0));

            if (abs(u.exposureEV) > 0.001) {
                // Subtle exposure trim in gamma-approx space
                float gain = pow(2.0, u.exposureEV * 0.45);
                outRGB = clamp(outRGB * gain, 0.0, 1.0);
            }
        }

        // Crisp split-screen divider line
        if (u.splitEnabled != 0) {
            float pixelDist = abs(viewUV.x - u.splitPosition) * max(u.viewportWidth, 1.0);
            if (pixelDist < 1.25) {
                outRGB = float3(1.0, 0.86, 0.18); // Nikon yellow accent line
            }
        }

        return outRGB;
    }

    fragment float4 ycbcrLUTFragmentShader(
        VertexOut in [[stage_in]],
        texture2d<float, access::sample> yTex [[texture(0)]],
        texture2d<float, access::sample> cbcrTex [[texture(1)]],
        texture3d<float, access::sample> lutTex [[texture(2)]],
        constant FragmentUniforms &u [[buffer(0)]]
    ) {
        constexpr sampler vidSampler(
            coord::normalized,
            address::clamp_to_edge,
            filter::linear
        );

        float y = yTex.sample(vidSampler, in.texCoord).r;
        float2 cbcr = cbcrTex.sample(vidSampler, in.texCoord).rg;
        float3 rawRGB = ycbcrToRGB(y, cbcr, u);
        float3 finalRGB = applyLUTAndCompare(rawRGB, in.viewUV, lutTex, u);
        return float4(finalRGB, 1.0);
    }

    fragment float4 bgraLUTFragmentShader(
        VertexOut in [[stage_in]],
        texture2d<float, access::sample> rgbTex [[texture(0)]],
        texture3d<float, access::sample> lutTex [[texture(2)]],
        constant FragmentUniforms &u [[buffer(0)]]
    ) {
        constexpr sampler vidSampler(
            coord::normalized,
            address::clamp_to_edge,
            filter::linear
        );

        float3 rawRGB = rgbTex.sample(vidSampler, in.texCoord).rgb;
        float3 finalRGB = applyLUTAndCompare(rawRGB, in.viewUV, lutTex, u);
        return float4(finalRGB, 1.0);
    }
    """
}
