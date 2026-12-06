// =============================================================================
//  NODE_ONE OFX — generic OFX image effect driven by a PluginDef table
// -----------------------------------------------------------------------------
//  One class serves all Node_One effects. Each effect is described by the
//  tables generated from its DCTL (gen/<key>.cpp): parameters, groups, the
//  CPU kernel and the Metal source.
//  Rendering: Metal on the GPU when the host asks for it (DaVinci Resolve on
//  macOS), multithreaded CPU otherwise. Both run the same DCTL code.
// =============================================================================
#include "NodeOnePlugin.h"
#include <mutex>
#include "NodeOneLut.h"
#include "NodeOneMetal.h"
#include "NodeOneTrial.h"
#include "NodeTexture.h"
#include "NodeDensity.h"
#include "NodeDrtOffTables.h"
#include "NodeMatte.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <memory>
#include <string>
#include <thread>
#include <vector>

#include "ofxsImageEffect.h"

#ifndef NODEONE_BUILD_TAG
#define NODEONE_BUILD_TAG "dev"
#endif

// DCTL coordinates put the origin at the top-left; OFX puts row 0 at the
// bottom. 1 = convert (OFX-conformant hosts). Kept as a switch for hosts that
// hand GPU buffers top-down.
#ifndef NODEONE_FLIP_Y_CPU
#define NODEONE_FLIP_Y_CPU 1
#endif
#ifndef NODEONE_FLIP_Y_METAL
#define NODEONE_FLIP_Y_METAL 1
#endif

namespace nodeone {

static const char* const kSrcClip = kOfxImageEffectSimpleSourceClipName;
static const char* const kDstClip = kOfxImageEffectOutputClipName;
// V2.1 : Skin > Mask > Full Frame - la cle de peau a 1 sur toute l'image
// (source du masque 1, voir nodeone_mkey). L'entree de masque externe (source
// 2) reste dans les noyaux mais n'est pas proposee.
static const char* const kMatteParam = "skn_full";

// The LUT menu saves an index, and the index would move if the LUT folder
// changed. The chosen LUT's name is stored alongside it so a grade reopened
// later still finds the LUT it was made with.
static const char* const kLutChoice = "nodeone_lut";
static const char* const kLutName = "nodeone_lut_name";
static const char* const kLutNone = "None — the plugin's own render";

// ---- NODE DRT v3 : bascule du rendu (DRT Off) -------------------------------
// Ecrit un reglage entier (menu, case) dans le bloc de parametres, par son nom.
static void drtBlockSetInt(const PluginDef& def, std::vector<uint32_t>& block, const char* name, int32_t v)
{
    for (int i = 0; i < def.nParams; ++i)
        if (std::strcmp(def.params[i].name, name) == 0 && def.params[i].offset != kNoOffset &&
            def.params[i].offset != kPluginOnly) {
            std::memcpy(&block[def.params[i].offset / 4], &v, 4);
            return;
        }
}
// La LUT d'inversion sort du DaVinci Wide Gamut / Intermediate. Pour un autre
// espace d'entree, la conversion DWG -> gamut d'entree -> courbe d'entree est
// preparee ici : matrice = inverse(entree -> XYZ) x (DWG -> XYZ).
// NODE DRT v3 : journal de diagnostic du mode DRT Off (~/Library/Logs/NodeOne/NodeDRT3.log).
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

static int digitsForStep(double step)
{
    if (step <= 0.0) return 3;
    int d = (int)std::ceil(-std::log10(step) - 1e-9);
    return std::max(0, std::min(6, d));
}

// -----------------------------------------------------------------------------
//  Effect instance
// -----------------------------------------------------------------------------
class NodeOneEffect : public OFX::ImageEffect {
public:
    NodeOneEffect(OfxImageEffectHandle handle, const PluginDef& def)
        : OFX::ImageEffect(handle), _def(def)
    {
        _dstClip = fetchClip(kDstClip);
        _srcClip = fetchClip(kSrcClip);
        _params.resize(def.nParams, nullptr);
        for (int i = 0; i < def.nParams; ++i) {
            const ParamSpec& p = def.params[i];
            if (p.group == -2) continue;   // fixe a son defaut, jamais defini
            switch (p.kind) {
                case kParamFloat: _params[i] = fetchDoubleParam(p.name); break;
                case kParamBool: _params[i] = fetchBooleanParam(p.name); break;
                case kParamChoice: _params[i] = fetchChoiceParam(p.name); break;
                case kParamPush: _params[i] = fetchPushButtonParam(p.name); break;
            }
        }
        if (def.lutLogModeParam) {
            _lutChoice = fetchChoiceParam(kLutChoice);
            _lutName = fetchStringParam(kLutName);
            syncLutChoiceFromName();
        }
        {
            // Compile the kernel now, and its variant for the settings this
            // instance opens with, so the first frames do not wait for it.
            std::vector<uint32_t> block;
            fillParams(0.0, block);
            metalPrewarm(def, block.data());
        }
        _scratch = metalScratchCreate();
    }

