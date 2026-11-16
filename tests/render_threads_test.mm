// Node DRT v2: the same effect instance rendered from several threads at once,
// as DaVinci Resolve does on the Deliver page. Every frame must match the
// frame rendered alone.
// Build (from the repo root, after ./build.sh):
//   clang++ -std=c++17 -O2 -fobjc-arc -Isrc/core -Igen -Iopenfx/include -Iopenfx/Support/include \
//     tests/render_threads_test.mm tests/ofx_stub.cpp $(ls build/obj/*.o | grep -v bundle_drt_main) \
//     -framework Metal -framework Foundation -o build/render_threads_test
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <string>
#include <thread>
#include <vector>
#include "NodeOneMetal.h"
#include "NodeOnePlugin.h"
#include "NodeTexture.h"
#include "NodeDensity.h"
namespace nodeone { extern const PluginDef kPlugin_drt; }
using namespace nodeone;

static void fill(std::vector<float>& img, int W, int H)
{
    img.resize((size_t)W * H * 4);
    for (int y = 0; y < H; ++y)
        for (int x = 0; x < W; ++x) {
            float* p = &img[((size_t)y * W + x) * 4];
            const float u = (float)x / (W - 1), v = (float)y / (H - 1);
            p[0] = 0.05f + 0.8f * u; p[1] = 0.1f + 0.6f * v; p[2] = 0.6f - 0.4f * u * v; p[3] = 1.0f;
        }
}

struct Frame {
    int W, H;
    id<MTLCommandQueue> q;
    id<MTLBuffer> src, dst;
    DensityPlan den; TexturePlan tex;
    std::vector<float> ref;
};

static bool renderOne(Frame& f, const std::vector<uint32_t>& block, MetalScratch* scr, std::string& err)
{
    MetalJob j{};
    j.def = &kPlugin_drt; j.params = block.data(); j.lut = nullptr; j.scratch = scr;
    j.commandQueue = (__bridge void*)f.q; j.srcBuffer = (__bridge void*)f.src; j.dstBuffer = (__bridge void*)f.dst;
    j.width = f.W; j.height = f.H; j.srcRowFloats = f.W * 4; j.dstRowFloats = f.W * 4; j.flipY = 0;
    j.density = &f.den; j.texture = &f.tex;
    if (!metalRender(j, err)) return false;
    id<MTLCommandBuffer> cb = [f.q commandBuffer]; [cb commit]; [cb waitUntilCompleted];
    return true;
}

int main()
{
    @autoreleasepool {
        const PluginDef& def = kPlugin_drt;
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        std::vector<uint32_t> block(def.paramsSize / 4, 0u);
        for (int i = 0; i < def.nParams; ++i) {
            const ParamSpec& p = def.params[i];
            if (p.offset >= kPluginOnly) continue;
            if (p.kind == kParamFloat) { float v = (float)p.def; std::memcpy(&block[p.offset / 4], &v, 4); }
            else { int32_t v = (int32_t)std::lround(p.def); std::memcpy(&block[p.offset / 4], &v, 4); }
        }
        const int sizes[4][2] = {{1920, 1080}, {3840, 2160}, {1280, 720}, {2048, 1080}};
        const int T = 6;
        std::vector<Frame> fr(T);
        for (int t = 0; t < T; ++t) {
            Frame& f = fr[t];
            f.W = sizes[t % 4][0]; f.H = sizes[t % 4][1];
            f.q = [dev newCommandQueue];
            std::vector<float> img; fill(img, f.W, f.H);
            f.src = [dev newBufferWithBytes:img.data() length:img.size() * 4 options:MTLResourceStorageModeShared];
            f.dst = [dev newBufferWithLength:img.size() * 4 options:MTLResourceStorageModeShared];
            DensitySettings d; d.on = true; d.zone[0] = 0.6f; d.zone[2] = -0.5f; d.hue[0] = 0.7f; d.hue[4] = -0.6f;
            d.zonesSmooth = 0.5f; d.colorsSmooth = 0.5f;
            densityPlan(d, f.W, f.H, f.den);
            TextureSettings s; s.grainOn = true; s.gauge = 1; s.amount = 1.0f; s.size = 1.0f; s.colour = 1.0f;
            s.shadows = s.midtones = s.highlights = 1.0f; s.seed = 77u + (unsigned)t; s.halOn = false;
            texturePlan(s, f.W, f.H, f.tex);
        }
        // Reference: every frame alone, with a scratch of its own. Rendered a
        // few times first so the specialised kernels are compiled.
        for (int t = 0; t < T; ++t) {
            MetalScratch* scr = metalScratchCreate();
            std::string err;
            for (int w = 0; w < 2; ++w) if (!renderOne(fr[t], block, scr, err)) { printf("render failed: %s\n", err.c_str()); return 1; }
            [NSThread sleepForTimeInterval:2.5];
            if (!renderOne(fr[t], block, scr, err)) { printf("render failed: %s\n", err.c_str()); return 1; }
            const float* g = (const float*)fr[t].dst.contents;
            fr[t].ref.assign(g, g + (size_t)fr[t].W * fr[t].H * 4);
            metalScratchDestroy(scr);
        }
        // The test: one instance (one scratch), all the frames at once.
        MetalScratch* shared = metalScratchCreate();
        std::atomic<int> bad{0}, fail{0}, done{0};
        const int ROUNDS = 25;
        std::vector<std::thread> pool;
        for (int t = 0; t < T; ++t)
            pool.emplace_back([&, t] {
                @autoreleasepool {
                    for (int r = 0; r < ROUNDS; ++r) {
                        std::string err;
                        if (!renderOne(fr[t], block, shared, err)) { ++fail; continue; }
                        const float* g = (const float*)fr[t].dst.contents;
                        const size_t n = (size_t)fr[t].W * fr[t].H * 4;
                        double mx = 0;
                        for (size_t i = 0; i < n; ++i) {
                            const double e = std::fabs((double)g[i] - (double)fr[t].ref[i]);
                            if (!(e <= mx)) mx = std::isfinite(e) ? e : 1e9;
                        }
                        if (mx > 1e-5) ++bad;
                        ++done;
                    }
                }
            });
        for (auto& th : pool) th.join();
        metalScratchDestroy(shared);
        printf("frames %d  wrong %d  failed %d\n", done.load(), bad.load(), fail.load());
        printf(bad.load() == 0 && fail.load() == 0 ? "PASS\n" : "FAIL\n");
        return bad.load() == 0 && fail.load() == 0 ? 0 : 1;
    }
}
