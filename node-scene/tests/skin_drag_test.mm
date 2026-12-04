// Node DRT — Skin section responsiveness test (same code path as the plugin: metalRender).
// Simulates a grading session in UHD: the plugin is applied, left idle a few
// seconds (as when you open a clip), then every Skin control is used one after
// the other, the value changing at every frame like a slider being dragged, and
// the checkboxes/menus being flipped. Prints, per gesture, the slowest frame and
// the mean - a frame much slower than the others is a visible stall.
// Build (from the repo root, after ./build.sh):
//   clang++ -std=c++17 -O2 -fobjc-arc -Isrc/core -Igen -Iopenfx/include -Iopenfx/Support/include \
//     tests/skin_drag_test.mm tests/ofx_stub.cpp $(ls build/obj/*.o | grep -v bundle_drt_main) \
//     -framework Metal -framework Foundation -o build/skin_drag_test
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include "NodeOneMetal.h"
#include "NodeOnePlugin.h"
namespace nodeone { extern const PluginDef kPlugin_drt; }
using namespace nodeone;

static bool setParam(const PluginDef& def, std::vector<uint32_t>& block, const std::string& n, double v)
{
    for (int i = 0; i < def.nParams; ++i) {
        const ParamSpec& p = def.params[i];
        if (n != p.name) continue;
        if (p.offset >= kPluginOnly) return false;
        if (p.kind == kParamFloat) { float f = (float)v; std::memcpy(&block[p.offset / 4], &f, 4); }
        else { int32_t k = (int32_t)std::lround(v); std::memcpy(&block[p.offset / 4], &k, 4); }
        return true;
    }
    fprintf(stderr, "unknown param %s\n", n.c_str());
    return false;
}

struct Gesture { const char* name; const char* param; double from, to; int frames; };