    ~NodeOneEffect() override
    {
        if (_scratch) metalScratchDestroy(_scratch);
    }

private:
    // The saved name wins over the saved index, so a grade survives LUTs being
    // added to or removed from the folder between sessions.
    void syncLutChoiceFromName()
    {
        if (!_lutChoice || !_lutName) return;
        std::string want;
        _lutName->getValue(want);
        if (want.empty()) return;
        const std::vector<LutEntry>& cat = lutCatalog();
        for (size_t i = 0; i < cat.size(); ++i)
            if (cat[i].name == want) {
                int cur = 0;
                _lutChoice->getValue(cur);
                if (cur != (int)i + 1) _lutChoice->setValue((int)i + 1);
                return;
            }
    }

    // Empty when no LUT is selected, or when the saved one is gone.
    std::string selectedLutPath(double t)
    {
        if (!_lutChoice) return std::string();
        const std::vector<LutEntry>& cat = lutCatalog();
        std::string want;
        if (_lutName) _lutName->getValueAtTime(t, want);
        if (!want.empty()) {
            for (const LutEntry& e : cat)
                if (e.name == want) return e.path;
            return std::string();
        }
        int idx = 0;
        _lutChoice->getValueAtTime(t, idx);
        if (idx <= 0 || idx > (int)cat.size()) return std::string();
        return cat[idx - 1].path;
    }

    // Cherche un parametre par nom. Rend nullptr quand l'effet ne l'a pas :
    // le meme code de plugin sert les huit effets, et un seul porte le bloc WB.
    OFX::Param* paramByName(const char* want) const
    {
        for (int i = 0; i < _def.nParams; ++i)
            if (std::strcmp(_def.params[i].name, want) == 0) return _params[i];
        return nullptr;
    }


    // RESET D'UN GROUPE. Le bouton lit la TABLE DES GROUPES, il ne porte pas une
    // liste de noms ecrite a la main : un reglage ajoute plus tard dans le meme
    // groupe est donc remis a zero lui aussi, sans que personne ait a y penser -
    // et un reglage deplace ailleurs cesse d'etre touche, ce qui est correct.
    // Tout se fait dans un seul bloc d'edition, donc une seule annulation.
    // Un reglage est dans un groupe s'il y est directement ou dans l'une de
    // ses sous-sections : Reset Trims remet aussi Contrast, Midtones...
    bool inGroup(int g, int target) const
    {
        for (int n = 0; g >= 0 && n < 8; ++n, g = _def.groups[g].parent)
            if (g == target) return true;
        return false;
    }

    bool resetGroupOf(const std::string& buttonName)
    {
        int gi = -99;
        for (int i = 0; i < _def.nParams; ++i)
            if (std::strcmp(_def.params[i].name, buttonName.c_str()) == 0) { gi = _def.params[i].group; break; }
        if (gi == -99) return false;

        beginEditBlock("reset");
        for (int i = 0; i < _def.nParams; ++i) {
            const ParamSpec& p = _def.params[i];
            if (!inGroup(p.group, gi) || !_params[i]) continue;
            if (p.offset == kNoOffset) continue;      // les synthetiques n'ont pas de valeur
            if (p.kind == kParamFloat)
                static_cast<OFX::DoubleParam*>(_params[i])->setValue(p.def);
            else if (p.kind == kParamBool)
                static_cast<OFX::BooleanParam*>(_params[i])->setValue(p.def != 0.0);
            else if (p.kind == kParamChoice)
                static_cast<OFX::ChoiceParam*>(_params[i])->setValue((int)std::lround(p.def));
        }
        endEditBlock();
        return true;
    }

