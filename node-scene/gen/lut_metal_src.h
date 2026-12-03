// GENERATED from src/core/NodeOneLut.metal by tools/dctl2ofx.py — do not edit.
#pragma once
static const char* const kLutMetalSource =
R"NODEONELUT(// =============================================================================
//  NODE_ONE OFX — 3D LUT kernel (Metal)
// -----------------------------------------------------------------------------
//  Tetrahedral interpolation, the same six-tetrahedron split as the CPU path in
//  NodeOneLut.cpp, so both render identically. Compiled at runtime with
//  fast-math off. The kernel is called node_one_main like the generated ones:
//  each Metal library is built on its own, so the name only has to be unique
//  inside this one, and the build's kernel check then covers this file too.
// =============================================================================
#include <metal_stdlib>

struct LutParams {
    int width, height, rowFloatsSrc, rowFloatsDst;
    int size, conv, tf, pad2;              // NODE DRT v3 : conv/tf = conversion de sortie
    float dmin0, dmin1, dmin2, dpad0;
    float dmax0, dmax1, dmax2, dpad1;
    float m0, m1, m2, m3, m4, m5, m6, m7, m8, mpad0, mpad1, mpad2;   // DWG -> gamut d'entree
};

// NODE DRT v3 : inverses exacts des courbes log de l'entree (numerotation
// in_oetf du DCTL). Meme calcul que encTf() dans NodeOneLut.cpp.
static float lut_enc_tf(float x, int tf)
{
    switch (tf) {
    case 1: return x <= 0.00262409f ? x * 10.44426855f : (metal::log2(x + 0.0075f) + 7.0f) * 0.07329248f;
    case 2: return x < 0.0f ? x * 16.184376489665897f + 0.075f
                            : 0.09232902596577353f * metal::log(x + 0.0057048244042473785f) + 0.5520126568606655f;
    case 3: return x <= 0.0078125f ? x * 10.5402377416545f + 0.0729055341958355f : (metal::log2(x) + 9.72f) / 17.52f;
    case 4: return x < 0.010591f ? x * 5.367655f + 0.092809f : 0.247190f * metal::log10(5.555556f * x + 0.052272f) + 0.385537f;
    case 5: return (metal::log2(metal::max(2231.8263090676883f * x + 64.0f, 1e-6f)) - 6.0f) * 0.9071358748778103f / 14.0f
                   + 0.09286412512218964f;
    case 6: { const float l = x + 0.01f; return l < 0.0f ? l * 15.1927f : 0.224282f * metal::log10(l * 155.975327f + 1.0f); }
    case 7: return x < 0.01f ? x * 5.6f + 0.125f : 0.241514f * metal::log10(x + 0.00873f) + 0.598206f;
    case 8: return x >= 0.01125f ? (420.0f + metal::log10((x + 0.01f) / 0.19f) * 261.5f) / 1023.0f
                                 : (x * (171.2102946929f - 95.0f) / 0.01125f + 95.0f) / 1023.0f;
    case 9: return x >= 0.000889f ? 0.245281f * metal::log10(5.555556f * x + 0.064829f) + 0.384316f : x * 8.799461f + 0.092864f;
    default: return x;
    }
}

kernel void node_one_main(constant LutParams& P [[buffer(0)]],
                          const device float* src [[buffer(1)]],
                          device float* dst [[buffer(2)]],
                          const device float* lut [[buffer(3)]],
                          uint2 gid [[thread_position_in_grid]])
{
    if ((int)gid.x >= P.width || (int)gid.y >= P.height) return;
    const int row = (int)gid.y;
    const device float* s = src + row * P.rowFloatsSrc + (int)gid.x * 4;
    device float* d = dst + row * P.rowFloatsDst + (int)gid.x * 4;

    const int N = P.size;
    const float3 dmin = float3(P.dmin0, P.dmin1, P.dmin2);
    const float3 dmax = float3(P.dmax0, P.dmax1, P.dmax2);
    const float3 t = metal::clamp((float3(s[0], s[1], s[2]) - dmin) / (dmax - dmin), 0.0f, 1.0f);
    const float3 p = t * (float)(N - 1);

    int3 i0 = int3(p);
    i0 = metal::clamp(i0, 0, N - 2);
    const float3 f = p - float3(i0);

    const int sR = 3, sG = N * 3, sB = N * N * 3;
    const int base = i0.x * sR + i0.y * sG + i0.z * sB;
    const float fr = f.x, fg = f.y, fb = f.z;

    int a, b;
    float wA, wB, w000, w111;
    if (fr > fg) {
        if (fg > fb)      { a = sR;      wA = fr - fg; b = sR + sG; wB = fg - fb; w000 = 1.0f - fr; w111 = fb; }
        else if (fr > fb) { a = sR;      wA = fr - fb; b = sR + sB; wB = fb - fg; w000 = 1.0f - fr; w111 = fg; }
        else              { a = sB;      wA = fb - fr; b = sR + sB; wB = fr - fg; w000 = 1.0f - fb; w111 = fg; }
    } else {
        if (fb > fg)      { a = sB;      wA = fb - fg; b = sG + sB; wB = fg - fr; w000 = 1.0f - fb; w111 = fr; }
        else if (fb > fr) { a = sG;      wA = fg - fb; b = sG + sB; wB = fb - fr; w000 = 1.0f - fg; w111 = fr; }
        else              { a = sG;      wA = fg - fr; b = sR + sG; wB = fr - fb; w000 = 1.0f - fg; w111 = fb; }
    }
    const int i111 = base + sR + sG + sB;
    float o[3];
    for (int c = 0; c < 3; ++c)
        o[c] = w000 * lut[base + c] + wA * lut[base + a + c] + wB * lut[base + b + c] + w111 * lut[i111 + c];
    if (P.conv) {
        // NODE DRT v3 : DaVinci Intermediate -> lineaire -> gamut d'entree -> courbe d'entree
        float l[3];
        for (int c = 0; c < 3; ++c)
            l[c] = o[c] <= 0.02740668f ? o[c] / 10.44426855f : metal::exp2(o[c] / 0.07329248f - 7.0f) - 0.0075f;
        o[0] = lut_enc_tf(P.m0 * l[0] + P.m1 * l[1] + P.m2 * l[2], P.tf);
        o[1] = lut_enc_tf(P.m3 * l[0] + P.m4 * l[1] + P.m5 * l[2], P.tf);
        o[2] = lut_enc_tf(P.m6 * l[0] + P.m7 * l[1] + P.m8 * l[2], P.tf);
    }
    d[0] = o[0]; d[1] = o[1]; d[2] = o[2];
    d[3] = s[3];
}
)NODEONELUT";
