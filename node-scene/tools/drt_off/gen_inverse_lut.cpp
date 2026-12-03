// =============================================================================
//  NODE DRT v3 — generator of the inverse LUT used by the DRT switch (Off).
// -----------------------------------------------------------------------------
//  With the DRT switched Off, the plugin renders the picture as usual on a
//  fixed reference (Rec.709, Rec.1886 gamma 2.4, 100 nits), passes each channel
//  through the shaper drt_off_sh1() of the DCTL, and samples this LUT: for each
//  display colour, the SCENE colour (DaVinci Wide Gamut / Intermediate) that
//  the plugin's own Default render turns into it. Placed before Node DRT or
//  OpenDRT on Default, the picture therefore comes back as it was rendered.
//
//  This tool calls the generated CPU render (gen/drt.cpp) - the very code the
//  plugin runs - so the LUT is the inverse of the shipping render and of
//  nothing else. No third-party data goes into it.
//
//  Build and run from the repository root (see tools/drt_off/README.txt):
//      c++ -O2 -std=c++17 -Isrc/core -Igen -o build/gen_inverse_lut \
//          tools/drt_off/gen_inverse_lut.cpp
//      build/gen_inverse_lut 65 80 resources/drt_off/NodeDRT_inverse.cube
//
//  Colours the Default render cannot produce at all (very saturated AND bright,
//  or a channel below the black floor) get the closest colour it can produce,
//  kept near the per-channel inverse so the table stays smooth.
// =============================================================================
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cmath>
#include <vector>
#include <thread>
#include <atomic>
#include <algorithm>
#include "drt.cpp"

namespace nodeone {
// The film print tables are not used by Node DRT v2/v3 (parametric looks).
const float* filmTablesCPU(int& n) { n = 0; return nullptr; }
const void* filmTablesHalf(int& n, unsigned long& b) { n = 0; b = 0; return nullptr; }
}