    void changedParam(const OFX::InstanceChangedArgs& args, const std::string& name) override
    {
        // CURVE VIEW : la case de Trims et celle de Scopes sont la MEME : cocher
        // ou decocher l'une met l'autre a la meme valeur (Reset compris).
        // v3 : idem pour Skin Check (Scopes) et son doublon dans Skin > Mask.
        if ((name == "trim_crv" || name == "crv_enable" || name == "skin_chk2" || name == "skin_check") && !_crvSync) {
            OFX::Param* a = paramByName(name.c_str());
            const char* other = name == "trim_crv" ? "crv_enable" : name == "crv_enable" ? "trim_crv"
                              : name == "skin_chk2" ? "skin_check" : "skin_chk2";
            OFX::Param* b = paramByName(other);
            if (a && b) {
                bool v = false, w = false;
                static_cast<OFX::BooleanParam*>(a)->getValue(v);
                static_cast<OFX::BooleanParam*>(b)->getValue(w);
                if (v != w) { _crvSync = true; static_cast<OFX::BooleanParam*>(b)->setValue(v); _crvSync = false; }
            }
        }
        // Tout bouton dont le nom finit par _reset remet son propre groupe a zero.
        if (name.size() > 6 && name.compare(name.size() - 6, 6, "_reset") == 0) {
            if (resetGroupOf(name)) return;
        }
        // DENSITY : deux cases "intelligentes", comme dans RELIEF.
        //   Show Zones  : la zone du curseur de zone que l'on touche ; la case
        //                 elle-meme, Pivot ou Softness : la carte des 3 zones.
        //   Show Colors : la couleur (ou sa Range) que l'on touche ; la case
        //                 elle-meme ou Saturation Focus : toutes les couleurs
        //                 actives.
        // Les deux cases s'excluent : en cocher une decoche l'autre. Le
        // reglage touche est retenu dans dp_mask_focus (secret).
        if (args.reason == OFX::eChangeUserEdit && name.compare(0, 3, "dp_") == 0) {
            if (OFX::Param* fp = paramByName("dp_mask_focus")) {
                static const char* const hues[6] = {"red", "yellow", "green", "cyan", "blue", "magenta"};
                const std::string k = name.substr(3);
                int f = -2;
                for (int i = 0; i < 6; ++i)
                    if (k == hues[i] || k == std::string(hues[i]) + "_rng") f = i;
                if (k == "sh") f = 6;
                else if (k == "mid") f = 7;
                else if (k == "hi") f = 8;
                else if (k == "zpiv" || k == "zsoft" || k == "show_zones") f = 9;
                else if (k == "show") f = 10;
                // Mask Smoothness, Saturation Focus, Global Strength : la vue reste
                // celle du dernier curseur touche, pour voir ce qu'ils font sur elle.
                if (f != -2) static_cast<OFX::DoubleParam*>(fp)->setValue((double)f);
            }
            if (name == "dp_show" || name == "dp_show_zones") {
                OFX::Param* me = paramByName(name.c_str());
                OFX::Param* other = paramByName(name == "dp_show" ? "dp_show_zones" : "dp_show");
                bool on = false;
                if (me) static_cast<OFX::BooleanParam*>(me)->getValue(on);
                if (on && other) static_cast<OFX::BooleanParam*>(other)->setValue(false);
            }
        }
        if (name != kLutChoice || !_lutChoice || !_lutName) {
            OFX::ImageEffect::changedParam(args, name);
            return;
        }
        int idx = 0;
        _lutChoice->getValue(idx);
        const std::vector<LutEntry>& cat = lutCatalog();
        _lutName->setValue(idx > 0 && idx <= (int)cat.size() ? cat[idx - 1].name : std::string());
    }

    // ---- TEXTURE (grain + halation) ----------------------------------------
    // Ses reglages sont propres au plugin : lus ici par nom. Un effet sans
    // etage Texture n'a pas ces parametres et rend une config inactive.
    double dbl(const char* n, double t, double def) const
    {
        OFX::Param* p = paramByName(n);
        return p ? static_cast<OFX::DoubleParam*>(p)->getValueAtTime(t) : def;
    }
    bool bln(const char* n, double t, bool def) const
    {
        OFX::Param* p = paramByName(n);
        return p ? static_cast<OFX::BooleanParam*>(p)->getValueAtTime(t) : def;
    }
    int chc(const char* n, double t, int def) const
    {
        OFX::Param* p = paramByName(n);
        int v = def;
        if (p) static_cast<OFX::ChoiceParam*>(p)->getValueAtTime(t, v);
        return v;
    }
    int blockInt(const std::vector<uint32_t>& block, const char* n, int def) const
    {
        for (int i = 0; i < _def.nParams; ++i)
            if (std::strcmp(_def.params[i].name, n) == 0 && _def.params[i].offset < kPluginOnly) {
                int32_t v = 0;
                std::memcpy(&v, &block[_def.params[i].offset / 4], 4);
                return v;
            }
        return def;
    }
    TextureSettings textureSettings(double t, const std::vector<uint32_t>& block) const
    {
        TextureSettings s;
        if (!paramByName("tx_gr_on")) return s;
        s.grainOn = bln("tx_gr_on", t, false) && !bln("tx_gr_bypass", t, false);
        s.gauge = chc("tx_gr_gauge", t, 1);
        s.amount = (float)dbl("tx_gr_amt", t, 1.0);
        s.size = (float)dbl("tx_gr_size", t, 1.0);
        s.colour = (float)dbl("tx_gr_col", t, 1.0);
        s.shadows = (float)dbl("tx_gr_sh", t, 1.0);
        s.midtones = (float)dbl("tx_gr_md", t, 1.0);
        s.highlights = (float)dbl("tx_gr_hi", t, 1.0);
        // Anime : un tirage par image (le numero d'image, pas le temps
        // fractionnaire d'un rendu sous-image). La graine change le tirage.
        const unsigned int frame = bln("tx_gr_anim", t, true) ? (unsigned int)(int64_t)std::floor(t + 0.5) * 5u : 0u;
        const unsigned int user = (unsigned int)std::lround(std::max(0.0, dbl("tx_gr_seed", t, 0.0)));
        s.seed = frame + user * 0x9E3779B1u + 0x1B873593u;
        s.halOn = false;   // Halation retiree de Node DRT en 1.3 (plus de reglages dans l'Inspector)
        s.gamut = blockInt(block, "in_gamut", 15);
        s.oetf = blockInt(block, "in_oetf", 1);
        return s;
    }

