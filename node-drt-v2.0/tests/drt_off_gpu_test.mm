// Build (from the repo root, after ./build.sh):
//   clang++ -std=c++17 -O2 -fobjc-arc -Isrc/core -Igen -Iopenfx/include -Iopenfx/Support/include \
//     tests/drt_off_gpu_test.mm tests/ofx_stub.cpp $(ls build/obj/*.o | grep -v bundle_drt_main) \
//     -framework Metal -framework Foundation -o build/drt_off_gpu_test
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include "NodeOneMetal.h"
#include "NodeOnePlugin.h"
#include "NodeOneLut.h"
#include "NodeDrtOffTables.h"
#include <chrono>
namespace nodeone { extern const PluginDef kPlugin_drt; }
using namespace nodeone;

static void setParam(const PluginDef& def, std::vector<uint32_t>& block, const std::string& n, double v)
{
    for (int i = 0; i < def.nParams; ++i) {
        const ParamSpec& p = def.params[i];
        if (n != p.name) continue;
        if (p.offset >= kPluginOnly) return;
        if (p.kind == kParamFloat) { float f = (float)v; std::memcpy(&block[p.offset / 4], &f, 4); }
        else { int32_t k = (int32_t)std::lround(v); std::memcpy(&block[p.offset / 4], &k, 4); }
        return;
    }
    fprintf(stderr, "unknown param %s\n", n.c_str()); exit(2);
}


// NODE DRT v3 : mode DRT Off (OpenDRT non execute). GPU (metalRender) contre
// CPU (cpuRender), puis temps de rendu 4K,
// On contre Off, sur le meme GPU.
namespace nodeone {
static void drtOffConversion(int inGamut, int inOetf, LutOutConv& c)
{
    c = LutOutConv();
    if (inGamut < 0 || inGamut > 15) inGamut = 15;
    if (inOetf < 0 || inOetf > 9) inOetf = 1;
    if (inGamut == 15 && inOetf == 1) return;   // DWG / Intermediate : rien a convertir
    const float* a = kDrtOffGamutToXyz[inGamut];
    const float* w = kDrtOffGamutToXyz[15];
    double A[9];
    for (int i = 0; i < 9; ++i) A[i] = a[i];
    const double cA = A[4] * A[8] - A[5] * A[7], cB = -(A[3] * A[8] - A[5] * A[6]), cC = A[3] * A[7] - A[4] * A[6];
    const double det = A[0] * cA + A[1] * cB + A[2] * cC;
    const double k = 1.0 / det;
    const double inv[9] = {cA * k, -(A[1] * A[8] - A[2] * A[7]) * k, (A[1] * A[5] - A[2] * A[4]) * k,
                           cB * k, (A[0] * A[8] - A[2] * A[6]) * k, -(A[0] * A[5] - A[2] * A[3]) * k,
                           cC * k, -(A[0] * A[7] - A[1] * A[6]) * k, (A[0] * A[4] - A[1] * A[3]) * k};
    for (int r = 0; r < 3; ++r)
        for (int col = 0; col < 3; ++col)
            c.m[r * 3 + col] = (float)(inv[r * 3] * w[col] + inv[r * 3 + 1] * w[3 + col] + inv[r * 3 + 2] * w[6 + col]);
    c.tf = inOetf;
    c.on = 1;
}

}