int main(int argc, char** argv)
{
    @autoreleasepool {
        const int W = argc > 2 ? atoi(argv[1]) : 3840, H = argc > 2 ? atoi(argv[2]) : 2160;
        const double idle = getenv("IDLE") ? atof(getenv("IDLE")) : 12.0;
        const PluginDef& def = kPlugin_drt;
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        id<MTLCommandQueue> q = [dev newCommandQueue];
        printf("GPU %s  %dx%d  idle %.0f s before the gestures\n", dev.name.UTF8String, W, H, idle);

        std::vector<float> img((size_t)W * H * 4);
        unsigned s = 12345u;
        for (int y = 0; y < H; ++y)
            for (int x = 0; x < W; ++x) {
                float* p = &img[((size_t)y * W + x) * 4];
                s = s * 1664525u + 1013904223u;
                const float n = ((s >> 9) & 0xFFFF) / 65535.0f * 0.02f;
                const float u = (float)x / (W - 1), v = (float)y / (H - 1);
                float r = 0.08f + 0.75f * u, g = r * (0.9f + 0.2f * v), b = r * (1.1f - 0.4f * v);
                const float dx = x - W * 0.35f, dy = y - H * 0.45f;
                if (dx * dx + dy * dy < (H * 0.18f) * (H * 0.18f)) { r = 0.52f; g = 0.42f; b = 0.36f; }
                p[0] = r + n; p[1] = g + n; p[2] = b + n; p[3] = 1.0f;
            }
        id<MTLBuffer> src = [dev newBufferWithBytes:img.data() length:img.size() * 4 options:MTLResourceStorageModeShared];
        id<MTLBuffer> dst = [dev newBufferWithLength:img.size() * 4 options:MTLResourceStorageModeShared];

        std::vector<uint32_t> block(def.paramsSize / 4, 0u);
        for (int i = 0; i < def.nParams; ++i) {
            const ParamSpec& p = def.params[i];
            if (p.offset >= kPluginOnly) continue;
            if (p.kind == kParamFloat) { float v = (float)p.def; std::memcpy(&block[p.offset / 4], &v, 4); }
            else { int32_t v = (int32_t)std::lround(p.def); std::memcpy(&block[p.offset / 4], &v, 4); }
        }
        if (getenv("LOOK")) setParam(def, block, "look_preset", atof(getenv("LOOK")));
        MetalScratch* scr = metalScratchCreate();
        MetalJob j{};
        j.def = &def; j.params = block.data(); j.lut = nullptr; j.scratch = scr;
        j.commandQueue = (__bridge void*)q; j.srcBuffer = (__bridge void*)src; j.dstBuffer = (__bridge void*)dst;
        j.width = W; j.height = H; j.srcRowFloats = W * 4; j.dstRowFloats = W * 4; j.flipY = 1;
        std::string err;
        auto frame = [&]() {
            NSDate* t0 = [NSDate date];
            if (!metalRender(j, err)) { printf("render failed: %s\n", err.c_str()); exit(1); }
            id<MTLCommandBuffer> cb = [q commandBuffer]; [cb commit]; [cb waitUntilCompleted];
            return -[t0 timeIntervalSinceNow] * 1000.0;
        };
        // STEADY="a=1 b=2;c=3" : pour chaque jeu de reglages, rendu en continu
        // apres l'attente, temps moyen par image (diagnostic)
        if (const char* st = getenv("STEADY")) {
            std::string all = st;
            size_t a = 0;
            while (a <= all.size()) {
                size_t b = all.find(';', a); if (b == std::string::npos) b = all.size();
                std::string set = all.substr(a, b - a);
                char buf[512]; std::strncpy(buf, set.c_str(), 511); buf[511] = 0;
                for (char* t = std::strtok(buf, " "); t; t = std::strtok(nullptr, " ")) {
                    char* e = std::strchr(t, '='); if (!e) continue; *e = 0; setParam(def, block, t, atof(e + 1));
                }
                for (double t = 0; t < idle; t += 0.25) { frame(); [NSThread sleepForTimeInterval:0.25]; }
                double m = 0; for (int f = 0; f < 30; ++f) m += frame();
                printf("  steady %-50s %7.1f ms\n", set.c_str(), m / 30.0);
                a = b + 1;
            }
            return 0;
        }
        // the clip is opened: the plugin renders, then the user looks at it
        for (double t = 0; t < idle; t += 0.25) { frame(); [NSThread sleepForTimeInterval:0.25]; }

        static const Gesture G[] = {
            {"Trim Contrast 0 -> 0.4 (no skin)", "trim_con", 0.0, 0.4, 40},
            {"Trim Shadows 0 -> 0.5 (no skin)", "trim_sh", 0.0, 0.5, 40},
            {"Skin Saturation 0 -> 0.5", "skn_sat", 0.0, 0.5, 40},
            {"Skin Line 0 -> 1", "trim_skin", 0.0, 1.0, 40},
            {"Red -0.3 -> 0.3", "skn_r", -0.3, 0.3, 40},
            {"Skin Contrast 0 -> 0.6", "skn_con", 0.0, 0.6, 40},
            {"Softness 0.5 -> 1", "skn_soft", 0.5, 1.0, 40},
            {"Skin Hue 58 -> 45", "skn_hue", 58.0, 45.0, 40},
            {"Midtones 0 -> 0.8 (Light on)", "skin_mid", 0.0, 0.8, 40},
            {"Shadows 0 -> -0.6", "skin_sh", 0.0, -0.6, 40},
            {"Zone Pivot 0 -> 1.5", "skin_piv", 0.0, 1.5, 40},
            {"Show Mask on", "skin_zones", 1.0, 1.0, 20},
            {"Mask Opacity 1 -> 0.4", "skn_mop", 1.0, 0.4, 30},
            {"Show Mask off", "skin_zones", 0.0, 0.0, 20},
            {"Skin Check on", "skin_check", 1.0, 1.0, 20},
            {"Green -0.4 -> 0", "skn_g", -0.4, 0.0, 40},
            {"Skin Check off", "skin_check", 0.0, 0.0, 20},
            {"Bypass Skin on", "skin_bypass", 1.0, 1.0, 20},
            {"Bypass Skin off", "skin_bypass", 0.0, 0.0, 20},
            {"Skin Intensity 1 -> 0.5", "skin_int", 1.0, 0.5, 40},
            {"Look 250D (menu, skin on)", "look_preset", 1.0, 1.0, 40},
            {"Trim Contrast 0.4 -> 0 (skin on)", "trim_con", 0.4, 0.0, 40},
            {"Highlight Sat 0 -> 0.5 (skin on)", "trim_hs", 0.0, 0.5, 40},
        };
        const double dragSleep = getenv("DRAGSLEEP") ? atof(getenv("DRAGSLEEP")) : 0.02;
        double worstAll = 0;
        for (const Gesture& g : G) {
            std::vector<double> ms;
            for (int f = 0; f < g.frames; ++f) {
                const double v = g.frames > 1 ? g.from + (g.to - g.from) * f / (g.frames - 1) : g.to;
                setParam(def, block, g.param, v);
                ms.push_back(frame());
                [NSThread sleepForTimeInterval:dragSleep];   // the user's hand: ~30 changes per second with the render
            }
            double mx = *std::max_element(ms.begin(), ms.end()), mean = 0;
            for (double m : ms) mean += m;
            mean /= ms.size();
            worstAll = std::max(worstAll, mx);
            printf("  %-32s worst %7.1f ms   mean %6.1f ms\n", g.name, mx, mean);
        }
        printf("worst frame %.1f ms\n", worstAll);
        metalScratchDestroy(scr);
    }
    return 0;
}