    // ---- DENSITY PRO (from RELIEF) --------------------------------------------
    DensitySettings densitySettings(double t, const std::vector<uint32_t>& block) const
    {
        DensitySettings s;
        if (!paramByName("dp_hi")) return s;
        s.on = true;   // v2 : plus de bypass global (Zones et Colors ont chacun le leur)
        // Les cases : Show Zones montre une zone (6..8) ou la carte (9),
        // Show Colors une couleur (0..5) ou toutes les couleurs actives (10).
        // Le dernier reglage touche n'est suivi que s'il est du bon cote.
        const bool showZ = bln("dp_show_zones", t, false), showC = bln("dp_show", t, false);
        const int mf = (int)std::lround(dbl("dp_mask_focus", t, -1.0));
        s.show = showZ || showC;
        s.maskFocus = showZ ? ((mf >= 6 && mf <= 9) ? mf : 9) : ((mf >= 0 && mf <= 5) || mf == 10 ? mf : 10);
        const bool zonesOn = !bln("dp_zones_bypass", t, false), coloursOn = !bln("dp_colors_bypass", t, false);
        s.zone[0] = zonesOn ? (float)dbl("dp_sh", t, 0.0) : 0.0f;
        s.zone[1] = zonesOn ? (float)dbl("dp_mid", t, 0.0) : 0.0f;
        s.zone[2] = zonesOn ? (float)dbl("dp_hi", t, 0.0) : 0.0f;
        static const char* const hn[6] = {"dp_red", "dp_yellow", "dp_green", "dp_cyan", "dp_blue", "dp_magenta"};
        static const char* const rn[6] = {"dp_red_rng", "dp_yellow_rng", "dp_green_rng", "dp_cyan_rng", "dp_blue_rng", "dp_magenta_rng"};
        for (int k = 0; k < 6; ++k) { s.hue[k] = coloursOn ? (float)dbl(hn[k], t, 0.0) : 0.0f; s.range[k] = (float)dbl(rn[k], t, 1.0); }
        s.boost = (float)dbl("dp_boost", t, 0.0);
        s.focus = (float)dbl("dp_focus", t, 40.0);
        s.zpiv = (float)dbl("dp_zpiv", t, 0.0);
        s.zsoft = (float)dbl("dp_zsoft", t, 0.5);
        s.zonesSmooth = (float)dbl("dp_zones_smooth", t, 0.0);
        s.colorsSmooth = (float)dbl("dp_colors_smooth", t, 0.0);
        s.gamut = blockInt(block, "in_gamut", 15);
        s.oetf = blockInt(block, "in_oetf", 1);
        return s;
    }

    void fillParams(double t, std::vector<uint32_t>& block)
    {
        block.assign(_def.paramsSize / 4, 0u);
        for (int i = 0; i < _def.nParams; ++i) {
            const ParamSpec& p = _def.params[i];
            // Un parametre SYNTHETIQUE n'existe que dans le plugin : il n'a pas
            // de place dans le bloc du kernel, donc rien a y ecrire. Pareil pour
            // un reglage PROPRE AU PLUGIN (l'etage Texture), lu a part.
            if (p.offset == kNoOffset || p.offset == kPluginOnly) continue;
            uint32_t* slot = &block[p.offset / 4];
            if (p.kind == kParamFloat) {
                float v = (float)p.def;
                if (_params[i]) v = (float)static_cast<OFX::DoubleParam*>(_params[i])->getValueAtTime(t);
                std::memcpy(slot, &v, 4);
            } else {
                int32_t v = (int32_t)std::lround(p.def);
                if (_params[i]) {
                    if (p.kind == kParamBool) v = static_cast<OFX::BooleanParam*>(_params[i])->getValueAtTime(t) ? 1 : 0;
                    else static_cast<OFX::ChoiceParam*>(_params[i])->getValueAtTime(t, v);
                }
                std::memcpy(slot, &v, 4);
            }
        }
    }

