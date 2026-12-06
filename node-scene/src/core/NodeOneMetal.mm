// =============================================================================
//  NODE_ONE OFX — Metal backend (macOS)
// -----------------------------------------------------------------------------
//  The DCTL Metal source generated for each effect is compiled once per GPU
//  with fast-math OFF (IEEE-754, same numbers as the CPU path), cached, and
//  dispatched on the command queue the host gives us. Nothing waits on the GPU:
//  the host orders the work on its own queue.
//  Compile problems are written to ~/Library/Logs/NodeOne/<effect>.log.
// =============================================================================
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <vector>
#include <thread>

#include "NodeOneLut.h"
#include "NodeOneMetal.h"
#include "NodeMatte.h"
#include "NodeOneChain.h"
#include "NodeOnePlugin.h"
#include "lut_metal_src.h"
#include "NodeTexture.h"
#include "texture_metal_src.h"
#include "NodeDensity.h"
#include "NodeFilm.h"
#include "density_metal_src.h"

#if !__has_feature(objc_arc)
#error "NodeOneMetal.mm must be compiled with -fobjc-arc"
#endif

namespace nodeone {
namespace {

struct KernelDims {
    int32_t width, height, rowFloatsSrc, rowFloatsDst, flipY, pad0, pad1, pad2;
    int32_t matRow, matW, matH, msrc;   // V2.1 : l'entree Skin Matte et la source du masque peau
};

// V2.1 - L'ENTREE SKIN MATTE du rendu en cours, sur le fil qui encode (le rendu
// d'une instance est encode d'un bout a l'autre sur un seul fil) : chaque
// etage la lie a l'index 7. Rien de renseigne : la source, matRow 0.
struct MatteBind {
    void* buf = nullptr;
    int row = 0, w = 0, h = 0, src = 0;
    void* skb = nullptr;   // V2.1 : le fond de peau (index 8), ou rien
};
MatteBind& matteBind() { static thread_local MatteBind m; return m; }

struct Entry {
    id<MTLComputePipelineState> pso = nil;
    std::string error;
    bool compiling = false;
    bool done = false;
};

// Jamais detruits (V2.0) : des compilations en tache de fond peuvent encore
// se terminer pendant que l'application quitte ; un mutex deja detruit faisait
// alors avorter le processus a la fermeture.
std::mutex& gMutex = *new std::mutex;
std::condition_variable& gCv = *new std::condition_variable;
std::map<std::string, Entry>& gCache = *new std::map<std::string, Entry>;

std::string cacheKey(id<MTLDevice> dev, const PluginDef* def)
{
    return std::to_string((unsigned long long)dev.registryID) + "|" + def->identifier;
}

void writeLog(const PluginDef* def, const std::string& text)
{
    @autoreleasepool {
        NSString* dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/NodeOne"];
        [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString* file = [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"%s.log", def->identifier]];
        NSString* body = [NSString stringWithFormat:@"%@\n%s\n", [NSDate date], text.c_str()];
        [body writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
}

MTLCompileOptions* compileOptions()
{
    MTLCompileOptions* o = [MTLCompileOptions new];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    o.fastMathEnabled = NO;
#pragma clang diagnostic pop
    return o;
}

void startCompile(id<MTLDevice> dev, const PluginDef* def)
{
    const std::string key = cacheKey(dev, def);
    {
        std::lock_guard<std::mutex> lock(gMutex);
        Entry& e = gCache[key];
        if (e.compiling || e.done) return;
        e.compiling = true;
    }
    NSString* src = [NSString stringWithUTF8String:def->metalSource];
    NSString* fnName = [NSString stringWithUTF8String:def->metalKernelName];
    [dev newLibraryWithSource:src
                      options:compileOptions()
            completionHandler:^(id<MTLLibrary> lib, NSError* err) {
              id<MTLComputePipelineState> pso = nil;
              std::string msg;
              if (lib) {
                  id<MTLFunction> fn = [lib newFunctionWithName:fnName];
                  if (fn) {
                      NSError* perr = nil;
                      pso = [dev newComputePipelineStateWithFunction:fn error:&perr];
                      if (!pso) msg = perr ? perr.localizedDescription.UTF8String : "pipeline creation failed";
                  } else {
                      msg = "kernel entry point not found";
                  }
              } else {
                  msg = err ? err.localizedDescription.UTF8String : "Metal compile failed";
              }
              if (!msg.empty()) writeLog(def, msg);
              {
                  std::lock_guard<std::mutex> lock(gMutex);
                  Entry& e = gCache[key];
                  e.pso = pso;
                  e.error = msg;
                  e.done = true;
                  e.compiling = false;
              }
              gCv.notify_all();
            }];
}

id<MTLComputePipelineState> pipeline(id<MTLDevice> dev, const PluginDef* def, std::string& error)
{
    startCompile(dev, def);
    const std::string key = cacheKey(dev, def);
    std::unique_lock<std::mutex> lock(gMutex);
    gCv.wait(lock, [&] { return gCache[key].done; });
    Entry& e = gCache[key];
    error = e.error;
    return e.pso;
}

// =============================================================================
//  SPECIALISED KERNELS
// -----------------------------------------------------------------------------
//  The generic kernel reads every setting from the parameter block, so it has
//  to carry every branch of the DCTL at once: every look, every tonescale,
//  every display, every trim. That costs registers, the GPU runs it with few
//  threads in flight, and it is slow (57 ms per UHD frame on an M2 Pro with
//  the default settings).
//
//  A specialised kernel is the same source compiled with some settings fixed
//  (see NODEONE_SPEC_ in tools/dctl2ofx.py): every menu and checkbox, and any
//  slider sitting exactly at +0 or 1. The compiler removes what cannot run.
//  Same DCTL, same arithmetic, fast-math still off - and several times faster.
//
//  Variants are compiled in the background the first time a combination is
//  seen and kept. Until a variant is ready the generic kernel renders the
//  frame, so changing a menu never stalls playback.
// =============================================================================
struct SpecEntry {
    id<MTLComputePipelineState> pso = nil;
    bool compiling = false;
    bool failed = false;
    uint64_t lastUse = 0;
    double lastT = 0.0;      // derniere utilisation, en secondes (nowSeconds)
};
std::mutex& gSpecMutex = *new std::mutex;                                   // jamais detruits : voir gMutex
std::map<std::string, SpecEntry>& gSpec = *new std::map<std::string, SpecEntry>;
uint64_t gSpecClock = 0;
int gSpecInFlight = 0;
// V2.0.1 : 64 ne suffisait plus. Chaque instance du plugin garde ses noyaux
// (specialise, |SKRT, |FRT : 7 chacun avec la peau), et avec 3 Node DRT dans un
// projet le cache debordait PENDANT LA LECTURE : le moins recemment servi - un
// noyau de l'image en cours - etait jete, recompile, rejete... la lecture
// n'etait plus fluide. Plus de place, et un noyau servi dans les 5 dernieres
// secondes n'est jamais jete (sauf au-dela de kSpecHard).
const size_t kSpecMax = 256;       // variants kept per process
const size_t kSpecHard = 1024;     // au-dela, meme un noyau en service peut partir
const double kSpecHot = 5.0;       // secondes : un noyau servi recemment est garde
const int kSpecMaxInFlight = 4;    // compiles running at once

// Key + macros for the settings in this parameter block. A float is fixed only
// when its bits are exactly +0.0f or 1.0f, so the constant is the value itself.
// REGLER SANS ATTENTE (V2.0, decembre 2026). Une variante specialisee fige
// les reglages a 0 ou 1 : chaque slider qui quitte 0 (ou une case qui change)
// en demande une autre, a compiler - quelques secondes - pendant lesquelles un
// noyau bien plus lent rendait l'image (jusqu'a 0.6 s par image en UHD avec la
// peau). D'ou deux etages :
//   - "reglages au rendu" (runtime) : AUCUN slider n'y est fige (les menus
//     et cases, si, sauf ceux de Skin) - valable quelle que soit la valeur des
//     sliders, compilee d'avance en tache de fond : c'est elle qui rend pendant
//     qu'on bouge un slider ;
//   - la variante entierement specialisee, compilee seulement quand les
//     reglages ne bougent plus (kSettle), une a la fois - aucune compilation ne
//     dispute le processeur et le GPU a l'image pendant qu'on regle - et prise
//     des qu'elle est prete (la plus rapide en lecture).
// Meme calcul, meme image dans les deux cas : seule la vitesse change.
const double kSettle = 1.2;   // secondes sans changement de reglage
double nowSeconds()
{
    return std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count();
}
uint64_t paramsHash(const void* p, size_t n, int salt)
{
    uint64_t h = 1469598103934665603ull ^ (uint64_t)salt;
    const uint8_t* b = static_cast<const uint8_t*>(p);
    for (size_t i = 0; i < n; ++i) { h ^= b[i]; h *= 1099511628211ull; }
    return h;
}

bool isSkinParam(const char* n)
{
    return std::strncmp(n, "skn_", 4) == 0 || std::strncmp(n, "skin_", 5) == 0 || std::strcmp(n, "trim_skin") == 0;
}

std::string specKey(id<MTLDevice> dev, const PluginDef* def, const void* params, NSMutableDictionary* macros,
                    int skinPrepass, int skinFeat, int offStage = -1, int offNT = 0, int offLast = 0,
                    int tier = 0)
{
    std::string key = std::to_string((unsigned long long)dev.registryID) + "|" + def->identifier;
    // NODE DRT v3 - DRT Off en etages : un noyau par passe (voir offStages).
    if (offStage >= 0) {
        key += "|OFF=" + std::to_string(offStage) + "/" + std::to_string(offNT) + (offLast ? "L" : "");
        if (macros) {
            macros[@"NODEONE_OFF_STAGE"] = [NSString stringWithFormat:@"%d", offStage];
            macros[@"NODEONE_OFF_NT"] = [NSString stringWithFormat:@"%d", offNT];
            if (!offLast) macros[@"NODEONE_OFF_NOWRITE"] = @"1";
        }
    }
    // Skin mask pre-pass (see skinPasses): the pre-pass kernel for one look
    // pass, or the main kernel that reads what the pre-passes wrote.
    if (skinPrepass >= 0) {
        key += "|SKINPRE=" + std::to_string(skinPrepass);
        if (macros) macros[@"NODEONE_SKIN_PREPASS"] = [NSString stringWithFormat:@"%d", skinPrepass];
        // releve de la dominante (3, 4) : il n'ecrit que son petit tampon (l'etage
        // 5, la cle floutee, ecrit son plan comme les autres)
        if (macros && (skinPrepass == 3 || skinPrepass == 4 || skinPrepass == 6 || skinPrepass == 7))
            macros[@"NODEONE_OFF_NOWRITE"] = @"1";   // V2.1 : 6, 7 le fond de peau, dans son tampon
    }
    {   // film print tables: their presence is fixed for the session
        int fn = 0; unsigned long fb = 0;
        if (filmTablesHalf(fn, fb)) {
            key += "|FILM";
            if (macros) macros[@"NODEONE_FILM_OK"] = @"1";
        }
    }
    if (skinFeat > 0) {
        key += "|SKINFEAT=" + std::to_string(skinFeat);
        if (macros) macros[@"NODEONE_SKIN_FEAT"] = [NSString stringWithFormat:@"%d", skinFeat];
    }
    // etages (voir "REGLER SANS ATTENTE") : 1 = peau au rendu, 2 = tous les
    // sliders (et la peau) au rendu, 3 = tout au rendu (le pre-calcul de peau
    // seul est garde : une seule compilation par session, valable pour tous
    // les reglages - le dernier filet)
    if (tier == 1) key += "|SKRT";
    if (tier == 2) key += "|FRT";
    if (tier == 3) { key += "|GEN"; return key; }
    const uint8_t* b = static_cast<const uint8_t*>(params);
    for (int i = 0; i < def->nParams; ++i) {
        const ParamSpec& p = def->params[i];
        if (p.offset >= kPluginOnly) continue;      // plugin-only / synthetic: not in the block
        if (tier >= 1 && isSkinParam(p.name)) continue;
        if (tier == 2 && p.kind == kParamFloat) continue;
        uint32_t bits = 0;
        std::memcpy(&bits, b + p.offset, 4);
        std::string val;
        if (p.kind == kParamFloat) {
            if (bits == 0x00000000u) val = "0.0f";
            else if (bits == 0x3F800000u) val = "1.0f";
            else continue;
        } else {
            val = "(" + std::to_string((int32_t)bits) + ")";
        }
        key += "|";
        key += p.name;
        key += "=";
        key += val;
        if (macros)
            macros[[NSString stringWithFormat:@"NODEONE_SPEC_%s", p.name]] = [NSString stringWithUTF8String:val.c_str()];
    }
    return key;
}

void specEvict()   // gSpecMutex held
{
    // Les variantes "au rendu" (|SKRT, |FRT) sont gardees en dernier : ce sont
    // elles qui evitent toute attente quand on touche a la section Skin. Et un
    // noyau servi depuis moins de kSpecHot secondes n'est jamais jete tant que
    // le cache reste sous kSpecHard : c'est celui de l'image qu'on lit.
    const double tNow = nowSeconds();
    while (gSpec.size() > kSpecMax) {
        auto victim = gSpec.end();
        const int npass = gSpec.size() > kSpecHard ? 3 : 2;
        for (int pass = 0; pass < npass && victim == gSpec.end(); ++pass)
            for (auto it = gSpec.begin(); it != gSpec.end(); ++it) {
                if (it->second.compiling) continue;
                if (pass < 2 && tNow - it->second.lastT < kSpecHot) continue;
                if (pass == 0 && (it->first.find("|SKRT") != std::string::npos || it->first.find("|FRT") != std::string::npos ||
                                  it->first.find("|GEN") != std::string::npos)) continue;
                if (victim == gSpec.end() || it->second.lastUse < victim->second.lastUse) victim = it;
            }
        if (victim == gSpec.end()) return;
        gSpec.erase(victim);
    }
}

// Non-blocking: the specialised pipeline when it is ready, nil otherwise (and
// its compile is started if it was not already).
id<MTLComputePipelineState> specializedPipeline(id<MTLDevice> dev, const PluginDef* def, const void* params,
                                                int skinPrepass = -1, int skinFeat = 0,
                                                int offStage = -1, int offNT = 0, int offLast = 0,
                                                int tier = 0, bool startIfMissing = true,
                                                int maxInFlight = kSpecMaxInFlight)
{
    if (!dev || !def || !params || !def->metalSource) return nil;
    const std::string key = specKey(dev, def, params, nil, skinPrepass, skinFeat, offStage, offNT, offLast, tier);
    {
        std::lock_guard<std::mutex> lock(gSpecMutex);
        auto it = gSpec.find(key);
        if (it != gSpec.end()) {
            it->second.lastUse = ++gSpecClock;
            it->second.lastT = nowSeconds();
            return it->second.pso;      // nil while compiling or if it failed
        }
        if (!startIfMissing) return nil;                      // simple consultation
        if (gSpecInFlight >= maxInFlight) return nil;        // try again next frame
        SpecEntry& e = gSpec[key];
        e.compiling = true;
        e.lastUse = ++gSpecClock;
        e.lastT = nowSeconds();
        ++gSpecInFlight;
        specEvict();
    }
    NSMutableDictionary* macros = [NSMutableDictionary dictionary];
    specKey(dev, def, params, macros, skinPrepass, skinFeat, offStage, offNT, offLast, tier);
    MTLCompileOptions* o = compileOptions();
    o.preprocessorMacros = macros;
    NSString* src = [NSString stringWithUTF8String:def->metalSource];
    NSString* fnName = [NSString stringWithUTF8String:def->metalKernelName];
    [dev newLibraryWithSource:src
                      options:o
            completionHandler:^(id<MTLLibrary> lib, NSError* err) {
              id<MTLComputePipelineState> pso = nil;
              std::string msg;
              if (lib) {
                  id<MTLFunction> fn = [lib newFunctionWithName:fnName];
                  if (fn) {
                      NSError* perr = nil;
                      pso = [dev newComputePipelineStateWithFunction:fn error:&perr];
                      if (!pso) msg = perr ? perr.localizedDescription.UTF8String : "pipeline creation failed";
                  } else {
                      msg = "kernel entry point not found";
                  }
              } else {
                  msg = err ? err.localizedDescription.UTF8String : "Metal compile failed";
              }
              if (!msg.empty()) writeLog(def, "specialised kernel: " + msg);
              std::lock_guard<std::mutex> lock(gSpecMutex);
              --gSpecInFlight;
              SpecEntry& e = gSpec[key];
              e.pso = pso;
              e.failed = (pso == nil);
              e.compiling = false;
            }];
    return nil;
}

// SKIN MASK PRE-PASS. The skin mask averages 17 (33 with Mask Edge Softness)
// samples around each pixel, and each sample used to redo the whole scene
// colour path of its pixel (log curve, white balance, gamut, look space, skin
// windows). That part depends only on the sampled pixel: a pre-pass of the same
// kernel (NODEONE_SKIN_PREPASS) writes it once per pixel, and the main kernel
// (NODEONE_SKIN_FEAT) reads it - the same skin_tap() of the DCTL, computed once
// instead of 17 to 33 times.
// Returns how many look passes need the pre-pass (0: skin mask not in use, or
// not this effect; 2 when Look Intensity renders the picture twice). This
// mirrors the DCTL's own conditions; if it ever disagreed, the result would
// only be slower, never different: the main kernel computes any pass it was
// not given.
float specParamF(const PluginDef* def, const void* params, const char* name, bool& found)
{
    for (int i = 0; i < def->nParams; ++i)
        if (std::strcmp(def->params[i].name, name) == 0 && def->params[i].offset < kPluginOnly) {
            found = true;
            const uint8_t* b = static_cast<const uint8_t*>(params) + def->params[i].offset;
            if (def->params[i].kind == kParamFloat) { float v; std::memcpy(&v, b, 4); return v; }
            int32_t v; std::memcpy(&v, b, 4); return (float)v;
        }
    found = false;
    return 0.0f;
}
int skinPasses(const PluginDef* def, const void* params)
{
    // V2.0 (decembre 2026) : la cle de NODE_SKIN. Elle ne depend que de la
    // source, pas du look : plan 0 ce que chaque pixel apporte a la cle
    // (skn_tap) ; avec Light, plan 1 sa couleur en DWG lineaire (skn_tapc) et
    // plan 2 Light sur sa grille (skn_light_at, lit le plan 1). Memes
    // conditions que le DCTL (skn_col, skn_lig, skn_need).
    bool ok = true, f = false;
    auto P = [&](const char* n) { const float v = specParamF(def, params, n, f); ok = ok && f; return v; };
    const float byp = P("skin_bypass"), inten = P("skin_int");
    const float colByp = P("skin_col_bypass"), lightByp = P("skin_light_bypass");
    const float sat = P("skn_sat"), lum = P("skn_lum"), con = P("skn_con"), r = P("skn_r"), g = P("skn_g"), b = P("skn_b"), rb = P("skn_rbal");
    const float hi = P("skin_hi"), mid = P("skin_mid"), sh = P("skin_sh");
    const float line = P("trim_skin");
    const float zones = P("skin_zones"), chk = P("skin_check");
    bool f2 = false;   // V2.1 : Evenness, Shine, Tone Match (absents d'un autre effet : 0)
    const float ev = specParamF(def, params, "skn_even", f2), shn = specParamF(def, params, "skn_shine", f2),
                tmt = specParamF(def, params, "skn_tmatch", f2);
    if (!ok) return 0;
    const float I = byp != 0.0f ? 0.0f : std::fmin(std::fmax(inten, 0.0f), 1.0f);
    const bool col = colByp == 0.0f && I > 0.0f && (sat != 0.0f || lum != 0.0f || con != 0.0f || r != 0.0f || g != 0.0f || b != 0.0f || rb > 0.0f ||
                                                     line > 0.0f);   // Skin Line : ponderee par la cle
    const bool lig = lightByp == 0.0f && I > 0.0f && (hi != 0.0f || mid != 0.0f || sh != 0.0f);
    // Light : un troisieme plan, Light calcule sur sa grille (plan 2, qui lit
    // le plan 1). Sans Light, la cle seule suffit (plan 0).
    if (lig) return 3;
    // V2.1 : le fond de peau (etage 6) relit la couleur de ses echantillons a
    // la source : pas besoin du plan 1 en pleine resolution
    if (I > 0.0f && (ev > 0.0f || shn > 0.0f || tmt > 0.0f)) return 1;
    return (col || zones == 1.0f || chk == 1.0f) ? 1 : 0;
}

// V2.1 : Evenness / Shine / Tone Match actifs (memes conditions que skn_ret du
// DCTL) - les etages 6 et 7 (le fond de peau) tournent alors.
bool skinRetouch(const PluginDef* def, const void* params)
{
    bool f = false, ok = true;
    auto P = [&](const char* n) { const float v = specParamF(def, params, n, f); ok = ok && f; return v; };
    const float byp = P("skin_bypass"), inten = P("skin_int");
    const float ev = P("skn_even"), shn = P("skn_shine"), tmt = P("skn_tmatch");
    if (!ok || byp != 0.0f) return false;
    return std::fmin(std::fmax(inten, 0.0f), 1.0f) > 0.0f && (ev > 0.0f || shn > 0.0f || tmt > 0.0f);
}

// NODE DRT v3 - DRT Off, chemin complet : le meme choix que le DCTL (off_full,
// off_nT). Rendu en etages - un noyau par passe, l'etat entre les passes dans
// un tampon - au lieu d'une boucle de 3 ou 4 passes dans un seul noyau, que le
// GPU executait a moins de la moitie de sa vitesse. Meme calcul, meme
// resultat. Renvoie le nombre d'etages (0 : pas d'etages) et nT.
int offStages(const PluginDef* def, const void* params, int& nT)
{
    nT = 1; (void)def; (void)params; return 0;   // NODE SCENE : pas de rendu d'affichage, donc pas d'etages
    bool ok = true, f = false;
    auto P = [&](const char* n) { const float v = specParamF(def, params, n, f); ok = ok && f; return v; };
    nT = 1;
    if (P("drt_mode") != 1.0f || !ok) return 0;
    const float lookByp = P("look_bypass"), lookI = P("look_intensity"), lookPre = P("look_preset");
    const float t = lookByp != 0.0f ? 0.0f : std::fmin(std::fmax(lookI, 0.0f), 1.0f);
    const bool look = t > 0.0f && lookPre != 0.0f;
    const float cwp = P("_cwp");
    const bool dtool = (P("cw_bypass") == 0.0f && cwp >= 1.0f && cwp <= 3.0f) ||
                       (P("tone_bypass") == 0.0f && P("print_tone_sel") > 1.0f && P("tone_intensity") > 0.0f) ||
                       (P("tone_curve_bypass") == 0.0f && P("tonescale_preset") != 0.0f) ||
                       (P("col_bypass") == 0.0f && (P("col_chroma") != 1.0f || P("col_ptw") != 1.0f)) ||
                       (P("trim_hl_bypass") == 0.0f && (P("trim_hp") != 0.0f || P("trim_hd") != 0.0f || P("trim_hs") != 0.0f ||
                                                        P("trim_br") != 0.0f || P("trim_sh") != 0.0f)) ||
                       (P("trim_con_bypass") == 0.0f && (P("trim_blift") > 0.0f || P("trim_wroll") > 0.0f)) ||
                       (P("skin_col_bypass") == 0.0f && P("skin_bypass") == 0.0f && P("trim_skin")*P("skin_int") > 0.0f);
    const bool full = look || dtool || P("crv_enable") == 1.0f || P("fc_overlay") == 1.0f || P("skin_zones") == 1.0f ||
                      P("skin_check") == 1.0f || P("trial_mark") == 1.0f;
    if (!ok || !full) return 0;
    nT = (look && t < 1.0f) ? 2 : 1;
    return nT + 2;
}

} // namespace

// =============================================================================
//  Per-instance GPU scratch: the buffers the LUT stage and the chain render
//  through, plus the uploaded LUT table. Kept alive between frames.
// =============================================================================
struct MetalScratch {
    id<MTLBuffer> buf[2] = {nil, nil};
    NSUInteger bytes = 0;
    id<MTLBuffer> lutBuf = nil;      // the uploaded LUT table
    const Lut3D* lutHeld = nullptr;  // which LUT it holds, to avoid re-uploading
    id<MTLBuffer> input = nil;       // copy of the source for an in-place spatial render
    NSUInteger inputBytes = 0;
    // Texture stage (grain + halation): its output, the halation source, its
    // half-resolution copy, the six-term blur pass, the blurred source, and
    // the horizontal grain pass. Grown as needed, kept between frames.
    id<MTLBuffer> tex[6] = {nil, nil, nil, nil, nil, nil};
    NSUInteger texBytes[6] = {0, 0, 0, 0, 0, 0};
    // kernel tables of the texture stage (halation, halo softness, grain)
    id<MTLBuffer> tbl[3] = {nil, nil, nil};
    std::vector<float> tblData[3];
    // Density Pro: key, its blur ping-pong, the stage output
    id<MTLBuffer> dens[5] = {nil, nil, nil, nil, nil};
    NSUInteger densBytes[5] = {0, 0, 0, 0, 0};
    // skin mask pre-pass: one W x H x 4 plane per look pass
    id<MTLBuffer> skin = nil;
    NSUInteger skinBytes = 0;
    // V2.0.1 : releve de la dominante de la cle peau (64 x 36 blocs x 2 + les gains)
    id<MTLBuffer> surv = nil;
    // V2.1 : le fond de peau (grilles fine, locale, visage)
    id<MTLBuffer> skb = nil;
    NSUInteger skbBytes = 0;
    // reglages stables de CETTE instance (voir kSettle) : leur empreinte,
    // depuis quand, et un compteur qui annule une compilation differee
    uint64_t stHash = 0;
    double stSince = 0.0;
    std::shared_ptr<std::atomic<uint64_t>> stGen = std::make_shared<std::atomic<uint64_t>>(0);
    // DRT Off en etages : 3 tranches W x H x 4 (cible, sa courbe, scene corrigee)
    id<MTLBuffer> offState = nil;
    NSUInteger offBytes = 0;
    // CONCURRENT RENDERS. On the Deliver page the host renders several frames
    // of one instance at the same time, sometimes on another queue or GPU than
    // the viewer's. The buffers above belong to one render at a time:
    //   m         held while a render encodes with them;
    //   dev       the GPU they were made on - another GPU starts from nothing;
    //   lastCb    the last render that used them, and lastQueue its queue. The
    //             same queue runs its command buffers in order; a render on
    //             another queue first waits for that one to finish.
    std::mutex m;
    id<MTLDevice> dev = nil;
    id<MTLCommandBuffer> lastCb = nil;
    id<MTLCommandQueue> lastQueue = nil;   // held, so its address is never reused
};

// Called with s->m held, before a render touches the scratch buffers.
static void scratchBegin(MetalScratch* s, id<MTLDevice> dev, id<MTLCommandQueue> queue)
{
    if (s->lastCb && s->lastQueue != queue) [s->lastCb waitUntilCompleted];
    if (s->dev != dev) {
        if (s->lastCb) [s->lastCb waitUntilCompleted];
        s->buf[0] = nil; s->buf[1] = nil; s->bytes = 0;
        s->lutBuf = nil; s->lutHeld = nullptr;
        s->input = nil; s->inputBytes = 0;
        for (int i = 0; i < 6; ++i) { s->tex[i] = nil; s->texBytes[i] = 0; }
        for (int i = 0; i < 3; ++i) { s->tbl[i] = nil; s->tblData[i].clear(); }
        for (int i = 0; i < 5; ++i) { s->dens[i] = nil; s->densBytes[i] = 0; }
        s->skin = nil; s->skinBytes = 0; s->surv = nil; s->skb = nil; s->skbBytes = 0;
        s->offState = nil; s->offBytes = 0;
        s->dev = dev;
    }
    if (s->lastQueue != queue) { s->lastCb = nil; s->lastQueue = nil; }
}

// Called with s->m held, once the render's command buffer is committed.
static void scratchEnd(MetalScratch* s, id<MTLCommandBuffer> cb, id<MTLCommandQueue> queue)
{
    s->lastCb = cb;
    s->lastQueue = queue;
}

MetalScratch* metalScratchCreate() { return new MetalScratch(); }

void metalScratchDestroy(MetalScratch* s)
{
    if (!s) return;
    @autoreleasepool {
        s->buf[0] = nil;
        s->buf[1] = nil;
        s->lutBuf = nil;
        s->input = nil;
        for (int i = 0; i < 6; ++i) s->tex[i] = nil;
        for (int i = 0; i < 3; ++i) s->tbl[i] = nil;
        for (int i = 0; i < 5; ++i) s->dens[i] = nil;
        s->skin = nil;
        s->skb = nil;
        if (s->lastCb) [s->lastCb waitUntilCompleted];
        s->lastCb = nil;
        s->lastQueue = nil;
        s->dev = nil;
    }
    delete s;
}

namespace {

// ---- SONDE : sous-echantillonnage ponctuel vers un tampon lisible CPU --------
// Le noyau est minuscule et fixe, donc compile une fois et garde. S'il echoue,
// on ne sonde pas - la mesure rendra simplement "rien d'exploitable" au lieu de
// tomber.
// FILM PRINT TABLES on this GPU (11 MB, float16), uploaded once per device.
// nil with n = 0 when the plugin carries no tables.
id<MTLBuffer> filmBuffer(id<MTLDevice> dev, int& n)
{
    static std::mutex& m = *new std::mutex;   // jamais detruit : une compilation en tache de fond peut finir apres la sortie
    static std::map<unsigned long long, id<MTLBuffer>> cache;
    unsigned long bytes = 0;
    const void* data = filmTablesHalf(n, bytes);
    if (!data || !dev) { n = 0; return nil; }
    std::lock_guard<std::mutex> lock(m);
    auto it = cache.find(dev.registryID);
    if (it != cache.end()) return it->second;
    id<MTLBuffer> b = [dev newBufferWithBytes:data length:bytes options:MTLResourceStorageModeShared];
    if (!b) { n = 0; return nil; }
    cache[dev.registryID] = b;
    return b;
}

// Encodes one stage: input buffer -> output buffer, through that stage's kernel.
void encodeStage(id<MTLCommandBuffer> cb, id<MTLComputePipelineState> pso, const void* params, size_t paramsSize,
                 id<MTLBuffer> in, int inRowFloats, id<MTLBuffer> out, int outRowFloats, int W, int H, int flipY,
                 id<MTLBuffer> aux = nil, NSUInteger outOffset = 0, id<MTLBuffer> ost = nil,
                 int gridW = 0, int gridH = 0)
{
    int filmN = 0;
    id<MTLBuffer> film = filmBuffer(pso.device, filmN);
    const MatteBind& mb = matteBind();
    id<MTLBuffer> mat = mb.buf ? (__bridge id<MTLBuffer>)mb.buf : nil;
    KernelDims d = {W, H, inRowFloats, outRowFloats, flipY, filmN, 0, 0,
                    mat ? mb.row : 0, mat ? mb.w : 0, mat ? mb.h : 0, mb.src};
    id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
    [enc setComputePipelineState:pso];
    [enc setBytes:params length:paramsSize atIndex:0];
    [enc setBuffer:in offset:0 atIndex:1];
    [enc setBuffer:out offset:outOffset atIndex:2];
    [enc setBytes:&d length:sizeof(d) atIndex:3];
    [enc setBuffer:(aux ? aux : in) offset:0 atIndex:4];   // skin pre-pass values (unused otherwise)
    [enc setBuffer:(film ? film : in) offset:0 atIndex:5]; // film print tables (filmN = 0: none)
    [enc setBuffer:(ost ? ost : in) offset:0 atIndex:6];   // DRT Off en etages : l'etat entre passes
    [enc setBuffer:(mat ? mat : in) offset:0 atIndex:7];   // V2.1 : Skin Matte (matRow 0 : aucun)
    id<MTLBuffer> skb = mb.skb ? (__bridge id<MTLBuffer>)mb.skb : nil;
    [enc setBuffer:(skb ? skb : in) offset:0 atIndex:8];   // V2.1 : fond de peau (lu seulement s'il sert)
    const NSUInteger tw = pso.threadExecutionWidth;
    const NSUInteger th = MAX((NSUInteger)1, pso.maxTotalThreadsPerThreadgroup / tw);
    const MTLSize tg = MTLSizeMake(tw, MIN(th, (NSUInteger)8), 1);
    // gridW / gridH : ne lancer que ce coin de l'image (releve de la dominante)
    const NSUInteger gw = (NSUInteger)(gridW > 0 && gridW < W ? gridW : W);
    const NSUInteger gh = (NSUInteger)(gridH > 0 && gridH < H ? gridH : H);
    const MTLSize grid = MTLSizeMake((gw + tg.width - 1) / tg.width,
                                     (gh + tg.height - 1) / tg.height, 1);
    [enc dispatchThreadgroups:grid threadsPerThreadgroup:tg];
    [enc endEncoding];
}

struct LutKernelParams {
    int32_t width, height, rowFloatsSrc, rowFloatsDst;
    int32_t size, conv, tf, pad2;          // NODE DRT v3 : conversion de sortie
    float dmin0, dmin1, dmin2, dpad0;
    float dmax0, dmax1, dmax2, dpad1;
    float m[12];                           // m0..m8 + 3 de remplissage, comme LutParams (Metal)
};

// The LUT kernel is the same for every effect, so one pipeline per device.
id<MTLComputePipelineState> lutPipeline(id<MTLDevice> dev, std::string& error)
{
    static std::mutex& m = *new std::mutex;   // jamais detruit : une compilation en tache de fond peut finir apres la sortie
    static std::map<unsigned long long, id<MTLComputePipelineState>> cache;
    static std::map<unsigned long long, std::string> errors;
    const unsigned long long key = dev.registryID;
    {
        std::lock_guard<std::mutex> lock(m);
        auto it = cache.find(key);
        if (it != cache.end()) return it->second;
        auto e = errors.find(key);
        if (e != errors.end()) { error = e->second; return nil; }
    }
    NSError* err = nil;
    MTLCompileOptions* o = [MTLCompileOptions new];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    o.fastMathEnabled = NO;
#pragma clang diagnostic pop
    id<MTLLibrary> lib = [dev newLibraryWithSource:[NSString stringWithUTF8String:kLutMetalSource]
                                           options:o
                                             error:&err];
    id<MTLComputePipelineState> pso = nil;
    std::string msg;
    if (lib) {
        id<MTLFunction> fn = [lib newFunctionWithName:@"node_one_main"];
        if (fn) {
            NSError* perr = nil;
            pso = [dev newComputePipelineStateWithFunction:fn error:&perr];
            if (!pso) msg = perr ? perr.localizedDescription.UTF8String : "LUT pipeline creation failed";
        } else {
            msg = "LUT kernel entry point not found";
        }
    } else {
        msg = err ? err.localizedDescription.UTF8String : "LUT kernel compile failed";
    }
    std::lock_guard<std::mutex> lock(m);
    if (pso) cache[key] = pso; else { errors[key] = msg; error = msg; }
    return pso;
}

// Uploads the table once and keeps it on the instance.
id<MTLBuffer> lutBuffer(id<MTLDevice> dev, MetalScratch* s, const Lut3D* lut)
{
    if (s->lutBuf && s->lutHeld == lut) return s->lutBuf;
    id<MTLBuffer> b = [dev newBufferWithBytes:lut->data.data()
                                       length:lut->data.size() * sizeof(float)
                                      options:MTLResourceStorageModeShared];
    if (!b) return nil;
    s->lutBuf = b;
    s->lutHeld = lut;
    return b;
}

void encodeLut(id<MTLCommandBuffer> cb, id<MTLComputePipelineState> pso, const Lut3D& lut, id<MTLBuffer> table,
               id<MTLBuffer> in, int inRowFloats, id<MTLBuffer> out, int outRowFloats, int W, int H,
               const LutOutConv* conv = nullptr)
{
    LutKernelParams p = {W, H, inRowFloats, outRowFloats, lut.size, 0, 0, 0,
                         lut.domainMin[0], lut.domainMin[1], lut.domainMin[2], 0.0f,
                         lut.domainMax[0], lut.domainMax[1], lut.domainMax[2], 0.0f,
                         {1.f, 0.f, 0.f, 0.f, 1.f, 0.f, 0.f, 0.f, 1.f, 0.f, 0.f, 0.f}};
    if (conv && conv->on) {
        p.conv = 1;
        p.tf = conv->tf;
        for (int i = 0; i < 9; ++i) p.m[i] = conv->m[i];
    }
    id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
    [enc setComputePipelineState:pso];
    [enc setBytes:&p length:sizeof(p) atIndex:0];
    [enc setBuffer:in offset:0 atIndex:1];
    [enc setBuffer:out offset:0 atIndex:2];
    [enc setBuffer:table offset:0 atIndex:3];
    const NSUInteger tw = pso.threadExecutionWidth;
    const NSUInteger th = MAX((NSUInteger)1, pso.maxTotalThreadsPerThreadgroup / tw);
    const MTLSize tg = MTLSizeMake(tw, MIN(th, (NSUInteger)8), 1);
    const MTLSize grid = MTLSizeMake(((NSUInteger)W + tg.width - 1) / tg.width,
                                     ((NSUInteger)H + tg.height - 1) / tg.height, 1);
    [enc dispatchThreadgroups:grid threadsPerThreadgroup:tg];
    [enc endEncoding];
}

void blitCopy(id<MTLCommandBuffer> cb, id<MTLBuffer> src, int srcRowFloats, id<MTLBuffer> dst, int dstRowFloats,
              int W, int H)
{
    id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
    if (srcRowFloats == dstRowFloats) {
        [blit copyFromBuffer:src sourceOffset:0 toBuffer:dst destinationOffset:0
                        size:(NSUInteger)srcRowFloats * H * sizeof(float)];
    } else {
        const NSUInteger rowBytes = (NSUInteger)W * 4 * sizeof(float);
        for (int r = 0; r < H; ++r)
            [blit copyFromBuffer:src sourceOffset:(NSUInteger)r * srcRowFloats * sizeof(float)
                        toBuffer:dst destinationOffset:(NSUInteger)r * dstRowFloats * sizeof(float)
                            size:rowBytes];
    }
    [blit endEncoding];
}

// =============================================================================
//  Texture stage (grain + halation) on the GPU: the passes of textureCPU().
// =============================================================================
enum { TX_SRC, TX_DOWN, TX_HH, TX_HV, TX_SH, TX_SV, TX_GH, TX_FINAL, TX_N };

struct TexturePsos { id<MTLComputePipelineState> p[TX_N]; };

bool texturePipelines(id<MTLDevice> dev, TexturePsos& out, std::string& error)
{
    static std::mutex& m = *new std::mutex;   // jamais detruit : une compilation en tache de fond peut finir apres la sortie
    static std::map<unsigned long long, TexturePsos> cache;
    static std::map<unsigned long long, std::string> errors;
    const unsigned long long key = dev.registryID;
    std::lock_guard<std::mutex> lock(m);
    auto it = cache.find(key);
    if (it != cache.end()) { out = it->second; return true; }
    auto e = errors.find(key);
    if (e != errors.end()) { error = e->second; return false; }
    NSError* err = nil;
    id<MTLLibrary> lib = [dev newLibraryWithSource:[NSString stringWithUTF8String:kTextureMetalSource]
                                           options:compileOptions()
                                             error:&err];
    std::string msg;
    TexturePsos ps;
    static const char* const names[TX_N] = {"tx_src", "tx_down", "tx_hh", "tx_hv", "tx_sh", "tx_sv", "tx_gh", "tx_final"};
    if (!lib) msg = err ? err.localizedDescription.UTF8String : "texture kernels compile failed";
    for (int i = 0; i < TX_N && msg.empty(); ++i) {
        id<MTLFunction> fn = [lib newFunctionWithName:[NSString stringWithUTF8String:names[i]]];
        if (!fn) { msg = std::string("texture kernel ") + names[i] + " not found"; break; }
        NSError* perr = nil;
        ps.p[i] = [dev newComputePipelineStateWithFunction:fn error:&perr];
        if (!ps.p[i]) msg = perr ? perr.localizedDescription.UTF8String : "texture pipeline creation failed";
    }
    if (!msg.empty()) { errors[key] = msg; error = msg; return false; }
    cache[key] = ps;
    out = ps;
    return true;
}

id<MTLBuffer> texBuffer(id<MTLDevice> dev, MetalScratch* s, int i, NSUInteger bytes)
{
    bytes = MAX(bytes, (NSUInteger)16);
    if (s->texBytes[i] < bytes || !s->tex[i]) {
        s->tex[i] = [dev newBufferWithLength:bytes options:MTLResourceStorageModePrivate];
        s->texBytes[i] = s->tex[i] ? bytes : 0;
    }
    return s->tex[i];
}

void dispatch2D(id<MTLComputeCommandEncoder> enc, id<MTLComputePipelineState> pso, int w, int h)
{
    const NSUInteger tw = pso.threadExecutionWidth;
    const NSUInteger th = MAX((NSUInteger)1, pso.maxTotalThreadsPerThreadgroup / tw);
    const MTLSize tg = MTLSizeMake(tw, MIN(th, (NSUInteger)8), 1);
    const MTLSize grid = MTLSizeMake(((NSUInteger)w + tg.width - 1) / tg.width, ((NSUInteger)h + tg.height - 1) / tg.height, 1);
    [enc dispatchThreadgroups:grid threadsPerThreadgroup:tg];
}

// small tables go inline, larger ones in a buffer kept on the instance and
// re-uploaded only when the table changes (not on every frame).
void setTable(id<MTLComputeCommandEncoder> enc, id<MTLDevice> dev, MetalScratch* s, int slot,
              const std::vector<float>& v, NSUInteger index)
{
    const NSUInteger bytes = MAX((NSUInteger)v.size() * sizeof(float), (NSUInteger)4);
    static const float zero = 0.0f;
    const void* data = v.empty() ? (const void*)&zero : (const void*)v.data();
    if (bytes <= 4096) { [enc setBytes:data length:bytes atIndex:index]; return; }
    if (!s->tbl[slot] || s->tblData[slot] != v) {
        s->tbl[slot] = [dev newBufferWithBytes:data length:bytes options:MTLResourceStorageModeShared];
        s->tblData[slot] = v;
    }
    [enc setBuffer:s->tbl[slot] offset:0 atIndex:index];
}

// Encodes the texture stage: src -> returned buffer (W x 4 floats per row).
// nil when a buffer could not be allocated.
id<MTLBuffer> encodeTexture(id<MTLCommandBuffer> cb, id<MTLDevice> dev, const TexturePsos& ps, const TexturePlan& plan,
                            id<MTLBuffer> src, int srcRowFloats, MetalScratch* s)
{
    TexArgs A = plan.a;
    A.srcRow = srcRowFloats;
    A.dstRow = A.W * 4;
    const NSUInteger W = (NSUInteger)A.W, H = (NSUInteger)A.H;
    id<MTLBuffer> out = texBuffer(dev, s, 0, W * H * 4 * sizeof(float));
    id<MTLBuffer> S = src, Sd = src, tmp6 = src, Bg = src, T = src;
    if (A.halOn) {
        S = texBuffer(dev, s, 1, W * H * sizeof(float));
        Sd = A.halfRes ? texBuffer(dev, s, 2, (NSUInteger)A.W2 * A.H2 * sizeof(float)) : S;
        tmp6 = texBuffer(dev, s, 3, (NSUInteger)6 * A.W2 * A.H2 * sizeof(float));
        Bg = texBuffer(dev, s, 4, (NSUInteger)A.W2 * A.H2 * sizeof(float));
    }
    if (A.grOn) T = texBuffer(dev, s, 5, (NSUInteger)3 * W * (H + 2 * A.grR) * sizeof(float));
    if (!out || !S || !Sd || !tmp6 || !Bg || !T) return nil;

    id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
    if (A.halOn) {
        [enc setComputePipelineState:ps.p[TX_SRC]];
        [enc setBytes:&A length:sizeof(A) atIndex:0];
        [enc setBuffer:src offset:0 atIndex:1];
        [enc setBuffer:S offset:0 atIndex:2];
        dispatch2D(enc, ps.p[TX_SRC], A.W, A.H);
        if (A.halfRes) {
            [enc memoryBarrierWithScope:MTLBarrierScopeBuffers];
            [enc setComputePipelineState:ps.p[TX_DOWN]];
            [enc setBytes:&A length:sizeof(A) atIndex:0];
            [enc setBuffer:S offset:0 atIndex:1];
            [enc setBuffer:Sd offset:0 atIndex:2];
            dispatch2D(enc, ps.p[TX_DOWN], A.W2, A.H2);
        }
        [enc memoryBarrierWithScope:MTLBarrierScopeBuffers];
        [enc setComputePipelineState:ps.p[TX_HH]];
        [enc setBytes:&A length:sizeof(A) atIndex:0];
        [enc setBuffer:Sd offset:0 atIndex:1];
        setTable(enc, dev, s, 0, plan.halK, 2);
        [enc setBuffer:tmp6 offset:0 atIndex:3];
        dispatch2D(enc, ps.p[TX_HH], A.W2, A.H2);
        [enc memoryBarrierWithScope:MTLBarrierScopeBuffers];
        [enc setComputePipelineState:ps.p[TX_HV]];
        [enc setBytes:&A length:sizeof(A) atIndex:0];
        [enc setBuffer:tmp6 offset:0 atIndex:1];
        setTable(enc, dev, s, 0, plan.halK, 2);
        [enc setBuffer:Bg offset:0 atIndex:3];
        [enc setBuffer:Sd offset:0 atIndex:4];
        dispatch2D(enc, ps.p[TX_HV], A.W2, A.H2);
        if (A.halSoftR > 0) {   // tmp6's first plane is free again
            [enc memoryBarrierWithScope:MTLBarrierScopeBuffers];
            [enc setComputePipelineState:ps.p[TX_SH]];
            [enc setBytes:&A length:sizeof(A) atIndex:0];
            [enc setBuffer:Bg offset:0 atIndex:1];
            setTable(enc, dev, s, 1, plan.halSoftK, 2);
            [enc setBuffer:tmp6 offset:0 atIndex:3];
            dispatch2D(enc, ps.p[TX_SH], A.W2, A.H2);
            [enc memoryBarrierWithScope:MTLBarrierScopeBuffers];
            [enc setComputePipelineState:ps.p[TX_SV]];
            [enc setBytes:&A length:sizeof(A) atIndex:0];
            [enc setBuffer:tmp6 offset:0 atIndex:1];
            setTable(enc, dev, s, 1, plan.halSoftK, 2);
            [enc setBuffer:Bg offset:0 atIndex:3];
            dispatch2D(enc, ps.p[TX_SV], A.W2, A.H2);
        }
    }
    if (A.grOn) {
        // One threadgroup = a run of TW pixels of one row; its noise is drawn
        // once into threadgroup memory (see tx_gh).
        const NSUInteger TW = MIN((NSUInteger)256, ps.p[TX_GH].maxTotalThreadsPerThreadgroup);
        const NSUInteger tgBytes = ((NSUInteger)3 * (TW + 2 * (NSUInteger)A.grR) * sizeof(float) + 15) & ~(NSUInteger)15;
        [enc setComputePipelineState:ps.p[TX_GH]];
        [enc setBytes:&A length:sizeof(A) atIndex:0];
        setTable(enc, dev, s, 2, plan.grK, 1);
        [enc setBuffer:T offset:0 atIndex:2];
        [enc setThreadgroupMemoryLength:tgBytes atIndex:0];
        [enc dispatchThreadgroups:MTLSizeMake(((NSUInteger)A.W + TW - 1) / TW, (NSUInteger)(A.H + 2 * A.grR), 1)
            threadsPerThreadgroup:MTLSizeMake(TW, 1, 1)];
    }
    [enc memoryBarrierWithScope:MTLBarrierScopeBuffers];
    [enc setComputePipelineState:ps.p[TX_FINAL]];
    [enc setBytes:&A length:sizeof(A) atIndex:0];
    [enc setBuffer:src offset:0 atIndex:1];
    [enc setBuffer:out offset:0 atIndex:2];
    [enc setBuffer:S offset:0 atIndex:3];
    [enc setBuffer:Bg offset:0 atIndex:4];
    setTable(enc, dev, s, 2, plan.grK, 5);
    [enc setBuffer:T offset:0 atIndex:6];
    dispatch2D(enc, ps.p[TX_FINAL], A.W, A.H);
    [enc endEncoding];
    return out;
}

// =============================================================================
//  Density Pro stage on the GPU: the passes of densityCPU().
// =============================================================================
enum { DP_KEY, DP_BOXH, DP_BOXV, DP_GRID, DP_APPLY, DP_N };
struct DensityPsos { id<MTLComputePipelineState> p[DP_N]; };

bool densityPipelines(id<MTLDevice> dev, DensityPsos& out, std::string& error)
{
    static std::mutex& m = *new std::mutex;   // jamais detruit : une compilation en tache de fond peut finir apres la sortie
    static std::map<unsigned long long, DensityPsos> cache;
    static std::map<unsigned long long, std::string> errors;
    const unsigned long long key = dev.registryID;
    std::lock_guard<std::mutex> lock(m);
    auto it = cache.find(key);
    if (it != cache.end()) { out = it->second; return true; }
    auto e = errors.find(key);
    if (e != errors.end()) { error = e->second; return false; }
    NSError* err = nil;
    id<MTLLibrary> lib = [dev newLibraryWithSource:[NSString stringWithUTF8String:kDensityMetalSource]
                                           options:compileOptions()
                                             error:&err];
    std::string msg;
    DensityPsos ps;
    static const char* const names[DP_N] = {"dp_key", "dp_boxh", "dp_boxv", "dp_grid", "dp_apply"};
    if (!lib) msg = err ? err.localizedDescription.UTF8String : "density kernels compile failed";
    for (int i = 0; i < DP_N && msg.empty(); ++i) {
        id<MTLFunction> fn = [lib newFunctionWithName:[NSString stringWithUTF8String:names[i]]];
        if (!fn) { msg = std::string("density kernel ") + names[i] + " not found"; break; }
        NSError* perr = nil;
        ps.p[i] = [dev newComputePipelineStateWithFunction:fn error:&perr];
        if (!ps.p[i]) msg = perr ? perr.localizedDescription.UTF8String : "density pipeline creation failed";
    }
    if (!msg.empty()) { errors[key] = msg; error = msg; return false; }
    cache[key] = ps;
    out = ps;
    return true;
}

void dispatch1D(id<MTLComputeCommandEncoder> enc, id<MTLComputePipelineState> pso, int n)
{
    const NSUInteger tw = MIN((NSUInteger)64, pso.maxTotalThreadsPerThreadgroup);
    [enc dispatchThreadgroups:MTLSizeMake(((NSUInteger)n + tw - 1) / tw, 1, 1) threadsPerThreadgroup:MTLSizeMake(tw, 1, 1)];
}

id<MTLBuffer> densBuffer(id<MTLDevice> dev, MetalScratch* s, int i, NSUInteger bytes)
{
    bytes = MAX(bytes, (NSUInteger)16);
    if (s->densBytes[i] < bytes || !s->dens[i]) {
        s->dens[i] = [dev newBufferWithLength:bytes options:MTLResourceStorageModePrivate];
        s->densBytes[i] = s->dens[i] ? bytes : 0;
    }
    return s->dens[i];
}

// Encodes Density Pro: src -> returned buffer (W x 4 floats per row). nil when
// a buffer could not be allocated.
id<MTLBuffer> encodeDensity(id<MTLCommandBuffer> cb, id<MTLDevice> dev, const DensityPsos& ps, const DensityPlan& plan,
                            id<MTLBuffer> src, int srcRowFloats, MetalScratch* s)
{
    DensArgs A = plan.a;
    A.srcRow = srcRowFloats;
    A.dstRow = A.W * 4;
    const NSUInteger W = (NSUInteger)A.W, H = (NSUInteger)A.H;
    const int Wl = (A.W - 1) / 2 + 2, Hl = (A.H - 1) / 2 + 2;
    id<MTLBuffer> K = densBuffer(dev, s, 0, W * H * 3 * sizeof(float));
    id<MTLBuffer> T = densBuffer(dev, s, 1, W * H * 3 * sizeof(float));     // ping-pong of K, and of G (smaller)
    id<MTLBuffer> out = densBuffer(dev, s, 2, W * H * 4 * sizeof(float));
    id<MTLBuffer> G = densBuffer(dev, s, 3, (NSUInteger)Wl * Hl * 3 * sizeof(float));
    id<MTLBuffer> Gz = densBuffer(dev, s, 4, (NSUInteger)Wl * Hl * 3 * sizeof(float));
    if (!K || !T || !out || !G || !Gz) return nil;
    id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
    [enc setComputePipelineState:ps.p[DP_KEY]];
    [enc setBytes:&A length:sizeof(A) atIndex:0];
    [enc setBuffer:src offset:0 atIndex:1];
    [enc setBuffer:K offset:0 atIndex:2];
    dispatch2D(enc, ps.p[DP_KEY], A.W, A.H);
    // 3 x (horizontal + vertical) box passes of radius r over a BW x BH x 3 buffer
    auto box3 = [&](id<MTLBuffer> B, int BW, int BH, int r) {
        DensArgs Ab = A;
        Ab.W = BW; Ab.H = BH; Ab.blurR = r;
        for (int pass = 0; r > 0 && pass < 3; ++pass) {
            [enc memoryBarrierWithScope:MTLBarrierScopeBuffers];
            {   // a threadgroup = a run of TW pixels of one row, read once into threadgroup memory
                const NSUInteger TW = MIN((NSUInteger)256, ps.p[DP_BOXH].maxTotalThreadsPerThreadgroup);
                const NSUInteger tg = ((NSUInteger)3 * (TW + 2 * (NSUInteger)r) * sizeof(float) + 15) & ~(NSUInteger)15;
                [enc setComputePipelineState:ps.p[DP_BOXH]];
                [enc setBytes:&Ab length:sizeof(Ab) atIndex:0];
                [enc setBuffer:B offset:0 atIndex:1];
                [enc setBuffer:T offset:0 atIndex:2];
                [enc setThreadgroupMemoryLength:tg atIndex:0];
                [enc dispatchThreadgroups:MTLSizeMake(((NSUInteger)BW + TW - 1) / TW, (NSUInteger)BH, 1)
                    threadsPerThreadgroup:MTLSizeMake(TW, 1, 1)];
            }
            [enc memoryBarrierWithScope:MTLBarrierScopeBuffers];
            [enc setComputePipelineState:ps.p[DP_BOXV]];
            [enc setBytes:&Ab length:sizeof(Ab) atIndex:0];
            [enc setBuffer:T offset:0 atIndex:1];
            [enc setBuffer:B offset:0 atIndex:2];
            dispatch2D(enc, ps.p[DP_BOXV], BW * 3, (BH + 63) / 64);   // one thread per 64-row run of a float column
        }
    };
    box3(K, A.W, A.H, A.blurR);
    [enc memoryBarrierWithScope:MTLBarrierScopeBuffers];
    [enc setComputePipelineState:ps.p[DP_GRID]];
    [enc setBytes:&A length:sizeof(A) atIndex:0];
    [enc setBuffer:K offset:0 atIndex:1];
    [enc setBuffer:G offset:0 atIndex:2];
    [enc setBuffer:Gz offset:0 atIndex:3];
    dispatch2D(enc, ps.p[DP_GRID], Wl, Hl);
    box3(G, Wl, Hl, A.fieldR);
    box3(Gz, Wl, Hl, A.fieldRz);
    [enc memoryBarrierWithScope:MTLBarrierScopeBuffers];
    [enc setComputePipelineState:ps.p[DP_APPLY]];
    [enc setBytes:&A length:sizeof(A) atIndex:0];
    [enc setBuffer:src offset:0 atIndex:1];
    [enc setBuffer:out offset:0 atIndex:2];
    [enc setBuffer:K offset:0 atIndex:3];
    [enc setBuffer:G offset:0 atIndex:4];
    [enc setBuffer:Gz offset:0 atIndex:5];
    dispatch2D(enc, ps.p[DP_APPLY], A.W, A.H);
    [enc endEncoding];
    return out;
}

// CPU render of the whole effect (texture stage included) on shared memory.
void cpuFallback(const MetalJob& j, const float* src, float* dst)
{
    std::vector<float> tex, den;
    const float* in = src;
    ptrdiff_t inRow = j.srcRowFloats;
    if (j.density) {
        den.resize((size_t)j.width * 4 * j.height);
        densityCPU(*j.density, src, j.srcRowFloats, den.data(), (ptrdiff_t)j.width * 4);
        in = den.data();
        inRow = (ptrdiff_t)j.width * 4;
    }
    if (j.texture) {
        tex.resize((size_t)j.width * 4 * j.height);
        textureCPU(*j.texture, in, inRow, tex.data(), (ptrdiff_t)j.width * 4);
        in = tex.data();
        inRow = (ptrdiff_t)j.width * 4;
    }
    if (j.lut) {
        std::vector<float> tmp((size_t)j.width * 4 * j.height);
        cpuRender(*j.def, j.params, in, inRow, tmp.data(), (ptrdiff_t)j.width * 4, j.width, j.height, 0, j.height, j.flipY);
        lutApplyCPUThreaded(*j.lut, tmp.data(), (ptrdiff_t)j.width * 4, dst, j.dstRowFloats, j.width, j.height, j.lutConv);
        return;
    }
    cpuRender(*j.def, j.params, in, inRow, dst, j.dstRowFloats, j.width, j.height, 0, j.height, j.flipY);
}

} // namespace

void metalPrewarm(const PluginDef& def, const void* params)
{
    @autoreleasepool {
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (!dev) return;
        startCompile(dev, &def);
        // and the variant for the settings the instance opens with
        if (params) specializedPipeline(dev, &def, params);
    }
}

bool metalRender(const MetalJob& j, std::string& error)
{
    // V2.1 : l'entree Skin Matte pour tous les etages de ce rendu, puis rien
    struct MatteScope {
        explicit MatteScope(const MetalJob& j) {
            MatteBind& m = matteBind();
            m.buf = j.matteBuffer; m.row = j.matteRowFloats; m.w = j.matteW; m.h = j.matteH; m.src = j.matteSrc;
            // le repli CPU (cpuFallback) lit la meme entree, en memoire partagee
            MatteRef& c = cpuMatte();
            c = MatteRef();
            c.src = j.matteSrc;
            if (j.matteBuffer) {
                id<MTLBuffer> b = (__bridge id<MTLBuffer>)j.matteBuffer;
                c.p = static_cast<const float*>(b.contents);
                c.row = j.matteRowFloats; c.w = j.matteW; c.h = j.matteH;
            }
        }
        ~MatteScope() { matteBind() = MatteBind(); cpuMatte() = MatteRef(); }
    } matteScope(j);
    @autoreleasepool {
        id<MTLCommandQueue> queue = (__bridge id<MTLCommandQueue>)j.commandQueue;
        id<MTLBuffer> src = (__bridge id<MTLBuffer>)j.srcBuffer;
        id<MTLBuffer> dst = (__bridge id<MTLBuffer>)j.dstBuffer;
        if (!queue || !src || !dst) {
            error = "missing Metal queue or image buffer";
            return false;
        }
        id<MTLDevice> dev = queue.device;
        // One render at a time per instance on the scratch buffers.
        std::unique_lock<std::mutex> scratchLock;
        if (j.scratch) {
            scratchLock = std::unique_lock<std::mutex>(j.scratch->m);
            scratchBegin(j.scratch, dev, queue);
        }
        std::string perr;
        // The specialised kernel when it is ready; the generic one otherwise
        // (waited for only if neither exists yet - the very first frame).
        // Voir "REGLER SANS ATTENTE". Quand la peau sert, le noyau principal est
        // celui du pre-calcul (bloc Skin plus bas) : sa variante sans pre-calcul
        // n'est pas compilee pour rien.
        bool skinFx = false;
        if (j.scratch) specParamF(j.def, j.params, "skn_sat", skinFx);
        const int spMain = skinFx ? skinPasses(j.def, j.params) : 0;
        static const int tierForce = std::getenv("NODEONE_SKIN_RUNTIME") ? std::atoi(std::getenv("NODEONE_SKIN_RUNTIME")) : 0;   // banc d'essai
        // reglages stables depuis kSettle ? sinon on ne lance pas la specialisee
        bool stable = true;
        if (j.scratch) {
            const double tNow = nowSeconds();
            const uint64_t h = paramsHash(j.params, j.def->paramsSize, spMain);
            if (h != j.scratch->stHash) {
                j.scratch->stHash = h;
                j.scratch->stSince = tNow;
                auto gen = j.scratch->stGen;
                const uint64_t g = ++(*gen);
                // la specialisee, compilee en differe si l'image ne se redessine
                // plus (lecture a l'arret) : une compilation a la fois, relancee
                // chaque seconde jusqu'a ce que le jeu soit pret ou que les
                // reglages bougent de nouveau
                if (!tierForce) {
                    const PluginDef* dd = j.def;
                    auto pcopy = std::make_shared<std::vector<uint8_t>>((const uint8_t*)j.params, (const uint8_t*)j.params + dd->paramsSize);
                    const int spc = spMain;
                    auto step = std::make_shared<std::function<void()>>();
                    std::weak_ptr<std::function<void()>> wstep = step;
                    *step = [dev, dd, pcopy, spc, g, gen, wstep]() {
                        if (gen->load() != g) return;   // on a bouge depuis
                        bool all;
                        if (spc == 0) {
                            all = specializedPipeline(dev, dd, pcopy->data(), -1, 0, -1, 0, 0, false, true, 1) != nil;
                        } else {
                            all = specializedPipeline(dev, dd, pcopy->data(), 0, 0, -1, 0, 0, false, true, 1) != nil;
                            if (spc >= 2) all = (specializedPipeline(dev, dd, pcopy->data(), 1, 0, -1, 0, 0, false, true, 1) != nil) && all;
                            if (spc >= 3) all = (specializedPipeline(dev, dd, pcopy->data(), 2, 2, -1, 0, 0, false, true, 1) != nil) && all;
                            all = (specializedPipeline(dev, dd, pcopy->data(), -1, 3, -1, 0, 0, false, true, 1) != nil) && all;
                        }
                        if (all) return;
                        if (auto st = wstep.lock()) {
                            auto keep = st;
                            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                                           dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ (*keep)(); });
                        }
                    };
                    auto keep0 = step;
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((kSettle + 0.1) * NSEC_PER_SEC)),
                                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ (*keep0)(); });
                }
            }
            stable = tNow - j.scratch->stSince >= kSettle;
        }
        // "reglages au rendu", toujours demandee (elle garde sa place en tete de
        // file et dans le cache) ; la specialisee prise si elle est deja prete,
        // lancee seulement quand les reglages sont stables
        id<MTLComputePipelineState> rtMain = nil, frtMain = nil, pso = nil;
        if (j.scratch) {
            rtMain = tierForce >= 2 ? nil : specializedPipeline(dev, j.def, j.params, -1, 0, -1, 0, 0, 1);
            frtMain = specializedPipeline(dev, j.def, j.params, -1, 0, -1, 0, 0, 2);
            if (spMain == 0 && !tierForce)
                pso = specializedPipeline(dev, j.def, j.params, -1, 0, -1, 0, 0, 0, stable && (rtMain || frtMain), 1);
        } else {
            pso = specializedPipeline(dev, j.def, j.params);
        }
        if (!pso) pso = rtMain;
        if (!pso) pso = frtMain;
        if (!pso) pso = pipeline(dev, j.def, perr);

        if (!pso) {
            // Kernel unavailable: run the CPU path on shared memory if possible.
            if (src.storageMode == MTLStorageModeShared && dst.storageMode == MTLStorageModeShared) {
                id<MTLCommandBuffer> sync = [queue commandBuffer];
                [sync commit];
                [sync waitUntilCompleted];
                cpuFallback(j, static_cast<const float*>(src.contents), static_cast<float*>(dst.contents));
                return true;
            }
            error = "Metal kernel unavailable (" + perr + "). See ~/Library/Logs/NodeOne/";
            return false;
        }

        // A LUT stage needs its own kernel and a buffer between the two passes.
        id<MTLComputePipelineState> lutPso = nil;
        id<MTLBuffer> lutTable = nil;
        if (j.lut) {
            std::string lerr;
            lutPso = lutPipeline(dev, lerr);
            const NSUInteger need = (NSUInteger)j.width * 4 * j.height * sizeof(float);
            if (lutPso && j.scratch) {
                if (j.scratch->bytes < need) {
                    j.scratch->buf[0] = [dev newBufferWithLength:need options:MTLResourceStorageModePrivate];
                    j.scratch->buf[1] = [dev newBufferWithLength:need options:MTLResourceStorageModePrivate];
                    j.scratch->bytes = (j.scratch->buf[0] && j.scratch->buf[1]) ? need : 0;
                }
                lutTable = lutBuffer(dev, j.scratch, j.lut);
            }
            if (!lutPso || !lutTable || !j.scratch || j.scratch->bytes < need) {
                // Fall back to the CPU for the whole effect rather than render
                // the log image, which would look badly wrong on screen.
                if (src.storageMode == MTLStorageModeShared && dst.storageMode == MTLStorageModeShared) {
                    id<MTLCommandBuffer> sync = [queue commandBuffer];
                    [sync commit];
                    [sync waitUntilCompleted];
                    cpuFallback(j, static_cast<const float*>(src.contents), static_cast<float*>(dst.contents));
                    return true;
                }
                error = "LUT stage unavailable on the GPU (" + lerr + ") pso=" + (lutPso ? "1" : "0") + " table=" +
                        (lutTable ? "1" : "0") + " scratch=" + (j.scratch ? "1" : "0") + ". See ~/Library/Logs/NodeOne/";
                return false;
            }
        }

        // The texture stage needs its own kernels; without them the whole
        // effect goes to the CPU rather than render without grain / halation.
        TexturePsos texPs;
        if (j.texture) {
            std::string terr;
            if (!j.scratch || !texturePipelines(dev, texPs, terr)) {
                if (src.storageMode == MTLStorageModeShared && dst.storageMode == MTLStorageModeShared) {
                    id<MTLCommandBuffer> sync = [queue commandBuffer];
                    [sync commit];
                    [sync waitUntilCompleted];
                    cpuFallback(j, static_cast<const float*>(src.contents), static_cast<float*>(dst.contents));
                    return true;
                }
                error = "Texture stage unavailable on the GPU (" + terr + "). See ~/Library/Logs/NodeOne/";
                return false;
            }
        }

        // Density Pro, same rule as the texture stage.
        DensityPsos denPs;
        if (j.density) {
            std::string derr;
            if (!j.scratch || !densityPipelines(dev, denPs, derr)) {
                if (src.storageMode == MTLStorageModeShared && dst.storageMode == MTLStorageModeShared) {
                    id<MTLCommandBuffer> sync = [queue commandBuffer];
                    [sync commit];
                    [sync waitUntilCompleted];
                    cpuFallback(j, static_cast<const float*>(src.contents), static_cast<float*>(dst.contents));
                    return true;
                }
                error = "Density Pro unavailable on the GPU (" + derr + "). See ~/Library/Logs/NodeOne/";
                return false;
            }
        }

        id<MTLCommandBuffer> cb = [queue commandBuffer];
        cb.label = @"Node_One";

        // La sonde lit la source AVANT tout ce qui pourrait l'ecraser : quand la
        // source et la destination sont le meme tampon, l'etage ecrit dedans.
        // Spatial kernels must never read pixels they are writing.
        // La copie vit dans le tampon de travail de l'instance, garde d'une image
        // a l'autre : allouer un tampon de la taille de l'image a CHAQUE rendu
        // (130 Mo en 4K flottant) est une allocation lourde a chaque image. Un DCTL
        // per-pixel n'en a jamais besoin - il lit et ecrit le meme pixel.
        id<MTLBuffer> input = src;
        int inRow = j.srcRowFloats;
        if (j.density) {
            // Density Pro first, into the instance's own buffer.
            input = encodeDensity(cb, dev, denPs, *j.density, src, j.srcRowFloats, j.scratch);
            if (!input) {
                error = "could not allocate GPU buffers for Density Pro";
                return false;
            }
            inRow = j.width * 4;
        }
        if (j.texture) {
            // Grain and halation, into the instance's own buffer: the
            // DCTL then reads that buffer, never the one it writes.
            input = encodeTexture(cb, dev, texPs, *j.texture, input, inRow, j.scratch);
            if (!input) {
                error = "could not allocate GPU buffers for the texture stage";
                return false;
            }
            inRow = j.width * 4;
        } else if (!j.density && src == dst && j.def->spatial && j.scratch) {
            if (j.scratch->inputBytes < src.length) {
                j.scratch->input = [dev newBufferWithLength:src.length options:MTLResourceStorageModePrivate];
                j.scratch->inputBytes = j.scratch->input ? src.length : 0;
            }
            if (j.scratch->input) {
                input = j.scratch->input;
                id<MTLBlitCommandEncoder> blit = [cb blitCommandEncoder];
                [blit copyFromBuffer:src sourceOffset:0 toBuffer:input destinationOffset:0 size:src.length];
                [blit endEncoding];
            }
        }

        // Without a LUT the DCTL writes the output directly; with one it writes
        // the log image into scratch and the LUT kernel finishes the picture.
        id<MTLBuffer> stageOut = j.lut ? j.scratch->buf[0] : dst;
        const int stageOutRow = j.lut ? j.width * 4 : j.dstRowFloats;

        // Skin mask pre-pass (see skinPasses): when its kernels are ready,
        // what each pixel brings to the mask is written once, then read.
        id<MTLBuffer> skinAux = nil;
        // Les variantes "reglages au rendu" avec peau, compilees D'AVANCE quand
        // rien d'autre ne se compile : pre-calculs 0, 1, 2 et noyaux qui les
        // lisent. Ne dependant d'aucun slider, elles sont pretes avant qu'on
        // touche a la section Skin et le restent ensuite.
        if (skinFx) {
            bool idle;
            // (en meme temps que la variante principale au plus : celle-ci a
            //  ete demandee juste avant, elle garde la priorite)
            { std::lock_guard<std::mutex> lock(gSpecMutex); idle = gSpecInFlight <= 1; }
            if (idle) {
                // dans l'ordre ou on en a besoin : la cle et son noyau d'abord
                // deux compilations a la fois au plus : en tache de fond, elles ne
                // doivent pas ralentir l'image (le processeur et le GPU partagent
                // la meme enveloppe d'energie)
                // d'abord "tout au rendu" (une fois par session : le dernier
                // filet, valable pour tous les reglages), puis tous les sliders au
                // rendu (valable pour toute valeur de slider), puis peau au rendu
                // (la plus rapide des trois) - quatre a la fois
                for (int t = 3; t >= 1; --t) {
                    const int lim = kSpecMaxInFlight;
                    specializedPipeline(dev, j.def, j.params, 3, 0, -1, 0, 0, t, true, lim);   // releve de la dominante
                    specializedPipeline(dev, j.def, j.params, 4, 0, -1, 0, 0, t, true, lim);
                    specializedPipeline(dev, j.def, j.params, 5, 1, -1, 0, 0, t, true, lim);   // cle floutee
                    if (skinRetouch(j.def, j.params)) {   // V2.1 : le fond de peau
                        specializedPipeline(dev, j.def, j.params, 6, 1, -1, 0, 0, t, true, lim);
                        specializedPipeline(dev, j.def, j.params, 7, 0, -1, 0, 0, t, true, lim);
                    }
                    specializedPipeline(dev, j.def, j.params, 0, 0, -1, 0, 0, t, true, lim);
                    specializedPipeline(dev, j.def, j.params, -1, 3, -1, 0, 0, t, true, lim);
                    specializedPipeline(dev, j.def, j.params, 1, 0, -1, 0, 0, t, true, lim);
                    specializedPipeline(dev, j.def, j.params, 2, 2, -1, 0, 0, t, true, lim);
                    if (t != 3) specializedPipeline(dev, j.def, j.params, -1, 0, -1, 0, 0, t, true, lim);
                }
            }
        }
        if (const int sp = j.scratch ? skinPasses(j.def, j.params) : 0) {
            id<MTLComputePipelineState> pre[8] = {nil, nil, nil, nil, nil, nil, nil, nil};   // 3, 4 : releve de la dominante ; 5 : cle floutee ; 6, 7 : fond de peau
            const bool ret = skinRetouch(j.def, j.params);
            id<MTLComputePipelineState> mainF = nil;
            bool preOk = false;
            // "reglages au rendu" demandee D'ABORD (elle garde sa place dans la
            // file de compilation et dans le cache), puis la variante
            // specialisee, prise des qu'elle est prete.
            id<MTLComputePipelineState> preT[4][8] = {};
            id<MTLComputePipelineState> mainT[4] = {nil, nil, nil, nil};
            bool okT[4] = {false, false, false, false};
            // dans l'ordre : peau au rendu (1), tous les sliders au rendu (2),
            // tout au rendu (3), puis la specialisee (0) - prise si deja prete,
            // lancee seulement quand un etage "au rendu" est pret et les
            // reglages stables
            const int order[4] = {1, 2, 3, 0};
            auto pickTier = [&]() -> int {
            for (int k = 0; k < 4; ++k) {
                const int t = order[k];
                if (t == 0 && tierForce) continue;
                if (t == 1 && tierForce >= 2) continue;
                if (t == 2 && tierForce >= 3) continue;
                const bool start = t != 0 || ((okT[1] || okT[2] || okT[3]) && stable);
                // la specialisee : 3 compilations a la fois au plus (V2.0.1 : avec
                // plusieurs instances, une seule a la fois mettait pres d'une minute
                // a rendre la lecture fluide ; elle ne demarre qu'une fois les
                // reglages stables, jamais pendant un glisser)
                const int lim = t == 0 ? 3 : kSpecMaxInFlight;
                preT[t][0] = specializedPipeline(dev, j.def, j.params, 0, 0, -1, 0, 0, t, start, lim);
                preT[t][1] = sp >= 2 ? specializedPipeline(dev, j.def, j.params, 1, 0, -1, 0, 0, t, start, lim) : nil;
                preT[t][2] = sp >= 3 ? specializedPipeline(dev, j.def, j.params, 2, 2, -1, 0, 0, t, start, lim) : nil;   // lit les plans 0..1
                // V2.0.1 : la cle suit la balance - releve de la dominante (3 : blocs,
                // 4 : reduction), lu par les pre-calculs 0 et 2
                // (une version "tout au rendu" partagee a ete essayee : sa compilation
                // est longue et bloquait tous les etages en attendant - non)
                preT[t][3] = specializedPipeline(dev, j.def, j.params, 3, 0, -1, 0, 0, t, start, lim);
                preT[t][4] = specializedPipeline(dev, j.def, j.params, 4, 0, -1, 0, 0, t, start, lim);
                // V2.0.1 : la cle floutee (Softness + Edge Refine) une fois, dans le
                // plan 1 apres Light - le noyau principal n'a plus qu'a la lire
                preT[t][5] = specializedPipeline(dev, j.def, j.params, 5, 1, -1, 0, 0, t, start, lim);
                // un seul noyau principal pour 1 ou 3 plans : il ne lit les plans
                // 1 et 2 que quand Light sert, et Light les fait alors ecrire
                mainT[t] = specializedPipeline(dev, j.def, j.params, -1, 3, -1, 0, 0, t, start, lim);
                okT[t] = mainT[t] != nil;
                for (int p = 0; p < sp; ++p) okT[t] = okT[t] && preT[t][p];
                okT[t] = okT[t] && preT[t][3] && preT[t][4] && preT[t][5];
                // V2.1 : le fond de peau - 6 la grille fine (lit le plan 0 et la source), 7 les
                // grilles locale et visage (lit la fine)
                if (ret) {
                    preT[t][6] = specializedPipeline(dev, j.def, j.params, 6, 1, -1, 0, 0, t, start, lim);
                    preT[t][7] = specializedPipeline(dev, j.def, j.params, 7, 0, -1, 0, 0, t, start, lim);
                    okT[t] = okT[t] && preT[t][6] && preT[t][7];
                }
            }
            return okT[0] ? 0 : (okT[1] ? 1 : (okT[2] ? 2 : (okT[3] ? 3 : -1)));
            };
            int use = pickTier();
            // V2.1 : Evenness, Shine, Tone Match n'existent que par le pre-calcul
            // (leurs grilles) : le noyau generique ne sait pas les faire. Plutot que
            // rendre une image sans eux, on attend qu'un etage soit compile - une
            // seule fois par session, quelques secondes.
            if (use < 0 && ret) {
                const double t0 = nowSeconds();
                while (use < 0 && nowSeconds() - t0 < 90.0) {
                    std::this_thread::sleep_for(std::chrono::milliseconds(15));
                    use = pickTier();
                }
            }
            static const bool skinTrace = std::getenv("NODEONE_SKIN_TRACE") != nullptr;   // banc d'essai
            if (skinTrace) fputc(use == 0 ? 'F' : (use == 1 ? 'R' : (use == 2 ? 'A' : (use == 3 ? 'E' : 'G'))), stderr);
            if (use >= 0) {
                for (int p = 0; p < 8; ++p) pre[p] = preT[use][p];
                mainF = mainT[use];
                preOk = true;
            }
            if (preOk) {
                const NSUInteger plane = (NSUInteger)j.width * j.height * 4 * sizeof(float);
                // au moins 2 plans : le plan 1 recoit la cle floutee (etage 5)
                const NSUInteger np = (NSUInteger)(sp < 2 ? 2 : sp);
                if (j.scratch->skinBytes < plane * np || !j.scratch->skin) {
                    j.scratch->skin = [dev newBufferWithLength:plane * np options:MTLResourceStorageModePrivate];
                    j.scratch->skinBytes = j.scratch->skin ? plane * np : 0;
                }
                if (!j.scratch->surv)
                    j.scratch->surv = [dev newBufferWithLength:(64 * 36 * 2 + 1) * 4 * sizeof(float)
                                                       options:MTLResourceStorageModePrivate];
                if (j.scratch->skin && j.scratch->surv) {
                    // dans l'ordre (les encodeurs s'enchainent) : le releve de la
                    // dominante (blocs, puis un fil qui les reduit en gains), puis les
                    // plans ; le plan 2 lit le plan 1 ecrit juste avant (meme tampon,
                    // regions disjointes). Le releve n'ecrit que son tampon (surv).
                    encodeStage(cb, pre[3], j.params, j.def->paramsSize, input, inRow, j.scratch->skin,
                                j.width * 4, j.width, j.height, j.flipY, nil, 0, j.scratch->surv, 2 * 64, 36);
                    encodeStage(cb, pre[4], j.params, j.def->paramsSize, input, inRow, j.scratch->skin,
                                j.width * 4, j.width, j.height, j.flipY, nil, 0, j.scratch->surv, 1, 1);
                    for (int p = 0; p < sp; ++p)
                        encodeStage(cb, pre[p], j.params, j.def->paramsSize, input, inRow, j.scratch->skin,
                                    j.width * 4, j.width, j.height, j.flipY, p >= 2 ? j.scratch->skin : nil, plane * p,
                                    p != 1 ? j.scratch->surv : nil);
                    // V2.1 : le fond de peau, avant que l'etage 5 ne remplace la couleur
                    // du plan 1 : la grille fine, puis la locale et la visage
                    if (ret) {
                        const NSUInteger need = (NSUInteger)(((j.width / 2 + 1) * (j.height / 2 + 1) + (j.width / 4 + 1) * (j.height / 4 + 1) +
                                                             (j.width / 8 + 1) * (j.height / 8 + 1)) * 4) * sizeof(float);
                        if (j.scratch->skbBytes < need || !j.scratch->skb) {
                            j.scratch->skb = [dev newBufferWithLength:need options:MTLResourceStorageModePrivate];
                            j.scratch->skbBytes = j.scratch->skb ? need : 0;
                        }
                        matteBind().skb = (__bridge void*)j.scratch->skb;
                        if (j.scratch->skb) {
                            // juste les fils utiles : chaque fil fait d'abord tout le debut
                            // du noyau (meme pour sortir tout de suite) - lancer l'image
                            // entiere coutait plus que les grilles elles-memes. Meme
                            // calcul de pas que skn_bstep du DCTL.
                            int ls = (int)((float)j.height * 0.000925926f * 2.0f + 0.5f);
                            ls = ls < 1 ? 1 : ls;
                            const int B = 2 * ls;
                            const int nbx = (j.width - 1) / B + 1, nby = (j.height - 1) / B + 1;
                            const int nmx = (nbx - 1) / 2 + 1, nmy = (nby - 1) / 2 + 1, nly = (nby - 1) / 4 + 1;
                            encodeStage(cb, pre[6], j.params, j.def->paramsSize, input, inRow, j.scratch->skin,
                                        j.width * 4, j.width, j.height, j.flipY, j.scratch->skin, 0, nil, nbx, nby);
                            encodeStage(cb, pre[7], j.params, j.def->paramsSize, input, inRow, j.scratch->skin,
                                        j.width * 4, j.width, j.height, j.flipY, nil, 0, nil, nmx, nmy + nly);
                        }
                    }
                    // la cle floutee, dans le plan 1 (la couleur y a servi a Light)
                    encodeStage(cb, pre[5], j.params, j.def->paramsSize, input, inRow, j.scratch->skin,
                                j.width * 4, j.width, j.height, j.flipY, j.scratch->skin, plane * 1);
                    skinAux = j.scratch->skin;
                    pso = mainF;
                }
            }
        }
        // DRT Off en etages : quand tous les noyaux d'etage sont prets, chaque
        // passe est un noyau a part ; sinon la boucle en un seul noyau (meme
        // resultat, plus lent) le temps que la compilation se termine.
        bool staged = false;
        int offNT = 1;
        if (const int ns = j.scratch ? offStages(j.def, j.params, offNT) : 0) {
            const int sf = skinAux ? 3 : 0;   // meme noyau principal a 3 plans que le bloc Skin
            std::vector<id<MTLComputePipelineState>> sp(ns, nil);
            bool ready = true;
            for (int k = 0; k < ns; ++k) {
                sp[k] = specializedPipeline(dev, j.def, j.params, -1, sf, k, offNT, k == ns - 1 ? 1 : 0);
                ready = ready && sp[k];
            }
            const NSUInteger need = (NSUInteger)j.width * j.height * 4 * sizeof(float) * 3;
            if (ready && (j.scratch->offBytes < need || !j.scratch->offState)) {
                j.scratch->offState = [dev newBufferWithLength:need options:MTLResourceStorageModePrivate];
                j.scratch->offBytes = j.scratch->offState ? need : 0;
            }
            if (ready && j.scratch->offState) {
                for (int k = 0; k < ns; ++k)
                    encodeStage(cb, sp[k], j.params, j.def->paramsSize, input, inRow, stageOut, stageOutRow, j.width,
                                j.height, j.flipY, skinAux, 0, j.scratch->offState);
                staged = true;
            }
        }
        if (!staged)
            encodeStage(cb, pso, j.params, j.def->paramsSize, input, inRow, stageOut, stageOutRow, j.width,
                        j.height, j.flipY, skinAux);
        if (j.lut)
            encodeLut(cb, lutPso, *j.lut, lutTable, stageOut, stageOutRow, dst, j.dstRowFloats, j.width, j.height, j.lutConv);
        [cb commit];
        if (j.scratch) scratchEnd(j.scratch, cb, queue);
        return true;
    }
}

