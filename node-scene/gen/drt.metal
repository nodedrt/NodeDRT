// =============================================================================
//  NODE_ONE OFX — DCTL compatibility layer, Metal Shading Language
// -----------------------------------------------------------------------------
//  Compiled at runtime (MTLDevice newLibraryWithSource) with fast-math OFF:
//  no reassociation, NaN and infinity keep their IEEE meaning.
//  PERFORMANCE (26 octobre 2026) : pow, exp, exp2, log, log2 et la racine
//  cubique utilisent les versions RAPIDES du GPU (metal::fast), qui coutent
//  une fraction des versions precises. Mesure sur 4 images reelles et tous les
//  reglages : ecart a la version precise 0.0002/255 au pire sans reglage peau,
//  0.02/255 avec - invisible - pour un rendu 2.2 fois plus rapide. pow rapide
//  n'est utilise que pour une base strictement positive (son domaine) : zero,
//  negatif, NaN passent par la version precise et gardent leur resultat exact.
//  sin, cos, atan2 et le reste restent PRECIS : leurs versions rapides
//  faussaient 0.5 pour cent des pixels.
//  No "using namespace metal": DCTL helper names can never collide with the
//  Metal standard library.
// =============================================================================
#include <metal_stdlib>

// The DCTLs carry variables kept for readability or future use; that is the
// author's business, not a defect. Keep the kernel log free for real errors.
#pragma clang diagnostic ignored "-Wunused-variable"
#pragma clang diagnostic ignored "-Wunused-function"
#pragma clang diagnostic ignored "-Wunused-but-set-variable"

#define __RESOLVE_VER_MAJOR__ 20
#define __RESOLVE_VER_MINOR__ 0
#define __DEVICE__
#define __CONSTANT__ constant
#define __CONSTANTREF__ constant
#define __TEXTURE__ DctlTex
#define __PARAMSREF__ constant
#define DEVICE_IS_METAL 1

inline float2 make_float2(float x, float y) { return float2(x, y); }
inline float3 make_float3(float x, float y, float z) { return float3(x, y, z); }
inline float4 make_float4(float x, float y, float z, float w) { return float4(x, y, z, w); }

inline float _fabs(float x) { return metal::fabs(x); }
inline float _powf(float x, float y) { return x > 0.0f ? metal::fast::powr(x, y) : metal::precise::pow(x, y); }
inline float _sqrtf(float x) { return metal::sqrt(x); }
inline float _rsqrtf(float x) { return metal::rsqrt(x); }
// Metal has no cbrt(). Same expression as the CPU layer, so both agree.
inline float _cbrtf(float x) { return x != 0.0f ? metal::copysign(metal::fast::powr(metal::fabs(x), 1.0f / 3.0f), x) : x; }
inline float _expf(float x) { return metal::fast::exp(x); }
inline float _exp2f(float x) { return metal::fast::exp2(x); }
inline float _exp10f(float x) { return metal::exp10(x); }
inline float _logf(float x) { return metal::fast::log(x); }
inline float _log2f(float x) { return metal::fast::log2(x); }
inline float _log10f(float x) { return metal::log10(x); }
inline float _sinf(float x) { return metal::precise::sin(x); }
inline float _cosf(float x) { return metal::precise::cos(x); }
inline float _tanf(float x) { return metal::precise::tan(x); }
inline float _asinf(float x) { return metal::precise::asin(x); }
inline float _acosf(float x) { return metal::precise::acos(x); }
inline float _atanf(float x) { return metal::precise::atan(x); }
inline float _atan2f(float y, float x) { return metal::precise::atan2(y, x); }
inline float _sinhf(float x) { return metal::precise::sinh(x); }
inline float _coshf(float x) { return metal::precise::cosh(x); }
inline float _tanhf(float x) { return metal::precise::tanh(x); }
inline float _hypotf(float x, float y) { return metal::sqrt(x * x + y * y); }
inline float _fmod(float x, float y) { return metal::fmod(x, y); }
inline float _fmodf(float x, float y) { return metal::fmod(x, y); }
inline float _floorf(float x) { return metal::floor(x); }
inline float _floor(float x) { return metal::floor(x); }
inline float _ceilf(float x) { return metal::ceil(x); }
inline float _ceil(float x) { return metal::ceil(x); }
inline float _truncf(float x) { return metal::trunc(x); }
inline float _round(float x) { return metal::round(x); }
inline float _roundf(float x) { return metal::round(x); }
inline float _fmaxf(float a, float b) { return metal::fmax(a, b); }
inline float _fminf(float a, float b) { return metal::fmin(a, b); }
inline float _fdimf(float a, float b) { return metal::fdim(a, b); }
inline float _fmaf(float a, float b, float c) { return metal::fma(a, b, c); }
inline float _copysignf(float a, float b) { return metal::copysign(a, b); }
inline float _ldexpf(float a, int e) { return metal::ldexp(a, e); }
inline float _clampf(float x, float lo, float hi) { return metal::fmin(metal::fmax(x, lo), hi); }
inline float _saturatef(float x) { return metal::fmin(metal::fmax(x, 0.0f), 1.0f); }
inline float _mix(float a, float b, float t) { return a + (b - a) * t; }
inline float3 _mix(float3 a, float3 b, float t) { return a + (b - a) * t; }
inline int _isnan(float x) { return metal::isnan(x) ? 1 : 0; }
inline int _isinf(float x) { return metal::isinf(x) ? 1 : 0; }
inline int _isfinite(float x) { return metal::isfinite(x) ? 1 : 0; }

// One colour channel of the source image. DCTL coordinates: origin top-left.
// Reads outside the frame clamp to the nearest edge pixel.
struct DctlTex {
    const device float* base;
    int rowFloats;
    int w, h, ch;
    int flipY;
    const device float* aux;   // per-pixel values precomputed by the plugin (skin mask), or the source
    int auxPlane;              // floats per plane of aux (one plane per look pass)
    const device half* film;   // film print tables (NodeFilm), or a dummy
    int filmN;                 // grid size of one table (0: no tables)
    device float* ost;         // NODE DRT v3: per-pixel state between staged passes (DRT Off)
    const device float* mat;   // V2.1: the Skin Matte input (RGBA), or the source when none
    int matRow, matW, matH;    // its floats per row and size (matRow 0: no matte connected)
    int msrc;                  // V2.1: skin mask source - 0 skin key, 1 whole image, 2 external matte
    device float* skb;         // V2.1: skin base grids (Evenness / Shine / Tone Match), or a dummy
};
inline float _tex2D(DctlTex t, int x, int y) {
    x = x < 0 ? 0 : (x >= t.w ? t.w - 1 : x);
    y = y < 0 ? 0 : (y >= t.h ? t.h - 1 : y);
    const int row = t.flipY ? (t.h - 1 - y) : y;
    return t.base[row * t.rowFloats + x * 4 + t.ch];
}

// SKIN MASK, precomputed (NODEONE_SKIN_FEAT): what each pixel brings to the
// mask - skin_tap() of the DCTL, written once per pixel by a pre-pass of the
// same kernel (NODEONE_SKIN_PREPASS). Same layout, rows and edge clamping as
// _tex2D; one W x H x 4 plane per look pass.
inline float3 nodeone_skin_feat(DctlTex t, int x, int y, int pass) {
    x = x < 0 ? 0 : (x >= t.w ? t.w - 1 : x);
    y = y < 0 ? 0 : (y >= t.h ? t.h - 1 : y);
    const int row = t.flipY ? (t.h - 1 - y) : y;
    const device float* p = t.aux + pass * t.auxPlane + (row * t.w + x) * 4;
    return float3(p[0], p[1], p[2]);
}

// NODE DRT V2.1 - SOURCE DU MASQUE PEAU. 0 : la cle de peau (m tel quel) ;
// 1 : toute l'image (1 partout) ; 2 : le masque branche sur l'entree Skin
// Matte (sa luminance, bornee 0..1 ; 0 partout si rien n'est branche). Lu au
// pixel d'echantillon, il remplace la decision de peau AVANT Softness et Edge
// Refine : tout le reste de la section suit, au pixel pres, comme la cle.
#define NODEONE_MATTE 1
inline float nodeone_mkey(DctlTex t, int x, int y, float m) {
    if (t.msrc == 1) return 1.0f;
    if (t.msrc != 2) return m;
    if (t.matRow <= 0 || t.matW <= 0 || t.matH <= 0) return 0.0f;
    x = x < 0 ? 0 : (x >= t.w ? t.w - 1 : x);
    y = y < 0 ? 0 : (y >= t.h ? t.h - 1 : y);
    const int mx = t.matW == t.w ? x : ((2 * x + 1) * t.matW) / (2 * t.w);
    const int my = t.matH == t.h ? y : ((2 * y + 1) * t.matH) / (2 * t.h);
    const int row = t.flipY ? (t.matH - 1 - my) : my;
    const device float* p = t.mat + row * t.matRow + mx * 4;
    const float v = 0.2126f * p[0] + 0.7152f * p[1] + 0.0722f * p[2];
    return v < 0.0f ? 0.0f : (v > 1.0f ? 1.0f : v);
}

// NODE DRT V2.1 - LE FOND DE PEAU (Evenness, Shine, Tone Match) : dans le
// tampon skb, la grille fine, puis la locale, puis la visage, chacune a une
// place fixe (sa plus grande taille possible : pas 2, 4, 8). Un point = 4 floats.
#define NODEONE_SKB 1
inline int nodeone_skb_capf(int W, int H) { return ((W / 2 + 1) * (H / 2 + 1)) * 4; }
inline int nodeone_skb_capm(int W, int H) { return ((W / 4 + 1) * (H / 4 + 1)) * 4; }
inline float4 nodeone_skb_m(DctlTex t, int gx, int gy, int nmx) {
    const device float* p = t.skb + nodeone_skb_capf(t.w, t.h) + (gy * nmx + gx) * 4;
    return float4(p[0], p[1], p[2], p[3]);
}
inline float4 nodeone_skb_s(DctlTex t, int gx, int gy, int nbx) {
    const device float* p = t.skb + (gy * nbx + gx) * 4;
    return float4(p[0], p[1], p[2], p[3]);
}
inline float4 nodeone_skb_l(DctlTex t, int gx, int gy, int nlx) {
    const device float* p = t.skb + nodeone_skb_capf(t.w, t.h) + nodeone_skb_capm(t.w, t.h) + (gy * nlx + gx) * 4;
    return float4(p[0], p[1], p[2], p[3]);
}
inline void nodeone_skb_put(DctlTex t, int off, float4 v) {
    device float* p = t.skb + off;
    p[0] = v.x; p[1] = v.y; p[2] = v.z; p[3] = v.w;
}

// NODE DRT V2.0.1 - releve de la dominante (cle peau) : un petit tampon lie a
// la place de ost pour les pre-calculs de peau (3 et 4 l'ecrivent, 0 et 2 le
// lisent), une entree float4 par index.
inline void nodeone_surv_put(DctlTex t, int i, float3 v) {
    device float* p = t.ost + i * 4;
    p[0] = v.x; p[1] = v.y; p[2] = v.z; p[3] = 0.0f;
}
inline float3 nodeone_surv_get(DctlTex t, int i) {
    const device float* p = t.ost + i * 4;
    return float3(p[0], p[1], p[2]);
}

// NODE DRT v3 - DRT Off en etages : chaque passe est un noyau a part, et ce
// qu'une passe laisse a la suivante (la cible, la scene corrigee) passe par ce
// tampon, une tranche W x H x 4 par emplacement. Valeurs float exactes : le
// resultat est celui de la boucle en un seul noyau.
inline float3 nodeone_off_get(DctlTex t, int x, int y, int slot) {
    const int row = t.flipY ? (t.h - 1 - y) : y;
    const device float* p = t.ost + slot * t.w * t.h * 4 + (row * t.w + x) * 4;
    return float3(p[0], p[1], p[2]);
}
inline void nodeone_off_put(DctlTex t, int x, int y, int slot, float3 v) {
    const int row = t.flipY ? (t.h - 1 - y) : y;
    device float* p = t.ost + slot * t.w * t.h * 4 + (row * t.w + x) * 4;
    p[0] = v.x; p[1] = v.y; p[2] = v.z;
}

// FILM PRINT TABLES (Node DRT 1.3): negative -> print computed by spektrafilm,
// one N^3 table per look, DaVinci Intermediate in, display-linear Rec.709 out
// (paper white = 1), stored as logits: trilinear in logit space, then the
// sigmoid - toe and shoulder stay smooth between grid points.
#define NODEONE_FILM 1
inline int nodeone_film_ok(DctlTex t) {
#ifdef NODEONE_FILM_OK
    return NODEONE_FILM_OK;
#else
    return t.filmN > 1 ? 1 : 0;
#endif
}
inline float3 nodeone_film(DctlTex t, int look, float3 di) {
    const int N = t.filmN;
    const device half* T = t.film + (size_t)(look - 1) * (size_t)(N * N * N * 3);
    const float fN = (float)(N - 1);
    const float ur = metal::clamp(di.x, 0.0f, 1.0f) * fN, ug = metal::clamp(di.y, 0.0f, 1.0f) * fN, ub = metal::clamp(di.z, 0.0f, 1.0f) * fN;
    const int r0 = metal::min((int)ur, N - 2), g0 = metal::min((int)ug, N - 2), b0 = metal::min((int)ub, N - 2);
    const float fr = ur - (float)r0, fg = ug - (float)g0, fb = ub - (float)b0;
    float3 acc = float3(0.0f);
    for (int k = 0; k < 8; ++k) {
        const int dr = k >> 2, dg = (k >> 1) & 1, db = k & 1;
        const float w = (dr ? fr : 1.0f - fr) * (dg ? fg : 1.0f - fg) * (db ? fb : 1.0f - fb);
        const device half* q = T + (((r0 + dr) * N + (g0 + dg)) * N + (b0 + db)) * 3;
        acc += w * float3((float)q[0], (float)q[1], (float)q[2]);
    }
    return 1.04f / (1.0f + metal::exp(-acc)) - 0.02f;
}

#line 1 "node_one_params"
enum { i_xyz, i_ap0, i_ap1, i_p3d65, i_rec2020, i_rec709, i_awg3, i_awg4, i_rwg, i_sgamut3, i_sgamut3cine, i_vgamut, i_bmdwg, i_egamut, i_egamut2, i_davinciwg };
enum { ioetf_linear, ioetf_davinci_intermediate, ioetf_filmlight_tlog, ioetf_acescct, ioetf_arri_logc3, ioetf_arri_logc4, ioetf_redlog3g10, ioetf_panasonic_vlog, ioetf_sony_slog3, ioetf_fuji_flog };
enum { drt_on, drt_off };
enum { look0, look1, look2, look3, look4, look5, look6, look7 };
enum { ptn0, ptn1, ptn2, ptn3, ptn4, ptn5, ptn6, ptn7, ptn8 };
enum { wb0, wb1, wb2, wb3, wb4, wb5, wb6, wb7, wb8, wb9, wb10, wb11, wb12, wb13, wb14, wb15, wb16, wb17 };
enum { _cwp0, _cwp1, _cwp2, _cwp3, _cwp4 };
enum { tsprst0, tsprst1, tsprst2, tsprst3, tsprst4, tsprst5, tsprst6, tsprst7, tsprst8, tsprst9 };
enum { cr0, cr1, cr2, cr3, cr4, cr5, cr6, cr7, cr8, cr9 };
enum { rec1886, srgb, displayp3, rec2100pq, rec2100hlg, dolbypq };
struct DctlParams {
    int in_gamut;
    int in_oetf;
    int drt_mode;
    float tn_Lp;
    float tn_gb;
    float pt_hdr;
    int out_clamp;
    int crv_enable;
    float crv_size;
    int fc_overlay;
    int skin_check;
    int legend;
    int look_preset;
    int look_bypass;
    int print_tone_sel;
    int tone_bypass;
    int wb_preset;
    float wb_kelvin;
    float wb_temp;
    float wb_tint;
    int wb_bypass;
    int cw_bypass;
    int _cwp;
    float _cwp_rng;
    float col_weight;
    float col_dens;
    int col_bypass;
    float col_chroma;
    float col_ptw;
    float col_onset;
    int trim_con_bypass;
    int trim_hl_bypass;
    int trim_mid_bypass;
    float trim_con;
    float trim_piv;
    float trim_ovl;
    float trim_blift;
    float trim_wroll;
    float trim_blift_pv;
    float trim_wroll_pv;
    float trim_sh;
    float trim_hp;
    float trim_hd;
    float trim_br;
    float trim_hs;
    float trim_mp;
    float trim_mp_pv;
    float skin_int;
    float trim_skin;
    float skn_sat;
    float skn_lum;
    float skn_con;
    float skn_r;
    float skn_g;
    float skn_b;
    float skn_rbal;
    float skn_even;
    float skn_shine;
    float skn_tmatch;
    float skn_ktemp;
    float skn_ktint;
    float skn_sel;
    float skn_soft;
    float skn_edge;
    float skn_hue;
    float skn_wide;
    float skn_bal;
    float skn_tilt;
    float skn_rec;
    float skn_clo;
    float skn_chi;
    float skn_llo;
    float skn_lhi;
    float skn_mop;
    float skn_zsoft;
    int skin_bypass;
    float skin_piv;
    int skin_zones;
    int skin_col_bypass;
    int skin_light_bypass;
    float skin_hi;
    float skin_mid;
    float skin_sh;
    int tone_curve_bypass;
    int tonescale_preset;
    float ts_intensity;
    int credits;
    int trial_mark;
    int display_encoding_preset;
    float look_intensity;
    float tone_intensity;
};
#ifdef NODEONE_SPEC_in_gamut
#define NODEONE_PV_in_gamut (NODEONE_SPEC_in_gamut)
#else
#define NODEONE_PV_in_gamut (P_.in_gamut)
#endif
#ifdef NODEONE_SPEC_in_oetf
#define NODEONE_PV_in_oetf (NODEONE_SPEC_in_oetf)
#else
#define NODEONE_PV_in_oetf (P_.in_oetf)
#endif
#ifdef NODEONE_SPEC_drt_mode
#define NODEONE_PV_drt_mode (NODEONE_SPEC_drt_mode)
#else
#define NODEONE_PV_drt_mode (P_.drt_mode)
#endif
#ifdef NODEONE_SPEC_tn_Lp
#define NODEONE_PV_tn_Lp (NODEONE_SPEC_tn_Lp)
#else
#define NODEONE_PV_tn_Lp (P_.tn_Lp)
#endif
#ifdef NODEONE_SPEC_tn_gb
#define NODEONE_PV_tn_gb (NODEONE_SPEC_tn_gb)
#else
#define NODEONE_PV_tn_gb (P_.tn_gb)
#endif
#ifdef NODEONE_SPEC_pt_hdr
#define NODEONE_PV_pt_hdr (NODEONE_SPEC_pt_hdr)
#else
#define NODEONE_PV_pt_hdr (P_.pt_hdr)
#endif
#ifdef NODEONE_SPEC_out_clamp
#define NODEONE_PV_out_clamp (NODEONE_SPEC_out_clamp)
#else
#define NODEONE_PV_out_clamp (P_.out_clamp)
#endif
#ifdef NODEONE_SPEC_crv_enable
#define NODEONE_PV_crv_enable (NODEONE_SPEC_crv_enable)
#else
#define NODEONE_PV_crv_enable (P_.crv_enable)
#endif
#ifdef NODEONE_SPEC_crv_size
#define NODEONE_PV_crv_size (NODEONE_SPEC_crv_size)
#else
#define NODEONE_PV_crv_size (P_.crv_size)
#endif
#ifdef NODEONE_SPEC_fc_overlay
#define NODEONE_PV_fc_overlay (NODEONE_SPEC_fc_overlay)
#else
#define NODEONE_PV_fc_overlay (P_.fc_overlay)
#endif
#ifdef NODEONE_SPEC_skin_check
#define NODEONE_PV_skin_check (NODEONE_SPEC_skin_check)
#else
#define NODEONE_PV_skin_check (P_.skin_check)
#endif
#ifdef NODEONE_SPEC_legend
#define NODEONE_PV_legend (NODEONE_SPEC_legend)
#else
#define NODEONE_PV_legend (P_.legend)
#endif
#ifdef NODEONE_SPEC_look_preset
#define NODEONE_PV_look_preset (NODEONE_SPEC_look_preset)
#else
#define NODEONE_PV_look_preset (P_.look_preset)
#endif
#ifdef NODEONE_SPEC_look_bypass
#define NODEONE_PV_look_bypass (NODEONE_SPEC_look_bypass)
#else
#define NODEONE_PV_look_bypass (P_.look_bypass)
#endif
#ifdef NODEONE_SPEC_print_tone_sel
#define NODEONE_PV_print_tone_sel (NODEONE_SPEC_print_tone_sel)
#else
#define NODEONE_PV_print_tone_sel (P_.print_tone_sel)
#endif
#ifdef NODEONE_SPEC_tone_bypass
#define NODEONE_PV_tone_bypass (NODEONE_SPEC_tone_bypass)
#else
#define NODEONE_PV_tone_bypass (P_.tone_bypass)
#endif
#ifdef NODEONE_SPEC_wb_preset
#define NODEONE_PV_wb_preset (NODEONE_SPEC_wb_preset)
#else
#define NODEONE_PV_wb_preset (P_.wb_preset)
#endif
#ifdef NODEONE_SPEC_wb_kelvin
#define NODEONE_PV_wb_kelvin (NODEONE_SPEC_wb_kelvin)
#else
#define NODEONE_PV_wb_kelvin (P_.wb_kelvin)
#endif
#ifdef NODEONE_SPEC_wb_temp
#define NODEONE_PV_wb_temp (NODEONE_SPEC_wb_temp)
#else
#define NODEONE_PV_wb_temp (P_.wb_temp)
#endif
#ifdef NODEONE_SPEC_wb_tint
#define NODEONE_PV_wb_tint (NODEONE_SPEC_wb_tint)
#else
#define NODEONE_PV_wb_tint (P_.wb_tint)
#endif
#ifdef NODEONE_SPEC_wb_bypass
#define NODEONE_PV_wb_bypass (NODEONE_SPEC_wb_bypass)
#else
#define NODEONE_PV_wb_bypass (P_.wb_bypass)
#endif
#ifdef NODEONE_SPEC_cw_bypass
#define NODEONE_PV_cw_bypass (NODEONE_SPEC_cw_bypass)
#else
#define NODEONE_PV_cw_bypass (P_.cw_bypass)
#endif
#ifdef NODEONE_SPEC__cwp
#define NODEONE_PV__cwp (NODEONE_SPEC__cwp)
#else
#define NODEONE_PV__cwp (P_._cwp)
#endif
#ifdef NODEONE_SPEC__cwp_rng
#define NODEONE_PV__cwp_rng (NODEONE_SPEC__cwp_rng)
#else
#define NODEONE_PV__cwp_rng (P_._cwp_rng)
#endif
#ifdef NODEONE_SPEC_col_weight
#define NODEONE_PV_col_weight (NODEONE_SPEC_col_weight)
#else
#define NODEONE_PV_col_weight (P_.col_weight)
#endif
#ifdef NODEONE_SPEC_col_dens
#define NODEONE_PV_col_dens (NODEONE_SPEC_col_dens)
#else
#define NODEONE_PV_col_dens (P_.col_dens)
#endif
#ifdef NODEONE_SPEC_col_bypass
#define NODEONE_PV_col_bypass (NODEONE_SPEC_col_bypass)
#else
#define NODEONE_PV_col_bypass (P_.col_bypass)
#endif
#ifdef NODEONE_SPEC_col_chroma
#define NODEONE_PV_col_chroma (NODEONE_SPEC_col_chroma)
#else
#define NODEONE_PV_col_chroma (P_.col_chroma)
#endif
#ifdef NODEONE_SPEC_col_ptw
#define NODEONE_PV_col_ptw (NODEONE_SPEC_col_ptw)
#else
#define NODEONE_PV_col_ptw (P_.col_ptw)
#endif
#ifdef NODEONE_SPEC_col_onset
#define NODEONE_PV_col_onset (NODEONE_SPEC_col_onset)
#else
#define NODEONE_PV_col_onset (P_.col_onset)
#endif
#ifdef NODEONE_SPEC_trim_con_bypass
#define NODEONE_PV_trim_con_bypass (NODEONE_SPEC_trim_con_bypass)
#else
#define NODEONE_PV_trim_con_bypass (P_.trim_con_bypass)
#endif
#ifdef NODEONE_SPEC_trim_hl_bypass
#define NODEONE_PV_trim_hl_bypass (NODEONE_SPEC_trim_hl_bypass)
#else
#define NODEONE_PV_trim_hl_bypass (P_.trim_hl_bypass)
#endif
#ifdef NODEONE_SPEC_trim_mid_bypass
#define NODEONE_PV_trim_mid_bypass (NODEONE_SPEC_trim_mid_bypass)
#else
#define NODEONE_PV_trim_mid_bypass (P_.trim_mid_bypass)
#endif
#ifdef NODEONE_SPEC_trim_con
#define NODEONE_PV_trim_con (NODEONE_SPEC_trim_con)
#else
#define NODEONE_PV_trim_con (P_.trim_con)
#endif
#ifdef NODEONE_SPEC_trim_piv
#define NODEONE_PV_trim_piv (NODEONE_SPEC_trim_piv)
#else
#define NODEONE_PV_trim_piv (P_.trim_piv)
#endif
#ifdef NODEONE_SPEC_trim_ovl
#define NODEONE_PV_trim_ovl (NODEONE_SPEC_trim_ovl)
#else
#define NODEONE_PV_trim_ovl (P_.trim_ovl)
#endif
#ifdef NODEONE_SPEC_trim_blift
#define NODEONE_PV_trim_blift (NODEONE_SPEC_trim_blift)
#else
#define NODEONE_PV_trim_blift (P_.trim_blift)
#endif
#ifdef NODEONE_SPEC_trim_wroll
#define NODEONE_PV_trim_wroll (NODEONE_SPEC_trim_wroll)
#else
#define NODEONE_PV_trim_wroll (P_.trim_wroll)
#endif
#ifdef NODEONE_SPEC_trim_blift_pv
#define NODEONE_PV_trim_blift_pv (NODEONE_SPEC_trim_blift_pv)
#else
#define NODEONE_PV_trim_blift_pv (P_.trim_blift_pv)
#endif
#ifdef NODEONE_SPEC_trim_wroll_pv
#define NODEONE_PV_trim_wroll_pv (NODEONE_SPEC_trim_wroll_pv)
#else
#define NODEONE_PV_trim_wroll_pv (P_.trim_wroll_pv)
#endif
#ifdef NODEONE_SPEC_trim_sh
#define NODEONE_PV_trim_sh (NODEONE_SPEC_trim_sh)
#else
#define NODEONE_PV_trim_sh (P_.trim_sh)
#endif
#ifdef NODEONE_SPEC_trim_hp
#define NODEONE_PV_trim_hp (NODEONE_SPEC_trim_hp)
#else
#define NODEONE_PV_trim_hp (P_.trim_hp)
#endif
#ifdef NODEONE_SPEC_trim_hd
#define NODEONE_PV_trim_hd (NODEONE_SPEC_trim_hd)
#else
#define NODEONE_PV_trim_hd (P_.trim_hd)
#endif
#ifdef NODEONE_SPEC_trim_br
#define NODEONE_PV_trim_br (NODEONE_SPEC_trim_br)
#else
#define NODEONE_PV_trim_br (P_.trim_br)
#endif
#ifdef NODEONE_SPEC_trim_hs
#define NODEONE_PV_trim_hs (NODEONE_SPEC_trim_hs)
#else
#define NODEONE_PV_trim_hs (P_.trim_hs)
#endif
#ifdef NODEONE_SPEC_trim_mp
#define NODEONE_PV_trim_mp (NODEONE_SPEC_trim_mp)
#else
#define NODEONE_PV_trim_mp (P_.trim_mp)
#endif
#ifdef NODEONE_SPEC_trim_mp_pv
#define NODEONE_PV_trim_mp_pv (NODEONE_SPEC_trim_mp_pv)
#else
#define NODEONE_PV_trim_mp_pv (P_.trim_mp_pv)
#endif
#ifdef NODEONE_SPEC_skin_int
#define NODEONE_PV_skin_int (NODEONE_SPEC_skin_int)
#else
#define NODEONE_PV_skin_int (P_.skin_int)
#endif
#ifdef NODEONE_SPEC_trim_skin
#define NODEONE_PV_trim_skin (NODEONE_SPEC_trim_skin)
#else
#define NODEONE_PV_trim_skin (P_.trim_skin)
#endif
#ifdef NODEONE_SPEC_skn_sat
#define NODEONE_PV_skn_sat (NODEONE_SPEC_skn_sat)
#else
#define NODEONE_PV_skn_sat (P_.skn_sat)
#endif
#ifdef NODEONE_SPEC_skn_lum
#define NODEONE_PV_skn_lum (NODEONE_SPEC_skn_lum)
#else
#define NODEONE_PV_skn_lum (P_.skn_lum)
#endif
#ifdef NODEONE_SPEC_skn_con
#define NODEONE_PV_skn_con (NODEONE_SPEC_skn_con)
#else
#define NODEONE_PV_skn_con (P_.skn_con)
#endif
#ifdef NODEONE_SPEC_skn_r
#define NODEONE_PV_skn_r (NODEONE_SPEC_skn_r)
#else
#define NODEONE_PV_skn_r (P_.skn_r)
#endif
#ifdef NODEONE_SPEC_skn_g
#define NODEONE_PV_skn_g (NODEONE_SPEC_skn_g)
#else
#define NODEONE_PV_skn_g (P_.skn_g)
#endif
#ifdef NODEONE_SPEC_skn_b
#define NODEONE_PV_skn_b (NODEONE_SPEC_skn_b)
#else
#define NODEONE_PV_skn_b (P_.skn_b)
#endif
#ifdef NODEONE_SPEC_skn_rbal
#define NODEONE_PV_skn_rbal (NODEONE_SPEC_skn_rbal)
#else
#define NODEONE_PV_skn_rbal (P_.skn_rbal)
#endif
#ifdef NODEONE_SPEC_skn_even
#define NODEONE_PV_skn_even (NODEONE_SPEC_skn_even)
#else
#define NODEONE_PV_skn_even (P_.skn_even)
#endif
#ifdef NODEONE_SPEC_skn_shine
#define NODEONE_PV_skn_shine (NODEONE_SPEC_skn_shine)
#else
#define NODEONE_PV_skn_shine (P_.skn_shine)
#endif
#ifdef NODEONE_SPEC_skn_tmatch
#define NODEONE_PV_skn_tmatch (NODEONE_SPEC_skn_tmatch)
#else
#define NODEONE_PV_skn_tmatch (P_.skn_tmatch)
#endif
#ifdef NODEONE_SPEC_skn_ktemp
#define NODEONE_PV_skn_ktemp (NODEONE_SPEC_skn_ktemp)
#else
#define NODEONE_PV_skn_ktemp (P_.skn_ktemp)
#endif
#ifdef NODEONE_SPEC_skn_ktint
#define NODEONE_PV_skn_ktint (NODEONE_SPEC_skn_ktint)
#else
#define NODEONE_PV_skn_ktint (P_.skn_ktint)
#endif
#ifdef NODEONE_SPEC_skn_sel
#define NODEONE_PV_skn_sel (NODEONE_SPEC_skn_sel)
#else
#define NODEONE_PV_skn_sel (P_.skn_sel)
#endif
#ifdef NODEONE_SPEC_skn_soft
#define NODEONE_PV_skn_soft (NODEONE_SPEC_skn_soft)
#else
#define NODEONE_PV_skn_soft (P_.skn_soft)
#endif
#ifdef NODEONE_SPEC_skn_edge
#define NODEONE_PV_skn_edge (NODEONE_SPEC_skn_edge)
#else
#define NODEONE_PV_skn_edge (P_.skn_edge)
#endif
#ifdef NODEONE_SPEC_skn_hue
#define NODEONE_PV_skn_hue (NODEONE_SPEC_skn_hue)
#else
#define NODEONE_PV_skn_hue (P_.skn_hue)
#endif
#ifdef NODEONE_SPEC_skn_wide
#define NODEONE_PV_skn_wide (NODEONE_SPEC_skn_wide)
#else
#define NODEONE_PV_skn_wide (P_.skn_wide)
#endif
#ifdef NODEONE_SPEC_skn_bal
#define NODEONE_PV_skn_bal (NODEONE_SPEC_skn_bal)
#else
#define NODEONE_PV_skn_bal (P_.skn_bal)
#endif
#ifdef NODEONE_SPEC_skn_tilt
#define NODEONE_PV_skn_tilt (NODEONE_SPEC_skn_tilt)
#else
#define NODEONE_PV_skn_tilt (P_.skn_tilt)
#endif
#ifdef NODEONE_SPEC_skn_rec
#define NODEONE_PV_skn_rec (NODEONE_SPEC_skn_rec)
#else
#define NODEONE_PV_skn_rec (P_.skn_rec)
#endif
#ifdef NODEONE_SPEC_skn_clo
#define NODEONE_PV_skn_clo (NODEONE_SPEC_skn_clo)
#else
#define NODEONE_PV_skn_clo (P_.skn_clo)
#endif
#ifdef NODEONE_SPEC_skn_chi
#define NODEONE_PV_skn_chi (NODEONE_SPEC_skn_chi)
#else
#define NODEONE_PV_skn_chi (P_.skn_chi)
#endif
#ifdef NODEONE_SPEC_skn_llo
#define NODEONE_PV_skn_llo (NODEONE_SPEC_skn_llo)
#else
#define NODEONE_PV_skn_llo (P_.skn_llo)
#endif
#ifdef NODEONE_SPEC_skn_lhi
#define NODEONE_PV_skn_lhi (NODEONE_SPEC_skn_lhi)
#else
#define NODEONE_PV_skn_lhi (P_.skn_lhi)
#endif
#ifdef NODEONE_SPEC_skn_mop
#define NODEONE_PV_skn_mop (NODEONE_SPEC_skn_mop)
#else
#define NODEONE_PV_skn_mop (P_.skn_mop)
#endif
#ifdef NODEONE_SPEC_skn_zsoft
#define NODEONE_PV_skn_zsoft (NODEONE_SPEC_skn_zsoft)
#else
#define NODEONE_PV_skn_zsoft (P_.skn_zsoft)
#endif
#ifdef NODEONE_SPEC_skin_bypass
#define NODEONE_PV_skin_bypass (NODEONE_SPEC_skin_bypass)
#else
#define NODEONE_PV_skin_bypass (P_.skin_bypass)
#endif
#ifdef NODEONE_SPEC_skin_piv
#define NODEONE_PV_skin_piv (NODEONE_SPEC_skin_piv)
#else
#define NODEONE_PV_skin_piv (P_.skin_piv)
#endif
#ifdef NODEONE_SPEC_skin_zones
#define NODEONE_PV_skin_zones (NODEONE_SPEC_skin_zones)
#else
#define NODEONE_PV_skin_zones (P_.skin_zones)
#endif
#ifdef NODEONE_SPEC_skin_col_bypass
#define NODEONE_PV_skin_col_bypass (NODEONE_SPEC_skin_col_bypass)
#else
#define NODEONE_PV_skin_col_bypass (P_.skin_col_bypass)
#endif
#ifdef NODEONE_SPEC_skin_light_bypass
#define NODEONE_PV_skin_light_bypass (NODEONE_SPEC_skin_light_bypass)
#else
#define NODEONE_PV_skin_light_bypass (P_.skin_light_bypass)
#endif
#ifdef NODEONE_SPEC_skin_hi
#define NODEONE_PV_skin_hi (NODEONE_SPEC_skin_hi)
#else
#define NODEONE_PV_skin_hi (P_.skin_hi)
#endif
#ifdef NODEONE_SPEC_skin_mid
#define NODEONE_PV_skin_mid (NODEONE_SPEC_skin_mid)
#else
#define NODEONE_PV_skin_mid (P_.skin_mid)
#endif
#ifdef NODEONE_SPEC_skin_sh
#define NODEONE_PV_skin_sh (NODEONE_SPEC_skin_sh)
#else
#define NODEONE_PV_skin_sh (P_.skin_sh)
#endif
#ifdef NODEONE_SPEC_tone_curve_bypass
#define NODEONE_PV_tone_curve_bypass (NODEONE_SPEC_tone_curve_bypass)
#else
#define NODEONE_PV_tone_curve_bypass (P_.tone_curve_bypass)
#endif
#ifdef NODEONE_SPEC_tonescale_preset
#define NODEONE_PV_tonescale_preset (NODEONE_SPEC_tonescale_preset)
#else
#define NODEONE_PV_tonescale_preset (P_.tonescale_preset)
#endif
#ifdef NODEONE_SPEC_ts_intensity
#define NODEONE_PV_ts_intensity (NODEONE_SPEC_ts_intensity)
#else
#define NODEONE_PV_ts_intensity (P_.ts_intensity)
#endif
#ifdef NODEONE_SPEC_credits
#define NODEONE_PV_credits (NODEONE_SPEC_credits)
#else
#define NODEONE_PV_credits (P_.credits)
#endif
#ifdef NODEONE_SPEC_trial_mark
#define NODEONE_PV_trial_mark (NODEONE_SPEC_trial_mark)
#else
#define NODEONE_PV_trial_mark (P_.trial_mark)
#endif
#ifdef NODEONE_SPEC_display_encoding_preset
#define NODEONE_PV_display_encoding_preset (NODEONE_SPEC_display_encoding_preset)
#else
#define NODEONE_PV_display_encoding_preset (P_.display_encoding_preset)
#endif
#ifdef NODEONE_SPEC_look_intensity
#define NODEONE_PV_look_intensity (NODEONE_SPEC_look_intensity)
#else
#define NODEONE_PV_look_intensity (P_.look_intensity)
#endif
#ifdef NODEONE_SPEC_tone_intensity
#define NODEONE_PV_tone_intensity (NODEONE_SPEC_tone_intensity)
#else
#define NODEONE_PV_tone_intensity (P_.tone_intensity)
#endif
#line 1 "NODE_DRT.dctl"



















































































































































































































































































































































































































#if ((__RESOLVE_VER_MAJOR__ > 19)) || ((__RESOLVE_VER_MAJOR__ == 19) && (__RESOLVE_VER_MINOR__ >= 1))

























#endif




#define matrix_ap0_to_xyz make_float3x3(make_float3(0.93863094875f, -0.00574192055f, 0.017566898852f), make_float3(0.338093594922f, 0.727213902811f, -0.065307497733f), make_float3(0.000723121511f, 0.000818441849f, 1.0875161874f))
#define matrix_ap1_to_xyz make_float3x3(make_float3(0.652418717672f, 0.127179925538f, 0.170857283842f), make_float3(0.268064059194f, 0.672464478993f, 0.059471461813f), make_float3(-0.00546992851f, 0.005182799977f, 1.08934487929f))
#define matrix_rec709_to_xyz make_float3x3(make_float3(0.412390917540f, 0.357584357262f, 0.180480793118f), make_float3(0.212639078498f, 0.715168714523f, 0.072192311287f), make_float3(0.019330825657f, 0.119194783270f, 0.950532138348f))
#define matrix_p3d65_to_xyz make_float3x3(make_float3(0.486571133137f, 0.265667706728f, 0.198217317462f), make_float3(0.228974640369f, 0.691738605499f, 0.079286918044f), make_float3(0.0f, 0.045113388449, 1.043944478035f))
#define matrix_xyz_to_p3d65 make_float3x3(make_float3(2.49349691194f, -0.931383617919f, -0.402710784451f), make_float3(-0.829488969562f, 1.76266406032f, 0.023624685842f), make_float3(0.035845830244f, -0.076172389268f, 0.956884524008f))
#define matrix_rec2020_to_xyz make_float3x3(make_float3(0.636958122253f, 0.144616916776f, 0.168880969286f), make_float3(0.262700229883f, 0.677998125553f, 0.059301715344f), make_float3(0.0f, 0.028072696179, 1.060985088348f))
#define matrix_arriwg3_to_xyz make_float3x3(make_float3(0.638007619284f, 0.214703856337f, 0.097744451431f), make_float3(0.291953779f, 0.823841041511f, -0.11579482051f), make_float3(0.002798279032f, -0.067034235689f, 1.15329370742f))
#define matrix_arriwg4_to_xyz make_float3x3(make_float3(0.704858320407f, 0.12976029517f, 0.115837311474f), make_float3(0.254524176404f, 0.781477732712f, -0.036001909116f), make_float3(0.0f, 0.0f, 1.08905775076f))
#define matrix_redwg_to_xyz make_float3x3(make_float3(0.735275208950f, 0.068609409034f, 0.146571278572f), make_float3(0.286694079638f, 0.842979073524f, -0.129673242569f), make_float3(-0.079680845141f, -0.347343206406, 1.516081929207f))
#define matrix_sonysgamut3_to_xyz make_float3x3(make_float3(0.706482713192f, 0.128801049791f, 0.115172164069f), make_float3(0.270979670813f, 0.786606411221f, -0.057586082034f), make_float3(-0.009677845386f, 0.004600037493f, 1.09413555865f))
#define matrix_sonysgamut3cine_to_xyz make_float3x3(make_float3(0.599083920758f, 0.248925516115f, 0.102446490178f), make_float3(0.215075820116f, 0.885068501744f, -0.100144321859f), make_float3(-0.032065849545f, -0.027658390679f, 1.14878199098f))
#define matrix_vgamut_to_xyz make_float3x3(make_float3(0.679644469878f, 0.15221141244f, 0.118600044733), make_float3(0.26068555009f, 0.77489446333f, -0.03558001342), make_float3(-0.009310198218f, -0.004612467044f, 1.10298041602))
#define matrix_bmdwg_to_xyz make_float3x3(make_float3(0.606538414955f, 0.220412746072f, 0.123504832387f), make_float3(0.267992943525f, 0.832748472691f, -0.100741356611f), make_float3(-0.029442556202f, -0.086612440646, 1.205112814903f))
#define matrix_egamut_to_xyz make_float3x3(make_float3(0.705396831036f, 0.164041340351f, 0.081017754972f), make_float3(0.280130714178f, 0.820206701756f, -0.100337378681f), make_float3(-0.103781513870f, -0.072907261550, 1.265746593475f))
#define matrix_egamut2_to_xyz make_float3x3(make_float3(0.736477700184f, 0.130739651087f, 0.083238575781f), make_float3(0.275069984406f, 0.828017790216f, -0.103087774621f), make_float3(-0.124225154248f, -0.087159767391f, 1.3004426724f))
#define matrix_davinciwg_to_xyz make_float3x3(make_float3(0.700622320175f, 0.148774802685f, 0.101058728993f), make_float3(0.274118483067f, 0.873631775379f, -0.147750422359f), make_float3(-0.098962903023f, -0.137895315886, 1.325916051865f))


#define matrix_p3_to_p3_d50 make_float3x3(make_float3(0.9287127388f, 0.06578032793f, 0.005506708345f), make_float3(-0.002887159176f, 0.8640709228f, 4.3593718e-05f), make_float3(-0.001009551548f, -0.01073503317f, 0.6672692039f))
#define matrix_p3_to_p3_d55 make_float3x3(make_float3(0.9559790976f, 0.0403850003f, 0.003639287409f), make_float3(-0.001771929896f, 0.9163058305f, 3.3300759e-05f), make_float3(-0.000674760809f, -0.0072466358f, 0.7831189153f))
#define matrix_p3_to_p3_d60 make_float3x3(make_float3(0.979832881f, 0.01836378979f, 0.001803284786f), make_float3(-0.000805359793f, 0.9618000331f, 1.8876121e-05f), make_float3(-0.000338382322f, -0.003671835795f, 0.894139105f))
#define matrix_p3_to_rec709_d50 make_float3x3(make_float3(1.103807322f, -0.1103425121f, 0.006531676079f), make_float3(-0.04079386701f, 0.8704694227f, -0.000180522628f), make_float3(-0.01854055914f, -0.07857582481f, 0.7105498861f))
#define matrix_p3_to_rec709_d55 make_float3x3(make_float3(1.149327514f, -0.1536910745f, 0.004366526746f), make_float3(-0.0412590771f, 0.9351717477f, -0.000116126221f), make_float3(-0.01900949528f, -0.07928282823f, 0.8437884317f))
#define matrix_p3_to_rec709_d60 make_float3x3(make_float3(1.189986856f, -0.192168414f, 0.002185496045f), make_float3(-0.04168263635f, 0.9927757018f, -5.5660878e-05f), make_float3(-0.01937995127f, -0.07933006919f, 0.9734397041f))
#define matrix_p3_to_rec709_d65 make_float3x3(make_float3(1.224940181f, -0.2249402404f, 0.0f), make_float3(-0.04205697775f, 1.042057037f, -1.4901e-08f), make_float3(-0.01963755488f, -0.07863604277f, 1.098273635f))
#define matrix_p3_to_rec2020 make_float3x3(make_float3(0.7538330344f, 0.1985973691f, 0.04756959659f), make_float3(0.04574384897f, 0.9417772198f, 0.01247893122f), make_float3(-0.001210340355f, 0.0176017173f, 0.9836086231f))




__CONSTANT__ float SQRT3 = 1.73205080756887729353f;
__CONSTANT__ float PI =  3.14159265358979323846;

typedef struct {
  float3 x, y, z;
} dctl_float3x3;


__DEVICE__ dctl_float3x3 make_float3x3(float3 a, float3 b, float3 c) {
  dctl_float3x3 d;
  d.x = a, d.y = b, d.z = c;
  return d;
}


__DEVICE__ dctl_float3x3 identity() {
  return make_float3x3(make_float3(1.0f, 0.0f, 0.0f), make_float3(0.0f, 1.0f, 0.0f), make_float3(0.0f, 0.0f, 1.0f));
}


__DEVICE__ float3 vdot(dctl_float3x3 m, float3 v) {
  return make_float3(m.x.x*v.x + m.x.y*v.y + m.x.z*v.z, m.y.x*v.x + m.y.y*v.y + m.y.z*v.z, m.z.x*v.x + m.z.y*v.y + m.z.z*v.z);
}


__DEVICE__ float sdivf(float a, float b) {
  if (b == 0.0f) return 0.0f;
  else return a/b;
}


__DEVICE__ float3 sdivf3f(float3 a, float b) {
  return make_float3(sdivf(a.x, b), sdivf(a.y, b), sdivf(a.z, b));
}


__DEVICE__ float3 sdivf3f3(float3 a, float3 b) {
  return make_float3(sdivf(a.x, b.x), sdivf(a.y, b.y), sdivf(a.z, b.z));
}


__DEVICE__ float spowf(float a, float b) {
  if (a <= 0.0f) return a;
  else return _powf(a, b);
}


__DEVICE__ float3 spowf3(float3 a, float b) {
  return make_float3(spowf(a.x, b), spowf(a.y, b), spowf(a.z, b));
}


__DEVICE__ float hypotf3(float3 a) { return _sqrtf(a.x*a.x + a.y*a.y + a.z*a.z); }


__DEVICE__ float fmaxf3(float3 a) { return _fmaxf(a.x, _fmaxf(a.y, a.z)); }


__DEVICE__ float fminf3(float3 a) { return _fminf(a.x, _fminf(a.y, a.z)); }


__DEVICE__ float3 clampmaxf3(float3 a, float mx) { return make_float3(_fminf(a.x, mx), _fminf(a.y, mx), _fminf(a.z, mx)); }


__DEVICE__ float3 clampminf3(float3 a, float mn) { return make_float3(_fmaxf(a.x, mn), _fmaxf(a.y, mn), _fmaxf(a.z, mn)); }


__DEVICE__ float clampf(float a, float mn, float mx) { return _fminf(_fmaxf(a, mn), mx); }
__DEVICE__ float3 clampf3(float3 a, float mn, float mx) { return make_float3(clampf(a.x, mn, mx), clampf(a.y, mn, mx), clampf(a.z, mn, mx)); }




__DEVICE__ float oetf_davinci_intermediate(float x) {
    return x <= 0.02740668f ? x/10.44426855f : _exp2f(x/0.07329248f - 7.0f) - 0.0075f;
}
__DEVICE__ float oetf_filmlight_tlog(float x) {
  return x < 0.075f ? (x-0.075f)/16.184376489665897f : _expf((x - 0.5520126568606655f)/0.09232902596577353f) - 0.0057048244042473785f;
}
__DEVICE__ float oetf_acescct(float x) {
  return x <= 0.155251141552511f ? (x - 0.0729055341958355f)/10.5402377416545f : _exp2f(x*17.52f - 9.72f);
}
__DEVICE__ float oetf_arri_logc3(float x) {
  return x < 5.367655f*0.010591f + 0.092809f ? (x - 0.092809f)/5.367655f : (_exp10f((x - 0.385537f)/0.247190f) - 0.052272f)/5.555556f;
}
__DEVICE__ float oetf_arri_logc4(float x) {
  return x < -0.7774983977293537f ? x*0.3033266726886969f - 0.7774983977293537f : (_exp2f(14.0f*(x - 0.09286412512218964f)/0.9071358748778103f + 6.0f) - 64.0f)/2231.8263090676883f;
}
__DEVICE__ float oetf_red_log3g10(float x) {
  return x < 0.0f ? (x/15.1927f) - 0.01f : (_exp10f(x/0.224282f) - 1.0f)/155.975327f - 0.01f;
}
__DEVICE__ float oetf_panasonic_vlog(float x) {
  return x < 0.181f ? (x - 0.125f)/5.6f : _exp10f((x - 0.598206f)/0.241514f) - 0.00873f;
}
__DEVICE__ float oetf_sony_slog3(float x) {
  return x < 171.2102946929f/1023.0f ? (x*1023.0f - 95.0f)*0.01125f/(171.2102946929f - 95.0f) : (_exp10f(((x*1023.0f - 420.0f)/261.5f))*(0.18f + 0.01f) - 0.01f);
}
__DEVICE__ float oetf_fujifilm_flog2(float x) {
  return x < 0.100686685370811f ? (x - 0.092864f)/8.799461f : (_exp10f(((x - 0.384316f)/0.245281f))/5.555556f - 0.064829f/5.555556f);
}

__DEVICE__ float3 linearize(float3 rgb, int tf) {
  if (tf==0) { 
    return rgb;
  } else if (tf==1) { 
    rgb.x = oetf_davinci_intermediate(rgb.x);
    rgb.y = oetf_davinci_intermediate(rgb.y);
    rgb.z = oetf_davinci_intermediate(rgb.z);
  } else if (tf==2) { 
    rgb.x = oetf_filmlight_tlog(rgb.x);
    rgb.y = oetf_filmlight_tlog(rgb.y);
    rgb.z = oetf_filmlight_tlog(rgb.z);
  } else if (tf==3) { 
    rgb.x = oetf_acescct(rgb.x);
    rgb.y = oetf_acescct(rgb.y);
    rgb.z = oetf_acescct(rgb.z);
  } else if (tf==4) { 
    rgb.x = oetf_arri_logc3(rgb.x);
    rgb.y = oetf_arri_logc3(rgb.y);
    rgb.z = oetf_arri_logc3(rgb.z);
  } else if (tf==5) { 
    rgb.x = oetf_arri_logc4(rgb.x);
    rgb.y = oetf_arri_logc4(rgb.y);
    rgb.z = oetf_arri_logc4(rgb.z);
  } else if (tf==6) { 
    rgb.x = oetf_red_log3g10(rgb.x);
    rgb.y = oetf_red_log3g10(rgb.y);
    rgb.z = oetf_red_log3g10(rgb.z);
  } else if (tf==7) { 
    rgb.x = oetf_panasonic_vlog(rgb.x);
    rgb.y = oetf_panasonic_vlog(rgb.y);
    rgb.z = oetf_panasonic_vlog(rgb.z);
  } else if (tf==8) { 
    rgb.x = oetf_sony_slog3(rgb.x);
    rgb.y = oetf_sony_slog3(rgb.y);
    rgb.z = oetf_sony_slog3(rgb.z);
  } else if (tf==9) { 
    rgb.x = oetf_fujifilm_flog2(rgb.x);
    rgb.y = oetf_fujifilm_flog2(rgb.y);
    rgb.z = oetf_fujifilm_flog2(rgb.z);
  }  return rgb;
}





__DEVICE__ float3 eotf_hlg(float3 rgb, int inverse) {
  




  if (inverse == 1) {
    
    
    
    
    
    
    float Yd = 0.2627f*rgb.x + 0.6780f*rgb.y + 0.0593f*rgb.z;
    rgb = rgb*spowf(Yd, (1.0f - 1.2f)/1.2f);
    rgb.x = rgb.x <= 1.0f/12.0f ? _sqrtf(_fmaxf(3.0f*rgb.x, 0.0f)) : 0.17883277f*_logf(12.0f*rgb.x - 0.28466892f) + 0.55991073f;
    rgb.y = rgb.y <= 1.0f/12.0f ? _sqrtf(_fmaxf(3.0f*rgb.y, 0.0f)) : 0.17883277f*_logf(12.0f*rgb.y - 0.28466892f) + 0.55991073f;
    rgb.z = rgb.z <= 1.0f/12.0f ? _sqrtf(_fmaxf(3.0f*rgb.z, 0.0f)) : 0.17883277f*_logf(12.0f*rgb.z - 0.28466892f) + 0.55991073f;
  } else {
    rgb.x = rgb.x <= 0.5f ? rgb.x*rgb.x/3.0f : (_expf((rgb.x - 0.55991073f)/0.17883277f) + 0.28466892f)/12.0f;
    rgb.y = rgb.y <= 0.5f ? rgb.y*rgb.y/3.0f : (_expf((rgb.y - 0.55991073f)/0.17883277f) + 0.28466892f)/12.0f;
    rgb.z = rgb.z <= 0.5f ? rgb.z*rgb.z/3.0f : (_expf((rgb.z - 0.55991073f)/0.17883277f) + 0.28466892f)/12.0f;
    float Ys = 0.2627f*rgb.x + 0.6780f*rgb.y + 0.0593f*rgb.z;
    rgb = rgb*spowf(Ys, 1.2f - 1.0f);
  }
  return rgb;
}


__DEVICE__ float3 eotf_pq(float3 rgb, int inverse) {
  






  const float m1 = 2610.0f/16384.0f;
  const float m2 = 2523.0f/32.0f;
  const float c1 = 107.0f/128.0f;
  const float c2 = 2413.0f/128.0f;
  const float c3 = 2392.0f/128.0f;

  if (inverse == 1) {
    
    
    
    
    
    rgb = clampminf3(rgb, 0.0f);
    rgb = spowf3(rgb, m1);
    rgb = spowf3((c1 + c2*rgb)/(1.0f + c3*rgb), m2);
  } else {
    rgb = spowf3(rgb, 1.0f/m2);
    rgb = spowf3((rgb - c1)/(c2 - c3*rgb), 1.0f/m1);
  }
  return rgb;
}




__DEVICE__ float compress_hyperbolic_power(float x, float s, float p) {
  
  return spowf(x/(x + s), p);
}

__DEVICE__ float compress_toe_quadratic(float x, float toe, int inv) {
  
  if (toe == 0.0f) return x;
  if (inv == 0) {
    return spowf(x, 2.0f)/(x + toe);
  } else {
    return (x + _sqrtf(x*(4.0f*toe + x)))/2.0f;
  }
}

__DEVICE__ float compress_toe_cubic(float x, float m, float w, int inv) {
  
  if (m==1.0f) return x;
  float x2 = x*x;
  if (inv == 0) {
    return x*(x2 + m*w)/(x2 + w);
  } else {
    float p0 = x2 - 3.0f*m*w;
    float p1 = 2.0f*x2 + 27.0f*w - 9.0f*m*w;
    float p2 = _powf(_sqrtf(x2*p1*p1 - 4*p0*p0*p0)/2.0f + x*p1/2.0f, 1.0f/3.0f);
    return p0/(3.0f*p2) + p2/3.0f + x/3.0f;
  }
}

__DEVICE__ float complement_power(float x, float p) {
  return 1.0f - spowf(1.0f - x, 1.0f/p);
}

__DEVICE__ float sigmoid_cubic(float x, float s) {
  
  if (x < 0.0f || x > 1.0f) return 1.0f;
  return 1.0f + s*(1.0f - 3.0f*x*x + 2.0f*x*x*x);
}

__DEVICE__ float contrast_high(float x, float p, float pv, float pv_lx, int inv) {
  
  
  const float x0 = 0.18f*_powf(2.0f, pv);
  if (x < x0 || p == 1.0f) return x;

  const float o = x0 - x0/p;
  const float s0 = _powf(x0, 1.0f - p)/p;
  const float x1 = x0*_powf(2.0f, pv_lx);
  const float k1 = p*s0*_powf(x1, p)/x1;
  const float y1 = s0*_powf(x1, p) + o;
  if (inv==1)
    return x > y1 ? (x - y1)/k1 + x1 : _powf((x - o)/s0, 1.0f/p);
  else
    return x > x1 ? k1*(x - x1) + y1 : s0*_powf(x, p) + o;
}

__DEVICE__ float softplus_constraint(float x, float s, float x0, float y0) {
  
  
  if (x > 10.0f*s + y0 || s < 1e-3f) return x;
  float m = 1.0f;
  if (_fabs(y0) > 1e-6f) m = _expf(y0/s);
  m -= _expf(x0/s);
  return s*_logf(_fmaxf(0.0f, m + _expf(x/s)));
}




__DEVICE__ float smooth_max2(float a, float b, float k) {
  const float h = _fmaxf(k - _fabs(a - b), 0.0f)/k;
  return _fmaxf(a, b) + h*h*k*0.25f;
}
__DEVICE__ float smooth_min2(float a, float b, float k) {
  const float h = _fmaxf(k - _fabs(a - b), 0.0f)/k;
  return _fminf(a, b) - h*h*k*0.25f;
}




__DEVICE__ float smooth_relu(float y, float w) {
  if (y <= 0.0f) return 0.0f;
  if (y >= w) return y;
  return y*y*(2.0f*w - y)/(w*w);
}

__DEVICE__ float softplus(float x, float s) {
  
  
  if (x > 10.0f*s || s < 1e-3f) return x;
  return s*_logf(_fmaxf(0.0f, 1.0f + _expf(x/s)));
}

__DEVICE__ float gauss_window(float x, float w) {
  
  x /= w;
  return _expf(-x*x);
}


__DEVICE__ float hue_offset(float h, float o) {
  
  return _fmod(h - o + PI, 2.0*PI) - PI;
}
















__DEVICE__ float di_encode(float x) {
  return x <= 0.00262409f ? x*10.44426855f
                          : (_log2f(x + 0.0075f) + 7.0f)*0.07329248f;
}

__DEVICE__ float roll_contrast(float x, float f, float pv) {
  const float p2 = 1.0f - pv;
  return x <= pv ? _powf(_fmaxf(x/pv, 1e-10f), f)*pv
                 : 1.0f - _powf(_fmaxf((1.0f - x)/p2, 1e-10f), f)*p2;
}
























__DEVICE__ float con_scene(float x, float f, float pv) {
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  const float dt = 1.486932f;
  const float sg = x < 0.0f ? -1.0f : 1.0f;
  const float d = _fminf(di_encode(_fabs(x))/dt, 1.0f);
  const float p = clampf(pv/dt, 1e-4f, 0.9999f);
  
  
  
  
  
  
  
  
  if (f < 1.0f) {
    const float d0 = _fminf(0.0336f/dt, 0.5f*p);
    if (d < d0) {
      const float v0 = roll_contrast(d0, f, p), s0 = f*v0/d0;
      const float qb = (s0*d0 - v0)/(d0*d0), qa = (2.0f*v0 - s0*d0)/d0;
      return sg*oetf_davinci_intermediate((qa*d + qb*d*d)*dt);
    }
  }
  return sg*oetf_davinci_intermediate(roll_contrast(d, f, p)*dt);
}














__DEVICE__ float bk_guard_w(float n) {
  
  const float t = _clampf((_log2f(_fmaxf(n, 1.0e-9f)) - -8.4739f)/3.0f, 0.0f, 1.0f);
  return t*t*(3.0f - 2.0f*t);
}
__DEVICE__ float3 bk_guard(float3 c, float3 pc, float n_out) {
  
  
  const float n = _fmaxf(_fmaxf(_fmaxf(c.x, c.y), c.z), 1.0e-6f);
  const float w = bk_guard_w(n);
  if (w >= 1.0f) return pc;
  
  
  
  
  const float3 uc = n_out <= n ? make_float3(c.x*(n_out/n), c.y*(n_out/n), c.z*(n_out/n))
                               : make_float3(c.x + (n_out - n), c.y + (n_out - n), c.z + (n_out - n));
  return make_float3(uc.x + (pc.x - uc.x)*w, uc.y + (pc.y - uc.y)*w, uc.z + (pc.z - uc.z)*w);
}












#define OVL_CGAIN 1.8f


__DEVICE__ float f_overlay_self(float b) {
  return b <= 0.5f ? 2.0f*b*b : 1.0f - 2.0f*(1.0f - b)*(1.0f - b);
}










__DEVICE__ float3 ovl_limit_chroma(float3 c, float3 r, float gmax) {
  if (gmax >= 2.999f) return r;
  const float Lc = 0.2126f*c.x + 0.7152f*c.y + 0.0722f*c.z;
  const float Lr = 0.2126f*r.x + 0.7152f*r.y + 0.0722f*r.z;
  const float3 vc = make_float3(c.x - Lc, c.y - Lc, c.z - Lc);
  const float3 vr = make_float3(r.x - Lr, r.y - Lr, r.z - Lr);
  const float mc = _sqrtf(vc.x*vc.x + vc.y*vc.y + vc.z*vc.z);
  const float mr = _sqrtf(vr.x*vr.x + vr.y*vr.y + vr.z*vr.z);
  if (mc < 1.0e-5f || mr < 1.0e-9f) return r;   
  const float g = mr/mc;
  if (g <= 1.0f) return r;
  const float range = gmax - 1.0f;
  const float e = g - 1.0f;
  const float gl = 1.0f + range*e/(range + e);  
  const float k = gl/g;
  return make_float3(Lr + vr.x*k, Lr + vr.y*k, Lr + vr.z*k);
}

__DEVICE__ float3 overlay_scene(float3 rgb, float amt, float gmax) {
  
  
  
  const float sx = rgb.x < 0.0f ? -1.0f : 1.0f;
  const float sy = rgb.y < 0.0f ? -1.0f : 1.0f;
  const float sz = rgb.z < 0.0f ? -1.0f : 1.0f;
  float3 lg = make_float3(di_encode(_fabs(rgb.x)), di_encode(_fabs(rgb.y)), di_encode(_fabs(rgb.z)));
  float3 r  = make_float3(f_overlay_self(lg.x), f_overlay_self(lg.y), f_overlay_self(lg.z));
  r = ovl_limit_chroma(lg, r, gmax);
  lg = make_float3(lg.x + (r.x - lg.x)*amt,
                   lg.y + (r.y - lg.y)*amt,
                   lg.z + (r.z - lg.z)*amt);
  return make_float3(sx*oetf_davinci_intermediate(lg.x),
                     sy*oetf_davinci_intermediate(lg.y),
                     sz*oetf_davinci_intermediate(lg.z));
}














__DEVICE__ dctl_float3x3 mat3_mul(dctl_float3x3 a, dctl_float3x3 b) {
  return make_float3x3(
    make_float3(a.x.x*b.x.x + a.x.y*b.y.x + a.x.z*b.z.x,
                a.x.x*b.x.y + a.x.y*b.y.y + a.x.z*b.z.y,
                a.x.x*b.x.z + a.x.y*b.y.z + a.x.z*b.z.z),
    make_float3(a.y.x*b.x.x + a.y.y*b.y.x + a.y.z*b.z.x,
                a.y.x*b.x.y + a.y.y*b.y.y + a.y.z*b.z.y,
                a.y.x*b.x.z + a.y.y*b.y.z + a.y.z*b.z.z),
    make_float3(a.z.x*b.x.x + a.z.y*b.y.x + a.z.z*b.z.x,
                a.z.x*b.x.y + a.z.y*b.y.y + a.z.z*b.z.y,
                a.z.x*b.x.z + a.z.y*b.y.z + a.z.z*b.z.z));
}

__DEVICE__ dctl_float3x3 mat3_inv(dctl_float3x3 m) {
  const float a = m.x.x, b = m.x.y, c = m.x.z;
  const float d = m.y.x, e = m.y.y, f = m.y.z;
  const float g = m.z.x, h = m.z.y, i = m.z.z;
  const float A =  (e*i - f*h), B = -(d*i - f*g), C =  (d*h - e*g);
  float det = a*A + b*B + c*C;
  det = (_fabs(det) < 1.0e-12f) ? (det < 0.0f ? -1.0e-12f : 1.0e-12f) : det;
  const float id = 1.0f/det;
  return make_float3x3(
    make_float3( A*id, -(b*i - c*h)*id,  (b*f - c*e)*id),
    make_float3( B*id,  (a*i - c*g)*id, -(a*f - c*d)*id),
    make_float3( C*id, -(a*h - b*g)*id,  (a*e - b*d)*id));
}

__DEVICE__ float2 wb_planckian_xy(float T) {
  T = clampf(T, 1667.0f, 25000.0f);
  const float T2 = T*T, T3 = T2*T;
  float xc = (T <= 4000.0f)
    ? -0.2661239e9f/T3 - 0.2343589e6f/T2 + 0.8776956e3f/T + 0.179910f
    : -3.0258469e9f/T3 + 2.1070379e6f/T2 + 0.2226347e3f/T + 0.240390f;
  const float x2 = xc*xc, x3 = x2*xc;
  float yc;
  if (T <= 2222.0f)      yc = -1.1063814f*x3 - 1.34811020f*x2 + 2.18555832f*xc - 0.20219683f;
  else if (T <= 4000.0f) yc = -0.9549476f*x3 - 1.37418593f*x2 + 2.09137015f*xc - 0.16748867f;
  else                   yc =  3.0817580f*x3 - 5.87338670f*x2 + 3.75112997f*xc - 0.37001483f;
  return make_float2(xc, yc);
}

__DEVICE__ float2 wb_daylight_xy(float T) {
  T = clampf(T, 4000.0f, 25000.0f);
  const float T2 = T*T, T3 = T2*T;
  const float xD = (T <= 7000.0f)
    ? 0.244063f + 0.09911e3f/T + 2.9678e6f/T2 - 4.6070e9f/T3
    : 0.237040f + 0.24748e3f/T + 1.9018e6f/T2 - 2.0064e9f/T3;
  return make_float2(xD, -3.0f*xD*xD + 2.870f*xD - 0.275f);
}

__DEVICE__ float2 wb_locus_xy(float T) {
  if (T < 3900.0f) return wb_planckian_xy(T);
  if (T > 4100.0f) return wb_daylight_xy(T);
  float t = (T - 3900.0f)/200.0f;
  t = t*t*(3.0f - 2.0f*t);
  const float2 pk = wb_planckian_xy(T);
  const float2 dl = wb_daylight_xy(T);
  return make_float2(pk.x*(1.0f - t) + dl.x*t, pk.y*(1.0f - t) + dl.y*t);
}

__DEVICE__ float2 wb_xy_to_uv(float2 xy) {
  float d = -2.0f*xy.x + 12.0f*xy.y + 3.0f;
  d = (_fabs(d) < 1.0e-10f) ? 1.0e-10f : d;
  return make_float2(4.0f*xy.x/d, 6.0f*xy.y/d);
}

__DEVICE__ float2 wb_uv_to_xy(float2 uv) {
  float d = 2.0f*uv.x - 8.0f*uv.y + 4.0f;
  d = (_fabs(d) < 1.0e-10f) ? 1.0e-10f : d;
  return make_float2(3.0f*uv.x/d, 2.0f*uv.y/d);
}










__DEVICE__ float2 wb_locus_normal_uv(float T) {
  const float2 uvA = wb_xy_to_uv(wb_planckian_xy(_fmaxf(T - 50.0f, 1667.0f)));
  const float2 uvB = wb_xy_to_uv(wb_planckian_xy(_fminf(T + 50.0f, 25000.0f)));
  float tx = uvB.x - uvA.x, ty = uvB.y - uvA.y;
  const float tl = _sqrtf(_fmaxf(tx*tx + ty*ty, 1.0e-12f));
  tx /= tl; ty /= tl;
  float nx = -ty, ny = tx;
  if (ny < 0.0f) { nx = -nx; ny = -ny; }
  return make_float2(nx, ny);
}

__DEVICE__ float2 wb_white_xy(float T, float duv) {
  const float2 xy0 = wb_locus_xy(T);
  if (_fabs(duv) < 1.0e-7f) return xy0;
  const float2 uv0 = wb_xy_to_uv(xy0);
  const float2 n = wb_locus_normal_uv(T);
  return wb_uv_to_xy(make_float2(uv0.x + duv*n.x, uv0.y + duv*n.y));
}

__DEVICE__ float3 wb_xy_to_XYZ(float2 xy) {
  const float y = _fmaxf(xy.y, 1.0e-6f);
  return make_float3(xy.x/y, 1.0f, (1.0f - xy.x - xy.y)/y);
}

__DEVICE__ float3 wb_lms(float3 xyz) {
  return make_float3( 0.8951f*xyz.x + 0.2664f*xyz.y - 0.1614f*xyz.z,
                     -0.7502f*xyz.x + 1.7135f*xyz.y + 0.0367f*xyz.z,
                      0.0389f*xyz.x - 0.0685f*xyz.y + 1.0296f*xyz.z);
}










__DEVICE__ dctl_float3x3 wb_cat(float3 w_src, float3 w_dst) {
  const float3 ls = wb_lms(w_src), ld = wb_lms(w_dst);
  const float gx = ld.x/_fmaxf(ls.x, 0.02f*_fabs(ld.x));
  const float gy = ld.y/_fmaxf(ls.y, 0.02f*_fabs(ld.y));
  const float gz = ld.z/_fmaxf(ls.z, 0.02f*_fabs(ld.z));
  const dctl_float3x3 M = make_float3x3(
    make_float3( 0.8951f,  0.2664f, -0.1614f),
    make_float3(-0.7502f,  1.7135f,  0.0367f),
    make_float3( 0.0389f, -0.0685f,  1.0296f));
  const dctl_float3x3 Mi = make_float3x3(
    make_float3( 0.9869929f, -0.1470543f,  0.1599627f),
    make_float3( 0.4323053f,  0.5183603f,  0.0492912f),
    make_float3(-0.0085287f,  0.0400428f,  0.9684867f));
  const dctl_float3x3 G = make_float3x3(make_float3(gx, 0.0f, 0.0f),
                                   make_float3(0.0f, gy, 0.0f),
                                   make_float3(0.0f, 0.0f, gz));
  return mat3_mul(Mi, mat3_mul(G, M));
}

__DEVICE__ float wb_preset_kelvin(int i) {
  if (i == 1)  return 1800.0f;
  if (i == 2)  return 2400.0f;
  if (i == 3)  return 2700.0f;
  if (i == 4)  return 3200.0f;
  if (i == 5)  return 3600.0f;
  if (i == 6)  return 4000.0f;
  if (i == 7)  return 4300.0f;
  if (i == 8)  return 4800.0f;
  if (i == 9)  return 5000.0f;
  if (i == 10) return 5600.0f;
  if (i == 11) return 6000.0f;
  if (i == 12) return 6500.0f;
  if (i == 13) return 7000.0f;
  if (i == 14) return 7500.0f;
  if (i == 15) return 8500.0f;
  if (i == 16) return 10000.0f;
  return 12000.0f;
}

















__DEVICE__ float smootherstep(float e0, float e1, float x) {
    float t = _clampf((x - e0) / _fmaxf(e1 - e0, 1e-6f), 0.0f, 1.0f);
    return t * t * t * (t * (t * 6.0f - 15.0f) + 10.0f);
}

#define DEN_FOG    0.0075f     
#define DEN_LOG018 -2.41503750f 





#define DEN_WIDTH  4.0f        
#define DEN_MAX    0.70f       




































#define DEN_WK     1.283f       
#define DEN_KC     1.20f       




























#define DEN_GK     6.0f        

__DEVICE__ float den_gate(float d, float r) {
  const float q = d/_fmaxf(r, 1.0e-6f);
  const float q2 = q*q;
  return q2/(1.0f + q2);
}

















__DEVICE__ float trim_wroll_gain(float y, float y0, float y1, float d, float pv) {
  if (d <= 0.0f || y <= 0.0f) return 1.0f;
  const float l1 = _log2f(y1), l0 = _fminf(_log2f(y0) + pv, l1 - 1.5f);
  const float s = smootherstep(l0, l1, _log2f(y));
  return 1.0f - d*s;
}










__DEVICE__ float trim_blift_add(float y, float y0, float y1, float b, float pv) {
  if (b <= 0.0f || y1 <= 0.0f) return 0.0f;
  const float cg0 = _powf(_fminf(y0/y1, 1.0f), 1.0f/2.4f);
  const float cg = _powf(_fminf(y0*_exp2f(-2.0f + 3.0f*_clampf(pv, 0.0f, 1.0f))/y1, 1.0f), 1.0f/2.4f);
  const float L = _fminf(0.18f*cg0*b*(0.5f + 0.5f*b), 0.225f*cg);
  const float c = _powf(_fmaxf(y, 0.0f)/y1, 1.0f/2.4f);
  if (c >= cg) return 0.0f;
  const float u = 1.0f - c/cg;
  const float c2 = c + L*u*u;
  return y1*_powf(c2, 2.4f) - _fmaxf(y, 0.0f);
}


__DEVICE__ float3 density_pair(float3 rgb, float w, float dc) {
  const float xr = _log2f(_fmaxf(rgb.x + DEN_FOG, 1.0e-10f));
  const float xg = _log2f(_fmaxf(rgb.y + DEN_FOG, 1.0e-10f));
  const float xb = _log2f(_fmaxf(rgb.z + DEN_FOG, 1.0e-10f));
  const float m  = (xr + xg + xb)/3.0f;
  const float ev = m - DEN_LOG018;

  float dm = 0.0f;

  
  
  
  
  
  
  
  
  
  
  if (w != 0.0f) {
    
    
    const float yr = _log2f(_fmaxf(rgb.x, 1.0e-10f));
    const float yg = _log2f(_fmaxf(rgb.y, 1.0e-10f));
    const float yb = _log2f(_fmaxf(rgb.z, 1.0e-10f));
    const float u = (2.0f*yr - yg - yb)*0.40824829f;   
    const float v = (yg - yb)*0.70710678f;             
    const float c = _sqrtf(u*u + v*v);
    
    
    
    const float cs = c/(c + DEN_KC);
    
    
    const float s = _fmaxf(rgb.x + rgb.y + rgb.z, 0.0f)/(3.0f*DEN_FOG);
    dm -= DEN_WK*w*cs*den_gate(s, DEN_GK);
  }

  
  
  
  
  
  
  if (dc != 0.0f) {
    const float z = ev/DEN_WIDTH;
    dm += DEN_MAX*dc*z/_sqrtf(1.0f + z*z);
  }

  if (dm == 0.0f) return rgb;
  const float g = _exp2f(dm);
  
  
  
  
  
  
  
  
  
  
  const float gk = 1.0f - smooth_relu(1.0f - g, 0.1f);
  return make_float3((rgb.x + DEN_FOG)*g - DEN_FOG*gk,
                     (rgb.y + DEN_FOG)*g - DEN_FOG*gk,
                     (rgb.z + DEN_FOG)*g - DEN_FOG*gk);
}





















































#define MP_MAX  0.62f   
#define MP_KC   0.55f   
#define MP_CUT  0.55f   
#define MP_HW   3.5f    

__DEVICE__ float3 mid_purity(float3 rgb, float a, float pivot) {
  

  const float ev = (_log2f(_fmaxf(rgb.x + DEN_FOG, 1.0e-10f)) +
                    _log2f(_fmaxf(rgb.y + DEN_FOG, 1.0e-10f)) +
                    _log2f(_fmaxf(rgb.z + DEN_FOG, 1.0e-10f)))/3.0f - DEN_LOG018;

  const float t = (ev - pivot)/MP_HW;
  if (t <= -1.0f || t >= 1.0f) return rgb;       
  const float u = 1.0f - t*t;
  const float w = u*u;                            
  if (w <= 0.0f) return rgb;

  
  const float xr = _log2f(_fmaxf(rgb.x, 1.0e-10f));
  const float xg = _log2f(_fmaxf(rgb.y, 1.0e-10f));
  const float xb = _log2f(_fmaxf(rgb.z, 1.0e-10f));
  const float m  = (xr + xg + xb)/3.0f;
  const float dr = xr - m, dg = xg - m, db = xb - m;   
  const float c  = _sqrtf(dr*dr + dg*dg + db*db);
  if (c <= 1.0e-7f) return rgb;                  

  

  const float aw = a*w;
  const float k = aw > 0.0f ? 1.0f + MP_MAX*aw/(c + MP_KC)
                            : 1.0f + MP_CUT*aw;
  if (k == 1.0f) return rgb;

  














  
  
  
  
  
  const float xspan = _fmaxf(xr, _fmaxf(xg, xb)) - _fminf(xr, _fminf(xg, xb));
  const float xw = 0.25f*xspan + 1.0e-12f;
  const float xm = smooth_max2(smooth_max2(xr, xg, xw), xb, xw);
  (void)m; (void)dr; (void)dg; (void)db;
  return make_float3(_exp2f(xm + (xr - xm)*k),
                     _exp2f(xm + (xg - xm)*k),
                     _exp2f(xm + (xb - xm)*k));
}












__DEVICE__ float3 chroma_sub(float3 c, float k) {
  
  
  
  
  
  
  const float bk = 0.25f*(_fmaxf(c.x, _fmaxf(c.y, c.z)) - _fminf(c.x, _fminf(c.y, c.z))) + 1.0e-12f;
  const float base = smooth_max2(smooth_max2(c.x, c.y, bk), c.z, bk);
  if (base <= 0.0f) return c;
  const float kk = _fmaxf(k, 0.0f);
  const float k1 = _fminf(kk, 1.0f);
  const float ke = _fmaxf(kk - 1.0f, 0.0f);
  float3 o;
  for (int i = 0; i < 3; ++i) {
    const float ci = i == 0 ? c.x : (i == 1 ? c.y : c.z);
    const float d  = _fmaxf(base - ci, 0.0f);       
    const float d1 = k1*d;                          
    const float room = _fmaxf(base - d1, 0.0f);     
    const float ex = ke*d;                          
    const float d2 = d1 + (ex > 0.0f ? room*ex/(room + ex) : 0.0f);
    const float v = base - d2;
    if (i == 0) o.x = v; else if (i == 1) o.y = v; else o.z = v;
  }
  return o;
}

__DEVICE__ float soft_sat(float x, float s) {
  float t = clampf(x/s, -8.0f, 8.0f);
  float e = _expf(2.0f*t);
  return s*(e - 1.0f)/(e + 1.0f);
}




__CONSTANT__ float PT_TOP[7][3][97] = {
  {{0.072200f,0.076944f,0.081662f,0.086332f,0.090942f,0.095483f,0.099949f,0.104333f,0.108628f,0.112827f,0.116922f,0.120906f,0.124772f,0.128312f,0.131116f,0.132574f,0.132483f,0.131069f,0.128971f,0.126638f,0.124294f,0.121951f,0.119607f,0.117263f,0.114919f,0.112576f,0.110232f,0.107888f,0.105544f,0.103201f,0.100857f,0.098513f,0.096169f,0.093826f,0.091482f,0.089138f,0.086794f,0.084451f,0.082107f,0.079763f,0.077419f,0.075076f,0.072732f,0.070388f,0.068044f,0.065701f,0.063357f,0.061013f,0.058669f,0.056326f,0.053982f,0.051638f,0.049294f,0.046951f,0.044607f,0.042263f,0.039919f,0.037576f,0.035232f,0.032888f,0.030544f,0.028201f,0.025857f,0.023513f,0.021169f,0.018826f,0.016482f,0.014138f,0.011794f,0.009451f,0.007107f,0.004763f,0.002419f,0.000076f,-0.002268f,-0.004612f,-0.006956f,-0.009299f,-0.011643f,-0.013987f,-0.016331f,-0.018674f,-0.021018f,-0.023362f,-0.025706f,-0.028049f,-0.030393f,-0.032737f,-0.035081f,-0.037424f,-0.039768f,-0.041867f,-0.042656f,-0.040139f,-0.032130f,-0.018086f,0.000000f},
   {0.008653f,0.013136f,0.017604f,0.022043f,0.026443f,0.030797f,0.035097f,0.039336f,0.043507f,0.047601f,0.051611f,0.055529f,0.059347f,0.063058f,0.066653f,0.070123f,0.073380f,0.076146f,0.077963f,0.078438f,0.077579f,0.075774f,0.073544f,0.071200f,0.068856f,0.066512f,0.064169f,0.061825f,0.059481f,0.057137f,0.054794f,0.052450f,0.050106f,0.047762f,0.045419f,0.043075f,0.040731f,0.038387f,0.036044f,0.033700f,0.031356f,0.029012f,0.026669f,0.024325f,0.021981f,0.019637f,0.017294f,0.014950f,0.012606f,0.010262f,0.007919f,0.005575f,0.003231f,0.000887f,-0.001456f,-0.003800f,-0.006144f,-0.008488f,-0.010831f,-0.013175f,-0.015519f,-0.017863f,-0.020206f,-0.022550f,-0.024894f,-0.027238f,-0.029581f,-0.031925f,-0.034269f,-0.036613f,-0.038956f,-0.041300f,-0.043644f,-0.045988f,-0.048331f,-0.050675f,-0.053019f,-0.055363f,-0.057706f,-0.060050f,-0.062394f,-0.064738f,-0.067081f,-0.069425f,-0.071769f,-0.074113f,-0.076456f,-0.078800f,-0.081144f,-0.083359f,-0.084578f,-0.083096f,-0.076655f,-0.064156f,-0.045958f,-0.023918f,0.000000f},
   {-0.071858f,-0.069239f,-0.066648f,-0.064107f,-0.061629f,-0.059223f,-0.056895f,-0.054652f,-0.052590f,-0.050955f,-0.050140f,-0.050411f,-0.051717f,-0.053704f,-0.055981f,-0.058325f,-0.060669f,-0.063013f,-0.065356f,-0.067700f,-0.070044f,-0.072388f,-0.074731f,-0.077075f,-0.079419f,-0.081763f,-0.084106f,-0.086450f,-0.088794f,-0.091138f,-0.093481f,-0.095825f,-0.098169f,-0.100513f,-0.102856f,-0.105200f,-0.107544f,-0.109888f,-0.112231f,-0.114575f,-0.116919f,-0.119263f,-0.121606f,-0.123950f,-0.126294f,-0.128638f,-0.130981f,-0.133325f,-0.135669f,-0.138013f,-0.140356f,-0.142700f,-0.145044f,-0.147388f,-0.149731f,-0.152075f,-0.154419f,-0.156763f,-0.159106f,-0.161450f,-0.163794f,-0.166138f,-0.168481f,-0.170825f,-0.173169f,-0.175513f,-0.177856f,-0.180200f,-0.182544f,-0.184888f,-0.187231f,-0.189575f,-0.191919f,-0.194263f,-0.196606f,-0.198950f,-0.201294f,-0.203638f,-0.205981f,-0.208325f,-0.210669f,-0.213013f,-0.215356f,-0.217700f,-0.220044f,-0.222336f,-0.223764f,-0.222660f,-0.216554f,-0.204194f,-0.185710f,-0.162643f,-0.136015f,-0.106247f,-0.073280f,-0.037493f,0.000000f}},
  {{0.042611f,0.047409f,0.052177f,0.056891f,0.061538f,0.066108f,0.070595f,0.074991f,0.079288f,0.083480f,0.087558f,0.091515f,0.095323f,0.098747f,0.101352f,0.102568f,0.102260f,0.100712f,0.098561f,0.096218f,0.093874f,0.091530f,0.089186f,0.086843f,0.084499f,0.082155f,0.079811f,0.077468f,0.075124f,0.072780f,0.070436f,0.068093f,0.065749f,0.063405f,0.061061f,0.058718f,0.056374f,0.054030f,0.051686f,0.049343f,0.046999f,0.044655f,0.042311f,0.039968f,0.037624f,0.035280f,0.032936f,0.030593f,0.028249f,0.025905f,0.023561f,0.021218f,0.018874f,0.016530f,0.014186f,0.011843f,0.009499f,0.007155f,0.004811f,0.002468f,0.000124f,-0.002220f,-0.004564f,-0.006907f,-0.009251f,-0.011595f,-0.013939f,-0.016282f,-0.018626f,-0.020970f,-0.023314f,-0.025657f,-0.028001f,-0.030345f,-0.032689f,-0.035032f,-0.037376f,-0.039720f,-0.042064f,-0.044407f,-0.046751f,-0.049095f,-0.051439f,-0.053782f,-0.056126f,-0.058470f,-0.060814f,-0.063157f,-0.065501f,-0.067845f,-0.069964f,-0.070780f,-0.068249f,-0.059926f,-0.044849f,-0.023983f,0.000000f},
   {0.023961f,0.028835f,0.033686f,0.038497f,0.043254f,0.047949f,0.052576f,0.057125f,0.061591f,0.065965f,0.070239f,0.074405f,0.078455f,0.082382f,0.086176f,0.089707f,0.092642f,0.094459f,0.094823f,0.093816f,0.091926f,0.089664f,0.087320f,0.084976f,0.082632f,0.080289f,0.077945f,0.075601f,0.073257f,0.070914f,0.068570f,0.066226f,0.063882f,0.061539f,0.059195f,0.056851f,0.054507f,0.052164f,0.049820f,0.047476f,0.045132f,0.042789f,0.040445f,0.038101f,0.035757f,0.033414f,0.031070f,0.028726f,0.026382f,0.024039f,0.021695f,0.019351f,0.017007f,0.014664f,0.012320f,0.009976f,0.007632f,0.005289f,0.002945f,0.000601f,-0.001743f,-0.004086f,-0.006430f,-0.008774f,-0.011118f,-0.013461f,-0.015805f,-0.018149f,-0.020493f,-0.022836f,-0.025180f,-0.027524f,-0.029868f,-0.032211f,-0.034555f,-0.036899f,-0.039243f,-0.041586f,-0.043930f,-0.046274f,-0.048618f,-0.050961f,-0.053305f,-0.055649f,-0.057993f,-0.060336f,-0.062680f,-0.065024f,-0.067368f,-0.069711f,-0.071653f,-0.071968f,-0.068506f,-0.059284f,-0.043746f,-0.023189f,0.000000f},
   {-0.037714f,-0.034320f,-0.030948f,-0.027613f,-0.024326f,-0.021094f,-0.017924f,-0.014823f,-0.011797f,-0.008853f,-0.005997f,-0.003237f,-0.000578f,0.001971f,0.004327f,0.006250f,0.007348f,0.007310f,0.006160f,0.004244f,0.001986f,-0.000358f,-0.002701f,-0.005045f,-0.007389f,-0.009733f,-0.012076f,-0.014420f,-0.016764f,-0.019108f,-0.021451f,-0.023795f,-0.026139f,-0.028483f,-0.030826f,-0.033170f,-0.035514f,-0.037858f,-0.040201f,-0.042545f,-0.044889f,-0.047233f,-0.049576f,-0.051920f,-0.054264f,-0.056608f,-0.058951f,-0.061295f,-0.063639f,-0.065983f,-0.068326f,-0.070670f,-0.073014f,-0.075358f,-0.077701f,-0.080045f,-0.082389f,-0.084733f,-0.087076f,-0.089420f,-0.091764f,-0.094108f,-0.096451f,-0.098795f,-0.101139f,-0.103483f,-0.105826f,-0.108170f,-0.110514f,-0.112858f,-0.115201f,-0.117545f,-0.119889f,-0.122233f,-0.124576f,-0.126920f,-0.129264f,-0.131608f,-0.133951f,-0.136295f,-0.138639f,-0.140983f,-0.143326f,-0.145670f,-0.148014f,-0.150358f,-0.152507f,-0.153642f,-0.152239f,-0.146561f,-0.135850f,-0.120478f,-0.101520f,-0.079631f,-0.055108f,-0.028259f,0.000000f}},
  {{0.087620f,0.092411f,0.097173f,0.101886f,0.106535f,0.111112f,0.115611f,0.120023f,0.124343f,0.128562f,0.132673f,0.136503f,0.139664f,0.141559f,0.141881f,0.140776f,0.138823f,0.136534f,0.134191f,0.131847f,0.129503f,0.127159f,0.124816f,0.122472f,0.120128f,0.117784f,0.115441f,0.113097f,0.110753f,0.108409f,0.106066f,0.103722f,0.101378f,0.099034f,0.096691f,0.094347f,0.092003f,0.089659f,0.087316f,0.084972f,0.082628f,0.080284f,0.077941f,0.075597f,0.073253f,0.070909f,0.068566f,0.066222f,0.063878f,0.061534f,0.059191f,0.056847f,0.054503f,0.052159f,0.049816f,0.047472f,0.045128f,0.042784f,0.040441f,0.038097f,0.035753f,0.033409f,0.031066f,0.028722f,0.026378f,0.024034f,0.021691f,0.019347f,0.017003f,0.014659f,0.012316f,0.009972f,0.007628f,0.005284f,0.002941f,0.000597f,-0.001747f,-0.004091f,-0.006434f,-0.008778f,-0.011122f,-0.013466f,-0.015809f,-0.018153f,-0.020497f,-0.022841f,-0.025184f,-0.027528f,-0.029872f,-0.032216f,-0.034559f,-0.036867f,-0.038275f,-0.036981f,-0.030356f,-0.017429f,0.000000f},
   {0.003691f,0.008314f,0.012920f,0.017497f,0.022034f,0.026523f,0.030958f,0.035330f,0.039631f,0.043855f,0.047993f,0.052037f,0.055979f,0.059812f,0.063526f,0.067114f,0.070525f,0.073518f,0.075663f,0.076482f,0.075898f,0.074227f,0.072039f,0.069695f,0.067352f,0.065008f,0.062664f,0.060320f,0.057977f,0.055633f,0.053289f,0.050945f,0.048602f,0.046258f,0.043914f,0.041570f,0.039227f,0.036883f,0.034539f,0.032195f,0.029852f,0.027508f,0.025164f,0.022820f,0.020477f,0.018133f,0.015789f,0.013445f,0.011102f,0.008758f,0.006414f,0.004070f,0.001727f,-0.000617f,-0.002961f,-0.005305f,-0.007648f,-0.009992f,-0.012336f,-0.014680f,-0.017023f,-0.019367f,-0.021711f,-0.024055f,-0.026398f,-0.028742f,-0.031086f,-0.033430f,-0.035773f,-0.038117f,-0.040461f,-0.042805f,-0.045148f,-0.047492f,-0.049836f,-0.052180f,-0.054523f,-0.056867f,-0.059211f,-0.061555f,-0.063898f,-0.066242f,-0.068586f,-0.070930f,-0.073273f,-0.075617f,-0.077961f,-0.080305f,-0.082648f,-0.084843f,-0.085994f,-0.084361f,-0.077698f,-0.064938f,-0.046479f,-0.024178f,0.000000f},
   {-0.078596f,-0.075989f,-0.073410f,-0.070881f,-0.068413f,-0.066017f,-0.063697f,-0.061462f,-0.059371f,-0.057632f,-0.056601f,-0.056617f,-0.057706f,-0.059583f,-0.061824f,-0.064168f,-0.066511f,-0.068855f,-0.071199f,-0.073543f,-0.075886f,-0.078230f,-0.080574f,-0.082918f,-0.085261f,-0.087605f,-0.089949f,-0.092293f,-0.094636f,-0.096980f,-0.099324f,-0.101668f,-0.104011f,-0.106355f,-0.108699f,-0.111043f,-0.113386f,-0.115730f,-0.118074f,-0.120418f,-0.122761f,-0.125105f,-0.127449f,-0.129793f,-0.132136f,-0.134480f,-0.136824f,-0.139168f,-0.141511f,-0.143855f,-0.146199f,-0.148543f,-0.150886f,-0.153230f,-0.155574f,-0.157918f,-0.160261f,-0.162605f,-0.164949f,-0.167293f,-0.169636f,-0.171980f,-0.174324f,-0.176668f,-0.179011f,-0.181355f,-0.183699f,-0.186043f,-0.188386f,-0.190730f,-0.193074f,-0.195418f,-0.197761f,-0.200105f,-0.202449f,-0.204793f,-0.207136f,-0.209480f,-0.211824f,-0.214168f,-0.216511f,-0.218855f,-0.221199f,-0.223543f,-0.225886f,-0.227956f,-0.228714f,-0.226267f,-0.218590f,-0.204877f,-0.185709f,-0.162414f,-0.135795f,-0.106056f,-0.073138f,-0.037416f,0.000000f}},
  {{0.010262f,0.015533f,0.020771f,0.025948f,0.031048f,0.036062f,0.040982f,0.045801f,0.050510f,0.055101f,0.059566f,0.063898f,0.068070f,0.071838f,0.074748f,0.076192f,0.076021f,0.074530f,0.072393f,0.070049f,0.067706f,0.065362f,0.063018f,0.060674f,0.058331f,0.055987f,0.053643f,0.051299f,0.048956f,0.046612f,0.044268f,0.041924f,0.039581f,0.037237f,0.034893f,0.032549f,0.030206f,0.027862f,0.025518f,0.023174f,0.020831f,0.018487f,0.016143f,0.013799f,0.011456f,0.009112f,0.006768f,0.004424f,0.002081f,-0.000263f,-0.002607f,-0.004951f,-0.007294f,-0.009638f,-0.011982f,-0.014326f,-0.016669f,-0.019013f,-0.021357f,-0.023701f,-0.026044f,-0.028388f,-0.030732f,-0.033076f,-0.035419f,-0.037763f,-0.040107f,-0.042451f,-0.044794f,-0.047138f,-0.049482f,-0.051826f,-0.054169f,-0.056513f,-0.058857f,-0.061201f,-0.063544f,-0.065888f,-0.068232f,-0.070576f,-0.072919f,-0.075263f,-0.077607f,-0.079951f,-0.082294f,-0.084638f,-0.086982f,-0.089326f,-0.091669f,-0.093992f,-0.095426f,-0.094149f,-0.087331f,-0.073483f,-0.052788f,-0.027509f,0.000000f},
   {0.064446f,0.069128f,0.073771f,0.078345f,0.082832f,0.087222f,0.091508f,0.095682f,0.099736f,0.103562f,0.106843f,0.109058f,0.109782f,0.109036f,0.107267f,0.105040f,0.102696f,0.100353f,0.098009f,0.095665f,0.093321f,0.090978f,0.088634f,0.086290f,0.083946f,0.081603f,0.079259f,0.076915f,0.074571f,0.072228f,0.069884f,0.067540f,0.065196f,0.062853f,0.060509f,0.058165f,0.055821f,0.053478f,0.051134f,0.048790f,0.046446f,0.044103f,0.041759f,0.039415f,0.037071f,0.034728f,0.032384f,0.030040f,0.027696f,0.025353f,0.023009f,0.020665f,0.018321f,0.015978f,0.013634f,0.011290f,0.008946f,0.006603f,0.004259f,0.001915f,-0.000429f,-0.002772f,-0.005116f,-0.007460f,-0.009804f,-0.012147f,-0.014491f,-0.016835f,-0.019179f,-0.021522f,-0.023866f,-0.026210f,-0.028554f,-0.030897f,-0.033241f,-0.035585f,-0.037929f,-0.040272f,-0.042616f,-0.044960f,-0.047304f,-0.049647f,-0.051991f,-0.054335f,-0.056679f,-0.059022f,-0.061366f,-0.063710f,-0.066054f,-0.068397f,-0.070741f,-0.072287f,-0.071130f,-0.064129f,-0.049302f,-0.026878f,0.000000f},
   {0.085165f,0.089694f,0.094172f,0.098562f,0.102843f,0.107003f,0.111036f,0.114816f,0.118011f,0.120086f,0.120662f,0.119794f,0.117966f,0.115720f,0.113376f,0.111032f,0.108689f,0.106345f,0.104001f,0.101657f,0.099314f,0.096970f,0.094626f,0.092282f,0.089939f,0.087595f,0.085251f,0.082907f,0.080564f,0.078220f,0.075876f,0.073532f,0.071189f,0.068845f,0.066501f,0.064157f,0.061814f,0.059470f,0.057126f,0.054782f,0.052439f,0.050095f,0.047751f,0.045407f,0.043064f,0.040720f,0.038376f,0.036032f,0.033689f,0.031345f,0.029001f,0.026657f,0.024314f,0.021970f,0.019626f,0.017282f,0.014939f,0.012595f,0.010251f,0.007907f,0.005564f,0.003220f,0.000876f,-0.001468f,-0.003811f,-0.006155f,-0.008499f,-0.010843f,-0.013186f,-0.015530f,-0.017874f,-0.020218f,-0.022561f,-0.024905f,-0.027249f,-0.029593f,-0.031936f,-0.034280f,-0.036624f,-0.038968f,-0.041311f,-0.043655f,-0.045999f,-0.048343f,-0.050686f,-0.053030f,-0.055374f,-0.057718f,-0.060061f,-0.062405f,-0.064749f,-0.066712f,-0.066713f,-0.061832f,-0.048956f,-0.027372f,0.000000f}},
  {{0.247712f,0.245368f,0.243025f,0.240681f,0.238337f,0.235993f,0.233650f,0.231306f,0.228962f,0.226618f,0.224275f,0.221931f,0.219587f,0.217243f,0.214900f,0.212556f,0.210212f,0.207868f,0.205525f,0.203181f,0.200837f,0.198493f,0.196150f,0.193806f,0.191462f,0.189118f,0.186775f,0.184431f,0.182087f,0.179743f,0.177400f,0.175056f,0.172712f,0.170368f,0.168025f,0.165681f,0.163337f,0.160993f,0.158650f,0.156306f,0.153962f,0.151618f,0.149275f,0.146931f,0.144587f,0.142243f,0.139900f,0.137556f,0.135212f,0.132868f,0.130525f,0.128181f,0.125837f,0.123493f,0.121150f,0.118806f,0.116462f,0.114118f,0.111775f,0.109431f,0.107087f,0.104743f,0.102400f,0.100056f,0.097712f,0.095368f,0.093025f,0.090681f,0.088337f,0.085993f,0.083650f,0.081306f,0.078962f,0.076618f,0.074275f,0.071931f,0.069587f,0.067243f,0.064900f,0.062556f,0.060212f,0.057868f,0.055525f,0.053181f,0.050837f,0.048493f,0.046150f,0.043806f,0.041462f,0.039118f,0.036775f,0.034431f,0.032087f,0.029743f,0.027400f,0.025056f,0.000000f},
   {0.302263f,0.299919f,0.297576f,0.295232f,0.292888f,0.290544f,0.288201f,0.285857f,0.283513f,0.281169f,0.278826f,0.276482f,0.274138f,0.271794f,0.269451f,0.267107f,0.264763f,0.262419f,0.260076f,0.257732f,0.255388f,0.253044f,0.250701f,0.248357f,0.246013f,0.243669f,0.241326f,0.238982f,0.236638f,0.234294f,0.231951f,0.229607f,0.227263f,0.224919f,0.222576f,0.220232f,0.217888f,0.215544f,0.213201f,0.210857f,0.208513f,0.206169f,0.203826f,0.201482f,0.199138f,0.196794f,0.194451f,0.192107f,0.189763f,0.187419f,0.185076f,0.182732f,0.180388f,0.178044f,0.175701f,0.173357f,0.171013f,0.168669f,0.166326f,0.163982f,0.161638f,0.159294f,0.156951f,0.154607f,0.152263f,0.149919f,0.147576f,0.145232f,0.142888f,0.140544f,0.138201f,0.135857f,0.133513f,0.131169f,0.128826f,0.126482f,0.124138f,0.121794f,0.119451f,0.117107f,0.114763f,0.112419f,0.110076f,0.107732f,0.105388f,0.103044f,0.100701f,0.098357f,0.096013f,0.093669f,0.091326f,0.088982f,0.086638f,0.084294f,0.081951f,0.079607f,0.000000f},
   {0.396322f,0.393978f,0.391634f,0.389291f,0.386947f,0.384603f,0.382259f,0.379916f,0.377572f,0.375228f,0.372884f,0.370541f,0.368197f,0.365853f,0.363509f,0.361166f,0.358822f,0.356478f,0.354134f,0.351791f,0.349447f,0.347103f,0.344759f,0.342416f,0.340072f,0.337728f,0.335384f,0.333041f,0.330697f,0.328353f,0.326009f,0.323666f,0.321322f,0.318978f,0.316634f,0.314291f,0.311947f,0.309603f,0.307259f,0.304916f,0.302572f,0.300228f,0.297884f,0.295541f,0.293197f,0.290853f,0.288509f,0.286166f,0.283822f,0.281478f,0.279134f,0.276791f,0.274447f,0.272103f,0.269759f,0.267416f,0.265072f,0.262728f,0.260384f,0.258041f,0.255697f,0.253353f,0.251009f,0.248666f,0.246322f,0.243978f,0.241634f,0.239291f,0.236947f,0.234603f,0.232259f,0.229916f,0.227572f,0.225228f,0.222884f,0.220541f,0.218197f,0.215853f,0.213509f,0.211166f,0.208822f,0.206478f,0.204134f,0.201791f,0.199447f,0.197103f,0.194759f,0.192416f,0.190072f,0.187728f,0.185384f,0.183041f,0.180697f,0.178353f,0.176009f,0.173666f,0.000000f}},
  {{0.008483f,0.010040f,0.011597f,0.013152f,0.014704f,0.016249f,0.017786f,0.019311f,0.020820f,0.022311f,0.023781f,0.025226f,0.026643f,0.028030f,0.029382f,0.030696f,0.031968f,0.033197f,0.034377f,0.035506f,0.036580f,0.037595f,0.038549f,0.039438f,0.040258f,0.041007f,0.041679f,0.042274f,0.042786f,0.043214f,0.043553f,0.043801f,0.043956f,0.044013f,0.043970f,0.043826f,0.043576f,0.043220f,0.042755f,0.042179f,0.041489f,0.040686f,0.039751f,0.038630f,0.037241f,0.035522f,0.033499f,0.031269f,0.028948f,0.026604f,0.024261f,0.021917f,0.019573f,0.017229f,0.014886f,0.012542f,0.010198f,0.007854f,0.005511f,0.003167f,0.000823f,-0.001521f,-0.003864f,-0.006208f,-0.008552f,-0.010896f,-0.013239f,-0.015583f,-0.017927f,-0.020271f,-0.022614f,-0.024958f,-0.027302f,-0.029646f,-0.031989f,-0.034333f,-0.036677f,-0.039021f,-0.041364f,-0.043708f,-0.046005f,-0.048117f,-0.049802f,-0.050831f,-0.051100f,-0.050654f,-0.049581f,-0.047922f,-0.045655f,-0.042727f,-0.039084f,-0.034671f,-0.029426f,-0.023286f,-0.016230f,-0.008361f,0.000000f},
   {0.012929f,0.013938f,0.014940f,0.015928f,0.016899f,0.017850f,0.018781f,0.019689f,0.020572f,0.021428f,0.022257f,0.023055f,0.023822f,0.024554f,0.025251f,0.025910f,0.026529f,0.027107f,0.027642f,0.028132f,0.028574f,0.028967f,0.029309f,0.029599f,0.029834f,0.030012f,0.030133f,0.030193f,0.030192f,0.030128f,0.029999f,0.029804f,0.029541f,0.029209f,0.028808f,0.028334f,0.027788f,0.027169f,0.026476f,0.025708f,0.024864f,0.023945f,0.022950f,0.021878f,0.020731f,0.019508f,0.018210f,0.016838f,0.015393f,0.013876f,0.012289f,0.010634f,0.008912f,0.007127f,0.005281f,0.003378f,0.001421f,-0.000586f,-0.002638f,-0.004731f,-0.006858f,-0.009014f,-0.011193f,-0.013387f,-0.015589f,-0.017790f,-0.019982f,-0.022154f,-0.024297f,-0.026400f,-0.028450f,-0.030435f,-0.032341f,-0.034154f,-0.035858f,-0.037437f,-0.038874f,-0.040149f,-0.041243f,-0.042135f,-0.042803f,-0.043223f,-0.043371f,-0.043221f,-0.042744f,-0.041911f,-0.040691f,-0.039053f,-0.036961f,-0.034379f,-0.031270f,-0.027594f,-0.023307f,-0.018367f,-0.012758f,-0.006558f,0.000000f},
   {-0.000350f,0.000365f,0.001074f,0.001774f,0.002462f,0.003136f,0.003795f,0.004438f,0.005063f,0.005669f,0.006254f,0.006817f,0.007356f,0.007870f,0.008357f,0.008817f,0.009247f,0.009645f,0.010011f,0.010343f,0.010639f,0.010898f,0.011119f,0.011299f,0.011437f,0.011533f,0.011584f,0.011589f,0.011547f,0.011457f,0.011317f,0.011125f,0.010882f,0.010586f,0.010235f,0.009830f,0.009368f,0.008850f,0.008275f,0.007641f,0.006950f,0.006200f,0.005391f,0.004523f,0.003597f,0.002613f,0.001572f,0.000473f,-0.000681f,-0.001890f,-0.003153f,-0.004467f,-0.005832f,-0.007243f,-0.008700f,-0.010200f,-0.011738f,-0.013312f,-0.014918f,-0.016551f,-0.018206f,-0.019880f,-0.021565f,-0.023256f,-0.024946f,-0.026628f,-0.028295f,-0.029937f,-0.031546f,-0.033113f,-0.034626f,-0.036075f,-0.037449f,-0.038733f,-0.039916f,-0.040982f,-0.041917f,-0.042703f,-0.043325f,-0.043763f,-0.043998f,-0.044010f,-0.043777f,-0.043275f,-0.042481f,-0.041370f,-0.039913f,-0.038082f,-0.035847f,-0.033177f,-0.030037f,-0.026394f,-0.022208f,-0.017443f,-0.012084f,-0.006201f,0.000000f}},
  {{0.062945f,0.067978f,0.072967f,0.077879f,0.082695f,0.087406f,0.092003f,0.096480f,0.100827f,0.105033f,0.108864f,0.111874f,0.113425f,0.113340f,0.111891f,0.109768f,0.107425f,0.105081f,0.102737f,0.100393f,0.098050f,0.095706f,0.093362f,0.091018f,0.088675f,0.086331f,0.083987f,0.081643f,0.079300f,0.076956f,0.074612f,0.072268f,0.069925f,0.067581f,0.065237f,0.062893f,0.060550f,0.058206f,0.055862f,0.053518f,0.051175f,0.048831f,0.046487f,0.044143f,0.041800f,0.039456f,0.037112f,0.034768f,0.032425f,0.030081f,0.027737f,0.025393f,0.023050f,0.020706f,0.018362f,0.016018f,0.013675f,0.011331f,0.008987f,0.006643f,0.004300f,0.001956f,-0.000388f,-0.002732f,-0.005075f,-0.007419f,-0.009763f,-0.012107f,-0.014450f,-0.016794f,-0.019138f,-0.021482f,-0.023825f,-0.026169f,-0.028513f,-0.030857f,-0.033200f,-0.035544f,-0.037888f,-0.040232f,-0.042575f,-0.044919f,-0.047263f,-0.049607f,-0.051950f,-0.054294f,-0.056638f,-0.058982f,-0.061325f,-0.063669f,-0.066013f,-0.067656f,-0.066827f,-0.060561f,-0.046800f,-0.025624f,0.000000f},
   {0.072002f,0.076319f,0.080601f,0.084819f,0.088956f,0.093004f,0.096955f,0.100802f,0.104538f,0.108092f,0.111194f,0.113380f,0.114182f,0.113553f,0.111852f,0.109652f,0.107309f,0.104965f,0.102621f,0.100277f,0.097934f,0.095590f,0.093246f,0.090902f,0.088559f,0.086215f,0.083871f,0.081527f,0.079184f,0.076840f,0.074496f,0.072152f,0.069809f,0.067465f,0.065121f,0.062777f,0.060434f,0.058090f,0.055746f,0.053402f,0.051059f,0.048715f,0.046371f,0.044027f,0.041684f,0.039340f,0.036996f,0.034652f,0.032309f,0.029965f,0.027621f,0.025277f,0.022934f,0.020590f,0.018246f,0.015902f,0.013559f,0.011215f,0.008871f,0.006527f,0.004184f,0.001840f,-0.000504f,-0.002848f,-0.005191f,-0.007535f,-0.009879f,-0.012223f,-0.014566f,-0.016910f,-0.019254f,-0.021598f,-0.023941f,-0.026285f,-0.028629f,-0.030973f,-0.033316f,-0.035660f,-0.038004f,-0.040348f,-0.042691f,-0.045035f,-0.047379f,-0.049723f,-0.052066f,-0.054410f,-0.056754f,-0.059098f,-0.061441f,-0.063785f,-0.066129f,-0.067726f,-0.066780f,-0.060320f,-0.046443f,-0.025346f,0.000000f},
   {0.010525f,0.013413f,0.016274f,0.019088f,0.021843f,0.024532f,0.027149f,0.029689f,0.032146f,0.034515f,0.036789f,0.038890f,0.040589f,0.041513f,0.041363f,0.040157f,0.038221f,0.035960f,0.033616f,0.031272f,0.028929f,0.026585f,0.024241f,0.021897f,0.019554f,0.017210f,0.014866f,0.012522f,0.010179f,0.007835f,0.005491f,0.003147f,0.000804f,-0.001540f,-0.003884f,-0.006228f,-0.008571f,-0.010915f,-0.013259f,-0.015603f,-0.017946f,-0.020290f,-0.022634f,-0.024978f,-0.027321f,-0.029665f,-0.032009f,-0.034353f,-0.036696f,-0.039040f,-0.041384f,-0.043728f,-0.046071f,-0.048415f,-0.050759f,-0.053103f,-0.055446f,-0.057790f,-0.060134f,-0.062478f,-0.064821f,-0.067165f,-0.069509f,-0.071853f,-0.074196f,-0.076540f,-0.078884f,-0.081228f,-0.083571f,-0.085915f,-0.088259f,-0.090603f,-0.092946f,-0.095290f,-0.097634f,-0.099978f,-0.102321f,-0.104665f,-0.107009f,-0.109353f,-0.111696f,-0.114040f,-0.116384f,-0.118728f,-0.121071f,-0.123415f,-0.125759f,-0.127869f,-0.128860f,-0.127109f,-0.120871f,-0.109433f,-0.093268f,-0.073494f,-0.050898f,-0.026112f,0.000000f}}
};

__DEVICE__ float3 print_tone(float tsn, int id, float amt, float lim) {
  const float u = clampf(spowf(tsn, 1.0f/3.6f), 0.0f, 1.0f);
  const float env = (1.0f - u);
  float3 lg = make_float3(0.0f, 0.0f, 0.0f);
  if (id==1) { 
    lg.x = env*(4.81794288f + u*(-71.5952792f + u*(271.11404f + u*(-300.001087f + u*(-169.812019f + u*(300.001644f + u*(257.445947f + u*(-300.007984f))))))));
    lg.y = env*(4.13265061f + u*(-55.4162744f + u*(231.417924f + u*(-283.188122f + u*(-152.292866f + u*(300.002632f + u*(246.154597f + u*(-300.017495f))))))));
    lg.z = env*(3.24557422f + u*(-51.7206987f + u*(230.122185f + u*(-300.001281f + u*(-125.215939f + u*(300.001451f + u*(229.545555f + u*(-300.006082f))))))));
  }
  else if (id==2) { 
    lg.x = env*(3.53640281f + u*(-61.3436501f + u*(251.205781f + u*(-300.000476f + u*(-148.313757f + u*(300.001164f + u*(245.480543f + u*(-300.006435f))))))));
    lg.y = env*(1.80697342f + u*(-28.3333782f + u*(128.134024f + u*(-118.661521f + u*(-253.109922f + u*(300.00308f + u*(261.112738f + u*(-300.019773f))))))));
    lg.z = env*(0.118328352f + u*(-18.8524489f + u*(98.3071484f + u*(-60.9886514f + u*(-300.000034f + u*(298.307815f + u*(272.417549f + u*(-300.00104f))))))));
  }
  else if (id==3) { 
    lg.x = env*(4.15054865f + u*(-67.0463055f + u*(263.188128f + u*(-300.001202f + u*(-162.069489f + u*(300.001777f + u*(253.659258f + u*(-300.008536f))))))));
    lg.y = env*(4.10581688f + u*(-55.4860531f + u*(233.620376f + u*(-291.019276f + u*(-144.18112f + u*(300.002667f + u*(243.670211f + u*(-300.017697f))))))));
    lg.z = env*(3.84248818f + u*(-55.1725072f + u*(235.541366f + u*(-300.001446f + u*(-129.789729f + u*(300.00156f + u*(231.590409f + u*(-300.006381f))))))));
  }
  else if (id==4) { 
    lg.x = env*(4.74437229f + u*(-61.2948162f + u*(242.899839f + u*(-300.006164f + u*(-132.13986f + u*(300.007056f + u*(235.284572f + u*(-300.029157f))))))));
    lg.y = env*(5.36039573f + u*(-63.0707006f + u*(244.451608f + u*(-300.013883f + u*(-130.726678f + u*(300.016088f + u*(233.137881f + u*(-300.067152f))))))));
    lg.z = env*(7.39021266f + u*(-73.3166211f + u*(257.357884f + u*(-300.002756f + u*(-134.479994f + u*(300.003061f + u*(231.206063f + u*(-300.012345f))))))));
  }
  else if (id==5) { 
    lg.x = env*(9.21269594f + u*(-87.2568695f + u*(276.10231f + u*(-300.006741f + u*(-124.711087f + u*(300.006728f + u*(206.737163f + u*(-300.025376f))))))));
    lg.y = env*(5.5912644f + u*(-69.1733067f + u*(251.983639f + u*(-300.014838f + u*(-110.014142f + u*(300.015126f + u*(202.235327f + u*(-300.058031f))))))));
    lg.z = env*(11.401878f + u*(-97.9081792f + u*(293.387244f + u*(-300.00133f + u*(-141.709937f + u*(300.001156f + u*(218.234f + u*(-300.003888f))))))));
  }
  else if (id==6) { 
    lg.x = env*(-17.036161f + u*(75.0012782f + u*(-66.2380399f + u*(-75.000634f + u*(55.547801f + u*(75.0007173f + u*(24.4933467f + u*(-75.0032348f))))))));
    lg.y = env*(2.00638068f + u*(-19.9364656f + u*(68.5388444f + u*(-75.0043493f + u*(-40.4129738f + u*(75.004962f + u*(62.3137434f + u*(-75.0205765f))))))));
    lg.z = env*(2.95869853f + u*(-25.6098124f + u*(75.0008824f + u*(-63.5196209f + u*(-61.3893484f + u*(75.0004029f + u*(70.2066583f + u*(-75.0020002f))))))));
  }
  else if (id==7) { 
    lg.x = env*(5.84156135f + u*(-70.6893669f + u*(259.495625f + u*(-300.008047f + u*(-144.414894f + u*(300.008991f + u*(239.269539f + u*(-300.036682f))))))));
    lg.y = env*(6.86321298f + u*(-73.2499876f + u*(262.96468f + u*(-300.019616f + u*(-149.557305f + u*(300.022072f + u*(242.745558f + u*(-300.090553f))))))));
    lg.z = env*(10.5499108f + u*(-98.5093998f + u*(300.004888f + u*(-268.020022f + u*(-228.638003f + u*(300.002143f + u*(274.718456f + u*(-300.010382f))))))));
  }

  
  
  
  
  
  
  
  
  
  
  
  if (lim > 0.0f && id >= 1 && id <= 7) {
    const float tl = _log2f(_fmaxf(tsn, 1.0e-12f));
    if (tl > -1.5000f && tl < 0.0f) {
      const float p = (tl - (-1.5000f))*64.000000f;
      const int i0 = (int)_fminf(p, 95.0f);
      const int i1 = i0 + 1;
      const float f = p - (float)i0;
      const float3 lt = make_float3(PT_TOP[id-1][0][i0] + (PT_TOP[id-1][0][i1] - PT_TOP[id-1][0][i0])*f,
                                    PT_TOP[id-1][1][i0] + (PT_TOP[id-1][1][i1] - PT_TOP[id-1][1][i0])*f,
                                    PT_TOP[id-1][2][i0] + (PT_TOP[id-1][2][i1] - PT_TOP[id-1][2][i0])*f);
      lg = lg + (lt - lg)*lim;
    }
  }

  
  lg.x *= amt; lg.y *= amt; lg.z *= amt;

  return make_float3(_exp2f(soft_sat(lg.x, 2.5f)),
                     _exp2f(soft_sat(lg.y, 2.5f)),
                     _exp2f(soft_sat(lg.z, 2.5f)));
}











#define SKIN_A 0.614430f
#define SKIN_B 0.788971f





__DEVICE__ float3 ovl_oklab(float3 c) {
  float l = 0.4122214708f*c.x + 0.5363325363f*c.y + 0.0514459929f*c.z;
  float m = 0.2119034982f*c.x + 0.6806995451f*c.y + 0.1073969566f*c.z;
  float t = 0.0883024619f*c.x + 0.2817188376f*c.y + 0.6299787005f*c.z;
  l = _cbrtf(_fmaxf(l, 0.0f)); m = _cbrtf(_fmaxf(m, 0.0f)); t = _cbrtf(_fmaxf(t, 0.0f));
  return make_float3(0.2104542553f*l + 0.7936177850f*m - 0.0040720468f*t,
                     1.9779984951f*l - 2.4285922050f*m + 0.4505937099f*t,
                     0.0259040371f*l + 0.7827717662f*m - 0.8086757660f*t);
}
__DEVICE__ float ovl_band(float v, float lo, float hi) {
  float t = _clampf((v - lo)/_fmaxf(hi - lo, 1e-4f), 0.0f, 1.0f);
  return t*t*(3.0f - 2.0f*t);
}
































__DEVICE__ float3 over_di(float3 dst, float3 src, float a) {
    float k = _clampf(a, 0.0f, 1.0f);
    float3 o;
    o.x = dst.x + k * (src.x - dst.x);
    o.y = dst.y + k * (src.y - dst.y);
    o.z = dst.z + k * (src.z - dst.z);
    return o;
}

__DEVICE__ float sd_rbox(float px, float py, float cx, float cy,
                         float hw, float hh, float r) {
    float qx = _fabs(px - cx) - (hw - r);
    float qy = _fabs(py - cy) - (hh - r);
    float ax = _fmaxf(qx, 0.0f), ay = _fmaxf(qy, 0.0f);
    return _sqrtf(ax * ax + ay * ay) + _fminf(_fmaxf(qx, qy), 0.0f) - r;
}

__DEVICE__ float cov_sdf(float d, float aa) {
    return 1.0f - smootherstep(-aa, aa, d);
}

__DEVICE__ float cov_rect(float px, float py, float x0, float y0,
                          float x1, float y1, float aa) {
    float cx = (x0 + x1) * 0.5f, cy = (y0 + y1) * 0.5f;
    float hw = (x1 - x0) * 0.5f, hh = (y1 - y0) * 0.5f;
    float d  = _fmaxf(_fabs(px - cx) - hw, _fabs(py - cy) - hh);
    return 1.0f - smootherstep(-aa, aa, d);
}



#define C_SP   0
#define C_A    1
#define C_B    2
#define C_C    3
#define C_D    4
#define C_E    5
#define C_F    6
#define C_G    7
#define C_H    8
#define C_I    9
#define C_J   10
#define C_K   11
#define C_L   12
#define C_M   13
#define C_N   14
#define C_O   15
#define C_P   16
#define C_Q   17
#define C_R   18
#define C_S   19
#define C_T   20
#define C_U   21
#define C_V   22
#define C_W   23
#define C_X   24
#define C_Y   25
#define C_Z   26
#define C_D0  27
#define C_D1  28
#define C_D2  29
#define C_D3  30
#define C_D4  31
#define C_D5  32
#define C_D6  33
#define C_D7  34
#define C_D8  35
#define C_D9  36
#define C_DOT 37
#define C_PCT 38
#define C_DSH 39
#define C_CLN 40
#define C_PLS 41

__DEVICE__ int glyph_row(int c, int r) {
    int r0 = 0, r1 = 0, r2 = 0, r3 = 0, r4 = 0, r5 = 0, r6 = 0;
    if      (c == C_A)   { r0=0x0E; r1=0x11; r2=0x11; r3=0x1F; r4=0x11; r5=0x11; r6=0x11; }
    else if (c == C_B)   { r0=0x1E; r1=0x11; r2=0x11; r3=0x1E; r4=0x11; r5=0x11; r6=0x1E; }
    else if (c == C_C)   { r0=0x0E; r1=0x11; r2=0x10; r3=0x10; r4=0x10; r5=0x11; r6=0x0E; }
    else if (c == C_D)   { r0=0x1C; r1=0x12; r2=0x11; r3=0x11; r4=0x11; r5=0x12; r6=0x1C; }
    else if (c == C_E)   { r0=0x1F; r1=0x10; r2=0x10; r3=0x1E; r4=0x10; r5=0x10; r6=0x1F; }
    else if (c == C_F)   { r0=0x1F; r1=0x10; r2=0x10; r3=0x1E; r4=0x10; r5=0x10; r6=0x10; }
    else if (c == C_G)   { r0=0x0E; r1=0x11; r2=0x10; r3=0x17; r4=0x11; r5=0x11; r6=0x0F; }
    else if (c == C_H)   { r0=0x11; r1=0x11; r2=0x11; r3=0x1F; r4=0x11; r5=0x11; r6=0x11; }
    else if (c == C_I)   { r0=0x0E; r1=0x04; r2=0x04; r3=0x04; r4=0x04; r5=0x04; r6=0x0E; }
    else if (c == C_J)   { r0=0x07; r1=0x02; r2=0x02; r3=0x02; r4=0x02; r5=0x12; r6=0x0C; }
    else if (c == C_K)   { r0=0x11; r1=0x12; r2=0x14; r3=0x18; r4=0x14; r5=0x12; r6=0x11; }
    else if (c == C_L)   { r0=0x10; r1=0x10; r2=0x10; r3=0x10; r4=0x10; r5=0x10; r6=0x1F; }
    else if (c == C_M)   { r0=0x11; r1=0x1B; r2=0x15; r3=0x15; r4=0x11; r5=0x11; r6=0x11; }
    else if (c == C_N)   { r0=0x11; r1=0x19; r2=0x15; r3=0x13; r4=0x11; r5=0x11; r6=0x11; }
    else if (c == C_O)   { r0=0x0E; r1=0x11; r2=0x11; r3=0x11; r4=0x11; r5=0x11; r6=0x0E; }
    else if (c == C_P)   { r0=0x1E; r1=0x11; r2=0x11; r3=0x1E; r4=0x10; r5=0x10; r6=0x10; }
    else if (c == C_Q)   { r0=0x0E; r1=0x11; r2=0x11; r3=0x11; r4=0x15; r5=0x12; r6=0x0D; }
    else if (c == C_R)   { r0=0x1E; r1=0x11; r2=0x11; r3=0x1E; r4=0x14; r5=0x12; r6=0x11; }
    else if (c == C_S)   { r0=0x0F; r1=0x10; r2=0x10; r3=0x0E; r4=0x01; r5=0x11; r6=0x0E; }
    else if (c == C_T)   { r0=0x1F; r1=0x04; r2=0x04; r3=0x04; r4=0x04; r5=0x04; r6=0x04; }
    else if (c == C_U)   { r0=0x11; r1=0x11; r2=0x11; r3=0x11; r4=0x11; r5=0x11; r6=0x0E; }
    else if (c == C_V)   { r0=0x11; r1=0x11; r2=0x11; r3=0x11; r4=0x11; r5=0x0A; r6=0x04; }
    else if (c == C_W)   { r0=0x11; r1=0x11; r2=0x11; r3=0x15; r4=0x15; r5=0x1B; r6=0x11; }
    else if (c == C_X)   { r0=0x11; r1=0x11; r2=0x0A; r3=0x04; r4=0x0A; r5=0x11; r6=0x11; }
    else if (c == C_Y)   { r0=0x11; r1=0x11; r2=0x0A; r3=0x04; r4=0x04; r5=0x04; r6=0x04; }
    else if (c == C_Z)   { r0=0x1F; r1=0x01; r2=0x02; r3=0x04; r4=0x08; r5=0x10; r6=0x1F; }
    else if (c == C_D0)  { r0=0x0E; r1=0x11; r2=0x13; r3=0x15; r4=0x19; r5=0x11; r6=0x0E; }
    else if (c == C_D1)  { r0=0x04; r1=0x0C; r2=0x04; r3=0x04; r4=0x04; r5=0x04; r6=0x0E; }
    else if (c == C_D2)  { r0=0x0E; r1=0x11; r2=0x01; r3=0x02; r4=0x04; r5=0x08; r6=0x1F; }
    else if (c == C_D3)  { r0=0x1F; r1=0x02; r2=0x04; r3=0x02; r4=0x01; r5=0x11; r6=0x0E; }
    else if (c == C_D4)  { r0=0x02; r1=0x06; r2=0x0A; r3=0x12; r4=0x1F; r5=0x02; r6=0x02; }
    else if (c == C_D5)  { r0=0x1F; r1=0x10; r2=0x1E; r3=0x01; r4=0x01; r5=0x11; r6=0x0E; }
    else if (c == C_D6)  { r0=0x06; r1=0x08; r2=0x10; r3=0x1E; r4=0x11; r5=0x11; r6=0x0E; }
    else if (c == C_D7)  { r0=0x1F; r1=0x01; r2=0x02; r3=0x04; r4=0x08; r5=0x08; r6=0x08; }
    else if (c == C_D8)  { r0=0x0E; r1=0x11; r2=0x11; r3=0x0E; r4=0x11; r5=0x11; r6=0x0E; }
    else if (c == C_D9)  { r0=0x0E; r1=0x11; r2=0x11; r3=0x0F; r4=0x01; r5=0x02; r6=0x0C; }
    else if (c == C_DOT) { r0=0x00; r1=0x00; r2=0x00; r3=0x00; r4=0x00; r5=0x0C; r6=0x0C; }
    else if (c == C_PCT) { r0=0x19; r1=0x1A; r2=0x02; r3=0x04; r4=0x08; r5=0x0B; r6=0x13; }
    else if (c == C_DSH) { r0=0x00; r1=0x00; r2=0x00; r3=0x0E; r4=0x00; r5=0x00; r6=0x00; }
    else if (c == C_CLN) { r0=0x00; r1=0x0C; r2=0x0C; r3=0x00; r4=0x0C; r5=0x0C; r6=0x00; }
    else if (c == C_PLS) { r0=0x00; r1=0x04; r2=0x04; r3=0x1F; r4=0x04; r5=0x04; r6=0x00; }
    return (r==0)?r0:((r==1)?r1:((r==2)?r2:((r==3)?r3:((r==4)?r4:((r==5)?r5:r6)))));
}

__DEVICE__ float txt_bit(float px, float py, float x0, float y0, float fp, int n,
                         int c0,int c1,int c2,int c3,int c4,int c5,
                         int c6,int c7,int c8,int c9,int c10)
{
    float lx = (px - x0) / fp;
    float ly = (py - y0) / fp;
    if (lx < 0.0f || ly < 0.0f || ly >= 7.0f) return 0.0f;
    int idx = (int)(lx * 0.1666666667f);
    if (idx >= n) return 0.0f;
    float gx = lx - (float)idx * 6.0f;
    if (gx >= 5.0f) return 0.0f;
    int c = (idx==0)?c0:((idx==1)?c1:((idx==2)?c2:((idx==3)?c3:((idx==4)?c4:
            ((idx==5)?c5:((idx==6)?c6:((idx==7)?c7:((idx==8)?c8:
            ((idx==9)?c9:c10)))))))));
    int rw = glyph_row(c, (int)ly);
    return (float)((rw >> (4 - (int)gx)) & 1);
}

__DEVICE__ float txt_cov(float px, float py, float x0, float y0, float fp, int n,
                         int c0,int c1,int c2,int c3,int c4,int c5,
                         int c6,int c7,int c8,int c9,int c10)
{
    float a = txt_bit(px-0.25f, py-0.25f, x0,y0,fp,n, c0,c1,c2,c3,c4,c5,c6,c7,c8,c9,c10)
            + txt_bit(px+0.25f, py-0.25f, x0,y0,fp,n, c0,c1,c2,c3,c4,c5,c6,c7,c8,c9,c10)
            + txt_bit(px-0.25f, py+0.25f, x0,y0,fp,n, c0,c1,c2,c3,c4,c5,c6,c7,c8,c9,c10)
            + txt_bit(px+0.25f, py+0.25f, x0,y0,fp,n, c0,c1,c2,c3,c4,c5,c6,c7,c8,c9,c10);
    return a * 0.25f;
}



__DEVICE__ float3 trial_wm(float3 rgb, float px, float py, float Hf) {
    float fp = _fmaxf(Hf / 160.0f, 1.0f);
    float u = px / fp, v = py / fp;
    float row = _floorf(v / 26.0f);
    float sh = (row - 2.0f*_floorf(row*0.5f)) * 42.0f;
    float uu = u + sh;
    float lx = (uu - 84.0f*_floorf(uu / 84.0f)) * fp;
    float ly = (v - 26.0f*row) * fp;
    float c1 = txt_cov(lx, ly, 18.0f*fp, 5.0f*fp, fp, 8,
                       C_N, C_O, C_D, C_E, C_SP, C_D, C_R, C_T, C_SP, C_SP, C_SP);
    float c2 = txt_cov(lx, ly, 9.5f*fp, 14.0f*fp, fp, 11,
                       C_T, C_R, C_I, C_A, C_L, C_SP, C_E, C_N, C_D, C_E, C_D);
    float c = _fmaxf(c1, c2);
    float3 d = rgb * 0.3f;
    return d + (make_float3(0.8f, 0.8f, 0.8f) - d) * c;
}



__DEVICE__ float3 skchk_probe(float3 c) {
    float ap1_r = 0.603141865f*c.x + 0.326348821f*c.y + 0.048032249f*c.z;
    float ap1_g = 0.070048331f*c.x + 0.919956673f*c.y + 0.012762703f*c.z;
    float ap1_b = 0.022148858f*c.x + 0.116083384f*c.y + 0.940986978f*c.z;
    float lms_l = 0.6353221533f*ap1_r + 0.3573570174f*ap1_g + 0.0032861118f*ap1_b;
    float lms_m = 0.2731137454f*ap1_r + 0.6363240167f*ap1_g + 0.0922688645f*ap1_b;
    float lms_s = 0.1013864481f*ap1_r + 0.1881271185f*ap1_g + 0.6580679318f*ap1_b;
    float l_ = _powf(_fmaxf(lms_l,1e-10f),0.333333f);
    float ml_= _powf(_fmaxf(lms_m,1e-10f),0.333333f);
    float s_ = _powf(_fmaxf(lms_s,1e-10f),0.333333f);
    float3 o;
    o.x =  1.9779984951f*l_ - 2.4285922050f*ml_ + 0.4505937099f*s_;   
    o.y =  0.0259040371f*l_ + 0.7827717662f*ml_ - 0.8086757660f*s_;   
    o.z = (l_ + ml_ + s_) * 0.335412f;                                 
    return o;
}

__DEVICE__ float3 draw_check_legend(float3 base, float px, float py, float Wf, float Hf)
{
    float bw = 284.0f;
    float bh = 440.0f;

    float s   = Hf / 1080.0f;
    float smx = (Hf * 0.94f) / bh;
    if (s > smx) s = smx;
    if (s < 0.12f) s = 0.12f;

    float PW = bw * s;
    float PH = bh * s;
    float x0 = 48.0f * s;                   
    float y0 = (Hf - PH) * 0.5f;
    float x1 = x0 + PW;
    float y1 = y0 + PH;

    float mrg = 34.0f * s;
    if (px < x0 - mrg || px > x1 + mrg || py < y0 - mrg || py > y1 + mrg) return base;

    float aa = 0.85f;
    float d  = sd_rbox(px, py, (x0+x1)*0.5f, (y0+y1)*0.5f,
                       PW*0.5f, PH*0.5f, 18.0f*s);

    float3 col = base;

    
    col = over_di(col, make_float3(0.0f, 0.0f, 0.0f),
                  (1.0f - smootherstep(0.0f, 28.0f*s, _fmaxf(d, 0.0f))) * 0.42f);
    col = over_di(col, make_float3(0.075f, 0.085f, 0.125f), cov_sdf(d, aa) * 0.88f);
    col = over_di(col, make_float3(0.560f, 0.480f, 0.320f),
                  cov_sdf(_fabs(d) - _fmaxf(1.15f*s, 0.9f), aa) * 0.80f);

    float ux = px - x0;
    float uy = py - y0;

    float3 c_ttl = make_float3(0.980f, 0.845f, 0.520f);   
    float3 c_txt = make_float3(0.905f, 0.900f, 0.880f);   
    float3 c_rul = make_float3(0.620f, 0.540f, 0.380f);   

    float ft = 4.0f * s;                    
    float fn = 3.0f * s;                    
    float tx = 70.0f * s;                   

    
    col = over_di(col, c_ttl,
          txt_cov(ux, uy, 22.0f * s, 26.0f * s, ft, 10,
                  C_S, C_K, C_I, C_N, C_SP, C_C, C_H, C_E, C_C, C_K, C_SP));

    col = over_di(col, c_rul,
          cov_rect(ux, uy, 20.0f*s, 72.0f*s, PW - 20.0f*s,
                   72.0f*s + _fmaxf(1.6f*s, 1.0f), aa) * 0.55f);

    
    float3 col_yellow  = make_float3(1.000f, 0.780f, 0.120f);
    float3 col_green   = make_float3(0.160f, 0.900f, 0.420f);
    float3 col_magenta = make_float3(0.980f, 0.220f, 0.780f);

    float swx0 = 20.0f * s, swx1 = swx0 + 26.0f * s;   
    float rowGap = 120.0f * s;
    float ry0    = 150.0f * s;

    
    {
        float ry = ry0;
        float dg = sd_rbox(ux, uy, (swx0+swx1)*0.5f, ry, (swx1-swx0)*0.5f, 31.0f*s, 6.0f*s);
        col = over_di(col, col_yellow, cov_sdf(dg, aa));
        col = over_di(col, make_float3(0.520f, 0.470f, 0.400f),
                      cov_sdf(_fabs(dg) - _fmaxf(0.9f*s, 0.8f), aa) * 0.55f);
        col = over_di(col, c_ttl, txt_cov(ux, uy, tx, ry - 10.0f*s, fn, 6,
                      C_Y, C_E, C_L, C_L, C_O, C_W, C_SP,C_SP,C_SP,C_SP,C_SP));
        col = over_di(col, c_txt, txt_cov(ux, uy, tx, ry + 16.0f*s, fn, 9,
                      C_O, C_N, C_SP, C_T, C_A, C_R, C_G, C_E, C_T, C_SP,C_SP));
    }

    
    {
        float ry = ry0 + rowGap;
        float dg = sd_rbox(ux, uy, (swx0+swx1)*0.5f, ry, (swx1-swx0)*0.5f, 31.0f*s, 6.0f*s);
        col = over_di(col, col_green, cov_sdf(dg, aa));
        col = over_di(col, make_float3(0.520f, 0.470f, 0.400f),
                      cov_sdf(_fabs(dg) - _fmaxf(0.9f*s, 0.8f), aa) * 0.55f);
        col = over_di(col, c_ttl, txt_cov(ux, uy, tx, ry - 10.0f*s, fn, 5,
                      C_G, C_R, C_E, C_E, C_N, C_SP,C_SP,C_SP,C_SP,C_SP,C_SP));
        col = over_di(col, c_txt, txt_cov(ux, uy, tx, ry + 16.0f*s, fn, 9,
                      C_T, C_O, C_O, C_SP, C_G, C_R, C_E, C_E, C_N, C_SP,C_SP));
    }

    
    {
        float ry = ry0 + 2.0f * rowGap;
        float dg = sd_rbox(ux, uy, (swx0+swx1)*0.5f, ry, (swx1-swx0)*0.5f, 31.0f*s, 6.0f*s);
        col = over_di(col, col_magenta, cov_sdf(dg, aa));
        col = over_di(col, make_float3(0.520f, 0.470f, 0.400f),
                      cov_sdf(_fabs(dg) - _fmaxf(0.9f*s, 0.8f), aa) * 0.55f);
        col = over_di(col, c_ttl, txt_cov(ux, uy, tx, ry - 10.0f*s, fn, 7,
                      C_M, C_A, C_G, C_E, C_N, C_T, C_A, C_SP,C_SP,C_SP,C_SP));
        col = over_di(col, c_txt, txt_cov(ux, uy, tx, ry + 16.0f*s, fn, 11,
                      C_T, C_O, C_O, C_SP, C_M, C_A, C_G, C_E, C_N, C_T, C_A));
    }

    return col;
}







__DEVICE__ int num_glyph(float v, int k) {
  int c = (int)_round(_fabs(v)*100.0f);
  if (c > 999) c = 999;
  if (k == 0) return (v < 0.0f && c > 0) ? C_DSH : C_PLS;
  if (k == 1) return C_D0 + c/100;
  if (k == 2) return C_DOT;
  if (k == 3) return C_D0 + (c/10)%10;
  return C_D0 + c%10;
}
__DEVICE__ float num_cov(float ux, float uy, float x0, float y0, float fp, float v) {
  return txt_cov(ux, uy, x0, y0, fp, 5, num_glyph(v, 0), num_glyph(v, 1), num_glyph(v, 2),
                 num_glyph(v, 3), num_glyph(v, 4), C_SP, C_SP, C_SP, C_SP, C_SP, C_SP);
}
__DEVICE__ float3 draw_zones_legend(float3 base, float px, float py, float Wf, float Hf,
                                    float b1, float b2, float3 zs, float3 zm, float3 zh, float3 zn)
{
    const float bw = 350.0f, bh = 600.0f;
    float s   = Hf / 1080.0f;
    const float smx = (Hf * 0.94f) / bh;
    if (s > smx) s = smx;
    if (s < 0.12f) s = 0.12f;
    const float PW = bw * s, PH = bh * s;
    const float x0 = 48.0f * s, y0 = (Hf - PH) * 0.5f;
    const float x1 = x0 + PW, y1 = y0 + PH;
    const float mrg = 34.0f * s;
    if (px < x0 - mrg || px > x1 + mrg || py < y0 - mrg || py > y1 + mrg) return base;

    const float aa = 0.85f;
    const float d  = sd_rbox(px, py, (x0+x1)*0.5f, (y0+y1)*0.5f, PW*0.5f, PH*0.5f, 18.0f*s);
    float3 col = base;
    col = over_di(col, make_float3(0.0f, 0.0f, 0.0f),
                  (1.0f - smootherstep(0.0f, 28.0f*s, _fmaxf(d, 0.0f))) * 0.42f);
    col = over_di(col, make_float3(0.075f, 0.085f, 0.125f), cov_sdf(d, aa) * 0.88f);
    col = over_di(col, make_float3(0.560f, 0.480f, 0.320f),
                  cov_sdf(_fabs(d) - _fmaxf(1.15f*s, 0.9f), aa) * 0.80f);

    const float ux = px - x0, uy = py - y0;
    const float3 c_ttl = make_float3(0.980f, 0.845f, 0.520f);
    const float3 c_txt = make_float3(0.905f, 0.900f, 0.880f);
    const float3 c_rul = make_float3(0.620f, 0.540f, 0.380f);
    const float ft = 4.0f * s, fn = 3.0f * s, adv = 6.0f * fn;
    const float tx = 70.0f * s;

    
    col = over_di(col, c_ttl, txt_cov(ux, uy, 55.0f*s, 26.0f*s, ft, 10,
                  C_S, C_K, C_I, C_N, C_SP, C_Z, C_O, C_N, C_E, C_S, C_SP));
    col = over_di(col, c_rul, cov_rect(ux, uy, 20.0f*s, 72.0f*s, PW - 20.0f*s,
                  72.0f*s + _fmaxf(1.6f*s, 1.0f), aa) * 0.55f);

    const float swx0 = 20.0f * s, swx1 = swx0 + 26.0f * s;
    const float gap = 108.0f * s, ry0 = 140.0f * s;
    for (int k = 0; k < 4; ++k) {
        const float ry = ry0 + gap*(float)k;
        const float3 sw = k == 0 ? zh : (k == 1 ? zm : (k == 2 ? zs : zn));
        const float dg = sd_rbox(ux, uy, (swx0+swx1)*0.5f, ry, (swx1-swx0)*0.5f, 31.0f*s, 6.0f*s);
        col = over_di(col, sw, cov_sdf(dg, aa));
        col = over_di(col, make_float3(0.520f, 0.470f, 0.400f),
                      cov_sdf(_fabs(dg) - _fmaxf(0.9f*s, 0.8f), aa) * 0.55f);
        const float ty = ry - 10.0f*s, by = ry + 16.0f*s;
        if (k == 0) {
            col = over_di(col, c_ttl, txt_cov(ux, uy, tx, ty, fn, 10,
                          C_H, C_I, C_G, C_H, C_L, C_I, C_G, C_H, C_T, C_S, C_SP));
            col = over_di(col, c_txt, txt_cov(ux, uy, tx, by, fn, 6,
                          C_A, C_B, C_O, C_V, C_E, C_SP, C_SP, C_SP, C_SP, C_SP, C_SP));
            col = over_di(col, c_txt, num_cov(ux, uy, tx + 6.0f*adv, by, fn, b2));
        } else if (k == 1) {
            col = over_di(col, c_ttl, txt_cov(ux, uy, tx, ty, fn, 8,
                          C_M, C_I, C_D, C_T, C_O, C_N, C_E, C_S, C_SP, C_SP, C_SP));
            col = over_di(col, c_txt, num_cov(ux, uy, tx, by, fn, b1));
            col = over_di(col, c_txt, txt_cov(ux, uy, tx + 5.0f*adv, by, fn, 4,
                          C_SP, C_T, C_O, C_SP, C_SP, C_SP, C_SP, C_SP, C_SP, C_SP, C_SP));
            col = over_di(col, c_txt, num_cov(ux, uy, tx + 9.0f*adv, by, fn, b2));
        } else if (k == 2) {
            col = over_di(col, c_ttl, txt_cov(ux, uy, tx, ty, fn, 7,
                          C_S, C_H, C_A, C_D, C_O, C_W, C_S, C_SP, C_SP, C_SP, C_SP));
            col = over_di(col, c_txt, txt_cov(ux, uy, tx, by, fn, 6,
                          C_B, C_E, C_L, C_O, C_W, C_SP, C_SP, C_SP, C_SP, C_SP, C_SP));
            col = over_di(col, c_txt, num_cov(ux, uy, tx + 6.0f*adv, by, fn, b1));
        } else {
            col = over_di(col, c_ttl, txt_cov(ux, uy, tx, ty, fn, 8,
                          C_N, C_O, C_T, C_SP, C_S, C_K, C_I, C_N, C_SP, C_SP, C_SP));
            col = over_di(col, c_txt, txt_cov(ux, uy, tx, by, fn, 9,
                          C_U, C_N, C_T, C_O, C_U, C_C, C_H, C_E, C_D, C_SP, C_SP));
        }
    }
    
    col = over_di(col, c_rul, cov_rect(ux, uy, 20.0f*s, 540.0f*s, PW - 20.0f*s,
                  540.0f*s + _fmaxf(1.6f*s, 1.0f), aa) * 0.55f);
    col = over_di(col, c_txt, txt_cov(ux, uy, 20.0f*s, 558.0f*s, fn, 11,
                  C_S, C_T, C_O, C_P, C_S, C_SP, C_F, C_R, C_O, C_M, C_SP));
    col = over_di(col, c_txt, txt_cov(ux, uy, 20.0f*s + 11.0f*adv, 558.0f*s, fn, 8,
                  C_D1, C_D8, C_PCT, C_SP, C_G, C_R, C_E, C_Y, C_SP, C_SP, C_SP));
    return col;
}








__DEVICE__ int ovl_glyph_bits(int id) {
    if (id == 0) return 31599;
    if (id == 1) return 29850;
    if (id == 2) return 29671;
    if (id == 3) return 31207;
    if (id == 4) return 18925;
    if (id == 5) return 31183;
    if (id == 6) return 31695;
    if (id == 7) return 9383;
    if (id == 8) return 31727;
    if (id == 9) return 31215;
    if (id == 10) return 1488;
    if (id == 11) return 448;
    if (id == 12) return 8192;
    if (id == 13) return 23277;
    if (id == 15) return 21157;   
    
    
    
    if (id == 16) return 9367;    
    if (id == 17) return 29391;   
    if (id == 18) return 23549;   
    if (id == 19) return 4843;    
    if (id == 20) return 29847;   
    if (id == 21) return 23403;   
    return 0;
}

__DEVICE__ float ovl_glyph_cov(float px, float py, float gx0, float gy0, float sf, int id) {
    int bits = ovl_glyph_bits(id);
    if (bits == 0) return 0.0f;
    float fx = (px - gx0) / sf;
    float fy = (py - gy0) / sf;
    if (fx < 0.0f || fx >= 3.0f || fy < 0.0f || fy >= 5.0f) return 0.0f;
    int cx = (int)fx;
    int cy = (int)fy;
    return (float)((bits >> (cy * 3 + cx)) & 1);
}




__DEVICE__ float ovl_rrect_sdf(float px, float py, float cx, float cy, float hx, float hy, float r) {
    float qx = _fabs(px - cx) - (hx - r);
    float qy = _fabs(py - cy) - (hy - r);
    float ax = _fmaxf(qx, 0.0f);
    float ay = _fmaxf(qy, 0.0f);
    return _sqrtf(ax * ax + ay * ay) + _fminf(_fmaxf(qx, qy), 0.0f) - r;
}


__DEVICE__ float ovl_cov(float d) { return _clampf(0.5f - d, 0.0f, 1.0f); }





__DEVICE__ float ovl_mix(float x, float t, float a) {
    return (a >= 1.0f) ? t : (x + (t - x) * a);
}

__DEVICE__ float ovl_ss(float e0, float e1, float x) {
    float t = _clampf((x - e0) / (e1 - e0), 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}







__DEVICE__ int fc_zone_of(float s) {
    return (int)clampf(_floorf(s + 0.5f), -7.0f, 7.0f);
}
__DEVICE__ float3 fc_zone_color(int z) {
    float3 c;
    if      (z >=  7) c = make_float3(1.00f, 1.00f, 1.00f);   
    else if (z ==  6) c = make_float3(1.00f, 0.55f, 0.80f);   
    else if (z ==  5) c = make_float3(0.92f, 0.18f, 0.14f);   
    else if (z ==  4) c = make_float3(1.00f, 0.45f, 0.08f);   
    else if (z ==  3) c = make_float3(1.00f, 0.72f, 0.10f);   
    else if (z ==  2) c = make_float3(1.00f, 0.93f, 0.22f);   
    else if (z ==  1) c = make_float3(0.72f, 0.90f, 0.32f);   
    else if (z ==  0) c = make_float3(0.50f, 0.50f, 0.50f);   
    else if (z == -1) c = make_float3(0.18f, 0.62f, 0.32f);   
    else if (z == -2) c = make_float3(0.06f, 0.70f, 0.68f);   
    else if (z == -3) c = make_float3(0.08f, 0.60f, 0.95f);   
    else if (z == -4) c = make_float3(0.10f, 0.33f, 1.00f);   
    else if (z == -5) c = make_float3(0.26f, 0.16f, 0.82f);   
    else if (z == -6) c = make_float3(0.40f, 0.08f, 0.58f);   
    else              c = make_float3(0.20f, 0.00f, 0.28f);   
    return make_float3(spowf(c.x, 2.4f), spowf(c.y, 2.4f), spowf(c.z, 2.4f));
}









#define ok_p3_to_lms make_float3x3(make_float3(0.4813799217f, 0.4621183052f, 0.0565017731f), make_float3(0.2288319819f, 0.6532167902f, 0.1179512279f), make_float3(0.0839457719f, 0.2241652676f, 0.6918889605f))
#define ok_lms_to_p3 make_float3x3(make_float3(3.1277684194f, -2.2571351293f, 0.1293667099f), make_float3(-1.0910090639f, 2.4133317298f, -0.3223226660f), make_float3(-0.0260108145f, -0.5080413513f, 1.5340521659f))
#define ok_rec709_to_lms make_float3x3(make_float3(0.4122215303f, 0.5363324835f, 0.0514459862f), make_float3(0.2119035465f, 0.6806995152f, 0.1073969383f), make_float3(0.0883024866f, 0.2817188412f, 0.6299786721f))
#define ok_lms_to_rec709 make_float3x3(make_float3(4.0767411527f, -3.3077109761f, 0.2309698234f), make_float3(-1.2684381910f, 2.6097575508f, -0.3413193598f), make_float3(-0.0041960844f, -0.7034186848f, 1.7076147691f))

__DEVICE__ float3 ok_rgb_to_lab(float3 c, dctl_float3x3 to_lms) {
  float3 l = vdot(to_lms, c);
  l = make_float3(_cbrtf(l.x), _cbrtf(l.y), _cbrtf(l.z));
  return make_float3(0.2104542553f*l.x + 0.7936177850f*l.y - 0.0040720468f*l.z,
                     1.9779984951f*l.x - 2.4285922050f*l.y + 0.4505937099f*l.z,
                     0.0259040371f*l.x + 0.7827717662f*l.y - 0.8086757660f*l.z);
}
__DEVICE__ float3 ok_lab_to_rgb(float3 lab, dctl_float3x3 from_lms) {
  float l = lab.x + 0.3963377774f*lab.y + 0.2158037573f*lab.z;
  float m = lab.x - 0.1055613458f*lab.y - 0.0638541728f*lab.z;
  float s = lab.x - 0.0894841775f*lab.y - 1.2914855480f*lab.z;
  return vdot(from_lms, make_float3(l*l*l, m*m*m, s*s*s));
}




















#define SKL_A 1.0f
#define SKL_B1 -0.75f
#define SKL_B2 1.25f
#define SKL_T 1.5f
#define SKL_K 4.2f



__DEVICE__ float2 skin_dev(float3 c709) {
  const float A0 = -0.012061f, B0 = 0.014794f;
  const float rac = 0.73728f, rbc = 0.67559f;     
  const float3 pq = skchk_probe(c709);
  const float Ln = _fmaxf(pq.z, 1.0e-4f);
  const float an = pq.x/Ln - A0, bn = pq.y/Ln - B0;
  const float uc = an*rac + bn*rbc, vc = bn*rac - an*rbc;
  const float nc = _sqrtf(uc*uc + vc*vc);
  const float phi = _atan2f(vc, uc);
  
  
  
  
  
  
  
  
  
  const float3 klab = ovl_oklab(c709);
  const float kC = _sqrtf(klab.y*klab.y + klab.z*klab.z);
  const float cr = kC/_fmaxf(klab.x, 1.0e-4f);
  float w = smootherstep(0.015f, 0.05f, cr)*(1.0f - smootherstep(0.24f, 0.34f, cr));
  w *= smootherstep(0.004f, 0.020f, fmaxf3(c709));
  
  
  
  
  
  
  
  
  
  w *= phi >= 0.0f ? 1.0f - smootherstep(0.2094f, 0.5236f, phi)
                   : 1.0f - smootherstep(0.2618f, 0.7854f, -phi);
  return make_float2(phi, w);
}

__DEVICE__ float3 skin_line(float3 rgb, int p3, float k, float wsp) {
  const dctl_float3x3 to_lms = p3 ? ok_p3_to_lms : ok_rec709_to_lms;
  const dctl_float3x3 from_lms = p3 ? ok_lms_to_p3 : ok_lms_to_rec709;
  const float3 c709 = p3 ? vdot(matrix_p3_to_rec709_d65, rgb) : rgb;
  const float2 d0 = skin_dev(c709);
  
  
  
  
  
  const float3 sl_lab = ovl_oklab(c709);
  const float sl_cr = _sqrtf(sl_lab.y*sl_lab.y + sl_lab.z*sl_lab.z)/_fmaxf(sl_lab.x, 1.0e-4f);
  const float sl_g = smootherstep(0.015f, 0.05f, sl_cr)*(1.0f - smootherstep(0.24f, 0.34f, sl_cr))
                   * smootherstep(0.004f, 0.020f, fmaxf3(c709));
  
  
  
  const float wm = _clampf(wsp, 0.0f, 1.0f);
  const float kw = k*(1.0f - (1.0f - wm)*(1.0f - wm))*sl_g;
  if (kw <= 0.0f) return rgb;
  
  const float3 yw = p3 ? make_float3(0.228974640369f, 0.691738605499f, 0.079286918044f)
                       : make_float3(0.212639078498f, 0.715168714523f, 0.072192311287f);
  const float Y0 = yw.x*rgb.x + yw.y*rgb.y + yw.z*rgb.z;
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  const float sl_l0 = 0.44f, sl_l1 = 0.87f;
  const float sl_b = 1.0f - smootherstep(sl_l0, sl_l1, _fabs(d0.x));
  const float target = d0.x - kw*d0.x*sl_b;
  float3 c = rgb;
  for (int it = 0; it < 3; ++it) {
    const float cur = it == 0 ? d0.x : skin_dev(p3 ? vdot(matrix_p3_to_rec709_d65, c) : c).x;
    const float dh = target - cur;
    const float3 lab = ok_rgb_to_lab(c, to_lms);
    const float cs = _cosf(dh), sn = _sinf(dh);
    c = ok_lab_to_rgb(make_float3(lab.x, lab.y*cs - lab.z*sn, lab.y*sn + lab.z*cs), from_lms);
  }
  
  const float Y1 = yw.x*c.x + yw.y*c.y + yw.z*c.z;
  if (Y1 > 1.0e-9f) c = c*(Y0/Y1);
  return c;
}











typedef struct { float3 r; float tsn; float pt; float sh; float3 crv; float y0; } ts_out;
__DEVICE__ ts_out ts_core(float3 rgb, float3 crv_val, int crv_on,
                          float pt_r, float pt_g, float pt_b,
                          float Lg, float con, float shc, float toe, float off,
                          float hcon, float hcon_pv, float hcon_st,
                          float lcon, float lcon_w, float lcon_pc,
                          float Lp, float gb, float pt_hdr) {
  const float ts_x1 = _powf(2.0f, 6.0f*shc + 4.0f);
  const float ts_y1 = Lp/100.0f;
  const float ts_x0 = 0.18f + off;
  const float ts_y0 = Lg/100.0f*(1.0f + gb*_log2f(ts_y1));
  const float ts_s0 = compress_toe_quadratic(ts_y0, toe, 1);
  const float ts_s10 = ts_x0*(_powf(ts_s0, -1.0f/con) - 1.0f);
  const float ts_m1 = ts_y1/_powf(ts_x1/(ts_x1 + ts_s10), con);
  const float ts_m2 = compress_toe_quadratic(ts_m1, toe, 1);
  const float ts_s = ts_x0*(_powf(ts_s0/ts_m2, -1.0f/con) - 1.0f);
  const float pt_cmp_Lf = pt_hdr*_fminf(1.0f, (Lp - 100.0f)/900.0f);
  const float s_Lp100 = ts_x0*(_powf((Lg/100.0f), -1.0f/con) - 1.0f);
  const float ts_s1 = ts_s*pt_cmp_Lf + s_Lp100*(1.0f - pt_cmp_Lf);

  rgb += off;
  float sh_fl = off;
  if (crv_on) crv_val += off;
  {
    float mcon_m = _powf(2.0f, -lcon);
    float mcon_w = lcon_w/4.0f;
    mcon_w *= mcon_w;
    const float mcon_cnst_sc = compress_toe_cubic(ts_x0, mcon_m, mcon_w, 1)/ts_x0;
    rgb *= mcon_cnst_sc;
    sh_fl *= mcon_cnst_sc;
    sh_fl = sh_fl*(sh_fl*sh_fl + mcon_m*mcon_w)/(sh_fl*sh_fl + mcon_w);
    float mcon_nm = hypotf3(clampminf3(rgb, 0.0f))/SQRT3;
    float mcon_sc = (mcon_nm*mcon_nm + mcon_m*mcon_w)/(mcon_nm*mcon_nm + mcon_w);
    if (lcon_pc > 0.0f) {
      float3 mcon_rgb = rgb;
      mcon_rgb.x = compress_toe_cubic(rgb.x, mcon_m, mcon_w, 0);
      mcon_rgb.y = compress_toe_cubic(rgb.y, mcon_m, mcon_w, 0);
      mcon_rgb.z = compress_toe_cubic(rgb.z, mcon_m, mcon_w, 0);
      float mcon_mx = fmaxf3(rgb);
      float mcon_mn = fminf3(rgb);
      float mcon_ch = clampf(1.0f - sdivf(mcon_mn, mcon_mx), 0.0, 1.0);
      mcon_ch = _powf(mcon_ch, 4.0f*lcon_pc);
      rgb = mcon_sc*rgb*mcon_ch + mcon_rgb*(1.0f - mcon_ch);
    }
    else rgb = mcon_sc*rgb;
    if (crv_on) {
      crv_val *= mcon_cnst_sc;
      crv_val = crv_val*(crv_val*crv_val + mcon_m*mcon_w)/(crv_val*crv_val + mcon_w);
    }
  }
  float tsn = hypotf3(clampminf3(rgb, 0.0f))/SQRT3;
  if (crv_on) crv_val = clampminf3(crv_val, 0.0f);
  float ts_pt = _sqrtf(_fmaxf(0.0f, rgb.x*rgb.x*pt_r + rgb.y*rgb.y*pt_g + rgb.z*rgb.z*pt_b));
  rgb = sdivf3f(clampminf3(rgb, -2.0f), tsn);
  {
    float hcon_p = _powf(2.0f, hcon);
    tsn = contrast_high(tsn, hcon_p, hcon_pv, hcon_st, 0);
    ts_pt = contrast_high(ts_pt, hcon_p, hcon_pv, hcon_st, 0);
    sh_fl = contrast_high(sh_fl, hcon_p, hcon_pv, hcon_st, 0);
    if (crv_on) crv_val = make_float3(contrast_high(crv_val.x, hcon_p, hcon_pv, hcon_st, 0),
                                      contrast_high(crv_val.y, hcon_p, hcon_pv, hcon_st, 0),
                                      contrast_high(crv_val.z, hcon_p, hcon_pv, hcon_st, 0));
  }
  tsn = compress_hyperbolic_power(tsn, ts_s, con);
  ts_pt = compress_hyperbolic_power(ts_pt, ts_s1, con);
  sh_fl = compress_hyperbolic_power(sh_fl, ts_s, con);
  if (crv_on) crv_val = make_float3(compress_hyperbolic_power(crv_val.x, ts_s, con),
                                    compress_hyperbolic_power(crv_val.y, ts_s, con),
                                    compress_hyperbolic_power(crv_val.z, ts_s, con));
  ts_out o;
  o.r = rgb;
  o.tsn = compress_toe_quadratic(tsn*ts_m2, toe, 0);
  o.pt = ts_pt;
  o.sh = compress_toe_quadratic(sh_fl*ts_m2, toe, 0);
  o.crv = crv_on ? make_float3(compress_toe_quadratic(crv_val.x*ts_m2, toe, 0),
                               compress_toe_quadratic(crv_val.y*ts_m2, toe, 0),
                               compress_toe_quadratic(crv_val.z*ts_m2, toe, 0)) : crv_val;
  o.y0 = ts_y0;
  return o;
}


__DEVICE__ float ts_mix(float a, float b, float k) {
  const float ea = spowf(_fmaxf(a, 0.0f), 1.0f/2.4f), eb = spowf(_fmaxf(b, 0.0f), 1.0f/2.4f);
  return spowf(ea + (eb - ea)*k, 2.4f);
}























































__DEVICE__ float skn_smin(float a, float b, float k) {
    float h = _clampf(0.5f + 0.5f * (b - a) / _fmaxf(k, 1e-6f), 0.0f, 1.0f);
    return b + (a - b) * h - k * h * (1.0f - h);
}
__DEVICE__ float skn_smax(float a, float b, float k) { return -skn_smin(-a, -b, k); }
__DEVICE__ float skn_sramp(float x, float k) { return 0.5f * (x + _sqrtf(x * x + k * k)); }
__DEVICE__ int skn_iround(float x) { return (int)(x >= 0.0f ? x + 0.5f : x - 0.5f); }






__DEVICE__ float skn_hash(float x, float y) {
    unsigned int h = (unsigned int)((int)x) * 1664525u + (unsigned int)((int)y) * 1013904223u + 12345u;
    h ^= h >> 16; h *= 0x7feb352du; h ^= h >> 15; h *= 0x846ca68bu; h ^= h >> 16;
    return (float)(h & 0x00ffffffu) * 5.9604645e-08f;
}

__DEVICE__ float skn_lin_to_di(float x) {
    return x > 0.00262409f ? (_log2f(x + 0.0075f) + 7.0f) * 0.07329248f : x * 10.44426855f;
}
__DEVICE__ float skn_di_to_lin(float x) {
    return x > 0.02740668f ? _exp2f(x / 0.07329248f - 7.0f) - 0.0075f : x / 10.44426855f;
}
__DEVICE__ float3 skn_lin3_to_di(float3 c) { return make_float3(skn_lin_to_di(c.x), skn_lin_to_di(c.y), skn_lin_to_di(c.z)); }
__DEVICE__ float3 skn_di3_to_lin(float3 c) { return make_float3(skn_di_to_lin(c.x), skn_di_to_lin(c.y), skn_di_to_lin(c.z)); }


__DEVICE__ float3 skn_lms_lin(float3 lin) {
    float ax =  1.1009131f*lin.x + 0.0048971f*lin.y - 0.1058164f*lin.z;
    float ay = -0.0231801f*lin.x + 1.3045791f*lin.y - 0.2813965f*lin.z;
    float az = -0.0850872f*lin.x - 0.1277640f*lin.y + 1.2128511f*lin.z;
    float lms_l = 0.6353221533f*ax + 0.3573570174f*ay + 0.0032861118f*az;
    float lms_m = 0.2731137454f*ax + 0.6363240167f*ay + 0.0922688645f*az;
    float lms_s = 0.1013864481f*ax + 0.1881271185f*ay + 0.6580679318f*az;
    return make_float3(_powf(_fmaxf(lms_l, 1e-10f), 0.333333f),
                       _powf(_fmaxf(lms_m, 1e-10f), 0.333333f),
                       _powf(_fmaxf(lms_s, 1e-10f), 0.333333f));
}

__DEVICE__ float3 skn_probe_lms(float3 q) {
    return make_float3(1.9779984951f*q.x - 2.4285922050f*q.y + 0.4505937099f*q.z,
                       0.0259040371f*q.x + 0.7827717662f*q.y - 0.8086757660f*q.z,
                       (q.x + q.y + q.z) * 0.335412f);
}



__DEVICE__ float skn_qualify(float a_, float bv, float Lp, float V,
                             float hue0, float tilt, float hwP, float hwN,
                             float cLo, float cHi, float cwLo, float cwHi,
                             float lLo, float lHi, float lwLo, float lwHi,
                             float dsc, float sfw, float rec)
{
    float C  = _sqrtf(_fmaxf(a_*a_ + bv*bv, 0.0f));
    float Lf = skn_smax(Lp, 0.20f, 0.05f);
    float Crel = C / _fmaxf(Lf, 1e-6f);
    float ang = (hue0 + tilt * 40.0f * _clampf(Lp - 0.62f, -0.45f, 0.45f)) * 0.01745329252f;
    float cs = _cosf(ang), sn = _sinf(ang);
    float u  =  a_*cs + bv*sn;
    float v  = -a_*sn + bv*cs;
    float den = _sqrtf(u*u + v*v + 1.0e-4f);
    float un = u / den, vn = v / den;
    float dch_ = _sqrtf(_fmaxf((un-1.0f)*(un-1.0f) + vn*vn, 0.0f));
    float side = smootherstep(-0.18f, 0.18f, vn);
    float hwe  = hwN + (hwP - hwN) * side;
    float d_h  = dch_ / _fmaxf(hwe, 1e-4f);
    d_h = d_h * (1.0f - rec * (1.0f - smootherstep(0.045f, 0.130f, Crel)));
    float d_c  = skn_sramp(skn_smax((cLo - Crel)/cwLo, (Crel - cHi)/cwHi, 0.12f), 0.08f);
    float d_l  = skn_sramp(skn_smax((lLo - V)/lwLo, (V - lHi)/lwHi, 0.12f), 0.08f);
    float d = _sqrtf(d_h*d_h + d_c*d_c + d_l*d_l) * dsc;
    float m = 1.0f - smootherstep(1.0f, 1.0f + sfw, d);
    float g_k = 1.0f - 0.55f * rec;
    m *= smootherstep(0.024f * g_k, 0.044f * g_k, Crel);
    return m;
}





__DEVICE__ float3 skn_tap(float3 code, int tf, dctl_float3x3 to_dwg,
                          float hue0, float tilt, float hwP, float hwN,
                          float cLo, float cHi, float cwLo, float cwHi,
                          float lLo, float lHi, float lwLo, float lwHi,
                          float dsc, float sfw, float rec, float3 gc) {
    const float3 lin = vdot(to_dwg, linearize(code, tf));
    const float3 lq = skn_lms_lin(lin);
    const float3 pq = skn_probe_lms(make_float3(lq.x / gc.x, lq.y / gc.y, lq.z / gc.z));
    const float V = skn_lin_to_di(_fmaxf(lin.x, _fmaxf(lin.y, lin.z)));
    const float m = skn_qualify(pq.x, pq.y, pq.z, V, hue0, tilt, hwP, hwN,
                                cLo, cHi, cwLo, cwHi, lLo, lHi, lwLo, lwHi, dsc, sfw, rec);
    const float Y = 0.274118483067f*lin.x + 0.873631775379f*lin.y - 0.147750422359f*lin.z;
    
  
  
  
  
  
  const float Yc = _fmaxf(Y, 0.0009765625f);
  const float qr = _floorf(_clampf(lin.x / Yc, 0.0f, 3.999f) * 1024.0f + 0.5f);
  const float qb = _floorf(_clampf(lin.z / Yc, 0.0f, 3.999f) * 1024.0f + 0.5f);
  return make_float3(m, _log2f(Yc), qr * 4096.0f + qb);
}



__DEVICE__ float3 skn_tapc(float3 code, int tf, dctl_float3x3 to_dwg) {
    return vdot(to_dwg, linearize(code, tf));
}






__DEVICE__ float skn_msrc(__TEXTURE__ t, int x, int y, float m) {
#if defined(NODEONE_MATTE)
    return nodeone_mkey(t, x, y, m);
#else
    return m;
#endif
}
__DEVICE__ float3 skn_tapk(__TEXTURE__ t, int x, int y, float3 v) {
    return make_float3(skn_msrc(t, x, y, v.x), v.y, v.z);
}




















#define SKN_EDGE_K 2.0f
#define SKN_CB_X 64
#define SKN_CB_Y 36
__DEVICE__ int skn_cast_step(int H) {
    const int s = (int)((float)H * 0.0037037037f + 0.5f);   
    return s < 1 ? 1 : s;
}

__DEVICE__ float3 skn_cast_l(float3 lin) {
    return make_float3(0.693672188f*lin.x + 0.4707928356f*lin.y - 0.1644650236f*lin.z,
                       0.2775998182f*lin.x + 0.8182874195f*lin.y - 0.0958872377f*lin.z,
                       0.0540995344f*lin.x + 0.1707988746f*lin.y + 0.775101591f*lin.z);
}


__DEVICE__ float skn_cast_w(float3 lin, float3 l) {
    const float m = (l.x + l.y + l.z) * 0.33333333f;
    if (!(m > 1.0e-6f) || !(m < 1.0e6f)) return 0.0f;
    const float im = 1.0f / m;
    const float nx = l.x*im - 1.0f, ny = l.y*im - 1.0f, nz = l.z*im - 1.0f;
    const float nl = _sqrtf(nx*nx + ny*ny + nz*nz);
    const float wL = smootherstep(0.01f, 0.05f, m) * (1.0f - smootherstep(0.60f, 0.90f, m));
    
    
    
    const float wC = 1.0f - smootherstep(0.06f, 0.16f, nl);
    if (!(wL * wC > 0.0f)) return 0.0f;
    const float3 td = skn_lin3_to_di(lin);
    const float tm = (td.x + td.y + td.z) * 0.3333333f;
    const float it = 1.0f / _fmaxf(tm, 1.0e-4f);
    const float dx = td.x*it - 1.0f, dy = td.y*it - 1.0f, dz = td.z*it - 1.0f;
    const float dl = _sqrtf(_fmaxf(dx*dx + dy*dy + dz*dz, 0.0f));
    const float cs = (dx * 0.767883f - dy * 0.143595f - dz * 0.624289f) / _fmaxf(dl, 1.0e-6f);
    const float veto = smootherstep(0.955f, 0.980f, cs) * smootherstep(0.060f, 0.090f, dl);
    const float w = wL * wC * (1.0f - veto);
    return w > 0.0f ? w : 0.0f;
}

__DEVICE__ float3 skn_cast_block(__TEXTURE__ tR, __TEXTURE__ tG, __TEXTURE__ tB, int W, int H,
                                 int tf, dctl_float3x3 to_dwg, int bx, int by, int what) {
    const int st = skn_cast_step(H);
    const int ni = (W + st - 1) / st, nj = (H + st - 1) / st;
    const int i0 = bx * ni / SKN_CB_X, i1 = (bx + 1) * ni / SKN_CB_X;
    const int j0 = by * nj / SKN_CB_Y, j1 = (by + 1) * nj / SKN_CB_Y;
    float ax = 0.0f, ay = 0.0f, az = 0.0f, sw = 0.0f;
    for (int j = j0; j < j1; ++j) {
        const int y = j * st;
        for (int i = i0; i < i1; ++i) {
            const int x = i * st;
            const float3 lin = vdot(to_dwg, linearize(make_float3(_tex2D(tR, x, y), _tex2D(tG, x, y), _tex2D(tB, x, y)), tf));
            const float3 l = skn_cast_l(lin);
            const float w = skn_cast_w(lin, l);
            if (w > 0.0f) { ax += w*l.x; ay += w*l.y; az += w*l.z; sw += w; }
        }
    }
    if (what) return make_float3(sw, (float)((i1 - i0) * (j1 - j0)), 0.0f);
    return make_float3(ax, ay, az);
}

__DEVICE__ float3 skn_cast_gc(float3 acc, float sw, float n) {
    if (!(sw > 1.0e-6f)) return make_float3(1.0f, 1.0f, 1.0f);
    const float mx = acc.x / sw, my = acc.y / sw, mz = acc.z / sw;
    const float a = (mx + my + mz) * 0.33333333f;
    if (!(a > 1.0e-8f)) return make_float3(1.0f, 1.0f, 1.0f);
    const float conf = smootherstep(0.02f, 0.10f, sw / _fmaxf(n, 1.0f));
    const float gx = _clampf(1.0f + (mx / a - 1.0f) * conf, 0.75f, 1.33f);
    const float gy = _clampf(1.0f + (my / a - 1.0f) * conf, 0.75f, 1.33f);
    const float gz = _clampf(1.0f + (mz / a - 1.0f) * conf, 0.75f, 1.33f);
    return make_float3(_powf(gx, 0.33333333f), _powf(gy, 0.33333333f), _powf(gz, 0.33333333f));
}

__DEVICE__ float3 skn_cast_full(__TEXTURE__ tR, __TEXTURE__ tG, __TEXTURE__ tB, int W, int H, int tf, dctl_float3x3 to_dwg) {
    float3 acc = make_float3(0.0f, 0.0f, 0.0f);
    float sw = 0.0f, n = 0.0f;
    for (int by = 0; by < SKN_CB_Y; ++by)
        for (int bx = 0; bx < SKN_CB_X; ++bx) {
            const float3 a = skn_cast_block(tR, tG, tB, W, H, tf, to_dwg, bx, by, 0);
            const float3 c = skn_cast_block(tR, tG, tB, W, H, tf, to_dwg, bx, by, 1);
            acc = make_float3(acc.x + a.x, acc.y + a.y, acc.z + a.z);
            sw += c.x; n += c.y;
        }
    return skn_cast_gc(acc, sw, n);
}


__DEVICE__ float3 skn_cast_sparse(__TEXTURE__ tR, __TEXTURE__ tG, __TEXTURE__ tB, int W, int H, int tf, dctl_float3x3 to_dwg) {
    float ax = 0.0f, ay = 0.0f, az = 0.0f, sw = 0.0f;
    for (int j = 0; j < 9; ++j)
        for (int i = 0; i < 16; ++i) {
            const int x = (int)(((float)i + 0.5f) * 0.0625f * (float)(W - 1));
            const int y = (int)(((float)j + 0.5f) * 0.1111111f * (float)(H - 1));
            const float3 lin = vdot(to_dwg, linearize(make_float3(_tex2D(tR, x, y), _tex2D(tG, x, y), _tex2D(tB, x, y)), tf));
            const float3 l = skn_cast_l(lin);
            const float w = skn_cast_w(lin, l);
            if (w > 0.0f) { ax += w*l.x; ay += w*l.y; az += w*l.z; sw += w; }
        }
    return skn_cast_gc(make_float3(ax, ay, az), sw, 144.0f);
}
#ifdef __METAL_VERSION__
#ifdef NODEONE_SKIN_PREPASS

__DEVICE__ float3 skn_cast_from_surv(__TEXTURE__ tR) {
    float3 acc = make_float3(0.0f, 0.0f, 0.0f);
    float sw = 0.0f, n = 0.0f;
    for (int by = 0; by < SKN_CB_Y; ++by)
        for (int bx = 0; bx < SKN_CB_X; ++bx) {
            const int k = 2 * (by * SKN_CB_X + bx);
            const float3 a = nodeone_surv_get(tR, k);
            const float3 c = nodeone_surv_get(tR, k + 1);
            acc = make_float3(acc.x + a.x, acc.y + a.y, acc.z + a.z);
            sw += c.x; n += c.y;
        }
    return skn_cast_gc(acc, sw, n);
}
#endif
#endif





#ifdef NODEONE_SKIN_FEAT
#define SKN_TAP_AT(xx, yy) nodeone_skin_feat(tR, (xx), (yy), 0)
#else
#define SKN_TAP_AT(xx, yy) skn_tapk(tR, (xx), (yy), skn_tap(make_float3(_tex2D(tR, (xx), (yy)), _tex2D(tG, (xx), (yy)), _tex2D(tB, (xx), (yy))), \
                                   tf, to_dwg, hue0, tilt, hwP, hwN, cLo, cHi, cwLo, cwHi, lLo, lHi, lwLo, lwHi, dsc, sfw, rec, gc))
#endif
#if defined(NODEONE_SKIN_FEAT) && NODEONE_SKIN_FEAT >= 2
#define SKN_TAPC_AT(xx, yy) nodeone_skin_feat(tR, (xx), (yy), 1)
#else
#define SKN_TAPC_AT(xx, yy) skn_tapc(make_float3(_tex2D(tR, (xx), (yy)), _tex2D(tG, (xx), (yy)), _tex2D(tB, (xx), (yy))), tf, to_dwg)
#endif
#if defined(NODEONE_SKIN_FEAT) && NODEONE_SKIN_FEAT >= 3

#define SKN_LIGHT_AT(gx, gy) nodeone_skin_feat(tR, (gx) / S, (gy) / S, 2)
#else
#define SKN_LIGHT_AT(gx, gy) skn_light_at(tR, tG, tB, (gx), (gy), W, H, tf, to_dwg, hue0, tilt, hwP, hwN, \
                                          cLo, cHi, cwLo, cwHi, lLo, lHi, lwLo, lwHi, dsc, sfw, rec, gc, edg)
#endif


__DEVICE__ int skn_lstep(int H) {
    const int s = (int)((float)H * 0.000925926f * 2.0f + 0.5f);
    return s < 1 ? 1 : s;
}

#define SKN_LSOFT 3.0f   











__DEVICE__ float skn_okL(float3 c) {
    const float x = 0.70062239f*c.x + 0.14877482f*c.y + 0.10105872f*c.z;
    const float y = 0.27411851f*c.x + 0.87363190f*c.y - 0.14775041f*c.z;
    const float z = -0.09896291f*c.x - 0.13789533f*c.y + 1.32591599f*c.z;
    const float l = _powf(_fmaxf(0.8189330101f*x + 0.3618667424f*y - 0.1288597137f*z, 1.0e-9f), 0.33333333f);
    const float m = _powf(_fmaxf(0.0329845436f*x + 0.9293118715f*y + 0.0361456387f*z, 1.0e-9f), 0.33333333f);
    const float s = _powf(_fmaxf(0.0482003018f*x + 0.2643662691f*y + 0.6338517070f*z, 1.0e-9f), 0.33333333f);
    return 0.2104542553f*l + 0.7936177850f*m - 0.0040720468f*s;
}



__DEVICE__ float skn_ew(float d, float ek) {
    const float q = 1.0f + 0.56f * ek * d * d;
    return 1.0f / (q * q);
}

__DEVICE__ float skn_ewr(float u, float ek) {
    const float q = 1.0f + 4.66f * ek * u * u;
    return 1.0f / (q * q);
}




__DEVICE__ float skn_kR(float sft, int H) {
    return (1.20f + _powf(sft, 1.40f) * 24.00f) * (_fmaxf((float)H, 1.0f) * 0.000925926f);
}
__DEVICE__ int skn_kstep(float R, int H) {
    const int S = skn_lstep(H);
    return (S > 1 && R >= 3.0f * (float)S) ? S : 1;
}
__DEVICE__ float skn_kup(float3 k00, float3 k10, float3 k01, float3 k11, float yp, float fx, float fy, float ek) {
    const float b00 = (1.0f - fx)*(1.0f - fy), b10 = fx*(1.0f - fy), b01 = (1.0f - fx)*fy, b11 = fx*fy;
    const float w00 = b00*(skn_ew(yp - k00.y, ek) + 1.0e-4f), w10 = b10*(skn_ew(yp - k10.y, ek) + 1.0e-4f);
    const float w01 = b01*(skn_ew(yp - k01.y, ek) + 1.0e-4f), w11 = b11*(skn_ew(yp - k11.y, ek) + 1.0e-4f);
    const float sw = w00 + w10 + w01 + w11;
    return _clampf((w00*k00.x + w10*k10.x + w01*k01.x + w11*k11.x) / _fmaxf(sw, 1.0e-12f), 0.0f, 1.0f);
}
__DEVICE__ float3 skn_light_at(__TEXTURE__ tR, __TEXTURE__ tG, __TEXTURE__ tB, int GX, int GY, int W, int H,
                               int tf, dctl_float3x3 to_dwg,
                               float hue0, float tilt, float hwP, float hwN,
                               float cLo, float cHi, float cwLo, float cwHi,
                               float lLo, float lHi, float lwLo, float lwHi,
                               float dsc, float sfw, float rec, float3 gc, float edg)
{
    const float sc = _fmaxf((float)H, 1.0f) * 0.000925926f;
    const float Rz = 18.0f * sc;
    const float iRz2 = 2.2f / (Rz * Rz);
    
    
    
    
    const float ca = 0.95533649f, sa = 0.29552021f;            
    const float cb = 0.76952514f, sb = 0.63861652f;            
    const float e1x = ca,  e1y = sa,  e2x = -sa, e2y = ca;
    const float f1x = 0.70710678f*(e1x+e2x), f1y = 0.70710678f*(e1y+e2y);
    const float f2x = 0.70710678f*(e2x-e1x), f2y = 0.70710678f*(e2y-e1y);
    const float g1x = cb,  g1y = sb,  g2x = -sb, g2y = cb;
    const float h1x = 0.70710678f*(g1x+g2x), h1y = 0.70710678f*(g1y+g2y);
    const float h2x = 0.70710678f*(g2x-g1x), h2y = 0.70710678f*(g2y-g1y);
    float3 cs = SKN_TAPC_AT(GX, GY);
    float ws = 1.0f;
    
    
    
    const float ly0 = _fmaxf(0.274118483067f*cs.x + 0.873631775379f*cs.y - 0.147750422359f*cs.z, 0.0009765625f);
    const float ek = edg * SKN_EDGE_K;
    #define SKN_LTAP(FX, FY, WZ) {                                                \
        int _x = GX + skn_iround(FX); int _y = GY + skn_iround(FY);               \
        _x = _x < 0 ? 0 : (_x > W - 1 ? W - 1 : _x);                              \
        _y = _y < 0 ? 0 : (_y > H - 1 ? H - 1 : _y);                              \
        const float3 _c = SKN_TAPC_AT(_x, _y);                                    \
        const float _ys = _fmaxf(0.274118483067f*_c.x + 0.873631775379f*_c.y - 0.147750422359f*_c.z, 0.0009765625f); \
        const float _w = (WZ) * skn_ewr((_ys - ly0) / (_ys + ly0), ek);          \
        cs = cs + _c*_w; ws += _w; }
    #define SKN_LRING8(RD, X1,Y1,X2,Y2,X3,Y3,X4,Y4) { const float _r = (RD);      \
        const float _wz = _expf(-_r*_r*iRz2);                                     \
        SKN_LTAP( _r*(X1),  _r*(Y1), _wz) SKN_LTAP(-_r*(X1), -_r*(Y1), _wz)       \
        SKN_LTAP( _r*(X2),  _r*(Y2), _wz) SKN_LTAP(-_r*(X2), -_r*(Y2), _wz)       \
        SKN_LTAP( _r*(X3),  _r*(Y3), _wz) SKN_LTAP(-_r*(X3), -_r*(Y3), _wz)       \
        SKN_LTAP( _r*(X4),  _r*(Y4), _wz) SKN_LTAP(-_r*(X4), -_r*(Y4), _wz) }
    
    
    SKN_LRING8(0.16f*Rz, e1x,e1y, e2x,e2y, f1x,f1y, f2x,f2y)
    SKN_LRING8(0.32f*Rz, g1x,g1y, g2x,g2y, h1x,h1y, h2x,h2y)
    SKN_LRING8(0.48f*Rz, e1x,e1y, e2x,e2y, f1x,f1y, f2x,f2y)
    SKN_LRING8(0.64f*Rz, e1x,e1y, e2x,e2y, f1x,f1y, f2x,f2y)
    SKN_LRING8(0.64f*Rz, g1x,g1y, g2x,g2y, h1x,h1y, h2x,h2y)
    SKN_LRING8(0.80f*Rz, e1x,e1y, e2x,e2y, f1x,f1y, f2x,f2y)
    SKN_LRING8(0.80f*Rz, g1x,g1y, g2x,g2y, h1x,h1y, h2x,h2y)
    SKN_LRING8(0.96f*Rz, e1x,e1y, e2x,e2y, f1x,f1y, f2x,f2y)
    SKN_LRING8(0.96f*Rz, g1x,g1y, g2x,g2y, h1x,h1y, h2x,h2y)
    SKN_LRING8(1.12f*Rz, e1x,e1y, e2x,e2y, f1x,f1y, f2x,f2y)
    SKN_LRING8(1.12f*Rz, g1x,g1y, g2x,g2y, h1x,h1y, h2x,h2y)
    #undef SKN_LRING8
    #undef SKN_LTAP
    const float3 cb_ = cs*(1.0f/ws);
    const float3 lq = skn_lms_lin(cb_);
    const float3 pq = skn_probe_lms(make_float3(lq.x / gc.x, lq.y / gc.y, lq.z / gc.z));
    const float V = skn_lin_to_di(_fmaxf(cb_.x, _fmaxf(cb_.y, cb_.z)));
    const float q = skn_msrc(tR, GX, GY, skn_qualify(pq.x, pq.y, pq.z, V, hue0, tilt, hwP, hwN,
                                cLo, cHi, cwLo, cwHi, lLo, lHi, lwLo, lwHi, dsc, sfw + SKN_LSOFT, rec));
    const float Yb = 0.274118483067f*cb_.x + 0.873631775379f*cb_.y - 0.147750422359f*cb_.z;
    return make_float3(_log2f(_fmaxf(Yb, 0.0009765625f)), q, 0.0f);
}































__DEVICE__ float skn_kblur(__TEXTURE__ tR, __TEXTURE__ tG, __TEXTURE__ tB, int X, int Y, int W, int H,
                           int tf, dctl_float3x3 to_dwg, float R,
                           float hue0, float tilt, float hwP, float hwN,
                           float cLo, float cHi, float cwLo, float cwHi,
                           float lLo, float lHi, float lwLo, float lwHi,
                           float dsc, float sfw, float rec, float3 gc, float ek)
{
    const float sc = _fmaxf((float)H, 1.0f) * 0.000925926f;   
    
    
    
    
    const float ca = 0.95533649f, sa = 0.29552021f;            
    const float cb = 0.76952514f, sb = 0.63861652f;            
    const float e1x = ca,  e1y = sa,  e2x = -sa, e2y = ca;
    const float f1x = 0.70710678f*(e1x+e2x), f1y = 0.70710678f*(e1y+e2y);
    const float f2x = 0.70710678f*(e2x-e1x), f2y = 0.70710678f*(e2y-e1y);
    const float g1x = cb,  g1y = sb,  g2x = -sb, g2y = cb;
    const float h1x = 0.70710678f*(g1x+g2x), h1y = 0.70710678f*(g1y+g2y);
    const float h2x = 0.70710678f*(g2x-g1x), h2y = 0.70710678f*(g2y-g1y);

    float acc_m = 0.0f, sum_w = 0.0f;                          
    const float3 tc = SKN_TAP_AT(X, Y);
    acc_m += tc.x; sum_w += 1.0f;
    
    
    
    
    

    #define SKN_KTAP(FX, FY, WB) {                                                \
        int _x = X + skn_iround(FX); int _y = Y + skn_iround(FY);                 \
        _x = _x < 0 ? 0 : (_x > W - 1 ? W - 1 : _x);                              \
        _y = _y < 0 ? 0 : (_y > H - 1 ? H - 1 : _y);                              \
        const float3 _t = SKN_TAP_AT(_x, _y);                                     \
        const float _dl = _t.y - tc.y;                                            \
        const float _w = (WB) * skn_ew(_dl, ek);                                  \
        acc_m += _w*_t.x; sum_w += _w; }
    #define SKN_RING(RD, WB, X1,Y1,X2,Y2,X3,Y3,X4,Y4) { const float _r = (RD);       \
        SKN_KTAP( _r*(X1),  _r*(Y1), WB) SKN_KTAP(-_r*(X1), -_r*(Y1), WB)         \
        SKN_KTAP( _r*(X2),  _r*(Y2), WB) SKN_KTAP(-_r*(X2), -_r*(Y2), WB)         \
        SKN_KTAP( _r*(X3),  _r*(Y3), WB) SKN_KTAP(-_r*(X3), -_r*(Y3), WB)         \
        SKN_KTAP( _r*(X4),  _r*(Y4), WB) SKN_KTAP(-_r*(X4), -_r*(Y4), WB) }

    if (R < 1.8f * sc) {
        
        SKN_RING(1.0f, 0.42f, e1x,e1y, e2x,e2y, f1x,f1y, f2x,f2y)
    } else {
        
        
        
        
        
        
        SKN_RING(0.25f*R, 0.830f, e1x,e1y, e2x,e2y, f1x,f1y, f2x,f2y)
        SKN_RING(0.50f*R, 0.945f, g1x,g1y, g2x,g2y, h1x,h1y, h2x,h2y)
        SKN_RING(0.75f*R, 0.278f, e1x,e1y, e2x,e2y, f1x,f1y, f2x,f2y)
        SKN_RING(0.75f*R, 0.278f, g1x,g1y, g2x,g2y, h1x,h1y, h2x,h2y)
        SKN_RING(R,       0.100f, e1x,e1y, e2x,e2y, f1x,f1y, f2x,f2y)
        SKN_RING(R,       0.100f, g1x,g1y, g2x,g2y, h1x,h1y, h2x,h2y)
    }
    #undef SKN_RING
    #undef SKN_KTAP

    return _clampf(acc_m / _fmaxf(sum_w, 1e-6f), 0.0f, 1.0f);
}

__DEVICE__ float3 skn_key(__TEXTURE__ tR, __TEXTURE__ tG, __TEXTURE__ tB, int X, int Y, int W, int H,
                          int tf, dctl_float3x3 to_dwg, float sft,
                          float hue0, float tilt, float hwP, float hwN,
                          float cLo, float cHi, float cwLo, float cwHi,
                          float lLo, float lHi, float lwLo, float lwHi,
                          float dsc, float sfw, float rec, int need_l, float3 gc, float edg)
{
    const float R  = skn_kR(sft, H);
    const int   Sk = skn_kstep(R, H);
    const float ek = edg * SKN_EDGE_K;
    float m;
    int kgx0 = 0, kgy0 = 0, kgx1 = 0, kgy1 = 0;
    float kfx = 0.0f, kfy = 0.0f;
    if (Sk > 1) {
        const int lastX = ((W - 1) / Sk) * Sk, lastY = ((H - 1) / Sk) * Sk;
        kgx0 = (X / Sk) * Sk; kgy0 = (Y / Sk) * Sk;
        kgx1 = kgx0 + Sk > lastX ? lastX : kgx0 + Sk;
        kgy1 = kgy0 + Sk > lastY ? lastY : kgy0 + Sk;
        kfx = kgx1 > kgx0 ? (float)(X - kgx0) / (float)(kgx1 - kgx0) : 0.0f;
        kfy = kgy1 > kgy0 ? (float)(Y - kgy0) / (float)(kgy1 - kgy0) : 0.0f;
    }
#if defined(NODEONE_SKIN_FEAT) && !defined(NODEONE_SKIN_PREPASS)
    
    
    if (Sk == 1) m = nodeone_skin_feat(tR, X, Y, 1).x;
    else m = skn_kup(nodeone_skin_feat(tR, kgx0 / Sk, kgy0 / Sk, 1), nodeone_skin_feat(tR, kgx1 / Sk, kgy0 / Sk, 1),
                     nodeone_skin_feat(tR, kgx0 / Sk, kgy1 / Sk, 1), nodeone_skin_feat(tR, kgx1 / Sk, kgy1 / Sk, 1),
                     nodeone_skin_feat(tR, X, Y, 0).y, kfx, kfy, ek);
#else
    #define SKN_KB(xx, yy) skn_kblur(tR, tG, tB, (xx), (yy), W, H, tf, to_dwg, R, hue0, tilt, hwP, hwN, \
                                     cLo, cHi, cwLo, cwHi, lLo, lHi, lwLo, lwHi, dsc, sfw, rec, gc, ek)
#if defined(__METAL_VERSION__)
    
    if (true) m = SKN_KB(X, Y);
#else
    if (Sk == 1) m = SKN_KB(X, Y);
#if defined(DEVICE_IS_CPU)
    
    else if (tR.skk) {
        #define SKN_KG(gx, gy) make_float3(tR.skk[((size_t)((gy) / Sk - tR.skk_g0) * tR.skk_nx + (gx) / Sk) * 2], \
                                           tR.skk[((size_t)((gy) / Sk - tR.skk_g0) * tR.skk_nx + (gx) / Sk) * 2 + 1], 0.0f)
        m = skn_kup(SKN_KG(kgx0, kgy0), SKN_KG(kgx1, kgy0), SKN_KG(kgx0, kgy1), SKN_KG(kgx1, kgy1),
                    SKN_TAP_AT(X, Y).y, kfx, kfy, ek);
        #undef SKN_KG
    }
#endif
#endif
    else m = skn_kup(make_float3(SKN_KB(kgx0, kgy0), SKN_TAP_AT(kgx0, kgy0).y, 0.0f),
                     make_float3(SKN_KB(kgx1, kgy0), SKN_TAP_AT(kgx1, kgy0).y, 0.0f),
                     make_float3(SKN_KB(kgx0, kgy1), SKN_TAP_AT(kgx0, kgy1).y, 0.0f),
                     make_float3(SKN_KB(kgx1, kgy1), SKN_TAP_AT(kgx1, kgy1).y, 0.0f),
                     SKN_TAP_AT(X, Y).y, kfx, kfy, ek);
    #undef SKN_KB
#endif
    
    {
        const float env = 4.0f * m * (1.0f - m);
        const float h = skn_hash((float)X + 37.0f, (float)Y + 11.0f);
        m = _clampf(m + (h - 0.5f) * 0.00077f * env, 0.0f, 1.0f);
    }
    float zx = 0.0f, wl = 0.0f;
    if (need_l) {
#if !defined(NODEONE_SKIN_FEAT) && defined(__METAL_VERSION__)
        
        
        
        const float3 lv = skn_light_at(tR, tG, tB, X, Y, W, H, tf, to_dwg, hue0, tilt, hwP, hwN,
                                       cLo, cHi, cwLo, cwHi, lLo, lHi, lwLo, lwHi, dsc, sfw, rec, gc, edg);
        zx = lv.x;
        wl = _clampf(lv.y, 0.0f, 1.0f);
#else
        
        const int S = skn_lstep(H);
        const int lastX = ((W - 1) / S) * S, lastY = ((H - 1) / S) * S;
        const int gx0 = (X / S) * S, gy0 = (Y / S) * S;
        const int gx1 = gx0 + S > lastX ? lastX : gx0 + S;
        const int gy1 = gy0 + S > lastY ? lastY : gy0 + S;
        const float fx = gx1 > gx0 ? (float)(X - gx0) / (float)(gx1 - gx0) : 0.0f;
        const float fy = gy1 > gy0 ? (float)(Y - gy0) / (float)(gy1 - gy0) : 0.0f;
        const float3 l00 = SKN_LIGHT_AT(gx0, gy0), l10 = SKN_LIGHT_AT(gx1, gy0);
        const float3 l01 = SKN_LIGHT_AT(gx0, gy1), l11 = SKN_LIGHT_AT(gx1, gy1);
        const float3 la = l00 + (l10 - l00)*fx, lb = l01 + (l11 - l01)*fx;
        const float3 lv = la + (lb - la)*fy;
        zx = lv.x;
        wl = _clampf(lv.y, 0.0f, 1.0f);
#endif
    }
    return make_float3(m, zx, wl);
}




















#define SKN_BM_K 2       
#define SKN_BM_R 9       
#define SKN_BL_K 4       
#define SKN_BL_R 24      
__DEVICE__ int skn_bstep(int H) { return 2 * skn_lstep(H); }


__DEVICE__ float skn_unq_r(float z) { const int v = (int)z; return (float)(v >> 12) * (1.0f / 1024.0f); }
__DEVICE__ float skn_unq_b(float z) { const int v = (int)z; return (float)(v & 4095) * (1.0f / 1024.0f); }

__DEVICE__ float4 skn_base_s(__TEXTURE__ tR, __TEXTURE__ tG, __TEXTURE__ tB, int GX, int GY, int W, int H,
                             int tf, dctl_float3x3 to_dwg,
                             float hue0, float tilt, float hwP, float hwN,
                             float cLo, float cHi, float cwLo, float cwHi,
                             float lLo, float lHi, float lwLo, float lwHi,
                             float dsc, float sfw, float rec, float3 gc)
{
    
    
    
    const float R = 3.0f * (float)skn_bstep(H);
    const float ca = 0.95533649f, sa = 0.29552021f;
    const float cb = 0.76952514f, sb = 0.63861652f;
    const float e1x = ca,  e1y = sa,  e2x = -sa, e2y = ca;
    const float f1x = 0.70710678f*(e1x+e2x), f1y = 0.70710678f*(e1y+e2y);
    const float f2x = 0.70710678f*(e2x-e1x), f2y = 0.70710678f*(e2y-e1y);
    const float g1x = cb,  g1y = sb,  g2x = -sb, g2y = cb;
    const float h1x = 0.70710678f*(g1x+g2x), h1y = 0.70710678f*(g1y+g2y);
    const float h2x = 0.70710678f*(g2x-g1x), h2y = 0.70710678f*(g2y-g1y);
    float ar = 0.0f, ab = 0.0f, al = 0.0f, aw = 0.0f, sg = 0.0f;
    #define SKN_BTAP(FX, FY, WB) {                                                \
        int _x = GX + skn_iround(FX); int _y = GY + skn_iround(FY);               \
        _x = _x < 0 ? 0 : (_x > W - 1 ? W - 1 : _x);                              \
        _y = _y < 0 ? 0 : (_y > H - 1 ? H - 1 : _y);                              \
        const float3 _t = SKN_TAP_AT(_x, _y);                                     \
        const float _w = (WB) * _t.x * smootherstep(-8.5f, -6.5f, _t.y);         \
        ar += _w * skn_unq_r(_t.z); ab += _w * skn_unq_b(_t.z);                   \
        al += _w * _t.y; aw += _w; sg += (WB); }
    #define SKN_BRING(RD, WB, X1,Y1,X2,Y2,X3,Y3,X4,Y4) { const float _r = (RD);      \
        SKN_BTAP( _r*(X1),  _r*(Y1), WB) SKN_BTAP(-_r*(X1), -_r*(Y1), WB)         \
        SKN_BTAP( _r*(X2),  _r*(Y2), WB) SKN_BTAP(-_r*(X2), -_r*(Y2), WB)         \
        SKN_BTAP( _r*(X3),  _r*(Y3), WB) SKN_BTAP(-_r*(X3), -_r*(Y3), WB)         \
        SKN_BTAP( _r*(X4),  _r*(Y4), WB) SKN_BTAP(-_r*(X4), -_r*(Y4), WB) }
    SKN_BTAP(0.0f, 0.0f, 1.0f)
    SKN_BRING(0.45f*R, 0.85f, e1x,e1y, e2x,e2y, f1x,f1y, f2x,f2y)
    SKN_BRING(0.90f*R, 0.35f, g1x,g1y, g2x,g2y, h1x,h1y, h2x,h2y)
    #undef SKN_BRING
    #undef SKN_BTAP
    const float is = 1.0f / sg;
    return make_float4(ar * is, ab * is, al * is, aw * is);
}

#if defined(NODEONE_SKB)


__DEVICE__ float4 skn_base_c(__TEXTURE__ t, int glx, int gly, int W, int H, int K, int RU, int ST) {
    const int B = skn_bstep(H);
    const int nbx = (W - 1) / B + 1, nby = (H - 1) / B + 1;
    const int cx = glx * K, cy = gly * K;
    const float iR2 = 1.0f / (float)(RU * RU);
    float ar = 0.0f, ab = 0.0f, al = 0.0f, aw = 0.0f, sw = 0.0f;
    
    
    for (int dy = -RU; dy <= RU; dy += ST) {
        const int sy = cy + dy;
        if (sy < 0 || sy > nby - 1) continue;
        for (int dx = -RU; dx <= RU; dx += ST) {
            const int sx = cx + dx;
            if (sx < 0 || sx > nbx - 1) continue;
            const float d2 = (float)(dx * dx + dy * dy) * iR2;
            if (d2 >= 1.0f) continue;
            const float q = 1.0f - d2;
            const float w = q * q;
            const float4 v = nodeone_skb_s(t, sx, sy, nbx);
            ar += w * v.x; ab += w * v.y; al += w * v.z; aw += w * v.w; sw += w;
        }
    }
    const float is = 1.0f / _fmaxf(sw, 1e-6f);
    return make_float4(ar * is, ab * is, al * is, aw * is);
}






__DEVICE__ float4 skn_base_at(__TEXTURE__ t, int X, int Y, int W, int H, int large, float lp, float ek) {
    
    const int Bs = skn_bstep(H);
    const int nbx = (W - 1) / Bs + 1, nby = (H - 1) / Bs + 1;
    const int K  = large == 2 ? 1 : (large ? SKN_BL_K : SKN_BM_K);
    const int B  = Bs * K;
    const int nx = (nbx - 1) / K + 1;
    const int ny = (nby - 1) / K + 1;
    int gx0 = X / B, gy0 = Y / B;
    gx0 = gx0 > nx - 1 ? nx - 1 : gx0; gy0 = gy0 > ny - 1 ? ny - 1 : gy0;
    const int gx1 = gx0 + 1 > nx - 1 ? nx - 1 : gx0 + 1;
    const int gy1 = gy0 + 1 > ny - 1 ? ny - 1 : gy0 + 1;
    const float fx = gx1 > gx0 ? _clampf((float)(X - gx0 * B) / (float)B, 0.0f, 1.0f) : 0.0f;
    const float fy = gy1 > gy0 ? _clampf((float)(Y - gy0 * B) / (float)B, 0.0f, 1.0f) : 0.0f;
    const float4 v00 = large == 2 ? nodeone_skb_s(t, gx0, gy0, nx) : (large ? nodeone_skb_l(t, gx0, gy0, nx) : nodeone_skb_m(t, gx0, gy0, nx));
    const float4 v10 = large == 2 ? nodeone_skb_s(t, gx1, gy0, nx) : (large ? nodeone_skb_l(t, gx1, gy0, nx) : nodeone_skb_m(t, gx1, gy0, nx));
    const float4 v01 = large == 2 ? nodeone_skb_s(t, gx0, gy1, nx) : (large ? nodeone_skb_l(t, gx0, gy1, nx) : nodeone_skb_m(t, gx0, gy1, nx));
    const float4 v11 = large == 2 ? nodeone_skb_s(t, gx1, gy1, nx) : (large ? nodeone_skb_l(t, gx1, gy1, nx) : nodeone_skb_m(t, gx1, gy1, nx));
    if (ek <= 0.0f) {
        const float4 a = v00 + (v10 - v00) * fx, b = v01 + (v11 - v01) * fx;
        return a + (b - a) * fy;
    }
    const float w00 = (1.0f - fx) * (1.0f - fy) * skn_ew(lp - v00.z / _fmaxf(v00.w, 1e-6f), ek);
    const float w10 = fx * (1.0f - fy) * skn_ew(lp - v10.z / _fmaxf(v10.w, 1e-6f), ek);
    const float w01 = (1.0f - fx) * fy * skn_ew(lp - v01.z / _fmaxf(v01.w, 1e-6f), ek);
    const float w11 = fx * fy * skn_ew(lp - v11.z / _fmaxf(v11.w, 1e-6f), ek);
    const float sw = w00 + w10 + w01 + w11;
    if (sw < 1e-6f) {
        const float4 a = v00 + (v10 - v00) * fx, b = v01 + (v11 - v01) * fx;
        return a + (b - a) * fy;
    }
    return (v00 * w00 + v10 * w10 + v01 * w01 + v11 * w11) * (1.0f / sw);
}
#endif


__DEVICE__ float3 skn_matte_ramp(float t) {
    float u  = _clampf(t, 0.0f, 1.0f);
    float bg = 4.0f * u * (1.0f - u);
    return make_float3(0.050f + 0.950f * u + 0.10f * bg,
                       0.080f + 0.740f * u - 0.06f * bg,
                       0.160f + 0.290f * u + 0.18f * bg);
}



__DEVICE__ float3 skn_draw_legend(float3 base, float px, float py, float Wf, float Hf)
{
    const float bh = 700.0f, bw = 284.0f;
    float s   = Hf / 1080.0f;
    float smx = (Hf * 0.94f) / bh;
    if (s > smx) s = smx;
    if (s < 0.12f) s = 0.12f;
    float PW = bw * s, PH = bh * s;
    float x0 = 48.0f * s, y0 = (Hf - PH) * 0.5f;
    float x1 = x0 + PW, y1 = y0 + PH;
    float mrg = 34.0f * s;
    if (px < x0 - mrg || px > x1 + mrg || py < y0 - mrg || py > y1 + mrg) return base;
    float aa = 0.85f;
    float d  = sd_rbox(px, py, (x0+x1)*0.5f, (y0+y1)*0.5f, PW*0.5f, PH*0.5f, 18.0f*s);
    float3 col = base;
    col = over_di(col, make_float3(0.0f, 0.0f, 0.0f), (1.0f - smootherstep(0.0f, 28.0f*s, _fmaxf(d, 0.0f))) * 0.42f);
    col = over_di(col, make_float3(0.075f, 0.085f, 0.125f), cov_sdf(d, aa) * 0.88f);
    col = over_di(col, make_float3(0.560f, 0.480f, 0.320f), cov_sdf(_fabs(d) - _fmaxf(1.15f*s, 0.9f), aa) * 0.80f);
    float ux = px - x0, uy = py - y0;
    float3 c_ttl = make_float3(0.980f, 0.845f, 0.520f);
    float3 c_txt = make_float3(0.905f, 0.900f, 0.880f);
    float3 c_val = make_float3(0.660f, 0.690f, 0.760f);
    float3 c_rul = make_float3(0.620f, 0.540f, 0.380f);
    float ft = 4.0f * s, fn = 3.0f * s, tx = 70.0f * s;
    col = over_di(col, c_ttl, txt_cov(ux, uy, 36.0f * s, 26.0f * s, ft, 9,
                  C_S, C_K, C_I, C_N, C_SP, C_M, C_A, C_S, C_K, C_SP, C_SP));
    col = over_di(col, c_rul, cov_rect(ux, uy, 20.0f*s, 72.0f*s, PW - 20.0f*s, 72.0f*s + _fmaxf(1.6f*s, 1.0f), aa) * 0.55f);
    float bx0 = 20.0f * s, bx1 = bx0 + 26.0f * s;
    float byT = 124.0f * s, byB = PH - 60.0f * s;
    float db = sd_rbox(ux, uy, (bx0+bx1)*0.5f, (byT+byB)*0.5f, (bx1-bx0)*0.5f, (byB-byT)*0.5f, 6.0f * s);
    float tb = _clampf((byB - uy) / _fmaxf(byB - byT, 1e-6f), 0.0f, 1.0f);
    col = over_di(col, skn_matte_ramp(tb), cov_sdf(db, aa));
    col = over_di(col, make_float3(0.520f, 0.470f, 0.400f), cov_sdf(_fabs(db) - _fmaxf(0.9f * s, 0.8f), aa) * 0.55f);
    {
        float ry = byT;
        col = over_di(col, c_rul, cov_rect(ux, uy, bx1 + 2.0f*s, ry - 1.1f*s, bx1 + 16.0f*s, ry + 1.1f*s, aa) * 0.85f);
        col = over_di(col, c_val, txt_cov(ux, uy, tx, ry - 36.0f*s, fn, 3, C_D1, C_DOT, C_D0, C_SP,C_SP,C_SP,C_SP,C_SP,C_SP,C_SP,C_SP));
        col = over_di(col, c_ttl, txt_cov(ux, uy, tx, ry - 10.0f*s, fn, 4, C_G, C_O, C_L, C_D, C_SP,C_SP,C_SP,C_SP,C_SP,C_SP,C_SP));
        col = over_di(col, c_txt, txt_cov(ux, uy, tx, ry + 16.0f*s, fn, 8, C_S, C_E, C_L, C_E, C_C, C_T, C_E, C_D, C_SP,C_SP,C_SP));
    }
    {
        float ry = (byT + byB) * 0.5f;
        col = over_di(col, c_rul, cov_rect(ux, uy, bx1 + 2.0f*s, ry - 1.1f*s, bx1 + 16.0f*s, ry + 1.1f*s, aa) * 0.85f);
        col = over_di(col, c_val, txt_cov(ux, uy, tx, ry - 36.0f*s, fn, 3, C_D0, C_DOT, C_D5, C_SP,C_SP,C_SP,C_SP,C_SP,C_SP,C_SP,C_SP));
        col = over_di(col, c_ttl, txt_cov(ux, uy, tx, ry - 10.0f*s, fn, 6, C_P, C_U, C_R, C_P, C_L, C_E, C_SP,C_SP,C_SP,C_SP,C_SP));
        col = over_di(col, c_txt, txt_cov(ux, uy, tx, ry + 16.0f*s, fn, 10, C_T, C_R, C_A, C_N, C_S, C_I, C_T, C_I, C_O, C_N, C_SP));
    }
    {
        float ry = byB;
        col = over_di(col, c_rul, cov_rect(ux, uy, bx1 + 2.0f*s, ry - 1.1f*s, bx1 + 16.0f*s, ry + 1.1f*s, aa) * 0.85f);
        col = over_di(col, c_val, txt_cov(ux, uy, tx, ry - 36.0f*s, fn, 3, C_D0, C_DOT, C_D0, C_SP,C_SP,C_SP,C_SP,C_SP,C_SP,C_SP,C_SP));
        col = over_di(col, c_ttl, txt_cov(ux, uy, tx, ry - 10.0f*s, fn, 4, C_N, C_A, C_V, C_Y, C_SP,C_SP,C_SP,C_SP,C_SP,C_SP,C_SP));
        col = over_di(col, c_txt, txt_cov(ux, uy, tx, ry + 16.0f*s, fn, 8, C_R, C_E, C_J, C_E, C_C, C_T, C_E, C_D, C_SP,C_SP,C_SP));
    }
    for (int i = 1; i <= 7; i = i + 1) {
        if (i == 4) continue;
        float qy = byT + (byB - byT) * ((float)i * 0.125f);
        col = over_di(col, c_rul, cov_rect(ux, uy, bx1 + 2.0f*s, qy - 0.9f*s, bx1 + 9.0f*s, qy + 0.9f*s, aa) * 0.50f);
    }
    return col;
}






__DEVICE__ float3 skn_survey(__TEXTURE__ tR, __TEXTURE__ tG, __TEXTURE__ tB, int W, int H,
                             int tf, dctl_float3x3 to_dwg, float ckE) {
    const float chromN_l = 1.00487194f, chromN_m = 1.00679913f, chromN_s = 0.98832893f;
    float sr = 0.0f, sg = 0.0f, sb = 0.0f, sw = 0.0f;
    for (int gy = 0; gy < 4; ++gy) {
        for (int gx = 0; gx < 4; ++gx) {
            const int tx = (int)(((float)gx + 0.5f) * 0.25f * (float)(W - 1));
            const int ty = (int)(((float)gy + 0.5f) * 0.25f * (float)(H - 1));
            const float3 td = skn_lin3_to_di(vdot(to_dwg, linearize(make_float3(_tex2D(tR, tx, ty), _tex2D(tG, tx, ty), _tex2D(tB, tx, ty)), tf)));
            const float tm = (td.x + td.y + td.z) * 0.3333333f;
            const float im = 1.0f / _fmaxf(tm, 1.0e-4f);
            const float nx = td.x * im - 1.0f, ny = td.y * im - 1.0f, nz = td.z * im - 1.0f;
            const float nl = _sqrtf(_fmaxf(nx*nx + ny*ny + nz*nz, 0.0f));
            const float wL = smootherstep(0.10f, 0.22f, tm) * (1.0f - smootherstep(0.80f, 0.95f, tm));
            const float wC = 1.0f - smootherstep(0.13f, 0.30f, nl);
            const float cs = (nx * 0.767883f - ny * 0.143595f - nz * 0.624289f) / _fmaxf(nl, 1.0e-6f);
            const float veto = smootherstep(0.955f, 0.980f, cs) * smootherstep(0.060f, 0.090f, nl);
            const float w = wL * wC * (1.0f - 0.85f * veto);
            sr += w * td.x; sg += w * td.y; sb += w * td.z; sw += w;
        }
    }
    const float conf = smootherstep(0.02f, 0.10f, sw * 0.0625f);
    const float iw = 1.0f / _fmaxf(sw, 1.0e-6f);
    const float3 sq = skn_lms_lin(skn_di3_to_lin(make_float3(sr*iw, sg*iw, sb*iw)));
    const float sm2 = _fmaxf((sq.x + sq.y + sq.z) * 0.3333333f, 1.0e-6f);
    float g_l = _clampf(1.0f + conf * (sq.x / (sm2 * chromN_l) - 1.0f), 0.82f, 1.22f);
    float g_m = _clampf(1.0f + conf * (sq.y / (sm2 * chromN_m) - 1.0f), 0.82f, 1.22f);
    float g_s = _clampf(1.0f + conf * (sq.z / (sm2 * chromN_s) - 1.0f), 0.82f, 1.22f);
    return make_float3(_powf(g_l, ckE), _powf(g_m, ckE), _powf(g_s, ckE));
}


__DEVICE__ float skn_ckE(int ckm) {
    return (ckm == 1) ? 0.85f : (ckm == 2) ? 0.55f : (ckm == 3) ? 0.45f : 1.00f;
}


#ifdef NODEONE_SKIN_FEAT
#define SKN_SURVEY(tR, tG, tB, W, H, tf, tdw, ckm) make_float3(nodeone_skin_feat(tR, 0, 0, 0).z, \
        nodeone_skin_feat(tR, 1, 0, 0).z, nodeone_skin_feat(tR, 2, 0, 0).z)
#else
#define SKN_SURVEY(tR, tG, tB, W, H, tf, tdw, ckm) skn_survey(tR, tG, tB, W, H, tf, tdw, skn_ckE(ckm))
#endif



__DEVICE__ float3 skn_probe709_g(float3 c, float3 g) {
    float ap1_r = 0.603141865f*c.x + 0.326348821f*c.y + 0.048032249f*c.z;
    float ap1_g = 0.070048331f*c.x + 0.919956673f*c.y + 0.012762703f*c.z;
    float ap1_b = 0.022148858f*c.x + 0.116083384f*c.y + 0.940986978f*c.z;
    float lms_l = 0.6353221533f*ap1_r + 0.3573570174f*ap1_g + 0.0032861118f*ap1_b;
    float lms_m = 0.2731137454f*ap1_r + 0.6363240167f*ap1_g + 0.0922688645f*ap1_b;
    float lms_s = 0.1013864481f*ap1_r + 0.1881271185f*ap1_g + 0.6580679318f*ap1_b;
    const float3 q = make_float3(_powf(_fmaxf(lms_l,1e-10f),0.333333f)/g.x,
                                 _powf(_fmaxf(lms_m,1e-10f),0.333333f)/g.y,
                                 _powf(_fmaxf(lms_s,1e-10f),0.333333f)/g.z);
    return skn_probe_lms(q);
}









__DEVICE__ float off_disp(float n) {
  const float p = spowf(_fmaxf(n, 0.0f), 1.2f);
  return p/(p + 1.02306f);   
}

__DEVICE__ float off_level(float n) {
  return clampf(0.5f + _log2f(_fmaxf(n, 1.0e-9f)/0.18f)/12.0f, 0.0f, 1.0f);
}
__DEVICE__ dctl_float3x3 mult_f33_f33_off(dctl_float3x3 a, dctl_float3x3 b) {
  const float3 c0 = vdot(a, make_float3(b.x.x, b.y.x, b.z.x));
  const float3 c1 = vdot(a, make_float3(b.x.y, b.y.y, b.z.y));
  const float3 c2 = vdot(a, make_float3(b.x.z, b.y.z, b.z.z));
  return make_float3x3(make_float3(c0.x, c1.x, c2.x), make_float3(c0.y, c1.y, c2.y), make_float3(c0.z, c1.z, c2.z));
}
__DEVICE__ dctl_float3x3 off_inv3x3(dctl_float3x3 m) {
  const float a = m.x.x, b = m.x.y, c = m.x.z, d = m.y.x, e = m.y.y, f = m.y.z, g = m.z.x, h = m.z.y, i = m.z.z;
  const float A = e*i - f*h, B = -(d*i - f*g), C = d*h - e*g;
  const float det = a*A + b*B + c*C;
  const float k = det != 0.0f ? 1.0f/det : 0.0f;
  return make_float3x3(make_float3(A*k, -(b*i - c*h)*k, (b*f - c*e)*k),
                       make_float3(B*k, (a*i - c*g)*k, -(a*f - c*d)*k),
                       make_float3(C*k, -(a*h - b*g)*k, (a*e - b*d)*k));
}


__DEVICE__ float off_ts_inv(float y) {
  const float h = compress_toe_quadratic(_fabs(y), 0.003f, 1)/1.01052439f;
  const float u = clampf(spowf(h, 1.0f/1.4f), 0.0f, 0.999999f);
  const float a = compress_toe_cubic(0.694565892f*u/(1.0f - u), 0.5f, 0.015625f, 1)/1.14770043f;
  return (y < 0.0f ? -a : a) - 0.005f;
}








__DEVICE__ float off_ts_fwd(float x) {
  const float hi = 0.985f;
  if (x <= off_ts_inv(0.0f)) return 0.0f;
  if (x >= off_ts_inv(hi)) return hi;
  const float t = compress_toe_cubic((x + 0.005f)*1.14770043f, 0.5f, 0.015625f, 0);
  const float u = t/(0.694565892f + t);
  return compress_toe_quadratic(spowf(u, 1.4f)*1.01052439f, 0.003f, 0);
}





__DEVICE__ float off_soft_top(float c) {
  c = _fmaxf(c, 0.0f);
  if (c <= 0.85f) return c;
  return 0.85f + 0.135f*(1.0f - _expf(-(c - 0.85f)/0.135f));
}
__DEVICE__ float3 off_look_gain(float3 L, float3 D, float t) {
  const dctl_float3x3 m = off_inv3x3(matrix_p3_to_rec709_d65);
  
  
  const float3 l = vdot(m, spowf3(make_float3(off_soft_top(L.x), off_soft_top(L.y), off_soft_top(L.z)), 2.4f));
  const float3 d = vdot(m, spowf3(make_float3(off_soft_top(D.x), off_soft_top(D.y), off_soft_top(D.z)), 2.4f));
  const float e = 0.002f;
  float3 g;
  g.x = clampf((_fmaxf(off_ts_inv(l.x), 0.0f) + e)/(_fmaxf(off_ts_inv(d.x), 0.0f) + e), 0.0625f, 16.0f);
  g.y = clampf((_fmaxf(off_ts_inv(l.y), 0.0f) + e)/(_fmaxf(off_ts_inv(d.y), 0.0f) + e), 0.0625f, 16.0f);
  g.z = clampf((_fmaxf(off_ts_inv(l.z), 0.0f) + e)/(_fmaxf(off_ts_inv(d.z), 0.0f) + e), 0.0625f, 16.0f);
  return make_float3(_powf(g.x, t), _powf(g.y, t), _powf(g.z, t));
}

__DEVICE__ float off_enc(float x, int tf);



__DEVICE__ float3 off_fc_scene(int z) {
  if (z <= -7) return make_float3(0.078189f, -0.117560f, 0.158288f);
  else if (z == -6) return make_float3(0.173274f, -0.014228f, 0.392526f);
  else if (z == -5) return make_float3(0.124808f, -0.176412f, 1.032077f);
  else if (z == -4) return make_float3(-0.052584f, -0.859413f, 2.624053f);
  else if (z == -3) return make_float3(-0.137618f, -0.062735f, 2.414428f);
  else if (z == -2) return make_float3(-0.058138f, 0.739809f, 0.684656f);
  else if (z == -1) return make_float3(0.102665f, 0.530703f, 0.146864f);
  else if (z == 0) return make_float3(0.279006f, 0.279005f, 0.279006f);
  else if (z == 1) return make_float3(1.033998f, 2.138925f, -0.129388f);
  else if (z == 2) return make_float3(4.023091f, 2.757096f, -0.780152f);
  else if (z == 3) return make_float3(3.196378f, 0.889153f, -0.205161f);
  else if (z == 4) return make_float3(3.435763f, -0.050909f, -0.133425f);
  else if (z == 5) return make_float3(2.051970f, -0.188687f, 0.054496f);
  else if (z == 6) return make_float3(3.538148f, -0.637966f, 1.656037f);
  else if (z >= 7) return make_float3(19.095108f, 19.094534f, 19.094177f);
  return make_float3(0.279006f, 0.279006f, 0.279006f);
}
__DEVICE__ float3 off_grey_scene(float c) {
  const float v = off_ts_inv(spowf(_clampf(c, 0.0f, 0.985f), 2.4f));
  return make_float3(v, v, v);
}
__DEVICE__ float3 off_mix3(float3 a, float3 b, float t) { return a + (b - a)*t; }







__CONSTANT__ float OFF_INV17[14739] = {
  -0.05228f, -0.05238f, -0.05202f, -0.14439f, -0.10294f, 0.13549f, -0.15000f, -0.12062f, 0.21100f, -0.09339f, -0.04123f, 0.25200f,
  -0.15000f, -0.14248f, 0.29740f, -0.15000f, -0.04208f, 0.31925f, -0.15000f, -0.05363f, 0.34773f, -0.15000f, -0.01024f, 0.37251f,
  -0.15000f, -0.06665f, 0.40048f, -0.15000f, -0.15000f, 0.42652f, -0.15000f, -0.13144f, 0.44870f, -0.15000f, -0.15000f, 0.46926f,
  -0.15000f, -0.15000f, 0.48944f, -0.02596f, -0.15000f, 0.50808f, 0.11420f, -0.15000f, 0.53173f, 0.22520f, -0.15000f, 0.54510f,
  0.28669f, -0.15000f, 0.57317f, -0.03279f, 0.13000f, -0.06559f, -0.03280f, 0.12110f, 0.10373f, -0.11812f, 0.10900f, 0.19245f,
  -0.15000f, 0.12177f, 0.24405f, -0.15000f, 0.13989f, 0.28222f, -0.10929f, 0.16035f, 0.31114f, -0.09900f, 0.17631f, 0.33771f,
  -0.09026f, 0.18876f, 0.36292f, -0.15000f, 0.19329f, 0.38856f, -0.14488f, 0.19611f, 0.41293f, -0.15000f, 0.18402f, 0.43832f,
  -0.15000f, 0.12179f, 0.46515f, -0.15000f, -0.14944f, 0.49224f, -0.14137f, -0.14937f, 0.51430f, 0.10174f, -0.15000f, 0.53456f,
  0.22584f, -0.15000f, 0.54991f, 0.28848f, -0.15000f, 0.57530f, -0.00946f, 0.20842f, -0.11101f, 0.01573f, 0.20138f, 0.10148f,
  -0.00996f, 0.19880f, 0.18065f, -0.08612f, 0.19100f, 0.23997f, -0.14949f, 0.19015f, 0.28029f, -0.15000f, 0.19634f, 0.31171f,
  -0.15000f, 0.20557f, 0.33862f, -0.14747f, 0.21760f, 0.36262f, -0.13610f, 0.22799f, 0.38631f, -0.12362f, 0.23533f, 0.41020f,
  -0.11070f, 0.23753f, 0.43459f, -0.15000f, 0.22748f, 0.46015f, -0.15000f, 0.18544f, 0.48692f, -0.15000f, -0.14436f, 0.51592f,
  0.06196f, -0.14819f, 0.53731f, 0.22656f, -0.15000f, 0.55494f, 0.28543f, -0.15000f, 0.57810f, 0.01155f, 0.26038f, -0.10304f,
  0.05474f, 0.25238f, 0.12085f, 0.05253f, 0.25126f, 0.17892f, 0.01232f, 0.24927f, 0.23121f, -0.07284f, 0.24424f, 0.27513f,
  -0.14799f, 0.24079f, 0.30944f, -0.15000f, 0.24171f, 0.33766f, -0.11687f, 0.24755f, 0.36247f, -0.10980f, 0.25496f, 0.38611f,
  -0.09385f, 0.26195f, 0.40964f, -0.15000f, 0.26452f, 0.43404f, -0.15000f, 0.26320f, 0.45878f, -0.14181f, 0.24877f, 0.48490f,
  -0.15000f, 0.17449f, 0.51335f, -0.06555f, -0.11964f, 0.54083f, 0.22353f, -0.15000f, 0.56006f, 0.28618f, -0.15000f, 0.58064f,
  0.02707f, 0.30014f, -0.14832f, 0.07994f, 0.29066f, 0.14405f, 0.08163f, 0.28995f, 0.18553f, 0.07661f, 0.28837f, 0.23017f,
  0.03285f, 0.28670f, 0.26931f, -0.03614f, 0.28305f, 0.30488f, -0.15000f, 0.28048f, 0.33522f, -0.15000f, 0.27988f, 0.36200f,
  -0.14523f, 0.28227f, 0.38647f, -0.13803f, 0.28719f, 0.40985f, -0.14752f, 0.29111f, 0.43366f, -0.10728f, 0.29227f, 0.45860f,
  -0.10492f, 0.28518f, 0.48452f, -0.10802f, 0.25565f, 0.51244f, -0.15000f, -0.08233f, 0.54431f, 0.21012f, -0.15000f, 0.56544f,
  0.28657f, -0.15000f, 0.58355f, 0.05378f, 0.33277f, -0.14977f, 0.09557f, 0.32223f, 0.16638f, 0.11650f, 0.32113f, 0.19876f,
  0.10816f, 0.32008f, 0.23475f, 0.09547f, 0.31871f, 0.26951f, 0.06339f, 0.31733f, 0.30155f, -0.02851f, 0.31540f, 0.33183f,
  -0.11873f, 0.31356f, 0.35995f, -0.14707f, 0.31320f, 0.38588f, -0.03751f, 0.31579f, 0.40975f, -0.08594f, 0.31832f, 0.43408f,
  -0.15000f, 0.31901f, 0.45891f, -0.15000f, 0.31595f, 0.48458f, -0.13662f, 0.29894f, 0.51297f, -0.15000f, 0.21871f, 0.54416f,
  0.16342f, -0.14750f, 0.57154f, 0.28180f, -0.15000f, 0.58762f, 0.05895f, 0.36210f, -0.13837f, 0.11415f, 0.35015f, 0.18881f,
  0.11866f, 0.34906f, 0.21376f, 0.13392f, 0.34790f, 0.24396f, 0.11854f, 0.34686f, 0.27402f, 0.11634f, 0.34556f, 0.30321f,
  0.07941f, 0.34489f, 0.33078f, -0.01598f, 0.34407f, 0.35798f, -0.12881f, 0.34340f, 0.38449f, -0.15000f, 0.34347f, 0.41010f,
  -0.13467f, 0.34469f, 0.43495f, -0.09458f, 0.34647f, 0.45964f, 0.00159f, 0.34602f, 0.48531f, -0.15000f, 0.33586f, 0.51338f,
  -0.15000f, 0.29702f, 0.54535f, -0.15000f, -0.15000f, 0.57955f, 0.27371f, -0.15000f, 0.59292f, 0.09708f, 0.39031f, -0.14667f,
  0.14616f, 0.37611f, 0.21271f, 0.13031f, 0.37491f, 0.23248f, 0.14394f, 0.37395f, 0.25664f, 0.14095f, 0.37287f, 0.28275f,
  0.14232f, 0.37161f, 0.30894f, 0.11813f, 0.37119f, 0.33386f, 0.08684f, 0.37096f, 0.35885f, -0.00292f, 0.37095f, 0.38419f,
  -0.09031f, 0.37111f, 0.40979f, -0.02337f, 0.37174f, 0.43539f, -0.06024f, 0.37317f, 0.46071f, -0.12204f, 0.37324f, 0.48692f,
  -0.15000f, 0.36861f, 0.51489f, -0.15000f, 0.34704f, 0.54703f, -0.15000f, 0.22997f, 0.58250f, 0.18901f, -0.15000f, 0.60286f,
  0.08435f, 0.41877f, -0.14662f, 0.13793f, 0.40220f, 0.23484f, 0.14743f, 0.40000f, 0.25383f, 0.15384f, 0.39910f, 0.27312f,
  0.15468f, 0.39813f, 0.29513f, 0.15724f, 0.39691f, 0.31823f, 0.13792f, 0.39632f, 0.34080f, 0.12179f, 0.39614f, 0.36353f,
  0.08349f, 0.39650f, 0.38675f, 0.01043f, 0.39711f, 0.41099f, -0.07376f, 0.39805f, 0.43612f, 0.00794f, 0.39929f, 0.46211f,
  -0.13022f, 0.40029f, 0.48861f, -0.11516f, 0.39884f, 0.51688f, -0.15000f, 0.38770f, 0.54912f, -0.15000f, 0.33373f, 0.58599f,
  -0.12359f, 0.08139f, 0.61348f, 0.07956f, 0.44797f, -0.14092f, 0.12061f, 0.42854f, 0.25858f, 0.15329f, 0.42538f, 0.27658f,
  0.16316f, 0.42418f, 0.29271f, 0.16574f, 0.42326f, 0.31106f, 0.16786f, 0.42211f, 0.33106f, 0.15795f, 0.42122f, 0.35137f,
  0.13628f, 0.42092f, 0.37185f, 0.02990f, 0.42154f, 0.39261f, 0.06872f, 0.42205f, 0.41512f, 0.02358f, 0.42327f, 0.43886f,
  -0.13777f, 0.42497f, 0.46388f, -0.01999f, 0.42667f, 0.49102f, -0.15000f, 0.42723f, 0.51955f, -0.15000f, 0.42260f, 0.55141f,
  -0.14295f, 0.39583f, 0.58947f, -0.14250f, 0.30669f, 0.61918f, -0.03919f, 0.47960f, -0.10812f, 0.14185f, 0.45521f, 0.28495f,
  0.15424f, 0.45152f, 0.30080f, 0.16712f, 0.44990f, 0.31460f, 0.17069f, 0.44889f, 0.33000f, 0.17338f, 0.44776f, 0.34718f,
  0.16707f, 0.44671f, 0.36519f, 0.14655f, 0.44609f, 0.38363f, 0.14275f, 0.44599f, 0.40284f, 0.11116f, 0.44675f, 0.42294f,
  0.06456f, 0.44817f, 0.44459f, 0.04661f, 0.45018f, 0.46845f, -0.02030f, 0.45263f, 0.49455f, -0.12615f, 0.45473f, 0.52324f,
  -0.15000f, 0.45413f, 0.55548f, -0.15000f, 0.44151f, 0.59425f, -0.11986f, 0.39847f, 0.62484f, 0.05883f, 0.51220f, -0.15000f,
  0.10524f, 0.48413f, 0.31030f, 0.10699f, 0.47951f, 0.32543f, 0.14491f, 0.47718f, 0.33787f, 0.14857f, 0.47594f, 0.35113f,
  0.16650f, 0.47454f, 0.36617f, 0.15251f, 0.47337f, 0.38203f, 0.14175f, 0.47236f, 0.39865f, 0.12196f, 0.47192f, 0.41595f,
  0.10080f, 0.47228f, 0.43423f, 0.05064f, 0.47354f, 0.45394f, -0.01384f, 0.47570f, 0.47575f, -0.15000f, 0.47860f, 0.50021f,
  -0.15000f, 0.48210f, 0.52849f, -0.15000f, 0.48447f, 0.56095f, -0.15000f, 0.48044f, 0.60011f, -0.14369f, 0.45955f, 0.63157f,
  0.24059f, 0.54465f, -0.14960f, 0.04978f, 0.51650f, 0.33389f, 0.06190f, 0.50973f, 0.35066f, 0.04323f, 0.50703f, 0.36202f,
  0.13485f, 0.50490f, 0.37426f, 0.13658f, 0.50346f, 0.38753f, 0.12408f, 0.50197f, 0.40185f, 0.12127f, 0.50053f, 0.41688f,
  0.09139f, 0.49964f, 0.43255f, 0.06937f, 0.49954f, 0.44919f, 0.00313f, 0.50045f, 0.46718f, -0.08630f, 0.50251f, 0.48713f,
  -0.14879f, 0.50583f, 0.50996f, -0.15000f, 0.51030f, 0.53677f, -0.15000f, 0.51538f, 0.56896f, -0.15000f, 0.51631f, 0.60761f,
  -0.15000f, 0.50586f, 0.63852f, 0.21430f, 0.57946f, -0.15000f, -0.14261f, 0.55609f, 0.34767f, -0.07000f, 0.54475f, 0.37260f,
  0.01000f, 0.54043f, 0.38573f, -0.00752f, 0.53822f, 0.39763f, 0.07879f, 0.53628f, 0.41053f, 0.07496f, 0.53421f, 0.42401f,
  0.07268f, 0.53225f, 0.43825f, 0.04991f, 0.53066f, 0.45274f, -0.13273f, 0.52992f, 0.46804f, -0.14996f, 0.53032f, 0.48461f,
  -0.15000f, 0.53220f, 0.50309f, -0.15000f, 0.53574f, 0.52434f, -0.15000f, 0.54080f, 0.54944f, -0.15000f, 0.54757f, 0.58060f,
  -0.13887f, 0.55127f, 0.61659f, -0.15000f, 0.54701f, 0.64328f, -0.15000f, 0.59401f, 0.05999f, -0.12446f, 0.59909f, 0.31996f,
  -0.15000f, 0.58914f, 0.37678f, -0.15000f, 0.58351f, 0.40001f, -0.15000f, 0.58120f, 0.41647f, -0.15000f, 0.57898f, 0.43214f,
  -0.15000f, 0.57570f, 0.44734f, -0.15000f, 0.57085f, 0.46142f, -0.15000f, 0.56800f, 0.47619f, -0.15000f, 0.56611f, 0.49113f,
  -0.15000f, 0.56570f, 0.50672f, -0.15000f, 0.56702f, 0.52405f, -0.15000f, 0.57055f, 0.54460f, -0.15000f, 0.57618f, 0.56803f,
  -0.14005f, 0.58218f, 0.59535f, -0.15000f, 0.58470f, 0.62495f, -0.14396f, 0.58833f, 0.65304f, 0.37530f, 0.58679f, 0.35427f,
  -0.15000f, 0.62170f, 0.25016f, 0.37865f, 0.58404f, 0.38550f, 0.37970f, 0.58291f, 0.39817f, 0.38010f, 0.58193f, 0.41146f,
  -0.15000f, 0.62116f, 0.43510f, -0.15000f, 0.61937f, 0.45758f, -0.15000f, 0.61699f, 0.47950f, -0.15000f, 0.61443f, 0.49885f,
  -0.15000f, 0.61184f, 0.51668f, -0.15000f, 0.61003f, 0.53342f, -0.15000f, 0.60998f, 0.55038f, -0.15000f, 0.61180f, 0.56874f,
  -0.15000f, 0.61533f, 0.58944f, -0.15000f, 0.61626f, 0.60979f, -0.15000f, 0.61849f, 0.63506f, -0.15000f, 0.62333f, 0.66197f,
  0.10908f, 0.63220f, 0.12167f, 0.09000f, 0.63690f, 0.20292f, -0.15000f, 0.65242f, 0.27702f, -0.15000f, 0.66727f, 0.34621f,
  -0.15000f, 0.66365f, 0.37374f, -0.15000f, 0.66524f, 0.42684f, -0.15000f, 0.67181f, 0.47171f, -0.15000f, 0.67514f, 0.50358f,
  -0.15000f, 0.67483f, 0.52743f, -0.15000f, 0.68113f, 0.55886f, -0.15000f, 0.68278f, 0.58251f, -0.15000f, 0.67595f, 0.58925f,
  -0.15000f, 0.67192f, 0.60039f, -0.15000f, 0.64253f, 0.60316f, -0.15000f, 0.64457f, 0.62365f, -0.15000f, 0.64894f, 0.64974f,
  -0.15000f, 0.67024f, 0.69148f, 0.11164f, -0.12098f, -0.10953f, 0.08844f, -0.11162f, 0.09893f, 0.05043f, -0.14447f, 0.19665f,
  0.04284f, -0.13081f, 0.24812f, 0.04693f, -0.15000f, 0.28623f, 0.07692f, -0.06724f, 0.31387f, 0.09542f, -0.04695f, 0.34038f,
  0.09900f, -0.11455f, 0.36771f, 0.12536f, -0.10643f, 0.39102f, 0.15315f, -0.10441f, 0.41399f, 0.18142f, -0.10695f, 0.43676f,
  0.20921f, -0.10861f, 0.45907f, 0.23243f, -0.15000f, 0.48111f, 0.25414f, -0.15000f, 0.50387f, 0.26267f, -0.15000f, 0.52134f,
  0.28400f, -0.15000f, 0.54173f, 0.29579f, -0.15000f, 0.57271f, 0.10471f, 0.11594f, -0.06159f, 0.09896f, 0.09896f, 0.09896f,
  0.09515f, 0.10594f, 0.17882f, 0.10944f, 0.12640f, 0.22673f, 0.13131f, 0.15054f, 0.26244f, 0.15290f, 0.17265f, 0.29337f,
  0.17151f, 0.19057f, 0.32147f, 0.18751f, 0.20430f, 0.34811f, 0.20176f, 0.21372f, 0.37390f, 0.21517f, 0.21818f, 0.39921f,
  0.22841f, 0.21547f, 0.42442f, 0.24163f, 0.19893f, 0.44995f, 0.25413f, 0.14058f, 0.47646f, 0.26460f, -0.15000f, 0.50416f,
  0.27516f, -0.15000f, 0.52612f, 0.28985f, -0.15000f, 0.54588f, 0.29527f, -0.15000f, 0.57482f, 0.12621f, 0.19946f, -0.05348f,
  0.13236f, 0.18215f, 0.11128f, 0.13644f, 0.17870f, 0.17726f, 0.14181f, 0.18256f, 0.22647f, 0.15357f, 0.19155f, 0.26268f,
  0.16922f, 0.20453f, 0.29254f, 0.18547f, 0.21866f, 0.31977f, 0.20124f, 0.23209f, 0.34578f, 0.21600f, 0.24352f, 0.37091f,
  0.22917f, 0.25171f, 0.39589f, 0.24213f, 0.25623f, 0.42077f, 0.25512f, 0.25484f, 0.44591f, 0.26787f, 0.24142f, 0.47181f,
  0.27880f, 0.19069f, 0.49929f, 0.28313f, -0.14787f, 0.52857f, 0.29367f, -0.15000f, 0.55017f, 0.29343f, -0.15000f, 0.57729f,
  0.16001f, 0.25086f, -0.05795f, 0.16619f, 0.23255f, 0.13370f, 0.17117f, 0.22823f, 0.18471f, 0.17686f, 0.22851f, 0.22609f,
  0.18301f, 0.23218f, 0.26218f, 0.19113f, 0.23797f, 0.29275f, 0.20182f, 0.24593f, 0.32009f, 0.21386f, 0.25516f, 0.34591f,
  0.22648f, 0.26448f, 0.37088f, 0.23946f, 0.27293f, 0.39533f, 0.25207f, 0.27910f, 0.41987f, 0.26422f, 0.28123f, 0.44477f,
  0.27644f, 0.27646f, 0.47037f, 0.28771f, 0.25494f, 0.49738f, 0.29378f, 0.15349f, 0.52704f, 0.29673f, -0.15000f, 0.55445f,
  0.29161f, -0.15000f, 0.58004f, 0.19055f, 0.28938f, -0.06458f, 0.19694f, 0.26946f, 0.15993f, 0.20052f, 0.26614f, 0.19685f,
  0.20484f, 0.26426f, 0.23246f, 0.21000f, 0.26572f, 0.26290f, 0.21539f, 0.26924f, 0.29258f, 0.22174f, 0.27412f, 0.32038f,
  0.22978f, 0.28012f, 0.34653f, 0.23925f, 0.28677f, 0.37164f, 0.24981f, 0.29340f, 0.39612f, 0.26138f, 0.29928f, 0.42046f,
  0.27325f, 0.30291f, 0.44512f, 0.28448f, 0.30142f, 0.47058f, 0.29529f, 0.28971f, 0.49734f, 0.30267f, 0.24441f, 0.52652f,
  0.29737f, -0.15000f, 0.55863f, 0.29021f, -0.15000f, 0.58303f, 0.21700f, 0.32119f, -0.07965f, 0.22359f, 0.30037f, 0.18460f,
  0.22626f, 0.29758f, 0.21251f, 0.22934f, 0.29570f, 0.24196f, 0.23286f, 0.29526f, 0.26873f, 0.23728f, 0.29728f, 0.29423f,
  0.24198f, 0.30084f, 0.32084f, 0.24738f, 0.30531f, 0.34719f, 0.25404f, 0.31032f, 0.37265f, 0.26205f, 0.31545f, 0.39738f,
  0.27146f, 0.32027f, 0.42186f, 0.28206f, 0.32389f, 0.44651f, 0.29302f, 0.32443f, 0.47185f, 0.30294f, 0.31751f, 0.49854f,
  0.31050f, 0.29127f, 0.52751f, 0.30218f, 0.08645f, 0.56120f, 0.28612f, -0.15000f, 0.58679f, 0.24120f, 0.34927f, -0.08321f,
  0.24708f, 0.32830f, 0.20708f, 0.24923f, 0.32601f, 0.22979f, 0.25151f, 0.32453f, 0.25347f, 0.25412f, 0.32354f, 0.27745f,
  0.25701f, 0.32410f, 0.30009f, 0.26077f, 0.32646f, 0.32330f, 0.26482f, 0.32999f, 0.34836f, 0.26958f, 0.33411f, 0.37387f,
  0.27549f, 0.33840f, 0.39894f, 0.28280f, 0.34251f, 0.42371f, 0.29149f, 0.34579f, 0.44856f, 0.30128f, 0.34707f, 0.47398f,
  0.31095f, 0.34349f, 0.50065f, 0.31808f, 0.32699f, 0.52959f, 0.31362f, 0.25095f, 0.56291f, 0.28556f, -0.15000f, 0.59088f,
  0.26364f, 0.37602f, -0.11684f, 0.26904f, 0.35539f, 0.22859f, 0.27027f, 0.35285f, 0.24763f, 0.27212f, 0.35191f, 0.26688f,
  0.27415f, 0.35115f, 0.28787f, 0.27610f, 0.35090f, 0.30867f, 0.27842f, 0.35207f, 0.32941f, 0.28158f, 0.35461f, 0.35155f,
  0.28503f, 0.35803f, 0.37579f, 0.28932f, 0.36179f, 0.40086f, 0.29483f, 0.36554f, 0.42595f, 0.30167f, 0.36869f, 0.45113f,
  0.30971f, 0.37035f, 0.47680f, 0.31845f, 0.36871f, 0.50361f, 0.32546f, 0.35860f, 0.53261f, 0.32273f, 0.31708f, 0.56585f,
  0.26739f, -0.15000f, 0.59762f, 0.28573f, 0.40205f, -0.13039f, 0.28980f, 0.38204f, 0.24932f, 0.29026f, 0.37923f, 0.26598f,
  0.29163f, 0.37862f, 0.28184f, 0.29319f, 0.37823f, 0.29991f, 0.29455f, 0.37784f, 0.31892f, 0.29589f, 0.37816f, 0.33811f,
  0.29769f, 0.37974f, 0.35803f, 0.30031f, 0.38237f, 0.37971f, 0.30319f, 0.38569f, 0.40360f, 0.30706f, 0.38917f, 0.42867f,
  0.31215f, 0.39234f, 0.45419f, 0.31842f, 0.39443f, 0.48023f, 0.32549f, 0.39409f, 0.50735f, 0.33193f, 0.38816f, 0.53655f,
  0.32999f, 0.36360f, 0.56988f, 0.27757f, 0.23389f, 0.60214f, 0.30746f, 0.42841f, -0.14252f, 0.30951f, 0.40848f, 0.26948f,
  0.30957f, 0.40571f, 0.28479f, 0.31029f, 0.40514f, 0.29802f, 0.31137f, 0.40500f, 0.31350f, 0.31227f, 0.40474f, 0.33064f,
  0.31298f, 0.40476f, 0.34855f, 0.31380f, 0.40558f, 0.36707f, 0.31511f, 0.40750f, 0.38674f, 0.31717f, 0.41026f, 0.40838f,
  0.31939f, 0.41354f, 0.43233f, 0.32262f, 0.41675f, 0.45781f, 0.32698f, 0.41927f, 0.48424f, 0.33218f, 0.42006f, 0.51182f,
  0.33690f, 0.41696f, 0.54144f, 0.33503f, 0.40252f, 0.57505f, 0.29448f, 0.34972f, 0.60694f, 0.32875f, 0.45574f, -0.14452f,
  0.32852f, 0.43533f, 0.28948f, 0.32795f, 0.43249f, 0.30362f, 0.32814f, 0.43184f, 0.31518f, 0.32876f, 0.43181f, 0.32858f,
  0.32928f, 0.43182f, 0.34399f, 0.32953f, 0.43187f, 0.36067f, 0.32964f, 0.43233f, 0.37812f, 0.32990f, 0.43360f, 0.39645f,
  0.33058f, 0.43583f, 0.41621f, 0.33185f, 0.43877f, 0.43810f, 0.33304f, 0.44204f, 0.46251f, 0.33513f, 0.44499f, 0.48892f,
  0.33801f, 0.44682f, 0.51699f, 0.34043f, 0.44602f, 0.54722f, 0.33612f, 0.43798f, 0.58144f, 0.29729f, 0.41070f, 0.61353f,
  0.34891f, 0.48467f, -0.10894f, 0.34681f, 0.46320f, 0.30948f, 0.34541f, 0.46008f, 0.32270f, 0.34513f, 0.45922f, 0.33326f,
  0.34532f, 0.45924f, 0.34517f, 0.34546f, 0.45947f, 0.35908f, 0.34529f, 0.45969f, 0.37456f, 0.34481f, 0.46007f, 0.39107f,
  0.34420f, 0.46095f, 0.40842f, 0.34368f, 0.46265f, 0.42687f, 0.34336f, 0.46522f, 0.44699f, 0.34331f, 0.46841f, 0.46950f,
  0.34271f, 0.47178f, 0.49489f, 0.34251f, 0.47461f, 0.52301f, 0.34152f, 0.47583f, 0.55391f, 0.33253f, 0.47264f, 0.58907f,
  0.28315f, 0.45836f, 0.62192f, 0.36475f, 0.51771f, -0.15000f, 0.36373f, 0.49300f, 0.32893f, 0.36170f, 0.48924f, 0.34227f,
  0.36096f, 0.48804f, 0.35237f, 0.36072f, 0.48797f, 0.36331f, 0.36045f, 0.48832f, 0.37605f, 0.35983f, 0.48871f, 0.39047f,
  0.35877f, 0.48915f, 0.40610f, 0.35736f, 0.48986f, 0.42266f, 0.35572f, 0.49117f, 0.44018f, 0.35390f, 0.49331f, 0.45903f,
  0.35183f, 0.49631f, 0.47986f, 0.34921f, 0.49994f, 0.50348f, 0.34504f, 0.50371f, 0.53064f, 0.33863f, 0.50684f, 0.56176f,
  0.32012f, 0.50771f, 0.59805f, 0.23307f, 0.50201f, 0.63226f, 0.36530f, 0.55766f, -0.15000f, 0.37750f, 0.52619f, 0.34687f,
  0.37555f, 0.52118f, 0.36218f, 0.37452f, 0.51937f, 0.37251f, 0.37389f, 0.51903f, 0.38305f, 0.37321f, 0.51934f, 0.39506f,
  0.37213f, 0.51980f, 0.40869f, 0.37047f, 0.52030f, 0.42362f, 0.36822f, 0.52094f, 0.43953f, 0.36538f, 0.52200f, 0.45635f,
  0.36193f, 0.52377f, 0.47431f, 0.35761f, 0.52648f, 0.49394f, 0.35181f, 0.53017f, 0.51600f, 0.34316f, 0.53467f, 0.54156f,
  0.32773f, 0.53961f, 0.57191f, 0.28550f, 0.54422f, 0.60896f, -0.15000f, 0.54506f, 0.64474f, 0.19504f, 0.60403f, -0.15000f,
  0.37674f, 0.56803f, 0.35296f, 0.38123f, 0.55883f, 0.37977f, 0.38125f, 0.55557f, 0.39262f, 0.38083f, 0.55448f, 0.40395f,
  0.38005f, 0.55442f, 0.41609f, 0.37870f, 0.55472f, 0.42956f, 0.37658f, 0.55510f, 0.44420f, 0.37352f, 0.55558f, 0.45976f,
  0.36937f, 0.55639f, 0.47615f, 0.36390f, 0.55784f, 0.49354f, 0.35653f, 0.56025f, 0.51238f, 0.34593f, 0.56387f, 0.53339f,
  0.32874f, 0.56887f, 0.55763f, 0.29302f, 0.57538f, 0.58679f, 0.09794f, 0.58360f, 0.62389f, -0.14390f, 0.58575f, 0.65306f,
  0.20630f, 0.62311f, -0.15000f, 0.39137f, 0.58687f, 0.36985f, -0.15000f, 0.61952f, 0.30932f, 0.13905f, 0.61677f, 0.36629f,
  0.31177f, 0.60671f, 0.41067f, 0.34373f, 0.60191f, 0.43360f, 0.35767f, 0.59926f, 0.45186f, 0.36110f, 0.59816f, 0.46829f,
  0.36043f, 0.59762f, 0.48461f, 0.35650f, 0.59764f, 0.50120f, 0.34898f, 0.59843f, 0.51848f, 0.33638f, 0.60034f, 0.53698f,
  0.31431f, 0.60379f, 0.55749f, 0.26672f, 0.60922f, 0.58114f, -0.07755f, 0.61729f, 0.60984f, -0.15000f, 0.62029f, 0.63684f,
  -0.15000f, 0.62418f, 0.66353f, 0.15301f, 0.69577f, -0.15000f, 0.10408f, 0.63446f, 0.10761f, 0.09000f, 0.64031f, 0.21224f,
  -0.07000f, 0.66013f, 0.29091f, -0.15000f, 0.66396f, 0.33543f, -0.15000f, 0.66795f, 0.40930f, -0.15000f, 0.67083f, 0.45412f,
  -0.15000f, 0.67410f, 0.49058f, -0.15000f, 0.67811f, 0.52322f, -0.15000f, 0.67883f, 0.54811f, -0.15000f, 0.68008f, 0.57213f,
  -0.15000f, 0.68050f, 0.59023f, -0.15000f, 0.67535f, 0.60091f, -0.15000f, 0.64380f, 0.60242f, -0.15000f, 0.64574f, 0.62378f,
  -0.15000f, 0.65130f, 0.65158f, -0.15000f, 0.67161f, 0.69291f, 0.18404f, -0.13946f, -0.12920f, 0.17603f, -0.13463f, 0.06080f,
  0.16374f, -0.15000f, 0.17595f, 0.14666f, -0.15000f, 0.23919f, 0.13771f, -0.07622f, 0.27899f, 0.13751f, -0.07028f, 0.31104f,
  0.14516f, -0.06358f, 0.33828f, 0.15973f, -0.05011f, 0.36284f, 0.17084f, -0.11965f, 0.38815f, 0.19384f, -0.11297f, 0.41071f,
  0.21831f, -0.10972f, 0.43308f, 0.24323f, -0.10618f, 0.45531f, 0.26564f, -0.15000f, 0.47838f, 0.28555f, -0.15000f, 0.49994f,
  0.29694f, -0.15000f, 0.51737f, 0.31233f, -0.15000f, 0.53946f, 0.33677f, -0.15000f, 0.56832f, 0.18251f, 0.07142f, -0.11186f,
  0.16829f, 0.10541f, 0.10210f, 0.16234f, 0.11613f, 0.17175f, 0.16319f, 0.13363f, 0.22270f, 0.17022f, 0.15454f, 0.26058f,
  0.18279f, 0.17492f, 0.29163f, 0.19690f, 0.19221f, 0.31955f, 0.21071f, 0.20577f, 0.34578f, 0.22407f, 0.21546f, 0.37116f,
  0.23731f, 0.22066f, 0.39608f, 0.25089f, 0.21954f, 0.42088f, 0.26504f, 0.20692f, 0.44596f, 0.27962f, 0.16420f, 0.47188f,
  0.29372f, -0.09974f, 0.49950f, 0.30661f, -0.15000f, 0.52201f, 0.31677f, -0.15000f, 0.54304f, 0.33714f, -0.15000f, 0.57017f,
  0.18116f, 0.19309f, -0.07830f, 0.17739f, 0.17815f, 0.11631f, 0.17587f, 0.17587f, 0.17587f, 0.17888f, 0.18376f, 0.22355f,
  0.18508f, 0.19392f, 0.26043f, 0.19575f, 0.20693f, 0.29083f, 0.20852f, 0.22058f, 0.31802f, 0.22152f, 0.23308f, 0.34349f,
  0.23440f, 0.24380f, 0.36821f, 0.24750f, 0.25230f, 0.39291f, 0.26080f, 0.25740f, 0.41753f, 0.27446f, 0.25715f, 0.44226f,
  0.28856f, 0.24671f, 0.46768f, 0.30252f, 0.20874f, 0.49445f, 0.31410f, -0.08889f, 0.52379f, 0.32283f, -0.15000f, 0.54704f,
  0.33827f, -0.15000f, 0.57230f, 0.19283f, 0.24885f, -0.06130f, 0.19491f, 0.22972f, 0.13901f, 0.19689f, 0.22514f, 0.18630f,
  0.19924f, 0.22640f, 0.22610f, 0.20463f, 0.23183f, 0.26108f, 0.21185f, 0.23870f, 0.29147f, 0.22148f, 0.24699f, 0.31863f,
  0.23263f, 0.25616f, 0.34401f, 0.24453f, 0.26532f, 0.36839f, 0.25623f, 0.27312f, 0.39241f, 0.26839f, 0.27907f, 0.41650f,
  0.28132f, 0.28186f, 0.44113f, 0.29486f, 0.27847f, 0.46647f, 0.30846f, 0.26129f, 0.49286f, 0.32059f, 0.19358f, 0.52149f,
  0.32730f, -0.15000f, 0.55067f, 0.33796f, -0.15000f, 0.57472f, 0.21186f, 0.28805f, -0.06423f, 0.21609f, 0.26773f, 0.16364f,
  0.21846f, 0.26408f, 0.19912f, 0.22106f, 0.26223f, 0.23336f, 0.22482f, 0.26431f, 0.26304f, 0.23046f, 0.26864f, 0.29209f,
  0.23725f, 0.27403f, 0.31933f, 0.24546f, 0.28016f, 0.34492f, 0.25500f, 0.28678f, 0.36947f, 0.26562f, 0.29338f, 0.39341f,
  0.27700f, 0.29913f, 0.41720f, 0.28861f, 0.30250f, 0.44149f, 0.30111f, 0.30183f, 0.46658f, 0.31413f, 0.29231f, 0.49298f,
  0.32625f, 0.25740f, 0.52132f, 0.33185f, -0.12349f, 0.55360f, 0.33842f, -0.15000f, 0.57740f, 0.23270f, 0.31959f, -0.07043f,
  0.23791f, 0.29913f, 0.18730f, 0.23989f, 0.29634f, 0.21438f, 0.24235f, 0.29403f, 0.24317f, 0.24488f, 0.29378f, 0.26924f,
  0.24877f, 0.29609f, 0.29425f, 0.25397f, 0.29991f, 0.32029f, 0.26014f, 0.30453f, 0.34592f, 0.26743f, 0.30955f, 0.37072f,
  0.27601f, 0.31468f, 0.39488f, 0.28585f, 0.31949f, 0.41878f, 0.29698f, 0.32326f, 0.44293f, 0.30824f, 0.32373f, 0.46793f,
  0.32023f, 0.31807f, 0.49420f, 0.33193f, 0.29657f, 0.52252f, 0.33870f, 0.19318f, 0.55441f, 0.33902f, -0.15000f, 0.58044f,
  0.25382f, 0.34727f, -0.07862f, 0.25907f, 0.32728f, 0.20919f, 0.26075f, 0.32507f, 0.23132f, 0.26272f, 0.32302f, 0.25471f,
  0.26466f, 0.32196f, 0.27794f, 0.26697f, 0.32258f, 0.30010f, 0.27058f, 0.32502f, 0.32289f, 0.27523f, 0.32857f, 0.34739f,
  0.28091f, 0.33269f, 0.37221f, 0.28770f, 0.33698f, 0.39665f, 0.29580f, 0.34106f, 0.42083f, 0.30531f, 0.34441f, 0.44518f,
  0.31613f, 0.34595f, 0.47016f, 0.32703f, 0.34266f, 0.49645f, 0.33791f, 0.32860f, 0.52476f, 0.34514f, 0.27424f, 0.55660f,
  0.33896f, -0.15000f, 0.58438f, 0.27499f, 0.37311f, -0.08324f, 0.27929f, 0.35376f, 0.22954f, 0.28076f, 0.35200f, 0.24883f,
  0.28233f, 0.35034f, 0.26791f, 0.28377f, 0.34929f, 0.28811f, 0.28527f, 0.34899f, 0.30842f, 0.28732f, 0.35018f, 0.32878f,
  0.29057f, 0.35272f, 0.35055f, 0.29475f, 0.35611f, 0.37430f, 0.30006f, 0.35984f, 0.39878f, 0.30662f, 0.36355f, 0.42329f,
  0.31454f, 0.36672f, 0.44795f, 0.32382f, 0.36849f, 0.47319f, 0.33427f, 0.36722f, 0.49956f, 0.34416f, 0.35802f, 0.52799f,
  0.35119f, 0.32485f, 0.55990f, 0.34251f, 0.16176f, 0.58894f, 0.29622f, 0.39834f, -0.08626f, 0.29869f, 0.37940f, 0.24885f,
  0.30002f, 0.37804f, 0.26645f, 0.30125f, 0.37683f, 0.28236f, 0.30231f, 0.37598f, 0.29973f, 0.30332f, 0.37546f, 0.31823f,
  0.30443f, 0.37580f, 0.33710f, 0.30620f, 0.37740f, 0.35673f, 0.30911f, 0.38004f, 0.37810f, 0.31285f, 0.38331f, 0.40159f,
  0.31790f, 0.38676f, 0.42618f, 0.32428f, 0.38992f, 0.45122f, 0.33199f, 0.39202f, 0.47684f, 0.34092f, 0.39181f, 0.50353f,
  0.35040f, 0.38641f, 0.53214f, 0.35675f, 0.36528f, 0.56427f, 0.35006f, 0.29859f, 0.59330f, 0.31751f, 0.42399f, -0.11303f,
  0.31764f, 0.40487f, 0.26763f, 0.31868f, 0.40371f, 0.28411f, 0.31964f, 0.40289f, 0.29785f, 0.32037f, 0.40232f, 0.31279f,
  0.32099f, 0.40192f, 0.32945f, 0.32155f, 0.40194f, 0.34707f, 0.32232f, 0.40281f, 0.36535f, 0.32379f, 0.40475f, 0.38478f,
  0.32632f, 0.40755f, 0.40618f, 0.32961f, 0.41081f, 0.42986f, 0.33427f, 0.41400f, 0.45500f, 0.34029f, 0.41648f, 0.48106f,
  0.34754f, 0.41724f, 0.50823f, 0.35552f, 0.41426f, 0.53727f, 0.36142f, 0.40125f, 0.56975f, 0.35495f, 0.36452f, 0.59901f,
  0.33895f, 0.45052f, -0.14794f, 0.33671f, 0.43123f, 0.28660f, 0.33688f, 0.42949f, 0.30186f, 0.33759f, 0.42899f, 0.31420f,
  0.33798f, 0.42871f, 0.32718f, 0.33826f, 0.42851f, 0.34212f, 0.33840f, 0.42853f, 0.35851f, 0.33854f, 0.42910f, 0.37583f,
  0.33897f, 0.43047f, 0.39404f, 0.34003f, 0.43279f, 0.41366f, 0.34202f, 0.43580f, 0.43541f, 0.34457f, 0.43908f, 0.45968f,
  0.34848f, 0.44198f, 0.48587f, 0.35370f, 0.44367f, 0.51361f, 0.35973f, 0.44270f, 0.54331f, 0.36394f, 0.43508f, 0.57642f,
  0.35660f, 0.41382f, 0.60617f, 0.36027f, 0.47822f, -0.13429f, 0.35565f, 0.45868f, 0.30553f, 0.35463f, 0.45586f, 0.31977f,
  0.35505f, 0.45563f, 0.33122f, 0.35511f, 0.45558f, 0.34281f, 0.35505f, 0.45558f, 0.35628f, 0.35486f, 0.45583f, 0.37156f,
  0.35452f, 0.45641f, 0.38806f, 0.35415f, 0.45749f, 0.40544f, 0.35401f, 0.45934f, 0.42388f, 0.35435f, 0.46203f, 0.44395f,
  0.35535f, 0.46530f, 0.46642f, 0.35662f, 0.46866f, 0.49177f, 0.35907f, 0.47132f, 0.51973f, 0.36233f, 0.47219f, 0.55020f,
  0.36348f, 0.46873f, 0.58430f, 0.35233f, 0.45680f, 0.61493f, 0.38034f, 0.50823f, -0.07000f, 0.37403f, 0.48758f, 0.32405f,
  0.37204f, 0.48371f, 0.33812f, 0.37182f, 0.48343f, 0.34880f, 0.37160f, 0.48352f, 0.35961f, 0.37123f, 0.48374f, 0.37203f,
  0.37073f, 0.48431f, 0.38640f, 0.36992f, 0.48507f, 0.40218f, 0.36882f, 0.48610f, 0.41893f, 0.36762f, 0.48764f, 0.43659f,
  0.36648f, 0.48996f, 0.45552f, 0.36550f, 0.49309f, 0.47639f, 0.36462f, 0.49676f, 0.50005f, 0.36345f, 0.50040f, 0.52721f,
  0.36243f, 0.50311f, 0.55808f, 0.35806f, 0.50329f, 0.59342f, 0.33746f, 0.49806f, 0.62542f, 0.39475f, 0.54522f, -0.10680f,
  0.39150f, 0.51935f, 0.34166f, 0.38887f, 0.51474f, 0.35688f, 0.38763f, 0.51331f, 0.36708f, 0.38706f, 0.51341f, 0.37763f,
  0.38643f, 0.51390f, 0.38954f, 0.38554f, 0.51475f, 0.40328f, 0.38420f, 0.51574f, 0.41851f, 0.38234f, 0.51684f, 0.43478f,
  0.38005f, 0.51825f, 0.45193f, 0.37742f, 0.52026f, 0.47014f, 0.37442f, 0.52314f, 0.48991f, 0.37082f, 0.52690f, 0.51206f,
  0.36600f, 0.53131f, 0.53765f, 0.35850f, 0.53586f, 0.56789f, 0.34282f, 0.53958f, 0.60413f, 0.29458f, 0.53997f, 0.63797f,
  0.38244f, 0.58821f, -0.15000f, 0.40469f, 0.55690f, 0.35339f, 0.40270f, 0.55054f, 0.37444f, 0.40114f, 0.54763f, 0.38598f,
  0.40016f, 0.54712f, 0.39690f, 0.39918f, 0.54761f, 0.40891f, 0.39785f, 0.54859f, 0.42253f, 0.39589f, 0.54971f, 0.43757f,
  0.39314f, 0.55086f, 0.45363f, 0.38959f, 0.55218f, 0.47052f, 0.38517f, 0.55398f, 0.48833f, 0.37966f, 0.55660f, 0.50748f,
  0.37239f, 0.56031f, 0.52865f, 0.36179f, 0.56525f, 0.55293f, 0.34352f, 0.57138f, 0.58191f, 0.29715f, 0.57860f, 0.61814f,
  -0.14233f, 0.58433f, 0.65382f, 0.23282f, 0.62642f, -0.15000f, 0.23962f, 0.62408f, -0.15000f, 0.37958f, 0.60251f, 0.35742f,
  0.39856f, 0.59276f, 0.39712f, 0.40114f, 0.58963f, 0.41377f, 0.40117f, 0.58908f, 0.42837f, 0.40012f, 0.58954f, 0.44357f,
  0.39805f, 0.59030f, 0.45965f, 0.39480f, 0.59108f, 0.47635f, 0.39010f, 0.59203f, 0.49357f, 0.38362f, 0.59347f, 0.51148f,
  0.37461f, 0.59579f, 0.53048f, 0.36126f, 0.59940f, 0.55131f, 0.33862f, 0.60475f, 0.57502f, 0.28691f, 0.61234f, 0.60336f,
  -0.15000f, 0.62220f, 0.63864f, -0.15000f, 0.62544f, 0.66552f, 0.28841f, 0.65440f, -0.15000f, 0.17950f, 0.70116f, -0.15000f,
  0.09583f, 0.64185f, 0.08328f, 0.01000f, 0.64375f, 0.22328f, -0.15000f, 0.63722f, 0.36406f, -0.15000f, 0.66853f, 0.37528f,
  -0.15000f, 0.64631f, 0.41874f, -0.15000f, 0.65900f, 0.45662f, -0.15000f, 0.67783f, 0.51195f, -0.15000f, 0.67593f, 0.53531f,
  -0.15000f, 0.67877f, 0.56306f, -0.15000f, 0.68394f, 0.58954f, -0.15000f, 0.68033f, 0.60254f, 0.21102f, 0.64230f, 0.59903f,
  -0.15000f, 0.64756f, 0.62433f, -0.15000f, 0.65385f, 0.65356f, -0.15000f, 0.67327f, 0.69453f, 0.23439f, -0.15000f, -0.15000f,
  0.22781f, -0.15000f, 0.03984f, 0.22169f, -0.15000f, 0.16047f, 0.21290f, -0.15000f, 0.22621f, 0.20382f, -0.07798f, 0.26979f,
  0.19589f, -0.06680f, 0.30558f, 0.19356f, -0.06254f, 0.33519f, 0.19332f, -0.13064f, 0.36308f, 0.20554f, -0.12021f, 0.38651f,
  0.22243f, -0.11156f, 0.40919f, 0.24230f, -0.10528f, 0.43152f, 0.26354f, -0.10332f, 0.45377f, 0.28373f, -0.15000f, 0.47666f,
  0.30297f, -0.15000f, 0.49789f, 0.31501f, -0.15000f, 0.51577f, 0.32928f, -0.15000f, 0.53828f, 0.35582f, -0.15000f, 0.56568f,
  0.23051f, 0.05906f, -0.14581f, 0.21632f, 0.10801f, 0.10089f, 0.20994f, 0.13160f, 0.17707f, 0.20895f, 0.14713f, 0.21910f,
  0.21161f, 0.16406f, 0.25664f, 0.21622f, 0.18084f, 0.28945f, 0.22356f, 0.19623f, 0.31817f, 0.23277f, 0.20890f, 0.34472f,
  0.24317f, 0.21818f, 0.37012f, 0.25457f, 0.22332f, 0.39491f, 0.26701f, 0.22254f, 0.41951f, 0.28058f, 0.21121f, 0.44435f,
  0.29512f, 0.17364f, 0.46994f, 0.31011f, -0.03633f, 0.49708f, 0.32400f, -0.15000f, 0.52042f, 0.33393f, -0.15000f, 0.54148f,
  0.35591f, -0.15000f, 0.56746f, 0.23301f, 0.17188f, -0.13590f, 0.22015f, 0.18050f, 0.12551f, 0.21559f, 0.18416f, 0.18290f,
  0.21494f, 0.18772f, 0.22168f, 0.21844f, 0.19832f, 0.25752f, 0.22364f, 0.21033f, 0.28893f, 0.23115f, 0.22304f, 0.31679f,
  0.24046f, 0.23508f, 0.34265f, 0.25091f, 0.24549f, 0.36745f, 0.26229f, 0.25368f, 0.39184f, 0.27462f, 0.25875f, 0.41625f,
  0.28787f, 0.25876f, 0.44087f, 0.30188f, 0.24924f, 0.46600f, 0.31639f, 0.21537f, 0.49240f, 0.33009f, -0.00160f, 0.52111f,
  0.33926f, -0.15000f, 0.54518f, 0.35721f, -0.15000f, 0.56958f, 0.23170f, 0.24350f, -0.09943f, 0.22639f, 0.22789f, 0.14676f,
  0.22565f, 0.22501f, 0.18864f, 0.22580f, 0.22580f, 0.22580f, 0.22930f, 0.23238f, 0.25980f, 0.23447f, 0.24016f, 0.28990f,
  0.24117f, 0.24866f, 0.31738f, 0.24960f, 0.25772f, 0.34314f, 0.25931f, 0.26653f, 0.36790f, 0.26993f, 0.27426f, 0.39206f,
  0.28132f, 0.28003f, 0.41592f, 0.29353f, 0.28264f, 0.43984f, 0.30678f, 0.27960f, 0.46455f, 0.32092f, 0.26395f, 0.49073f,
  0.33477f, 0.20530f, 0.51908f, 0.34473f, -0.15000f, 0.54866f, 0.35774f, -0.15000f, 0.57198f, 0.23980f, 0.28546f, -0.07356f,
  0.23918f, 0.26565f, 0.16920f, 0.23984f, 0.26242f, 0.20163f, 0.24101f, 0.26086f, 0.23406f, 0.24285f, 0.26324f, 0.26329f,
  0.24738f, 0.26840f, 0.29166f, 0.25312f, 0.27448f, 0.31858f, 0.26016f, 0.28100f, 0.34421f, 0.26871f, 0.28784f, 0.36890f,
  0.27851f, 0.29446f, 0.39305f, 0.28900f, 0.29984f, 0.41705f, 0.30041f, 0.30306f, 0.44109f, 0.31269f, 0.30227f, 0.46552f,
  0.32572f, 0.29337f, 0.49095f, 0.33902f, 0.26241f, 0.51856f, 0.34948f, 0.03147f, 0.55007f, 0.35833f, -0.15000f, 0.57443f,
  0.25332f, 0.31793f, -0.06662f, 0.25505f, 0.29749f, 0.19107f, 0.25611f, 0.29486f, 0.21675f, 0.25757f, 0.29257f, 0.24429f,
  0.25894f, 0.29257f, 0.26987f, 0.26162f, 0.29520f, 0.29457f, 0.26636f, 0.29955f, 0.32025f, 0.27227f, 0.30465f, 0.34564f,
  0.27931f, 0.31000f, 0.37041f, 0.28768f, 0.31534f, 0.39465f, 0.29741f, 0.32023f, 0.41864f, 0.30797f, 0.32357f, 0.44277f,
  0.31931f, 0.32382f, 0.46737f, 0.33151f, 0.31818f, 0.49288f, 0.34402f, 0.29838f, 0.52011f, 0.35455f, 0.21612f, 0.55084f,
  0.35923f, -0.15000f, 0.57717f, 0.26972f, 0.34573f, -0.04615f, 0.27215f, 0.32606f, 0.21171f, 0.27326f, 0.32395f, 0.23310f,
  0.27466f, 0.32190f, 0.25580f, 0.27607f, 0.32087f, 0.27864f, 0.27756f, 0.32169f, 0.30058f, 0.28056f, 0.32439f, 0.32322f,
  0.28521f, 0.32827f, 0.34756f, 0.29108f, 0.33273f, 0.37223f, 0.29808f, 0.33726f, 0.39665f, 0.30637f, 0.34145f, 0.42083f,
  0.31600f, 0.34473f, 0.44506f, 0.32660f, 0.34583f, 0.46975f, 0.33780f, 0.34228f, 0.49543f, 0.34952f, 0.32878f, 0.52275f,
  0.35982f, 0.28156f, 0.55330f, 0.36007f, -0.15000f, 0.58076f, 0.28743f, 0.37193f, -0.07587f, 0.28982f, 0.35285f, 0.23123f,
  0.29093f, 0.35116f, 0.25007f, 0.29213f, 0.34957f, 0.26872f, 0.29342f, 0.34836f, 0.28881f, 0.29451f, 0.34825f, 0.30892f,
  0.29608f, 0.34958f, 0.32917f, 0.29911f, 0.35232f, 0.35089f, 0.30354f, 0.35592f, 0.37461f, 0.30930f, 0.35987f, 0.39903f,
  0.31626f, 0.36368f, 0.42346f, 0.32450f, 0.36676f, 0.44795f, 0.33405f, 0.36829f, 0.47283f, 0.34456f, 0.36654f, 0.49864f,
  0.35531f, 0.35734f, 0.52616f, 0.36512f, 0.32712f, 0.55682f, 0.36625f, 0.21968f, 0.58425f, 0.30650f, 0.39710f, -0.09463f,
  0.30775f, 0.37871f, 0.24990f, 0.30881f, 0.37740f, 0.26723f, 0.30982f, 0.37626f, 0.28290f, 0.31090f, 0.37522f, 0.30038f,
  0.31172f, 0.37486f, 0.31870f, 0.31258f, 0.37534f, 0.33751f, 0.31412f, 0.37705f, 0.35709f, 0.31702f, 0.37984f, 0.37848f,
  0.32117f, 0.38323f, 0.40200f, 0.32674f, 0.38673f, 0.42649f, 0.33361f, 0.38977f, 0.45132f, 0.34175f, 0.39159f, 0.47656f,
  0.35115f, 0.39099f, 0.50266f, 0.36122f, 0.38519f, 0.53041f, 0.37023f, 0.36523f, 0.56134f, 0.37173f, 0.31109f, 0.58889f,
  0.32652f, 0.42219f, -0.10673f, 0.32578f, 0.40420f, 0.26802f, 0.32676f, 0.40325f, 0.28447f, 0.32758f, 0.40249f, 0.29811f,
  0.32843f, 0.40176f, 0.31331f, 0.32898f, 0.40149f, 0.32984f, 0.32943f, 0.40164f, 0.34742f, 0.33006f, 0.40261f, 0.36571f,
  0.33145f, 0.40463f, 0.38514f, 0.33409f, 0.40747f, 0.40655f, 0.33784f, 0.41071f, 0.43020f, 0.34309f, 0.41374f, 0.45515f,
  0.34970f, 0.41591f, 0.48084f, 0.35759f, 0.41620f, 0.50742f, 0.36655f, 0.41277f, 0.53558f, 0.37483f, 0.39992f, 0.56692f,
  0.37593f, 0.36792f, 0.59480f, 0.34723f, 0.44772f, -0.08801f, 0.34387f, 0.42985f, 0.28577f, 0.34469f, 0.42919f, 0.30180f,
  0.34531f, 0.42875f, 0.31413f, 0.34592f, 0.42834f, 0.32752f, 0.34619f, 0.42827f, 0.34237f, 0.34630f, 0.42842f, 0.35875f,
  0.34634f, 0.42903f, 0.37607f, 0.34667f, 0.43042f, 0.39427f, 0.34774f, 0.43272f, 0.41385f, 0.34993f, 0.43566f, 0.43557f,
  0.35304f, 0.43877f, 0.45973f, 0.35767f, 0.44132f, 0.48564f, 0.36373f, 0.44249f, 0.51282f, 0.37100f, 0.44091f, 0.54167f,
  0.37807f, 0.43307f, 0.57366f, 0.37819f, 0.41363f, 0.60210f, 0.36826f, 0.47520f, -0.14811f, 0.36225f, 0.45653f, 0.30347f,
  0.36253f, 0.45572f, 0.31923f, 0.36294f, 0.45554f, 0.33084f, 0.36326f, 0.45544f, 0.34285f, 0.36322f, 0.45556f, 0.35631f,
  0.36298f, 0.45584f, 0.37154f, 0.36255f, 0.45639f, 0.38800f, 0.36209f, 0.45742f, 0.40537f, 0.36194f, 0.45921f, 0.42377f,
  0.36241f, 0.46181f, 0.44379f, 0.36375f, 0.46491f, 0.46616f, 0.36577f, 0.46795f, 0.49132f, 0.36929f, 0.47006f, 0.51884f,
  0.37419f, 0.47023f, 0.54858f, 0.37889f, 0.46618f, 0.58160f, 0.37677f, 0.45486f, 0.61092f, 0.38902f, 0.50431f, -0.11574f,
  0.38090f, 0.48507f, 0.32104f, 0.38018f, 0.48345f, 0.33678f, 0.38037f, 0.48349f, 0.34818f, 0.38030f, 0.48364f, 0.35925f,
  0.37994f, 0.48393f, 0.37166f, 0.37930f, 0.48434f, 0.38589f, 0.37837f, 0.48495f, 0.40157f, 0.37721f, 0.48586f, 0.41829f,
  0.37602f, 0.48732f, 0.43596f, 0.37503f, 0.48953f, 0.45486f, 0.37438f, 0.49250f, 0.47564f, 0.37416f, 0.49590f, 0.49913f,
  0.37424f, 0.49907f, 0.52601f, 0.37544f, 0.50108f, 0.55635f, 0.37602f, 0.50044f, 0.59071f, 0.36852f, 0.49505f, 0.62141f,
  0.40767f, 0.53900f, -0.10376f, 0.39936f, 0.51637f, 0.33767f, 0.39741f, 0.51325f, 0.35429f, 0.39726f, 0.51346f, 0.36599f,
  0.39676f, 0.51377f, 0.37667f, 0.39603f, 0.51415f, 0.38851f, 0.39496f, 0.51467f, 0.40202f, 0.39347f, 0.51534f, 0.41706f,
  0.39157f, 0.51624f, 0.43328f, 0.38935f, 0.51753f, 0.45045f, 0.38694f, 0.51944f, 0.46868f, 0.38440f, 0.52217f, 0.48842f,
  0.38163f, 0.52573f, 0.51047f, 0.37835f, 0.52981f, 0.53587f, 0.37397f, 0.53377f, 0.56575f, 0.36643f, 0.53658f, 0.60123f,
  0.34565f, 0.53633f, 0.63378f, 0.41341f, 0.57876f, -0.14588f, 0.41601f, 0.55237f, 0.34972f, 0.41325f, 0.54669f, 0.37067f,
  0.41255f, 0.54694f, 0.38350f, 0.41173f, 0.54724f, 0.39487f, 0.41063f, 0.54761f, 0.40683f, 0.40909f, 0.54809f, 0.42016f,
  0.40699f, 0.54871f, 0.43493f, 0.40427f, 0.54956f, 0.45088f, 0.40092f, 0.55073f, 0.46779f, 0.39695f, 0.55247f, 0.48572f,
  0.39226f, 0.55503f, 0.50494f, 0.38644f, 0.55862f, 0.52612f, 0.37861f, 0.56331f, 0.55028f, 0.36639f, 0.56900f, 0.57898f,
  0.34096f, 0.57538f, 0.61459f, 0.26743f, 0.58024f, 0.64905f, 0.38986f, 0.61447f, -0.15000f, 0.37646f, 0.61430f, -0.01511f,
  0.41880f, 0.59042f, 0.37347f, 0.41964f, 0.58806f, 0.39519f, 0.41930f, 0.58778f, 0.41057f, 0.41841f, 0.58766f, 0.42492f,
  0.41685f, 0.58769f, 0.43971f, 0.41444f, 0.58790f, 0.45537f, 0.41101f, 0.58836f, 0.47185f, 0.40642f, 0.58931f, 0.48915f,
  0.40046f, 0.59086f, 0.50728f, 0.39275f, 0.59327f, 0.52653f, 0.38228f, 0.59686f, 0.54748f, 0.36619f, 0.60205f, 0.57117f,
  0.33548f, 0.60925f, 0.59926f, 0.22733f, 0.61919f, 0.63482f, -0.15000f, 0.62718f, 0.66802f, 0.33666f, 0.65063f, -0.15000f,
  0.30743f, 0.65578f, -0.15000f, 0.19424f, 0.70928f, -0.15000f, 0.17035f, 0.64020f, 0.07917f, -0.15000f, 0.64735f, 0.26057f,
  -0.15000f, 0.66825f, 0.31393f, -0.15000f, 0.66712f, 0.39934f, -0.15000f, 0.67023f, 0.45094f, -0.15000f, 0.67023f, 0.48773f,
  -0.15000f, 0.67706f, 0.52699f, -0.15000f, 0.68093f, 0.55843f, -0.15000f, 0.68651f, 0.58670f, -0.15000f, 0.68490f, 0.60358f,
  0.31713f, 0.63836f, 0.59374f, 0.17254f, 0.64692f, 0.62240f, -0.15000f, 0.65675f, 0.65586f, -0.15000f, 0.67517f, 0.69651f,
  0.27153f, -0.15000f, -0.15000f, 0.26627f, -0.13903f, 0.04772f, 0.26147f, -0.11399f, 0.15240f, 0.25623f, -0.14064f, 0.21934f,
  0.24886f, -0.09975f, 0.26311f, 0.24386f, -0.06717f, 0.29796f, 0.23735f, -0.12515f, 0.33173f, 0.23602f, -0.11721f, 0.35922f,
  0.24095f, -0.10821f, 0.38412f, 0.25144f, -0.10015f, 0.40764f, 0.26464f, -0.15000f, 0.43157f, 0.28229f, -0.15000f, 0.45390f,
  0.30037f, -0.15000f, 0.47601f, 0.31682f, -0.15000f, 0.49691f, 0.32883f, -0.15000f, 0.51551f, 0.34243f, -0.15000f, 0.53816f,
  0.36966f, -0.15000f, 0.56494f, 0.26698f, 0.06933f, -0.14081f, 0.25213f, 0.11874f, 0.11036f, 0.24826f, 0.14058f, 0.17865f,
  0.24421f, 0.16073f, 0.22418f, 0.24506f, 0.17578f, 0.25531f, 0.24818f, 0.18994f, 0.28611f, 0.25193f, 0.20270f, 0.31567f,
  0.25728f, 0.21373f, 0.34311f, 0.26439f, 0.22213f, 0.36909f, 0.27320f, 0.22679f, 0.39420f, 0.28370f, 0.22581f, 0.41894f,
  0.29586f, 0.21473f, 0.44377f, 0.30952f, 0.17904f, 0.46926f, 0.32427f, -0.00609f, 0.49619f, 0.33790f, -0.14923f, 0.52016f,
  0.34724f, -0.15000f, 0.54117f, 0.37030f, -0.15000f, 0.56677f, 0.26965f, 0.15706f, -0.14623f, 0.25475f, 0.18243f, 0.13376f,
  0.25039f, 0.19175f, 0.18882f, 0.24725f, 0.19815f, 0.22753f, 0.24818f, 0.20503f, 0.25666f, 0.25165f, 0.21593f, 0.28632f,
  0.25612f, 0.22736f, 0.31479f, 0.26207f, 0.23836f, 0.34139f, 0.26966f, 0.24817f, 0.36676f, 0.27879f, 0.25594f, 0.39147f,
  0.28940f, 0.26066f, 0.41595f, 0.30141f, 0.26045f, 0.44053f, 0.31465f, 0.25096f, 0.46557f, 0.32885f, 0.21826f, 0.49179f,
  0.34313f, 0.03224f, 0.52018f, 0.35267f, -0.15000f, 0.54454f, 0.37159f, -0.15000f, 0.56923f, 0.26977f, 0.23124f, -0.14269f,
  0.25759f, 0.22961f, 0.15636f, 0.25527f, 0.23027f, 0.19621f, 0.25372f, 0.23183f, 0.23111f, 0.25426f, 0.23468f, 0.25951f,
  0.25783f, 0.24239f, 0.28833f, 0.26263f, 0.25097f, 0.31591f, 0.26859f, 0.25972f, 0.34208f, 0.27597f, 0.26823f, 0.36718f,
  0.28474f, 0.27574f, 0.39160f, 0.29481f, 0.28134f, 0.41567f, 0.30612f, 0.28376f, 0.43972f, 0.31866f, 0.28053f, 0.46428f,
  0.33236f, 0.26515f, 0.49007f, 0.34655f, 0.20989f, 0.51804f, 0.35794f, -0.15000f, 0.54749f, 0.37267f, -0.15000f, 0.57184f,
  0.26978f, 0.28079f, -0.11315f, 0.26315f, 0.26473f, 0.17642f, 0.26261f, 0.26277f, 0.20573f, 0.26264f, 0.26162f, 0.23563f,
  0.26336f, 0.26336f, 0.26336f, 0.26651f, 0.26884f, 0.29126f, 0.27116f, 0.27536f, 0.31775f, 0.27683f, 0.28218f, 0.34339f,
  0.28369f, 0.28900f, 0.36832f, 0.29189f, 0.29541f, 0.39275f, 0.30139f, 0.30071f, 0.41691f, 0.31215f, 0.30381f, 0.44110f,
  0.32408f, 0.30281f, 0.46567f, 0.33702f, 0.29360f, 0.49113f, 0.35043f, 0.26295f, 0.51825f, 0.36245f, 0.07430f, 0.54872f,
  0.37383f, -0.15000f, 0.57449f, 0.27663f, 0.31546f, -0.09961f, 0.27390f, 0.29603f, 0.19595f, 0.27408f, 0.29384f, 0.21972f,
  0.27472f, 0.29194f, 0.24527f, 0.27577f, 0.29211f, 0.27028f, 0.27730f, 0.29476f, 0.29495f, 0.28119f, 0.29948f, 0.32030f,
  0.28638f, 0.30498f, 0.34537f, 0.29261f, 0.31063f, 0.37007f, 0.30014f, 0.31613f, 0.39440f, 0.30892f, 0.32090f, 0.41859f,
  0.31886f, 0.32403f, 0.44289f, 0.33003f, 0.32411f, 0.46761f, 0.34231f, 0.31814f, 0.49325f, 0.35527f, 0.29768f, 0.52053f,
  0.36714f, 0.21613f, 0.55078f, 0.37481f, -0.15000f, 0.57727f, 0.28823f, 0.34413f, -0.07501f, 0.28742f, 0.32468f, 0.21498f,
  0.28796f, 0.32276f, 0.23534f, 0.28879f, 0.32094f, 0.25686f, 0.28985f, 0.32011f, 0.27914f, 0.29072f, 0.32111f, 0.30110f,
  0.29282f, 0.32391f, 0.32369f, 0.29703f, 0.32810f, 0.34785f, 0.30256f, 0.33286f, 0.37232f, 0.30919f, 0.33761f, 0.39667f,
  0.31711f, 0.34192f, 0.42091f, 0.32645f, 0.34520f, 0.44523f, 0.33667f, 0.34593f, 0.47010f, 0.34808f, 0.34208f, 0.49589f,
  0.36035f, 0.32794f, 0.52335f, 0.37200f, 0.27940f, 0.55378f, 0.37584f, -0.15000f, 0.58069f, 0.30263f, 0.37039f, -0.06488f,
  0.30235f, 0.35173f, 0.23330f, 0.30307f, 0.35015f, 0.25157f, 0.30392f, 0.34869f, 0.26959f, 0.30493f, 0.34759f, 0.28933f,
  0.30575f, 0.34767f, 0.30937f, 0.30668f, 0.34912f, 0.32965f, 0.30915f, 0.35200f, 0.35137f, 0.31344f, 0.35580f, 0.37503f,
  0.31916f, 0.35996f, 0.39935f, 0.32608f, 0.36389f, 0.42375f, 0.33428f, 0.36701f, 0.44829f, 0.34386f, 0.36846f, 0.47326f,
  0.35436f, 0.36627f, 0.49923f, 0.36574f, 0.35649f, 0.52687f, 0.37689f, 0.32500f, 0.55751f, 0.38118f, 0.21631f, 0.58457f,
  0.31905f, 0.39577f, -0.07906f, 0.31825f, 0.37786f, 0.25108f, 0.31905f, 0.37663f, 0.26809f, 0.31983f, 0.37558f, 0.28345f,
  0.32074f, 0.37464f, 0.30073f, 0.32150f, 0.37434f, 0.31908f, 0.32204f, 0.37501f, 0.33792f, 0.32313f, 0.37681f, 0.35753f,
  0.32574f, 0.37971f, 0.37897f, 0.32996f, 0.38323f, 0.40252f, 0.33572f, 0.38684f, 0.42701f, 0.34278f, 0.38992f, 0.45185f,
  0.35113f, 0.39167f, 0.47715f, 0.36084f, 0.39085f, 0.50335f, 0.37133f, 0.38440f, 0.53125f, 0.38171f, 0.36337f, 0.56216f,
  0.38606f, 0.30779f, 0.58942f, 0.33712f, 0.42089f, -0.08987f, 0.33488f, 0.40358f, 0.26847f, 0.33568f, 0.40270f, 0.28478f,
  0.33637f, 0.40202f, 0.29829f, 0.33712f, 0.40139f, 0.31341f, 0.33776f, 0.40110f, 0.33011f, 0.33809f, 0.40144f, 0.34772f,
  0.33846f, 0.40253f, 0.36608f, 0.33958f, 0.40461f, 0.38556f, 0.34213f, 0.40754f, 0.40706f, 0.34612f, 0.41084f, 0.43081f,
  0.35173f, 0.41390f, 0.45584f, 0.35872f, 0.41600f, 0.48161f, 0.36706f, 0.41608f, 0.50828f, 0.37670f, 0.41221f, 0.53655f,
  0.38616f, 0.39834f, 0.56786f, 0.39004f, 0.36515f, 0.59547f, 0.35645f, 0.44644f, -0.09748f, 0.35212f, 0.42943f, 0.28560f,
  0.35281f, 0.42883f, 0.30160f, 0.35336f, 0.42846f, 0.31393f, 0.35392f, 0.42816f, 0.32732f, 0.35437f, 0.42805f, 0.34248f,
  0.35447f, 0.42838f, 0.35890f, 0.35441f, 0.42913f, 0.37633f, 0.35457f, 0.43059f, 0.39462f, 0.35553f, 0.43294f, 0.41430f,
  0.35778f, 0.43594f, 0.43615f, 0.36126f, 0.43906f, 0.46048f, 0.36641f, 0.44154f, 0.48654f, 0.37309f, 0.44251f, 0.51386f,
  0.38116f, 0.44051f, 0.54281f, 0.38968f, 0.43187f, 0.57473f, 0.39254f, 0.41132f, 0.60289f, 0.37668f, 0.47334f, -0.13264f,
  0.36989f, 0.45603f, 0.30249f, 0.37027f, 0.45553f, 0.31853f, 0.37065f, 0.45544f, 0.33022f, 0.37099f, 0.45542f, 0.34238f,
  0.37117f, 0.45556f, 0.35617f, 0.37097f, 0.45599f, 0.37147f, 0.37053f, 0.45669f, 0.38808f, 0.37000f, 0.45783f, 0.40561f,
  0.36978f, 0.45966f, 0.42414f, 0.37027f, 0.46229f, 0.44428f, 0.37180f, 0.46543f, 0.46684f, 0.37434f, 0.46842f, 0.49225f,
  0.37861f, 0.47034f, 0.52002f, 0.38453f, 0.47008f, 0.54988f, 0.39099f, 0.46528f, 0.58282f, 0.39224f, 0.45308f, 0.61184f,
  0.39730f, 0.50208f, -0.13254f, 0.38814f, 0.48416f, 0.31901f, 0.38791f, 0.48345f, 0.33549f, 0.38809f, 0.48359f, 0.34706f,
  0.38817f, 0.48379f, 0.35848f, 0.38798f, 0.48416f, 0.37117f, 0.38742f, 0.48474f, 0.38553f, 0.38653f, 0.48551f, 0.40140f,
  0.38537f, 0.48656f, 0.41835f, 0.38416f, 0.48808f, 0.43622f, 0.38319f, 0.49031f, 0.45528f, 0.38269f, 0.49331f, 0.47624f,
  0.38283f, 0.49670f, 0.49999f, 0.38368f, 0.49974f, 0.52718f, 0.38613f, 0.50134f, 0.55775f, 0.38907f, 0.49994f, 0.59208f,
  0.38626f, 0.49370f, 0.62246f, 0.41736f, 0.53532f, -0.15000f, 0.40673f, 0.51496f, 0.33450f, 0.40555f, 0.51344f, 0.35229f,
  0.40545f, 0.51376f, 0.36433f, 0.40523f, 0.51412f, 0.37557f, 0.40457f, 0.51467f, 0.38754f, 0.40358f, 0.51536f, 0.40124f,
  0.40215f, 0.51621f, 0.41654f, 0.40029f, 0.51727f, 0.43305f, 0.39809f, 0.51865f, 0.45052f, 0.39574f, 0.52061f, 0.46901f,
  0.39335f, 0.52335f, 0.48897f, 0.39092f, 0.52689f, 0.51123f, 0.38835f, 0.53087f, 0.53689f, 0.38549f, 0.53451f, 0.56705f,
  0.38145f, 0.53662f, 0.60263f, 0.36902f, 0.53552f, 0.63489f, 0.42968f, 0.57459f, -0.15000f, 0.42485f, 0.55044f, 0.34571f,
  0.42257f, 0.54705f, 0.36784f, 0.42216f, 0.54744f, 0.38148f, 0.42140f, 0.54790f, 0.39307f, 0.42034f, 0.54845f, 0.40524f,
  0.41886f, 0.54913f, 0.41884f, 0.41681f, 0.54997f, 0.43395f, 0.41413f, 0.55099f, 0.45028f, 0.41084f, 0.55229f, 0.46759f,
  0.40697f, 0.55407f, 0.48584f, 0.40251f, 0.55660f, 0.50533f, 0.39722f, 0.56012f, 0.52673f, 0.39045f, 0.56469f, 0.55109f,
  0.38055f, 0.57013f, 0.58000f, 0.36195f, 0.57596f, 0.61573f, 0.31767f, 0.58001f, 0.64996f, 0.43488f, 0.58770f, 0.32591f,
  0.42679f, 0.60151f, 0.28409f, 0.43416f, 0.58876f, 0.37234f, 0.43374f, 0.58862f, 0.39258f, 0.43295f, 0.58867f, 0.40796f,
  0.43174f, 0.58883f, 0.42252f, 0.42994f, 0.58913f, 0.43767f, 0.42737f, 0.58961f, 0.45379f, 0.42385f, 0.59029f, 0.47080f,
  0.41924f, 0.59130f, 0.48855f, 0.41340f, 0.59281f, 0.50704f, 0.40602f, 0.59512f, 0.52658f, 0.39630f, 0.59859f, 0.54776f,
  0.38235f, 0.60361f, 0.57162f, 0.35792f, 0.61056f, 0.59981f, 0.28997f, 0.62001f, 0.63535f, -0.15000f, 0.62938f, 0.67094f,
  0.36299f, 0.64801f, -0.15000f, 0.35964f, 0.65135f, -0.15000f, 0.33186f, 0.65741f, -0.15000f, 0.11800f, 0.72362f, -0.15000f,
  0.15424f, 0.65144f, 0.07294f, -0.15000f, 0.65631f, 0.24784f, 0.01000f, 0.66203f, 0.36814f, -0.15000f, 0.66936f, 0.42617f,
  -0.15000f, 0.67118f, 0.47419f, -0.15000f, 0.66949f, 0.50976f, -0.15000f, 0.68323f, 0.55127f, -0.15000f, 0.68499f, 0.57827f,
  -0.15000f, 0.67658f, 0.59468f, 0.34950f, 0.63986f, 0.59369f, 0.27256f, 0.64808f, 0.62237f, -0.15000f, 0.65995f, 0.65839f,
  -0.15000f, 0.67744f, 0.69874f, 0.29885f, -0.12663f, -0.12784f, 0.29484f, -0.12455f, 0.06240f, 0.29306f, -0.11628f, 0.14572f,
  0.28710f, -0.07867f, 0.21619f, 0.28343f, -0.11578f, 0.25991f, 0.27913f, -0.07493f, 0.29355f, 0.27664f, -0.12384f, 0.32543f,
  0.27426f, -0.09484f, 0.35384f, 0.27523f, -0.08786f, 0.38048f, 0.27987f, -0.15000f, 0.40651f, 0.29020f, -0.15000f, 0.43005f,
  0.30361f, -0.15000f, 0.45312f, 0.31801f, -0.15000f, 0.47571f, 0.33062f, -0.15000f, 0.49670f, 0.34205f, -0.14670f, 0.51623f,
  0.35430f, -0.15000f, 0.53841f, 0.38315f, -0.15000f, 0.56618f, 0.29756f, 0.08057f, -0.12676f, 0.28232f, 0.13105f, 0.12332f,
  0.27992f, 0.14856f, 0.18044f, 0.27629f, 0.16971f, 0.22854f, 0.27409f, 0.18596f, 0.25988f, 0.27553f, 0.19924f, 0.28596f,
  0.27863f, 0.21055f, 0.31314f, 0.28227f, 0.22006f, 0.34077f, 0.28715f, 0.22726f, 0.36745f, 0.29373f, 0.23114f, 0.39317f,
  0.30219f, 0.22968f, 0.41836f, 0.31263f, 0.21837f, 0.44348f, 0.32495f, 0.18304f, 0.46913f, 0.33887f, 0.00762f, 0.49608f,
  0.35153f, -0.15000f, 0.52092f, 0.35920f, -0.15000f, 0.54112f, 0.38404f, -0.15000f, 0.56788f, 0.29886f, 0.15303f, -0.15000f,
  0.28405f, 0.18650f, 0.14341f, 0.28058f, 0.19707f, 0.19251f, 0.27730f, 0.20725f, 0.23315f, 0.27555f, 0.21454f, 0.26145f,
  0.27712f, 0.22290f, 0.28634f, 0.28053f, 0.23295f, 0.31278f, 0.28478f, 0.24290f, 0.33960f, 0.29031f, 0.25182f, 0.36562f,
  0.29741f, 0.25894f, 0.39091f, 0.30618f, 0.26313f, 0.41577f, 0.31661f, 0.26242f, 0.44054f, 0.32863f, 0.25246f, 0.46571f,
  0.34204f, 0.21934f, 0.49196f, 0.35620f, 0.03652f, 0.52028f, 0.36484f, -0.15000f, 0.54420f, 0.38520f, -0.15000f, 0.57020f,
  0.30063f, 0.21967f, -0.15000f, 0.28602f, 0.23208f, 0.16496f, 0.28341f, 0.23550f, 0.20302f, 0.28082f, 0.23928f, 0.23776f,
  0.27963f, 0.24177f, 0.26430f, 0.28097f, 0.24624f, 0.28846f, 0.28451f, 0.25410f, 0.31444f, 0.28907f, 0.26259f, 0.34064f,
  0.29471f, 0.27068f, 0.36614f, 0.30169f, 0.27778f, 0.39095f, 0.31017f, 0.28304f, 0.41535f, 0.32019f, 0.28513f, 0.43972f,
  0.33176f, 0.28147f, 0.46451f, 0.34475f, 0.26549f, 0.49038f, 0.35870f, 0.20960f, 0.51823f, 0.37053f, -0.15000f, 0.54731f,
  0.38640f, -0.15000f, 0.57277f, 0.29995f, 0.27269f, -0.14219f, 0.28851f, 0.26625f, 0.18425f, 0.28725f, 0.26607f, 0.21261f,
  0.28623f, 0.26643f, 0.24145f, 0.28606f, 0.26784f, 0.26735f, 0.28692f, 0.27050f, 0.29144f, 0.29026f, 0.27665f, 0.31704f,
  0.29492f, 0.28363f, 0.34253f, 0.30056f, 0.29046f, 0.36763f, 0.30739f, 0.29675f, 0.39231f, 0.31560f, 0.30186f, 0.41671f,
  0.32527f, 0.30472f, 0.44110f, 0.33637f, 0.30340f, 0.46585f, 0.34880f, 0.29365f, 0.49148f, 0.36213f, 0.26190f, 0.51873f,
  0.37491f, 0.06675f, 0.54905f, 0.38748f, -0.15000f, 0.57542f, 0.30146f, 0.31138f, -0.12869f, 0.29403f, 0.29557f, 0.20194f,
  0.29367f, 0.29419f, 0.22418f, 0.29365f, 0.29301f, 0.24784f, 0.29421f, 0.29301f, 0.27139f, 0.29513f, 0.29513f, 0.29513f,
  0.29800f, 0.29992f, 0.32034f, 0.30232f, 0.30558f, 0.34514f, 0.30776f, 0.31144f, 0.36973f, 0.31425f, 0.31695f, 0.39421f,
  0.32199f, 0.32161f, 0.41857f, 0.33111f, 0.32460f, 0.44302f, 0.34165f, 0.32442f, 0.46790f, 0.35355f, 0.31798f, 0.49368f,
  0.36651f, 0.29656f, 0.52111f, 0.37920f, 0.21089f, 0.55151f, 0.38878f, -0.15000f, 0.57827f, 0.30849f, 0.34161f, -0.09853f,
  0.30392f, 0.32366f, 0.21889f, 0.30400f, 0.32210f, 0.23817f, 0.30435f, 0.32065f, 0.25822f, 0.30518f, 0.31999f, 0.27947f,
  0.30621f, 0.32110f, 0.30136f, 0.30753f, 0.32383f, 0.32412f, 0.31104f, 0.32819f, 0.34825f, 0.31602f, 0.33315f, 0.37249f,
  0.32210f, 0.33809f, 0.39674f, 0.32939f, 0.34249f, 0.42101f, 0.33784f, 0.34551f, 0.44553f, 0.34763f, 0.34604f, 0.47051f,
  0.35881f, 0.34179f, 0.49643f, 0.37117f, 0.32684f, 0.52402f, 0.38363f, 0.27576f, 0.55461f, 0.38995f, -0.15000f, 0.58154f,
  0.31948f, 0.36865f, -0.09963f, 0.31640f, 0.35063f, 0.23576f, 0.31677f, 0.34924f, 0.25337f, 0.31732f, 0.34799f, 0.27053f,
  0.31815f, 0.34712f, 0.28958f, 0.31906f, 0.34745f, 0.30952f, 0.31966f, 0.34901f, 0.33012f, 0.32141f, 0.35186f, 0.35196f,
  0.32534f, 0.35582f, 0.37562f, 0.33077f, 0.36014f, 0.39979f, 0.33735f, 0.36418f, 0.42413f, 0.34519f, 0.36731f, 0.44870f,
  0.35432f, 0.36853f, 0.47379f, 0.36461f, 0.36592f, 0.49988f, 0.37619f, 0.35545f, 0.52765f, 0.38816f, 0.32217f, 0.55845f,
  0.39447f, 0.20425f, 0.58560f, 0.33346f, 0.39343f, -0.00662f, 0.33043f, 0.37691f, 0.25243f, 0.33097f, 0.37578f, 0.26906f,
  0.33157f, 0.37486f, 0.28398f, 0.33234f, 0.37411f, 0.30088f, 0.33314f, 0.37402f, 0.31916f, 0.33360f, 0.37494f, 0.33822f,
  0.33416f, 0.37676f, 0.35803f, 0.33629f, 0.37970f, 0.37959f, 0.34038f, 0.38331f, 0.40320f, 0.34607f, 0.38700f, 0.42765f,
  0.35301f, 0.39010f, 0.45248f, 0.36124f, 0.39174f, 0.47783f, 0.37084f, 0.39060f, 0.50413f, 0.38148f, 0.38347f, 0.53216f,
  0.39272f, 0.36108f, 0.56322f, 0.39898f, 0.30169f, 0.59061f, 0.34939f, 0.41918f, -0.05855f, 0.34564f, 0.40292f, 0.26897f,
  0.34619f, 0.40203f, 0.28504f, 0.34677f, 0.40145f, 0.29837f, 0.34745f, 0.40097f, 0.31332f, 0.34812f, 0.40083f, 0.33006f,
  0.34850f, 0.40138f, 0.34786f, 0.34862f, 0.40263f, 0.36644f, 0.34932f, 0.40474f, 0.38606f, 0.35159f, 0.40771f, 0.40770f,
  0.35562f, 0.41104f, 0.43158f, 0.36134f, 0.41409f, 0.45666f, 0.36841f, 0.41608f, 0.48247f, 0.37687f, 0.41591f, 0.50922f,
  0.38676f, 0.41152f, 0.53761f, 0.39706f, 0.39649f, 0.56908f, 0.40283f, 0.36102f, 0.59683f, 0.36711f, 0.44486f, -0.06819f,
  0.36184f, 0.42907f, 0.28537f, 0.36226f, 0.42836f, 0.30122f, 0.36277f, 0.42809f, 0.31353f, 0.36330f, 0.42791f, 0.32691f,
  0.36380f, 0.42794f, 0.34220f, 0.36404f, 0.42840f, 0.35886f, 0.36391f, 0.42938f, 0.37649f, 0.36382f, 0.43092f, 0.39500f,
  0.36451f, 0.43329f, 0.41481f, 0.36664f, 0.43631f, 0.43683f, 0.37031f, 0.43941f, 0.46135f, 0.37574f, 0.44178f, 0.48756f,
  0.38273f, 0.44249f, 0.51499f, 0.39126f, 0.44003f, 0.54405f, 0.40069f, 0.43048f, 0.57614f, 0.40551f, 0.40835f, 0.60446f,
  0.38628f, 0.47193f, -0.14623f, 0.37889f, 0.45590f, 0.30151f, 0.37902f, 0.45527f, 0.31753f, 0.37940f, 0.45527f, 0.32931f,
  0.37974f, 0.45537f, 0.34156f, 0.38002f, 0.45563f, 0.35559f, 0.38002f, 0.45619f, 0.37119f, 0.37960f, 0.45711f, 0.38801f,
  0.37898f, 0.45839f, 0.40580f, 0.37857f, 0.46026f, 0.42454f, 0.37893f, 0.46291f, 0.44484f, 0.38050f, 0.46603f, 0.46761f,
  0.38338f, 0.46894f, 0.49329f, 0.38814f, 0.47062f, 0.52130f, 0.39474f, 0.46992f, 0.55134f, 0.40245f, 0.46437f, 0.58446f,
  0.40592f, 0.45104f, 0.61365f, 0.40630f, 0.50029f, -0.12343f, 0.39670f, 0.48411f, 0.31712f, 0.39633f, 0.48338f, 0.33382f,
  0.39652f, 0.48363f, 0.34557f, 0.39663f, 0.48396f, 0.35717f, 0.39662f, 0.48444f, 0.37025f, 0.39626f, 0.48518f, 0.38491f,
  0.39545f, 0.48616f, 0.40102f, 0.39429f, 0.48738f, 0.41828f, 0.39299f, 0.48899f, 0.43644f, 0.39194f, 0.49124f, 0.45573f,
  0.39145f, 0.49423f, 0.47690f, 0.39179f, 0.49759f, 0.50092f, 0.39318f, 0.50046f, 0.52847f, 0.39657f, 0.50167f, 0.55938f,
  0.40123f, 0.49961f, 0.59398f, -0.15000f, 0.37546f, 0.68515f, 0.42653f, 0.53233f, -0.15000f, 0.41517f, 0.51476f, 0.33145f,
  0.41403f, 0.51357f, 0.34982f, 0.41396f, 0.51404f, 0.36214f, 0.41378f, 0.51455f, 0.37365f, 0.41343f, 0.51519f, 0.38621f,
  0.41256f, 0.51608f, 0.40016f, 0.41124f, 0.51716f, 0.41576f, 0.40942f, 0.51842f, 0.43264f, 0.40721f, 0.51993f, 0.45048f,
  0.40483f, 0.52193f, 0.46930f, 0.40248f, 0.52467f, 0.48953f, 0.40025f, 0.52819f, 0.51206f, 0.39817f, 0.53209f, 0.53807f,
  0.39643f, 0.53547f, 0.56869f, 0.39489f, 0.53705f, 0.60475f, 0.38738f, 0.53527f, 0.63736f, 0.44320f, 0.57165f, -0.15000f,
  0.43391f, 0.54980f, 0.34125f, 0.43175f, 0.54736f, 0.36433f, 0.43135f, 0.54795f, 0.37839f, 0.43083f, 0.54856f, 0.39066f,
  0.42995f, 0.54929f, 0.40324f, 0.42855f, 0.55019f, 0.41715f, 0.42660f, 0.55128f, 0.43265f, 0.42399f, 0.55253f, 0.44944f,
  0.42073f, 0.55399f, 0.46723f, 0.41689f, 0.55586f, 0.48592f, 0.41255f, 0.55840f, 0.50578f, 0.40758f, 0.56190f, 0.52750f,
  0.40149f, 0.56643f, 0.55220f, 0.39314f, 0.57176f, 0.58154f, 0.37872f, 0.57730f, 0.61789f, 0.34714f, 0.58093f, 0.65269f,
  0.43976f, 0.61316f, -0.15000f, 0.44669f, 0.59664f, 0.30785f, 0.44652f, 0.58895f, 0.36778f, 0.44609f, 0.58918f, 0.38899f,
  0.44518f, 0.58953f, 0.40471f, 0.44386f, 0.58999f, 0.41957f, 0.44201f, 0.59058f, 0.43515f, 0.43940f, 0.59135f, 0.45181f,
  0.43589f, 0.59230f, 0.46943f, 0.43134f, 0.59351f, 0.48780f, 0.42564f, 0.59514f, 0.50687f, 0.41857f, 0.59749f, 0.52690f,
  0.40949f, 0.60096f, 0.54850f, 0.39673f, 0.60595f, 0.57275f, 0.37566f, 0.61288f, 0.60137f, 0.32383f, 0.62228f, 0.63751f,
  -0.15000f, 0.63179f, 0.67413f, 0.39454f, 0.64463f, -0.15000f, 0.39300f, 0.64906f, -0.15000f, 0.38430f, 0.65267f, -0.15000f,
  0.35929f, 0.65868f, -0.15000f, -0.06428f, 0.73103f, -0.15000f, -0.15000f, 0.66201f, -0.15000f, -0.15000f, 0.67809f, 0.10163f,
  -0.15000f, 0.67321f, 0.39456f, -0.14999f, 0.67231f, 0.46003f, -0.15000f, 0.67606f, 0.50388f, -0.15000f, 0.68062f, 0.53993f,
  -0.15000f, 0.68285f, 0.57064f, -0.15000f, 0.68750f, 0.59941f, 0.15649f, 0.67967f, 0.61865f, 0.31471f, 0.65112f, 0.62416f,
  -0.15000f, 0.66331f, 0.66116f, -0.15000f, 0.68011f, 0.70141f, 0.32475f, -0.11149f, -0.12860f, 0.31988f, -0.10369f, 0.08108f,
  0.31983f, -0.11249f, 0.14679f, 0.31920f, -0.15000f, 0.20663f, 0.31360f, -0.12697f, 0.25746f, 0.30893f, -0.08650f, 0.29257f,
  0.30747f, -0.12532f, 0.32214f, 0.30641f, -0.15000f, 0.35093f, 0.30618f, -0.14244f, 0.37745f, 0.30903f, -0.14369f, 0.40335f,
  0.31575f, -0.14733f, 0.42804f, 0.32581f, -0.15000f, 0.45201f, 0.33733f, -0.15000f, 0.47534f, 0.34694f, -0.15000f, 0.49703f,
  0.35939f, -0.15000f, 0.52145f, 0.36632f, -0.15000f, 0.53937f, 0.39562f, -0.15000f, 0.56781f, 0.32313f, 0.09169f, -0.12223f,
  0.31006f, 0.14202f, 0.13643f, 0.30808f, 0.15635f, 0.18560f, 0.30562f, 0.17469f, 0.23062f, 0.30244f, 0.19254f, 0.26469f,
  0.30127f, 0.20622f, 0.29006f, 0.30296f, 0.21772f, 0.31372f, 0.30616f, 0.22656f, 0.33908f, 0.31006f, 0.23302f, 0.36553f,
  0.31519f, 0.23614f, 0.39175f, 0.32205f, 0.23405f, 0.41749f, 0.33090f, 0.22221f, 0.44307f, 0.34179f, 0.18645f, 0.46907f,
  0.35464f, 0.01176f, 0.49626f, 0.36601f, -0.15000f, 0.52170f, 0.37136f, -0.15000f, 0.54178f, 0.39677f, -0.15000f, 0.56937f,
  0.32358f, 0.16065f, -0.09968f, 0.31055f, 0.19308f, 0.15386f, 0.30768f, 0.20364f, 0.19834f, 0.30523f, 0.21362f, 0.23651f,
  0.30260f, 0.22311f, 0.26685f, 0.30178f, 0.23079f, 0.29057f, 0.30366f, 0.23926f, 0.31345f, 0.30715f, 0.24803f, 0.33828f,
  0.31157f, 0.25615f, 0.36419f, 0.31727f, 0.26254f, 0.38995f, 0.32454f, 0.26607f, 0.41532f, 0.33348f, 0.26468f, 0.44048f,
  0.34420f, 0.25390f, 0.46597f, 0.35660f, 0.21933f, 0.49246f, 0.37028f, 0.02228f, 0.52092f, 0.37737f, -0.15000f, 0.54490f,
  0.39882f, -0.15000f, 0.57166f, 0.32489f, 0.21840f, -0.06307f, 0.31208f, 0.23458f, 0.17279f, 0.30972f, 0.23951f, 0.20906f,
  0.30719f, 0.24498f, 0.24267f, 0.30520f, 0.24932f, 0.27006f, 0.30455f, 0.25287f, 0.29268f, 0.30636f, 0.25853f, 0.31506f,
  0.30992f, 0.26607f, 0.33955f, 0.31449f, 0.27375f, 0.36495f, 0.32021f, 0.28041f, 0.39014f, 0.32735f, 0.28522f, 0.41498f,
  0.33609f, 0.28680f, 0.43977f, 0.34653f, 0.28246f, 0.46494f, 0.35863f, 0.26530f, 0.49108f, 0.37208f, 0.20598f, 0.51910f,
  0.38350f, -0.15000f, 0.54793f, 0.40023f, -0.15000f, 0.57411f, 0.32733f, 0.26502f, -0.15000f, 0.31370f, 0.26881f, 0.19129f,
  0.31210f, 0.27020f, 0.21977f, 0.31052f, 0.27200f, 0.24771f, 0.30944f, 0.27400f, 0.27309f, 0.30912f, 0.27567f, 0.29536f,
  0.31052f, 0.27926f, 0.31752f, 0.31404f, 0.28555f, 0.34181f, 0.31877f, 0.29233f, 0.36681f, 0.32458f, 0.29849f, 0.39172f,
  0.33165f, 0.30336f, 0.41641f, 0.34018f, 0.30586f, 0.44108f, 0.35025f, 0.30404f, 0.46608f, 0.36185f, 0.29350f, 0.49193f,
  0.37477f, 0.25994f, 0.51941f, 0.38795f, 0.03531f, 0.54994f, 0.40120f, -0.15000f, 0.57659f, 0.32702f, 0.30578f, -0.15000f,
  0.31634f, 0.29697f, 0.20806f, 0.31562f, 0.29662f, 0.23032f, 0.31509f, 0.29650f, 0.25304f, 0.31505f, 0.29708f, 0.27598f,
  0.31552f, 0.29863f, 0.29829f, 0.31647f, 0.30124f, 0.32066f, 0.31967f, 0.30646f, 0.34491f, 0.32432f, 0.31239f, 0.36942f,
  0.33007f, 0.31797f, 0.39396f, 0.33694f, 0.32255f, 0.41851f, 0.34516f, 0.32532f, 0.44317f, 0.35486f, 0.32476f, 0.46824f,
  0.36609f, 0.31766f, 0.49422f, 0.37869f, 0.29487f, 0.52183f, 0.39173f, 0.20262f, 0.55240f, 0.40258f, -0.15000f, 0.57939f,
  0.32999f, 0.33849f, -0.14641f, 0.32211f, 0.32347f, 0.22370f, 0.32190f, 0.32245f, 0.24233f, 0.32194f, 0.32157f, 0.26108f,
  0.32243f, 0.32118f, 0.28130f, 0.32332f, 0.32195f, 0.30214f, 0.32433f, 0.32433f, 0.32433f, 0.32702f, 0.32866f, 0.34851f,
  0.33121f, 0.33361f, 0.37269f, 0.33668f, 0.33866f, 0.39687f, 0.34325f, 0.34302f, 0.42123f, 0.35102f, 0.34592f, 0.44586f,
  0.36018f, 0.34616f, 0.47099f, 0.37083f, 0.34136f, 0.49707f, 0.38295f, 0.32530f, 0.52484f, 0.39578f, 0.27059f, 0.55560f,
  0.40408f, -0.15000f, 0.58263f, 0.33762f, 0.36640f, -0.13055f, 0.33174f, 0.34992f, 0.23871f, 0.33184f, 0.34880f, 0.25576f,
  0.33212f, 0.34784f, 0.27198f, 0.33277f, 0.34719f, 0.29013f, 0.33379f, 0.34754f, 0.30945f, 0.33481f, 0.34925f, 0.33025f,
  0.33597f, 0.35203f, 0.35241f, 0.33929f, 0.35605f, 0.37627f, 0.34423f, 0.36043f, 0.40034f, 0.35040f, 0.36455f, 0.42460f,
  0.35772f, 0.36762f, 0.44922f, 0.36622f, 0.36851f, 0.47444f, 0.37616f, 0.36544f, 0.50066f, 0.38760f, 0.35407f, 0.52858f,
  0.39999f, 0.31837f, 0.55955f, 0.40776f, 0.18512f, 0.58683f, 0.34889f, 0.39224f, -0.10810f, 0.34391f, 0.37610f, 0.25402f,
  0.34420f, 0.37509f, 0.27026f, 0.34464f, 0.37434f, 0.28465f, 0.34532f, 0.37377f, 0.30096f, 0.34625f, 0.37390f, 0.31888f,
  0.34708f, 0.37510f, 0.33810f, 0.34746f, 0.37702f, 0.35843f, 0.34896f, 0.37987f, 0.38027f, 0.35276f, 0.38352f, 0.40405f,
  0.35822f, 0.38724f, 0.42845f, 0.36489f, 0.39031f, 0.45325f, 0.37280f, 0.39180f, 0.47864f, 0.38196f, 0.39015f, 0.50507f,
  0.39258f, 0.38226f, 0.53323f, 0.40433f, 0.35811f, 0.56446f, 0.41198f, 0.29328f, 0.59199f, 0.36286f, 0.41756f, -0.09085f,
  0.35778f, 0.40223f, 0.26947f, 0.35810f, 0.40134f, 0.28529f, 0.35859f, 0.40087f, 0.29838f, 0.35924f, 0.40055f, 0.31304f,
  0.36001f, 0.40064f, 0.32961f, 0.36067f, 0.40147f, 0.34758f, 0.36084f, 0.40302f, 0.36661f, 0.36109f, 0.40510f, 0.38659f,
  0.36293f, 0.40803f, 0.40848f, 0.36689f, 0.41135f, 0.43255f, 0.37257f, 0.41434f, 0.45767f, 0.37953f, 0.41617f, 0.48351f,
  0.38787f, 0.41565f, 0.51033f, 0.39765f, 0.41052f, 0.53886f, 0.40855f, 0.39415f, 0.57048f, 0.41576f, 0.35565f, 0.59838f,
  0.37901f, 0.44348f, -0.13022f, 0.37298f, 0.42862f, 0.28491f, 0.37314f, 0.42780f, 0.30064f, 0.37362f, 0.42763f, 0.31291f,
  0.37417f, 0.42759f, 0.32621f, 0.37476f, 0.42782f, 0.34149f, 0.37523f, 0.42853f, 0.35839f, 0.37525f, 0.42980f, 0.37641f,
  0.37496f, 0.43151f, 0.39532f, 0.37526f, 0.43384f, 0.41540f, 0.37715f, 0.43683f, 0.43766f, 0.38091f, 0.43985f, 0.46243f,
  0.38646f, 0.44204f, 0.48879f, 0.39353f, 0.44241f, 0.51632f, 0.40225f, 0.43938f, 0.54549f, 0.41223f, 0.42868f, 0.57774f,
  0.41861f, 0.40457f, 0.60622f, 0.39694f, 0.47019f, -0.15000f, 0.38929f, 0.45572f, 0.30012f, 0.38913f, 0.45489f, 0.31614f,
  0.38953f, 0.45500f, 0.32802f, 0.38993f, 0.45523f, 0.34035f, 0.39030f, 0.45568f, 0.35450f, 0.39053f, 0.45645f, 0.37045f,
  0.39032f, 0.45765f, 0.38765f, 0.38966f, 0.45917f, 0.40584f, 0.38902f, 0.46110f, 0.42493f, 0.38913f, 0.46371f, 0.44549f,
  0.39061f, 0.46680f, 0.46854f, 0.39371f, 0.46955f, 0.49454f, 0.39878f, 0.47090f, 0.52281f, 0.40581f, 0.46964f, 0.55302f,
  0.41443f, 0.46319f, 0.58630f, 0.41956f, 0.44841f, 0.61568f, 0.41624f, 0.49853f, -0.14027f, 0.40663f, 0.48417f, 0.31469f,
  0.40596f, 0.48320f, 0.33159f, 0.40620f, 0.48357f, 0.34354f, 0.40639f, 0.48406f, 0.35534f, 0.40649f, 0.48473f, 0.36864f,
  0.40638f, 0.48566f, 0.38377f, 0.40580f, 0.48692f, 0.40030f, 0.40470f, 0.48841f, 0.41798f, 0.40331f, 0.49016f, 0.43657f,
  0.40208f, 0.49242f, 0.45621f, 0.40148f, 0.49538f, 0.47765f, 0.40189f, 0.49865f, 0.50201f, 0.40370f, 0.50127f, 0.52998f,
  0.40781f, 0.50197f, 0.56125f, 0.41383f, 0.49909f, 0.59611f, 0.38813f, 0.44978f, 0.66972f, 0.43648f, 0.53018f, -0.15000f,
  0.42493f, 0.51497f, 0.32769f, 0.42353f, 0.51360f, 0.34658f, 0.42354f, 0.51423f, 0.35924f, 0.42345f, 0.51491f, 0.37104f,
  0.42320f, 0.51577f, 0.38393f, 0.42268f, 0.51685f, 0.39853f, 0.42154f, 0.51823f, 0.41453f, 0.41983f, 0.51977f, 0.43190f,
  0.41761f, 0.52149f, 0.45027f, 0.41514f, 0.52356f, 0.46954f, 0.41273f, 0.52628f, 0.49014f, 0.41056f, 0.52974f, 0.51300f,
  0.40881f, 0.53351f, 0.53943f, 0.40799f, 0.53654f, 0.57058f, 0.40856f, 0.53743f, 0.60713f, -0.15000f, 0.49219f, 0.70076f,
  0.45582f, 0.56780f, -0.15000f, 0.44408f, 0.54994f, 0.33559f, 0.44168f, 0.54759f, 0.35978f, 0.44135f, 0.54840f, 0.37435f,
  0.44090f, 0.54922f, 0.38707f, 0.44024f, 0.55016f, 0.40029f, 0.43913f, 0.55132f, 0.41480f, 0.43734f, 0.55273f, 0.43079f,
  0.43484f, 0.55428f, 0.44817f, 0.43162f, 0.55599f, 0.46658f, 0.42778f, 0.55798f, 0.48585f, 0.42345f, 0.56054f, 0.50621f,
  0.41864f, 0.56399f, 0.52833f, 0.41305f, 0.56845f, 0.55343f, 0.40592f, 0.57361f, 0.58329f, 0.39495f, 0.57875f, 0.62031f,
  0.37259f, 0.58182f, 0.65573f, 0.46083f, 0.61168f, -0.15000f, 0.46115f, 0.59515f, 0.30633f, 0.45871f, 0.58910f, 0.36141f,
  0.45809f, 0.58974f, 0.38330f, 0.45731f, 0.59040f, 0.40000f, 0.45617f, 0.59117f, 0.41565f, 0.45437f, 0.59212f, 0.43177f,
  0.45184f, 0.59325f, 0.44910f, 0.44841f, 0.59455f, 0.46749f, 0.44393f, 0.59603f, 0.48665f, 0.43834f, 0.59784f, 0.50647f,
  0.43152f, 0.60025f, 0.52713f, 0.42301f, 0.60369f, 0.54926f, 0.41149f, 0.60862f, 0.57397f, 0.39310f, 0.61549f, 0.60308f,
  0.35210f, 0.62479f, 0.63989f, 0.16240f, 0.63423f, 0.67738f, 0.43450f, 0.64386f, -0.15000f, 0.42213f, 0.64534f, -0.15000f,
  0.42298f, 0.65065f, -0.15000f, 0.41130f, 0.65480f, -0.15000f, 0.38518f, 0.66432f, -0.15000f, -0.07636f, 0.73353f, -0.15000f,
  -0.15000f, 0.67965f, -0.15000f, -0.15000f, 0.68051f, 0.32652f, -0.15000f, 0.68022f, 0.43655f, -0.15000f, 0.68414f, 0.49351f,
  -0.15000f, 0.68793f, 0.53605f, -0.15000f, 0.69132f, 0.57082f, -0.15000f, 0.69391f, 0.60079f, 0.35653f, 0.66817f, 0.61026f,
  0.34780f, 0.65451f, 0.62609f, -0.15000f, 0.66728f, 0.66410f, -0.15000f, 0.68307f, 0.70439f, 0.35096f, -0.15000f, -0.15000f,
  0.34678f, -0.15000f, 0.08109f, 0.34442f, -0.10589f, 0.15317f, 0.34459f, -0.15000f, 0.20599f, 0.34073f, -0.12727f, 0.25617f,
  0.33663f, -0.09675f, 0.29284f, 0.33469f, -0.13361f, 0.32200f, 0.33340f, -0.09397f, 0.34818f, 0.33412f, -0.13908f, 0.37466f,
  0.33606f, -0.12235f, 0.40038f, 0.34065f, -0.13600f, 0.42587f, 0.34819f, -0.15000f, 0.45067f, 0.35741f, -0.15000f, 0.47469f,
  0.36567f, -0.15000f, 0.49730f, 0.37580f, -0.15000f, 0.52227f, 0.37940f, -0.15000f, 0.54080f, 0.40715f, -0.15000f, 0.56944f,
  0.34730f, 0.10033f, -0.11574f, 0.33611f, 0.14959f, 0.14792f, 0.33440f, 0.16216f, 0.19284f, 0.33276f, 0.17774f, 0.23302f,
  0.33008f, 0.19499f, 0.26790f, 0.32759f, 0.21011f, 0.29493f, 0.32711f, 0.22203f, 0.31766f, 0.32904f, 0.23187f, 0.34022f,
  0.33244f, 0.23816f, 0.36466f, 0.33682f, 0.24105f, 0.39044f, 0.34258f, 0.23848f, 0.41648f, 0.35016f, 0.22596f, 0.44253f,
  0.35978f, 0.18910f, 0.46897f, 0.37155f, 0.00678f, 0.49652f, 0.38184f, -0.15000f, 0.52251f, 0.39508f, -0.15000f, 0.55075f,
  0.40858f, -0.15000f, 0.57093f, 0.34723f, 0.16807f, -0.09363f, 0.33549f, 0.20053f, 0.16416f, 0.33312f, 0.21102f, 0.20620f,
  0.33138f, 0.21955f, 0.24010f, 0.32914f, 0.22918f, 0.27088f, 0.32717f, 0.23779f, 0.29580f, 0.32699f, 0.24543f, 0.31748f,
  0.32914f, 0.25341f, 0.33949f, 0.33286f, 0.26063f, 0.36357f, 0.33768f, 0.26643f, 0.38900f, 0.34385f, 0.26931f, 0.41469f,
  0.35159f, 0.26714f, 0.44029f, 0.36113f, 0.25524f, 0.46621f, 0.37251f, 0.21829f, 0.49306f, 0.38558f, -0.00861f, 0.52182f,
  0.39784f, -0.15000f, 0.55087f, 0.41096f, -0.15000f, 0.57315f, 0.34858f, 0.21803f, -0.07136f, 0.33673f, 0.23811f, 0.18062f,
  0.33471f, 0.24389f, 0.21604f, 0.33265f, 0.24980f, 0.24706f, 0.33071f, 0.25516f, 0.27468f, 0.32911f, 0.25979f, 0.29804f,
  0.32898f, 0.26434f, 0.31900f, 0.33107f, 0.27045f, 0.34064f, 0.33477f, 0.27721f, 0.36439f, 0.33960f, 0.28342f, 0.38935f,
  0.34573f, 0.28775f, 0.41453f, 0.35340f, 0.28872f, 0.43976f, 0.36279f, 0.28346f, 0.46537f, 0.37398f, 0.26456f, 0.49193f,
  0.38681f, 0.19934f, 0.52028f, 0.39722f, -0.15000f, 0.54891f, 0.41369f, -0.15000f, 0.57576f, 0.35156f, 0.26050f, -0.15000f,
  0.33806f, 0.27132f, 0.19767f, 0.33649f, 0.27387f, 0.22660f, 0.33493f, 0.27662f, 0.25308f, 0.33341f, 0.27959f, 0.27843f,
  0.33246f, 0.28186f, 0.30066f, 0.33234f, 0.28423f, 0.32124f, 0.33423f, 0.28864f, 0.34272f, 0.33795f, 0.29463f, 0.36638f,
  0.34291f, 0.30057f, 0.39113f, 0.34908f, 0.30517f, 0.41607f, 0.35663f, 0.30724f, 0.44108f, 0.36572f, 0.30474f, 0.46641f,
  0.37646f, 0.29301f, 0.49259f, 0.38881f, 0.25647f, 0.52041f, 0.40211f, -0.03289f, 0.55128f, 0.41591f, -0.15000f, 0.57834f,
  0.35186f, 0.30103f, -0.14823f, 0.33972f, 0.29952f, 0.21366f, 0.33876f, 0.30015f, 0.23700f, 0.33792f, 0.30098f, 0.25904f,
  0.33731f, 0.30221f, 0.28165f, 0.33721f, 0.30371f, 0.30323f, 0.33733f, 0.30521f, 0.32397f, 0.33872f, 0.30841f, 0.34552f,
  0.34227f, 0.31369f, 0.36918f, 0.34725f, 0.31921f, 0.39367f, 0.35341f, 0.32373f, 0.41839f, 0.36083f, 0.32623f, 0.44331f,
  0.36970f, 0.32515f, 0.46866f, 0.38015f, 0.31710f, 0.49489f, 0.39222f, 0.29230f, 0.52275f, 0.40532f, 0.18902f, 0.55354f,
  0.41740f, -0.15000f, 0.58100f, 0.35273f, 0.33453f, -0.14346f, 0.34279f, 0.32482f, 0.22852f, 0.34241f, 0.32447f, 0.24765f,
  0.34222f, 0.32428f, 0.26581f, 0.34236f, 0.32446f, 0.28562f, 0.34299f, 0.32538f, 0.30592f, 0.34383f, 0.32713f, 0.32693f,
  0.34480f, 0.32978f, 0.34886f, 0.34796f, 0.33431f, 0.37275f, 0.35273f, 0.33931f, 0.39697f, 0.35872f, 0.34369f, 0.42142f,
  0.36589f, 0.34645f, 0.44621f, 0.37439f, 0.34630f, 0.47156f, 0.38442f, 0.34073f, 0.49786f, 0.39610f, 0.32309f, 0.52585f,
  0.40903f, 0.26285f, 0.55684f, 0.41863f, -0.15000f, 0.58411f, 0.35710f, 0.36373f, -0.15000f, 0.34898f, 0.34994f, 0.24253f,
  0.34892f, 0.34920f, 0.25940f, 0.34905f, 0.34863f, 0.27484f, 0.34952f, 0.34830f, 0.29220f, 0.35042f, 0.34865f, 0.31080f,
  0.35155f, 0.35001f, 0.33072f, 0.35260f, 0.35260f, 0.35260f, 0.35520f, 0.35657f, 0.37666f, 0.35939f, 0.36083f, 0.40086f,
  0.36502f, 0.36495f, 0.42514f, 0.37181f, 0.36790f, 0.44984f, 0.37983f, 0.36849f, 0.47520f, 0.38929f, 0.36479f, 0.50160f,
  0.40042f, 0.35216f, 0.52972f, 0.41297f, 0.31298f, 0.56090f, 0.42183f, 0.15061f, 0.58836f, 0.36557f, 0.39031f, -0.15000f,
  0.35876f, 0.37566f, 0.25609f, 0.35885f, 0.37483f, 0.27209f, 0.35916f, 0.37428f, 0.28593f, 0.35973f, 0.37391f, 0.30157f,
  0.36067f, 0.37410f, 0.31889f, 0.36188f, 0.37527f, 0.33767f, 0.36288f, 0.37744f, 0.35841f, 0.36390f, 0.38024f, 0.38071f,
  0.36713f, 0.38390f, 0.40490f, 0.37215f, 0.38755f, 0.42935f, 0.37847f, 0.39055f, 0.45412f, 0.38592f, 0.39176f, 0.47961f,
  0.39469f, 0.38955f, 0.50619f, 0.40511f, 0.38063f, 0.53452f, 0.41711f, 0.35404f, 0.56595f, 0.42584f, 0.28079f, 0.59367f,
  0.37738f, 0.41579f, -0.12896f, 0.37107f, 0.40164f, 0.27011f, 0.37120f, 0.40083f, 0.28579f, 0.37163f, 0.40048f, 0.29859f,
  0.37224f, 0.40030f, 0.31284f, 0.37312f, 0.40054f, 0.32903f, 0.37416f, 0.40158f, 0.34682f, 0.37493f, 0.40349f, 0.36623f,
  0.37507f, 0.40569f, 0.38692f, 0.37635f, 0.40851f, 0.40924f, 0.38008f, 0.41175f, 0.43366f, 0.38559f, 0.41462f, 0.45886f,
  0.39234f, 0.41622f, 0.48472f, 0.40041f, 0.41526f, 0.51164f, 0.40999f, 0.40919f, 0.54033f, 0.42124f, 0.39099f, 0.57215f,
  0.42958f, 0.34816f, 0.60024f, 0.39182f, 0.44152f, -0.13671f, 0.38521f, 0.42806f, 0.28429f, 0.38520f, 0.42724f, 0.30001f,
  0.38567f, 0.42716f, 0.31219f, 0.38626f, 0.42724f, 0.32533f, 0.38700f, 0.42765f, 0.34046f, 0.38779f, 0.42863f, 0.35736f,
  0.38830f, 0.43030f, 0.37577f, 0.38815f, 0.43235f, 0.39535f, 0.38804f, 0.43463f, 0.41594f, 0.38957f, 0.43752f, 0.43860f,
  0.39334f, 0.44039f, 0.46373f, 0.39893f, 0.44232f, 0.49025f, 0.40593f, 0.44224f, 0.51789f, 0.41466f, 0.43847f, 0.54719f,
  0.42498f, 0.42628f, 0.57962f, 0.43263f, 0.39946f, 0.60830f, 0.40845f, 0.46813f, -0.14927f, 0.40080f, 0.45531f, 0.29826f,
  0.40046f, 0.45441f, 0.31444f, 0.40090f, 0.45461f, 0.32639f, 0.40139f, 0.45497f, 0.33875f, 0.40194f, 0.45561f, 0.35295f,
  0.40244f, 0.45668f, 0.36905f, 0.40265f, 0.45822f, 0.38671f, 0.40224f, 0.46015f, 0.40552f, 0.40144f, 0.46224f, 0.42521f,
  0.40120f, 0.46478f, 0.44617f, 0.40251f, 0.46776f, 0.46962f, 0.40577f, 0.47027f, 0.49605f, 0.41106f, 0.47116f, 0.52462f,
  0.41832f, 0.46917f, 0.55501f, 0.42760f, 0.46157f, 0.58845f, 0.43413f, 0.44487f, 0.61805f, 0.42686f, 0.49634f, -0.12793f,
  0.41769f, 0.48398f, 0.31146f, 0.41682f, 0.48286f, 0.32872f, 0.41716f, 0.48337f, 0.34090f, 0.41747f, 0.48400f, 0.35288f,
  0.41776f, 0.48488f, 0.36639f, 0.41792f, 0.48611f, 0.38183f, 0.41774f, 0.48770f, 0.39893f, 0.41692f, 0.48961f, 0.41723f,
  0.41553f, 0.49164f, 0.43648f, 0.41408f, 0.49394f, 0.45665f, 0.41326f, 0.49681f, 0.47850f, 0.41366f, 0.49995f, 0.50330f,
  0.41579f, 0.50222f, 0.53181f, 0.42049f, 0.50221f, 0.56350f, 0.42762f, 0.49827f, 0.59862f, 0.43228f, 0.48877f, 0.62967f,
  0.44688f, 0.52774f, -0.15000f, 0.43587f, 0.51499f, 0.32272f, 0.43423f, 0.51346f, 0.34234f, 0.43437f, 0.51426f, 0.35539f,
  0.43443f, 0.51513f, 0.36752f, 0.43438f, 0.51623f, 0.38077f, 0.43409f, 0.51764f, 0.39581f, 0.43340f, 0.51935f, 0.41258f,
  0.43195f, 0.52133f, 0.43059f, 0.42981f, 0.52339f, 0.44969f, 0.42724f, 0.52561f, 0.46964f, 0.42466f, 0.52830f, 0.49077f,
  0.42244f, 0.53166f, 0.51408f, 0.42091f, 0.53522f, 0.54104f, 0.42088f, 0.53775f, 0.57285f, 0.42333f, 0.53771f, 0.60996f,
  -0.14999f, 0.46914f, 0.70991f, 0.46758f, 0.56473f, -0.15000f, 0.45539f, 0.55007f, 0.32801f, 0.45270f, 0.54764f, 0.35373f,
  0.45252f, 0.54869f, 0.36894f, 0.45223f, 0.54975f, 0.38218f, 0.45175f, 0.55100f, 0.39594f, 0.45093f, 0.55250f, 0.41120f,
  0.44954f, 0.55429f, 0.42802f, 0.44728f, 0.55630f, 0.44614f, 0.44417f, 0.55839f, 0.46541f, 0.44030f, 0.56061f, 0.48551f,
  0.43591f, 0.56320f, 0.50656f, 0.43113f, 0.56658f, 0.52925f, 0.42586f, 0.57091f, 0.55487f, 0.41974f, 0.57582f, 0.58535f,
  0.41180f, 0.58038f, 0.62320f, 0.39690f, 0.58269f, 0.65931f, 0.48004f, 0.60792f, -0.15000f, 0.47519f, 0.59440f, 0.29718f,
  0.47154f, 0.58908f, 0.35251f, 0.47094f, 0.59015f, 0.37545f, 0.47020f, 0.59120f, 0.39306f, 0.46921f, 0.59236f, 0.40969f,
  0.46779f, 0.59372f, 0.42699f, 0.46548f, 0.59533f, 0.44519f, 0.46222f, 0.59712f, 0.46457f, 0.45787f, 0.59902f, 0.48480f,
  0.45236f, 0.60111f, 0.50565f, 0.44567f, 0.60362f, 0.52720f, 0.43756f, 0.60703f, 0.55004f, 0.42708f, 0.61186f, 0.57535f,
  0.41131f, 0.61860f, 0.60506f, 0.37873f, 0.62771f, 0.64266f, 0.27650f, 0.63691f, 0.68107f, 0.47262f, 0.64485f, -0.15000f,
  0.45753f, 0.64339f, -0.15000f, 0.45648f, 0.64453f, -0.15000f, 0.44995f, 0.65034f, -0.15000f, 0.43952f, 0.65724f, -0.15000f,
  0.40764f, 0.67338f, -0.15000f, -0.07972f, 0.73743f, -0.15000f, -0.15000f, 0.68838f, -0.15000f, -0.15000f, 0.68899f, 0.38532f,
  -0.15000f, 0.69312f, 0.47391f, -0.15000f, 0.69719f, 0.52844f, -0.14999f, 0.70085f, 0.56938f, -0.15000f, 0.70371f, 0.60303f,
  0.36936f, 0.68051f, 0.61685f, 0.37748f, 0.65853f, 0.62830f, 0.21087f, 0.67138f, 0.66720f, -0.15000f, 0.68685f, 0.70818f,
  0.37382f, -0.14512f, -0.15000f, 0.37002f, -0.15000f, 0.10082f, 0.36935f, -0.15000f, 0.15696f, 0.36857f, -0.15000f, 0.21025f,
  0.36615f, -0.12721f, 0.25716f, 0.36417f, -0.15000f, 0.29348f, 0.36085f, -0.14480f, 0.32379f, 0.35892f, -0.10063f, 0.34953f,
  0.35949f, -0.14572f, 0.37452f, 0.36107f, -0.12083f, 0.39908f, 0.36461f, -0.12934f, 0.42425f, 0.37044f, -0.15000f, 0.44947f,
  0.37843f, -0.15000f, 0.47420f, 0.38587f, -0.15000f, 0.49809f, 0.39397f, -0.15000f, 0.52309f, 0.40878f, -0.15000f, 0.55147f,
  0.41416f, -0.15000f, 0.56679f, 0.37273f, 0.09086f, -0.15000f, 0.36165f, 0.15208f, 0.15738f, 0.35979f, 0.16465f, 0.20120f,
  0.35863f, 0.17850f, 0.23710f, 0.35674f, 0.19446f, 0.27074f, 0.35424f, 0.21008f, 0.29913f, 0.35239f, 0.22320f, 0.32268f,
  0.35244f, 0.23360f, 0.34421f, 0.35463f, 0.24155f, 0.36634f, 0.35839f, 0.24457f, 0.39037f, 0.36342f, 0.24200f, 0.41589f,
  0.37004f, 0.22886f, 0.44211f, 0.37860f, 0.19001f, 0.46892f, 0.38939f, -0.01237f, 0.49687f, 0.39839f, -0.15000f, 0.52294f,
  0.41172f, -0.15000f, 0.55172f, 0.41693f, -0.15000f, 0.56915f, 0.37186f, 0.16899f, -0.15000f, 0.35998f, 0.20797f, 0.17454f,
  0.35764f, 0.21815f, 0.21532f, 0.35644f, 0.22521f, 0.24518f, 0.35494f, 0.23385f, 0.27458f, 0.35300f, 0.24272f, 0.30051f,
  0.35159f, 0.25059f, 0.32274f, 0.35191f, 0.25786f, 0.34356f, 0.35436f, 0.26492f, 0.36530f, 0.35842f, 0.27006f, 0.38910f,
  0.36377f, 0.27245f, 0.41435f, 0.37056f, 0.26951f, 0.44016f, 0.37910f, 0.25619f, 0.46647f, 0.38955f, 0.21564f, 0.49374f,
  0.40199f, -0.05926f, 0.52289f, 0.41397f, -0.15000f, 0.55201f, 0.42020f, -0.15000f, 0.57194f, 0.37265f, 0.21739f, -0.14552f,
  0.36064f, 0.24277f, 0.18883f, 0.35897f, 0.24907f, 0.22423f, 0.35739f, 0.25486f, 0.25253f, 0.35589f, 0.26001f, 0.27884f,
  0.35418f, 0.26533f, 0.30293f, 0.35296f, 0.27015f, 0.32422f, 0.35326f, 0.27521f, 0.34453f, 0.35563f, 0.28114f, 0.36594f,
  0.35962f, 0.28657f, 0.38942f, 0.36493f, 0.29042f, 0.41429f, 0.37172f, 0.29073f, 0.43978f, 0.38020f, 0.28433f, 0.46582f,
  0.39053f, 0.26309f, 0.49282f, 0.40275f, 0.18865f, 0.52160f, 0.41578f, -0.15000f, 0.55240f, 0.42380f, -0.15000f, 0.57518f,
  0.37398f, 0.26045f, -0.12398f, 0.36181f, 0.27420f, 0.20409f, 0.36044f, 0.27755f, 0.23387f, 0.35916f, 0.28075f, 0.25864f,
  0.35774f, 0.28430f, 0.28328f, 0.35653f, 0.28724f, 0.30576f, 0.35568f, 0.28988f, 0.32640f, 0.35593f, 0.29307f, 0.34643f,
  0.35819f, 0.29780f, 0.36775f, 0.36220f, 0.30298f, 0.39118f, 0.36755f, 0.30721f, 0.41590f, 0.37428f, 0.30880f, 0.44115f,
  0.38253f, 0.30542f, 0.46686f, 0.39247f, 0.29200f, 0.49345f, 0.40423f, 0.25087f, 0.52169f, 0.41753f, -0.13603f, 0.55301f,
  0.43032f, -0.15000f, 0.58049f, 0.37522f, 0.29878f, -0.15000f, 0.36317f, 0.30231f, 0.21912f, 0.36218f, 0.30374f, 0.24383f,
  0.36134f, 0.30520f, 0.26504f, 0.36051f, 0.30699f, 0.28712f, 0.35989f, 0.30882f, 0.30853f, 0.35968f, 0.31036f, 0.32886f,
  0.35984f, 0.31229f, 0.34889f, 0.36179f, 0.31601f, 0.37026f, 0.36572f, 0.32083f, 0.39373f, 0.37110f, 0.32511f, 0.41835f,
  0.37782f, 0.32731f, 0.44350f, 0.38594f, 0.32555f, 0.46917f, 0.39566f, 0.31620f, 0.49573f, 0.40714f, 0.28842f, 0.52390f,
  0.42017f, 0.16514f, 0.55501f, 0.43310f, -0.15000f, 0.58332f, 0.37577f, 0.33190f, -0.14785f, 0.36517f, 0.32740f, 0.23311f,
  0.36463f, 0.32769f, 0.25369f, 0.36428f, 0.32811f, 0.27164f, 0.36411f, 0.32883f, 0.29111f, 0.36433f, 0.32995f, 0.31117f,
  0.36487f, 0.33133f, 0.33132f, 0.36525f, 0.33288f, 0.35177f, 0.36664f, 0.33585f, 0.37343f, 0.37031f, 0.34029f, 0.39708f,
  0.37559f, 0.34453f, 0.42158f, 0.38218f, 0.34710f, 0.44658f, 0.39009f, 0.34646f, 0.47220f, 0.39951f, 0.33983f, 0.49881f,
  0.41071f, 0.31995f, 0.52711f, 0.42360f, 0.25086f, 0.55840f, 0.43458f, -0.15000f, 0.58611f, 0.37811f, 0.36120f, -0.15000f,
  0.36884f, 0.35135f, 0.24642f, 0.36866f, 0.35103f, 0.26399f, 0.36871f, 0.35091f, 0.27922f, 0.36902f, 0.35100f, 0.29622f,
  0.36975f, 0.35159f, 0.31461f, 0.37089f, 0.35287f, 0.33399f, 0.37197f, 0.35484f, 0.35481f, 0.37294f, 0.35757f, 0.37701f,
  0.37616f, 0.36144f, 0.40112f, 0.38112f, 0.36542f, 0.42558f, 0.38744f, 0.36825f, 0.45045f, 0.39499f, 0.36847f, 0.47603f,
  0.40398f, 0.36392f, 0.50269f, 0.41474f, 0.34952f, 0.53110f, 0.42732f, 0.30511f, 0.56258f, 0.43702f, 0.06754f, 0.59029f,
  0.38372f, 0.38819f, -0.15000f, 0.37561f, 0.37589f, 0.25908f, 0.37558f, 0.37529f, 0.27517f, 0.37582f, 0.37500f, 0.28863f,
  0.37632f, 0.37488f, 0.30368f, 0.37720f, 0.37518f, 0.32048f, 0.37848f, 0.37620f, 0.33863f, 0.37978f, 0.37806f, 0.35861f,
  0.38087f, 0.38087f, 0.38087f, 0.38345f, 0.38448f, 0.40538f, 0.38772f, 0.38793f, 0.43013f, 0.39355f, 0.39078f, 0.45504f,
  0.40062f, 0.39167f, 0.48068f, 0.40904f, 0.38876f, 0.50746f, 0.41919f, 0.37842f, 0.53605f, 0.43130f, 0.34832f, 0.56777f,
  0.44090f, 0.26078f, 0.59575f, 0.39308f, 0.41399f, -0.14937f, 0.38578f, 0.40139f, 0.27128f, 0.38577f, 0.40070f, 0.28698f,
  0.38613f, 0.40049f, 0.29952f, 0.38670f, 0.40045f, 0.31333f, 0.38759f, 0.40077f, 0.32904f, 0.38883f, 0.40178f, 0.34634f,
  0.39020f, 0.40367f, 0.36541f, 0.39118f, 0.40623f, 0.38672f, 0.39204f, 0.40906f, 0.40965f, 0.39525f, 0.41227f, 0.43470f,
  0.40036f, 0.41492f, 0.46010f, 0.40682f, 0.41624f, 0.48606f, 0.41452f, 0.41462f, 0.51316f, 0.42393f, 0.40738f, 0.54207f,
  0.43540f, 0.38664f, 0.57415f, 0.44467f, 0.33716f, 0.60252f, 0.40562f, 0.43965f, -0.14965f, 0.39852f, 0.42760f, 0.28384f,
  0.39839f, 0.42685f, 0.29967f, 0.39885f, 0.42686f, 0.31175f, 0.39946f, 0.42704f, 0.32465f, 0.40031f, 0.42755f, 0.33948f,
  0.40140f, 0.42865f, 0.35612f, 0.40255f, 0.43056f, 0.37448f, 0.40321f, 0.43312f, 0.39468f, 0.40308f, 0.43556f, 0.41619f,
  0.40409f, 0.43832f, 0.43945f, 0.40771f, 0.44100f, 0.46515f, 0.41321f, 0.44258f, 0.49191f, 0.42007f, 0.44193f, 0.51969f,
  0.42861f, 0.43711f, 0.54919f, 0.43926f, 0.42296f, 0.58187f, 0.44798f, 0.39222f, 0.61082f, 0.42076f, 0.46601f, -0.13750f,
  0.41323f, 0.45478f, 0.29619f, 0.41282f, 0.45392f, 0.31265f, 0.41331f, 0.45420f, 0.32467f, 0.41389f, 0.45466f, 0.33698f,
  0.41462f, 0.45543f, 0.35110f, 0.41548f, 0.45669f, 0.36716f, 0.41626f, 0.45861f, 0.38500f, 0.41655f, 0.46108f, 0.40444f,
  0.41597f, 0.46360f, 0.42509f, 0.41537f, 0.46607f, 0.44675f, 0.41640f, 0.46889f, 0.47078f, 0.41978f, 0.47108f, 0.49781f,
  0.42520f, 0.47135f, 0.52674f, 0.43256f, 0.46841f, 0.55734f, 0.44225f, 0.45922f, 0.59103f, 0.45008f, 0.43992f, 0.62089f,
  0.43815f, 0.49404f, -0.12376f, 0.42963f, 0.48350f, 0.30756f, 0.42870f, 0.48239f, 0.32538f, 0.42916f, 0.48300f, 0.33778f,
  0.42963f, 0.48375f, 0.34990f, 0.43016f, 0.48480f, 0.36354f, 0.43069f, 0.48631f, 0.37915f, 0.43103f, 0.48833f, 0.39662f,
  0.43084f, 0.49077f, 0.41567f, 0.42978f, 0.49334f, 0.43585f, 0.42819f, 0.49581f, 0.45689f, 0.42708f, 0.49857f, 0.47935f,
  0.42740f, 0.50151f, 0.50477f, 0.42982f, 0.50327f, 0.53400f, 0.43499f, 0.50230f, 0.56619f, 0.44303f, 0.49698f, 0.60161f,
  0.44946f, 0.48566f, 0.63294f, 0.45804f, 0.52549f, -0.15000f, 0.44768f, 0.51462f, 0.31643f, 0.44598f, 0.51309f, 0.33710f,
  0.44629f, 0.51404f, 0.35057f, 0.44656f, 0.51509f, 0.36303f, 0.44679f, 0.51643f, 0.37660f, 0.44690f, 0.51817f, 0.39204f,
  0.44667f, 0.52037f, 0.40938f, 0.44584f, 0.52289f, 0.42833f, 0.44404f, 0.52556f, 0.44840f, 0.44147f, 0.52811f, 0.46938f,
  0.43868f, 0.53081f, 0.49132f, 0.43630f, 0.53403f, 0.51528f, 0.43488f, 0.53731f, 0.54295f, 0.43556f, 0.53912f, 0.57561f,
  0.43974f, 0.53779f, 0.61337f, -0.15000f, 0.42269f, 0.72017f, 0.47906f, 0.56137f, -0.15000f, 0.46757f, 0.54976f, 0.31806f,
  0.46476f, 0.54740f, 0.34586f, 0.46482f, 0.54870f, 0.36184f, 0.46477f, 0.55002f, 0.37569f, 0.46459f, 0.55157f, 0.39003f,
  0.46414f, 0.55350f, 0.40596f, 0.46322f, 0.55582f, 0.42367f, 0.46152f, 0.55843f, 0.44292f, 0.45873f, 0.56115f, 0.46330f,
  0.45493f, 0.56381f, 0.48459f, 0.45042f, 0.56654f, 0.50670f, 0.44554f, 0.56983f, 0.53020f, 0.44043f, 0.57396f, 0.55653f,
  0.43514f, 0.57851f, 0.58783f, 0.42996f, 0.58223f, 0.62672f, 0.42143f, 0.58348f, 0.66366f, 0.49645f, 0.60263f, -0.15000f,
  0.48940f, 0.59343f, 0.28194f, 0.48512f, 0.58873f, 0.34020f, 0.48474f, 0.59025f, 0.36459f, 0.48424f, 0.59171f, 0.38344f,
  0.48351f, 0.59333f, 0.40118f, 0.48237f, 0.59524f, 0.41962f, 0.48060f, 0.59746f, 0.43933f, 0.47779f, 0.59994f, 0.46006f,
  0.47373f, 0.60251f, 0.48173f, 0.46836f, 0.60509f, 0.50403f, 0.46170f, 0.60783f, 0.52688f, 0.45377f, 0.61122f, 0.55077f,
  0.44401f, 0.61591f, 0.57690f, 0.43035f, 0.62245f, 0.60740f, 0.40496f, 0.63125f, 0.64601f, 0.34077f, 0.64006f, 0.68556f,
  0.49859f, 0.62938f, -0.11900f, 0.49018f, 0.64086f, -0.15000f, 0.49228f, 0.63842f, -0.15000f, 0.48870f, 0.64277f, -0.11715f,
  0.49346f, 0.63873f, 0.32697f, 0.46483f, 0.66700f, -0.15000f, 0.42784f, 0.68335f, -0.15000f, -0.07006f, 0.74293f, -0.15000f,
  -0.15000f, 0.69844f, -0.12279f, -0.15000f, 0.70335f, 0.42904f, -0.15000f, 0.70781f, 0.51243f, -0.15000f, 0.71185f, 0.56467f,
  -0.15000f, 0.71507f, 0.60421f, 0.37835f, 0.69661f, 0.62508f, 0.40609f, 0.66348f, 0.63090f, 0.30719f, 0.67630f, 0.67083f,
  -0.15000f, 0.69158f, 0.71286f, 0.39720f, -0.13304f, -0.13821f, 0.39362f, -0.14708f, 0.11975f, 0.39214f, -0.15000f, 0.17355f,
  0.39210f, -0.14471f, 0.21804f, 0.39075f, -0.12632f, 0.26126f, 0.38941f, -0.15000f, 0.29672f, 0.38651f, -0.14743f, 0.32714f,
  0.38421f, -0.11105f, 0.35286f, 0.38401f, -0.15000f, 0.37682f, 0.38496f, -0.12828f, 0.40011f, 0.38778f, -0.12843f, 0.42411f,
  0.39241f, -0.13237f, 0.44873f, 0.39888f, -0.13837f, 0.47351f, 0.40573f, -0.15000f, 0.49844f, 0.41238f, -0.15000f, 0.52364f,
  0.42613f, -0.15000f, 0.55204f, 0.43086f, -0.15000f, 0.56851f, 0.39632f, 0.09303f, -0.15000f, 0.38707f, 0.14783f, 0.16590f,
  0.38491f, 0.16207f, 0.21048f, 0.38393f, 0.17543f, 0.24323f, 0.38265f, 0.19057f, 0.27471f, 0.38068f, 0.20612f, 0.30324f,
  0.37851f, 0.22020f, 0.32782f, 0.37723f, 0.23165f, 0.34958f, 0.37775f, 0.24027f, 0.37060f, 0.38032f, 0.24537f, 0.39265f,
  0.38459f, 0.24295f, 0.41666f, 0.39042f, 0.22929f, 0.44233f, 0.39810f, 0.18709f, 0.46923f, 0.40803f, -0.05598f, 0.49750f,
  0.41634f, -0.15000f, 0.52402f, 0.42864f, -0.15000f, 0.55244f, 0.43351f, -0.15000f, 0.57070f, 0.39492f, 0.17750f, -0.15000f,
  0.38466f, 0.21456f, 0.18540f, 0.38178f, 0.22381f, 0.22488f, 0.38105f, 0.23000f, 0.25198f, 0.38019f, 0.23758f, 0.27929f,
  0.37878f, 0.24586f, 0.30515f, 0.37713f, 0.25382f, 0.32819f, 0.37622f, 0.26094f, 0.34908f, 0.37699f, 0.26741f, 0.36960f,
  0.37980f, 0.27286f, 0.39138f, 0.38429f, 0.27472f, 0.41518f, 0.39025f, 0.27111f, 0.44054f, 0.39793f, 0.25608f, 0.46700f,
  0.40756f, 0.21009f, 0.49463f, 0.41941f, -0.13837f, 0.52421f, 0.43068f, -0.15000f, 0.55305f, 0.43660f, -0.15000f, 0.57339f,
  0.39526f, 0.22405f, -0.13650f, 0.38448f, 0.24821f, 0.19785f, 0.38290f, 0.25466f, 0.23355f, 0.38162f, 0.26001f, 0.25940f,
  0.38065f, 0.26455f, 0.28379f, 0.37927f, 0.26970f, 0.30766f, 0.37783f, 0.27478f, 0.32958f, 0.37701f, 0.27959f, 0.34986f,
  0.37774f, 0.28459f, 0.37001f, 0.38047f, 0.28966f, 0.39151f, 0.38491f, 0.29282f, 0.41506f, 0.39090f, 0.29246f, 0.44022f,
  0.39858f, 0.28474f, 0.46646f, 0.40814f, 0.26032f, 0.49387f, 0.41976f, 0.17071f, 0.52310f, 0.43233f, -0.15000f, 0.55381f,
  0.43985f, -0.15000f, 0.57641f, 0.39641f, 0.26347f, -0.11696f, 0.38541f, 0.27789f, 0.21129f, 0.38418f, 0.28171f, 0.24210f,
  0.38321f, 0.28503f, 0.26534f, 0.38200f, 0.28859f, 0.28851f, 0.38103f, 0.29174f, 0.31076f, 0.37996f, 0.29481f, 0.33180f,
  0.37931f, 0.29778f, 0.35168f, 0.37998f, 0.30139f, 0.37164f, 0.38262f, 0.30578f, 0.39308f, 0.38703f, 0.30931f, 0.41658f,
  0.39295f, 0.31031f, 0.44157f, 0.40043f, 0.30589f, 0.46752f, 0.40966f, 0.29021f, 0.49451f, 0.42087f, 0.24206f, 0.52324f,
  0.43406f, -0.15000f, 0.55497f, 0.44315f, -0.15000f, 0.57979f, 0.39766f, 0.29936f, -0.09483f, 0.38664f, 0.30543f, 0.22505f,
  0.38569f, 0.30739f, 0.25121f, 0.38499f, 0.30920f, 0.27162f, 0.38425f, 0.31129f, 0.29275f, 0.38347f, 0.31345f, 0.31392f,
  0.38304f, 0.31527f, 0.33422f, 0.38270f, 0.31698f, 0.35392f, 0.38321f, 0.31943f, 0.37385f, 0.38566f, 0.32313f, 0.39535f,
  0.39003f, 0.32673f, 0.41894f, 0.39596f, 0.32846f, 0.44393f, 0.40340f, 0.32588f, 0.46985f, 0.41246f, 0.31478f, 0.49679f,
  0.42341f, 0.28252f, 0.52538f, 0.43632f, 0.11601f, 0.55695f, 0.44641f, -0.15000f, 0.58355f, 0.39898f, 0.33145f, -0.13951f,
  0.38823f, 0.33057f, 0.23819f, 0.38760f, 0.33134f, 0.26038f, 0.38725f, 0.33219f, 0.27811f, 0.38698f, 0.33327f, 0.29703f,
  0.38690f, 0.33460f, 0.31685f, 0.38705f, 0.33596f, 0.33664f, 0.38734f, 0.33720f, 0.35642f, 0.38767f, 0.33890f, 0.37659f,
  0.38972f, 0.34206f, 0.39831f, 0.39392f, 0.34567f, 0.42206f, 0.39978f, 0.34789f, 0.44707f, 0.40710f, 0.34660f, 0.47297f,
  0.41597f, 0.33857f, 0.49995f, 0.42670f, 0.31543f, 0.52864f, 0.43949f, 0.23131f, 0.56035f, 0.45029f, -0.15000f, 0.58814f,
  0.40029f, 0.36012f, -0.15000f, 0.39073f, 0.35406f, 0.25045f, 0.39040f, 0.35412f, 0.26953f, 0.39039f, 0.35440f, 0.28491f,
  0.39056f, 0.35489f, 0.30168f, 0.39106f, 0.35571f, 0.31995f, 0.39197f, 0.35691f, 0.33904f, 0.39300f, 0.35832f, 0.35892f,
  0.39355f, 0.35995f, 0.37969f, 0.39496f, 0.36269f, 0.40187f, 0.39883f, 0.36618f, 0.42599f, 0.40448f, 0.36873f, 0.45103f,
  0.41157f, 0.36846f, 0.47691f, 0.42012f, 0.36278f, 0.50394f, 0.43051f, 0.34589f, 0.53274f, 0.44306f, 0.29328f, 0.56465f,
  0.45347f, -0.15000f, 0.59270f, 0.40371f, 0.38675f, -0.14407f, 0.39510f, 0.37741f, 0.26226f, 0.39496f, 0.37707f, 0.27918f,
  0.39520f, 0.37707f, 0.29269f, 0.39565f, 0.37724f, 0.30752f, 0.39647f, 0.37775f, 0.32417f, 0.39774f, 0.37879f, 0.34216f,
  0.39932f, 0.38044f, 0.36156f, 0.40059f, 0.38264f, 0.38285f, 0.40155f, 0.38540f, 0.40573f, 0.40492f, 0.38851f, 0.43055f,
  0.41015f, 0.39109f, 0.45581f, 0.41684f, 0.39158f, 0.48174f, 0.42492f, 0.38775f, 0.50887f, 0.43480f, 0.37545f, 0.53784f,
  0.44697f, 0.34008f, 0.56998f, 0.45730f, 0.22483f, 0.59833f, 0.41044f, 0.41251f, -0.15000f, 0.40253f, 0.40181f, 0.27348f,
  0.40241f, 0.40126f, 0.28951f, 0.40277f, 0.40123f, 0.30193f, 0.40333f, 0.40135f, 0.31536f, 0.40423f, 0.40178f, 0.33066f,
  0.40553f, 0.40275f, 0.34755f, 0.40715f, 0.40440f, 0.36600f, 0.40863f, 0.40673f, 0.38661f, 0.40975f, 0.40975f, 0.40975f,
  0.41235f, 0.41294f, 0.43524f, 0.41676f, 0.41528f, 0.46114f, 0.42282f, 0.41619f, 0.48740f, 0.43026f, 0.41379f, 0.51480f,
  0.43948f, 0.40496f, 0.54405f, 0.45110f, 0.38053f, 0.57654f, 0.46119f, 0.32009f, 0.60530f, 0.42072f, 0.43805f, -0.15000f,
  0.41329f, 0.42751f, 0.28400f, 0.41307f, 0.42684f, 0.30012f, 0.41352f, 0.42695f, 0.31215f, 0.41413f, 0.42722f, 0.32480f,
  0.41503f, 0.42779f, 0.33929f, 0.41627f, 0.42888f, 0.35554f, 0.41780f, 0.43069f, 0.37344f, 0.41934f, 0.43327f, 0.39337f,
  0.42026f, 0.43623f, 0.41576f, 0.42093f, 0.43908f, 0.43983f, 0.42413f, 0.44166f, 0.46641f, 0.42929f, 0.44280f, 0.49357f,
  0.43590f, 0.44143f, 0.52164f, 0.44427f, 0.43523f, 0.55146f, 0.45517f, 0.41835f, 0.58452f, 0.46483f, 0.38158f, 0.61386f,
  0.43414f, 0.46423f, -0.14811f, 0.42673f, 0.45440f, 0.29433f, 0.42626f, 0.45360f, 0.31121f, 0.42679f, 0.45396f, 0.32330f,
  0.42744f, 0.45447f, 0.33554f, 0.42830f, 0.45530f, 0.34946f, 0.42943f, 0.45663f, 0.36531f, 0.43075f, 0.45866f, 0.38294f,
  0.43198f, 0.46147f, 0.40246f, 0.43248f, 0.46470f, 0.42403f, 0.43193f, 0.46741f, 0.44689f, 0.43251f, 0.47009f, 0.47176f,
  0.43589f, 0.47190f, 0.49967f, 0.44130f, 0.47140f, 0.52908f, 0.44863f, 0.46723f, 0.56000f, 0.45861f, 0.45585f, 0.59404f,
  0.46761f, 0.43277f, 0.62429f, 0.45028f, 0.49194f, -0.13673f, 0.44240f, 0.48292f, 0.30338f, 0.44149f, 0.48191f, 0.32192f,
  0.44205f, 0.48258f, 0.33455f, 0.44267f, 0.48340f, 0.34677f, 0.44343f, 0.48455f, 0.36042f, 0.44434f, 0.48620f, 0.37604f,
  0.44530f, 0.48850f, 0.39358f, 0.44601f, 0.49148f, 0.41299f, 0.44592f, 0.49485f, 0.43416f, 0.44465f, 0.49790f, 0.45655f,
  0.44321f, 0.50058f, 0.47999f, 0.44334f, 0.50328f, 0.50630f, 0.44603f, 0.50435f, 0.53652f, 0.45154f, 0.50211f, 0.56934f,
  0.46028f, 0.49494f, 0.60512f, 0.46821f, 0.48100f, 0.63685f, 0.46949f, 0.52292f, -0.15000f, 0.46019f, 0.51393f, 0.30911f,
  0.45855f, 0.51252f, 0.33110f, 0.45906f, 0.51358f, 0.34502f, 0.45957f, 0.51475f, 0.35779f, 0.46012f, 0.51626f, 0.37161f,
  0.46070f, 0.51826f, 0.38731f, 0.46114f, 0.52089f, 0.40502f, 0.46115f, 0.52410f, 0.42462f, 0.46024f, 0.52761f, 0.44588f,
  0.45806f, 0.53093f, 0.46830f, 0.45513f, 0.53383f, 0.49154f, 0.45247f, 0.53687f, 0.51645f, 0.45106f, 0.53978f, 0.54512f,
  0.45238f, 0.54056f, 0.57895f, 0.45812f, 0.53745f, 0.61749f, 0.43823f, 0.48196f, 0.70793f, 0.49019f, 0.55775f, -0.12177f,
  0.48033f, 0.54894f, 0.30569f, 0.47762f, 0.54680f, 0.33614f, 0.47796f, 0.54829f, 0.35302f, 0.47824f, 0.54983f, 0.36752f,
  0.47846f, 0.55168f, 0.38245f, 0.47854f, 0.55401f, 0.39898f, 0.47829f, 0.55692f, 0.41744f, 0.47739f, 0.56033f, 0.43776f,
  0.47540f, 0.56398f, 0.45962f, 0.47198f, 0.56748f, 0.48255f, 0.46740f, 0.57064f, 0.50626f, 0.46230f, 0.57389f, 0.53102f,
  0.45716f, 0.57776f, 0.55837f, 0.45247f, 0.58178f, 0.59081f, 0.44986f, 0.58427f, 0.63107f, 0.44696f, 0.58398f, 0.66900f,
  0.51089f, 0.59928f, -0.15000f, 0.50363f, 0.59188f, 0.25959f, 0.49925f, 0.58788f, 0.32386f, 0.49926f, 0.58980f, 0.34995f,
  0.49914f, 0.59166f, 0.37038f, 0.49886f, 0.59377f, 0.38950f, 0.49827f, 0.59628f, 0.40927f, 0.49713f, 0.59928f, 0.43042f,
  0.49512f, 0.60269f, 0.45299f, 0.49177f, 0.60627f, 0.47659f, 0.48677f, 0.60974f, 0.50093f, 0.48019f, 0.61302f, 0.52573f,
  0.47224f, 0.61651f, 0.55122f, 0.46284f, 0.62102f, 0.57858f, 0.45071f, 0.62726f, 0.61017f, 0.43088f, 0.63560f, 0.65011f,
  0.38948f, 0.64378f, 0.69116f, 0.51905f, 0.63326f, -0.15000f, 0.51587f, 0.63362f, -0.15000f, 0.51574f, 0.63353f, -0.15000f,
  0.51576f, 0.63458f, 0.24884f, 0.51525f, 0.63590f, 0.31974f, 0.51439f, 0.63755f, 0.36315f, 0.49840f, 0.67353f, -0.15000f,
  0.47938f, 0.68330f, -0.15000f, -0.06810f, 0.74979f, -0.15000f, -0.15000f, 0.71475f, 0.14644f, -0.06980f, 0.71988f, 0.47389f,
  0.00360f, 0.72431f, 0.55283f, -0.15000f, 0.72845f, 0.60286f, 0.35776f, 0.72030f, 0.63631f, 0.39503f, 0.69855f, 0.65225f,
  0.36762f, 0.68242f, 0.67523f, -0.15000f, 0.69761f, 0.71884f, 0.42317f, -0.15000f, -0.15000f, 0.41746f, -0.12790f, 0.13895f,
  0.41581f, -0.14522f, 0.19622f, 0.41564f, -0.13192f, 0.22936f, 0.41520f, -0.11743f, 0.26814f, 0.41445f, -0.15000f, 0.30244f,
  0.41207f, -0.14783f, 0.33227f, 0.40981f, -0.12249f, 0.35789f, 0.40887f, -0.15000f, 0.38125f, 0.40884f, -0.13928f, 0.40344f,
  0.41074f, -0.13491f, 0.42608f, 0.41439f, -0.13160f, 0.44959f, 0.41996f, -0.15000f, 0.47429f, 0.42536f, -0.15000f, 0.49875f,
  0.43227f, -0.15000f, 0.52525f, 0.44345f, -0.15000f, 0.55235f, 0.44782f, -0.15000f, 0.57061f, 0.42286f, 0.04471f, -0.15000f,
  0.41295f, 0.13061f, 0.17400f, 0.41034f, 0.15019f, 0.22087f, 0.40930f, 0.16508f, 0.25157f, 0.40837f, 0.18071f, 0.28074f,
  0.40692f, 0.19674f, 0.30845f, 0.40500f, 0.21166f, 0.33343f, 0.40320f, 0.22428f, 0.35571f, 0.40244f, 0.23377f, 0.37651f,
  0.40348f, 0.23945f, 0.39739f, 0.40656f, 0.23897f, 0.41966f, 0.41152f, 0.22410f, 0.44403f, 0.41837f, 0.17522f, 0.47041f,
  0.42753f, -0.14160f, 0.49874f, 0.43511f, -0.15000f, 0.52546f, 0.44577f, -0.15000f, 0.55309f, 0.45056f, -0.15000f, 0.57282f,
  0.41900f, 0.18279f, -0.14173f, 0.40959f, 0.21884f, 0.19679f, 0.40654f, 0.22731f, 0.23541f, 0.40578f, 0.23300f, 0.26061f,
  0.40532f, 0.23975f, 0.28579f, 0.40445f, 0.24725f, 0.31075f, 0.40309f, 0.25477f, 0.33402f, 0.40175f, 0.26172f, 0.35533f,
  0.40129f, 0.26778f, 0.37555f, 0.40252f, 0.27267f, 0.39607f, 0.40575f, 0.27504f, 0.41809f, 0.41081f, 0.27056f, 0.44221f,
  0.41767f, 0.25335f, 0.46825f, 0.42654f, 0.19850f, 0.49601f, 0.43724f, -0.15000f, 0.52545f, 0.44785f, -0.15000f, 0.55405f,
  0.45370f, -0.15000f, 0.57552f, 0.41874f, 0.23034f, -0.12466f, 0.40884f, 0.25369f, 0.20806f, 0.40690f, 0.25999f, 0.24404f,
  0.40596f, 0.26464f, 0.26777f, 0.40527f, 0.26861f, 0.29024f, 0.40428f, 0.27321f, 0.31318f, 0.40309f, 0.27804f, 0.33525f,
  0.40196f, 0.28268f, 0.35589f, 0.40157f, 0.28708f, 0.37572f, 0.40278f, 0.29127f, 0.39598f, 0.40599f, 0.29434f, 0.41782f,
  0.41107f, 0.29310f, 0.44182f, 0.41795f, 0.28383f, 0.46773f, 0.42679f, 0.25495f, 0.49533f, 0.43787f, 0.13617f, 0.52498f,
  0.44966f, -0.15000f, 0.55537f, 0.45709f, -0.15000f, 0.57859f, 0.41958f, 0.26798f, -0.10679f, 0.40935f, 0.28231f, 0.21977f,
  0.40803f, 0.28626f, 0.25158f, 0.40732f, 0.28957f, 0.27364f, 0.40642f, 0.29281f, 0.29504f, 0.40571f, 0.29572f, 0.31645f,
  0.40479f, 0.29878f, 0.33752f, 0.40388f, 0.30174f, 0.35763f, 0.40354f, 0.30473f, 0.37721f, 0.40465f, 0.30806f, 0.39734f,
  0.40776f, 0.31110f, 0.41911f, 0.41273f, 0.31128f, 0.44300f, 0.41944f, 0.30562f, 0.46870f, 0.42799f, 0.28692f, 0.49595f,
  0.43868f, 0.22758f, 0.52514f, 0.45153f, -0.15000f, 0.55710f, 0.46059f, -0.15000f, 0.58208f, 0.42141f, 0.30099f, -0.15000f,
  0.41041f, 0.30912f, 0.23207f, 0.40938f, 0.31132f, 0.25966f, 0.40887f, 0.31329f, 0.27943f, 0.40832f, 0.31544f, 0.29938f,
  0.40764f, 0.31763f, 0.31984f, 0.40721f, 0.31952f, 0.34003f, 0.40673f, 0.32130f, 0.35977f, 0.40651f, 0.32316f, 0.37925f,
  0.40748f, 0.32565f, 0.39937f, 0.41046f, 0.32846f, 0.42122f, 0.41539f, 0.32941f, 0.44523f, 0.42206f, 0.32581f, 0.47098f,
  0.43049f, 0.31239f, 0.49820f, 0.44095f, 0.27336f, 0.52726f, 0.45376f, -0.03991f, 0.55940f, 0.46406f, -0.15000f, 0.58598f,
  0.42241f, 0.33261f, -0.14033f, 0.41181f, 0.33419f, 0.24415f, 0.41104f, 0.33521f, 0.26797f, 0.41078f, 0.33631f, 0.28554f,
  0.41057f, 0.33756f, 0.30369f, 0.41043f, 0.33902f, 0.32303f, 0.41036f, 0.34041f, 0.34258f, 0.41052f, 0.34159f, 0.36208f,
  0.41058f, 0.34275f, 0.38167f, 0.41130f, 0.34459f, 0.40195f, 0.41400f, 0.34719f, 0.42399f, 0.41882f, 0.34869f, 0.44818f,
  0.42543f, 0.34656f, 0.47405f, 0.43374f, 0.33668f, 0.50137f, 0.44404f, 0.30878f, 0.53053f, 0.45672f, 0.19574f, 0.56278f,
  0.46754f, -0.15000f, 0.59044f, 0.42387f, 0.36107f, -0.15000f, 0.41377f, 0.35762f, 0.25546f, 0.41326f, 0.35792f, 0.27619f,
  0.41327f, 0.35849f, 0.29178f, 0.41341f, 0.35921f, 0.30818f, 0.41376f, 0.36016f, 0.32614f, 0.41441f, 0.36131f, 0.34503f,
  0.41520f, 0.36244f, 0.36438f, 0.41587f, 0.36350f, 0.38432f, 0.41635f, 0.36499f, 0.40501f, 0.41855f, 0.36744f, 0.42743f,
  0.42312f, 0.36937f, 0.45193f, 0.42956f, 0.36841f, 0.47796f, 0.43766f, 0.36124f, 0.50539f, 0.44770f, 0.34078f, 0.53470f,
  0.46021f, 0.27446f, 0.56717f, 0.47122f, -0.15000f, 0.59562f, 0.42564f, 0.38708f, -0.15000f, 0.41684f, 0.38032f, 0.26596f,
  0.41654f, 0.38017f, 0.28439f, 0.41679f, 0.38045f, 0.29832f, 0.41722f, 0.38088f, 0.31308f, 0.41795f, 0.38157f, 0.32964f,
  0.41909f, 0.38260f, 0.34757f, 0.42061f, 0.38397f, 0.36662f, 0.42208f, 0.38545f, 0.38688f, 0.42276f, 0.38712f, 0.40836f,
  0.42423f, 0.38949f, 0.43142f, 0.42841f, 0.39161f, 0.45651f, 0.43454f, 0.39153f, 0.48280f, 0.44228f, 0.38649f, 0.51039f,
  0.45191f, 0.37142f, 0.53990f, 0.46412f, 0.32782f, 0.57263f, 0.47510f, 0.13730f, 0.60152f, 0.42996f, 0.41198f, -0.14189f,
  0.42196f, 0.40352f, 0.27603f, 0.42174f, 0.40310f, 0.29301f, 0.42214f, 0.40327f, 0.30570f, 0.42273f, 0.40357f, 0.31906f,
  0.42364f, 0.40415f, 0.33427f, 0.42499f, 0.40514f, 0.35112f, 0.42678f, 0.40664f, 0.36939f, 0.42878f, 0.40866f, 0.38940f,
  0.43026f, 0.41109f, 0.41163f, 0.43121f, 0.41380f, 0.43561f, 0.43481f, 0.41582f, 0.46174f, 0.44039f, 0.41621f, 0.48855f,
  0.44758f, 0.41280f, 0.51646f, 0.45663f, 0.40175f, 0.54627f, 0.46837f, 0.37178f, 0.57936f, 0.47921f, 0.29107f, 0.60868f,
  0.43770f, 0.43707f, -0.13060f, 0.43017f, 0.42814f, 0.28533f, 0.42986f, 0.42755f, 0.30201f, 0.43035f, 0.42777f, 0.31413f,
  0.43099f, 0.42813f, 0.32660f, 0.43194f, 0.42877f, 0.34080f, 0.43327f, 0.42984f, 0.35675f, 0.43501f, 0.43149f, 0.37428f,
  0.43699f, 0.43378f, 0.39355f, 0.43869f, 0.43658f, 0.41529f, 0.43983f, 0.43984f, 0.43983f, 0.44248f, 0.44243f, 0.46705f,
  0.44708f, 0.44303f, 0.49495f, 0.45341f, 0.44074f, 0.52356f, 0.46165f, 0.43272f, 0.55393f, 0.47275f, 0.41185f, 0.58759f,
  0.48328f, 0.36514f, 0.61751f, 0.44901f, 0.46294f, -0.14507f, 0.44174f, 0.45444f, 0.29318f, 0.44122f, 0.45371f, 0.31066f,
  0.44179f, 0.45413f, 0.32290f, 0.44248f, 0.45469f, 0.33506f, 0.44343f, 0.45554f, 0.34879f, 0.44471f, 0.45685f, 0.36435f,
  0.44633f, 0.45878f, 0.38163f, 0.44820f, 0.46145f, 0.40067f, 0.44993f, 0.46479f, 0.42202f, 0.45077f, 0.46825f, 0.44614f,
  0.45112f, 0.47112f, 0.47211f, 0.45423f, 0.47267f, 0.50128f, 0.45939f, 0.47126f, 0.53141f, 0.46653f, 0.46546f, 0.56289f,
  0.47679f, 0.45104f, 0.59749f, 0.48684f, 0.42208f, 0.62832f, 0.46353f, 0.49023f, -0.13169f, 0.45624f, 0.48255f, 0.29940f,
  0.45535f, 0.48163f, 0.31884f, 0.45600f, 0.48235f, 0.33175f, 0.45672f, 0.48320f, 0.34405f, 0.45765f, 0.48437f, 0.35765f,
  0.45884f, 0.48604f, 0.37314f, 0.46030f, 0.48836f, 0.39050f, 0.46187f, 0.49148f, 0.40974f, 0.46317f, 0.49539f, 0.43114f,
  0.46334f, 0.49949f, 0.45491f, 0.46208f, 0.50255f, 0.48002f, 0.46187f, 0.50507f, 0.50755f, 0.46472f, 0.50535f, 0.53918f,
  0.47031f, 0.50144f, 0.57282f, 0.47948f, 0.49177f, 0.60916f, 0.48879f, 0.47400f, 0.64145f, 0.48159f, 0.52058f, -0.15000f,
  0.47345f, 0.51320f, 0.30122f, 0.47193f, 0.51194f, 0.32483f, 0.47261f, 0.51306f, 0.33926f, 0.47332f, 0.51428f, 0.35233f,
  0.47416f, 0.51585f, 0.36633f, 0.47517f, 0.51796f, 0.38213f, 0.47630f, 0.52079f, 0.39992f, 0.47734f, 0.52444f, 0.41971f,
  0.47783f, 0.52882f, 0.44162f, 0.47699f, 0.53340f, 0.46561f, 0.47443f, 0.53714f, 0.49089f, 0.47146f, 0.54010f, 0.51730f,
  0.46991f, 0.54257f, 0.54739f, 0.47173f, 0.54192f, 0.58285f, 0.47874f, 0.53635f, 0.62234f, 0.48662f, 0.52658f, 0.65718f,
  0.50199f, 0.55469f, -0.15000f, 0.49357f, 0.54781f, 0.29115f, 0.49108f, 0.54594f, 0.32486f, 0.49172f, 0.54755f, 0.34283f,
  0.49232f, 0.54922f, 0.35804f, 0.49296f, 0.55124f, 0.37352f, 0.49363f, 0.55383f, 0.39052f, 0.49423f, 0.55719f, 0.40947f,
  0.49446f, 0.56136f, 0.43048f, 0.49380f, 0.56618f, 0.45355f, 0.49156f, 0.57109f, 0.47845f, 0.48737f, 0.57535f, 0.50450f,
  0.48199f, 0.57884f, 0.53134f, 0.47656f, 0.58241f, 0.56023f, 0.47218f, 0.58570f, 0.59429f, 0.47193f, 0.58633f, 0.63641f,
  -0.14999f, 0.52877f, 0.75588f, 0.52155f, 0.59209f, -0.15000f, 0.51773f, 0.58979f, 0.22734f, 0.51366f, 0.58655f, 0.30317f,
  0.51412f, 0.58872f, 0.33118f, 0.51448f, 0.59089f, 0.35347f, 0.51477f, 0.59336f, 0.37426f, 0.51492f, 0.59642f, 0.39548f,
  0.51475f, 0.60019f, 0.41805f, 0.51389f, 0.60469f, 0.44227f, 0.51182f, 0.60968f, 0.46810f, 0.50787f, 0.61467f, 0.49512f,
  0.50170f, 0.61915f, 0.52280f, 0.49365f, 0.62312f, 0.55085f, 0.48422f, 0.62749f, 0.58016f, 0.47302f, 0.63332f, 0.61333f,
  0.45746f, 0.64096f, 0.65512f, 0.43140f, 0.64811f, 0.69821f, 0.53780f, 0.62832f, -0.15000f, 0.53594f, 0.62888f, -0.15000f,
  0.53436f, 0.62858f, -0.08730f, 0.53433f, 0.63084f, 0.22426f, 0.53430f, 0.63333f, 0.29275f, 0.53407f, 0.63607f, 0.33786f,
  0.53864f, 0.66464f, 0.27597f, 0.52926f, 0.68298f, -0.15000f, 0.51192f, 0.69720f, -0.15000f, -0.08721f, 0.75901f, -0.15000f,
  0.23477f, 0.73281f, 0.31613f, 0.20906f, 0.73834f, 0.52227f, 0.15828f, 0.74334f, 0.59557f, 0.20046f, 0.74589f, 0.64398f,
  0.42574f, 0.71550f, 0.66122f, 0.41618f, 0.69013f, 0.68058f, -0.15000f, 0.70608f, 0.72710f, 0.44775f, -0.15000f, -0.13418f,
  0.44321f, -0.15000f, 0.15364f, 0.44387f, -0.15000f, 0.22345f, 0.43963f, -0.11642f, 0.24555f, 0.44062f, -0.15000f, 0.27686f,
  0.43970f, -0.15000f, 0.31033f, 0.43783f, -0.14934f, 0.33935f, 0.43569f, -0.12550f, 0.36450f, 0.43452f, -0.15000f, 0.38753f,
  0.43362f, -0.15000f, 0.40893f, 0.43442f, -0.15000f, 0.43036f, 0.43680f, -0.13590f, 0.45237f, 0.44105f, -0.15000f, 0.47574f,
  0.44556f, -0.15000f, 0.50004f, 0.45278f, -0.15000f, 0.52721f, 0.46087f, -0.15000f, 0.55275f, 0.46513f, -0.15000f, 0.57325f,
  0.45104f, -0.10222f, -0.15000f, 0.43999f, 0.07507f, 0.18182f, 0.43670f, 0.11542f, 0.23262f, 0.43539f, 0.13757f, 0.26229f,
  0.43456f, 0.15718f, 0.28941f, 0.43346f, 0.17605f, 0.31577f, 0.43189f, 0.19312f, 0.34042f, 0.43010f, 0.20741f, 0.36293f,
  0.42869f, 0.21813f, 0.38378f, 0.42846f, 0.22417f, 0.40409f, 0.43009f, 0.22294f, 0.42513f, 0.43387f, 0.20653f, 0.44796f,
  0.43979f, 0.13904f, 0.47321f, 0.44761f, -0.15000f, 0.50041f, 0.45458f, -0.15000f, 0.52732f, 0.46321f, -0.15000f, 0.55387f,
  0.46799f, -0.15000f, 0.57554f, 0.44462f, 0.18161f, -0.12515f, 0.43542f, 0.21858f, 0.20907f, 0.43228f, 0.22675f, 0.24723f,
  0.43121f, 0.23252f, 0.27123f, 0.43087f, 0.23881f, 0.29451f, 0.43034f, 0.24566f, 0.31813f, 0.42933f, 0.25258f, 0.34099f,
  0.42806f, 0.25902f, 0.36244f, 0.42706f, 0.26456f, 0.38270f, 0.42707f, 0.26865f, 0.40263f, 0.42883f, 0.27008f, 0.42339f,
  0.43269f, 0.26544f, 0.44597f, 0.43861f, 0.24444f, 0.47094f, 0.44671f, 0.17176f, 0.49836f, 0.45520f, -0.15000f, 0.52672f,
  0.46554f, -0.15000f, 0.55534f, 0.47130f, -0.15000f, 0.57830f, 0.44374f, 0.23417f, -0.10952f, 0.43418f, 0.25786f, 0.21964f,
  0.43136f, 0.26405f, 0.25581f, 0.43066f, 0.26781f, 0.27772f, 0.43014f, 0.27135f, 0.29858f, 0.42948f, 0.27539f, 0.32029f,
  0.42868f, 0.27968f, 0.34197f, 0.42771f, 0.28383f, 0.36276f, 0.42692f, 0.28760f, 0.38265f, 0.42701f, 0.29080f, 0.40235f,
  0.42878f, 0.29275f, 0.42295f, 0.43265f, 0.29116f, 0.44543f, 0.43860f, 0.27961f, 0.47032f, 0.44669f, 0.24373f, 0.49764f,
  0.45721f, 0.03875f, 0.52755f, 0.46777f, -0.15000f, 0.55721f, 0.47488f, -0.15000f, 0.58151f, 0.44473f, 0.27052f, -0.15000f,
  0.43413f, 0.28677f, 0.22982f, 0.43238f, 0.29066f, 0.26250f, 0.43186f, 0.29387f, 0.28373f, 0.43121f, 0.29652f, 0.30328f,
  0.43072f, 0.29906f, 0.32357f, 0.43004f, 0.30175f, 0.34420f, 0.42924f, 0.30439f, 0.36437f, 0.42857f, 0.30687f, 0.38395f,
  0.42864f, 0.30919f, 0.40349f, 0.43029f, 0.31104f, 0.42397f, 0.43401f, 0.31067f, 0.44635f, 0.43978f, 0.30331f, 0.47110f,
  0.44761f, 0.28034f, 0.49816f, 0.45778f, 0.20057f, 0.52767f, 0.47001f, -0.15000f, 0.55955f, 0.47868f, -0.15000f, 0.58509f,
  0.44557f, 0.30479f, -0.15000f, 0.43493f, 0.31321f, 0.24061f, 0.43360f, 0.31542f, 0.26954f, 0.43324f, 0.31743f, 0.28889f,
  0.43288f, 0.31950f, 0.30767f, 0.43238f, 0.32140f, 0.32700f, 0.43208f, 0.32310f, 0.34675f, 0.43167f, 0.32470f, 0.36645f,
  0.43125f, 0.32617f, 0.38585f, 0.43134f, 0.32769f, 0.40536f, 0.43285f, 0.32922f, 0.42587f, 0.43646f, 0.32942f, 0.44833f,
  0.44217f, 0.32441f, 0.47319f, 0.44990f, 0.30788f, 0.50029f, 0.45986f, 0.25795f, 0.52972f, 0.47251f, -0.15000f, 0.56240f,
  0.48257f, -0.15000f, 0.58915f, 0.44654f, 0.33570f, -0.13806f, 0.43615f, 0.33821f, 0.25144f, 0.43510f, 0.33926f, 0.27686f,
  0.43496f, 0.34047f, 0.29439f, 0.43485f, 0.34175f, 0.31173f, 0.43478f, 0.34318f, 0.33031f, 0.43469f, 0.34444f, 0.34940f,
  0.43483f, 0.34546f, 0.36870f, 0.43484f, 0.34631f, 0.38806f, 0.43499f, 0.34721f, 0.40767f, 0.43628f, 0.34845f, 0.42832f,
  0.43970f, 0.34903f, 0.45098f, 0.44531f, 0.34571f, 0.47606f, 0.45297f, 0.33341f, 0.50336f, 0.46282f, 0.29833f, 0.53296f,
  0.47540f, 0.10613f, 0.56586f, 0.48643f, -0.15000f, 0.59371f, 0.44785f, 0.36361f, -0.15000f, 0.43781f, 0.36177f, 0.26169f,
  0.43703f, 0.36210f, 0.28414f, 0.43711f, 0.36283f, 0.29999f, 0.43729f, 0.36364f, 0.31593f, 0.43762f, 0.36461f, 0.33337f,
  0.43813f, 0.36567f, 0.35194f, 0.43872f, 0.36658f, 0.37095f, 0.43940f, 0.36727f, 0.39042f, 0.43979f, 0.36789f, 0.41036f,
  0.44074f, 0.36895f, 0.43131f, 0.44380f, 0.36990f, 0.45429f, 0.44923f, 0.36794f, 0.47970f, 0.45673f, 0.35883f, 0.50728f,
  0.46640f, 0.33321f, 0.53711f, 0.47888f, 0.24082f, 0.57029f, 0.49033f, -0.15000f, 0.59912f, 0.44939f, 0.38914f, -0.15000f,
  0.44020f, 0.38430f, 0.27102f, 0.43965f, 0.38420f, 0.29116f, 0.43995f, 0.38466f, 0.30558f, 0.44039f, 0.38523f, 0.32021f,
  0.44108f, 0.38599f, 0.33650f, 0.44209f, 0.38696f, 0.35427f, 0.44342f, 0.38805f, 0.37307f, 0.44480f, 0.38901f, 0.39267f,
  0.44582f, 0.38983f, 0.41321f, 0.44645f, 0.39092f, 0.43476f, 0.44891f, 0.39222f, 0.45829f, 0.45401f, 0.39136f, 0.48422f,
  0.46125f, 0.38474f, 0.51217f, 0.47062f, 0.36575f, 0.54231f, 0.48287f, 0.30832f, 0.57582f, 0.49447f, -0.15000f, 0.60542f,
  0.45229f, 0.41354f, -0.15000f, 0.44392f, 0.40671f, 0.27944f, 0.44350f, 0.40633f, 0.29801f, 0.44397f, 0.40669f, 0.31130f,
  0.44459f, 0.40716f, 0.32477f, 0.44552f, 0.40785f, 0.33995f, 0.44686f, 0.40884f, 0.35682f, 0.44866f, 0.41016f, 0.37507f,
  0.45081f, 0.41171f, 0.39469f, 0.45272f, 0.41322f, 0.41582f, 0.45354f, 0.41478f, 0.43840f, 0.45515f, 0.41645f, 0.46282f,
  0.45977f, 0.41630f, 0.48964f, 0.46657f, 0.41157f, 0.51816f, 0.47546f, 0.39743f, 0.54873f, 0.48733f, 0.35870f, 0.58267f,
  0.49887f, 0.22997f, 0.61279f, 0.45730f, 0.43750f, -0.15000f, 0.44986f, 0.43010f, 0.28710f, 0.44943f, 0.42954f, 0.30495f,
  0.45000f, 0.42990f, 0.31754f, 0.45072f, 0.43039f, 0.33011f, 0.45175f, 0.43110f, 0.34429f, 0.45318f, 0.43218f, 0.36027f,
  0.45510f, 0.43371f, 0.37782f, 0.45747f, 0.43572f, 0.39693f, 0.45996f, 0.43812f, 0.41807f, 0.46171f, 0.44073f, 0.44175f,
  0.46267f, 0.44322f, 0.46744f, 0.46660f, 0.44345f, 0.49580f, 0.47268f, 0.44000f, 0.52528f, 0.48082f, 0.42943f, 0.55652f,
  0.49212f, 0.40246f, 0.59110f, 0.50348f, 0.33731f, 0.62187f, 0.46608f, 0.46258f, -0.14082f, 0.45901f, 0.45531f, 0.29328f,
  0.45841f, 0.45460f, 0.31168f, 0.45905f, 0.45510f, 0.32421f, 0.45981f, 0.45571f, 0.33638f, 0.46085f, 0.45659f, 0.34996f,
  0.46225f, 0.45787f, 0.36534f, 0.46410f, 0.45966f, 0.38237f, 0.46635f, 0.46207f, 0.40104f, 0.46878f, 0.46507f, 0.42169f,
  0.47077f, 0.46841f, 0.44516f, 0.47194f, 0.47194f, 0.47194f, 0.47464f, 0.47354f, 0.50206f, 0.47943f, 0.47106f, 0.53334f,
  0.48642f, 0.46307f, 0.56580f, 0.49690f, 0.44414f, 0.60134f, 0.50795f, 0.40529f, 0.63306f, 0.47859f, 0.48932f, -0.15000f,
  0.47173f, 0.48272f, 0.29609f, 0.47082f, 0.48185f, 0.31672f, 0.47155f, 0.48260f, 0.33002f, 0.47236f, 0.48347f, 0.34245f,
  0.47340f, 0.48464f, 0.35603f, 0.47478f, 0.48625f, 0.37137f, 0.47654f, 0.48847f, 0.38849f, 0.47865f, 0.49141f, 0.40735f,
  0.48094f, 0.49513f, 0.42821f, 0.48292f, 0.49948f, 0.45181f, 0.48361f, 0.50365f, 0.47875f, 0.48336f, 0.50652f, 0.50790f,
  0.48618f, 0.50615f, 0.54148f, 0.49148f, 0.50017f, 0.57637f, 0.50083f, 0.48691f, 0.61363f, 0.51141f, 0.46314f, 0.64681f,
  0.49498f, 0.51888f, -0.12784f, 0.48785f, 0.51279f, 0.29315f, 0.48642f, 0.51164f, 0.31881f, 0.48724f, 0.51278f, 0.33391f,
  0.48810f, 0.51401f, 0.34734f, 0.48914f, 0.51556f, 0.36151f, 0.49047f, 0.51765f, 0.37735f, 0.49211f, 0.52044f, 0.39505f,
  0.49400f, 0.52409f, 0.41464f, 0.49590f, 0.52872f, 0.43637f, 0.49721f, 0.53424f, 0.46080f, 0.49670f, 0.53970f, 0.48824f,
  0.49401f, 0.54327f, 0.51722f, 0.49219f, 0.54543f, 0.54931f, 0.49425f, 0.54289f, 0.58714f, 0.50196f, 0.53395f, 0.62785f,
  0.51176f, 0.52016f, 0.66356f, 0.51443f, 0.55204f, -0.15000f, 0.50753f, 0.54676f, 0.27455f, 0.50526f, 0.54511f, 0.31249f,
  0.50614f, 0.54676f, 0.33185f, 0.50701f, 0.54846f, 0.34793f, 0.50801f, 0.55052f, 0.36401f, 0.50920f, 0.55319f, 0.38142f,
  0.51058f, 0.55668f, 0.40061f, 0.51200f, 0.56120f, 0.42179f, 0.51309f, 0.56682f, 0.44520f, 0.51305f, 0.57335f, 0.47128f,
  0.51066f, 0.57977f, 0.50004f, 0.50554f, 0.58454f, 0.53024f, 0.49957f, 0.58793f, 0.56169f, 0.49507f, 0.59030f, 0.59814f,
  0.49684f, 0.58803f, 0.64289f, -0.15000f, 0.43874f, 0.77404f, 0.53442f, 0.58858f, -0.15000f, 0.53191f, 0.58754f, 0.17683f,
  0.52831f, 0.58494f, 0.27703f, 0.52916f, 0.58721f, 0.30840f, 0.52998f, 0.58952f, 0.33278f, 0.53083f, 0.59219f, 0.35562f,
  0.53175f, 0.59553f, 0.37852f, 0.53267f, 0.59981f, 0.40239f, 0.53332f, 0.60517f, 0.42781f, 0.53318f, 0.61162f, 0.45521f,
  0.53136f, 0.61873f, 0.48482f, 0.52676f, 0.62555f, 0.51625f, 0.51900f, 0.63107f, 0.54842f, 0.50915f, 0.63566f, 0.58108f,
  0.49813f, 0.64096f, 0.61674f, 0.48567f, 0.64752f, 0.66118f, 0.47124f, 0.65295f, 0.70711f, 0.55153f, 0.62143f, -0.15000f,
  0.55073f, 0.62265f, -0.15000f, 0.55042f, 0.62425f, -0.15000f, 0.55118f, 0.62721f, 0.15068f, 0.55189f, 0.63020f, 0.24643f,
  0.56142f, 0.65299f, 0.11158f, 0.56282f, 0.66016f, 0.24413f, 0.56429f, 0.67073f, 0.30660f, 0.56355f, 0.69349f, 0.24252f,
  0.54791f, 0.71329f, -0.15000f, -0.06774f, 0.77023f, -0.15000f, 0.27061f, 0.75176f, 0.42978f, 0.30864f, 0.75774f, 0.57626f,
  0.27860f, 0.76294f, 0.64267f, 0.46143f, 0.73653f, 0.67121f, 0.46021f, 0.69993f, 0.68701f, 0.31594f, 0.71614f, 0.73682f,
  0.47472f, -0.15000f, -0.12096f, 0.46877f, -0.15000f, 0.17750f, 0.46855f, -0.15000f, 0.24509f, 0.46541f, -0.15000f, 0.26511f,
  0.46601f, -0.15000f, 0.28982f, 0.46604f, -0.15000f, 0.31961f, 0.46473f, -0.14559f, 0.34815f, 0.46248f, -0.13165f, 0.37300f,
  0.46067f, -0.15000f, 0.39516f, 0.45892f, -0.15000f, 0.41569f, 0.45884f, -0.15000f, 0.43623f, 0.46007f, -0.14108f, 0.45705f,
  0.46271f, -0.15000f, 0.47893f, 0.46678f, -0.15000f, 0.50290f, 0.46699f, -0.15000f, 0.52575f, 0.47870f, -0.15000f, 0.55366f,
  0.48319f, -0.15000f, 0.57682f, 0.47794f, -0.15000f, -0.15000f, 0.46925f, -0.15000f, 0.18854f, 0.46488f, -0.03261f, 0.24589f,
  0.46306f, 0.03952f, 0.27555f, 0.46209f, 0.08636f, 0.30110f, 0.46113f, 0.12048f, 0.32593f, 0.45981f, 0.14699f, 0.34974f,
  0.45817f, 0.16689f, 0.37198f, 0.45655f, 0.18045f, 0.39276f, 0.45554f, 0.18670f, 0.41274f, 0.45589f, 0.18164f, 0.43295f,
  0.45826f, 0.15050f, 0.45449f, 0.46302f, -0.02955f, 0.47838f, 0.46835f, -0.15000f, 0.50307f, 0.47024f, -0.15000f, 0.52709f,
  0.48125f, -0.15000f, 0.55528f, 0.48612f, -0.15000f, 0.57922f, 0.47400f, 0.14917f, -0.15000f, 0.46272f, 0.20541f, 0.21960f,
  0.45921f, 0.21728f, 0.26030f, 0.45791f, 0.22444f, 0.28397f, 0.45743f, 0.23102f, 0.30572f, 0.45701f, 0.23772f, 0.32784f,
  0.45631f, 0.24425f, 0.34987f, 0.45529f, 0.25006f, 0.37107f, 0.45422f, 0.25468f, 0.39128f, 0.45359f, 0.25742f, 0.41095f,
  0.45415f, 0.25672f, 0.43091f, 0.45660f, 0.24858f, 0.45223f, 0.46135f, 0.22022f, 0.47584f, 0.46854f, 0.08625f, 0.50237f,
  0.47398f, -0.15000f, 0.52879f, 0.48400f, -0.15000f, 0.55727f, 0.48953f, -0.15000f, 0.58208f, 0.47154f, 0.22834f, -0.15000f,
  0.46085f, 0.25805f, 0.23228f, 0.45688f, 0.26442f, 0.26827f, 0.45622f, 0.26777f, 0.28943f, 0.45581f, 0.27112f, 0.30908f,
  0.45546f, 0.27472f, 0.32956f, 0.45504f, 0.27837f, 0.35052f, 0.45440f, 0.28172f, 0.37110f, 0.45365f, 0.28447f, 0.39098f,
  0.45322f, 0.28630f, 0.41045f, 0.45386f, 0.28639f, 0.43029f, 0.45633f, 0.28242f, 0.45152f, 0.46110f, 0.26767f, 0.47506f,
  0.46829f, 0.21715f, 0.50153f, 0.47803f, -0.15000f, 0.53112f, 0.48683f, -0.15000f, 0.55974f, 0.49338f, -0.15000f, 0.58541f,
  0.47123f, 0.27213f, -0.15000f, 0.46039f, 0.28978f, 0.24146f, 0.45773f, 0.29371f, 0.27498f, 0.45709f, 0.29671f, 0.29543f,
  0.45684f, 0.29870f, 0.31356f, 0.45650f, 0.30084f, 0.33268f, 0.45603f, 0.30301f, 0.35255f, 0.45546f, 0.30500f, 0.37244f,
  0.45486f, 0.30663f, 0.39198f, 0.45451f, 0.30774f, 0.41128f, 0.45509f, 0.30790f, 0.43101f, 0.45742f, 0.30554f, 0.45213f,
  0.46200f, 0.29612f, 0.47553f, 0.46895f, 0.26573f, 0.50181f, 0.47854f, 0.13205f, 0.53128f, 0.48968f, -0.15000f, 0.56261f,
  0.49756f, -0.15000f, 0.58919f, 0.47168f, 0.30766f, -0.14187f, 0.46079f, 0.31692f, 0.25084f, 0.45883f, 0.31905f, 0.28107f,
  0.45859f, 0.32104f, 0.30026f, 0.45837f, 0.32295f, 0.31803f, 0.45802f, 0.32429f, 0.33597f, 0.45787f, 0.32559f, 0.35504f,
  0.45762f, 0.32672f, 0.37445f, 0.45728f, 0.32754f, 0.39375f, 0.45707f, 0.32800f, 0.41299f, 0.45760f, 0.32795f, 0.43273f,
  0.45979f, 0.32633f, 0.45389f, 0.46425f, 0.31964f, 0.47738f, 0.47107f, 0.29823f, 0.50374f, 0.48046f, 0.22708f, 0.53318f,
  0.49265f, -0.15000f, 0.56597f, 0.50198f, -0.15000f, 0.59345f, 0.47243f, 0.33902f, -0.12576f, 0.46179f, 0.34228f, 0.26033f,
  0.46021f, 0.34320f, 0.28736f, 0.46016f, 0.34443f, 0.30502f, 0.46016f, 0.34562f, 0.32166f, 0.46019f, 0.34688f, 0.33934f,
  0.46017f, 0.34775f, 0.35763f, 0.46037f, 0.34839f, 0.37661f, 0.46046f, 0.34873f, 0.39579f, 0.46050f, 0.34874f, 0.41510f,
  0.46100f, 0.34848f, 0.43496f, 0.46300f, 0.34733f, 0.45627f, 0.46730f, 0.34250f, 0.47997f, 0.47405f, 0.32667f, 0.50660f,
  0.48336f, 0.27952f, 0.53629f, 0.49581f, -0.15000f, 0.56981f, 0.50651f, -0.15000f, 0.59816f, 0.47365f, 0.36691f, -0.15000f,
  0.46322f, 0.36623f, 0.26937f, 0.46196f, 0.36640f, 0.29362f, 0.46213f, 0.36718f, 0.30986f, 0.46237f, 0.36796f, 0.32538f,
  0.46273f, 0.36882f, 0.34217f, 0.46323f, 0.36968f, 0.36022f, 0.46375f, 0.37021f, 0.37879f, 0.46445f, 0.37043f, 0.39795f,
  0.46492f, 0.37029f, 0.41749f, 0.46543f, 0.36995f, 0.43764f, 0.46712f, 0.36921f, 0.45921f, 0.47115f, 0.36588f, 0.48323f,
  0.47775f, 0.35410f, 0.51024f, 0.48694f, 0.32055f, 0.54032f, 0.49936f, 0.15710f, 0.57426f, 0.51104f, -0.15000f, 0.60358f,
  0.47471f, 0.39253f, -0.14983f, 0.46520f, 0.38899f, 0.27750f, 0.46423f, 0.38874f, 0.29952f, 0.46461f, 0.38930f, 0.31453f,
  0.46510f, 0.38989f, 0.32904f, 0.46579f, 0.39059f, 0.34492f, 0.46674f, 0.39138f, 0.36234f, 0.46794f, 0.39215f, 0.38086f,
  0.46919f, 0.39260f, 0.40002f, 0.47037f, 0.39270f, 0.41997f, 0.47109f, 0.39250f, 0.44067f, 0.47235f, 0.39219f, 0.46270f,
  0.47593f, 0.39015f, 0.48723f, 0.48226f, 0.38150f, 0.51479f, 0.49122f, 0.35686f, 0.54537f, 0.50350f, 0.27234f, 0.57978f,
  0.51556f, -0.15000f, 0.61002f, 0.47653f, 0.41647f, -0.12026f, 0.46809f, 0.41116f, 0.28444f, 0.46732f, 0.41068f, 0.30489f,
  0.46789f, 0.41116f, 0.31892f, 0.46858f, 0.41171f, 0.33252f, 0.46954f, 0.41241f, 0.34756f, 0.47087f, 0.41329f, 0.36430f,
  0.47260f, 0.41433f, 0.38246f, 0.47466f, 0.41536f, 0.40179f, 0.47665f, 0.41607f, 0.42219f, 0.47804f, 0.41641f, 0.44378f,
  0.47889f, 0.41664f, 0.46663f, 0.48176f, 0.41574f, 0.49195f, 0.48767f, 0.40952f, 0.52035f, 0.49626f, 0.39109f, 0.55162f,
  0.50825f, 0.33730f, 0.58664f, 0.52050f, -0.15000f, 0.61784f, 0.48018f, 0.43992f, -0.15000f, 0.47250f, 0.43369f, 0.29000f,
  0.47182f, 0.43306f, 0.30968f, 0.47252f, 0.43355f, 0.32306f, 0.47334f, 0.43413f, 0.33595f, 0.47446f, 0.43490f, 0.35021f,
  0.47599f, 0.43595f, 0.36626f, 0.47803f, 0.43731f, 0.38392f, 0.48058f, 0.43894f, 0.40306f, 0.48345f, 0.44063f, 0.42382f,
  0.48591f, 0.44204f, 0.44640f, 0.48692f, 0.44319f, 0.47066f, 0.48877f, 0.44341f, 0.49723f, 0.49406f, 0.43893f, 0.52700f,
  0.50205f, 0.42492f, 0.55929f, 0.51357f, 0.38809f, 0.59514f, 0.52577f, 0.27871f, 0.62712f, 0.48613f, 0.46370f, -0.11160f,
  0.47939f, 0.45765f, 0.29377f, 0.47864f, 0.45689f, 0.31379f, 0.47941f, 0.45749f, 0.32701f, 0.48029f, 0.45817f, 0.33949f,
  0.48145f, 0.45908f, 0.35319f, 0.48302f, 0.46033f, 0.36867f, 0.48510f, 0.46200f, 0.38583f, 0.48772f, 0.46415f, 0.40459f,
  0.49081f, 0.46672f, 0.42513f, 0.49399f, 0.46953f, 0.44808f, 0.49615f, 0.47225f, 0.47408f, 0.49711f, 0.47418f, 0.50251f,
  0.50152f, 0.47096f, 0.53463f, 0.50850f, 0.45998f, 0.56857f, 0.51924f, 0.43395f, 0.60560f, 0.53127f, 0.37594f, 0.63864f,
  0.49662f, 0.48990f, -0.15000f, 0.48976f, 0.48390f, 0.29393f, 0.48876f, 0.48301f, 0.31624f, 0.48960f, 0.48382f, 0.33012f,
  0.49052f, 0.48471f, 0.34280f, 0.49169f, 0.48586f, 0.35643f, 0.49324f, 0.48741f, 0.37173f, 0.49524f, 0.48949f, 0.38875f,
  0.49775f, 0.49217f, 0.40741f, 0.50068f, 0.49552f, 0.42786f, 0.50377f, 0.49943f, 0.45067f, 0.50623f, 0.50350f, 0.47693f,
  0.50740f, 0.50740f, 0.50740f, 0.51014f, 0.50702f, 0.54259f, 0.51521f, 0.49837f, 0.57948f, 0.52467f, 0.47963f, 0.61841f,
  0.53642f, 0.44527f, 0.65299f, 0.51057f, 0.51827f, -0.15000f, 0.50414f, 0.51311f, 0.28519f, 0.50271f, 0.51200f, 0.31364f,
  0.50366f, 0.51316f, 0.32963f, 0.50465f, 0.51438f, 0.34354f, 0.50586f, 0.51589f, 0.35798f, 0.50741f, 0.51789f, 0.37392f,
  0.50939f, 0.52052f, 0.39157f, 0.51181f, 0.52394f, 0.41094f, 0.51461f, 0.52827f, 0.43218f, 0.51756f, 0.53354f, 0.45588f,
  0.51996f, 0.53953f, 0.48317f, 0.52026f, 0.54497f, 0.51504f, 0.51874f, 0.54770f, 0.54984f, 0.52076f, 0.54318f, 0.59112f,
  0.52824f, 0.52948f, 0.63377f, 0.53959f, 0.50922f, 0.67087f, 0.52855f, 0.55049f, -0.15000f, 0.52279f, 0.54624f, 0.25527f,
  0.52068f, 0.54474f, 0.29930f, 0.52175f, 0.54638f, 0.32062f, 0.52282f, 0.54806f, 0.33791f, 0.52408f, 0.55007f, 0.35480f,
  0.52564f, 0.55265f, 0.37272f, 0.52758f, 0.55604f, 0.39216f, 0.52989f, 0.56045f, 0.41330f, 0.53244f, 0.56607f, 0.43639f,
  0.53483f, 0.57311f, 0.46210f, 0.53603f, 0.58144f, 0.49160f, 0.53387f, 0.58945f, 0.52562f, 0.52797f, 0.59393f, 0.56169f,
  0.52280f, 0.59536f, 0.60189f, 0.52576f, 0.58852f, 0.65052f, 0.54134f, 0.55177f, 0.73950f, 0.54819f, 0.58599f, -0.15000f,
  0.54676f, 0.58572f, 0.06487f, 0.54358f, 0.58355f, 0.24241f, 0.54473f, 0.58581f, 0.28101f, 0.54592f, 0.58813f, 0.30854f,
  0.54722f, 0.59081f, 0.33401f, 0.54875f, 0.59416f, 0.35921f, 0.55057f, 0.59851f, 0.38465f, 0.55260f, 0.60413f, 0.41094f,
  0.55458f, 0.61128f, 0.43884f, 0.55581f, 0.62006f, 0.46933f, 0.55482f, 0.63004f, 0.50343f, 0.54949f, 0.63936f, 0.54101f,
  0.53944f, 0.64582f, 0.57976f, 0.52757f, 0.65070f, 0.61988f, 0.51677f, 0.65555f, 0.66844f, 0.51205f, 0.65783f, 0.71845f,
  0.56411f, 0.61533f, -0.15000f, 0.56457f, 0.61748f, -0.15000f, 0.56084f, 0.61176f, -0.15000f, 0.56741f, 0.62385f, -0.14662f,
  0.56873f, 0.62695f, 0.15349f, 0.57909f, 0.64638f, -0.15000f, 0.58502f, 0.65933f, -0.15000f, 0.58835f, 0.66899f, 0.18586f,
  0.59114f, 0.67999f, 0.29948f, 0.59361f, 0.69529f, 0.36785f, 0.59038f, 0.72933f, 0.27283f, 0.55041f, 0.75632f, -0.14999f,
  0.35965f, 0.77481f, 0.50815f, 0.32850f, 0.78114f, 0.63170f, 0.49672f, 0.76770f, 0.68393f, 0.50395f, 0.71263f, 0.69464f,
  0.42939f, 0.72868f, 0.74888f, 0.50301f, -0.15000f, -0.05742f, 0.49592f, -0.14391f, 0.20151f, 0.49310f, -0.15000f, 0.26314f,
  0.49180f, -0.15000f, 0.28523f, 0.49182f, -0.14758f, 0.30517f, 0.49125f, -0.13916f, 0.32816f, 0.49094f, -0.15000f, 0.35510f,
  0.48987f, -0.15000f, 0.38045f, 0.48802f, -0.15000f, 0.40297f, 0.48661f, -0.15000f, 0.42409f, 0.48534f, -0.15000f, 0.44393f,
  0.48546f, -0.15000f, 0.46406f, 0.48614f, -0.15000f, 0.48434f, 0.48831f, -0.15000f, 0.50665f, 0.49029f, -0.15000f, 0.53074f,
  0.49775f, -0.15000f, 0.55604f, 0.50273f, -0.15000f, 0.58200f, 0.50394f, -0.15000f, -0.15000f, 0.49729f, -0.14180f, 0.20763f,
  0.49453f, -0.15000f, 0.26668f, 0.49252f, -0.15000f, 0.29410f, 0.49137f, -0.14752f, 0.31644f, 0.49121f, -0.15000f, 0.33942f,
  0.48994f, -0.09254f, 0.36215f, 0.48837f, -0.02896f, 0.38376f, 0.48666f, 0.01423f, 0.40419f, 0.48522f, 0.02341f, 0.42382f,
  0.48463f, -0.02493f, 0.44340f, 0.48568f, -0.15000f, 0.46394f, 0.48744f, -0.15000f, 0.48484f, 0.49005f, -0.15000f, 0.50723f,
  0.49249f, -0.15000f, 0.53167f, 0.50060f, -0.15000f, 0.55815f, 0.50565f, -0.15000f, 0.58441f, 0.50848f, -0.12055f, -0.15000f,
  0.49329f, 0.14872f, 0.22754f, 0.48852f, 0.18191f, 0.27457f, 0.48663f, 0.19551f, 0.29875f, 0.48591f, 0.20496f, 0.31957f,
  0.48553f, 0.21308f, 0.34040f, 0.48501f, 0.22011f, 0.36141f, 0.48422f, 0.22552f, 0.38204f, 0.48324f, 0.22863f, 0.40197f,
  0.48238f, 0.22839f, 0.42138f, 0.48218f, 0.22229f, 0.44082f, 0.48340f, 0.20272f, 0.46119f, 0.48679f, 0.13585f, 0.48355f,
  0.49212f, -0.15000f, 0.50818f, 0.49530f, -0.15000f, 0.53307f, 0.50372f, -0.15000f, 0.56066f, 0.50917f, -0.15000f, 0.58738f,
  0.50254f, 0.20266f, -0.15000f, 0.48963f, 0.24769f, 0.24460f, 0.48523f, 0.25601f, 0.28209f, 0.48364f, 0.26037f, 0.30316f,
  0.48322f, 0.26394f, 0.32207f, 0.48310f, 0.26729f, 0.34146f, 0.48300f, 0.27026f, 0.36154f, 0.48269f, 0.27248f, 0.38164f,
  0.48216f, 0.27355f, 0.40130f, 0.48163f, 0.27294f, 0.42058f, 0.48163f, 0.26948f, 0.43996f, 0.48292f, 0.25984f, 0.46027f,
  0.48632f, 0.23337f, 0.48256f, 0.49237f, 0.12821f, 0.50785f, 0.49841f, -0.15000f, 0.53472f, 0.50716f, -0.15000f, 0.56359f,
  0.51324f, -0.15000f, 0.59090f, 0.50085f, 0.26477f, -0.13793f, 0.48889f, 0.28788f, 0.25394f, 0.48487f, 0.29292f, 0.28900f,
  0.48426f, 0.29510f, 0.30856f, 0.48405f, 0.29698f, 0.32611f, 0.48379f, 0.29877f, 0.34420f, 0.48347f, 0.30032f, 0.36315f,
  0.48314f, 0.30138f, 0.38252f, 0.48276f, 0.30164f, 0.40182f, 0.48240f, 0.30079f, 0.42095f, 0.48246f, 0.29817f, 0.44026f,
  0.48368f, 0.29184f, 0.46049f, 0.48692f, 0.27589f, 0.48267f, 0.49276f, 0.22786f, 0.50780f, 0.50141f, -0.15000f, 0.53656f,
  0.51076f, -0.15000f, 0.56690f, 0.51772f, -0.15000f, 0.59484f, 0.50081f, 0.30587f, -0.12425f, 0.48890f, 0.31827f, 0.26237f,
  0.48584f, 0.32062f, 0.29430f, 0.48566f, 0.32262f, 0.31367f, 0.48527f, 0.32387f, 0.33008f, 0.48525f, 0.32482f, 0.34723f,
  0.48521f, 0.32559f, 0.36550f, 0.48512f, 0.32593f, 0.38438f, 0.48494f, 0.32565f, 0.40341f, 0.48476f, 0.32450f, 0.42246f,
  0.48487f, 0.32213f, 0.44177f, 0.48602f, 0.31728f, 0.46204f, 0.48910f, 0.30597f, 0.48426f, 0.49477f, 0.27510f, 0.50944f,
  0.50341f, 0.13157f, 0.53839f, 0.51446f, -0.15000f, 0.57059f, 0.52269f, -0.15000f, 0.59947f, 0.50124f, 0.34025f, -0.10987f,
  0.48957f, 0.34526f, 0.27068f, 0.48709f, 0.34606f, 0.29962f, 0.48712f, 0.34726f, 0.31768f, 0.48718f, 0.34830f, 0.33382f,
  0.48704f, 0.34908f, 0.35028f, 0.48734f, 0.34944f, 0.36789f, 0.48764f, 0.34943f, 0.38639f, 0.48787f, 0.34887f, 0.40529f,
  0.48800f, 0.34756f, 0.42439f, 0.48825f, 0.34531f, 0.44383f, 0.48931f, 0.34137f, 0.46424f, 0.49222f, 0.33293f, 0.48663f,
  0.49777f, 0.31100f, 0.51206f, 0.50633f, 0.23580f, 0.54130f, 0.51823f, -0.15000f, 0.57478f, 0.52800f, -0.15000f, 0.60447f,
  0.50216f, 0.36998f, -0.15000f, 0.49076f, 0.37032f, 0.27850f, 0.48870f, 0.37022f, 0.30483f, 0.48895f, 0.37097f, 0.32167f,
  0.48925f, 0.37163f, 0.33694f, 0.48965f, 0.37225f, 0.35306f, 0.49019f, 0.37276f, 0.37045f, 0.49072f, 0.37262f, 0.38841f,
  0.49148f, 0.37207f, 0.40726f, 0.49209f, 0.37084f, 0.42652f, 0.49258f, 0.36879f, 0.44624f, 0.49355f, 0.36557f, 0.46692f,
  0.49619f, 0.35924f, 0.48958f, 0.50153f, 0.34318f, 0.51538f, 0.50999f, 0.29458f, 0.54509f, 0.52221f, -0.15000f, 0.57955f,
  0.53345f, -0.15000f, 0.61006f, 0.50273f, 0.39669f, -0.14152f, 0.49244f, 0.39390f, 0.28535f, 0.49076f, 0.39332f, 0.30959f,
  0.49124f, 0.39387f, 0.32538f, 0.49178f, 0.39438f, 0.33987f, 0.49250f, 0.39489f, 0.35533f, 0.49344f, 0.39537f, 0.37226f,
  0.49461f, 0.39568f, 0.39039f, 0.49580f, 0.39538f, 0.40912f, 0.49708f, 0.39451f, 0.42870f, 0.49803f, 0.39285f, 0.44891f,
  0.49895f, 0.39030f, 0.47007f, 0.50119f, 0.38569f, 0.49316f, 0.50618f, 0.37393f, 0.51947f, 0.51443f, 0.34000f, 0.54982f,
  0.52663f, 0.16890f, 0.58501f, 0.53902f, -0.15000f, 0.61640f, 0.50418f, 0.42108f, -0.15000f, 0.49480f, 0.41647f, 0.29079f,
  0.49344f, 0.41568f, 0.31357f, 0.49412f, 0.41619f, 0.32854f, 0.49490f, 0.41670f, 0.34235f, 0.49590f, 0.41728f, 0.35721f,
  0.49723f, 0.41792f, 0.37369f, 0.49893f, 0.41853f, 0.39162f, 0.50092f, 0.41893f, 0.41070f, 0.50289f, 0.41870f, 0.43060f,
  0.50463f, 0.41774f, 0.45157f, 0.50574f, 0.41593f, 0.47355f, 0.50744f, 0.41280f, 0.49732f, 0.51187f, 0.40440f, 0.52441f,
  0.51975f, 0.37979f, 0.55566f, 0.53177f, 0.29405f, 0.59172f, 0.54461f, -0.15000f, 0.62398f, 0.50633f, 0.44415f, -0.15000f,
  0.49823f, 0.43879f, 0.29437f, 0.49709f, 0.43790f, 0.31647f, 0.49793f, 0.43848f, 0.33089f, 0.49888f, 0.43908f, 0.34419f,
  0.50010f, 0.43981f, 0.35853f, 0.50172f, 0.44071f, 0.37457f, 0.50384f, 0.44176f, 0.39226f, 0.50646f, 0.44283f, 0.41138f,
  0.50940f, 0.44366f, 0.43188f, 0.51214f, 0.44378f, 0.45370f, 0.51401f, 0.44302f, 0.47700f, 0.51518f, 0.44133f, 0.50194f,
  0.51873f, 0.43570f, 0.53022f, 0.52607f, 0.41739f, 0.56281f, 0.53770f, 0.36292f, 0.60007f, 0.55079f, -0.15000f, 0.63367f,
  0.51060f, 0.46737f, -0.12694f, 0.50343f, 0.46186f, 0.29530f, 0.50235f, 0.46092f, 0.31785f, 0.50330f, 0.46160f, 0.33217f,
  0.50435f, 0.46234f, 0.34521f, 0.50567f, 0.46326f, 0.35919f, 0.50744f, 0.46444f, 0.37487f, 0.50976f, 0.46593f, 0.39227f,
  0.51270f, 0.46771f, 0.41129f, 0.51624f, 0.46963f, 0.43197f, 0.52012f, 0.47135f, 0.45464f, 0.52338f, 0.47229f, 0.47956f,
  0.52469f, 0.47232f, 0.50655f, 0.52694f, 0.46931f, 0.53671f, 0.53343f, 0.45528f, 0.57149f, 0.54441f, 0.41757f, 0.61045f,
  0.55749f, 0.30871f, 0.64541f, 0.51802f, 0.49203f, -0.12779f, 0.51148f, 0.48683f, 0.29161f, 0.51026f, 0.48580f, 0.31668f,
  0.51128f, 0.48668f, 0.33166f, 0.51237f, 0.48761f, 0.34497f, 0.51372f, 0.48875f, 0.35897f, 0.51549f, 0.49024f, 0.37455f,
  0.51781f, 0.49217f, 0.39185f, 0.52075f, 0.49459f, 0.41079f, 0.52434f, 0.49750f, 0.43145f, 0.52851f, 0.50077f, 0.45425f,
  0.53281f, 0.50405f, 0.48014f, 0.53570f, 0.50670f, 0.51001f, 0.53665f, 0.50717f, 0.54316f, 0.54185f, 0.49613f, 0.58182f,
  0.55159f, 0.46848f, 0.62341f, 0.56455f, 0.41175f, 0.66022f, 0.52938f, 0.51924f, -0.14475f, 0.52351f, 0.51478f, 0.27704f,
  0.52195f, 0.51360f, 0.30972f, 0.52306f, 0.51479f, 0.32705f, 0.52420f, 0.51600f, 0.34171f, 0.52558f, 0.51747f, 0.35659f,
  0.52735f, 0.51936f, 0.37279f, 0.52963f, 0.52183f, 0.39060f, 0.53249f, 0.52496f, 0.41002f, 0.53596f, 0.52886f, 0.43111f,
  0.53997f, 0.53354f, 0.45431f, 0.54418f, 0.53887f, 0.48055f, 0.54756f, 0.54421f, 0.51156f, 0.54870f, 0.54870f, 0.54869f,
  0.55125f, 0.54337f, 0.59329f, 0.55826f, 0.52209f, 0.63959f, 0.57093f, 0.48956f, 0.67915f, 0.54496f, 0.55007f, -0.14457f,
  0.54042f, 0.54684f, 0.23058f, 0.53833f, 0.54538f, 0.28503f, 0.53956f, 0.54699f, 0.30940f, 0.54081f, 0.54863f, 0.32847f,
  0.54227f, 0.55056f, 0.34656f, 0.54410f, 0.55302f, 0.36532f, 0.54642f, 0.55619f, 0.38529f, 0.54931f, 0.56028f, 0.40662f,
  0.55278f, 0.56547f, 0.42952f, 0.55674f, 0.57195f, 0.45448f, 0.56087f, 0.57992f, 0.48263f, 0.56410f, 0.58925f, 0.51621f,
  0.56335f, 0.59767f, 0.55770f, 0.55849f, 0.59983f, 0.60368f, 0.56059f, 0.58635f, 0.65874f, 0.57299f, 0.56777f, 0.70349f,
  0.56239f, 0.58348f, -0.15000f, 0.56290f, 0.58461f, -0.15000f, 0.56038f, 0.58306f, 0.18826f, 0.56177f, 0.58525f, 0.24448f,
  0.56323f, 0.58752f, 0.27933f, 0.56485f, 0.59010f, 0.30906f, 0.56681f, 0.59332f, 0.33788f, 0.56923f, 0.59747f, 0.36598f,
  0.57221f, 0.60284f, 0.39373f, 0.57571f, 0.60975f, 0.42203f, 0.57952f, 0.61860f, 0.45198f, 0.58298f, 0.62984f, 0.48525f,
  0.58407f, 0.64351f, 0.52448f, 0.57814f, 0.65651f, 0.57142f, 0.56481f, 0.66311f, 0.62102f, 0.55334f, 0.66532f, 0.67688f,
  0.55734f, 0.66124f, 0.73299f, 0.58338f, 0.61671f, -0.15000f, 0.58290f, 0.61748f, -0.15000f, 0.58291f, 0.61874f, -0.15000f,
  0.58414f, 0.62126f, -0.15000f, 0.58599f, 0.62449f, -0.15000f, 0.58791f, 0.62795f, 0.10750f, 0.59012f, 0.63209f, 0.22999f,
  0.60699f, 0.66099f, -0.15000f, 0.61541f, 0.67754f, -0.02927f, 0.62068f, 0.69085f, 0.26675f, 0.62530f, 0.70674f, 0.37039f,
  0.62860f, 0.72824f, 0.44758f, 0.61805f, 0.77651f, 0.43713f, 0.41369f, 0.80520f, 0.57547f, 0.39807f, 0.81046f, 0.69217f,
  0.55071f, 0.72967f, 0.70332f, 0.50705f, 0.74498f, 0.76446f, 0.53182f, -0.15000f, 0.11003f, 0.52681f, -0.15000f, 0.22244f,
  0.52364f, -0.15000f, 0.27270f, 0.52192f, -0.15000f, 0.29941f, 0.52126f, -0.15000f, 0.32066f, 0.52155f, -0.15000f, 0.34065f,
  0.52811f, -0.15000f, 0.37752f, 0.52615f, -0.15000f, 0.40014f, 0.52322f, -0.15000f, 0.41931f, 0.51657f, -0.15000f, 0.43143f,
  0.51480f, -0.15000f, 0.45210f, 0.51430f, -0.15000f, 0.47326f, 0.51177f, -0.15000f, 0.49079f, 0.51278f, -0.15000f, 0.51283f,
  0.51810f, -0.15000f, 0.53707f, 0.52014f, -0.15000f, 0.56188f, 0.52551f, -0.15000f, 0.58981f, 0.53415f, -0.15000f, 0.03966f,
  0.52760f, -0.15000f, 0.22364f, 0.52345f, -0.15000f, 0.28171f, 0.52083f, -0.12608f, 0.31257f, 0.52038f, -0.15000f, 0.33157f,
  0.52084f, -0.15000f, 0.35083f, 0.52287f, -0.15000f, 0.37744f, 0.52143f, -0.15000f, 0.39839f, 0.51785f, -0.15000f, 0.41533f,
  0.51620f, -0.15000f, 0.43489f, 0.51467f, -0.15000f, 0.45393f, 0.51417f, -0.15000f, 0.47348f, 0.51309f, -0.15000f, 0.49193f,
  0.51420f, -0.15000f, 0.51357f, 0.51988f, -0.15000f, 0.53824f, 0.52297f, -0.15000f, 0.56416f, 0.52834f, -0.15000f, 0.59218f,
  0.53783f, -0.15000f, -0.15000f, 0.52820f, -0.15000f, 0.22710f, 0.52265f, -0.13019f, 0.28695f, 0.51955f, 0.00245f, 0.31461f,
  0.51823f, 0.06939f, 0.33576f, 0.51763f, 0.10070f, 0.35592f, 0.51711f, 0.11914f, 0.37611f, 0.51640f, 0.12841f, 0.39611f,
  0.51548f, 0.12762f, 0.41563f, 0.51451f, 0.11179f, 0.43472f, 0.51386f, 0.05875f, 0.45374f, 0.51416f, -0.12048f, 0.47341f,
  0.51485f, -0.15000f, 0.49335f, 0.51605f, -0.15000f, 0.51461f, 0.52188f, -0.15000f, 0.53971f, 0.52630f, -0.15000f, 0.56692f,
  0.53179f, -0.15000f, 0.59520f, 0.54155f, -0.13848f, -0.15000f, 0.52380f, 0.18433f, 0.24787f, 0.51777f, 0.21757f, 0.29634f,
  0.51491f, 0.22925f, 0.31889f, 0.51403f, 0.23532f, 0.33764f, 0.51393f, 0.23925f, 0.35632f, 0.51403f, 0.24159f, 0.37562f,
  0.51397f, 0.24197f, 0.39513f, 0.51363f, 0.23955f, 0.41443f, 0.51315f, 0.23294f, 0.43346f, 0.51286f, 0.21893f, 0.45249f,
  0.51335f, 0.18733f, 0.47215f, 0.51550f, 0.07513f, 0.49343f, 0.51830f, -0.15000f, 0.51590f, 0.52417f, -0.15000f, 0.54149f,
  0.53008f, -0.15000f, 0.57009f, 0.53598f, -0.15000f, 0.59891f, 0.53718f, 0.21285f, -0.15000f, 0.52105f, 0.26963f, 0.26346f,
  0.51534f, 0.27914f, 0.30242f, 0.51437f, 0.28246f, 0.32338f, 0.51412f, 0.28462f, 0.34098f, 0.51387f, 0.28623f, 0.35839f,
  0.51362f, 0.28710f, 0.37651f, 0.51350f, 0.28670f, 0.39529f, 0.51337f, 0.28448f, 0.41426f, 0.51316f, 0.27971f, 0.43318f,
  0.51308f, 0.27094f, 0.45220f, 0.51365f, 0.25417f, 0.47186f, 0.51574f, 0.21494f, 0.49309f, 0.52031f, -0.00032f, 0.51708f,
  0.52674f, -0.15000f, 0.54366f, 0.53424f, -0.15000f, 0.57369f, 0.54073f, -0.15000f, 0.60315f, 0.53536f, 0.28625f, -0.15000f,
  0.52083f, 0.31128f, 0.27279f, 0.51594f, 0.31587f, 0.30869f, 0.51535f, 0.31747f, 0.32803f, 0.51531f, 0.31840f, 0.34453f,
  0.51531f, 0.31897f, 0.36113f, 0.51531f, 0.31900f, 0.37866f, 0.51532f, 0.31813f, 0.39693f, 0.51528f, 0.31593f, 0.41557f,
  0.51524f, 0.31186f, 0.43437f, 0.51529f, 0.30502f, 0.45341f, 0.51588f, 0.29319f, 0.47312f, 0.51785f, 0.26917f, 0.49439f,
  0.52222f, 0.19867f, 0.51840f, 0.52964f, -0.15000f, 0.54622f, 0.53869f, -0.15000f, 0.57765f, 0.54611f, -0.15000f, 0.60807f,
  0.53536f, 0.33179f, -0.15000f, 0.52105f, 0.34376f, 0.28083f, 0.51703f, 0.34523f, 0.31329f, 0.51708f, 0.34641f, 0.33232f,
  0.51677f, 0.34707f, 0.34791f, 0.51704f, 0.34718f, 0.36378f, 0.51736f, 0.34686f, 0.38077f, 0.51774f, 0.34581f, 0.39874f,
  0.51809f, 0.34369f, 0.41727f, 0.51837f, 0.34007f, 0.43611f, 0.51864f, 0.33433f, 0.45528f, 0.51928f, 0.32512f, 0.47516f,
  0.52114f, 0.30813f, 0.49659f, 0.52535f, 0.26669f, 0.52080f, 0.53290f, -0.06079f, 0.54916f, 0.54337f, -0.15000f, 0.58200f,
  0.55211f, -0.15000f, 0.61363f, 0.53539f, 0.36857f, -0.15000f, 0.52191f, 0.37208f, 0.28791f, 0.51850f, 0.37194f, 0.31758f,
  0.51880f, 0.37259f, 0.33550f, 0.51914f, 0.37302f, 0.35086f, 0.51957f, 0.37327f, 0.36650f, 0.51986f, 0.37289f, 0.38279f,
  0.52067f, 0.37195f, 0.40050f, 0.52152f, 0.37011f, 0.41900f, 0.52228f, 0.36700f, 0.43801f, 0.52292f, 0.36215f, 0.45747f,
  0.52367f, 0.35472f, 0.47765f, 0.52539f, 0.34204f, 0.49936f, 0.52938f, 0.31427f, 0.52388f, 0.53679f, 0.21442f, 0.55269f,
  0.54817f, -0.15000f, 0.58679f, 0.55872f, -0.15000f, 0.61988f, 0.53538f, 0.39926f, -0.12996f, 0.52329f, 0.39784f, 0.29367f,
  0.52040f, 0.39690f, 0.32123f, 0.52096f, 0.39734f, 0.33824f, 0.52156f, 0.39764f, 0.35299f, 0.52231f, 0.39783f, 0.36818f,
  0.52326f, 0.39780f, 0.38464f, 0.52417f, 0.39720f, 0.40203f, 0.52562f, 0.39586f, 0.42059f, 0.52702f, 0.39343f, 0.43990f,
  0.52821f, 0.38948f, 0.45982f, 0.52921f, 0.38347f, 0.48051f, 0.53078f, 0.37379f, 0.50266f, 0.53441f, 0.35420f, 0.52764f,
  0.54156f, 0.29739f, 0.55705f, 0.55332f, -0.15000f, 0.59237f, 0.56567f, -0.15000f, 0.62678f, 0.53613f, 0.42574f, -0.15000f,
  0.52524f, 0.42188f, 0.29764f, 0.52283f, 0.42060f, 0.32384f, 0.52364f, 0.42103f, 0.34016f, 0.52450f, 0.42139f, 0.35444f,
  0.52556f, 0.42169f, 0.36926f, 0.52692f, 0.42190f, 0.38548f, 0.52862f, 0.42187f, 0.40313f, 0.53035f, 0.42121f, 0.42173f,
  0.53258f, 0.41970f, 0.44148f, 0.53457f, 0.41682f, 0.46209f, 0.53609f, 0.41211f, 0.48359f, 0.53755f, 0.40473f, 0.50647f,
  0.54067f, 0.39067f, 0.53212f, 0.54737f, 0.35349f, 0.56238f, 0.55914f, 0.08755f, 0.59899f, 0.57290f, -0.15000f, 0.63438f,
  0.53730f, 0.44989f, -0.15000f, 0.52800f, 0.44495f, 0.29917f, 0.52598f, 0.44357f, 0.32491f, 0.52701f, 0.44413f, 0.34084f,
  0.52809f, 0.44464f, 0.35481f, 0.52943f, 0.44519f, 0.36935f, 0.53115f, 0.44576f, 0.38539f, 0.53334f, 0.44627f, 0.40304f,
  0.53600f, 0.44653f, 0.42211f, 0.53900f, 0.44618f, 0.44243f, 0.54189f, 0.44460f, 0.46380f, 0.54437f, 0.44137f, 0.48652f,
  0.54602f, 0.43591f, 0.51062f, 0.54845f, 0.42597f, 0.53731f, 0.55444f, 0.40030f, 0.56882f, 0.56587f, 0.30081f, 0.60693f,
  0.58010f, -0.15000f, 0.64285f, 0.53979f, 0.47305f, -0.13733f, 0.53202f, 0.46797f, 0.29709f, 0.53024f, 0.46661f, 0.32367f,
  0.53144f, 0.46734f, 0.33964f, 0.53268f, 0.46806f, 0.35357f, 0.53420f, 0.46889f, 0.36801f, 0.53617f, 0.46987f, 0.38397f,
  0.53873f, 0.47100f, 0.40163f, 0.54193f, 0.47216f, 0.42091f, 0.54576f, 0.47310f, 0.44177f, 0.54997f, 0.47331f, 0.46428f,
  0.55382f, 0.47200f, 0.48849f, 0.55642f, 0.46858f, 0.51459f, 0.55814f, 0.46205f, 0.54303f, 0.56299f, 0.44419f, 0.57646f,
  0.57380f, 0.38442f, 0.61680f, 0.58795f, -0.15000f, 0.65387f, 0.54484f, 0.49688f, -0.15000f, 0.53815f, 0.49211f, 0.28863f,
  0.53643f, 0.49075f, 0.31858f, 0.53771f, 0.49170f, 0.33542f, 0.53904f, 0.49265f, 0.34981f, 0.54065f, 0.49377f, 0.36452f,
  0.54272f, 0.49515f, 0.38064f, 0.54541f, 0.49686f, 0.39846f, 0.54885f, 0.49889f, 0.41795f, 0.55312f, 0.50114f, 0.43916f,
  0.55819f, 0.50330f, 0.46238f, 0.56373f, 0.50470f, 0.48818f, 0.56839f, 0.50419f, 0.51702f, 0.57027f, 0.50112f, 0.54870f,
  0.57332f, 0.48955f, 0.58526f, 0.58299f, 0.44856f, 0.62916f, 0.59728f, 0.31655f, 0.66920f, 0.55309f, 0.52262f, -0.13404f,
  0.54770f, 0.51875f, 0.26504f, 0.54579f, 0.51733f, 0.30537f, 0.54713f, 0.51855f, 0.32508f, 0.54851f, 0.51979f, 0.34118f,
  0.55014f, 0.52122f, 0.35708f, 0.55221f, 0.52302f, 0.37409f, 0.55488f, 0.52530f, 0.39263f, 0.55829f, 0.52814f, 0.41272f,
  0.56254f, 0.53156f, 0.43441f, 0.56771f, 0.53552f, 0.45807f, 0.57376f, 0.53976f, 0.48451f, 0.58025f, 0.54360f, 0.51533f,
  0.58478f, 0.54554f, 0.55225f, 0.58574f, 0.54162f, 0.59434f, 0.59328f, 0.51009f, 0.64494f, 0.60735f, 0.44735f, 0.68875f,
  0.56479f, 0.55101f, -0.15000f, 0.56218f, 0.54945f, 0.18881f, 0.55988f, 0.54785f, 0.26726f, 0.56129f, 0.54944f, 0.29714f,
  0.56275f, 0.55106f, 0.31927f, 0.56444f, 0.55292f, 0.33941f, 0.56655f, 0.55524f, 0.35966f, 0.56924f, 0.55820f, 0.38078f,
  0.57263f, 0.56195f, 0.40297f, 0.57684f, 0.56664f, 0.42638f, 0.58192f, 0.57238f, 0.45140f, 0.58786f, 0.57927f, 0.47890f,
  0.59437f, 0.58725f, 0.51064f, 0.60002f, 0.59544f, 0.55023f, 0.60125f, 0.60126f, 0.60125f, 0.60332f, 0.58086f, 0.66523f,
  0.61628f, 0.54555f, 0.71528f, 0.57939f, 0.58260f, -0.15000f, 0.57989f, 0.58331f, -0.15000f, 0.58032f, 0.58431f, 0.02441f,
  0.58189f, 0.58642f, 0.17966f, 0.58359f, 0.58864f, 0.23646f, 0.58548f, 0.59113f, 0.27680f, 0.58776f, 0.59417f, 0.31257f,
  0.59063f, 0.59805f, 0.34590f, 0.59423f, 0.60303f, 0.37699f, 0.59868f, 0.60936f, 0.40705f, 0.60404f, 0.61740f, 0.43738f,
  0.61027f, 0.62762f, 0.46942f, 0.61701f, 0.64077f, 0.50545f, 0.62245f, 0.65787f, 0.55019f, 0.61798f, 0.67579f, 0.61266f,
  0.60279f, 0.67663f, 0.68513f, 0.62748f, 0.63449f, 0.81071f, 0.60924f, 0.62482f, -0.15000f, 0.60677f, 0.62269f, -0.15000f,
  0.60794f, 0.62487f, -0.15000f, 0.60659f, 0.62413f, -0.15000f, 0.59649f, 0.60973f, -0.15000f, 0.60780f, 0.62717f, -0.15000f,
  0.61063f, 0.63135f, -0.08402f, 0.61391f, 0.63633f, 0.20201f, 0.63063f, 0.66266f, -0.15000f, 0.64263f, 0.68234f, -0.15000f,
  0.65360f, 0.70196f, 0.18502f, 0.66176f, 0.71994f, 0.35667f, 0.66984f, 0.74406f, 0.45522f, 0.66998f, 0.76874f, 0.55627f,
  0.65388f, 0.82511f, 0.66115f, 0.60843f, 0.75410f, 0.71137f, 0.58006f, 0.76701f, 0.78528f, 0.56834f, -0.15000f, 0.20291f,
  0.56386f, -0.15000f, 0.25139f, 0.56057f, -0.15000f, 0.28577f, 0.55843f, -0.15000f, 0.30931f, 0.55638f, -0.15000f, 0.33218f,
  0.55530f, -0.15000f, 0.35165f, 0.56260f, -0.15000f, 0.38765f, 0.56157f, -0.15000f, 0.41202f, 0.55814f, -0.15000f, 0.43311f,
  0.55490f, -0.15000f, 0.45210f, 0.55203f, -0.15000f, 0.46969f, 0.54854f, -0.15000f, 0.48714f, 0.54468f, -0.15000f, 0.50468f,
  0.54226f, -0.15000f, 0.52257f, 0.54375f, -0.15000f, 0.54516f, 0.55095f, -0.15000f, 0.57566f, 0.55554f, -0.15000f, 0.60305f,
  0.56951f, -0.15000f, 0.18560f, 0.56408f, -0.15000f, 0.24839f, 0.55992f, -0.15000f, 0.28915f, 0.55710f, -0.15000f, 0.31542f,
  0.55483f, -0.15000f, 0.33829f, 0.55430f, -0.15000f, 0.35764f, 0.56015f, -0.15000f, 0.39218f, 0.55827f, -0.15000f, 0.41387f,
  0.55532f, -0.15000f, 0.43324f, 0.55313f, -0.15000f, 0.45141f, 0.55118f, -0.15000f, 0.46931f, 0.54854f, -0.15000f, 0.48712f,
  0.54439f, -0.15000f, 0.49945f, 0.54440f, -0.15000f, 0.52232f, 0.54614f, -0.15000f, 0.54695f, 0.55349f, -0.15000f, 0.57769f,
  0.55812f, -0.15000f, 0.60532f, 0.57130f, -0.15000f, 0.15362f, 0.56439f, -0.15000f, 0.24390f, 0.55899f, -0.15000f, 0.29385f,
  0.55501f, -0.15000f, 0.32557f, 0.55296f, -0.15000f, 0.34667f, 0.55318f, -0.15000f, 0.36580f, 0.55595f, -0.15000f, 0.39327f,
  0.55414f, -0.15000f, 0.41302f, 0.55272f, -0.15000f, 0.43214f, 0.55146f, -0.15000f, 0.45061f, 0.55033f, -0.15000f, 0.46902f,
  0.54860f, -0.15000f, 0.48719f, 0.54572f, -0.15000f, 0.50140f, 0.54634f, -0.15000f, 0.52400f, 0.54890f, -0.15000f, 0.54905f,
  0.55656f, -0.15000f, 0.58023f, 0.56152f, -0.15000f, 0.60833f, 0.57392f, -0.14638f, 0.07592f, 0.56509f, -0.15000f, 0.23283f,
  0.55774f, -0.15000f, 0.29985f, 0.55391f, -0.15000f, 0.33154f, 0.55210f, -0.09187f, 0.35346f, 0.55142f, -0.03142f, 0.37316f,
  0.55132f, -0.01116f, 0.39263f, 0.55117f, -0.02273f, 0.41207f, 0.55076f, -0.07255f, 0.43126f, 0.55018f, -0.15000f, 0.45016f,
  0.54934f, -0.15000f, 0.46839f, 0.54875f, -0.15000f, 0.48719f, 0.54746f, -0.15000f, 0.50378f, 0.54877f, -0.15000f, 0.52605f,
  0.55210f, -0.15000f, 0.55149f, 0.56044f, -0.15000f, 0.58350f, 0.56564f, -0.15000f, 0.61208f, 0.56623f, -0.13309f, -0.15000f,
  0.56442f, -0.05956f, 0.23186f, 0.55433f, 0.18734f, 0.31041f, 0.55053f, 0.21605f, 0.33714f, 0.54985f, 0.22389f, 0.35670f,
  0.54938f, 0.22813f, 0.37466f, 0.54912f, 0.22884f, 0.39277f, 0.54914f, 0.22460f, 0.41140f, 0.54918f, 0.21356f, 0.43026f,
  0.54911f, 0.19121f, 0.44911f, 0.54900f, 0.14269f, 0.46801f, 0.54919f, -0.04639f, 0.48736f, 0.54957f, -0.15000f, 0.50651f,
  0.55164f, -0.15000f, 0.52847f, 0.55576f, -0.15000f, 0.55431f, 0.56489f, -0.15000f, 0.58724f, 0.57057f, -0.15000f, 0.61652f,
  0.58170f, -0.00708f, -0.15000f, 0.56108f, 0.25417f, 0.26118f, 0.55224f, 0.28279f, 0.31865f, 0.55117f, 0.28737f, 0.34221f,
  0.55094f, 0.28919f, 0.36032f, 0.55078f, 0.28978f, 0.37735f, 0.55068f, 0.28883f, 0.39474f, 0.55063f, 0.28560f, 0.41273f,
  0.55060f, 0.27885f, 0.43113f, 0.55066f, 0.26654f, 0.44980f, 0.55074f, 0.24459f, 0.46871f, 0.55108f, 0.20016f, 0.48815f,
  0.55231f, 0.02112f, 0.50882f, 0.55494f, -0.15000f, 0.53117f, 0.55976f, -0.15000f, 0.55735f, 0.56937f, -0.15000f, 0.59095f,
  0.57631f, -0.15000f, 0.62180f, 0.57621f, 0.28306f, -0.14201f, 0.56057f, 0.32038f, 0.27803f, 0.55305f, 0.33017f, 0.32533f,
  0.55222f, 0.33171f, 0.34650f, 0.55230f, 0.33200f, 0.36345f, 0.55246f, 0.33158f, 0.37973f, 0.55271f, 0.33014f, 0.39663f,
  0.55305f, 0.32712f, 0.41435f, 0.55342f, 0.32170f, 0.43267f, 0.55378f, 0.31269f, 0.45136f, 0.55411f, 0.29795f, 0.47040f,
  0.55461f, 0.27228f, 0.49003f, 0.55584f, 0.21594f, 0.51089f, 0.55889f, -0.15000f, 0.53416f, 0.56424f, -0.15000f, 0.56081f,
  0.57440f, -0.15000f, 0.59512f, 0.58301f, -0.15000f, 0.62806f, 0.57603f, 0.34600f, -0.12935f, 0.56040f, 0.36297f, 0.28896f,
  0.55416f, 0.36561f, 0.32953f, 0.55433f, 0.36625f, 0.35017f, 0.55403f, 0.36639f, 0.36614f, 0.55454f, 0.36573f, 0.38180f,
  0.55518f, 0.36433f, 0.39829f, 0.55596f, 0.36174f, 0.41582f, 0.55683f, 0.35736f, 0.43416f, 0.55770f, 0.35032f, 0.45305f,
  0.55847f, 0.33926f, 0.47240f, 0.55924f, 0.32138f, 0.49238f, 0.56051f, 0.28847f, 0.51357f, 0.56342f, 0.19439f, 0.53716f,
  0.56930f, -0.15000f, 0.56473f, 0.57992f, -0.15000f, 0.59973f, 0.59051f, -0.15000f, 0.63508f, 0.57639f, 0.39104f, -0.15000f,
  0.56108f, 0.39633f, 0.29602f, 0.55580f, 0.39605f, 0.33258f, 0.55634f, 0.39626f, 0.35218f, 0.55695f, 0.39619f, 0.36806f,
  0.55770f, 0.39581f, 0.38359f, 0.55815f, 0.39479f, 0.39954f, 0.55945f, 0.39281f, 0.41698f, 0.56092f, 0.38945f, 0.43544f,
  0.56243f, 0.38401f, 0.45466f, 0.56381f, 0.37547f, 0.47450f, 0.56502f, 0.36211f, 0.49503f, 0.56640f, 0.33962f, 0.51674f,
  0.56911f, 0.29103f, 0.54079f, 0.57504f, -0.15000f, 0.56917f, 0.58600f, -0.15000f, 0.60489f, 0.59905f, -0.15000f, 0.64321f,
  0.57590f, 0.42620f, -0.15000f, 0.56246f, 0.42498f, 0.29965f, 0.55799f, 0.42346f, 0.33404f, 0.55887f, 0.42363f, 0.35298f,
  0.55980f, 0.42364f, 0.36850f, 0.56091f, 0.42345f, 0.38383f, 0.56230f, 0.42291f, 0.40016f, 0.56401f, 0.42178f, 0.41779f,
  0.56569f, 0.41944f, 0.43618f, 0.56802f, 0.41553f, 0.45590f, 0.57024f, 0.40912f, 0.47645f, 0.57213f, 0.39892f, 0.49781f,
  0.57379f, 0.38244f, 0.52033f, 0.57627f, 0.35139f, 0.54508f, 0.58175f, 0.25257f, 0.57422f, 0.59278f, -0.15000f, 0.61077f,
  0.60859f, -0.15000f, 0.65248f, 0.57595f, 0.45493f, -0.15000f, 0.56458f, 0.45095f, 0.29932f, 0.56080f, 0.44897f, 0.33327f,
  0.56198f, 0.44932f, 0.35195f, 0.56323f, 0.44957f, 0.36737f, 0.56468f, 0.44972f, 0.38266f, 0.56651f, 0.44969f, 0.39907f,
  0.56879f, 0.44931f, 0.41693f, 0.57155f, 0.44825f, 0.43615f, 0.67545f, 0.31476f, 0.48275f, 0.57769f, 0.44154f, 0.47779f,
  0.58066f, 0.43405f, 0.50036f, 0.58296f, 0.42168f, 0.52414f, 0.58528f, 0.40002f, 0.55000f, 0.59009f, 0.34709f, 0.58022f,
  0.60083f, -0.15000f, 0.61821f, 0.61902f, -0.15000f, 0.66272f, 0.57691f, 0.48038f, -0.15000f, 0.56768f, 0.47559f, 0.29341f,
  0.56444f, 0.47352f, 0.32912f, 0.56587f, 0.47414f, 0.34814f, 0.56737f, 0.47471f, 0.36380f, 0.56912f, 0.47528f, 0.37932f,
  0.57133f, 0.47584f, 0.39598f, 0.57412f, 0.47630f, 0.41421f, 0.57759f, 0.47643f, 0.43399f, 0.70289f, 0.35052f, 0.46050f,
  0.58590f, 0.47365f, 0.47769f, 0.59047f, 0.46899f, 0.50191f, 0.59411f, 0.46010f, 0.52764f, 0.59667f, 0.44444f, 0.55535f,
  0.60056f, 0.41110f, 0.58724f, 0.61062f, 0.24315f, 0.62754f, 0.62986f, -0.15000f, 0.67361f, 0.57921f, 0.50442f, -0.13853f,
  0.57230f, 0.50018f, 0.27750f, 0.56942f, 0.49816f, 0.31926f, 0.57101f, 0.49908f, 0.33973f, 0.57268f, 0.50000f, 0.35630f,
  0.57463f, 0.50099f, 0.37249f, 0.57707f, 0.50213f, 0.38976f, 0.58022f, 0.50343f, 0.40859f, 0.58421f, 0.50477f, 0.42906f,
  0.71255f, 0.47366f, 0.44493f, 0.59493f, 0.50626f, 0.47514f, 0.60125f, 0.50482f, 0.50120f, 0.60702f, 0.49979f, 0.52950f,
  0.61101f, 0.48893f, 0.56040f, 0.61395f, 0.46692f, 0.59513f, 0.62251f, 0.39161f, 0.63879f, 0.63998f, -0.15000f, 0.68458f,
  0.58429f, 0.52942f, -0.13664f, 0.57958f, 0.52622f, 0.23519f, 0.57678f, 0.52424f, 0.29705f, 0.57844f, 0.52548f, 0.32204f,
  0.58019f, 0.52674f, 0.34122f, 0.58221f, 0.52814f, 0.35931f, 0.58474f, 0.52982f, 0.37810f, 0.58800f, 0.53187f, 0.39821f,
  0.59218f, 0.53431f, 0.41981f, 0.59746f, 0.53706f, 0.44300f, 0.60399f, 0.53987f, 0.46809f, 0.61184f, 0.54210f, 0.49578f,
  0.62059f, 0.54226f, 0.52708f, 0.62820f, 0.53732f, 0.56278f, 0.63161f, 0.52368f, 0.60312f, 0.63736f, 0.48016f, 0.65260f,
  0.65294f, 0.17719f, 0.70191f, 0.59181f, 0.55577f, -0.15000f, 0.59128f, 0.55567f, -0.01413f, 0.58829f, 0.55363f, 0.23133f,
  0.58996f, 0.55520f, 0.27588f, 0.59177f, 0.55685f, 0.30517f, 0.59382f, 0.55868f, 0.33000f, 0.59636f, 0.56091f, 0.35379f,
  0.59960f, 0.56369f, 0.37778f, 0.60374f, 0.56714f, 0.40240f, 0.60897f, 0.57134f, 0.42792f, 0.61550f, 0.57632f, 0.45478f,
  0.62359f, 0.58197f, 0.48383f, 0.63351f, 0.58782f, 0.51664f, 0.64516f, 0.59223f, 0.55625f, 0.65475f, 0.59005f, 0.60706f,
  0.65646f, 0.56728f, 0.66919f, 0.67041f, 0.48219f, 0.72889f, 0.60159f, 0.58365f, -0.15000f, 0.60381f, 0.58607f, -0.15000f,
  0.60599f, 0.58847f, -0.15000f, 0.60812f, 0.59082f, -0.15000f, 0.61015f, 0.59305f, 0.10963f, 0.61237f, 0.59549f, 0.21131f,
  0.61503f, 0.59841f, 0.27057f, 0.61839f, 0.60208f, 0.31779f, 0.62264f, 0.60672f, 0.35766f, 0.62799f, 0.61255f, 0.39321f,
  0.63464f, 0.61980f, 0.42702f, 0.64282f, 0.62878f, 0.46097f, 0.65279f, 0.63987f, 0.49703f, 0.66476f, 0.65358f, 0.53836f,
  0.67793f, 0.67000f, 0.59281f, 0.68185f, 0.68186f, 0.68185f, 0.68700f, 0.63468f, 0.77120f, 0.62586f, 0.62008f, -0.15000f,
  0.62652f, 0.62110f, -0.15000f, 0.62743f, 0.62238f, -0.15000f, 0.62876f, 0.62416f, -0.15000f, 0.63048f, 0.62646f, -0.15000f,
  0.63285f, 0.62952f, -0.15000f, 0.63617f, 0.63368f, -0.15000f, 0.64036f, 0.63886f, -0.15000f, 0.64534f, 0.64509f, 0.08207f,
  0.65136f, 0.65273f, 0.27031f, 0.65884f, 0.66245f, 0.34966f, 0.66810f, 0.67491f, 0.40883f, 0.67954f, 0.69123f, 0.46078f,
  0.71925f, 0.75755f, 0.46388f, 0.74736f, 0.81933f, 0.55326f, 0.70233f, 0.79074f, 0.70042f, 0.67044f, 0.79892f, 0.81427f,
  0.60992f, -0.15000f, -0.12388f, 0.60871f, -0.15000f, -0.13778f, 0.59863f, -0.15000f, 0.28721f, 0.57442f, -0.15000f, 0.33796f,
  0.57860f, -0.15000f, 0.35836f, 0.57504f, -0.15000f, 0.37627f, 0.56956f, -0.15000f, 0.39472f, 0.56556f, -0.15000f, 0.41257f,
  0.58097f, -0.15000f, 0.43506f, 0.57954f, -0.15000f, 0.45594f, 0.57658f, -0.15000f, 0.47488f, 0.57296f, -0.15000f, 0.49263f,
  0.56995f, -0.15000f, 0.51062f, 0.56860f, -0.15000f, 0.53075f, 0.57053f, -0.15000f, 0.55572f, 0.58072f, -0.15000f, 0.59089f,
  0.58971f, -0.15000f, 0.62205f, 0.61009f, -0.15000f, -0.15000f, 0.60847f, -0.15000f, -0.13732f, 0.59804f, -0.15000f, 0.28733f,
  0.59920f, -0.15000f, 0.33122f, 0.58014f, -0.15000f, 0.35882f, 0.57708f, -0.15000f, 0.37747f, 0.57195f, -0.15000f, 0.39648f,
  0.56649f, -0.15000f, 0.41571f, 0.58087f, -0.15000f, 0.43850f, 0.57954f, -0.15000f, 0.45836f, 0.57692f, -0.15000f, 0.47691f,
  0.57395f, -0.15000f, 0.49455f, 0.57165f, -0.15000f, 0.51262f, 0.57091f, -0.15000f, 0.53281f, 0.57299f, -0.15000f, 0.55764f,
  0.58304f, -0.15000f, 0.59274f, 0.59210f, -0.15000f, 0.62423f, 0.60981f, -0.15000f, -0.12038f, 0.60769f, -0.15000f, -0.07142f,
  0.59720f, -0.15000f, 0.28913f, 0.59308f, -0.15000f, 0.33172f, 0.58344f, -0.15000f, 0.35858f, 0.58106f, -0.15000f, 0.37827f,
  0.57633f, -0.15000f, 0.39806f, 0.57087f, -0.15000f, 0.41828f, 0.56684f, -0.15000f, 0.43672f, 0.57983f, -0.15000f, 0.46073f,
  0.57764f, -0.15000f, 0.47895f, 0.57535f, -0.15000f, 0.49665f, 0.57374f, -0.15000f, 0.51481f, 0.57359f, -0.15000f, 0.53510f,
  0.57597f, -0.15000f, 0.55998f, 0.58602f, -0.15000f, 0.59515f, 0.59525f, -0.15000f, 0.62701f, 0.60976f, -0.15000f, -0.12021f,
  0.60751f, -0.15000f, -0.06815f, 0.59609f, -0.15000f, 0.29051f, 0.58455f, -0.15000f, 0.33776f, 0.58291f, -0.15000f, 0.35433f,
  0.58433f, -0.15000f, 0.37767f, 0.58219f, -0.15000f, 0.40111f, 0.57704f, -0.15000f, 0.42063f, 0.57263f, -0.15000f, 0.44046f,
  0.56999f, -0.15000f, 0.45787f, 0.57895f, -0.15000f, 0.48090f, 0.57728f, -0.15000f, 0.49884f, 0.57640f, -0.15000f, 0.51732f,
  0.57683f, -0.15000f, 0.53778f, 0.57949f, -0.15000f, 0.56274f, 0.58952f, -0.15000f, 0.59792f, 0.59942f, -0.15000f, 0.63079f,
  0.59341f, -0.15000f, 0.18706f, 0.58620f, -0.15000f, 0.27248f, 0.58875f, -0.15000f, 0.29825f, 0.58661f, -0.15000f, 0.33737f,
  0.58800f, -0.15000f, 0.36154f, 0.58516f, -0.15000f, 0.38274f, 0.58379f, -0.15000f, 0.40419f, 0.58326f, -0.15000f, 0.42459f,
  0.57981f, -0.15000f, 0.44355f, 0.57740f, -0.15000f, 0.46193f, 0.57433f, -0.15000f, 0.47898f, 0.57994f, -0.15000f, 0.50106f,
  0.57953f, -0.15000f, 0.52002f, 0.58056f, -0.15000f, 0.54080f, 0.58364f, -0.15000f, 0.56590f, 0.59378f, -0.15000f, 0.60136f,
  0.60454f, -0.15000f, 0.63545f, 0.59993f, -0.13205f, 0.07534f, 0.59612f, -0.15000f, 0.23685f, 0.59196f, -0.15000f, 0.29525f,
  0.58877f, -0.15000f, 0.33701f, 0.58727f, 0.00159f, 0.36523f, 0.58624f, 0.07913f, 0.38704f, 0.58547f, 0.09927f, 0.40695f,
  0.58487f, 0.08763f, 0.42633f, 0.58448f, 0.01436f, 0.44556f, 0.58429f, -0.15000f, 0.46477f, 0.58264f, -0.15000f, 0.48318f,
  0.57904f, -0.15000f, 0.50045f, 0.58349f, -0.15000f, 0.52296f, 0.58482f, -0.15000f, 0.54415f, 0.58836f, -0.15000f, 0.56948f,
  0.59888f, -0.15000f, 0.60546f, 0.61071f, -0.15000f, 0.64108f, 0.60919f, 0.07600f, -0.15000f, 0.60838f, -0.15000f, -0.12947f,
  0.59132f, 0.22649f, 0.30793f, 0.58861f, 0.25520f, 0.34732f, 0.58793f, 0.26280f, 0.37073f, 0.58754f, 0.26544f, 0.39038f,
  0.60421f, 0.08120f, 0.41136f, 0.60396f, 0.05519f, 0.43239f, 0.58735f, 0.24108f, 0.44710f, 0.58748f, 0.20874f, 0.46627f,
  0.58764f, 0.12709f, 0.48561f, 0.58749f, -0.14188f, 0.50514f, 0.58825f, -0.15000f, 0.52590f, 0.58975f, -0.15000f, 0.54783f,
  0.59378f, -0.15000f, 0.57354f, 0.60463f, -0.15000f, 0.61004f, 0.61811f, -0.15000f, 0.64784f, 0.61069f, 0.28164f, -0.15000f,
  0.60789f, 0.24864f, 0.07676f, 0.59014f, 0.32973f, 0.32363f, 0.58921f, 0.33376f, 0.35389f, 0.58918f, 0.33447f, 0.37456f,
  0.60729f, 0.28264f, 0.39297f, 0.61680f, 0.21219f, 0.41312f, 0.62408f, -0.05235f, 0.43518f, 0.62062f, 0.05685f, 0.45750f,
  0.59159f, 0.29840f, 0.46789f, 0.59228f, 0.26723f, 0.48759f, 0.59296f, 0.19744f, 0.50777f, 0.59378f, -0.15000f, 0.52883f,
  0.59554f, -0.15000f, 0.55175f, 0.59994f, -0.15000f, 0.57806f, 0.61131f, -0.15000f, 0.61534f, 0.62677f, -0.15000f, 0.65576f,
  0.61152f, 0.36319f, -0.11623f, 0.60442f, 0.36242f, 0.21585f, 0.59182f, 0.37993f, 0.33022f, 0.59159f, 0.38092f, 0.35762f,
  0.60570f, 0.36465f, 0.37588f, 0.61810f, 0.33877f, 0.39357f, 0.62893f, 0.29497f, 0.41287f, 0.63757f, 0.21028f, 0.43497f,
  0.64312f, -0.13463f, 0.45949f, 0.63676f, 0.10218f, 0.48303f, 0.61701f, 0.27367f, 0.49780f, 0.59920f, 0.30160f, 0.51041f,
  0.60050f, 0.22062f, 0.53219f, 0.60264f, -0.15000f, 0.55593f, 0.60708f, -0.15000f, 0.58317f, 0.61897f, -0.15000f, 0.62132f,
  0.63696f, -0.15000f, 0.66515f, 0.61283f, 0.41258f, -0.15000f, 0.60265f, 0.41529f, 0.25721f, 0.59328f, 0.41812f, 0.33311f,
  0.59371f, 0.41814f, 0.35851f, 0.61027f, 0.40923f, 0.37664f, 0.62511f, 0.39335f, 0.39347f, 0.63833f, 0.36689f, 0.41141f,
  0.64969f, 0.32073f, 0.43242f, 0.65824f, 0.22984f, 0.45740f, 0.66225f, -0.10970f, 0.48496f, 0.65277f, 0.17046f, 0.50941f,
  0.60685f, 0.36448f, 0.51314f, 0.60868f, 0.32342f, 0.53584f, 0.61099f, 0.19831f, 0.56046f, 0.61536f, -0.15000f, 0.58881f,
  0.62768f, -0.15000f, 0.62804f, 0.64894f, -0.15000f, 0.67619f, 0.61515f, 0.45180f, -0.15000f, 0.60300f, 0.45111f, 0.26577f,
  0.59554f, 0.44992f, 0.33171f, 0.59651f, 0.44992f, 0.35645f, 0.59784f, 0.44976f, 0.37516f, 0.62675f, 0.44111f, 0.39217f,
  0.64364f, 0.42724f, 0.40942f, 0.65801f, 0.40295f, 0.42898f, 0.67017f, 0.36072f, 0.45284f, 0.67924f, 0.27778f, 0.48126f,
  0.68284f, -0.00532f, 0.51206f, 0.66964f, 0.22956f, 0.53736f, 0.61882f, 0.38798f, 0.53971f, 0.62137f, 0.33200f, 0.56558f,
  0.62575f, -0.15000f, 0.59534f, 0.63752f, -0.15000f, 0.63543f, 0.66281f, -0.15000f, 0.68886f, 0.61435f, 0.48396f, -0.15000f,
  0.60474f, 0.48086f, 0.25722f, 0.59862f, 0.47840f, 0.32472f, 0.60003f, 0.47871f, 0.35017f, 0.60176f, 0.47900f, 0.36940f,
  0.60372f, 0.47914f, 0.38734f, 0.64040f, 0.47577f, 0.40604f, 0.66099f, 0.46531f, 0.42464f, 0.67805f, 0.44467f, 0.44654f,
  0.69190f, 0.40794f, 0.47396f, 0.70164f, 0.33956f, 0.50691f, 0.70284f, 0.24047f, 0.54160f, 0.67654f, 0.35812f, 0.56336f,
  0.63452f, 0.40653f, 0.57114f, 0.63853f, 0.30718f, 0.60267f, 0.64882f, -0.15000f, 0.64359f, 0.67583f, -0.15000f, 0.70057f,
  0.61195f, 0.51009f, -0.15000f, 0.60798f, 0.50817f, 0.22326f, 0.60280f, 0.50538f, 0.30833f, 0.60452f, 0.50611f, 0.33678f,
  0.60655f, 0.50690f, 0.35775f, 0.60885f, 0.50766f, 0.37703f, 0.61169f, 0.50843f, 0.39670f, 0.64729f, 0.51154f, 0.41909f,
  0.67673f, 0.50667f, 0.43956f, 0.69938f, 0.49121f, 0.46344f, 0.71656f, 0.45958f, 0.49498f, 0.72757f, 0.40248f, 0.53441f,
  0.72280f, 0.36511f, 0.57385f, 0.65102f, 0.46786f, 0.57643f, 0.65517f, 0.41550f, 0.61094f, 0.66350f, -0.15000f, 0.65405f,
  0.69105f, -0.15000f, 0.71413f, 0.61360f, 0.53570f, -0.15000f, 0.61351f, 0.53534f, 0.06789f, 0.60885f, 0.53252f, 0.26932f,
  0.61073f, 0.53366f, 0.30808f, 0.61293f, 0.53493f, 0.33414f, 0.61542f, 0.53628f, 0.35694f, 0.61850f, 0.53782f, 0.37939f,
  0.62243f, 0.53960f, 0.40261f, 0.62747f, 0.54157f, 0.42699f, 0.68356f, 0.54978f, 0.45525f, 0.72109f, 0.54309f, 0.47921f,
  0.74652f, 0.51708f, 0.51365f, 0.76300f, 0.45771f, 0.56247f, 0.67088f, 0.52758f, 0.57923f, 0.67740f, 0.49524f, 0.61939f,
  0.68417f, 0.37490f, 0.66784f, 0.70825f, -0.15000f, 0.72905f, 0.61557f, 0.56053f, -0.15000f, 0.61791f, 0.56153f, -0.15000f,
  0.61846f, 0.56188f, 0.08362f, 0.62035f, 0.56341f, 0.21802f, 0.62262f, 0.56515f, 0.27139f, 0.62516f, 0.56703f, 0.30907f,
  0.62829f, 0.56925f, 0.34131f, 0.63228f, 0.57196f, 0.37157f, 0.63742f, 0.57526f, 0.40122f, 0.64401f, 0.57916f, 0.43101f,
  0.65240f, 0.58355f, 0.46175f, 0.72772f, 0.59943f, 0.49938f, 0.78380f, 0.58826f, 0.52375f, 0.81940f, 0.49854f, 0.57581f,
  0.70640f, 0.57554f, 0.62392f, 0.71379f, 0.51967f, 0.68357f, 0.72858f, -0.15000f, 0.74685f, 0.63258f, 0.59395f, -0.15000f,
  0.63336f, 0.59501f, -0.15000f, 0.63452f, 0.59635f, -0.15000f, 0.63608f, 0.59809f, -0.15000f, 0.63848f, 0.60045f, -0.15000f,
  0.64140f, 0.60319f, -0.15000f, 0.64466f, 0.60621f, 0.13343f, 0.67015f, 0.61685f, -0.02422f, 0.68421f, 0.62439f, 0.19182f,
  0.70035f, 0.63317f, 0.28544f, 0.71974f, 0.64353f, 0.35207f, 0.74269f, 0.65524f, 0.41292f, 0.76023f, 0.66464f, 0.48783f,
  0.76829f, 0.66975f, 0.55927f, 0.73519f, 0.66665f, 0.60682f, 0.76177f, 0.65379f, 0.69340f, 0.77031f, 0.55408f, 0.78727f,
  0.65694f, 0.63334f, -0.15000f, 0.65770f, 0.63413f, -0.15000f, 0.65854f, 0.63502f, -0.15000f, 0.65980f, 0.63633f, -0.15000f,
  0.66135f, 0.63792f, -0.15000f, 0.66324f, 0.63987f, -0.15000f, 0.66578f, 0.64255f, -0.15000f, 0.66950f, 0.64643f, -0.15000f,
  0.67477f, 0.65193f, -0.15000f, 0.68220f, 0.65973f, -0.15000f, 0.69137f, 0.66938f, 0.21242f, 0.70280f, 0.68138f, 0.34856f,
  0.71744f, 0.69676f, 0.42606f, 0.73661f, 0.71694f, 0.49125f, 0.76260f, 0.74460f, 0.56031f, 0.80022f, 0.78594f, 0.65382f,
  0.82496f, 0.82496f, 0.82495f,
};
__DEVICE__ float3 off_code_to_in(float3 c, dctl_float3x3 p3_to_in, int tf) {
  const float fr = _clampf(c.x, 0.0f, 1.0f)*16.0f, fg = _clampf(c.y, 0.0f, 1.0f)*16.0f, fb = _clampf(c.z, 0.0f, 1.0f)*16.0f;
  const int r0 = (int)_fminf(fr, 15.0f), g0 = (int)_fminf(fg, 15.0f), b0 = (int)_fminf(fb, 15.0f);
  const float wr = fr - (float)r0, wg = fg - (float)g0, wb = fb - (float)b0;
  float3 acc = make_float3(0.0f, 0.0f, 0.0f);
  for (int k = 0; k < 8; ++k) {
    const int dr = k >> 2, dg = (k >> 1) & 1, db = k & 1;
    const float w = (dr ? wr : 1.0f - wr)*(dg ? wg : 1.0f - wg)*(db ? wb : 1.0f - wb);
    const int i = (((r0 + dr)*17 + (g0 + dg))*17 + (b0 + db))*3;
    acc = acc + make_float3(OFF_INV17[i], OFF_INV17[i + 1], OFF_INV17[i + 2])*w;
  }
  
  float3 l = make_float3(linearize(make_float3(acc.x, acc.x, acc.x), 1).x, linearize(make_float3(acc.y, acc.y, acc.y), 1).x,
                         linearize(make_float3(acc.z, acc.z, acc.z), 1).x);
  l = vdot(mult_f33_f33_off(p3_to_in, mult_f33_f33_off(matrix_xyz_to_p3d65, matrix_davinciwg_to_xyz)), l);
  return make_float3(off_enc(l.x, tf), off_enc(l.y, tf), off_enc(l.z, tf));
}
__DEVICE__ float3 off_finish(float3 out, float3 now, float3 before, dctl_float3x3 p3_to_in, int tf) {
  if (now.x == before.x && now.y == before.y && now.z == before.z) return out;
  
  
  
  const float3 inow = off_code_to_in(now, p3_to_in, tf);
  const float dm = _fmaxf(_fabs(now.x - before.x), _fmaxf(_fabs(now.y - before.y), _fabs(now.z - before.z)));
  const float w = _clampf(dm/0.05f, 0.0f, 1.0f);
  const float3 delta = out + inow - off_code_to_in(before, p3_to_in, tf);
  return delta + (inow - delta)*w;
}
__DEVICE__ float off_enc(float x, int tf) {
  if (tf == 1) return di_encode(x);
  if (tf == 2) return x < 0.0f ? x*16.184376489665897f + 0.075f : 0.09232902596577353f*_logf(x + 0.0057048244042473785f) + 0.5520126568606655f;
  if (tf == 3) return x <= 0.0078125f ? x*10.5402377416545f + 0.0729055341958355f : (_log2f(x) + 9.72f)/17.52f;
  if (tf == 4) return x < 0.010591f ? x*5.367655f + 0.092809f : 0.247190f*_log10f(5.555556f*x + 0.052272f) + 0.385537f;
  if (tf == 5) return (_log2f(_fmaxf(2231.8263090676883f*x + 64.0f, 1.0e-6f)) - 6.0f)*0.9071358748778103f/14.0f + 0.09286412512218964f;
  if (tf == 6) { const float l = x + 0.01f; return l < 0.0f ? l*15.1927f : 0.224282f*_log10f(l*155.975327f + 1.0f); }
  if (tf == 7) return x < 0.01f ? x*5.6f + 0.125f : 0.241514f*_log10f(x + 0.00873f) + 0.598206f;
  if (tf == 8) return x >= 0.01125f ? (420.0f + _log10f((x + 0.01f)/0.19f)*261.5f)/1023.0f : (x*(171.2102946929f - 95.0f)/0.01125f + 95.0f)/1023.0f;
  if (tf == 9) return x >= 0.000889f ? 0.245281f*_log10f(5.555556f*x + 0.064829f) + 0.384316f : x*8.799461f + 0.092864f;
  return x;
}

__DEVICE__ float off_lum(float3 c) { return 0.274118483067f*c.x + 0.873631775379f*c.y - 0.147750422359f*c.z; }
__DEVICE__ float off_norm(float3 c) { return _fmaxf(off_lum(c), 0.0f); }

__DEVICE__ float3 off_sat(float3 rgb, float k) {
  const float Y = off_lum(rgb);
  if (Y <= 0.0f) return rgb;
  if (k > 1.0f) {
    const float mn = _fminf(rgb.x, _fminf(rgb.y, rgb.z));
    if (mn < 0.0f) k = 1.0f; else if (mn < Y) k = _fminf(k, Y/(Y - mn));
  }
  k = _fmaxf(k, 0.0f);
  return make_float3(Y + (rgb.x - Y)*k, Y + (rgb.y - Y)*k, Y + (rgb.z - Y)*k);
}

__DEVICE__ float off_achroma(float3 rgb) {
  const float n = hypotf3(clampminf3(rgb, 0.0f))/SQRT3;
  if (n <= 1.0e-7f) return 0.0f;
  const float3 r = make_float3(rgb.x/n, rgb.y/n, rgb.z/n);
  const float cy = r.x - r.z, gm = r.y - (r.x + r.z)*0.5f;
  return clampf(_sqrtf(cy*cy + gm*gm)/SQRT3, 0.0f, 1.0f);
}

__DEVICE__ float off_redness(float3 rgb) {
  const float cy = rgb.x - rgb.z, gm = rgb.y - (rgb.x + rgb.z)*0.5f;
  const float hue = _fmod(_atan2f(cy, gm) + PI + 1.10714931f, 2.0f*PI);
  return clampf(gauss_window(hue_offset(hue, 0.1f), 0.9f) + 0.8f*gauss_window(hue_offset(hue, 4.3f), 0.9f)
                + 0.4f*gauss_window(hue_offset(hue, 2.3f), 0.9f), 0.0f, 1.0f);
}


__DEVICE__ float off_shadows(float n, float amt) {
  const float st = _log2f(_fmaxf(n, 1.0e-9f)/0.18f);
  const float w = 1.0f - smootherstep(-3.5f, 0.0f, st);
  return n*_exp2f(1.0f*amt*w);
}


__DEVICE__ float off_liftroll(float n, float bl, float blpv, float wr, float wrpv) {
  float st = _log2f(_fmaxf(n, 1.0e-9f)/0.18f);
  if (wr > 0.0f) {
    const float p = 1.0f + wrpv;                      
    if (st > p) { const float x = st - p; const float k = 0.4f*_clampf(wr, 0.0f, 1.0f); st = p + x/(1.0f + k*x); }
  }
  float out = 0.18f*_exp2f(st);
  if (bl > 0.0f) {
    
    
    const float floorv = 0.18f*_exp2f(-3.8f + 2.5f*_clampf(blpv, 0.0f, 1.0f));
    out = out + 0.95f*floorv*_clampf(bl, 0.0f, 1.0f)*floorv/(floorv + out);
  }
  return out;
}

__DEVICE__ float3 dctl_transform(__PARAMSREF__ DctlParams& P_, int p_Width, int p_Height, int p_X, int p_Y, __TEXTURE__ p_TexR, __TEXTURE__ p_TexG, __TEXTURE__ p_TexB) {int in_gamut = NODEONE_PV_in_gamut; int in_oetf = NODEONE_PV_in_oetf; int drt_mode = NODEONE_PV_drt_mode; float tn_Lp = NODEONE_PV_tn_Lp; float tn_gb = NODEONE_PV_tn_gb; float pt_hdr = NODEONE_PV_pt_hdr; int out_clamp = NODEONE_PV_out_clamp; int crv_enable = NODEONE_PV_crv_enable; float crv_size = NODEONE_PV_crv_size; int fc_overlay = NODEONE_PV_fc_overlay; int skin_check = NODEONE_PV_skin_check; int legend = NODEONE_PV_legend; int look_preset = NODEONE_PV_look_preset; int look_bypass = NODEONE_PV_look_bypass; int print_tone_sel = NODEONE_PV_print_tone_sel; int tone_bypass = NODEONE_PV_tone_bypass; int wb_preset = NODEONE_PV_wb_preset; float wb_kelvin = NODEONE_PV_wb_kelvin; float wb_temp = NODEONE_PV_wb_temp; float wb_tint = NODEONE_PV_wb_tint; int wb_bypass = NODEONE_PV_wb_bypass; int cw_bypass = NODEONE_PV_cw_bypass; int _cwp = NODEONE_PV__cwp; float _cwp_rng = NODEONE_PV__cwp_rng; float col_weight = NODEONE_PV_col_weight; float col_dens = NODEONE_PV_col_dens; int col_bypass = NODEONE_PV_col_bypass; float col_chroma = NODEONE_PV_col_chroma; float col_ptw = NODEONE_PV_col_ptw; float col_onset = NODEONE_PV_col_onset; int trim_con_bypass = NODEONE_PV_trim_con_bypass; int trim_hl_bypass = NODEONE_PV_trim_hl_bypass; int trim_mid_bypass = NODEONE_PV_trim_mid_bypass; float trim_con = NODEONE_PV_trim_con; float trim_piv = NODEONE_PV_trim_piv; float trim_ovl = NODEONE_PV_trim_ovl; float trim_blift = NODEONE_PV_trim_blift; float trim_wroll = NODEONE_PV_trim_wroll; float trim_blift_pv = NODEONE_PV_trim_blift_pv; float trim_wroll_pv = NODEONE_PV_trim_wroll_pv; float trim_sh = NODEONE_PV_trim_sh; float trim_hp = NODEONE_PV_trim_hp; float trim_hd = NODEONE_PV_trim_hd; float trim_br = NODEONE_PV_trim_br; float trim_hs = NODEONE_PV_trim_hs; float trim_mp = NODEONE_PV_trim_mp; float trim_mp_pv = NODEONE_PV_trim_mp_pv; float skin_int = NODEONE_PV_skin_int; float trim_skin = NODEONE_PV_trim_skin; float skn_sat = NODEONE_PV_skn_sat; float skn_lum = NODEONE_PV_skn_lum; float skn_con = NODEONE_PV_skn_con; float skn_r = NODEONE_PV_skn_r; float skn_g = NODEONE_PV_skn_g; float skn_b = NODEONE_PV_skn_b; float skn_rbal = NODEONE_PV_skn_rbal; float skn_even = NODEONE_PV_skn_even; float skn_shine = NODEONE_PV_skn_shine; float skn_tmatch = NODEONE_PV_skn_tmatch; float skn_ktemp = NODEONE_PV_skn_ktemp; float skn_ktint = NODEONE_PV_skn_ktint; float skn_sel = NODEONE_PV_skn_sel; float skn_soft = NODEONE_PV_skn_soft; float skn_edge = NODEONE_PV_skn_edge; float skn_hue = NODEONE_PV_skn_hue; float skn_wide = NODEONE_PV_skn_wide; float skn_bal = NODEONE_PV_skn_bal; float skn_tilt = NODEONE_PV_skn_tilt; float skn_rec = NODEONE_PV_skn_rec; float skn_clo = NODEONE_PV_skn_clo; float skn_chi = NODEONE_PV_skn_chi; float skn_llo = NODEONE_PV_skn_llo; float skn_lhi = NODEONE_PV_skn_lhi; float skn_mop = NODEONE_PV_skn_mop; float skn_zsoft = NODEONE_PV_skn_zsoft; int skin_bypass = NODEONE_PV_skin_bypass; float skin_piv = NODEONE_PV_skin_piv; int skin_zones = NODEONE_PV_skin_zones; int skin_col_bypass = NODEONE_PV_skin_col_bypass; int skin_light_bypass = NODEONE_PV_skin_light_bypass; float skin_hi = NODEONE_PV_skin_hi; float skin_mid = NODEONE_PV_skin_mid; float skin_sh = NODEONE_PV_skin_sh; int tone_curve_bypass = NODEONE_PV_tone_curve_bypass; int tonescale_preset = NODEONE_PV_tonescale_preset; float ts_intensity = NODEONE_PV_ts_intensity; int credits = NODEONE_PV_credits; int trial_mark = NODEONE_PV_trial_mark; int display_encoding_preset = NODEONE_PV_display_encoding_preset; float look_intensity = NODEONE_PV_look_intensity; float tone_intensity = NODEONE_PV_tone_intensity; (void)0;
  
  
  
  
  
  float3 rgb = make_float3(_tex2D(p_TexR, p_X, p_Y),
                           _tex2D(p_TexG, p_X, p_Y),
                           _tex2D(p_TexB, p_X, p_Y));

  
  const int drt_off = drt_mode == 1;
  const float drt_Lp = drt_off ? 100.0f : tn_Lp;
  const int drt_clamp = drt_off ? 1 : out_clamp;

  












  const float3 lk_in = rgb;
  const float lk_t = look_bypass ? 0.0f : _clampf(look_intensity, 0.0f, 1.0f);
  
  
  
  
  
  
  
  
  
  const int off_look = lk_t > 0.0f && look_preset != 0;
  const int off_dtool = (!cw_bypass && _cwp >= 1 && _cwp <= 3) ||
                       (!tone_bypass && print_tone_sel > 1 && tone_intensity > 0.0f) ||
                       (!tone_curve_bypass && tonescale_preset != 0) ||
                       (!col_bypass && (col_chroma != 1.0f || col_ptw != 1.0f)) ||
                       (!trim_hl_bypass && (trim_hp != 0.0f || trim_hd != 0.0f || trim_hs != 0.0f || trim_br != 0.0f || trim_sh != 0.0f)) ||
                       (!trim_con_bypass && (trim_blift > 0.0f || trim_wroll > 0.0f)) ||
                       (!(skin_col_bypass || skin_bypass) && (trim_skin*skin_int) > 0.0f);
#ifdef NODEONE_OFF_STAGE
  
  
  const int off_full = drt_off;
  const int off_nT = NODEONE_OFF_NT;
#else
  
  
  const int off_full = 0;
  (void)off_dtool; (void)off_look;
  const int off_nT = (off_full && off_look && lk_t < 1.0f) ? 2 : 1;
#endif
  const int lk_passes = off_full ? off_nT + 2 : ((lk_t > 0.0f && lk_t < 1.0f) ? 2 : 1);
  float3 lk_full = make_float3(0.0f, 0.0f, 0.0f), lk_full_crv = make_float3(0.0f, 0.0f, 0.0f);
  float3 off_T = make_float3(0.0f, 0.0f, 0.0f), off_Tcrv = make_float3(0.0f, 0.0f, 0.0f);
  float3 off_s = make_float3(0.0f, 0.0f, 0.0f), off_x1 = make_float3(0.0f, 0.0f, 0.0f);
  float3 off_out = make_float3(0.0f, 0.0f, 0.0f), off_before = make_float3(0.0f, 0.0f, 0.0f);
  dctl_float3x3 off_p3_to_in = identity();
  float3 off_fcs = make_float3(0.0f, 0.0f, 0.0f);   
  
  
  const float skn_I = skin_bypass ? 0.0f : _clampf(skin_int, 0.0f, 1.0f);
  const int skn_col = !skin_col_bypass && skn_I > 0.0f &&
                      (skn_sat != 0.0f || skn_lum != 0.0f || skn_con != 0.0f || skn_r != 0.0f || skn_g != 0.0f || skn_b != 0.0f || skn_rbal > 0.0f);
  const int skn_lig = !skin_light_bypass && skn_I > 0.0f && (skin_hi != 0.0f || skin_mid != 0.0f || skin_sh != 0.0f);
  
  const int skn_line = !skin_col_bypass && skn_I > 0.0f && trim_skin > 0.0f;
  
  const float skn_ev = skn_I * _clampf(skn_even, 0.0f, 1.0f);
  const float skn_sh = skn_I * _clampf(skn_shine, 0.0f, 1.0f);
  const float skn_tm = skn_I * _clampf(skn_tmatch, 0.0f, 1.0f);
#if defined(NODEONE_SKB)
  const int skn_ret = skn_ev > 0.0f || skn_sh > 0.0f || skn_tm > 0.0f;
#else
  const int skn_ret = 0;   
#endif
  float3 skn_rdn = make_float3(0.0f, 0.0f, 0.0f);   
  float skn_rdl = 0.0f;                              
  const int skn_need = skn_col || skn_line || skn_lig || skn_ret || skin_zones == 1 || skin_check == 1;
  float skn_m = 0.0f, skn_zx = 0.0f, skn_wl = 0.0f;
  int skn_have = 0;
  dctl_float3x3 skn_tdw = identity();
#if defined(DEVICE_IS_CPU)
  
  if (p_X < 0 && !skn_need) return make_float3(1.0f, 1.0f, 1.0f);
#endif
#ifdef NODEONE_OFF_STAGE
  if (NODEONE_OFF_STAGE > 0) {      
    off_T = nodeone_off_get(p_TexR, p_X, p_Y, 0);
    off_Tcrv = nodeone_off_get(p_TexR, p_X, p_Y, 1);
    off_x1 = nodeone_off_get(p_TexR, p_X, p_Y, 2);
  }
#endif
#ifdef __METAL_VERSION__
  
  
  
  
  #pragma unroll
#endif
#ifdef NODEONE_OFF_STAGE
  
  
  for (int lk_pass = NODEONE_OFF_STAGE; lk_pass < NODEONE_OFF_STAGE + 1; ++lk_pass) {
#else
  for (int lk_pass = 0; lk_pass < lk_passes; ++lk_pass) {
#endif
  rgb = lk_in;
  
  const int off_ref = off_full && lk_pass >= off_nT;
  const float o_chroma = off_ref ? 1.0f : col_chroma, o_ptw = off_ref ? 1.0f : col_ptw;
  const float o_blift = off_ref ? 0.0f : trim_blift, o_wroll = off_ref ? 0.0f : trim_wroll, o_sh = off_ref ? 0.0f : trim_sh;
  const float o_hp = off_ref ? 0.0f : trim_hp, o_hd = off_ref ? 0.0f : trim_hd, o_hs = off_ref ? 0.0f : trim_hs, o_br = off_ref ? 0.0f : trim_br;

  



  
  int tn_hcon_enable, tn_lcon_enable, ptl_enable, ptm_enable, brl_enable, hs_rgb_enable, hs_cmy_enable, hc_enable, cwp;
  int display_gamut = 0, eotf = 2; 
  int tone_id = 0;
  float look_exp = 1.0f;
  float tn_Lg, tn_con, tn_sh, tn_toe, tn_off, tn_hcon, tn_hcon_pv, tn_hcon_st, tn_lcon, tn_lcon_w, tn_lcon_pc, cwp_rng, rs_sa, rs_rw, rs_bw, pt_r, pt_g, pt_b, pt_rng_low, pt_rng_high, ptm_low, ptm_low_st, ptm_high, ptm_high_st, brl_r, brl_g, brl_b, brl_c, brl_m, brl_y, brl_rng, hs_r, hs_g, hs_b, hs_rgb_rng, hs_c, hs_m, hs_y, hc_r;

  #ifdef INIT_PARAMS  

  tn_Lg=_tn_Lg, tn_con=_tn_con, tn_sh=_tn_sh, tn_toe=_tn_toe, tn_off=_tn_off, tn_hcon_enable=_tn_hcon_enable, tn_hcon=_tn_hcon, tn_hcon_pv=_tn_hcon_pv, tn_hcon_st=_tn_hcon_st, tn_lcon_enable=_tn_lcon_enable, tn_lcon=_tn_lcon, tn_lcon_w=_tn_lcon_w, tn_lcon_pc=_tn_lcon_pc, cwp=_cwp, cwp_rng=_cwp_rng, rs_sa=_rs_sa, rs_rw=_rs_rw, rs_bw=_rs_bw, pt_r=_pt_r, pt_g=_pt_g, pt_b=_pt_b, pt_rng_low=_pt_rng_low, pt_rng_high=_pt_rng_high, ptl_enable=_ptl_enable, ptm_enable=_ptm_enable, ptm_low=_ptm_low, ptm_low_st=_ptm_low_st, ptm_high=_ptm_high, ptm_high_st=_ptm_high_st, brl_enable=_brl_enable, brl_r=_brl_r, brl_g=_brl_g, brl_b=_brl_b, brl_c=_brl_c, brl_m=_brl_m, brl_y=_brl_y, brl_rng=_brl_rng, hs_rgb_enable=_hs_rgb_enable, hs_r=_hs_r, hs_g=_hs_g, hs_b=_hs_b, hs_rgb_rng=_hs_rgb_rng, hs_cmy_enable=_hs_cmy_enable, hs_c=_hs_c, hs_m=_hs_m, hs_y=_hs_y, hc_enable=_hc_enable, hc_r=_hc_r, display_gamut=_display_gamut, eotf=_eotf;

  #else 

  
  
  
  
  
  
  int lk_sel = look_preset;
  
  
  
  const int ts_sel = (tone_curve_bypass || off_ref) ? 0 : tonescale_preset;
  if (lk_sel == 2)      lk_sel = 3;
  else if (lk_sel == 3) lk_sel = 2;

  
  if (lk_sel<1 || lk_sel>7) { 
    tn_Lg = 11.1f, tn_con = 1.4f, tn_sh = 0.5f, tn_toe = 0.003f, tn_off = 0.005f, tn_hcon_enable = 0, tn_hcon = 0.0f, tn_hcon_pv = 1.0f, tn_hcon_st = 4.0f, tn_lcon_enable = 1, tn_lcon = 1.0f, tn_lcon_w = 0.5f, tn_lcon_pc = 1.0f, cwp = 0, cwp_rng = 0.5f, rs_sa = 0.35f, rs_rw = 0.25f, rs_bw = 0.55f, pt_r = 0.5f, pt_g = 2.0f, pt_b = 2.0f, pt_rng_low = 0.2f, pt_rng_high = 0.8f, ptl_enable = 1, ptm_enable = 1, ptm_low = 0.2f, ptm_low_st = 0.5f, ptm_high = -0.8f, ptm_high_st = 0.3f, brl_enable = 1, brl_r = -0.5f, brl_g = -0.4f, brl_b = -0.2f, brl_c = 0.0f, brl_m = 0.0f, brl_y = 0.0f, brl_rng = 0.66f, hs_rgb_enable = 1, hs_r = 0.35f, hs_g = 0.25f, hs_b = 0.5f, hs_rgb_rng = 0.6f, hs_cmy_enable = 1, hs_c = 0.2f, hs_m = 0.2f, hs_y = 0.2f, hc_enable = 1, hc_r = 0.6f;
  }
  else if (lk_sel==1) { 
    tn_Lg = 8.3038f, tn_con = 1.2833f, tn_sh = 0.9522f, tn_toe = 0.0013f, tn_off = 0.0035f, tn_hcon_enable = 1, tn_hcon = 0.8919f, tn_hcon_pv = 3.1708f, tn_hcon_st = 1.6839f, tn_lcon_enable = 1, tn_lcon = 2.6764f, tn_lcon_w = 1.9976f, tn_lcon_pc = 1.0f, cwp = 0, cwp_rng = 0.5f, rs_sa = 0.2486f, rs_rw = 0.0037f, rs_bw = 0.414f, pt_r = 0.4319f, pt_g = 0.5366f, pt_b = 1.5762f, pt_rng_low = 0.1694f, pt_rng_high = 0.2501f, ptl_enable = 1, ptm_enable = 1, ptm_low = 0.0855f, ptm_low_st = 0.6777f, ptm_high = -0.154f, ptm_high_st = 0.2319f, brl_enable = 1, brl_r = -0.6989f, brl_g = -0.7993f, brl_b = -0.6458f, brl_c = -0.1948f, brl_m = -0.5f, brl_y = 0.0928f, brl_rng = 0.9507f, hs_rgb_enable = 1, hs_r = 0.0012f, hs_g = 1.0f, hs_b = 0.6603f, hs_rgb_rng = 0.4191f, hs_cmy_enable = 1, hs_c = 1.0f, hs_m = 0.0935f, hs_y = 0.99f, hc_enable = 1, hc_r = 1.0f, tone_id = 1, look_exp = 1.19317f;
  }
  else if (lk_sel==2) { 
    tn_Lg = 5.2217f, tn_con = 1.5996f, tn_sh = 0.9999f, tn_toe = 0.0003f, tn_off = 0.0079f, tn_hcon_enable = 1, tn_hcon = 0.8916f, tn_hcon_pv = 3.5042f, tn_hcon_st = 1.6391f, tn_lcon_enable = 1, tn_lcon = 2.5553f, tn_lcon_w = 2.0f, tn_lcon_pc = 0.9843f, cwp = 0, cwp_rng = 0.5f, rs_sa = 0.3234f, rs_rw = 0.0025f, rs_bw = 0.3174f, pt_r = 0.3304f, pt_g = 0.0981f, pt_b = 2.0144f, pt_rng_low = 0.1672f, pt_rng_high = 0.25f, ptl_enable = 1, ptm_enable = 1, ptm_low = 0.2765f, ptm_low_st = 0.5582f, ptm_high = -0.195f, ptm_high_st = 0.2268f, brl_enable = 1, brl_r = -0.7532f, brl_g = -0.9362f, brl_b = -0.6598f, brl_c = -0.1415f, brl_m = -0.5f, brl_y = 0.1549f, brl_rng = 1.0f, hs_rgb_enable = 1, hs_r = 0.0004f, hs_g = 1.0f, hs_b = 0.5629f, hs_rgb_rng = 1.0f, hs_cmy_enable = 1, hs_c = 1.0f, hs_m = 0.0143f, hs_y = 0.9984f, hc_enable = 1, hc_r = 1.0f, tone_id = 2, look_exp = 1.47471f;
  }
  else if (lk_sel==3) { 
    tn_Lg = 12.8027f, tn_con = 1.0714f, tn_sh = 0.9639f, tn_toe = 0.0252f, tn_off = 0.0091f, tn_hcon_enable = 1, tn_hcon = 0.919f, tn_hcon_pv = 2.6993f, tn_hcon_st = 1.7069f, tn_lcon_enable = 1, tn_lcon = 2.8034f, tn_lcon_w = 1.6479f, tn_lcon_pc = 1.0f, cwp = 0, cwp_rng = 0.5f, rs_sa = 0.2681f, rs_rw = 0.0001f, rs_bw = 0.8f, pt_r = 0.2429f, pt_g = 3.7646f, pt_b = 0.0005f, pt_rng_low = 0.1724f, pt_rng_high = 0.3997f, ptl_enable = 1, ptm_enable = 1, ptm_low = 0.5889f, ptm_low_st = 0.1995f, ptm_high = -0.0001f, ptm_high_st = 0.2889f, brl_enable = 1, brl_r = -0.7098f, brl_g = -0.6936f, brl_b = -0.8106f, brl_c = -0.0644f, brl_m = -0.5f, brl_y = -0.0827f, brl_rng = 1.0f, hs_rgb_enable = 1, hs_r = 0.0622f, hs_g = 1.0f, hs_b = 0.4495f, hs_rgb_rng = 0.9893f, hs_cmy_enable = 1, hs_c = 1.0f, hs_m = 0.2457f, hs_y = 1.0f, hc_enable = 1, hc_r = 1.0f, tone_id = 3, look_exp = 0.94893f;
  }
  else if (lk_sel==4) { 
    tn_Lg = 25.7752f, tn_con = 1.2723f, tn_sh = 0.7539f, tn_toe = 0.0f, tn_off = 0.0126f, tn_hcon_enable = 1, tn_hcon = 0.9987f, tn_hcon_pv = 1.8117f, tn_hcon_st = 1.4587f, tn_lcon_enable = 1, tn_lcon = 2.819f, tn_lcon_w = 1.0697f, tn_lcon_pc = 1.0f, cwp = 0, cwp_rng = 0.5f, rs_sa = 0.1453f, rs_rw = 0.0013f, rs_bw = 0.3907f, pt_r = 0.0533f, pt_g = 0.1374f, pt_b = 1.7251f, pt_rng_low = 0.1591f, pt_rng_high = 0.25f, ptl_enable = 1, ptm_enable = 1, ptm_low = 0.1916f, ptm_low_st = 0.5528f, ptm_high = 0.0f, ptm_high_st = 0.2364f, brl_enable = 1, brl_r = -0.5927f, brl_g = -0.612f, brl_b = -0.3952f, brl_c = -0.249f, brl_m = -0.4958f, brl_y = -0.0275f, brl_rng = 0.9291f, hs_rgb_enable = 1, hs_r = 0.0f, hs_g = 1.0f, hs_b = 0.6186f, hs_rgb_rng = 0.747f, hs_cmy_enable = 1, hs_c = 1.0f, hs_m = 0.2956f, hs_y = 0.9997f, hc_enable = 1, hc_r = 1.0f, tone_id = 4, look_exp = 0.62644f;
  }
  else if (lk_sel==5) { 
    tn_Lg = 27.0219f, tn_con = 1.4951f, tn_sh = 0.9194f, tn_toe = 0.0f, tn_off = 0.0013f, tn_hcon_enable = 1, tn_hcon = 0.852f, tn_hcon_pv = 1.5089f, tn_hcon_st = 0.8925f, tn_lcon_enable = 1, tn_lcon = 2.977f, tn_lcon_w = 1.9946f, tn_lcon_pc = 1.0f, cwp = 0, cwp_rng = 0.5f, rs_sa = 0.125f, rs_rw = 0.0f, rs_bw = 0.5458f, pt_r = 0.0095f, pt_g = 0.0097f, pt_b = 2.0243f, pt_rng_low = 0.2384f, pt_rng_high = 0.2702f, ptl_enable = 1, ptm_enable = 1, ptm_low = 0.3887f, ptm_low_st = 0.9385f, ptm_high = -0.0598f, ptm_high_st = 0.2382f, brl_enable = 1, brl_r = -0.7634f, brl_g = -0.7468f, brl_b = -0.3492f, brl_c = -0.2396f, brl_m = -0.4972f, brl_y = -0.1009f, brl_rng = 0.9867f, hs_rgb_enable = 1, hs_r = 0.0143f, hs_g = 1.0f, hs_b = 0.7485f, hs_rgb_rng = 1.0f, hs_cmy_enable = 1, hs_c = 1.0f, hs_m = 0.8949f, hs_y = 1.0f, hc_enable = 1, hc_r = 1.0f, tone_id = 5, look_exp = 0.64703f;
  }
  else if (lk_sel==6) { 
    tn_Lg = 25.7094f, tn_con = 1.7074f, tn_sh = 0.682f, tn_toe = 0.0f, tn_off = 0.0054f, tn_hcon_enable = 1, tn_hcon = 0.176f, tn_hcon_pv = 2.451f, tn_hcon_st = 3.8061f, tn_lcon_enable = 1, tn_lcon = 1.9403f, tn_lcon_w = 1.0454f, tn_lcon_pc = 0.999f, cwp = 0, cwp_rng = 0.5f, rs_sa = 0.248f, rs_rw = 0.0055f, rs_bw = 0.3635f, pt_r = 0.1008f, pt_g = 0.1629f, pt_b = 0.4179f, pt_rng_low = 0.176f, pt_rng_high = 0.25f, ptl_enable = 1, ptm_enable = 1, ptm_low = 0.1172f, ptm_low_st = 0.4472f, ptm_high = -0.3404f, ptm_high_st = 0.2744f, brl_enable = 1, brl_r = -0.648f, brl_g = -0.8557f, brl_b = -0.5961f, brl_c = 0.0262f, brl_m = -0.4999f, brl_y = 0.4995f, brl_rng = 0.8901f, hs_rgb_enable = 1, hs_r = 0.0f, hs_g = 0.9056f, hs_b = 0.7554f, hs_rgb_rng = 0.2501f, hs_cmy_enable = 1, hs_c = 0.7671f, hs_m = 0.5511f, hs_y = 0.8805f, hc_enable = 1, hc_r = 1.0f, tone_id = 6, look_exp = 0.61052f;
  }
  else if (lk_sel==7) { 
    tn_Lg = 25.6262f, tn_con = 1.5078f, tn_sh = 0.7698f, tn_toe = 0.0f, tn_off = 0.0126f, tn_hcon_enable = 1, tn_hcon = 0.9994f, tn_hcon_pv = 2.0683f, tn_hcon_st = 1.2319f, tn_lcon_enable = 1, tn_lcon = 2.565f, tn_lcon_w = 1.2503f, tn_lcon_pc = 1.0f, cwp = 0, cwp_rng = 0.5f, rs_sa = 0.1679f, rs_rw = 0.0005f, rs_bw = 0.4037f, pt_r = 0.0675f, pt_g = 0.1077f, pt_b = 2.427f, pt_rng_low = 0.2204f, pt_rng_high = 0.3794f, ptl_enable = 1, ptm_enable = 1, ptm_low = 0.1325f, ptm_low_st = 0.6234f, ptm_high = -0.0262f, ptm_high_st = 0.2234f, brl_enable = 1, brl_r = -0.5478f, brl_g = -0.5678f, brl_b = -0.4139f, brl_c = -0.1189f, brl_m = -0.2142f, brl_y = 0.0035f, brl_rng = 0.9518f, hs_rgb_enable = 1, hs_r = 0.0763f, hs_g = 1.0f, hs_b = 0.4187f, hs_rgb_rng = 1.0f, hs_cmy_enable = 1, hs_c = 1.0f, hs_m = 0.0022f, hs_y = 0.9972f, hc_enable = 1, hc_r = 1.0f, tone_id = 7, look_exp = 0.6463f;
  }

  
  
  
  
  
  
  
  






  float tsk_Lg = tn_Lg, tsk_con = tn_con, tsk_sh = tn_sh, tsk_toe = tn_toe, tsk_off = tn_off;
  float tsk_hcon = tn_hcon_enable ? tn_hcon : 0.0f, tsk_hcon_pv = tn_hcon_pv, tsk_hcon_st = tn_hcon_st;
  float tsk_lcon = tn_lcon_enable ? tn_lcon : 0.0f, tsk_lcon_w = tn_lcon_w, tsk_lcon_pc = tn_lcon_pc;

  
  if (ts_sel==0) { 
  }
  if (ts_sel==1) { 
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    tn_con = tn_con*1.15f;
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
  }
  else if (ts_sel==2) { 
    tn_Lg = 11.1f, tn_con = 1.4f, tn_sh = 0.5f, tn_toe = 0.003f, tn_off = 0.005f, tn_hcon_enable = 0, tn_hcon = 0.0f, tn_hcon_pv = 1.0f, tn_hcon_st = 4.0f, tn_lcon_enable = 0, tn_lcon = 0.0f, tn_lcon_w = 0.5f, tn_lcon_pc = 1.0f;
  }
  else if (ts_sel==3) { 
    tn_Lg = 10.0f, tn_con = 1.0f, tn_sh = 0.245f, tn_toe = 0.02f, tn_off = 0.0f, tn_hcon_enable = 1, tn_hcon = 0.55f, tn_hcon_pv = 0.0f, tn_hcon_st = 2.0f, tn_lcon_enable = 1, tn_lcon = 1.13f, tn_lcon_w = 1.0f, tn_lcon_pc = 1.0f;
  }
  else if (ts_sel==4) { 
    tn_Lg = 10.0f, tn_con = 1.15f, tn_sh = 0.5f, tn_toe = 0.04f, tn_off = 0.0f, tn_hcon_enable = 0, tn_hcon = 1.0f, tn_hcon_pv = 1.0f, tn_hcon_st = 1.0f, tn_lcon_enable = 0, tn_lcon = 1.0f, tn_lcon_w = 0.6f, tn_lcon_pc = 1.0f;
  }
  else if (ts_sel==5) { 
    tn_Lg = 6.0f, tn_con = 1.5f, tn_sh = 0.5f, tn_toe = 0.003f, tn_off = 0.01f, tn_hcon_enable = 1, tn_hcon = 0.25f, tn_hcon_pv = 0.0f, tn_hcon_st = 4.0f, tn_lcon_enable = 1, tn_lcon = 1.0f, tn_lcon_w = 1.0f, tn_lcon_pc = 1.0f;
  }
  else if (ts_sel==6) { 
    tn_Lg = 11.1f, tn_con = 1.05f, tn_sh = 0.5f, tn_toe = 0.1f, tn_off = 0.015f, tn_hcon_enable = 0, tn_hcon = 0.0f, tn_hcon_pv = 0.0f, tn_hcon_st = 2.0f, tn_lcon_enable = 1, tn_lcon = 2.0f, tn_lcon_w = 0.2f, tn_lcon_pc = 1.0f;
  }
  else if (ts_sel==7) { 
    tn_Lg = 10.42f, tn_con = 1.2f, tn_sh = 0.5f, tn_toe = 0.02f, tn_off = 0.0f, tn_hcon_enable = 0, tn_hcon = 0.0f, tn_hcon_pv = 1.0f, tn_hcon_st = 1.0f, tn_lcon_enable = 0, tn_lcon = 0.0f, tn_lcon_w = 0.6f, tn_lcon_pc = 1.0f;
  }
  else if (ts_sel==8) { 
    tn_Lg = 11.1f, tn_con = 1.15f, tn_sh = 0.5f, tn_toe = 0.04f, tn_off = 0.006f, tn_hcon_enable = 0, tn_hcon = 0.0f, tn_hcon_pv = 0.0f, tn_hcon_st = 0.5f, tn_lcon_enable = 1, tn_lcon = 0.5f, tn_lcon_w = 2.0f, tn_lcon_pc = 0.5f;
  }
  else if (ts_sel==9) { 
    tn_Lg = 6.0f, tn_con = 1.8f, tn_sh = 0.5f, tn_toe = 0.001f, tn_off = 0.015f, tn_hcon_enable = 0, tn_hcon = 0.0f, tn_hcon_pv = 1.0f, tn_hcon_st = 4.0f, tn_lcon_enable = 1, tn_lcon = 1.0f, tn_lcon_w = 1.0f, tn_lcon_pc = 1.0f;
  }
  
  
  
  
  
  
  
  
  
  

  
  
  
  
  const float look_amt = off_full ? (lk_pass == 0 ? (off_look ? 1.0f : lk_t) : 0.0f)
                       : (lk_passes == 2 ? (lk_pass == 0 ? 1.0f : 0.0f) : lk_t);
  
  
  
  const float tone_amt = tone_bypass ? 0.0f : look_amt*tone_intensity;

  
  
  
  
  if (look_amt < 1.0f) {
    
    
    
    
    if (ts_sel == 0) {
      tn_Lg = 11.1f + (tn_Lg - 11.1f)*look_amt;
      tn_con = 1.4f + (tn_con - 1.4f)*look_amt;
      tn_sh = 0.5f + (tn_sh - 0.5f)*look_amt;
      tn_toe = 0.003f + (tn_toe - 0.003f)*look_amt;
      tn_off = 0.005f + (tn_off - 0.005f)*look_amt;
      tn_hcon = 0.0f + (tn_hcon - 0.0f)*look_amt;
      tn_hcon_pv = 1.0f + (tn_hcon_pv - 1.0f)*look_amt;
      tn_hcon_st = 4.0f + (tn_hcon_st - 4.0f)*look_amt;
      tn_lcon = 1.0f + (tn_lcon - 1.0f)*look_amt;
      tn_lcon_w = 0.5f + (tn_lcon_w - 0.5f)*look_amt;
      tn_lcon_pc = 1.0f + (tn_lcon_pc - 1.0f)*look_amt;
    }
    else if (ts_sel == 1 && look_amt <= 0.0f) {
      
      
      tn_Lg = 11.1009f, tn_con = 1.4f*1.15f, tn_sh = 0.5f, tn_toe = 0.003f, tn_off = 0.005f,
      tn_hcon = 0.0f, tn_hcon_pv = 1.0f, tn_hcon_st = 4.0f, tn_lcon = 1.0f, tn_lcon_w = 0.5f, tn_lcon_pc = 1.0f;
      tn_hcon_enable = 0; tn_lcon_enable = 1;
    }
    cwp_rng = 0.5f + (cwp_rng - 0.5f)*look_amt;
    rs_sa = 0.35f + (rs_sa - 0.35f)*look_amt;
    rs_rw = 0.25f + (rs_rw - 0.25f)*look_amt;
    rs_bw = 0.55f + (rs_bw - 0.55f)*look_amt;
    pt_r = 0.5f + (pt_r - 0.5f)*look_amt;
    pt_g = 2.0f + (pt_g - 2.0f)*look_amt;
    pt_b = 2.0f + (pt_b - 2.0f)*look_amt;
    pt_rng_low = 0.2f + (pt_rng_low - 0.2f)*look_amt;
    pt_rng_high = 0.8f + (pt_rng_high - 0.8f)*look_amt;
    ptm_low = 0.2f + (ptm_low - 0.2f)*look_amt;
    ptm_low_st = 0.5f + (ptm_low_st - 0.5f)*look_amt;
    ptm_high = -0.8f + (ptm_high - -0.8f)*look_amt;
    ptm_high_st = 0.3f + (ptm_high_st - 0.3f)*look_amt;
    brl_r = -0.5f + (brl_r - -0.5f)*look_amt;
    brl_g = -0.4f + (brl_g - -0.4f)*look_amt;
    brl_b = -0.2f + (brl_b - -0.2f)*look_amt;
    brl_c = 0.0f + (brl_c - 0.0f)*look_amt;
    brl_m = 0.0f + (brl_m - 0.0f)*look_amt;
    brl_y = 0.0f + (brl_y - 0.0f)*look_amt;
    brl_rng = 0.66f + (brl_rng - 0.66f)*look_amt;
    hs_r = 0.35f + (hs_r - 0.35f)*look_amt;
    hs_g = 0.25f + (hs_g - 0.25f)*look_amt;
    hs_b = 0.5f + (hs_b - 0.5f)*look_amt;
    hs_rgb_rng = 0.6f + (hs_rgb_rng - 0.6f)*look_amt;
    hs_c = 0.2f + (hs_c - 0.2f)*look_amt;
    hs_m = 0.2f + (hs_m - 0.2f)*look_amt;
    hs_y = 0.2f + (hs_y - 0.2f)*look_amt;
    hc_r = 0.6f + (hc_r - 0.6f)*look_amt;
    look_exp = 1.0f + (look_exp - 1.0f)*look_amt;
    
    
    tsk_Lg = 11.1f + (tsk_Lg - 11.1f)*look_amt;
    tsk_con = 1.4f + (tsk_con - 1.4f)*look_amt;
    tsk_sh = 0.5f + (tsk_sh - 0.5f)*look_amt;
    tsk_toe = 0.003f + (tsk_toe - 0.003f)*look_amt;
    tsk_off = 0.005f + (tsk_off - 0.005f)*look_amt;
    tsk_hcon = 0.0f + (tsk_hcon - 0.0f)*look_amt;
    tsk_hcon_pv = 1.0f + (tsk_hcon_pv - 1.0f)*look_amt;
    tsk_hcon_st = 4.0f + (tsk_hcon_st - 4.0f)*look_amt;
    tsk_lcon = 1.0f + (tsk_lcon - 1.0f)*look_amt;
    tsk_lcon_w = 0.5f + (tsk_lcon_w - 0.5f)*look_amt;
    tsk_lcon_pc = 1.0f + (tsk_lcon_pc - 1.0f)*look_amt;
  }

  
  
  if (print_tone_sel==1) tone_id = 0;
  else if (print_tone_sel>1) {
    
    
    const int TONE_ORDER[7] = {1, 3, 2, 4, 5, 6, 7};
    int ti = print_tone_sel - 2;
    tone_id = TONE_ORDER[ti < 0 ? 0 : (ti > 6 ? 6 : ti)];
  }
  if (tone_bypass || off_ref) tone_id = 0;

  
  
  if (_cwp!=4) cwp_rng = _cwp_rng; 
  if (_cwp==0) cwp = 0; 
  else if (_cwp==1) cwp = 1; 
  else if (_cwp==2) cwp = 2; 
  else if (_cwp==3) cwp = 3; 
  if (off_ref) cwp = 0;

  
  
  
  
  if (cw_bypass) { cwp = 0; cwp_rng = 0.5f; }


  
  if (display_encoding_preset==0) { 
    display_gamut = 0;
    eotf = 2;
  }
  else if (display_encoding_preset==1) { 
    display_gamut = 0;
    eotf = 1;
  }
  else if (display_encoding_preset==2) { 
    display_gamut = 1;
    eotf = 1;
  }
  else if (display_encoding_preset==3) { 
    display_gamut = 2;
    eotf = 4;
  }
  else if (display_encoding_preset==4) { 
    display_gamut = 2;
    eotf = 5;
  }
  else if (display_encoding_preset==5) { 
    display_gamut = 1;
    eotf = 4;
  }
  #endif
  
  if (drt_off) { display_gamut = 0; eotf = 2; }

  dctl_float3x3 in_to_xyz;
  if (in_gamut==0) in_to_xyz = identity();
  else if (in_gamut==1) in_to_xyz = matrix_ap0_to_xyz;
  else if (in_gamut==2) in_to_xyz = matrix_ap1_to_xyz;
  else if (in_gamut==3) in_to_xyz = matrix_p3d65_to_xyz;
  else if (in_gamut==4) in_to_xyz = matrix_rec2020_to_xyz;
  else if (in_gamut==5) in_to_xyz = matrix_rec709_to_xyz;
  else if (in_gamut==6) in_to_xyz = matrix_arriwg3_to_xyz;
  else if (in_gamut==7) in_to_xyz = matrix_arriwg4_to_xyz;
  else if (in_gamut==8) in_to_xyz = matrix_redwg_to_xyz;
  else if (in_gamut==9) in_to_xyz = matrix_sonysgamut3_to_xyz;
  else if (in_gamut==10) in_to_xyz = matrix_sonysgamut3cine_to_xyz;
  else if (in_gamut==11) in_to_xyz = matrix_vgamut_to_xyz;
  else if (in_gamut==12) in_to_xyz = matrix_bmdwg_to_xyz;
  else if (in_gamut==13) in_to_xyz = matrix_egamut_to_xyz;
  else if (in_gamut==14) in_to_xyz = matrix_egamut2_to_xyz;
  else if (in_gamut==15) in_to_xyz = matrix_davinciwg_to_xyz;

  float3 crv_val = make_float3(0.0f, 0.0f, 0.0f);
  float2 pos = make_float2(p_X, p_Y);
  float2 res = make_float2(p_Width, p_Height);

  
  if (crv_enable == 1) {
    
    
    
    
    const float crv_ox = res.x*(1.0f - crv_size)*0.5f;
    float crv_x = oetf_filmlight_tlog(
      clampf((pos.x - crv_ox)/(res.x*crv_size), 0.0f, 1.0f));
    crv_val = make_float3(crv_x, crv_x, crv_x);
    if (trim_con != 0.0f && !trim_con_bypass) {
      const float cvc_f = _fmaxf(0.0f, 1.0f + trim_con);
      const float cvc_p = clampf(trim_piv, 0.001f, 0.999f);
      crv_val.x = con_scene(crv_val.x, cvc_f, cvc_p);
      crv_val.y = con_scene(crv_val.y, cvc_f, cvc_p);
      crv_val.z = con_scene(crv_val.z, cvc_f, cvc_p);
    }
    
    
    
    if (trim_ovl != 0.0f && !trim_con_bypass)
      crv_val = overlay_scene(crv_val, trim_ovl, OVL_CGAIN);
    crv_val *= look_exp; 
  }

  
  rgb = linearize(rgb, in_oetf);
  
  
  
  
  
  
  float fc_Y = 0.0f;
  if (fc_overlay == 1) {
    fc_Y = vdot(in_to_xyz, rgb).y;
    if (fc_Y <= 0.0f) fc_Y = 0.2126f*_fmaxf(rgb.x, 0.0f) + 0.7152f*_fmaxf(rgb.y, 0.0f) + 0.0722f*_fmaxf(rgb.z, 0.0f);
  }
  
  dctl_float3x3 wb_m = identity();

  








  {
    
    
    
    
    
    
    const int wb_k_on = wb_kelvin >= 1800.0f && wb_kelvin <= 20000.0f &&
                        _fabs(wb_kelvin - 6504.0f) > 0.5f;
    const int wb_on = !wb_bypass && (wb_preset > 0 || wb_k_on ||
                                     _fabs(wb_temp) > 1.0e-6f ||
                                     _fabs(wb_tint) > 1.0e-6f);
    if (wb_on) {
      
      const float T_base = wb_preset > 0 ? wb_preset_kelvin(wb_preset)
                                         : (wb_k_on ? wb_kelvin : 6504.0f);
      
      
      
      
      
      
      
      
      
      
      
      
      
      
      const float mired = clampf((1.0e6f/T_base)*_exp2f(-0.9f*wb_temp),
                                 1.0e6f/25000.0f, 1.0e6f/1667.0f);
      const float T_eff = 1.0e6f/mired;
      
      
      
      
      
      
      
      const float duv_max = 0.012f + 0.020f*smootherstep(2200.0f, 5200.0f, T_eff);
      
      
      const float duv = wb_tint*duv_max;

      
      
      
      
      
      const float3 w_src = wb_xy_to_XYZ(wb_white_xy(T_eff, duv));
      const float3 w_dst = wb_xy_to_XYZ(wb_locus_xy(6504.0f));

      
      
      const dctl_float3x3 cat = mat3_mul(mat3_inv(in_to_xyz),
                                    mat3_mul(wb_cat(w_src, w_dst), in_to_xyz));
      rgb = vdot(cat, rgb);
      wb_m = cat;
    }
  }


  
  
  
  
  
  
  float fc_stops = 0.0f;
  if (fc_overlay == 1) {
    fc_stops = _log2f(_fmaxf(fc_Y, 1.0e-9f)/0.18f);
  }

  





  if (trim_con != 0.0f && !trim_con_bypass) {
    const float con_f = _fmaxf(0.0f, 1.0f + trim_con);
    const float con_pv = clampf(trim_piv, 0.001f, 0.999f);
    const float3 con_c = rgb;
    rgb.x = con_scene(rgb.x, con_f, con_pv);
    rgb.y = con_scene(rgb.y, con_f, con_pv);
    rgb.z = con_scene(rgb.z, con_f, con_pv);
    const float con_n = _fmaxf(_fmaxf(_fmaxf(con_c.x, con_c.y), con_c.z), 1.0e-6f);
    if (bk_guard_w(con_n) < 1.0f) rgb = bk_guard(con_c, rgb, con_scene(con_n, con_f, con_pv));
  }

  





  if (trim_ovl != 0.0f && !trim_con_bypass) {
    const float3 ovl_c = rgb;
    rgb = overlay_scene(rgb, trim_ovl, OVL_CGAIN);
    const float ovl_n = _fmaxf(_fmaxf(_fmaxf(ovl_c.x, ovl_c.y), ovl_c.z), 1.0e-6f);
    if (bk_guard_w(ovl_n) < 1.0f)
      rgb = bk_guard(ovl_c, rgb, overlay_scene(make_float3(ovl_n, ovl_n, ovl_n), trim_ovl, OVL_CGAIN).x);
  }

  






  if ((col_weight != 0.0f || col_dens != 0.0f) && !col_bypass)
    rgb = density_pair(rgb, col_weight, col_dens);

  




  if (trim_mp != 0.0f && !trim_mid_bypass)
    rgb = mid_purity(rgb, trim_mp, trim_mp_pv);

  







  
  
  if (drt_off && !(off_full && lk_pass < off_nT)) look_exp = 1.0f;
  rgb *= look_exp;


  










  const float TS_LG[10][8] = {
    {0.0000f, 0.0000f, 0.0000f, 0.0000f, 0.0000f, 0.0000f, 0.0000f, 0.0000f},
    {0.0000f, 8.0468f, 12.9115f, 4.8554f, 26.9608f, 28.2658f, 26.7846f, 26.6567f},
    {0.0000f, 9.5543f, 12.3120f, 7.6504f, 20.0309f, 18.0989f, 18.3826f, 19.2027f},
    {0.0000f, 7.8474f, 10.9680f, 5.6533f, 20.1857f, 18.5869f, 18.8505f, 19.3240f},
    {0.0000f, 8.2423f, 10.8463f, 6.4548f, 18.3555f, 16.9961f, 17.0692f, 17.6663f},
    {0.0000f, 4.0208f, 5.9843f, 2.7268f, 12.3391f, 12.9052f, 12.6585f, 12.3024f},
    {0.0000f, 9.4212f, 12.3629f, 7.4058f, 20.7064f, 18.7135f, 19.1296f, 19.8134f},
    {0.0000f, 8.7657f, 11.3964f, 6.9554f, 18.9224f, 17.3485f, 17.4883f, 18.1811f},
    {0.0000f, 9.2702f, 12.4002f, 7.0642f, 20.7572f, 18.7818f, 19.1415f, 19.8886f},
    {0.0000f, 3.9770f, 6.0143f, 2.6955f, 12.7898f, 13.3356f, 13.1402f, 12.7236f}};
  if (ts_sel >= 1 && ts_sel <= 9 && look_amt > 0.5f && look_preset >= 1 && look_preset <= 7)
    tn_Lg = TS_LG[ts_sel][look_preset];

  






  const float ts_x1 = _powf(2.0f, 6.0f*tn_sh + 4.0f);
  const float ts_y1 = drt_Lp/100.0f;
  const float ts_x0 = 0.18f + tn_off;
  const float ts_y0 = tn_Lg/100.0f*(1.0f + tn_gb*_log2f(ts_y1));
  const float ts_s0 = compress_toe_quadratic(ts_y0, tn_toe, 1);
  const float ts_s10 = ts_x0*(_powf(ts_s0, -1.0f/tn_con) - 1.0f);
  const float ts_m1 = ts_y1/_powf(ts_x1/(ts_x1 + ts_s10), tn_con);
  const float ts_m2 = compress_toe_quadratic(ts_m1, tn_toe, 1);
  const float ts_s = ts_x0*(_powf(ts_s0/ts_m2, -1.0f/tn_con) - 1.0f);
  const float ts_dsc = eotf==4 ? 0.01 : eotf==5 ? 0.1 : 100.0f/drt_Lp;

  
  const float pt_cmp_Lf = pt_hdr*_fminf(1.0f, (drt_Lp - 100.0f)/900.0f);
  
  const float s_Lp100 = ts_x0*(_powf((tn_Lg/100.0f), -1.0f/tn_con) - 1.0f);
  const float ts_s1 = ts_s*pt_cmp_Lf + s_Lp100*(1.0f - pt_cmp_Lf);


  
  rgb = vdot(in_to_xyz, rgb);
  rgb = vdot(matrix_xyz_to_p3d65, rgb);



  
  
  float3 rs_w = make_float3(rs_rw, 1.0f - rs_rw - rs_bw, rs_bw);
  
  
  const float sk_rs_sa = drt_off ? 0.35f : rs_sa;
  const float3 sk_rs_w = drt_off ? make_float3(0.25f, 0.20f, 0.55f) : rs_w;
  float sat_L = rgb.x*rs_w.x + rgb.y*rs_w.y + rgb.z*rs_w.z;
  
  
  if (!drt_off || off_full) rgb = sat_L*rs_sa + rgb*(1.0f - rs_sa);
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  if (skn_need && !skn_have) {
    skn_tdw = mat3_mul(mat3_inv(matrix_davinciwg_to_xyz), mat3_mul(in_to_xyz, wb_m));
    const float skq_sft = _clampf(skn_soft, 0.0f, 1.0f);
    const float skq_edg = _clampf(skn_edge, 0.0f, 1.0f);
    const float skq_hw  = 0.12f + _clampf(skn_wide, 0.0f, 1.0f) * 0.50f;
    const float skq_bal = _clampf(skn_bal, -1.0f, 1.0f);
    const float skq_hwP = skq_hw * _expf( 0.45f * skq_bal);
    const float skq_hwN = skq_hw * _expf(-0.45f * skq_bal);
    const float skq_clo = _clampf(skn_clo, 0.0f, 1.0f), skq_chi = _clampf(skn_chi, 0.0f, 1.0f);
    const float skq_llo = _clampf(skn_llo, 0.0f, 1.0f), skq_lhi = _clampf(skn_lhi, 0.0f, 1.0f);
    const float skq_cLo = 0.030f + skq_clo * 0.280f, skq_cwLo = 0.010f + skq_clo * 0.050f;
    const float skq_cHi = 0.120f + skq_chi * 0.500f, skq_cwHi = 0.030f + skq_chi * 0.100f;
    const float skq_lLo = 0.020f + skq_llo * 0.500f, skq_lwLo = 0.025f + skq_llo * 0.060f;
    const float skq_lHi = 0.380f + skq_lhi * 0.700f, skq_lwHi = 0.025f + skq_lhi * 0.090f;
    const float skq_dsc = _expf(-0.55f * _clampf(skn_sel, -1.0f, 1.0f));
    const float skq_sfw = 0.12f + skq_sft * 1.55f;
    const float skq_hue = _clampf(skn_hue, 20.0f, 100.0f);
    const float skq_tlt = _clampf(skn_tilt, -1.0f, 1.0f);
    const float skq_rec = _clampf(skn_rec, 0.0f, 1.0f);
    
    
    float3 skq_gc = make_float3(1.0f, 1.0f, 1.0f);
#if defined(DEVICE_IS_CPU)
    
    if (p_X == -1) return skn_cast_full(p_TexR, p_TexG, p_TexB, p_Width, p_Height, in_oetf, skn_tdw);
    if (p_TexR.skg) skq_gc = make_float3(p_TexR.skg[0], p_TexR.skg[1], p_TexR.skg[2]);
    else skq_gc = skn_cast_full(p_TexR, p_TexG, p_TexB, p_Width, p_Height, in_oetf, skn_tdw);
#elif defined(NODEONE_SKIN_PREPASS)
    
    
    
    
    
    const int skq_row = p_TexR.flipY ? (p_Height - 1 - p_Y) : p_Y;
    if (NODEONE_SKIN_PREPASS == 3) {
      
      
      const int gw = p_Width < 2 * SKN_CB_X ? p_Width : 2 * SKN_CB_X;
      const int gh = p_Height < SKN_CB_Y ? p_Height : SKN_CB_Y;
      if (p_X < gw && skq_row < gh)
        for (int e = skq_row * gw + p_X; e < 2 * SKN_CB_X * SKN_CB_Y; e += gw * gh) {
          const int blk = e / 2;
          nodeone_surv_put(p_TexR, e, skn_cast_block(p_TexR, p_TexG, p_TexB, p_Width, p_Height, in_oetf, skn_tdw,
                                                     blk % SKN_CB_X, blk / SKN_CB_X, e % 2));
        }
      return make_float3(0.0f, 0.0f, 0.0f);
    }
    if (NODEONE_SKIN_PREPASS == 4) {
      if (p_X == 0 && skq_row == 0) nodeone_surv_put(p_TexR, 2 * SKN_CB_X * SKN_CB_Y, skn_cast_from_surv(p_TexR));
      return make_float3(0.0f, 0.0f, 0.0f);
    }
    if (NODEONE_SKIN_PREPASS == 0 || NODEONE_SKIN_PREPASS == 2)
      skq_gc = nodeone_surv_get(p_TexR, 2 * SKN_CB_X * SKN_CB_Y);
#elif !defined(NODEONE_SKIN_FEAT)
    
    skq_gc = skn_cast_sparse(p_TexR, p_TexG, p_TexB, p_Width, p_Height, in_oetf, skn_tdw);
#endif
    
    
    
    
    if (skn_ktemp != 0.0f || skn_ktint != 0.0f) {
      const float skq_kt = _clampf(skn_ktemp, -1.0f, 1.0f), skq_kn = _clampf(skn_ktint, -1.0f, 1.0f);
      skq_gc = make_float3(skq_gc.x * _exp2f(-skq_kt), skq_gc.y * _exp2f(0.6f * skq_kn), skq_gc.z * _exp2f(skq_kt));
    }
#if defined(DEVICE_IS_CPU)
    
    
    if (p_X == -3 || p_X == -2) {
      const float skq_R = skn_kR(skq_sft, p_Height);
      const int skq_Sk = skn_kstep(skq_R, p_Height);
      const int skq_nx = (p_Width - 1) / skq_Sk + 1, skq_ny = (p_Height - 1) / skq_Sk + 1;
      if (p_X == -3) return make_float3((float)skq_Sk, (float)skq_nx, (float)skq_ny);
      const int skq_gx = (p_Y % skq_nx) * skq_Sk, skq_gy = (p_Y / skq_nx) * skq_Sk;
      const float skq_kb = skn_kblur(p_TexR, p_TexG, p_TexB, skq_gx, skq_gy, p_Width, p_Height, in_oetf, skn_tdw, skq_R,
                                     skq_hue, skq_tlt, skq_hwP, skq_hwN, skq_cLo, skq_cHi, skq_cwLo, skq_cwHi,
                                     skq_lLo, skq_lHi, skq_lwLo, skq_lwHi, skq_dsc, skq_sfw, skq_rec, skq_gc,
                                     skq_edg * SKN_EDGE_K);
      const float3 skq_ty = skn_tap(make_float3(_tex2D(p_TexR, skq_gx, skq_gy), _tex2D(p_TexG, skq_gx, skq_gy), _tex2D(p_TexB, skq_gx, skq_gy)),
                                    in_oetf, skn_tdw, skq_hue, skq_tlt, skq_hwP, skq_hwN, skq_cLo, skq_cHi, skq_cwLo, skq_cwHi,
                                    skq_lLo, skq_lHi, skq_lwLo, skq_lwHi, skq_dsc, skq_sfw, skq_rec, skq_gc);
      return make_float3(skq_kb, skq_ty.y, 0.0f);
    }
    
    
    
    if (p_X == -6) return make_float3((float)skn_bstep(p_Height), skn_ret ? 2.0f : 0.0f, 0.0f);
#if defined(NODEONE_SKB)
    if (p_X == -4 || p_X == -5 || p_X == -7) {
      const int skq_B = skn_bstep(p_Height);
      const int skq_nbx = (p_Width - 1) / skq_B + 1;
      if (p_X == -4)
        nodeone_skb_ret(p_TexR, skn_base_s(p_TexR, p_TexG, p_TexB, (p_Y % skq_nbx) * skq_B, (p_Y / skq_nbx) * skq_B,
                                           p_Width, p_Height, in_oetf, skn_tdw,
                                           skq_hue, skq_tlt, skq_hwP, skq_hwN, skq_cLo, skq_cHi, skq_cwLo, skq_cwHi,
                                           skq_lLo, skq_lHi, skq_lwLo, skq_lwHi, skq_dsc, skq_sfw, skq_rec, skq_gc));
      else {
        const int skq_K = p_X == -5 ? SKN_BM_K : SKN_BL_K, skq_RU = p_X == -5 ? SKN_BM_R : SKN_BL_R;
        const int skq_nlx = (skq_nbx - 1) / skq_K + 1;
        nodeone_skb_ret(p_TexR, skn_base_c(p_TexR, p_Y % skq_nlx, p_Y / skq_nlx, p_Width, p_Height, skq_K, skq_RU, p_X == -5 ? 1 : 2));
      }
      return make_float3(0.0f, 0.0f, 0.0f);
    }
#endif
#endif
#ifdef NODEONE_SKIN_PREPASS
    
    
    
    if (NODEONE_SKIN_PREPASS == 2) {
      
      
      
      const int skq_S = skn_lstep(p_Height);
      if (p_X > (p_Width - 1) / skq_S || p_Y > (p_Height - 1) / skq_S) return make_float3(0.0f, 0.0f, 0.0f);
      return skn_light_at(p_TexR, p_TexG, p_TexB, p_X * skq_S, p_Y * skq_S, p_Width, p_Height, in_oetf, skn_tdw,
                          skq_hue, skq_tlt, skq_hwP, skq_hwN, skq_cLo, skq_cHi, skq_cwLo, skq_cwHi,
                          skq_lLo, skq_lHi, skq_lwLo, skq_lwHi, skq_dsc, skq_sfw, skq_rec, skq_gc, skq_edg);
    }
    if (NODEONE_SKIN_PREPASS == 6 || NODEONE_SKIN_PREPASS == 7) {
      
      
      const int skq_B = skn_bstep(p_Height);
      const int skq_nbx = (p_Width - 1) / skq_B + 1, skq_nby = (p_Height - 1) / skq_B + 1;
      if (NODEONE_SKIN_PREPASS == 6) {
        if (p_X < skq_nbx && skq_row < skq_nby)
          nodeone_skb_put(p_TexR, (skq_row * skq_nbx + p_X) * 4,
                          skn_base_s(p_TexR, p_TexG, p_TexB, p_X * skq_B, skq_row * skq_B, p_Width, p_Height, in_oetf, skn_tdw,
                                     skq_hue, skq_tlt, skq_hwP, skq_hwN, skq_cLo, skq_cHi, skq_cwLo, skq_cwHi,
                                     skq_lLo, skq_lHi, skq_lwLo, skq_lwHi, skq_dsc, skq_sfw, skq_rec, skq_gc));
      } else {
        
        const int skq_nmx = (skq_nbx - 1) / SKN_BM_K + 1, skq_nmy = (skq_nby - 1) / SKN_BM_K + 1;
        const int skq_nlx = (skq_nbx - 1) / SKN_BL_K + 1, skq_nly = (skq_nby - 1) / SKN_BL_K + 1;
        if (skq_row < skq_nmy) {
          if (p_X < skq_nmx)
            nodeone_skb_put(p_TexR, nodeone_skb_capf(p_Width, p_Height) + (skq_row * skq_nmx + p_X) * 4,
                            skn_base_c(p_TexR, p_X, skq_row, p_Width, p_Height, SKN_BM_K, SKN_BM_R, 1));
        } else if (skq_row - skq_nmy < skq_nly && p_X < skq_nlx)
          nodeone_skb_put(p_TexR, nodeone_skb_capf(p_Width, p_Height) + nodeone_skb_capm(p_Width, p_Height) +
                                  ((skq_row - skq_nmy) * skq_nlx + p_X) * 4,
                          skn_base_c(p_TexR, p_X, skq_row - skq_nmy, p_Width, p_Height, SKN_BL_K, SKN_BL_R, 2));
      }
      return make_float3(0.0f, 0.0f, 0.0f);
    }
    if (NODEONE_SKIN_PREPASS == 5) {
      
      
      
      const float skq_R = skn_kR(skq_sft, p_Height);
      const int skq_Sk = skn_kstep(skq_R, p_Height);
      int skq_gx = p_X, skq_gy = p_Y;
      if (skq_Sk > 1) {
        if (p_X > (p_Width - 1) / skq_Sk || p_Y > (p_Height - 1) / skq_Sk) return make_float3(0.0f, 0.0f, 0.0f);
        skq_gx = p_X * skq_Sk; skq_gy = p_Y * skq_Sk;
      }
      const float skq_kb = skn_kblur(p_TexR, p_TexG, p_TexB, skq_gx, skq_gy, p_Width, p_Height, in_oetf, skn_tdw, skq_R,
                                     skq_hue, skq_tlt, skq_hwP, skq_hwN, skq_cLo, skq_cHi, skq_cwLo, skq_cwHi,
                                     skq_lLo, skq_lHi, skq_lwLo, skq_lwHi, skq_dsc, skq_sfw, skq_rec, skq_gc,
                                     skq_edg * SKN_EDGE_K);
      return make_float3(skq_kb, nodeone_skin_feat(p_TexR, skq_gx, skq_gy, 0).y, 0.0f);
    }
    if (NODEONE_SKIN_PREPASS == 1)
      return skn_tapc(make_float3(_tex2D(p_TexR, p_X, p_Y), _tex2D(p_TexG, p_X, p_Y), _tex2D(p_TexB, p_X, p_Y)), in_oetf, skn_tdw);
    {
      float3 skq_t = skn_tap(make_float3(_tex2D(p_TexR, p_X, p_Y), _tex2D(p_TexG, p_X, p_Y), _tex2D(p_TexB, p_X, p_Y)),
                       in_oetf, skn_tdw, skq_hue, skq_tlt, skq_hwP, skq_hwN, skq_cLo, skq_cHi, skq_cwLo, skq_cwHi,
                       skq_lLo, skq_lHi, skq_lwLo, skq_lwHi, skq_dsc, skq_sfw, skq_rec, skq_gc);
      return skn_tapk(p_TexR, p_X, p_Y, skq_t);
    }
#endif
    const float3 skq_k = skn_key(p_TexR, p_TexG, p_TexB, p_X, p_Y, p_Width, p_Height, in_oetf, skn_tdw, skq_sft,
                                 skq_hue, skq_tlt, skq_hwP, skq_hwN, skq_cLo, skq_cHi, skq_cwLo, skq_cwHi,
                                 skq_lLo, skq_lHi, skq_lwLo, skq_lwHi, skq_dsc, skq_sfw, skq_rec, skn_lig, skq_gc, skq_edg);
    skn_m = skq_k.x;
    skn_zx = skq_k.y;
    skn_wl = skq_k.z;
    skn_have = 1;
#if defined(NODEONE_SKB) && (defined(DEVICE_IS_CPU) || defined(NODEONE_SKIN_FEAT))
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    if (skn_ret && p_X >= 0) {
      const float3 rt_s = vdot(skn_tdw, linearize(make_float3(_tex2D(p_TexR, p_X, p_Y), _tex2D(p_TexG, p_X, p_Y),
                                                               _tex2D(p_TexB, p_X, p_Y)), in_oetf));
      const float rt_Y = _fmaxf(0.274118483067f*rt_s.x + 0.873631775379f*rt_s.y - 0.147750422359f*rt_s.z, 0.0009765625f);
      const float rt_l = _log2f(rt_Y);
      const float rt_nr = _clampf(rt_s.x / rt_Y, 0.0f, 4.0f), rt_nb = _clampf(rt_s.z / rt_Y, 0.0f, 4.0f);
      const float rt_cf = smootherstep(-8.5f, -6.5f, rt_l);
      
      
      
      const int rt_go = rt_cf > 0.0f;
      const float4 rt_bs = rt_go ? skn_base_at(p_TexR, p_X, p_Y, p_Width, p_Height, 0, rt_l, 0.0f)   
                                 : make_float4(0.0f, 0.0f, 0.0f, 0.0f);
      const float4 rt_bf = rt_go && (skn_ev > 0.0f || skn_sh > 0.0f)
                         ? skn_base_at(p_TexR, p_X, p_Y, p_Width, p_Height, 2, rt_l, 0.0f)          
                         : make_float4(0.0f, 0.0f, 0.0f, 0.0f);
      const float rt_k = skn_m * rt_cf;
      
      
      
      
      
      const float rt_k2 = skn_sh > 0.0f ? _fmaxf(skn_m, smootherstep(0.6f, 0.9f, rt_bf.w)) * rt_cf : 0.0f;
      
      if (rt_k > 0.0f || rt_k2 > 0.0f) {
      const float4 rt_bl = skn_base_at(p_TexR, p_X, p_Y, p_Width, p_Height, 1, rt_l, 0.0f);
      const float rt_fs = smootherstep(0.02f, 0.12f, rt_bs.w), rt_fl = smootherstep(0.02f, 0.12f, rt_bl.w);
      const float rt_is = 1.0f / _fmaxf(rt_bs.w, 1e-6f), rt_il = 1.0f / _fmaxf(rt_bl.w, 1e-6f);
      const float rt_sr = rt_bs.x * rt_is, rt_sb = rt_bs.y * rt_is, rt_sl = rt_bs.z * rt_is;
      const float rt_lr = rt_bl.x * rt_il, rt_lb = rt_bl.y * rt_il, rt_ll = rt_bl.z * rt_il;
      
      
      
      
      const float rt_ux = rt_lr - 1.0f, rt_uy = rt_lb - 1.0f;
      const float rt_vx = rt_nr - 1.0f, rt_vy = rt_nb - 1.0f;
      const float rt_u2 = _fmaxf(rt_ux*rt_ux + rt_uy*rt_uy, 0.0025f);
      const float rt_t = (rt_vx*rt_ux + rt_vy*rt_uy) / rt_u2;
      const float rt_px = rt_vx - rt_t*rt_ux, rt_py = rt_vy - rt_t*rt_uy;
      const float rt_po = _sqrtf((rt_px*rt_px + rt_py*rt_py) / rt_u2);
      const float rt_wh = 1.0f - _clampf(_sqrtf((rt_vx*rt_vx + rt_vy*rt_vy) / rt_u2), 0.0f, 1.0f);
      const float rt_e = rt_l - rt_ll;
      
      
      const float rt_keep = 1.0f - smootherstep(0.35f, 0.70f, rt_wh) * smootherstep(-0.4f, 0.1f, rt_e);
      float rt_r = rt_nr, rt_b = rt_nb, rt_dle = 0.0f;
      
      
      
      
      
      
      
      
      
      if (skn_ev > 0.0f) {
        const float rt_d = _sqrtf((rt_sr - rt_r)*(rt_sr - rt_r) + (rt_sb - rt_b)*(rt_sb - rt_b));
        const float rt_ew = skn_ev * rt_fs * rt_keep * (1.0f - smootherstep(0.22f, 0.50f, rt_d));
        rt_r += rt_ew * (rt_sr - rt_r);
        rt_b += rt_ew * (rt_sb - rt_b);
        if (rt_bf.w > 1e-6f) {
          const float rt_band = rt_bf.z / rt_bf.w - rt_sl;
          rt_dle = -skn_ev * rt_fs * rt_keep * smootherstep(0.02f, 0.12f, rt_bf.w) * rt_band
                 * (1.0f - smootherstep(0.25f, 0.70f, _fabs(rt_band)));
        }
      }
      
      
      const float rt_z = skn_tm * rt_fs * rt_fl * rt_keep * smootherstep(0.15f, 1.0f, _fabs(rt_e));
      rt_r += rt_z * (rt_lr - rt_sr);
      rt_b += rt_z * (rt_lb - rt_sb);
      
      
      
      
      
      
      
      const float rt_wd = smootherstep(0.05f, 0.55f, rt_wh) * (1.0f - smootherstep(0.35f, 0.7f, rt_po)) * rt_fl;
      const float rt_x = _fmaxf(rt_e - 0.25f, 0.0f);
      const float rt_kk = 3.0f * skn_sh * rt_wd;
      const float rt_dls = rt_x / (1.0f + rt_kk * rt_x) - rt_x;
      const float rt_shc = 0.85f * skn_sh * smootherstep(0.0f, 0.8f, rt_e) * rt_wd;
      const float rt_r2 = rt_r + rt_shc * (rt_lr - rt_r);
      const float rt_b2 = rt_b + rt_shc * (rt_lb - rt_b);
      const float rt_dr = (rt_r - rt_nr) * rt_k + (rt_r2 - rt_r) * rt_k2;
      const float rt_db = (rt_b - rt_nb) * rt_k + (rt_b2 - rt_b) * rt_k2;
      skn_rdn = make_float3(rt_dr, -(0.274118483067f*rt_dr - 0.147750422359f*rt_db) / 0.873631775379f, rt_db);
      skn_rdl = rt_dle * rt_k + rt_dls * rt_k2;
      }
    }
#endif
  }

  



















  if (!off_ref && skn_have && (skn_col || skn_ret) && skn_m > 0.0f) {
    const int rsd = (!drt_off || off_full) ? 1 : 0;
    float3 lp = rgb;
    if (rsd) { const float L = lp.x*rs_w.x + lp.y*rs_w.y + lp.z*rs_w.z; lp = (L*rs_sa - lp)/(rs_sa - 1.0f); }
    const dctl_float3x3 skc_w2p = mat3_mul(matrix_xyz_to_p3d65, matrix_davinciwg_to_xyz);
    float3 lin = vdot(mat3_inv(skc_w2p), lp);
    const float ms = skn_m;
    
    
    
    
    if (skn_ret && (skn_rdl != 0.0f || skn_rdn.x != 0.0f || skn_rdn.z != 0.0f)) {
      const float rt_Y = _fmaxf(0.274118483067f*lin.x + 0.873631775379f*lin.y - 0.147750422359f*lin.z, 0.0f);
      const float rt_g = _exp2f(skn_rdl);
      const float3 rt_o = lin*rt_g + skn_rdn*(rt_Y*rt_g);
      lin = make_float3(_fmaxf(rt_o.x, _fminf(lin.x*rt_g, 0.0f)), _fmaxf(rt_o.y, _fminf(lin.y*rt_g, 0.0f)),
                        _fmaxf(rt_o.z, _fminf(lin.z*rt_g, 0.0f)));
    }
    
    {
      
      
      
      
      
      
      
      const float lum  = _clampf(skn_lum, -1.0f, 1.0f) * skn_I * 0.5f * ms;
      const float gR = ms * _clampf(skn_r, -1.0f, 1.0f) * skn_I;
      const float gG = ms * _clampf(skn_g, -1.0f, 1.0f) * skn_I;
      const float gB = ms * _clampf(skn_b, -1.0f, 1.0f) * skn_I;
      float yk = 1.0f;
      if (_fabs(gR) + _fabs(gG) + _fabs(gB) > 1e-7f) {
        const float eR = _expf(0.60f*gR), eG = _expf(0.60f*gG), eB = _expf(0.60f*gB);
        const float y0 = skn_okL(lin);
        const float y1 = skn_okL(make_float3(lin.x*eR, lin.y*eG, lin.z*eB));
        if (y0 > 1.0e-4f && y1 > 1.0e-4f) { const float q = y0 / y1; yk = _clampf(q*q*q, 0.25f, 4.0f); }
      }
      const float sumR = gR + lum, sumG = gG + lum, sumB = gB + lum;
      if (_fabs(sumR) + _fabs(sumG) + _fabs(sumB) > 1e-7f) {
        float3 nl = make_float3(lin.x*_expf(0.60f*sumR)*yk, lin.y*_expf(0.60f*sumG)*yk, lin.z*_expf(0.60f*sumB)*yk);
        if (!(nl.x == nl.x)) nl.x = lin.x;
        if (!(nl.y == nl.y)) nl.y = lin.y;
        if (!(nl.z == nl.z)) nl.z = lin.z;
        lin = nl;
      }
    }
    
    {
      const float hctr = _clampf(skn_con, -1.0f, 1.0f) * skn_I * ms;
      if (_fabs(hctr) > 1e-7f) {
        const float cc = _expf(0.35f * hctr);
        const float Yc = _fmaxf((lin.x + lin.y + lin.z) * 0.333333f, 1.0e-6f);
        const float gc = _clampf(_powf(Yc / 0.18f, cc - 1.0f), 0.0f, 8.0f);
        float3 nl = lin*gc;
        if (!(nl.x == nl.x)) nl.x = lin.x;
        if (!(nl.y == nl.y)) nl.y = lin.y;
        if (!(nl.z == nl.z)) nl.z = lin.z;
        lin = nl;
      }
    }
    
    {
      const float rbal = _clampf(skn_rbal, 0.0f, 1.0f) * skn_I * ms;
      if (rbal > 1e-6f) {
        const float3 di = skn_lin3_to_di(lin);
        const float mx = _fmaxf(di.x, _fmaxf(di.y, di.z));
        const float rg = (di.x - di.y) / _fmaxf(mx, 1.0e-4f);
        const float redAmt = _clampf(_fmaxf(rg, 0.0f) * 2.0f, 0.0f, 1.0f);
        if (redAmt > 1e-6f) {
          const float th  = 0.349066f * rbal * redAmt;
          const float cth = _cosf(th), sth = _sinf(th);
          const float k1  = (1.0f - cth) * 0.333333f;
          const float k2  = sth * 0.57735027f;
          float3 rr;
          rr.x = lin.x*(cth + k1) + lin.y*(k1 - k2) + lin.z*(k1 + k2);
          rr.y = lin.x*(k1 + k2) + lin.y*(cth + k1) + lin.z*(k1 - k2);
          rr.z = lin.x*(k1 - k2) + lin.y*(k1 + k2) + lin.z*(cth + k1);
          if (!(rr.x == rr.x)) rr.x = lin.x;
          if (!(rr.y == rr.y)) rr.y = lin.y;
          if (!(rr.z == rr.z)) rr.z = lin.z;
          lin = rr;
        }
      }
    }
    
    {
      const float sv = _clampf(skn_sat, -1.0f, 1.0f) * skn_I;
      if (_fabs(sv) > 1e-7f && ms > 1e-6f) {
        const float3 di = skn_lin3_to_di(lin);
        const float base = _fmaxf(di.x, _fmaxf(di.y, di.z));
        const float sk = _clampf(1.0f + sv, 0.0f, 4.0f);
        const float3 st = make_float3(_fmaxf(base + sk*(di.x - base), 0.0f),
                                      _fmaxf(base + sk*(di.y - base), 0.0f),
                                      _fmaxf(base + sk*(di.z - base), 0.0f));
        float3 nl = skn_di3_to_lin(di + (st - di)*ms);
        if (!(nl.x == nl.x)) nl.x = lin.x;
        if (!(nl.y == nl.y)) nl.y = lin.y;
        if (!(nl.z == nl.z)) nl.z = lin.z;
        lin = nl;
      }
    }
    lp = vdot(skc_w2p, lin);
    if (rsd) { const float L = lp.x*rs_w.x + lp.y*rs_w.y + lp.z*rs_w.z; lp = L*rs_sa + lp*(1.0f - rs_sa); }
    rgb = lp;
  }
  if (!off_ref && skn_have && skn_lig && skn_wl > 0.0f) {
    const float skl_x  = skn_zx + 2.4739312f - skin_piv;      
    const float skl_sh = skin_sh*skn_I, skl_mi = skin_mid*skn_I, skl_hi = skin_hi*skn_I;
    const float skl_Tm = SKL_T*_powf(3.0f, (_clampf(skn_zsoft, 0.0f, 1.0f) - 0.5f)*2.0f);
    const float skl_T1 = _fmaxf(skl_Tm, SKL_K*_fabs(skl_mi - skl_sh));
    const float skl_T2 = _fmaxf(skl_Tm, SKL_K*_fabs(skl_hi - skl_mi));
    const float skl_s1 = smootherstep(SKL_B1 - 0.5f*skl_T1, SKL_B1 + 0.5f*skl_T1, skl_x);
    const float skl_s2 = smootherstep(SKL_B2 - 0.5f*skl_T2, SKL_B2 + 0.5f*skl_T2, skl_x);
    const float skl_sl = skl_sh*(1.0f - skl_s1) + skl_mi*(skl_s1 - skl_s2) + skl_hi*skl_s2;
    rgb = rgb*_exp2f(SKL_A*skl_sl*skn_wl);
  }
  
  














  if (off_full) {
    off_p3_to_in = mult_f33_f33_off(off_inv3x3(in_to_xyz), off_inv3x3(matrix_xyz_to_p3d65));
    if (lk_pass == off_nT) off_s = rgb;          
    if (lk_pass == off_nT + 1) rgb = off_x1;     
  }
  if (drt_off && !off_full) {
    
    
    if (skn_have && skn_line && skn_m > 0.0f) {
      const float sk_k = 0.111f/0.18f;
      rgb = skin_line(rgb*sk_k, 1, trim_skin*skn_I, skn_m)/sk_k;
    }
    
    
    
    const dctl_float3x3 off_w_to_p3 = mult_f33_f33_off(matrix_xyz_to_p3d65, matrix_davinciwg_to_xyz);
    const dctl_float3x3 off_p3_to_w = off_inv3x3(off_w_to_p3);
    const dctl_float3x3 off_w_to_in = mult_f33_f33_off(off_inv3x3(in_to_xyz), matrix_davinciwg_to_xyz);
    const float3 rp3 = rgb;                                   
    rgb = vdot(off_p3_to_w, rgb);
    
    if ((tone_id > 0 && tone_amt > 0.0f) || (cwp > 0 && !cw_bypass)) {
      const float on = off_norm(rgb);
      if (on > 1.0e-7f) {
        float3 g = make_float3(1.0f, 1.0f, 1.0f);             
        if (cwp > 0 && !cw_bypass) {
          dctl_float3x3 mw = matrix_p3_to_p3_d60;
          if (cwp == 2) mw = matrix_p3_to_p3_d55;
          if (cwp == 3) mw = matrix_p3_to_p3_d50;
          const float3 wp = vdot(mw, make_float3(1.0f, 1.0f, 1.0f));
          const float cf = spowf(off_disp(on), 1.0f - cwp_rng);
          g = make_float3(1.0f + 3.0f*(wp.x - 1.0f)*cf, 1.0f + 3.0f*(wp.y - 1.0f)*cf, 1.0f + 3.0f*(wp.z - 1.0f)*cf);
        }
        if (tone_id > 0 && tone_amt > 0.0f) g = g*print_tone(off_disp(on), tone_id, tone_amt, 0.0f);
        
        
        
        float3 gw = vdot(off_p3_to_w, g);
        const float gy = off_lum(gw);
        if (gy > 1.0e-6f) gw = gw/gy;
        rgb = make_float3(rgb.x*gw.x, rgb.y*gw.y, rgb.z*gw.z);
      }
    }
    
    if (!col_bypass) {
      if (col_chroma != 1.0f) rgb = chroma_sub(rgb, col_chroma);
      if (col_ptw != 1.0f) {
        
        
        const float w = smootherstep(0.6f - col_onset, 1.0f - col_onset, off_level(off_norm(rgb)));
        rgb = off_sat(rgb, _exp2f(-(col_ptw < 1.0f ? 0.55f : 1.8f)*(col_ptw - 1.0f)*w));
      }
    }
    
    if (!trim_hl_bypass) {
      const float on = off_norm(rgb);
      
      
      const float w_hl = smootherstep(0.54f, 0.83f, off_level(on));
      if (trim_hp != 0.0f) rgb = off_sat(rgb, _exp2f((trim_hp > 0.0f ? 0.5f : 2.2f)*trim_hp*w_hl));
      if (trim_hs != 0.0f) rgb = rgb + (chroma_sub(rgb, 1.0f + trim_hs) - rgb)*w_hl;
      const float ach = off_achroma(rp3);
      
      
      if (trim_hd > 0.0f) rgb = rgb*_exp2f(-1.2f*trim_hd*w_hl*ach);
      if (trim_br != 0.0f) rgb = rgb*_exp2f(0.19f*trim_br*ach*off_redness(rp3));
      if (trim_sh != 0.0f && on > 1.0e-7f) rgb = rgb*(off_shadows(on, trim_sh)/on);
    }
    
    if (!trim_con_bypass && (trim_wroll > 0.0f || trim_blift > 0.0f)) {
      const float on = off_norm(rgb);
      if (on > 1.0e-7f) rgb = rgb*(off_liftroll(on, trim_blift, trim_blift_pv, trim_wroll, trim_wroll_pv)/on);
    }
    
    
    
    if (fc_overlay == 1) {
      float3 fcs = off_fc_scene(fc_zone_of(fc_stops));
      const float zh = res.y, zw = res.x;
      const float zpx = pos.x + 0.5f, zpy = pos.y + 0.5f;
      const float zgp = 0.004f*zh;
      const float zcw = _fminf(0.060f*zh, (0.92f*zw - 14.0f*zgp)/15.0f);
      const float zch = _fminf(0.042f*zh, 0.75f*zcw);
      const float zpd = 0.012f*zh;
      const float zbw = _fmaxf(1.0f, 0.0020f*zh);
      const float zblk = 15.0f*zcw + 14.0f*zgp;
      const float zx0 = 0.5f*(zw - zblk);
      const float zcy = zh - 0.040f*zh - 0.5f*zch;
      const float zsf = _fmaxf(1.0f, _floorf(_fminf(0.006f*zh, 0.11f*zcw) + 0.5f));
      if (legend == 1 && zpy > zcy - 0.5f*zch - zpd - 2.0f && zpy < zcy + 0.5f*zch + zpd + 2.0f &&
          zpx > zx0 - zpd - 2.0f && zpx < zx0 + zblk + zpd + 2.0f) {
        const float apz = ovl_cov(ovl_rrect_sdf(zpx, zpy, 0.5f*zw, zcy, 0.5f*zblk + zpd, 0.5f*zch + zpd, 0.30f*zch));
        fcs = off_mix3(fcs, off_grey_scene(0.0800f), apz);
        for (int i = 0; i < 15; ++i) {
          const int z = i - 7;
          const float ccx = zx0 + (float)i*(zcw + zgp) + 0.5f*zcw;
          const float aout = ovl_cov(ovl_rrect_sdf(zpx, zpy, ccx, zcy, 0.5f*zcw + zbw, 0.5f*zch + zbw, 0.12f*zch + zbw));
          if (aout <= 0.0f) continue;
          fcs = off_mix3(fcs, off_grey_scene(0.3200f), aout);
          const float a = ovl_cov(ovl_rrect_sdf(zpx, zpy, ccx, zcy, 0.5f*zcw, 0.5f*zch, 0.12f*zch));
          if (a <= 0.0f) continue;
          fcs = off_mix3(fcs, off_fc_scene(z), a);
          const float ly = zcy - 2.5f*zsf;
          float tc;
          if (z > 0)      tc = _fmaxf(ovl_glyph_cov(zpx, zpy, ccx - 3.5f*zsf, ly, zsf, 10),
                                      ovl_glyph_cov(zpx, zpy, ccx + 0.5f*zsf, ly, zsf, z));
          else if (z < 0) tc = _fmaxf(ovl_glyph_cov(zpx, zpy, ccx - 3.5f*zsf, ly, zsf, 11),
                                      ovl_glyph_cov(zpx, zpy, ccx + 0.5f*zsf, ly, zsf, -z));
          else            tc = ovl_glyph_cov(zpx, zpy, ccx - 1.5f*zsf, ly, zsf, 0);
          const float3 sw = fc_zone_color(z);
          const float lum_sw = 0.2126f*sw.x + 0.7152f*sw.y + 0.0722f*sw.z;
          fcs = off_mix3(fcs, off_grey_scene((lum_sw > 0.5000f) ? 0.0f : 0.9000f), tc);
        }
      }
      rgb = vdot(off_p3_to_w, fcs);
    }
    
    const float3 sc_lin = rgb;     
    rgb = vdot(off_w_to_in, rgb);
    rgb = make_float3(off_enc(rgb.x, in_oetf), off_enc(rgb.y, in_oetf), off_enc(rgb.z, in_oetf));
    
    
    
    
    
    if (skn_need && skin_zones == 1 && skin_check != 1) {
      const dctl_float3x3 sm_w_to_709 = mult_f33_f33_off(off_inv3x3(matrix_rec709_to_xyz), matrix_davinciwg_to_xyz);
      const float3 sm_d = vdot(sm_w_to_709, sc_lin);
      const float3 sm_before = make_float3(spowf(off_ts_fwd(sm_d.x), 1.0f/2.4f), spowf(off_ts_fwd(sm_d.y), 1.0f/2.4f),
                                           spowf(off_ts_fwd(sm_d.z), 1.0f/2.4f));
      float3 cm = sm_before + (skn_matte_ramp(skn_m) - sm_before)*(_clampf(skn_mop, 0.0f, 1.0f)*0.5f);
      if (legend == 1) cm = skn_draw_legend(cm, (float)p_X, (float)p_Y, res.x, res.y);
      const dctl_float3x3 sm_p3_to_in = mult_f33_f33_off(off_inv3x3(in_to_xyz), off_inv3x3(matrix_xyz_to_p3d65));
      rgb = off_finish(rgb, cm, sm_before, sm_p3_to_in, in_oetf);
    }
    
    
    
    
    
    
    if (skn_need && skin_check == 1 && (skn_m > 0.15f || legend == 1)) {
      const dctl_float3x3 sc_w_to_709 = mult_f33_f33_off(off_inv3x3(matrix_rec709_to_xyz), matrix_davinciwg_to_xyz);
      const float3 sc_d = vdot(sc_w_to_709, sc_lin);
      const float3 sc_before = make_float3(spowf(off_ts_fwd(sc_d.x), 1.0f/2.4f), spowf(off_ts_fwd(sc_d.y), 1.0f/2.4f),
                                           spowf(off_ts_fwd(sc_d.z), 1.0f/2.4f));
      float3 cr = sc_before;
      const float3 sl = make_float3(spowf(cr.x, 2.4f), spowf(cr.y, 2.4f), spowf(cr.z, 2.4f));
      const float A0 = -0.012061f, B0 = 0.014794f;
      const float rac = 0.73728f, rbc = 0.67559f;
      
      
      const int ckm = 0;   
      float3 ck_g = make_float3(1.0f, 1.0f, 1.0f);
      const float3 pq = skn_probe709_g(sl, ck_g);
      const float Lnc = _fmaxf(pq.z, 1.0e-4f);
      const float anc = pq.x/Lnc - A0, bnc = pq.y/Lnc - B0;
      const float uc = anc*rac + bnc*rbc, vc = bnc*rac - anc*rbc;
      const float nc = _sqrtf(_fmaxf(uc*uc + vc*vc, 0.0f));
      const float tc = clampf(vc/(nc + uc + 1.0e-9f), -1.0e6f, 1.0e6f);
      const float K_FULL_DEG = (ckm == 0) ? 25.0f : 12.5f;   
      const float tY = _sinf(4.5f*0.0087266463f)/_cosf(4.5f*0.0087266463f);
      const float tF = _sinf(K_FULL_DEG*0.0087266463f)/_cosf(K_FULL_DEG*0.0087266463f);
      const float stepv = _powf(smootherstep(tY, tF, _fabs(tc)), (ckm == 0) ? 0.45f : 1.00f);
      const float ccon = smootherstep(0.015f, 0.038f, nc);
      const float sgnc = (tc >= 0.0f) ? 1.0f : 0.0f;
      const float wGc = stepv*sgnc, wMc = stepv*(1.0f - sgnc), wYc = 1.0f - stepv;
      
      
      const float3 ck_pc = make_float3(1.000f, 0.780f, 0.120f)*wYc + make_float3(0.160f, 0.900f, 0.420f)*wGc
                         + make_float3(0.980f, 0.220f, 0.780f)*wMc;
      const float Vc = _fmaxf(cr.x, _fmaxf(cr.y, cr.z));
      
      const float pwc = smootherstep(0.15f, 0.45f, skn_m)*smootherstep(0.004f, 0.020f, Vc)*ccon;
      
      cr = cr + (ck_pc - cr)*smootherstep(0.0f, 0.5f, pwc);
      if (legend == 1) cr = draw_check_legend(cr, (float)p_X, (float)p_Y, res.x, res.y);
      const dctl_float3x3 sc_p3_to_in = mult_f33_f33_off(off_inv3x3(in_to_xyz), off_inv3x3(matrix_xyz_to_p3d65));
      rgb = off_finish(rgb, cr, sc_before, sc_p3_to_in, in_oetf);
    }
    
    if (crv_enable == 1) {
      float cn = crv_val.y;
      if (!trim_hl_bypass && trim_sh != 0.0f && cn > 1.0e-7f) cn = off_shadows(cn, trim_sh);
      if (!trim_con_bypass && (trim_wroll > 0.0f || trim_blift > 0.0f) && cn > 1.0e-7f)
        cn = off_liftroll(cn, trim_blift, trim_blift_pv, trim_wroll, trim_wroll_pv);
      const float cv = clampf(di_encode(cn)/1.0f, 0.0f, 1.0f);   
      const float crv_h = res.y*crv_size;
      const float crv_my = res.y*(1.0f + crv_size)*0.5f;
      const float crv_mx = res.x*(1.0f - crv_size)*0.5f;
      const float dd = crv_my - pos.y - cv*crv_h;
      float a = _expf(-dd*dd*1.1f);
      if (pos.x < crv_mx || pos.x > crv_mx + res.x*crv_size) a = 0.0f;
      const float lv = off_enc(0.9f, in_oetf);   
      rgb = rgb*(1.0f - a) + make_float3(lv, lv, lv)*a;
    }
    if (trial_mark == 1) rgb = trial_wm(rgb, (float)p_X, (float)p_Y, (float)p_Height);
    return rgb;
  }

  const float3 tsk_in = rgb;
  const float3 tsk_crv_in = crv_val;


  
  rgb += tn_off;
  
  
  float sh_fl = tn_off;
  if (crv_enable == 1) crv_val += tn_off;


  


  if (tn_lcon_enable) {
    float mcon_m = _powf(2.0f, -tn_lcon);
    float mcon_w = tn_lcon_w/4.0f;
    mcon_w *= mcon_w;

    
    const float mcon_cnst_sc = compress_toe_cubic(ts_x0, mcon_m, mcon_w, 1)/ts_x0;
    rgb *= mcon_cnst_sc;

    sh_fl *= mcon_cnst_sc;
    sh_fl = sh_fl*(sh_fl*sh_fl + mcon_m*mcon_w)/(sh_fl*sh_fl + mcon_w);

    
    float mcon_nm = hypotf3(clampminf3(rgb, 0.0f))/SQRT3;
    float mcon_sc = (mcon_nm*mcon_nm + mcon_m*mcon_w)/(mcon_nm*mcon_nm + mcon_w);

    if (tn_lcon_pc > 0.0f) {
      

      
      float3 mcon_rgb = rgb;
      mcon_rgb.x = compress_toe_cubic(rgb.x, mcon_m, mcon_w, 0);
      mcon_rgb.y = compress_toe_cubic(rgb.y, mcon_m, mcon_w, 0);
      mcon_rgb.z = compress_toe_cubic(rgb.z, mcon_m, mcon_w, 0);

      
      float mcon_mx = fmaxf3(rgb);
      float mcon_mn = fminf3(rgb);
      float mcon_ch = clampf(1.0f - sdivf(mcon_mn, mcon_mx), 0.0, 1.0);
      mcon_ch = _powf(mcon_ch, 4.0f*tn_lcon_pc);
      rgb = mcon_sc*rgb*mcon_ch + mcon_rgb*(1.0f - mcon_ch);
    }
    else { 
      rgb = mcon_sc*rgb;
    }
    
    if (crv_enable == 1) {
      crv_val *= mcon_cnst_sc;
      crv_val = crv_val*(crv_val*crv_val + mcon_m*mcon_w)/(crv_val*crv_val + mcon_w);
    }
  }


  
  float tsn = hypotf3(clampminf3(rgb, 0.0f))/SQRT3;

  
  
  
  
  
  
  
  
  float hd_sat;
  {
    float hs_mx = _fmaxf(rgb.x, _fmaxf(rgb.y, rgb.z));
    float hs_mn = _fminf(rgb.x, _fminf(rgb.y, rgb.z));
    hd_sat = hs_mx > 1.0e-9f ? clampf((hs_mx - hs_mn)/hs_mx, 0.0f, 1.0f) : 0.0f;
  }
  
  
  
  
  
  float hd_sat_s;
  {
    const float hk = 0.05f*(_fabs(rgb.x) + _fabs(rgb.y) + _fabs(rgb.z))/3.0f + 1.0e-9f;
    const float smx = smooth_max2(smooth_max2(rgb.x, rgb.y, hk), rgb.z, hk);
    const float smn = smooth_min2(smooth_min2(rgb.x, rgb.y, hk), rgb.z, hk);
    hd_sat_s = smx > 1.0e-9f ? smooth_min2((smx - smn)/smx, 1.0f, 0.05f) : 0.0f;
    hd_sat_s = _fmaxf(hd_sat_s, 0.0f);
  }
  
  if (crv_enable == 1) crv_val = clampminf3(crv_val, 0.0f);
  
  float ts_pt = _sqrtf(_fmaxf(0.0f, rgb.x*rgb.x*pt_r + rgb.y*rgb.y*pt_g + rgb.z*rgb.z*pt_b));

  
  rgb = sdivf3f(clampminf3(rgb, -2.0f), tsn);



  
  if (tn_hcon_enable) {
    float hcon_p = _powf(2.0f, tn_hcon);
    tsn = contrast_high(tsn, hcon_p, tn_hcon_pv, tn_hcon_st, 0);
    ts_pt = contrast_high(ts_pt, hcon_p, tn_hcon_pv, tn_hcon_st, 0);
    sh_fl = contrast_high(sh_fl, hcon_p, tn_hcon_pv, tn_hcon_st, 0);
    
    if (crv_enable == 1) crv_val = make_float3(
      contrast_high(crv_val.x, hcon_p, tn_hcon_pv, tn_hcon_st, 0),
      contrast_high(crv_val.y, hcon_p, tn_hcon_pv, tn_hcon_st, 0),
      contrast_high(crv_val.z, hcon_p, tn_hcon_pv, tn_hcon_st, 0));
  }

  
  tsn = compress_hyperbolic_power(tsn, ts_s, tn_con);
  ts_pt = compress_hyperbolic_power(ts_pt, ts_s1, tn_con);
  sh_fl = compress_hyperbolic_power(sh_fl, ts_s, tn_con);
  
  if (crv_enable == 1) crv_val = make_float3(
    compress_hyperbolic_power(crv_val.x, ts_s, tn_con),
    compress_hyperbolic_power(crv_val.y, ts_s, tn_con),
    compress_hyperbolic_power(crv_val.z, ts_s, tn_con));

  









  float ts_m2_e = ts_m2, tn_toe_e = tn_toe, ts_y0_e = ts_y0;
  if (ts_sel != 0 && ts_intensity < 1.0f) {
    const float k = _clampf(ts_intensity, 0.0f, 1.0f);
    const ts_out A = ts_core(tsk_in, tsk_crv_in, crv_enable == 1, pt_r, pt_g, pt_b,
                             tsk_Lg, tsk_con, tsk_sh, tsk_toe, tsk_off,
                             tsk_hcon, tsk_hcon_pv, tsk_hcon_st,
                             tsk_lcon, tsk_lcon_w, tsk_lcon_pc, drt_Lp, tn_gb, pt_hdr);
    const float tsnB = compress_toe_quadratic(tsn*ts_m2, tn_toe, 0);
    const float shB = compress_toe_quadratic(sh_fl*ts_m2, tn_toe, 0);
    tsn = ts_mix(A.tsn, tsnB, k);
    sh_fl = ts_mix(A.sh, shB, k);
    rgb = A.r + (rgb - A.r)*k;
    ts_pt = A.pt + (ts_pt - A.pt)*k;
    if (crv_enable == 1) {
      const float3 crvB = make_float3(compress_toe_quadratic(crv_val.x*ts_m2, tn_toe, 0),
                                      compress_toe_quadratic(crv_val.y*ts_m2, tn_toe, 0),
                                      compress_toe_quadratic(crv_val.z*ts_m2, tn_toe, 0));
      crv_val = make_float3(ts_mix(A.crv.x, crvB.x, k), ts_mix(A.crv.y, crvB.y, k), ts_mix(A.crv.z, crvB.z, k));
    }
    ts_y0_e = A.y0 + (ts_y0 - A.y0)*k;
    ts_m2_e = 1.0f; tn_toe_e = 0.0f;
  }


  
  float opp_cy = rgb.x - rgb.z;
  float opp_gm = rgb.y - (rgb.x + rgb.z)/2.0f;
  float ach_d = _sqrtf(_fmaxf(0.0f, opp_cy*opp_cy + opp_gm*opp_gm))/SQRT3;

  
  ach_d = (1.25f)*compress_toe_quadratic(ach_d, 0.25f, 0);

  
  float hue = _fmod(_atan2f(opp_cy, opp_gm) + PI + 1.10714931f, 2.0f*PI);

  
  
  float3 ha_rgb = make_float3(
    gauss_window(hue_offset(hue, 0.1f), 0.9f),
    gauss_window(hue_offset(hue, 4.3f), 0.9f),
    gauss_window(hue_offset(hue, 2.3f), 0.9f));

  
  
  
  float3 ha_cmy = make_float3(
    gauss_window(hue_offset(hue, 3.3f), 0.6f),
    gauss_window(hue_offset(hue, 1.3f), 0.6f),
    gauss_window(hue_offset(hue, -1.2), 0.6f));


  
  
  
  
  
  
  
  
  
  
  
  
  
  const float onset_eff = col_bypass ? 0.0f : col_onset;
  float pt_rng_low_eff = clampf(pt_rng_low*_exp2f(1.6f*onset_eff), 0.02f, 0.98f);
  float ts_pt_cmp = 1.0f - _powf(ts_pt, 1.0f/pt_rng_low_eff);

  float pt_rng_high_f = _fminf(1.0f, ach_d/1.2f);
  pt_rng_high_f *= pt_rng_high_f;
  pt_rng_high_f = pt_rng_high < 1.0f ? 1.0f - pt_rng_high_f : pt_rng_high_f;
  ts_pt_cmp = _powf(ts_pt_cmp, pt_rng_high)*(1.0f - pt_rng_high_f) + ts_pt_cmp*pt_rng_high_f;

  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  if (o_ptw != 1.0f && !col_bypass)
    ts_pt_cmp = spowf(ts_pt_cmp, _exp2f(1.35f*(o_ptw - 1.0f)));

  






  if (o_hp != 0.0f && !trim_hl_bypass) {
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    float hp_t = o_hp >= 0.0f ? _powf(o_hp, 2.5f) : -_powf(-o_hp, 2.5f);
    const float hp_k = _exp2f(-5.6f*hp_t);
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    if (hp_k < 1.0f) {
      
      
      const float hp_x0 = 0.05f + 0.25f*(1.0f - hp_k)*(1.0f - hp_k);
      const float hp_x = _fmaxf(ts_pt_cmp, 0.0f);
      if (hp_x >= hp_x0) ts_pt_cmp = _powf(hp_x, hp_k);
      else {
        const float hp_v0 = _powf(hp_x0, hp_k), hp_s0 = hp_k*hp_v0/hp_x0;
        const float hp_b = (hp_s0*hp_x0 - hp_v0)/(hp_x0*hp_x0);
        const float hp_a = (2.0f*hp_v0 - hp_s0*hp_x0)/hp_x0;
        ts_pt_cmp = hp_a*hp_x + hp_b*hp_x*hp_x;
      }
    } else {
      ts_pt_cmp = spowf(ts_pt_cmp, hp_k);
    }
  }


  


  float brl_f = 1.0f;
  if (brl_enable) {
    brl_f = -brl_r*ha_rgb.x - brl_g*ha_rgb.y - brl_b*ha_rgb.z - brl_c*ha_cmy.x - brl_m*ha_cmy.y - brl_y*ha_cmy.z;
    brl_f = (1.0f - ach_d)*brl_f + 1.0f - brl_f;
    brl_f = softplus(brl_f, 0.25f); 
    
    
    float brl_ts = brl_f > 1.0f ? 1.0f - ts_pt : ts_pt; 
    float brl_lim = spowf(brl_ts, 1.0f - brl_rng);
    brl_f = brl_f*brl_lim + 1.0f - brl_lim;
    





    
    
    
    
    
    
    if (o_br != 0.0f && !trim_hl_bypass) brl_f = _exp2f(_log2f(_fmaxf(brl_f, 1.0e-6f))*(1.0f - o_br));

    brl_f = _fmaxf(0.0f, _fminf(2.0f, brl_f)); 
  }



  




  
  
  
  
  
  

  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  

  float ptm_sc = 1.0f;
  if (ptm_enable) {
    
    float ptm_ach_d = complement_power(ach_d, ptm_low_st);
    ptm_sc = sigmoid_cubic(ptm_ach_d, ptm_low*(1.0f - ts_pt));

    
    ptm_ach_d = complement_power(ach_d, ptm_high_st)*(1.0f - ts_pt) + ach_d*ach_d*ts_pt;
    ptm_sc *= sigmoid_cubic(ptm_ach_d, ptm_high*ts_pt);
    
    
    
    ptm_sc = smooth_relu(ptm_sc, 0.02f);

  }


  
  ha_rgb *= ach_d;
  ha_cmy *= (1.5f)*compress_toe_quadratic(ach_d, 0.5f, 0); 


  


  if (hc_enable) {
    float hc_ts = 1.0f - ts_pt;
    
    
    float hc_c = (1.0f - ach_d)*hc_ts + ach_d*(1.0f - hc_ts);
    hc_c *= ha_rgb.x;
    hc_ts *= hc_ts;
    
    float hc_f = hc_r*(hc_c - 2.0f*hc_c*hc_ts) + 1.0f;
    rgb = make_float3(rgb.x, rgb.y*hc_f, rgb.z*hc_f);
  }



  



  
  if (hs_rgb_enable) {
    float3 hs_rgb = ha_rgb*_powf(ts_pt, 1.0f/hs_rgb_rng);
    float3 hsf = make_float3(hs_rgb.x*hs_r, hs_rgb.y*-hs_g, hs_rgb.z*-hs_b);
    hsf = make_float3(hsf.z - hsf.y, hsf.x - hsf.z, hsf.y - hsf.x);
    rgb += hsf;
  }

  
  if (hs_cmy_enable) {
    float3 hs_cmy = ha_cmy*(1.0f - ts_pt);
    float3 hsf = make_float3(hs_cmy.x*-hs_c, hs_cmy.y*hs_m, hs_cmy.z*hs_y);
    hsf = make_float3(hsf.z - hsf.y, hsf.x - hsf.z, hsf.y - hsf.x);
    rgb += hsf;
  }

  
  rgb *= brl_f;

  
  ts_pt_cmp *= ptm_sc;
  rgb = rgb*ts_pt_cmp + 1.0f - ts_pt_cmp;

  
  
  
  
  
  if (o_chroma != 1.0f && !col_bypass) {
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    rgb = chroma_sub(rgb, o_chroma);
  }

  
  
  
  
  
  
  
  
  
  
  
  
  
  if (o_hs != 0.0f && !trim_hl_bypass) {
    const float hs_lv = spowf(_fmaxf(tsn*ts_m2_e, 0.0f), 1.0f/2.4f);
    const float hs_w = smootherstep(0.40f, 0.92f, hs_lv);
    const float hs_k = o_hs > 0.0f ? 1.0f + 1.2f*o_hs*hs_w
                                      : 1.0f + 0.85f*o_hs*hs_w;
    rgb = chroma_sub(rgb, hs_k);
  }

  
  sat_L = rgb.x*rs_w.x + rgb.y*rs_w.y + rgb.z*rs_w.z;
  rgb = (sat_L*rs_sa - rgb)/(rs_sa - 1.0f);

  
  float3 cwp_rgb = rgb;
  if (display_gamut==0) {
    if (cwp==1) cwp_rgb = vdot(matrix_p3_to_rec709_d60, rgb);
    if (cwp==2) cwp_rgb = vdot(matrix_p3_to_rec709_d55, rgb);
    if (cwp==3) cwp_rgb = vdot(matrix_p3_to_rec709_d50, rgb);
    rgb = vdot(matrix_p3_to_rec709_d65, rgb);
    if (cwp==0) cwp_rgb = rgb;
  }
  else if (display_gamut>=1) {
    if (cwp==1) cwp_rgb = vdot(matrix_p3_to_p3_d60, rgb);
    if (cwp==2) cwp_rgb = vdot(matrix_p3_to_p3_d55, rgb);
    if (cwp==3) cwp_rgb = vdot(matrix_p3_to_p3_d50, rgb);
  }

  
  float cwp_f = _powf(tsn, 1.0f - cwp_rng);
  rgb = cwp_rgb*cwp_f + rgb*(1.0f - cwp_f);

  
  float3 crv_rgb = crv_val;
  float3 crv_rgb_cwp = crv_rgb;
  if (crv_enable == 1) {
    if (display_gamut==0) {
      if (cwp==1) crv_rgb_cwp = vdot(matrix_p3_to_rec709_d60, crv_rgb);
      if (cwp==2) crv_rgb_cwp = vdot(matrix_p3_to_rec709_d55, crv_rgb);
      if (cwp==3) crv_rgb_cwp = vdot(matrix_p3_to_rec709_d50, crv_rgb);
      crv_rgb = vdot(matrix_p3_to_rec709_d65, crv_rgb);
      if (cwp==0) crv_rgb_cwp = crv_rgb;
    }
    else if (display_gamut>=1) {
      if (cwp==1) crv_rgb_cwp = vdot(matrix_p3_to_p3_d60, crv_rgb);
      if (cwp==2) crv_rgb_cwp = vdot(matrix_p3_to_p3_d55, crv_rgb);
      if (cwp==3) crv_rgb_cwp = vdot(matrix_p3_to_p3_d50, crv_rgb);
    }

    float crv_rgb_cwp_f = _powf(crv_val.y, 1.0f - cwp_rng);
    crv_rgb = crv_rgb_cwp*crv_rgb_cwp_f + crv_rgb*(1.0f - crv_rgb_cwp_f);
  }


  
  if (ptl_enable) {
    float sum0 = softplus_constraint(rgb.x, 0.2f, -100.0f, -0.3f) + rgb.y + softplus_constraint(rgb.z, 0.2f, -100.0f, -0.3f);
    rgb.x = softplus(rgb.x, 0.06f);
    rgb.y = softplus(rgb.y, 0.06f);
    rgb.z = softplus(rgb.z, 0.04f);

    
    
    
    
    
    
    const float ptl_r = sdivf(sum0, rgb.x + rgb.y + rgb.z);
    float ptl_norm = 1.0f - smooth_relu(1.0f - ptl_r, 0.02f);
    rgb *= ptl_norm;
  }

  
  tsn *= ts_m2_e; 
  tsn = compress_toe_quadratic(tsn, tn_toe_e, 0);

  
  
  if (tone_id > 0 && tone_amt > 0.0f)
    {
      
      
      const float pt_lim = 0.500f + 0.500f*smootherstep(0.450f, 0.850f, hd_sat);
      rgb *= print_tone(tsn/ts_y1, tone_id, tone_amt, pt_lim);
    }


  









  if (o_sh != 0.0f && !trim_con_bypass) {
    sh_fl = compress_toe_quadratic(sh_fl*ts_m2_e, tn_toe_e, 0);
    const float sh_p = 0.3f*ts_y0_e;
    const float sh_wg = 1.0f/(1.0f + spowf(_fmaxf(ts_y0_e - sh_fl, 1e-6f)/sh_p, 3.0f));
    
    
    
    
    
    
    float sh_x = tsn - sh_fl;
    float sh_w = _fmaxf(sh_x, 0.0f)/sh_p;
    sh_w = 1.0f/(1.0f + sh_w*sh_w*sh_w);
    sh_w = smooth_relu((sh_w - sh_wg)/(1.0f - sh_wg), 0.05f);
    
    
    
    
    
    
    
    
    
    const float sh_pos = smooth_relu(sh_x, 0.01f*ts_y0_e);
    tsn = tsn + sh_pos*(_exp2f(1.5f*o_sh*sh_w) - 1.0f);
  }
  tsn *= ts_dsc; 

  if (crv_enable == 1) {
    
    
    
    const float crv_n = crv_val.y;
    float3 crv_rt = crv_n > 1e-6f
      ? make_float3(crv_rgb.x/crv_n, crv_rgb.y/crv_n, crv_rgb.z/crv_n)
      : make_float3(1.0f, 1.0f, 1.0f);
    float crv_ach = compress_toe_quadratic(crv_n*ts_m2_e, tn_toe_e, 0);

    
    
    if (tone_id > 0 && tone_amt > 0.0f)
      crv_rt *= print_tone(crv_ach/ts_y1, tone_id, tone_amt, 0.0f);

    if (o_sh != 0.0f && !trim_con_bypass) {
      const float shc_p = 0.3f*ts_y0_e;
      const float shc_wg = 1.0f/(1.0f + spowf(_fmaxf(ts_y0_e - sh_fl, 1e-6f)/shc_p, 3.0f));
      float shc_x = crv_ach - sh_fl;
      float shc_w = _fmaxf(shc_x, 0.0f)/shc_p;
      shc_w = 1.0f/(1.0f + shc_w*shc_w*shc_w);
      shc_w = smooth_relu((shc_w - shc_wg)/(1.0f - shc_wg), 0.05f);
      crv_ach = crv_ach + smooth_relu(shc_x, 0.01f*ts_y0_e)*(_exp2f(1.5f*o_sh*shc_w) - 1.0f);
    }
    crv_rgb = crv_rt*crv_ach*ts_dsc;
    if (!trim_con_bypass && (o_wroll > 0.0f || o_blift > 0.0f)) {
      const float cy0 = 0.111f*(1.0f + tn_gb*_log2f(ts_y1))*ts_dsc, cy1 = ts_y1*ts_dsc;
      float cl = crv_ach*ts_dsc;
      const float cg = o_wroll > 0.0f ? trim_wroll_gain(cl, cy0, cy1, 0.3f*_clampf(o_wroll, 0.0f, 1.0f), trim_wroll_pv) : 1.0f;
      cl *= cg;
      const float ca = trim_blift_add(cl, cy0, cy1, _clampf(o_blift, 0.0f, 1.0f), trim_blift_pv);
      crv_rgb = make_float3(crv_rgb.x*cg + ca, crv_rgb.y*cg + ca, crv_rgb.z*cg + ca);
    }
    
    
    
    
    crv_rgb = clampf3(crv_rgb, 0.0f, 1.0f);
    
    if (eotf == 4) crv_rgb *= 10.0f;
  }

  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  if (o_hd != 0.0f && !trim_hl_bypass) {
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    
    const float hd_w = hd_sat_s*smootherstep(0.0f, 0.25f, hd_sat_s);
    const float hd_a = 1.35f*_fmaxf(o_hd, 0.0f)*hd_w;
    
    
    const float hd_e = -0.3219f;                               
    const float hd_W = _sqrtf(1.7162f*1.7162f + 4.3403f*hd_a*hd_a); 
    float lvl = tsn/_fmaxf(ts_dsc*ts_y1, 1.0e-6f);
    float hi = smootherstep(hd_e - hd_W, hd_e, _log2f(_fmaxf(lvl, 1.0e-6f)));
    tsn *= _exp2f(-hd_a*hi);
  }

  
  const int tb_on = !trim_con_bypass && (o_wroll > 0.0f || o_blift > 0.0f);
  const float tb_y0 = 0.111f*(1.0f + tn_gb*_log2f(ts_y1))*ts_dsc, tb_y1 = ts_y1*ts_dsc;   
  if (tb_on && o_wroll > 0.0f) tsn *= trim_wroll_gain(tsn, tb_y0, tb_y1, 0.3f*_clampf(o_wroll, 0.0f, 1.0f), trim_wroll_pv);

  
  rgb *= tsn;
  if (tb_on && o_blift > 0.0f) {
    const float tb_a = trim_blift_add(tsn, tb_y0, tb_y1, _clampf(o_blift, 0.0f, 1.0f), trim_blift_pv);
    rgb = make_float3(rgb.x + tb_a, rgb.y + tb_a, rgb.z + tb_a);
  }

  






  if (!off_ref && skn_have && skn_line && skn_m > 0.0f) {
    const float sk_pk = ts_y1*ts_dsc;   
    const int sk_p3 = display_gamut >= 1;
    rgb = skin_line(rgb/sk_pk, sk_p3, trim_skin*skn_I, skn_m)*sk_pk;
  }

  
  if (drt_clamp) rgb = clampf3(rgb, 0.0f, 1.0f);

  
  
  
  const float3 ck_lin = display_gamut >= 1 ? vdot(matrix_p3_to_rec709_d65, rgb/ts_dsc) : rgb/ts_dsc;

  
  if (display_gamut==2) {
    rgb = clampminf3(rgb, 0.0f);
    rgb = vdot(matrix_p3_to_rec2020, rgb);
  }


  
  float eotf_p = 2.0f + eotf * 0.2f;
  if ((eotf > 0) && (eotf < 4)) rgb = spowf3(rgb, 1.0f/eotf_p);
  else if (eotf == 4) rgb = eotf_pq(rgb, 1);
  else if (eotf == 5) rgb = eotf_hlg(rgb, 1);

  if (crv_enable == 1) {
    if ((eotf > 0) && (eotf < 4)) crv_rgb = spowf3(crv_rgb, 1.0f/eotf_p);
    else if (eotf == 4) crv_rgb = eotf_pq(crv_rgb, 1);
    else if (eotf == 5) crv_rgb = eotf_hlg(crv_rgb, 1);
  }

  
  
  
  if (off_full) {
    if (lk_pass < off_nT) {                       
      if (lk_pass == 0) { off_T = rgb; off_Tcrv = crv_rgb; }
      else { off_T = rgb + (off_T - rgb)*lk_t; off_Tcrv = crv_rgb + (off_Tcrv - crv_rgb)*lk_t; }
#ifdef NODEONE_OFF_STAGE
      nodeone_off_put(p_TexR, p_X, p_Y, 0, off_T);
      nodeone_off_put(p_TexR, p_X, p_Y, 1, off_Tcrv);
      return off_T;
#endif
      continue;
    }
    if (lk_pass == off_nT) {
      off_x1 = off_s*off_look_gain(off_T, rgb, 1.0f);
#ifdef NODEONE_OFF_STAGE
      nodeone_off_put(p_TexR, p_X, p_Y, 2, off_x1);
      return off_x1;
#endif
      continue;
    }
    float3 ox = off_x1*off_look_gain(off_T, rgb, 1.0f);
    const float osl = ox.x*rs_w.x + ox.y*rs_w.y + ox.z*rs_w.z;     
    ox = (osl*rs_sa - ox)/(rs_sa - 1.0f);
    ox = vdot(off_p3_to_in, ox);
    {   
        
      
      
      
      
      const float3 oin = linearize(lk_in, in_oetf);
      
      const float ofl = _fminf(0.0f, _fminf(oin.x, _fminf(oin.y, oin.z))) - 0.001f;
      float ot = 0.0f;
      if (ox.x < ofl) ot = _fmaxf(ot, (ofl - ox.x)/_fmaxf(oin.x - ox.x, 1.0e-9f));
      if (ox.y < ofl) ot = _fmaxf(ot, (ofl - ox.y)/_fmaxf(oin.y - ox.y, 1.0e-9f));
      if (ox.z < ofl) ot = _fmaxf(ot, (ofl - ox.z)/_fmaxf(oin.z - ox.z, 1.0e-9f));
      ot = _fminf(ot, 1.0f);
      ox = ox + (oin - ox)*ot;
    }
    off_out = make_float3(off_enc(ox.x, in_oetf), off_enc(ox.y, in_oetf), off_enc(ox.z, in_oetf));
    rgb = off_T; crv_rgb = off_Tcrv; off_before = rgb;   
  }
  if (lk_passes == 2) {
    if (lk_pass == 0) { lk_full = rgb; lk_full_crv = crv_rgb; continue; }
    rgb = rgb + (lk_full - rgb)*lk_t;
    crv_rgb = crv_rgb + (lk_full_crv - crv_rgb)*lk_t;
  }

  
  
  
  
  
  if (fc_overlay == 1) {
    
    float3 fz = fc_zone_color(fc_zone_of(fc_stops));   
    if ((eotf > 0) && (eotf < 4)) fz = spowf3(fz, 1.0f/eotf_p);
    else if (eotf == 4) fz = eotf_pq(fz, 1);
    else if (eotf == 5) fz = eotf_hlg(fz, 1);
    rgb = fz;
    if (off_full) off_fcs = off_fc_scene(fc_zone_of(fc_stops));
    
    
    
    const float zh = res.y, zw = res.x;
    const float zpx = pos.x + 0.5f, zpy = pos.y + 0.5f;
    const float zgp = 0.004f*zh;
    const float zcw = _fminf(0.060f*zh, (0.92f*zw - 14.0f*zgp)/15.0f);
    const float zch = _fminf(0.042f*zh, 0.75f*zcw);
    const float zpd = 0.012f*zh;
    const float zbw = _fmaxf(1.0f, 0.0020f*zh);
    const float zblk = 15.0f*zcw + 14.0f*zgp;
    const float zx0 = 0.5f*(zw - zblk);
    const float zcy = zh - 0.040f*zh - 0.5f*zch;
    const float zsf = _fmaxf(1.0f, _floorf(_fminf(0.006f*zh, 0.11f*zcw) + 0.5f));
    if (legend == 1 && zpy > zcy - 0.5f*zch - zpd - 2.0f && zpy < zcy + 0.5f*zch + zpd + 2.0f &&
        zpx > zx0 - zpd - 2.0f && zpx < zx0 + zblk + zpd + 2.0f) {
      float apz = ovl_cov(ovl_rrect_sdf(zpx, zpy, 0.5f*zw, zcy, 0.5f*zblk + zpd, 0.5f*zch + zpd, 0.30f*zch));
      rgb.x = ovl_mix(rgb.x, 0.0800f, apz);
      rgb.y = ovl_mix(rgb.y, 0.0800f, apz);
      rgb.z = ovl_mix(rgb.z, 0.0800f, apz);
      if (off_full) off_fcs = off_mix3(off_fcs, off_grey_scene(0.0800f), apz);
      for (int i = 0; i < 15; ++i) {
        const int z = i - 7;
        const float ccx = zx0 + (float)i*(zcw + zgp) + 0.5f*zcw;
        float aout = ovl_cov(ovl_rrect_sdf(zpx, zpy, ccx, zcy, 0.5f*zcw + zbw, 0.5f*zch + zbw, 0.12f*zch + zbw));
        if (aout <= 0.0f) continue;
        rgb.x = ovl_mix(rgb.x, 0.3200f, aout);
        rgb.y = ovl_mix(rgb.y, 0.3200f, aout);
        rgb.z = ovl_mix(rgb.z, 0.3200f, aout);
        if (off_full) off_fcs = off_mix3(off_fcs, off_grey_scene(0.3200f), aout);
        float a = ovl_cov(ovl_rrect_sdf(zpx, zpy, ccx, zcy, 0.5f*zcw, 0.5f*zch, 0.12f*zch));
        if (a <= 0.0f) continue;
        float3 sw = fc_zone_color(z);
        if ((eotf > 0) && (eotf < 4)) sw = spowf3(sw, 1.0f/eotf_p);
        else if (eotf == 4) sw = eotf_pq(sw, 1);
        else if (eotf == 5) sw = eotf_hlg(sw, 1);
        rgb.x = ovl_mix(rgb.x, sw.x, a);
        rgb.y = ovl_mix(rgb.y, sw.y, a);
        rgb.z = ovl_mix(rgb.z, sw.z, a);
        if (off_full) off_fcs = off_mix3(off_fcs, off_fc_scene(z), a);
        
        const float ly = zcy - 2.5f*zsf;
        float tc;
        if (z > 0)      tc = _fmaxf(ovl_glyph_cov(zpx, zpy, ccx - 3.5f*zsf, ly, zsf, 10),
                                    ovl_glyph_cov(zpx, zpy, ccx + 0.5f*zsf, ly, zsf, z));
        else if (z < 0) tc = _fmaxf(ovl_glyph_cov(zpx, zpy, ccx - 3.5f*zsf, ly, zsf, 11),
                                    ovl_glyph_cov(zpx, zpy, ccx + 0.5f*zsf, ly, zsf, -z));
        else            tc = ovl_glyph_cov(zpx, zpy, ccx - 1.5f*zsf, ly, zsf, 0);
        const float lum_sw = 0.2126f*sw.x + 0.7152f*sw.y + 0.0722f*sw.z;
        const float tcol = (lum_sw > 0.5000f) ? 0.0f : 0.9000f;
        rgb.x = ovl_mix(rgb.x, tcol, tc);
        rgb.y = ovl_mix(rgb.y, tcol, tc);
        rgb.z = ovl_mix(rgb.z, tcol, tc);
        if (off_full) off_fcs = off_mix3(off_fcs, off_grey_scene(tcol), tc);
      }
    }
  }

  if (fc_overlay == 1 && off_full) {
    const float3 q = vdot(off_p3_to_in, off_fcs);
    off_out = make_float3(off_enc(q.x, in_oetf), off_enc(q.y, in_oetf), off_enc(q.z, in_oetf));
    off_before = rgb;     
  }
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  
  if (skn_need && skin_zones == 1 && skin_check != 1) {
    float3 mte = spowf3(skn_matte_ramp(skn_m), 2.4f);   
    if ((eotf > 0) && (eotf < 4)) mte = spowf3(mte, 1.0f/eotf_p);
    else if (eotf == 4) mte = eotf_pq(mte*0.02f, 1);   
    else if (eotf == 5) mte = eotf_hlg(mte, 1);
    const float op = _clampf(skn_mop, 0.0f, 1.0f) * 0.5f;
    rgb = rgb + (mte - rgb)*op;
    if (legend == 1) rgb = skn_draw_legend(rgb, (float)p_X, (float)p_Y, res.x, res.y);
  }

  
  if (skn_need && skin_check == 1) {
    
    float3 sl = ck_lin;

    
    const float A0 = -0.012061f, B0 = 0.014794f;
    const float rac = 0.73728f;   
    const float rbc = 0.67559f;   

    
    
    
    const int ckm = 0;   
    float3 ck_g = make_float3(1.0f, 1.0f, 1.0f);
    float3 pq  = skn_probe709_g(sl, ck_g);
    float  Lnc = _fmaxf(pq.z, 1.0e-4f);
    float  anc = pq.x / Lnc - A0;
    float  bnc = pq.y / Lnc - B0;

    float uc = anc*rac + bnc*rbc;
    float vc = bnc*rac - anc*rbc;
    float nc = _sqrtf(_fmaxf(uc*uc + vc*vc, 0.0f));
    float tc = clampf(vc / (nc + uc + 1.0e-9f), -1.0e6f, 1.0e6f);   

    const float K_YELLOW_DEG = 4.5f;
    const float K_FULL_DEG   = (ckm == 0) ? 25.0f : 12.5f;   
    const float K_RAMP_GAMMA = (ckm == 0) ? 0.45f : 1.00f;
    float tY = _sinf(K_YELLOW_DEG*0.0087266463f)/_cosf(K_YELLOW_DEG*0.0087266463f);
    float tF = _sinf(K_FULL_DEG  *0.0087266463f)/_cosf(K_FULL_DEG  *0.0087266463f);
    float stepv = _powf(smootherstep(tY, tF, _fabs(tc)), K_RAMP_GAMMA);

    float ccon = smootherstep(0.015f, 0.038f, nc);
    float sgnc = (tc >= 0.0f) ? 1.0f : 0.0f;
    float wGc  = stepv * sgnc;
    float wMc  = stepv * (1.0f - sgnc);
    float wYc  = 1.0f - stepv;
    
    
    
    
    
    const float3 ck_pc = make_float3(1.000f, 0.780f, 0.120f)*wYc + make_float3(0.160f, 0.900f, 0.420f)*wGc
                       + make_float3(0.980f, 0.220f, 0.780f)*wMc;   
    
    
    
    float3 ck_pl = spowf3(ck_pc, 2.4f);
    if (display_gamut >= 1) ck_pl = vdot(mat3_inv(matrix_p3_to_rec709_d65), ck_pl);
    if (display_gamut == 2) ck_pl = vdot(matrix_p3_to_rec2020, ck_pl);
    float3 ck_paint = ck_pl;
    if ((eotf > 0) && (eotf < 4)) ck_paint = spowf3(ck_pl, 1.0f/eotf_p);
    else if (eotf == 4) ck_paint = eotf_pq(ck_pl*0.02f, 1);
    else if (eotf == 5) ck_paint = eotf_hlg(ck_pl*0.2f, 1);

    
    
    float Vc = spowf(_fmaxf(sl.x, _fmaxf(sl.y, sl.z)), 1.0f/2.4f);

    
    
    
    float pwc = smootherstep(0.15f, 0.45f, skn_m);
    pwc = pwc * smootherstep(0.004f, 0.020f, Vc);
    pwc = pwc * ccon;

    rgb = rgb + (ck_paint - rgb)*pwc;

    if (legend == 1)
      rgb = draw_check_legend(rgb, (float)p_X, (float)p_Y, res.x, res.y);
  }

  if (crv_enable == 1) {
    
    
    const float crv_h = res.y*crv_size;
    const float crv_my = res.y*(1.0f + crv_size)*0.5f;
    const float crv_mx = res.x*(1.0f - crv_size)*0.5f;
    float3 crv_rgb_dst = make_float3(crv_my-pos.y-crv_rgb.x*crv_h, crv_my-pos.y-crv_rgb.y*crv_h, crv_my-pos.y-crv_rgb.z*crv_h);
    float crv_w0 = 1.1f; 
    crv_rgb_dst.x = _expf(-crv_rgb_dst.x*crv_rgb_dst.x*crv_w0);
    crv_rgb_dst.y = _expf(-crv_rgb_dst.y*crv_rgb_dst.y*crv_w0);
    crv_rgb_dst.z = _expf(-crv_rgb_dst.z*crv_rgb_dst.z*crv_w0);
    float crv_lm = eotf < 4 ? 1.0f : 0.5f; 
    crv_rgb_dst = clampf3(crv_rgb_dst, 0.0f, 1.0f);
    
    
    
    
    
    if (pos.x < crv_mx || pos.x > crv_mx + res.x*crv_size)
      crv_rgb_dst = make_float3(0.0f, 0.0f, 0.0f);
    float crv_a = _fmaxf(crv_rgb_dst.x, _fmaxf(crv_rgb_dst.y, crv_rgb_dst.z));
    rgb = rgb*(1.0f - crv_a) + crv_lm*crv_rgb_dst;
  }

  if (trial_mark == 1) rgb = trial_wm(rgb, (float)p_X, (float)p_Y, (float)p_Height);
  if (off_full) rgb = off_finish(off_out, rgb, off_before, off_p3_to_in, in_oetf);
  return rgb;
  }
  if (trial_mark == 1) rgb = trial_wm(rgb, (float)p_X, (float)p_Y, (float)p_Height);
  if (off_full) rgb = off_finish(off_out, rgb, off_before, off_p3_to_in, in_oetf);
  return rgb;
}

#line 1 "node_one_kernel"
struct DctlDims { int width, height, rowFloatsSrc, rowFloatsDst, flipY, pad0, pad1, pad2, matRow, matW, matH, msrc; };
kernel void node_one_main(constant DctlParams& P [[buffer(0)]],
                          const device float* src [[buffer(1)]],
                          device float* dst [[buffer(2)]],
                          constant DctlDims& D [[buffer(3)]],
                          const device float* aux [[buffer(4)]],
                          const device half* film [[buffer(5)]],
                          device float* ost [[buffer(6)]],
                          const device float* mat [[buffer(7)]],
                          device float* skb [[buffer(8)]],
                          uint2 gid [[thread_position_in_grid]])
{
    const int W = D.width, H = D.height;
    if ((int)gid.x >= W || (int)gid.y >= H) return;
    const int x = (int)gid.x;
    const int row = (int)gid.y;
    const int y = D.flipY ? (H - 1 - row) : row;
    DctlTex tr = {src, D.rowFloatsSrc, W, H, 0, D.flipY, aux, W * H * 4, film, D.pad0, ost, mat, D.matRow, D.matW, D.matH, D.msrc, skb};
    DctlTex tg = {src, D.rowFloatsSrc, W, H, 1, D.flipY, aux, W * H * 4, film, D.pad0, ost, mat, D.matRow, D.matW, D.matH, D.msrc, skb};
    DctlTex tb = {src, D.rowFloatsSrc, W, H, 2, D.flipY, aux, W * H * 4, film, D.pad0, ost, mat, D.matRow, D.matW, D.matH, D.msrc, skb};
    const device float* s = src + row * D.rowFloatsSrc + x * 4;
    device float* d = dst + row * D.rowFloatsDst + x * 4;
    const float3 o = dctl_transform(P, W, H, x, y, tr, tg, tb);
#ifdef NODEONE_OFF_NOWRITE
    (void)d; (void)o;          // etage intermediaire : son resultat est dans ost
#else
    d[0] = o.x; d[1] = o.y; d[2] = o.z; d[3] = s[3];
#endif
}