    void render(const OFX::RenderArguments& args) override
    {
        // One render at a time per instance: the instance keeps working
        // buffers between frames (see _renderMutex).
        std::lock_guard<std::mutex> renderLock(_renderMutex);
        std::unique_ptr<OFX::Image> dst(_dstClip->fetchImage(args.time));
        std::unique_ptr<OFX::Image> src(_srcClip->fetchImage(args.time));
        if (!dst || !src) OFX::throwSuiteStatusException(kOfxStatFailed);
        if (dst->getPixelDepth() != OFX::eBitDepthFloat || src->getPixelDepth() != OFX::eBitDepthFloat ||
            dst->getPixelComponents() != OFX::ePixelComponentRGBA ||
            src->getPixelComponents() != OFX::ePixelComponentRGBA)
            OFX::throwSuiteStatusException(kOfxStatErrImageFormat);

        const OfxRectI sb = src->getBounds();
        const OfxRectI db = dst->getBounds();
        if (sb.x1 != db.x1 || sb.y1 != db.y1 || sb.x2 != db.x2 || sb.y2 != db.y2)
            OFX::throwSuiteStatusException(kOfxStatErrImageFormat);
        const int W = sb.x2 - sb.x1, H = sb.y2 - sb.y1;
        if (W <= 0 || H <= 0) return;

        std::vector<uint32_t> block;
        fillParams(args.time, block);

        // V2.1 : SOURCE DU MASQUE PEAU (0 la cle, 1 toute l'image - Full Frame).
        int matteSrc = 0;
        for (int i = 0; i < _def.nParams; ++i)
            if (std::strcmp(_def.params[i].name, kMatteParam) == 0 && _def.params[i].offset != kNoOffset) {
                int32_t v = 0;
                std::memcpy(&v, &block[_def.params[i].offset / 4], 4);
                matteSrc = v != 0 ? 1 : 0;
                break;
            }
#ifdef NODEDRT_TRIAL
        // Trial build: once the trial is over, the kernel's hidden switch
        // covers the picture with the watermark.
        if (trial::expired())
            for (int i = 0; i < _def.nParams; ++i)
                if (std::strcmp(_def.params[i].name, "trial_mark") == 0 && _def.params[i].offset != kNoOffset) {
                    const int32_t v = 1;
                    std::memcpy(&block[_def.params[i].offset / 4], &v, 4);
                    break;
                }
#endif

        // A chosen LUT takes over the display rendering: the DCTL is switched to
        // its log output and the LUT finishes the picture.
        const Lut3D* lut = nullptr;
        if (_def.lutLogModeParam) {
            const std::string path = selectedLutPath(args.time);
            if (!path.empty()) {
                std::string err;
                lut = lutLoad(path, err);
                if (!lut) {
                    setPersistentMessage(OFX::Message::eMessageError, "", std::string(_def.label) + ": " + err);
                    OFX::throwSuiteStatusException(kOfxStatFailed);
                }
                for (int i = 0; i < _def.nParams; ++i)
                    if (std::strcmp(_def.params[i].name, _def.lutLogModeParam) == 0) {
                        const int32_t v = _def.lutLogModeValue;
                        std::memcpy(&block[_def.params[i].offset / 4], &v, 4);
                        break;
                    }
            }
        }

        // NODE DRT v3 : DRT Off. Le DCTL a rendu l'image sur sa reference fixe
        // (Rec.709, 100 nits) et sorti les coordonnees de son shaper ; la LUT
        // d'inversion du rendu Default, portee par le bundle, la ramene en
        // scene (DWG / Intermediate), puis la conversion la remet dans l'espace
        // d'entree. Un seul rendu par pixel, plus une lecture de LUT.
        // NODE DRT v3 : en DRT Off, le DCTL sort directement l'image de scene
        // dans l'espace d'entree ; aucune etape supplementaire ici.
        LutOutConv drtConv;

        // Density Pro puis Texture : calcules sur l'image d'entree, avant le DCTL.
        const DensitySettings den = densitySettings(args.time, block);
        DensityPlan denPlan;
        const bool denOn = den.active();
        if (denOn) densityPlan(den, W, H, denPlan);
        const TextureSettings tex = textureSettings(args.time, block);
        TexturePlan texPlan;
        const bool texOn = tex.active();
        if (texOn) texturePlan(tex, W, H, texPlan);

        if (args.isEnabledMetalRender && args.pMetalCmdQ) {
            MetalJob job;
            job.texture = texOn ? &texPlan : nullptr;
            job.density = denOn ? &denPlan : nullptr;
            job.def = &_def;
            job.params = block.data();
            job.commandQueue = args.pMetalCmdQ;
            job.srcBuffer = src->getPixelData();
            job.dstBuffer = dst->getPixelData();
            job.width = W;
            job.height = H;
            job.srcRowFloats = src->getRowBytes() > 0 ? src->getRowBytes() / 4 : W * 4;
            job.dstRowFloats = dst->getRowBytes() > 0 ? dst->getRowBytes() / 4 : W * 4;
            job.flipY = NODEONE_FLIP_Y_METAL;
            job.lut = lut;
            job.lutConv = drtConv.on ? &drtConv : nullptr;
            job.scratch = _scratch;
            job.matteSrc = matteSrc;
            std::string err;
            if (!metalRender(job, err)) {
                setPersistentMessage(OFX::Message::eMessageError, "", std::string(_def.label) + ": " + err);
                OFX::throwSuiteStatusException(kOfxStatFailed);
            }
            return;
        }

        // ---- CPU -------------------------------------------------------------
        // V2.1 : l'entree Skin Matte pour le rendu CPU de ce fil (cpuRender la
        // passe a ses fils), effacee en sortie
        struct CpuMatteScope {
            ~CpuMatteScope() { cpuMatte() = MatteRef(); }
        } cpuMatteScope;
        {
            MatteRef& m = cpuMatte();
            m = MatteRef();
            m.src = matteSrc;
        }
        const float* sp = static_cast<const float*>(src->getPixelAddress(sb.x1, sb.y1));
        float* dp = static_cast<float*>(dst->getPixelAddress(db.x1, db.y1));
        const ptrdiff_t srf = src->getRowBytes() / (ptrdiff_t)sizeof(float);
        const ptrdiff_t drf = dst->getRowBytes() / (ptrdiff_t)sizeof(float);
        const OfxRectI rw = args.renderWindow;
        const int r0 = std::max(0, rw.y1 - sb.y1), r1 = std::min(H, rw.y2 - sb.y1);
        std::vector<float> texBuf, denBuf;
        const float* in = sp;
        ptrdiff_t inRow = srf;
        if (denOn) {
            denBuf.resize((size_t)W * 4 * H);
            densityCPU(denPlan, sp, srf, denBuf.data(), (ptrdiff_t)W * 4);
            in = denBuf.data();
            inRow = (ptrdiff_t)W * 4;
        }
        if (texOn) {
            texBuf.resize((size_t)W * 4 * H);
            textureCPU(texPlan, in, inRow, texBuf.data(), (ptrdiff_t)W * 4);
            in = texBuf.data();
            inRow = (ptrdiff_t)W * 4;
        }
        if (lut) {
            // DCTL into scratch, then the LUT into the output.
            _lutTmp.resize((size_t)W * 4 * H);
            cpuRender(_def, block.data(), in, inRow, _lutTmp.data(), (ptrdiff_t)W * 4, W, H, 0, H, NODEONE_FLIP_Y_CPU);
            lutApplyCPUThreaded(*lut, _lutTmp.data(), (ptrdiff_t)W * 4, dp, drf, W, H, drtConv.on ? &drtConv : nullptr);
            return;
        }
        cpuRender(_def, block.data(), in, inRow, dp, drf, W, H, r0, r1, NODEONE_FLIP_Y_CPU);
    }