bool metalRenderChain(const ChainMetalJob& j, std::string& error)
{
    @autoreleasepool {
        id<MTLCommandQueue> queue = (__bridge id<MTLCommandQueue>)j.commandQueue;
        id<MTLBuffer> src = (__bridge id<MTLBuffer>)j.srcBuffer;
        id<MTLBuffer> dst = (__bridge id<MTLBuffer>)j.dstBuffer;
        if (!queue || !src || !dst) {
            error = "missing Metal queue or image buffer";
            return false;
        }
        id<MTLDevice> dev = queue.device;
        std::unique_lock<std::mutex> scratchLock;
        if (j.scratch) {
            scratchLock = std::unique_lock<std::mutex>(j.scratch->m);
            scratchBegin(j.scratch, dev, queue);
        }

        // Nothing enabled: pass the picture through.
        if (j.nStages <= 0) {
            id<MTLCommandBuffer> cb = [queue commandBuffer];
            if (src != dst) blitCopy(cb, src, j.srcRowFloats, dst, j.dstRowFloats, j.width, j.height);
            [cb commit];
            return true;
        }

        // Every stage's kernel must be ready, otherwise the whole chain runs on
        // the CPU: mixing the two per stage would cost more than it saves.
        std::vector<id<MTLComputePipelineState>> psos(j.nStages, nil);
        std::string firstError;
        bool allReady = true;
        for (int i = 0; i < j.nStages; ++i) {
            std::string e;
            psos[i] = specializedPipeline(dev, j.defs[i], j.params[i]);
            if (!psos[i]) psos[i] = pipeline(dev, j.defs[i], e);
            if (!psos[i]) {
                allReady = false;
                if (firstError.empty()) firstError = std::string(j.defs[i]->label) + ": " + e;
            }
        }
        if (!allReady) {
            if (src.storageMode == MTLStorageModeShared && dst.storageMode == MTLStorageModeShared) {
                id<MTLCommandBuffer> sync = [queue commandBuffer];
                [sync commit];
                [sync waitUntilCompleted];
                std::vector<float> tmp[2];
                cpuRenderChain(j.defs, j.params, j.nStages, static_cast<const float*>(src.contents), j.srcRowFloats,
                               static_cast<float*>(dst.contents), j.dstRowFloats, j.width, j.height, j.flipY, tmp);
                return true;
            }
            error = "Metal kernel unavailable (" + firstError + "). See ~/Library/Logs/NodeOne/";
            return false;
        }

        // Intermediate buffers, kept across frames. Stages read neighbouring
        // pixels, so a stage can never write into the buffer it is reading.
        const int tmpRowFloats = j.width * 4;
        const NSUInteger need = (NSUInteger)tmpRowFloats * j.height * sizeof(float);
        const bool aliased = (src == dst);
        const bool needScratch = (j.nStages > 1) || aliased;
        if (needScratch && !j.scratch) {
            error = "chain scratch buffers unavailable";
            return false;
        }
        if (needScratch && j.scratch->bytes < need) {
            j.scratch->buf[0] = [dev newBufferWithLength:need options:MTLResourceStorageModePrivate];
            j.scratch->buf[1] = [dev newBufferWithLength:need options:MTLResourceStorageModePrivate];
            if (!j.scratch->buf[0] || !j.scratch->buf[1]) {
                j.scratch->bytes = 0;
                error = "could not allocate GPU buffers for the chain";
                return false;
            }
            j.scratch->bytes = need;
        }

        id<MTLCommandBuffer> cb = [queue commandBuffer];
        cb.label = @"Node_One Chain";

        // If the host handed us the same buffer in and out, take a copy first so
        // the first stage reads an untouched picture.
        id<MTLBuffer> in = src;
        int inRow = j.srcRowFloats;
        if (aliased) {
            blitCopy(cb, src, j.srcRowFloats, j.scratch->buf[1], tmpRowFloats, j.width, j.height);
            in = j.scratch->buf[1];
            inRow = tmpRowFloats;
        }

        for (int i = 0; i < j.nStages; ++i) {
            const bool last = (i == j.nStages - 1);
            id<MTLBuffer> out = last ? dst : j.scratch->buf[i & 1];
            const int outRow = last ? j.dstRowFloats : tmpRowFloats;
            encodeStage(cb, psos[i], j.params[i], j.defs[i]->paramsSize, in, inRow, out, outRow, j.width, j.height,
                        j.flipY);
            in = out;
            inRow = outRow;
        }
        [cb commit];
        if (j.scratch) scratchEnd(j.scratch, cb, queue);
        return true;
    }
}



} // namespace nodeone