namespace nodeone_drt {

using ::dctl::float3;
static std::vector<uint32_t> g_block;

// The parameter block exactly as the plugin fills it for a fresh instance:
// every control at its default. That is the Default render.
static void defaultBlock()
{
    const nodeone::PluginDef& D = nodeone::kPlugin_drt;
    g_block.assign(D.paramsSize / 4, 0u);
    for (int i = 0; i < D.nParams; ++i) {
        const nodeone::ParamSpec& p = D.params[i];
        if (p.offset == nodeone::kNoOffset || p.offset == nodeone::kPluginOnly) continue;
        uint32_t* s = &g_block[p.offset / 4];
        if (p.kind == nodeone::kParamFloat) { float v = (float)p.def; std::memcpy(s, &v, 4); }
        else { int32_t v = (int32_t)std::lround(p.def); std::memcpy(s, &v, 4); }
    }
    // The reference of the Off mode: Rec.709 / Rec.1886, 100 nits (defaults
    // already), DRT On, input DaVinci Wide Gamut / Intermediate (defaults).
}

// One pixel of the Default render: DWG / DI code in, Rec.1886 code out.
static float3 render(float3 di)
{
    float pix[4] = {di.x, di.y, di.z, 1.0f};
    const ::dctl::Tex tr = {pix, 0, 1, 1, 0, 0, nullptr, 0};
    const ::dctl::Tex tg = {pix, 0, 1, 1, 1, 0, nullptr, 0};
    const ::dctl::Tex tb = {pix, 0, 1, 1, 2, 0, nullptr, 0};
    return dctl_transform(*(const DctlParams*)g_block.data(), 1, 1, 0, 0, tr, tg, tb);
}

static dctl_float3x3 inv3x3_host(dctl_float3x3 m)
{
    const float a = m.x.x, b = m.x.y, c = m.x.z, d = m.y.x, e = m.y.y, f = m.y.z, g = m.z.x, h = m.z.y, i = m.z.z;
    const float A = e * i - f * h, B = -(d * i - f * g), C = d * h - e * g;
    const float k = 1.0f / (a * A + b * B + c * C);
    return make_float3x3(make_float3(A * k, -(b * i - c * h) * k, (b * f - c * e) * k),
                         make_float3(B * k, (a * i - c * g) * k, -(a * f - c * d) * k),
                         make_float3(C * k, -(a * h - b * g) * k, (a * e - b * d) * k));
}
static dctl_float3x3 mul3x3_host(dctl_float3x3 p, dctl_float3x3 q)   // p * q
{
    auto col = [&](int j) { return make_float3(j == 0 ? q.x.x : j == 1 ? q.x.y : q.x.z,
                                               j == 0 ? q.y.x : j == 1 ? q.y.y : q.y.z,
                                               j == 0 ? q.z.x : j == 1 ? q.z.y : q.z.z); };
    const float3 c0 = vdot(p, col(0)), c1 = vdot(p, col(1)), c2 = vdot(p, col(2));
    return make_float3x3(make_float3(c0.x, c1.x, c2.x), make_float3(c0.y, c1.y, c2.y), make_float3(c0.z, c1.z, c2.z));
}

static inline float enc_di(float x)
{
    return x <= 0.00262409f ? x * 10.44426855f : (std::log2(x + 0.0075f) + 7.0f) * 0.07329248f;
}

// ---- per-channel inverse of the neutral axis (the solver's compass) ---------
// Display linear -> scene linear along the grey axis of the Default render,
// tabulated once from the render itself.
static std::vector<float> g_tlin, g_tsc;
static void buildNeutral()
{
    for (int i = 0; i <= 6000; ++i) {
        const float v = (float)(std::pow(2.0, -20.0 + 33.0 * i / 6000.0) - std::pow(2.0, -20.0)) - 0.01f;
        const float3 c = render(make_float3(enc_di(v), enc_di(v), enc_di(v)));
        const float lin = std::pow(std::fmax(c.y, 0.0f), 2.4f);
        if (!g_tlin.empty() && lin <= g_tlin.back()) continue;   // keep it strictly increasing
        g_tlin.push_back(lin); g_tsc.push_back(v);
    }
}
static float neutralInv(float lin)
{
    if (lin <= g_tlin.front()) return g_tsc.front();
    if (lin >= g_tlin.back()) return g_tsc.back();
    const size_t k = std::upper_bound(g_tlin.begin(), g_tlin.end(), lin) - g_tlin.begin();
    const float t = (lin - g_tlin[k - 1]) / (g_tlin[k] - g_tlin[k - 1]);
    return g_tsc[k - 1] + t * (g_tsc[k] - g_tsc[k - 1]);
}

// Display (Rec.709 linear) -> P3 scene, channel by channel, as DI.
static dctl_float3x3 g_709_to_p3, g_p3_to_dwg, g_dwg_to_p3;
static float3 compass(float3 code)
{
    float3 l = make_float3(std::pow(std::fmax(code.x, 0.0f), 2.4f), std::pow(std::fmax(code.y, 0.0f), 2.4f),
                           std::pow(std::fmax(code.z, 0.0f), 2.4f));
    l = vdot(g_709_to_p3, l);
    return make_float3(enc_di(neutralInv(l.x)), enc_di(neutralInv(l.y)), enc_di(neutralInv(l.z)));
}

static float3 dec3(float3 z)
{
    return make_float3(oetf_davinci_intermediate(z.x), oetf_davinci_intermediate(z.y), oetf_davinci_intermediate(z.z));
}
// P3 scene (as DI) -> what the render takes: DWG / DI.
static float3 renderP3(float3 zp3)
{
    const float3 dwg = vdot(g_p3_to_dwg, dec3(zp3));
    return render(make_float3(enc_di(dwg.x), enc_di(dwg.y), enc_di(dwg.z)));
}
static float codeErr(float3 a, float3 b)
{
    auto c = [](float v) { return std::fmin(std::fmax(v, 0.0f), 1.0f); };
    return std::fmax(std::fabs(c(a.x) - c(b.x)), std::fmax(std::fabs(c(a.y) - c(b.y)), std::fabs(c(a.z) - c(b.z))));
}

static int g_passes = 80;
static int g_desat = 0;   // 1: unreachable colours are projected towards neutral
// Solves render(z) = target, starting from the compass and from a neighbour.
static float solve(float3 tg, float3 z0, float3& zout)
{
    const float3 zt = compass(tg);
    float3 cand[2] = {zt, z0};
    float3 z = zt, f = renderP3(zt);
    float e = codeErr(f, tg);
    {
        const float3 f1 = renderP3(z0);
        const float e1 = codeErr(f1, tg);
        if (e1 < e) { z = z0; f = f1; e = e1; }
    }
    (void)cand;
    float lam = 1.0f;
    for (int i = 0; i < g_passes && e > 2e-6f; ++i) {
        const float3 cf = compass(f);
        const float3 zc = make_float3(z.x + lam * (zt.x - cf.x), z.y + lam * (zt.y - cf.y), z.z + lam * (zt.z - cf.z));
        const float3 fc = renderP3(zc);
        const float ec = codeErr(fc, tg);
        if (ec < e) { z = zc; f = fc; e = ec; lam = std::fmin(1.0f, lam * 1.5f); }
        else { lam *= 0.4f; if (lam < 1e-3f) lam = 1.0f; }
    }
    zout = z;
    return e;
}

// Inverse of the DCTL shaper, by bisection on the shaper itself: the grid and
// the plugin then agree to the last bit on where each node sits.
static float shaperInv(float x)
{
    float lo = 0.0f, hi = 1.0f;
    for (int i = 0; i < 60; ++i) {
        const float m = 0.5f * (lo + hi);
        if (drt_off_sh1(m) < x) lo = m; else hi = m;
    }
    return 0.5f * (lo + hi);
}

} // namespace nodeone_drt