int main(int argc, char** argv)
{
    @autoreleasepool {
        (void)argc; (void)argv;
        const PluginDef& def = kPlugin_drt;
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        id<MTLCommandQueue> q = [dev newCommandQueue];
        auto makeImg = [](int W, int H) {
            std::vector<float> img((size_t)W * H * 4);
            unsigned s = 12345u;
            for (int y = 0; y < H; ++y)
                for (int x = 0; x < W; ++x) {
                    float* p = &img[((size_t)y * W + x) * 4];
                    s = s * 1664525u + 1013904223u;
                    const float n = (((s >> 9) & 0xFFFF) / 65535.0f - 0.5f) * 0.03f;
                    const float u = (float)x / (W - 1), v = (float)y / (H - 1);
                    float r = 0.02f + 0.9f * u, g = r * (0.9f + 0.2f * v), b = r * (1.1f - 0.4f * v);
                    const float dx = x - W * 0.35f, dy = y - H * 0.45f;
                    if (dx * dx + dy * dy < (H * 0.18f) * (H * 0.18f)) { r = 0.52f; g = 0.42f; b = 0.36f; }
                    if (y < H / 10) { r = 0.98f; g = 0.95f; b = 0.9f; }
                    if (x > W * 0.85f) { r = 0.2f + 0.6f * v; g = 0.15f; b = 0.55f - 0.3f * v; }
                    if (y > H * 0.9f) { r = 0.01f * u; g = 0.0f; b = 0.02f * v; }
                    p[0] = r + n; p[1] = g + n; p[2] = b + n; p[3] = 1.0f;
                }
            return img;
        };
        auto makeBlock = [&](const char* S) {
            std::vector<uint32_t> block(def.paramsSize / 4, 0u);
            for (int i = 0; i < def.nParams; ++i) {
                const ParamSpec& p = def.params[i];
                if (p.offset >= kPluginOnly) continue;
                if (p.kind == kParamFloat) { float v = (float)p.def; std::memcpy(&block[p.offset / 4], &v, 4); }
                else { int32_t v = (int32_t)std::lround(p.def); std::memcpy(&block[p.offset / 4], &v, 4); }
            }
            char buf[512]; std::strncpy(buf, S, sizeof(buf) - 1); buf[sizeof(buf) - 1] = 0;
            for (char* t = std::strtok(buf, " "); t; t = std::strtok(nullptr, " ")) {
                char* e = std::strchr(t, '='); if (!e) continue; *e = 0; setParam(def, block, t, atof(e + 1));
            }
            return block;
        };
        auto getInt = [&](const std::vector<uint32_t>& b, const char* n) {
            for (int i = 0; i < def.nParams; ++i) if (!std::strcmp(def.params[i].name, n)) { int32_t v; std::memcpy(&v, &b[def.params[i].offset / 4], 4); return (int)v; }
            return 0;
        };
        // ---- 1. GPU contre CPU, mode Off ----
        const int W = 1920, H = 1080;
        std::vector<float> img = makeImg(W, H);
        id<MTLBuffer> src = [dev newBufferWithBytes:img.data() length:img.size() * 4 options:MTLResourceStorageModeShared];
        id<MTLBuffer> dst = [dev newBufferWithLength:img.size() * 4 options:MTLResourceStorageModeShared];
        const char* sc[] = {"drt_mode=1", "drt_mode=1 look_preset=1", "drt_mode=1 look_preset=5 trim_con=0.4 trim_hp=0.5", "look_preset=5 trim_con=0.4 trim_hp=0.5", "look_preset=1 skin_zones=1 trim_skin_sat=0.4", "skin_check=1", "drt_mode=1 col_chroma=1.5 trim_sh=0.6 trim_wroll=0.7 _cwp=3 trim_skin_sat=0.5",
                            "drt_mode=1 look_preset=3 look_intensity=0.5 crv_enable=1",
                            "drt_mode=1 look_preset=1 skin_zones=1 trim_skin_sat=0.4",
                            "drt_mode=1 look_preset=2 in_gamut=9 in_oetf=8", "drt_mode=1 look_preset=4 in_gamut=7 in_oetf=5 display_encoding_preset=3 tn_Lp=1000", "drt_mode=1 fc_overlay=1 legend=1", "drt_mode=1 skin_check=1", "drt_mode=1 tonescale_preset=5 print_tone_sel=4 trim_hd=1 trim_hs=0.5", "trim_hd=1 look_preset=2", "drt_mode=1 skin_r=1 skin_b=-1 trim_skin_sat=0.3", "skin_r=0.8 skin_g=-0.5"};
        double worst = 0;
        for (const char* S : sc) {
            std::vector<uint32_t> block = makeBlock(S);
            LutOutConv conv; drtOffConversion(getInt(block, "in_gamut"), getInt(block, "in_oetf"), conv);
            MetalScratch* scr = metalScratchCreate();
            MetalJob j{};
            j.def = &def; j.params = block.data(); j.lut = nullptr; j.scratch = scr;
            j.commandQueue = (__bridge void*)q; j.srcBuffer = (__bridge void*)src; j.dstBuffer = (__bridge void*)dst;
            j.width = W; j.height = H; j.srcRowFloats = W * 4; j.dstRowFloats = W * 4; j.flipY = 0;
            std::string err;
            for (int w = 0; w < 2; ++w) metalRender(j, err);
            [NSThread sleepForTimeInterval:2.0];
            if (!metalRender(j, err)) { printf("render failed: %s\n", err.c_str()); return 1; }
            { id<MTLCommandBuffer> cb = [q commandBuffer]; [cb commit]; [cb waitUntilCompleted]; }
            const float* g = (const float*)dst.contents;
            std::vector<float> tmp(img.size()), c(img.size());
            def.cpuRender(block.data(), img.data(), W * 4, c.data(), W * 4, W, H, 0, H, 0);
            double mx = 0; size_t nan = 0, n1 = 0;
            for (size_t i = 0; i < img.size(); ++i) {
                if ((i & 3) == 3) continue;
                if (!std::isfinite(g[i]) || !std::isfinite(c[i])) { ++nan; continue; }
                mx = std::max(mx, (double)std::fabs(g[i] - c[i])); if (std::fabs(g[i]-c[i])*1023.0 > 1.0) ++n1;
            }
            worst = std::max(worst, mx);
            printf("  %-70s GPU-CPU max %.3f code10  >1code: %zu/%zu  nonfinite %zu\n", S, mx * 1023.0, n1, img.size()/4*3, nan);
            metalScratchDestroy(scr);
        }
        printf("worst %.2e\n", worst);
        // ---- 2. temps de rendu 4K, On contre Off ----
        const int W4 = 3840, H4 = 2160;
        std::vector<float> img4 = makeImg(W4, H4);
        id<MTLBuffer> s4 = [dev newBufferWithBytes:img4.data() length:img4.size() * 4 options:MTLResourceStorageModeShared];
        id<MTLBuffer> d4 = [dev newBufferWithLength:img4.size() * 4 options:MTLResourceStorageModePrivate];
        const char* tc[] = {"look_preset=1", "drt_mode=1 look_preset=1", "look_preset=1 look_intensity=0.5", "drt_mode=1 look_preset=1 look_intensity=0.5",
                            "drt_mode=1 look_preset=1 in_gamut=9 in_oetf=8", "drt_mode=1 trim_hd=0.6", "drt_mode=1 fc_overlay=1"};
        for (const char* S : tc) {
            std::vector<uint32_t> block = makeBlock(S);
            LutOutConv conv; drtOffConversion(getInt(block, "in_gamut"), getInt(block, "in_oetf"), conv);
            const bool off = getInt(block, "drt_mode") == 1;
            MetalScratch* scr = metalScratchCreate();
            MetalJob j{};
            j.def = &def; j.params = block.data(); j.lut = nullptr; (void)off; j.scratch = scr;
            j.commandQueue = (__bridge void*)q; j.srcBuffer = (__bridge void*)s4; j.dstBuffer = (__bridge void*)d4;
            j.width = W4; j.height = H4; j.srcRowFloats = W4 * 4; j.dstRowFloats = W4 * 4; j.flipY = 0;
            std::string err;
            for (int w = 0; w < 3; ++w) metalRender(j, err);
            [NSThread sleepForTimeInterval:25.0];
            for (int w = 0; w < 3; ++w) metalRender(j, err);
            { id<MTLCommandBuffer> cb = [q commandBuffer]; [cb commit]; [cb waitUntilCompleted]; }
            const int N = 30;
            auto t0 = std::chrono::steady_clock::now();
            for (int k = 0; k < N; ++k) metalRender(j, err);
            { id<MTLCommandBuffer> cb = [q commandBuffer]; [cb commit]; [cb waitUntilCompleted]; }
            const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count() / N;
            printf("  4K  %-52s %6.2f ms/image  (%5.0f im/s)\n", S, ms, 1000.0 / ms);
            metalScratchDestroy(scr);
        }
    }
    return 0;
}