    bool isIdentity(const OFX::IsIdentityArguments&, OFX::Clip*&, double&) override { return false; }

    void getRegionsOfInterest(const OFX::RegionsOfInterestArguments& args, OFX::RegionOfInterestSetter& rois) override
    {
        // Spatial DCTLs may sample anywhere in the frame (the WB and Skin
        // checkers read the whole picture): always ask for the full source.
        if (_def.spatial) rois.setRegionOfInterest(*_srcClip, _srcClip->getRegionOfDefinition(args.time));
        else OFX::ImageEffect::getRegionsOfInterest(args, rois);
    }

    const PluginDef& _def;
    OFX::Clip* _dstClip = nullptr;
    OFX::Clip* _srcClip = nullptr;
    std::vector<OFX::Param*> _params;
    OFX::ChoiceParam* _lutChoice = nullptr;
    OFX::StringParam* _lutName = nullptr;
    bool _crvSync = false;   // Curve View : synchronisation Trims <-> Scopes en cours
    std::vector<float> _lutTmp;
    // The Deliver page may render several frames of one instance at once.
    // The working buffers (_lutTmp, _scratch) serve one render at a time.
    std::mutex _renderMutex;
    MetalScratch* _scratch = nullptr;
};

// -----------------------------------------------------------------------------
//  CPU path — rows split across all cores
// -----------------------------------------------------------------------------
void cpuRender(const PluginDef& def, const void* params, const float* src, ptrdiff_t srcRowFloats, float* dst,
               ptrdiff_t dstRowFloats, int W, int H, int r0, int r1, int flipY)
{
    const int rows = r1 - r0;
    if (rows <= 0) return;
    unsigned n = std::max(1u, std::thread::hardware_concurrency());
    n = std::min<unsigned>(n, (unsigned)rows);
    if (n == 1) {
        def.cpuRender(params, src, srcRowFloats, dst, dstRowFloats, W, H, r0, r1, flipY);
        return;
    }
    std::vector<std::thread> pool;
    pool.reserve(n);
    const MatteRef mr = cpuMatte();   // V2.1 : l'entree Skin Matte, recopiee sur chaque fil
    for (unsigned i = 0; i < n; ++i) {
        const int a = r0 + (int)((long long)rows * i / n);
        const int b = r0 + (int)((long long)rows * (i + 1) / n);
        pool.emplace_back([=, &def] {
            cpuMatte() = mr;
            def.cpuRender(params, src, srcRowFloats, dst, dstRowFloats, W, H, a, b, flipY);
        });
    }
    for (auto& t : pool) t.join();
}

// -----------------------------------------------------------------------------
//  CPU chain — ping-pong through two scratch buffers, last stage writes to dst
// -----------------------------------------------------------------------------
void cpuRenderChain(const PluginDef* const* defs, const void* const* params, int n, const float* src,
                    ptrdiff_t srcRow, float* dst, ptrdiff_t dstRow, int W, int H, int flipY,
                    std::vector<float> tmp[2])
{
    if (n <= 0) {
        for (int row = 0; row < H; ++row)
            std::memcpy(dst + row * dstRow, src + row * srcRow, (size_t)W * 4 * sizeof(float));
        return;
    }
    const ptrdiff_t tmpRow = (ptrdiff_t)W * 4;
    if (n > 1) tmp[0].resize((size_t)tmpRow * H);
    if (n > 2) tmp[1].resize((size_t)tmpRow * H);
    const float* in = src;
    ptrdiff_t inRow = srcRow;
    for (int i = 0; i < n; ++i) {
        const bool last = (i == n - 1);
        float* out = last ? dst : tmp[i & 1].data();
        const ptrdiff_t outRow = last ? dstRow : tmpRow;
        cpuRender(*defs[i], params[i], in, inRow, out, outRow, W, H, 0, H, flipY);
        in = out;
        inRow = outRow;
    }
}

// -----------------------------------------------------------------------------
//  Description
// -----------------------------------------------------------------------------
void describePlugin(const PluginDef& def, OFX::ImageEffectDescriptor& desc)
{
#ifdef NODEDRT_TRIAL
    {
        static const std::string trialLabel = std::string(def.label) + " Trial";
        desc.setLabels(trialLabel.c_str(), trialLabel.c_str(), trialLabel.c_str());
    }
#else
    desc.setLabels(def.label, def.label, def.label);
#endif
    desc.setPluginGrouping(def.grouping);
    desc.setPluginDescription(def.description);
    desc.addSupportedContext(OFX::eContextFilter);
    desc.addSupportedContext(OFX::eContextGeneral);
    desc.addSupportedBitDepth(OFX::eBitDepthFloat);
    desc.setSingleInstance(false);
    desc.setHostFrameThreading(false);
    // Un effet per-pixel rend la meme image a toute echelle : Resolve peut alors
    // le rendre a resolution reduite (proxy, lecture optimisee) au lieu de
    // toujours calculer la pleine definition.
    // Multi-resolution : oui, meme en spatial. Les echantillons du masque peau
    // ont un rayon proportionnel a la HAUTEUR de l'image (H/360) et les
    // incrustations sont dessinees en fraction de la hauteur : a une echelle
    // de rendu reduite (visionneuse, proxy), le resultat est le meme a
    // l'echelle. Le refuser forcait Resolve a calculer en pleine resolution.
    desc.setSupportsMultiResolution(true);
    desc.setSupportsTiles(false);
    desc.setTemporalClipAccess(false);
    desc.setRenderTwiceAlways(false);
    desc.setSupportsMultipleClipPARs(false);
    // Instance-safe: several instances render in parallel, one instance
    // renders one frame at a time (it keeps working buffers between frames).
    desc.setRenderThreadSafety(OFX::eRenderInstanceSafe);
#if defined(__APPLE__)
    desc.setSupportsMetalRender(true);
#endif
}

void describePluginInContext(const PluginDef& def, OFX::ImageEffectDescriptor& desc, OFX::ContextEnum)
{
    OFX::ClipDescriptor* src = desc.defineClip(kSrcClip);
    src->addSupportedComponent(OFX::ePixelComponentRGBA);
    src->setTemporalClipAccess(false);
    src->setSupportsTiles(false);
    src->setIsMask(false);

    OFX::ClipDescriptor* dst = desc.defineClip(kDstClip);
    dst->addSupportedComponent(OFX::ePixelComponentRGBA);
    dst->setSupportsTiles(false);

    OFX::PageParamDescriptor* page = desc.definePageParam("Controls");

    // GROUPES. Un groupe est defini au moment ou son premier reglage arrive,
    // donc dans l'ordre de lecture de l'Inspector. Un sous-groupe (parent >= 0)
    // est un groupe OFX standard niche dans son parent : une sous-section
    // repliable, comme dans les effets livres avec Resolve. Le parent est
    // toujours defini avant ses enfants.
    std::vector<OFX::GroupParamDescriptor*> groups(def.nGroups, nullptr);

    auto addLutMenu = [&](int g) {
        // The LUT menu belongs with the Look controls: choosing a print LUT is
        // choosing a look, and it replaces the renderer that the looks drive.
        const bool lutHere = def.lutLogModeParam &&
                             ((g < 0 && !def.lutGroup) ||
                              (g >= 0 && def.lutGroup && std::strcmp(def.groups[g].name, def.lutGroup) == 0));
        if (lutHere) {
            OFX::ChoiceParamDescriptor* c = desc.defineChoiceParam(kLutChoice);
            c->setLabels("Print Film LUT", "Print Film LUT", "Print Film LUT");
            c->setHint("A print LUT is a display rendering of its own, so choosing one replaces the plugin's "
                       "own render: the picture is converted to the gamut and log curve set below and handed to "
                       "the LUT. Off returns to the plugin's render and the Look menu.");
            c->appendOption(kLutNone);
            for (const LutEntry& e : lutCatalog()) c->appendOption(e.name);
            c->setDefault(0);
            c->setAnimates(false);
            if (g >= 0) c->setParent(*groups[g]);
            page->addChild(*c);

            // Hidden companion: remembers the LUT by name, not by position.
            OFX::StringParamDescriptor* n = desc.defineStringParam(kLutName);
            n->setLabels("", "", "");
            n->setDefault("");
            n->setIsSecret(true);
            n->setAnimates(false);
            n->setEvaluateOnChange(false);
            if (g >= 0) n->setParent(*groups[g]);
            page->addChild(*n);
        }
    };

    auto openGroup = [&](int g) {
        int chain[8]; int n = 0;
        for (int x = g; x >= 0 && n < 8; x = def.groups[x].parent) chain[n++] = x;
        for (int k = n - 1; k >= 0; --k) {
            const int x = chain[k];
            if (groups[x]) continue;
            OFX::GroupParamDescriptor* gp = desc.defineGroupParam(def.groups[x].name);
            gp->setLabels(def.groups[x].label, def.groups[x].label, def.groups[x].label);
            gp->setOpen(def.groups[x].open != 0);
            if (def.groups[x].parent >= 0) gp->setParent(*groups[def.groups[x].parent]);
            page->addChild(*gp);
            groups[x] = gp;
            addLutMenu(x);
        }
    };

    auto defineParam = [&](const ParamSpec& p, OFX::GroupParamDescriptor* parent) {
        // Un bouton n'est pas un ValueParamDescriptor : il derive directement
        // de ParamDescriptor et n'a ni valeur ni animation. On garde donc les
        // deux pointeurs, le commun pour le libelle et le parent, le second
        // pour ce qui n'existe que sur un parametre porteur de valeur.
        OFX::ParamDescriptor* pd = nullptr;
        OFX::ValueParamDescriptor* vp = nullptr;
        if (p.kind == kParamFloat) {
            OFX::DoubleParamDescriptor* d = desc.defineDoubleParam(p.name);
            d->setDoubleType(OFX::eDoubleTypePlain);
            d->setDefault(p.def);
            d->setRange(p.min, p.max);
            d->setDisplayRange(p.min, p.max);
            d->setIncrement(p.step > 0 ? p.step : 0.001);
            d->setDigits(digitsForStep(p.step));
            // Un flottant SYNTHETIQUE est un afficheur, pas un reglage : le
            // score de confiance de l'analyse est ecrit par le plugin et n'a
            // pas de sens si l'utilisateur le change. Il est donc grise, et il
            // ne s'anime pas.
            if (p.offset == kNoOffset) { d->setEnabled(false); d->setAnimates(false); }
            vp = d;
        } else if (p.kind == kParamBool) {
            OFX::BooleanParamDescriptor* b = desc.defineBooleanParam(p.name);
            b->setDefault(p.def != 0.0);
            vp = b;
        } else if (p.kind == kParamPush) {
            pd = desc.definePushButtonParam(p.name);
        } else {
            OFX::ChoiceParamDescriptor* c = desc.defineChoiceParam(p.name);
            for (int o = 0; o < p.nOptions; ++o) c->appendOption(p.options[o]);
            c->setDefault((int)std::lround(p.def));
            vp = c;
        }
        if (vp) { if (!(p.kind == kParamFloat && p.offset == kNoOffset)) vp->setAnimates(true); pd = vp; }
        if (!pd) return;
        // Density Pro : le reglage suivi par Show Mask est tenu par le plugin,
        // jamais montre ni anime.
        if (vp && std::strcmp(p.name, "dp_mask_focus") == 0) { vp->setIsSecret(true); vp->setAnimates(false); }
        pd->setLabels(p.label, p.label, p.label);
        if (p.hint && *p.hint) pd->setHint(p.hint);
        if (parent) pd->setParent(*parent);
        page->addChild(*pd);
    };

    // Reglages hors groupe d'abord, puis les groupes, dans l'ordre de la table.
    addLutMenu(-1);
    for (int i = 0; i < def.nParams; ++i)
        if (def.params[i].group == -1) defineParam(def.params[i], nullptr);
    for (int i = 0; i < def.nParams; ++i) {
        const int g = def.params[i].group;
        if (g < 0) continue;
        openGroup(g);
        defineParam(def.params[i], groups[g]);
    }

    // About — read-only text, collapsed.
    OFX::GroupParamDescriptor* about = desc.defineGroupParam("grp_about");
    about->setLabels("About", "About", "About");
    about->setOpen(false);
    page->addChild(*about);
    std::vector<std::string> lines;
    for (int i = 0; i < def.nAbout; ++i) lines.push_back(def.about[i]);
    if (def.lutLogModeParam) {
        size_t bundled = 0;
        for (const LutEntry& e : lutCatalog())
            if (e.bundled) ++bundled;
        const size_t onDisk = lutCatalog().size() - bundled;
        if (bundled)
            lines.push_back(std::to_string(bundled) + " print LUTs travel inside this plugin, plus " +
                            std::to_string(onDisk) + " found in your Resolve LUT folders. The bundled ones are "
                            "Blackmagic Design's, licensed to you with Resolve: this build is for your machine, "
                            "not for passing on.");
        else
            lines.push_back(std::to_string(onDisk) + " LUTs found in your Resolve LUT folders. "
                            "None are built into this plugin.");
    }
    lines.push_back(std::string("Build ") + NODEONE_BUILD_TAG + (def.metalSource ? " — Metal GPU + CPU" : " — CPU"));
    for (size_t i = 0; i < lines.size(); ++i) {
        OFX::StringParamDescriptor* s = desc.defineStringParam("about_" + std::to_string(i));
        s->setLabels("", "", "");
        s->setStringType(OFX::eStringTypeLabel);
        s->setDefault(lines[i]);
        s->setHint(lines[i]);
        s->setAnimates(false);
        s->setEvaluateOnChange(false);
        s->setIsPersistant(false);
        // Greyed on purpose. These are credits, not controls: greying them
        // says so at a glance and stops anyone mistaking a line for something
        // they can set. Nothing is stored either way — editing a line changes
        // nothing and it returns on reopen — so this is purely about how the
        // panel reads.
        s->setEnabled(false);
        s->setParent(*about);
        page->addChild(*s);
    }
}

OFX::ImageEffect* createEffect(OfxImageEffectHandle handle, const PluginDef& def)
{
    return new NodeOneEffect(handle, def);
}

} // namespace nodeone