int main(int argc, char** argv)
{
    using namespace nodeone_drt;
    if (argc < 4) { std::fprintf(stderr, "usage: %s N passes out.cube\n", argv[0]); return 1; }
    const int N = std::atoi(argv[1]);
    g_passes = std::atoi(argv[2]);
    if (argc > 4) g_desat = std::atoi(argv[4]);
    const char* out = argv[3];
    const float MARGIN = 1.0f;   // how far an unreachable node may stray from the compass (DI)

    defaultBlock();
    g_709_to_p3 = inv3x3_host(matrix_p3_to_rec709_d65);
    g_dwg_to_p3 = make_float3x3(make_float3(0, 0, 0), make_float3(0, 0, 0), make_float3(0, 0, 0));
    {
        // P3 <-> DWG through XYZ
        const dctl_float3x3 a = matrix_davinciwg_to_xyz;
        const dctl_float3x3 b = matrix_xyz_to_p3d65;
        g_dwg_to_p3 = mul3x3_host(b, a);
        g_p3_to_dwg = inv3x3_host(g_dwg_to_p3);
    }
    buildNeutral();

    std::vector<float> G(N);
    for (int i = 0; i < N; ++i) G[i] = shaperInv((float)i / (float)(N - 1));

    const size_t total = (size_t)N * N * N;
    std::vector<float3> Z(total);
    std::vector<float> E(total);
    std::atomic<int> nextB(0);
    auto work = [&]() {
        for (;;) {
            const int b = nextB++;
            if (b >= N) return;
            for (int g = 0; g < N; ++g)
                for (int r = 0; r < N; ++r) {
                    const size_t idx = ((size_t)b * N + g) * N + r;
                    const float3 tg = make_float3(G[r], G[g], G[b]);
                    const float3 z0 = r > 0 ? Z[idx - 1] : (g > 0 ? Z[idx - N] : compass(tg));
                    float3 z;
                    float e = solve(tg, z0, z);
                    if (e > 0.3f / 1023.0f) {
                        if (g_desat) {
                            // Not producible by the Default render: the colour is moved
                            // towards the neutral of the same level (in linear light,
                            // as OpenDRT's own path to white does) just enough to become
                            // producible. A smooth projection: the table stays continuous
                            // across the edge of what Default can show.
                            auto L = [](float c) { return std::pow(std::fmax(c, 0.0f), 2.4f); };
                            auto C = [](float l) { return std::pow(std::fmax(l, 0.0f), 1.0f / 2.4f); };
                            const float lr = L(tg.x), lg = L(tg.y), lb = L(tg.z);
                            const float nrm = std::sqrt((lr * lr + lg * lg + lb * lb) / 3.0f);
                            float lo = 0.0f, hi = 1.0f;
                            float3 zlo;
                            const float3 tn = make_float3(C(nrm), C(nrm), C(nrm));
                            solve(tn, z, zlo);
                            for (int it = 0; it < 10; ++it) {
                                const float k = 0.5f * (lo + hi);
                                const float3 tk = make_float3(C(nrm + k * (lr - nrm)), C(nrm + k * (lg - nrm)), C(nrm + k * (lb - nrm)));
                                float3 zk;
                                if (solve(tk, zlo, zk) <= 0.3f / 1023.0f) { lo = k; zlo = zk; } else hi = k;
                            }
                            z = zlo;
                        } else {
                            // Not producible by the Default render: best effort, kept
                            // within MARGIN of the compass so the table stays smooth.
                            const float3 zt = compass(tg);
                            auto cl = [&](float v, float c) { return c + std::fmin(std::fmax(v - c, -MARGIN), MARGIN); };
                            z = make_float3(cl(z.x, zt.x), cl(z.y, zt.y), cl(z.z, zt.z));
                        }
                        e = 1.0f + e;   // marks an unreachable node
                    }
                    Z[idx] = z;
                    E[idx] = e;
                }
        }
    };
    const unsigned nt = std::max(1u, std::thread::hardware_concurrency());
    std::vector<std::thread> pool;
    for (unsigned i = 0; i < nt; ++i) pool.emplace_back(work);
    for (auto& t : pool) t.join();

    FILE* fo = std::fopen(out, "w");
    if (!fo) { std::perror(out); return 1; }
    std::fprintf(fo, "TITLE \"Node DRT v3 - inverse of the Default render (Rec.709 / 100 nits) -> DaVinci WG / Intermediate\"\n");
    std::fprintf(fo, "# Generated by tools/drt_off/gen_inverse_lut.cpp from this source. Input: drt_off_sh1() shaper.\n");
    std::fprintf(fo, "LUT_3D_SIZE %d\nDOMAIN_MIN 0.0 0.0 0.0\nDOMAIN_MAX 1.0 1.0 1.0\n", N);
    double es = 0.0; float em = 0.0f; size_t bad = 0;
    for (size_t i = 0; i < total; ++i) {
        const float3 dwg = vdot(g_p3_to_dwg, dec3(Z[i]));
        std::fprintf(fo, "%.6f %.6f %.6f\n", enc_di(dwg.x), enc_di(dwg.y), enc_di(dwg.z));
        if (E[i] >= 1.0f) ++bad; else { es += E[i]; em = std::fmax(em, E[i]); }
    }
    std::fclose(fo);
    std::fprintf(stderr, "N=%d  producible nodes: mean error %.4f, max %.3f (10-bit codes)  |  not producible: %zu / %zu\n",
                 N, es / (double)(total - bad) * 1023.0, em * 1023.0, bad, total);
    return 0;
}
