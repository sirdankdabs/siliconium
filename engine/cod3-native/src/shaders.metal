#include <metal_stdlib>
using namespace metal;

// ============================================================================
// Siliconium COD3 Native ARM64 - Hardware-First 4K / 160 Hz MetalGS Shaders
//   - Apple Silicon TBDR native FP16 shading + Early-Z HSR opaque fast path
//   - On-chip Tile SRAM programmable blending for exact PS2 ((A-B)*C)/128 + D
//   - Safe hardware Anisotropic Filtering with per-texture first_valid_mip
//     (`min_lod_clamp(min_valid_lod)` + `isfinite` guards: ZERO mip pop-in & ZERO black mip-0!)
//   - Crisp Catmull-Rom / bilinear 4K + Ultrawide presentation & HUD overlay
// ============================================================================

struct GsGpuVertex {
    packed_float2 pos_gs;     // GS pixel coordinates (sub-pixel precision)
    float         z_norm;     // Normalized [0, 1] Reverse-Z (1 = near, 0 = far)
    uint          rgba;       // Packed R8 G8 B8 A8 (PS2 0x80 = 1.0)
    packed_float3 stq;        // Perspective-correct S, T, Q (screen-space linear)
    packed_float2 uv;         // Texel coordinates (FST=1)
    float         fog;        // [0, 1] fog blend factor
    uint          draw_idx;   // Index into GsDrawUniform array
    uint          pad0;
};

struct GsDrawUniform {
    float2 inv_rt_size;       // 1 / rt_width, 1 / rt_height (GS native pixels)
    float2 inv_tex_size;      // 1 / tex_width, 1 / tex_height
    float2 tex_size;          // tex_width, tex_height
    float2 uv_clamp_min;      // Sprite/region clamp min in texels
    float2 uv_clamp_max;      // Sprite/region clamp max in texels
    float2 rt_uv_scale;       // (1,1) for VRAM tex; (tex_dim*scale / rt_scaled_dim) for RTT!
    float4 fog_color;         // RGB fog color [0, 1]
    uint   flags;             // bit0:TME, bit1:FST, bit2:FGE, bit3:ABE, bit4:ATE, bit5:DATE,
                              // bit6:DATM, bit7:TCC, bit8:COLCLAMP, bit9:PABE, bit10:FBA,
                              // bit11:IS_SPRITE, bit12:USE_ANISO, bit13:CLAMP_SPRITE_UV,
                              // bit14:BILINEAR_MAG, bit15:BILINEAR_MIN, bit16:RTT_CLUT_R8,
                              // bits[19:17]:FIRST_VALID_MIP (0..7)
    uint   modes;             // [1:0]TFX, [3:2]WMS, [5:4]WMT, [8:6]ATST, [10:9]AFAIL,
                              // [12:11]SCANMSK, [15:13]MXL, [16]LCM, [18:17]LOD_L,
                              // [21:19]MMIN, [29:22]AREF, [31:30]RTT_CLUT_MODE
    uint   blend;             // [1:0]A, [3:2]B, [5:4]C, [7:6]D, [15:8]FIX,
                              // [20:16]D2A_SHIFT, [22:21]D2A_ZPSM, [24:23]D2A_ZTST,
                              // [25]D2A_MIRROR_ALPHA, [26]D2A_IDENTITY_UV (fused Pass 4+5!)
    uint   fbmsk;             // 32-bit FBMSK write mask (bit=1 masks write)
    uint   region_u;          // [15:0]MINU, [31:16]MAXU
    uint   region_v;          // [15:0]MINV, [31:16]MAXV
    float  lod_k;             // Signed TEX1.K / 16.0
    float  rt_scale;          // Upscale multiplier (1.0 .. 6.0)
};

// Flag bits
constant uint F_TME             = 1u << 0;
constant uint F_FST             = 1u << 1;
constant uint F_FGE             = 1u << 2;
constant uint F_ABE             = 1u << 3;
constant uint F_ATE             = 1u << 4;
constant uint F_DATE            = 1u << 5;
constant uint F_DATM            = 1u << 6;
constant uint F_TCC             = 1u << 7;
constant uint F_COLCLAMP        = 1u << 8;
constant uint F_PABE            = 1u << 9;
constant uint F_FBA             = 1u << 10;
constant uint F_IS_SPRITE       = 1u << 11;
constant uint F_USE_ANISO       = 1u << 12;
constant uint F_CLAMP_SPRITE_UV = 1u << 13;
constant uint F_BILINEAR_MAG    = 1u << 14;
constant uint F_BILINEAR_MIN    = 1u << 15;
constant uint F_RTT_CLUT_R8     = 1u << 16;

struct GsVOut {
    float4 pos        [[position]];
    float  point_size [[point_size]];
    half4  color;                  // [0..255] PS2 RGBA (exact in FP16!)
    float3 stq;                    // S, T, Q (screen-space linear because pos.w = 1)
    float2 uv;                     // Texel coords (FST=1)
    half   fog;                    // [0..1]
    uint   draw_idx   [[flat]];
};

vertex GsVOut gs_vs(
    uint vid [[vertex_id]],
    device const GsGpuVertex*   verts [[buffer(0)]],
    constant GsDrawUniform*     draws [[buffer(1)]]
) {
    GsGpuVertex v = verts[vid];
    GsDrawUniform u = draws[v.draw_idx];

    float2 ndc = float2(v.pos_gs) * u.inv_rt_size * float2(2.0f, -2.0f) + float2(-1.0f, 1.0f);

    GsVOut out;
    out.pos        = float4(ndc, clamp(v.z_norm, 0.0f, 1.0f), 1.0f);
    out.point_size = max(u.rt_scale, 1.0f);
    out.color      = half4(half(v.rgba & 0xFFu),
                           half((v.rgba >> 8u) & 0xFFu),
                           half((v.rgba >> 16u) & 0xFFu),
                           half((v.rgba >> 24u) & 0xFFu));
    out.stq        = float3(v.stq);
    out.uv         = float2(v.uv);
    out.fog        = half(v.fog);
    out.draw_idx   = v.draw_idx;
    return out;
}

// Compute exact PS2 TEX1 mipmap level from Q (PS2 GS User's Manual):
//   LOD = (log2(1 / |Q|) << L) + K, clamped to [0, MXL].
//   Fast-paths non-mipmapped MAG==MIN draws with ZERO SFU log2(abs(q))!
static inline float ps2_compute_lod(GsDrawUniform u, float q, thread bool& use_linear) {
    uint mxl  = (u.modes >> 13u) & 7u;
    uint mmin = (u.modes >> 19u) & 7u;
    bool lin_mag = (u.flags & F_BILINEAR_MAG) != 0u;
    bool lin_min = (u.flags & F_BILINEAR_MIN) != 0u;
    if ((mxl == 0u || mmin < 2u) && (lin_mag == lin_min)) {
        use_linear = lin_mag;
        return 0.0f;
    }

    bool lcm  = ((u.modes >> 16u) & 1u) != 0u;
    uint lodl = (u.modes >> 17u) & 3u;

    float lod = u.lod_k;
    if (!lcm) {
        float aq = max(abs(q), 1.0e-12f);
        lod += float(1u << lodl) * (-log2(aq));
    }
    if (lod <= 0.0f) {
        use_linear = lin_mag;
        return 0.0f;
    }
    if (mxl == 0u || mmin < 2u) {
        use_linear = lin_min;
        return 0.0f;
    }
    use_linear = (mmin >= 4u);
    float capped = clamp(lod, 0.0f, float(mxl));
    if ((mmin & 1u) == 0u) {
        return floor(capped + 0.5f); // NEAREST_MIPMAP_NEAREST / LINEAR_MIPMAP_NEAREST
    }
    return capped; // Trilinear
}

// Apply PS2 wrap mode to normalized UV [0..1] (uses precomputed inv_dim: ZERO FP32 divisions!)
static inline float ps2_wrap_axis(float coord, float tex_dim, float inv_dim, uint wm, uint reg_packed) {
    if (wm == 0u) return fract(coord);
    if (wm == 1u) return clamp(coord, 0.5f * inv_dim, 1.0f - 0.5f * inv_dim);
    float lo = float(reg_packed & 0xFFFFu);
    float hi = float(reg_packed >> 16u);
    if (wm == 2u) {
        // REGION_CLAMP: clamp texel index to [MINU, MAXU]
        float t = clamp(coord * tex_dim, lo + 0.5f, hi + 0.5f);
        return t * inv_dim;
    }
    // REGION_REPEAT: (texel & MINU) | MAXU (bit-exact two's-complement wrap for negative UVs!)
    int ti_s = int(floor(coord * tex_dim));
    uint wrapped = (as_type<uint>(ti_s) & (reg_packed & 0xFFFFu)) | (reg_packed >> 16u);
    return (float(wrapped) + 0.5f) * inv_dim;
}

// Compute perspective-corrected UV, Q, and optional pre-discard screen-space gradients
// (NeedPreGrad=true ONLY for shaders that may discard_fragment() BEFORE sampling, i.e. DATE prog blend!)
template <bool NeedPreGrad>
static inline void gs_prep_uv_grad(
    GsVOut         in,
    GsDrawUniform  u,
    thread float2& uv,
    thread float&  q,
    thread float2& gx,
    thread float2& gy
) {
    uv = float2(0.0f);
    q  = 1.0f;
    gx = float2(0.0f);
    gy = float2(0.0f);
    if ((u.flags & F_TME) != 0u) {
        bool fst = (u.flags & F_FST) != 0u;
        q  = (fst || in.stq.z == 0.0f) ? 1.0f : in.stq.z;
        uv = fst ? (in.uv * u.inv_tex_size) : (in.stq.xy / q);
        if (NeedPreGrad && (u.flags & F_USE_ANISO) != 0u) {
            gx = dfdx(uv);
            gy = dfdy(uv);
        }
    }
}

// Shared PS2 shading core in native FP16 (returns [0..255] RGBA in half4)
//   CheckDiscard: specialized so Early-Z non-discard shaders completely strip SCANMSK & 8-way ATST!
//   UseExplicitGrad: false lets Apple Silicon TMU use native HW implicit derivatives (zero dfdx/dfdy/log2)!
template <bool CheckDiscard, bool UseExplicitGrad = false>
static inline half4 gs_shade_core(
    GsVOut           in,
    GsDrawUniform    u,
    texture2d<half>  tex,
    texture2d<half>  clut_tex,
    sampler          samp_aniso,
    sampler          samp_lin,
    sampler          samp_near,
    float2           uv,
    float            q,
    float2           gx,
    float2           gy,
    thread bool&     do_discard,
    thread bool&     write_rgb,
    thread bool&     write_alpha
) {
    do_discard  = false;
    write_rgb   = true;
    write_alpha = true;

    half4 col = clamp(in.color, 0.0h, 255.0h);

    if ((u.flags & F_TME) != 0u) {
        // Prevent atlas-edge bleed when upscaling 2D sprites (fonts, HUD, keyboard)
        if ((u.flags & F_CLAMP_SPRITE_UV) != 0u) {
            uv = clamp(uv, u.uv_clamp_min, u.uv_clamp_max);
        }

        uint wms = (u.modes >> 2u) & 3u;
        uint wmt = (u.modes >> 4u) & 3u;
        uint mxl = (u.modes >> 13u) & 7u;
        bool lcm = ((u.modes >> 16u) & 1u) != 0u;
        uint mmin = (u.modes >> 19u) & 7u;
        uint rtt_clut_mode = (u.modes >> 30u) & 3u;

        // Per-texture first_valid_mip floor (bits [19:17] of u.flags):
        //   Allows razor-sharp native 4K mip-0 sampling at all distances (eliminating
        //   PS2-density mip pop-in & L1-zoom mip snapping!) while 100% preventing
        //   sampling of unpopulated black mip 0..k-1!
        bool can_aniso = (rtt_clut_mode == 0u) &&
                         ((u.flags & F_USE_ANISO) != 0u) &&
                         ((u.flags & F_IS_SPRITE) == 0u) &&
                         ((u.flags & F_BILINEAR_MAG) != 0u) &&
                         !lcm && (mxl > 0u) && (mmin >= 4u) &&
                         (wms < 2u) && (wmt < 2u);
        if (UseExplicitGrad) {
            can_aniso = can_aniso && all(isfinite(gx)) && all(isfinite(gy));
        }

        half4 tc;
        if (can_aniso) {
            float min_valid_lod = clamp(float((u.flags >> 17u) & 7u), 0.0f, float(mxl));
            bool unit_scale = (u.rt_uv_scale.x == 1.0f && u.rt_uv_scale.y == 1.0f);
            if (!UseExplicitGrad && unit_scale) {
                // Fast-path: 100% HW implicit derivatives + HW Repeat/ClampToEdge + ZERO dfdx/dfdy/log2!
                tc = tex.sample(samp_aniso, uv, min_lod_clamp(min_valid_lod));
            } else {
                float2 uv_samp = float2(wms == 1u ? clamp(uv.x, 0.5f * u.inv_tex_size.x, 1.0f - 0.5f * u.inv_tex_size.x) : uv.x,
                                        wmt == 1u ? clamp(uv.y, 0.5f * u.inv_tex_size.y, 1.0f - 0.5f * u.inv_tex_size.y) : uv.y);
                uv_samp *= u.rt_uv_scale;
                if (UseExplicitGrad) {
                    tc = tex.sample(samp_aniso, uv_samp, gradient2d(gx * u.rt_uv_scale, gy * u.rt_uv_scale), min_lod_clamp(min_valid_lod));
                } else {
                    tc = tex.sample(samp_aniso, uv_samp, min_lod_clamp(min_valid_lod));
                }
            }
        } else if (rtt_clut_mode != 0u) {
            // PSMT8H / PSMT4HL / PSMT4HH sampling directly from a live R8 sidecar (zero blit!)
            // or GPU Render Target's alpha channel through a 256x1 RGBA8 CLUT texture.
            float2 uv_samp = float2(ps2_wrap_axis(uv.x, u.tex_size.x, u.inv_tex_size.x, wms, u.region_u),
                                    ps2_wrap_axis(uv.y, u.tex_size.y, u.inv_tex_size.y, wmt, u.region_v));
            uv_samp *= u.rt_uv_scale;
            half4 raw_s = tex.sample(samp_near, uv_samp, level(0.0f));
            half raw_idx = ((u.flags & F_RTT_CLUT_R8) != 0u) ? raw_s.r : raw_s.a;
            uint a8 = uint(clamp(rint(raw_idx * 255.0h), 0.0h, 255.0h));
            uint idx = (rtt_clut_mode == 1u) ? a8 : ((rtt_clut_mode == 2u) ? (a8 & 0x0Fu) : ((a8 >> 4u) & 0x0Fu));
            tc = clut_tex.read(uint2(idx, 0u));
        } else {
            bool use_linear = false;
            float pk_lod = ps2_compute_lod(u, q, use_linear);
            bool hw_wrap_ok = use_linear && (wms < 2u) && (wmt < 2u) &&
                              (u.rt_uv_scale.x == 1.0f) && (u.rt_uv_scale.y == 1.0f);
            float2 uv_samp = hw_wrap_ok
                ? uv
                : (float2(ps2_wrap_axis(uv.x, u.tex_size.x, u.inv_tex_size.x, wms, u.region_u),
                          ps2_wrap_axis(uv.y, u.tex_size.y, u.inv_tex_size.y, wmt, u.region_v)) * u.rt_uv_scale);
            float eff_lod = 0.0f;
            if (mxl > 0u && mmin >= 2u) {
                float min_valid_lod = clamp(float((u.flags >> 17u) & 7u), 0.0f, float(mxl));
                eff_lod = clamp(pk_lod - log2(max(u.rt_scale, 1.0f)), min_valid_lod, float(mxl));
            }
            if (use_linear) {
                tc = tex.sample(samp_lin, uv_samp, level(eff_lod));
            } else {
                tc = tex.sample(samp_near, uv_samp, level(floor(eff_lod + 0.5f)));
            }
        }

        half4 t255 = rint(tc * 255.0h);
        uint tfx = u.modes & 3u;
        bool tcc = (u.flags & F_TCC) != 0u;
        half4 out_c;

        if (tfx == 0u) {
            // MODULATE: (Tex * Vert) >> 7 (0x80 = 1.0x, 0xFF = ~2.0x overbright)
            out_c.rgb = clamp((t255.rgb * col.rgb) * (1.0h / 128.0h), 0.0h, 255.0h);
            out_c.a   = tcc ? clamp((t255.a * col.a) * (1.0h / 128.0h), 0.0h, 255.0h) : col.a;
        } else if (tfx == 1u) {
            // DECAL
            out_c.rgb = t255.rgb;
            out_c.a   = tcc ? t255.a : col.a;
        } else if (tfx == 2u) {
            // HIGHLIGHT
            out_c.rgb = clamp((t255.rgb * col.rgb) * (1.0h / 128.0h) + col.aaa, 0.0h, 255.0h);
            out_c.a   = tcc ? clamp(col.a + t255.a, 0.0h, 255.0h) : col.a;
        } else {
            // HIGHLIGHT2
            out_c.rgb = clamp((t255.rgb * col.rgb) * (1.0h / 128.0h) + col.aaa, 0.0h, 255.0h);
            out_c.a   = tcc ? t255.a : col.a;
        }
        col = out_c;
    }

    // PS2 Fog (FGE): mix(FOGCOL, RGB, fog_f)
    if ((u.flags & F_FGE) != 0u) {
        half f = clamp(in.fog, 0.0h, 1.0h);
        half3 fog_rgb = half3(u.fog_color.rgb) * 255.0h;
        col.rgb = mix(fog_rgb, col.rgb, f);
    }

    // SCANMSK odd/even scanline discard (placed after tex.sample so HW implicit derivatives stay 100% quad-uniform!)
    if (CheckDiscard) {
        uint scanmsk = (u.modes >> 11u) & 3u;
        if (scanmsk >= 2u) {
            uint gs_y = uint(in.pos.y / max(u.rt_scale, 1.0f));
            if ((scanmsk == 2u && (gs_y & 1u) == 0u) || (scanmsk == 3u && (gs_y & 1u) != 0u)) {
                do_discard = true;
                return half4(0.0h);
            }
        }
    }

    // PS2 Alpha Test (ATE) - completely stripped on Early-Z non-discard fast paths!
    if (CheckDiscard && (u.flags & F_ATE) != 0u) {
        uint atst  = (u.modes >> 6u) & 7u;
        uint afail = (u.modes >> 9u) & 3u;
        uint aref  = (u.modes >> 22u) & 0xFFu;
        uint av    = uint(clamp(rint(col.a), 0.0h, 255.0h));
        bool pass  = false;
        switch (atst) {
            case 0u: pass = false; break;
            case 1u: pass = true; break;
            case 2u: pass = av < aref; break;
            case 3u: pass = av <= aref; break;
            case 4u: pass = av == aref; break;
            case 5u: pass = av >= aref; break;
            case 6u: pass = av > aref; break;
            default: pass = av != aref; break;
        }
        if (!pass) {
            if (afail == 0u) {
                do_discard = true; // KEEP (neither FB nor Z written)
                return half4(0.0h);
            } else if (afail == 1u) {
                // FB_ONLY: color RGB+A written; Z write suppressed via host 2-pass color/Z split
            } else if (afail == 2u) {
                write_rgb   = false; // ZB_ONLY (color kept as dst, Z still written)
                write_alpha = false;
            } else if (afail == 3u) {
                write_alpha = false; // RGB_ONLY (RGB written, A preserved; Z suppressed via host 2-pass split)
            }
        }
    }

    return col;
}

// Apply exact PS2 Tile-SRAM programmable blending: ((A - B) * C) / 128 + D
static inline half4 gs_apply_ps2_blend(
    half4         src255,
    half4         dst_norm,
    GsDrawUniform u,
    bool          write_rgb,
    bool          write_alpha
) {
    half4 dst255 = rint(dst_norm * 255.0h);
    half4 out255 = dst255;

    if (write_rgb) {
        half3 rgb = src255.rgb;
        bool do_blend = ((u.flags & F_ABE) != 0u) &&
                        (((u.flags & F_PABE) == 0u) || (src255.a >= 128.0h));
        if (do_blend) {
            uint ba  = u.blend & 3u;
            uint bb  = (u.blend >> 2u) & 3u;
            uint bc  = (u.blend >> 4u) & 3u;
            uint bd  = (u.blend >> 6u) & 3u;
            half fix = half((u.blend >> 8u) & 0xFFu);

            half3 a_val = (ba == 0u) ? src255.rgb : ((ba == 1u) ? dst255.rgb : half3(0.0h));
            half3 b_val = (bb == 0u) ? src255.rgb : ((bb == 1u) ? dst255.rgb : half3(0.0h));
            half  c_val = (bc == 0u) ? src255.a   : ((bc == 1u) ? dst255.a   : fix);
            half3 d_val = (bd == 0u) ? src255.rgb : ((bd == 1u) ? dst255.rgb : half3(0.0h));

            rgb = ((a_val - b_val) * c_val) * (1.0h / 128.0h) + d_val;
            if ((u.flags & F_COLCLAMP) != 0u) {
                rgb = clamp(rgb, 0.0h, 255.0h);
            } else {
                rgb = fmod(fmod(rgb, 256.0h) + 256.0h, 256.0h);
            }
        }
        out255.rgb = rgb;
    }

    if (write_alpha) {
        half a = src255.a;
        if ((u.flags & F_FBA) != 0u && a < 128.0h) a += 128.0h;
        out255.a = clamp(a, 0.0h, 255.0h);
    }

    // Channel-level FBMSK support (exact byte-masking; bit-masking via integer ops if non-byte)
    if (u.fbmsk != 0u) {
        uint4 s_u = uint4(clamp(rint(out255), 0.0h, 255.0h));
        uint4 d_u = uint4(clamp(rint(dst255), 0.0h, 255.0h));
        uint4 m_u = uint4(u.fbmsk & 0xFFu, (u.fbmsk >> 8u) & 0xFFu,
                          (u.fbmsk >> 16u) & 0xFFu, (u.fbmsk >> 24u) & 0xFFu);
        uint4 res = (s_u & ~m_u) | (d_u & m_u);
        out255 = half4(res);
    }

    return out255 * (1.0h / 255.0h);
}

// Fast-Path #1: Opaque unblended, no discard -> Apple Silicon Early-Z + TBDR HSR!
[[early_fragment_tests]]
fragment half4 gs_fs_opaque(
    GsVOut                      in        [[stage_in]],
    constant GsDrawUniform*     draws     [[buffer(1)]],
    texture2d<half>             tex       [[texture(0)]],
    texture2d<half>             clut_tex  [[texture(1)]],
    sampler                     samp_aniso [[sampler(0)]],
    sampler                     samp_lin  [[sampler(1)]],
    sampler                     samp_near [[sampler(2)]]
) {
    GsDrawUniform u = draws[in.draw_idx];
    float2 uv, gx, gy;
    float q;
    gs_prep_uv_grad<false>(in, u, uv, q, gx, gy);
    bool disc = false, wr_rgb = true, wr_a = true;
    half4 c = gs_shade_core<false, false>(in, u, tex, clut_tex, samp_aniso, samp_lin, samp_near, uv, q, gx, gy, disc, wr_rgb, wr_a);
    if ((u.flags & F_FBA) != 0u && c.a < 128.0h) c.a += 128.0h;
    return clamp(c, 0.0h, 255.0h) * (1.0h / 255.0h);
}

// Fast-Path #14: Ultra-lean Specialized 3D Opaque MODULATE + HW Aniso (Early-Z HSR, minimal VGPRs for 4K!)
[[early_fragment_tests]]
fragment half4 gs_fs_opaque_3d_mod(
    GsVOut                      in         [[stage_in]],
    constant GsDrawUniform*     draws      [[buffer(1)]],
    texture2d<half>             tex        [[texture(0)]],
    texture2d<half>             clut_tex   [[texture(1)]],
    sampler                     samp_aniso [[sampler(0)]],
    sampler                     samp_lin   [[sampler(1)]],
    sampler                     samp_near  [[sampler(2)]]
) {
    GsDrawUniform u = draws[in.draw_idx];
    float q = (in.stq.z == 0.0f) ? 1.0f : in.stq.z;
    float2 uv = in.stq.xy / q;
    float mxl = float((u.modes >> 13u) & 7u);
    float min_valid_lod = min(float((u.flags >> 17u) & 7u), mxl);
    half4 tc = tex.sample(samp_aniso, uv, min_lod_clamp(min_valid_lod));
    half4 col = clamp(in.color, 0.0h, 255.0h);
    half4 t255 = rint(tc * 255.0h);
    half3 rgb = clamp((t255.rgb * col.rgb) * (1.0h / 128.0h), 0.0h, 255.0h);
    half  a   = ((u.flags & F_TCC) != 0u) ? clamp((t255.a * col.a) * (1.0h / 128.0h), 0.0h, 255.0h) : col.a;
    if ((u.flags & F_FGE) != 0u) {
        rgb = mix(half3(u.fog_color.rgb) * 255.0h, rgb, clamp(in.fog, 0.0h, 1.0h));
    }
    if ((u.flags & F_FBA) != 0u && a < 128.0h) a += 128.0h;
    return half4(rgb, clamp(a, 0.0h, 255.0h)) * (1.0h / 255.0h);
}

// Fast-Path #2: Opaque with Alpha-Test / Scanmask (Late-Z with discard, no Tile read)
fragment half4 gs_fs_atest(
    GsVOut                      in        [[stage_in]],
    constant GsDrawUniform*     draws     [[buffer(1)]],
    texture2d<half>             tex       [[texture(0)]],
    texture2d<half>             clut_tex  [[texture(1)]],
    sampler                     samp_aniso [[sampler(0)]],
    sampler                     samp_lin  [[sampler(1)]],
    sampler                     samp_near [[sampler(2)]]
) {
    GsDrawUniform u = draws[in.draw_idx];
    float2 uv, gx, gy;
    float q;
    gs_prep_uv_grad<false>(in, u, uv, q, gx, gy);
    bool disc = false, wr_rgb = true, wr_a = true;
    half4 c = gs_shade_core<true, false>(in, u, tex, clut_tex, samp_aniso, samp_lin, samp_near, uv, q, gx, gy, disc, wr_rgb, wr_a);
    if (disc) discard_fragment();
    if ((u.flags & F_FBA) != 0u && c.a < 128.0h) c.a += 128.0h;
    return clamp(c, 0.0h, 255.0h) * (1.0h / 255.0h);
}

// Path #3: Exact PS2 Programmable Blend + DATE + FBMSK + ZB_ONLY/RGB_ONLY in Apple Silicon Tile SRAM!
fragment half4 gs_fs_prog_blend(
    GsVOut                      in        [[stage_in]],
    half4                       dst       [[color(0)]],
    constant GsDrawUniform*     draws     [[buffer(1)]],
    texture2d<half>             tex       [[texture(0)]],
    texture2d<half>             clut_tex  [[texture(1)]],
    sampler                     samp_aniso [[sampler(0)]],
    sampler                     samp_lin  [[sampler(1)]],
    sampler                     samp_near [[sampler(2)]]
) {
    GsDrawUniform u = draws[in.draw_idx];
    float2 uv, gx, gy;
    float q;
    gs_prep_uv_grad<true>(in, u, uv, q, gx, gy);
    if ((u.flags & F_DATE) != 0u) {
        uint da = uint(rint(dst.a * 255.0h));
        bool datm = (u.flags & F_DATM) != 0u;
        if (((da & 0x80u) != 0u) != datm) {
            discard_fragment();
        }
    }
    bool disc = false, wr_rgb = true, wr_a = true;
    half4 c = gs_shade_core<true, true>(in, u, tex, clut_tex, samp_aniso, samp_lin, samp_near, uv, q, gx, gy, disc, wr_rgb, wr_a);
    if (disc) discard_fragment();
    return gs_apply_ps2_blend(c, dst, u, wr_rgb, wr_a);
}

// Path #3b: Early-Z Tile-SRAM Programmable Blend (no DATE/ATE/SCANMSK discard -> Apple Silicon Early-Z HSR!)
[[early_fragment_tests]]
fragment half4 gs_fs_prog_blend_earlyz(
    GsVOut                      in        [[stage_in]],
    half4                       dst       [[color(0)]],
    constant GsDrawUniform*     draws     [[buffer(1)]],
    texture2d<half>             tex       [[texture(0)]],
    texture2d<half>             clut_tex  [[texture(1)]],
    sampler                     samp_aniso [[sampler(0)]],
    sampler                     samp_lin  [[sampler(1)]],
    sampler                     samp_near [[sampler(2)]]
) {
    GsDrawUniform u = draws[in.draw_idx];
    float2 uv, gx, gy;
    float q;
    gs_prep_uv_grad<false>(in, u, uv, q, gx, gy);
    bool disc = false, wr_rgb = true, wr_a = true;
    half4 c = gs_shade_core<false, false>(in, u, tex, clut_tex, samp_aniso, samp_lin, samp_near, uv, q, gx, gy, disc, wr_rgb, wr_a);
    return gs_apply_ps2_blend(c, dst, u, wr_rgb, wr_a);
}

// Fast-Path #4/#5: Hardware Fixed-Function Additive/Subtractive Blend (ZERO Tile-SRAM interlock!)
// Exact for A=Cs,B=0,C=As/FIX,D=Cd (Add) and A=0,B=Cs,C=As/FIX,D=Cd (RevSub) across ALL C in [0..255].
[[early_fragment_tests]]
fragment half4 gs_fs_hw_add(
    GsVOut                      in        [[stage_in]],
    constant GsDrawUniform*     draws     [[buffer(1)]],
    texture2d<half>             tex       [[texture(0)]],
    texture2d<half>             clut_tex  [[texture(1)]],
    sampler                     samp_aniso [[sampler(0)]],
    sampler                     samp_lin  [[sampler(1)]],
    sampler                     samp_near [[sampler(2)]]
) {
    GsDrawUniform u = draws[in.draw_idx];
    float2 uv, gx, gy;
    float q;
    gs_prep_uv_grad<false>(in, u, uv, q, gx, gy);
    bool disc = false, wr_rgb = true, wr_a = true;
    half4 c = gs_shade_core<false, false>(in, u, tex, clut_tex, samp_aniso, samp_lin, samp_near, uv, q, gx, gy, disc, wr_rgb, wr_a);
    half c_fac = (((u.blend >> 4u) & 3u) == 0u) ? c.a : half((u.blend >> 8u) & 0xFFu);
    half3 premul = clamp((c.rgb * c_fac) * (1.0h / 128.0h), 0.0h, 255.0h);
    half out_a = ((u.flags & F_FBA) != 0u && c.a < 128.0h) ? (c.a + 128.0h) : c.a;
    return half4(premul, clamp(out_a, 0.0h, 255.0h)) * (1.0h / 255.0h);
}

fragment half4 gs_fs_hw_add_atest(
    GsVOut                      in        [[stage_in]],
    constant GsDrawUniform*     draws     [[buffer(1)]],
    texture2d<half>             tex       [[texture(0)]],
    texture2d<half>             clut_tex  [[texture(1)]],
    sampler                     samp_aniso [[sampler(0)]],
    sampler                     samp_lin  [[sampler(1)]],
    sampler                     samp_near [[sampler(2)]]
) {
    GsDrawUniform u = draws[in.draw_idx];
    float2 uv, gx, gy;
    float q;
    gs_prep_uv_grad<false>(in, u, uv, q, gx, gy);
    bool disc = false, wr_rgb = true, wr_a = true;
    half4 c = gs_shade_core<true, false>(in, u, tex, clut_tex, samp_aniso, samp_lin, samp_near, uv, q, gx, gy, disc, wr_rgb, wr_a);
    if (disc) discard_fragment();
    half c_fac = (((u.blend >> 4u) & 3u) == 0u) ? c.a : half((u.blend >> 8u) & 0xFFu);
    half3 premul = clamp((c.rgb * c_fac) * (1.0h / 128.0h), 0.0h, 255.0h);
    half out_a = ((u.flags & F_FBA) != 0u && c.a < 128.0h) ? (c.a + 128.0h) : c.a;
    return half4(premul, clamp(out_a, 0.0h, 255.0h)) * (1.0h / 255.0h);
}

// Fast-Path #6/#7/#10/#11: Dual-Source Hardware Alpha & RevSub-Scale Blend (ZERO Tile-SRAM interlock!)
// Exact for A=Cs,B=Cd,C=As/FIX,D=Cd AND A=Cd,B=Cs,C=As/FIX,D=0 when C <= 0x80!
struct GsDualOut {
    half4 col0 [[color(0), index(0)]];
    half4 col1 [[color(0), index(1)]];
};

[[early_fragment_tests]]
fragment GsDualOut gs_fs_hw_alpha(
    GsVOut                      in        [[stage_in]],
    constant GsDrawUniform*     draws     [[buffer(1)]],
    texture2d<half>             tex       [[texture(0)]],
    texture2d<half>             clut_tex  [[texture(1)]],
    sampler                     samp_aniso [[sampler(0)]],
    sampler                     samp_lin  [[sampler(1)]],
    sampler                     samp_near [[sampler(2)]]
) {
    GsDrawUniform u = draws[in.draw_idx];
    float2 uv, gx, gy;
    float q;
    gs_prep_uv_grad<false>(in, u, uv, q, gx, gy);
    bool disc = false, wr_rgb = true, wr_a = true;
    half4 c = gs_shade_core<false, false>(in, u, tex, clut_tex, samp_aniso, samp_lin, samp_near, uv, q, gx, gy, disc, wr_rgb, wr_a);
    half c_fac = (((u.blend >> 4u) & 3u) == 0u) ? c.a : half((u.blend >> 8u) & 0xFFu);
    half blend_a = clamp(c_fac * (1.0h / 128.0h), 0.0h, 1.0h);
    half out_a = ((u.flags & F_FBA) != 0u && c.a < 128.0h) ? (c.a + 128.0h) : c.a;
    GsDualOut out;
    out.col0 = half4(clamp(c.rgb, 0.0h, 255.0h), clamp(out_a, 0.0h, 255.0h)) * (1.0h / 255.0h);
    out.col1 = half4(0.0h, 0.0h, 0.0h, blend_a);
    return out;
}

fragment GsDualOut gs_fs_hw_alpha_atest(
    GsVOut                      in        [[stage_in]],
    constant GsDrawUniform*     draws     [[buffer(1)]],
    texture2d<half>             tex       [[texture(0)]],
    texture2d<half>             clut_tex  [[texture(1)]],
    sampler                     samp_aniso [[sampler(0)]],
    sampler                     samp_lin  [[sampler(1)]],
    sampler                     samp_near [[sampler(2)]]
) {
    GsDrawUniform u = draws[in.draw_idx];
    float2 uv, gx, gy;
    float q;
    gs_prep_uv_grad<false>(in, u, uv, q, gx, gy);
    bool disc = false, wr_rgb = true, wr_a = true;
    half4 c = gs_shade_core<true, false>(in, u, tex, clut_tex, samp_aniso, samp_lin, samp_near, uv, q, gx, gy, disc, wr_rgb, wr_a);
    if (disc) discard_fragment();
    half c_fac = (((u.blend >> 4u) & 3u) == 0u) ? c.a : half((u.blend >> 8u) & 0xFFu);
    half blend_a = clamp(c_fac * (1.0h / 128.0h), 0.0h, 1.0h);
    half out_a = ((u.flags & F_FBA) != 0u && c.a < 128.0h) ? (c.a + 128.0h) : c.a;
    GsDualOut out;
    out.col0 = half4(clamp(c.rgb, 0.0h, 255.0h), clamp(out_a, 0.0h, 255.0h)) * (1.0h / 255.0h);
    out.col1 = half4(0.0h, 0.0h, 0.0h, blend_a);
    return out;
}

// Shared direct-depth helper for Fused Pass 4+5 Depth-Fog (PSO #12 HW Alpha & PSO #13 Tile-SRAM Prog):
//   Reads FP32 Depth32Float via ztex.read(), executes exact Reverse-Z ZTST in register,
//   extracts (Z_int >> shift) & 0xFF, and indexes the 256x1 fog CLUT with ZERO Pass 4 / ZERO R8 sidecar!
//   When u.blend bit 25 (mirror_alpha) is set, also returns screen-pixel a8_screen so the fused pass
//   writes exact Z[15:8] into RT.a for BOTH near and far pixels (eliminating pso_depth_to_alpha too!).
static inline half4 gs_depth_fog_sample_core(
    GsVOut           in,
    GsDrawUniform    u,
    texture2d<float> ztex,
    texture2d<half>  clut_tex,
    thread bool&     do_discard,
    thread bool&     write_rgb,
    thread bool&     write_alpha,
    thread uint&     out_a8_screen
) {
    do_discard    = false;
    write_rgb     = true;
    write_alpha   = true;
    out_a8_screen = 0u;

    uint d2a_shift = (u.blend >> 16u) & 31u;
    uint zpsm_code = (u.blend >> 21u) & 3u;
    uint ztst      = (u.blend >> 23u) & 3u;
    bool mirror_a  = ((u.blend >> 25u) & 1u) != 0u;
    float z_max    = (zpsm_code == 0u) ? 16777215.0f : ((zpsm_code == 1u) ? 65535.0f : 4294967295.0f);

    uint2 zdim   = uint2(ztex.get_width(), ztex.get_height());
    uint2 zcoord = min(uint2(in.pos.xy), zdim - uint2(1u));
    float d_screen = ztex.read(zcoord).r;
    bool z_pass = true;
    if (ztst == 0u) {
        z_pass = false;
    } else if (ztst == 2u) {
        z_pass = (in.pos.z >= d_screen);
    } else if (ztst == 3u) {
        z_pass = (in.pos.z > d_screen);
    }
    if (!z_pass) {
        if (mirror_a) {
            uint z_int_scr = uint(clamp(rint(d_screen * z_max), 0.0f, z_max));
            out_a8_screen = (z_int_scr >> d2a_shift) & 0xFFu;
        }
        do_discard = true;
        return half4(0.0h);
    }

    uint z_int_scr = uint(clamp(rint(d_screen * z_max), 0.0f, z_max));
    out_a8_screen  = (z_int_scr >> d2a_shift) & 0xFFu;

    uint a8 = out_a8_screen;
    if (((u.blend >> 26u) & 1u) == 0u) {
        bool fst = (u.flags & F_FST) != 0u;
        float q  = (fst || in.stq.z == 0.0f) ? 1.0f : in.stq.z;
        float2 uv = fst ? (in.uv * u.inv_tex_size) : (in.stq.xy / q);
        if ((u.flags & F_CLAMP_SPRITE_UV) != 0u) {
            uv = clamp(uv, u.uv_clamp_min, u.uv_clamp_max);
        }
        uint wms = (u.modes >> 2u) & 3u;
        uint wmt = (u.modes >> 4u) & 3u;
        float2 uv_samp = float2(ps2_wrap_axis(uv.x, u.tex_size.x, u.inv_tex_size.x, wms, u.region_u),
                                ps2_wrap_axis(uv.y, u.tex_size.y, u.inv_tex_size.y, wmt, u.region_v)) * u.rt_uv_scale;
        uint2 scoord = min(uint2(floor(clamp(uv_samp, 0.0f, 0.999999f) * float2(zdim))), zdim - uint2(1u));
        if (any(scoord != zcoord)) {
            float d_val = ztex.read(scoord).r;
            uint z_int = uint(clamp(rint(d_val * z_max), 0.0f, z_max));
            a8 = (z_int >> d2a_shift) & 0xFFu;
        }
    }
    uint rtt_clut_mode = (u.modes >> 30u) & 3u;
    uint idx = (rtt_clut_mode == 1u) ? a8 : ((rtt_clut_mode == 2u) ? (a8 & 0x0Fu) : ((a8 >> 4u) & 0x0Fu));
    half4 t255 = rint(clut_tex.read(uint2(idx, 0u)) * 255.0h);

    half4 col = clamp(in.color, 0.0h, 255.0h);
    uint tfx = u.modes & 3u;
    bool tcc = (u.flags & F_TCC) != 0u;
    half4 c;
    if (tfx == 0u) {
        c.rgb = clamp((t255.rgb * col.rgb) * (1.0h / 128.0h), 0.0h, 255.0h);
        c.a   = tcc ? clamp((t255.a * col.a) * (1.0h / 128.0h), 0.0h, 255.0h) : col.a;
    } else if (tfx == 1u) {
        c.rgb = t255.rgb;
        c.a   = tcc ? t255.a : col.a;
    } else if (tfx == 2u) {
        c.rgb = clamp((t255.rgb * col.rgb) * (1.0h / 128.0h) + col.aaa, 0.0h, 255.0h);
        c.a   = tcc ? clamp(col.a + t255.a, 0.0h, 255.0h) : col.a;
    } else {
        c.rgb = clamp((t255.rgb * col.rgb) * (1.0h / 128.0h) + col.aaa, 0.0h, 255.0h);
        c.a   = tcc ? t255.a : col.a;
    }
    if ((u.flags & F_FGE) != 0u) {
        half f = clamp(in.fog, 0.0h, 1.0h);
        c.rgb = mix(half3(u.fog_color.rgb) * 255.0h, c.rgb, f);
    }
    if ((u.flags & F_ATE) != 0u) {
        uint atst  = (u.modes >> 6u) & 7u;
        uint afail = (u.modes >> 9u) & 3u;
        uint aref  = (u.modes >> 22u) & 0xFFu;
        uint av    = uint(clamp(rint(c.a), 0.0h, 255.0h));
        bool pass  = false;
        switch (atst) {
            case 0u: pass = false; break;
            case 1u: pass = true; break;
            case 2u: pass = av < aref; break;
            case 3u: pass = av <= aref; break;
            case 4u: pass = av == aref; break;
            case 5u: pass = av >= aref; break;
            case 6u: pass = av > aref; break;
            default: pass = av != aref; break;
        }
        if (!pass) {
            if (afail == 0u) {
                do_discard = true;
                return half4(0.0h);
            } else if (afail == 1u) {
                // FB_ONLY: color RGB+A written; Z suppressed by host pass
            } else if (afail == 2u) {
                write_rgb   = false;
                write_alpha = false;
            } else if (afail == 3u) {
                write_alpha = false;
            }
        }
    }
    return c;
}

// Fast-Path #12: Fused Direct Depth-Fog Dual-Source HW Alpha (ZERO Pass 4, ZERO R8, ZERO depthAttachment!)
//   When u.blend bit 25 (mirror_alpha) is set (wm_idx=0), also writes exact Z[15:8] into RT.a for
//   both near (col1.a=0 -> dst.rgb untouched) and far pixels, eliminating pso_depth_to_alpha completely!
fragment GsDualOut gs_fs_depth_fog_hw_alpha(
    GsVOut                      in         [[stage_in]],
    constant GsDrawUniform*     draws      [[buffer(1)]],
    texture2d<float>            ztex       [[texture(0)]],
    texture2d<half>             clut_tex   [[texture(1)]],
    sampler                     samp_aniso [[sampler(0)]],
    sampler                     samp_lin   [[sampler(1)]],
    sampler                     samp_near  [[sampler(2)]]
) {
    GsDrawUniform u = draws[in.draw_idx];
    bool mirror_a = ((u.blend >> 25u) & 1u) != 0u;
    bool disc = false, wr_rgb = true, wr_a = true;
    uint a8_scr = 0u;
    half4 c = gs_depth_fog_sample_core(in, u, ztex, clut_tex, disc, wr_rgb, wr_a, a8_scr);
    if (disc) {
        if (!mirror_a) discard_fragment();
        GsDualOut out;
        out.col0 = half4(0.0h, 0.0h, 0.0h, half(a8_scr) * (1.0h / 255.0h));
        out.col1 = half4(0.0h, 0.0h, 0.0h, 0.0h);
        return out;
    }
    half c_fac = (((u.blend >> 4u) & 3u) == 0u) ? c.a : half((u.blend >> 8u) & 0xFFu);
    half blend_a = clamp(c_fac * (1.0h / 128.0h), 0.0h, 1.0h);
    half out_a = mirror_a ? half(a8_scr)
                          : (((u.flags & F_FBA) != 0u && c.a < 128.0h) ? (c.a + 128.0h) : c.a);
    GsDualOut out;
    out.col0 = half4(clamp(c.rgb, 0.0h, 255.0h), clamp(out_a, 0.0h, 255.0h)) * (1.0h / 255.0h);
    out.col1 = half4(0.0h, 0.0h, 0.0h, blend_a);
    return out;
}

// Fast-Path #13: Fused Direct Depth-Fog Tile-SRAM Programmable Blend (supports alpha > 0x80, PABE, arbitrary ALPHA/FBMSK!)
fragment half4 gs_fs_depth_fog_prog(
    GsVOut                      in         [[stage_in]],
    half4                       dst        [[color(0)]],
    constant GsDrawUniform*     draws      [[buffer(1)]],
    texture2d<float>            ztex       [[texture(0)]],
    texture2d<half>             clut_tex   [[texture(1)]],
    sampler                     samp_aniso [[sampler(0)]],
    sampler                     samp_lin   [[sampler(1)]],
    sampler                     samp_near  [[sampler(2)]]
) {
    GsDrawUniform u = draws[in.draw_idx];
    bool mirror_a = ((u.blend >> 25u) & 1u) != 0u;
    bool disc = false, wr_rgb = true, wr_a = true;
    uint a8_scr = 0u;
    half4 c = gs_depth_fog_sample_core(in, u, ztex, clut_tex, disc, wr_rgb, wr_a, a8_scr);
    if (disc) {
        if (!mirror_a) discard_fragment();
        return half4(dst.rgb, half(a8_scr) * (1.0h / 255.0h));
    }
    half4 dst_in = mirror_a ? half4(dst.rgb, half(a8_scr) * (1.0h / 255.0h)) : dst;
    return gs_apply_ps2_blend(c, dst_in, u, wr_rgb, wr_a);
}

// ============================================================================
// In-Tile Fused Pass 3 (3D) + Pass 5 (Depth-Fog) MRT Shaders (Apple Silicon TBDR)
//   color(0) = RGBA8Unorm framebuffer, color(1) = MTLStorageModeMemoryless R32Float tile Z!
//   Eliminates 100-133 MB/frame of 4K Pass 3->5 DRAM color+depth store/reload!
// ============================================================================

struct GsMrtOut {
    half4 col0   [[color(0)]];
    float z_tile [[color(1)]];
};

[[early_fragment_tests]]
fragment GsMrtOut gs_fs_opaque_mrt(
    GsVOut                      in         [[stage_in]],
    constant GsDrawUniform*     draws      [[buffer(1)]],
    texture2d<half>             tex        [[texture(0)]],
    texture2d<half>             clut_tex   [[texture(1)]],
    sampler                     samp_aniso [[sampler(0)]],
    sampler                     samp_lin   [[sampler(1)]],
    sampler                     samp_near  [[sampler(2)]]
) {
    GsDrawUniform u = draws[in.draw_idx];
    float2 uv, gx, gy;
    float q;
    gs_prep_uv_grad<false>(in, u, uv, q, gx, gy);
    bool disc = false, wr_rgb = true, wr_a = true;
    half4 c = gs_shade_core<false, false>(in, u, tex, clut_tex, samp_aniso, samp_lin, samp_near, uv, q, gx, gy, disc, wr_rgb, wr_a);
    if ((u.flags & F_FBA) != 0u && c.a < 128.0h) c.a += 128.0h;
    return GsMrtOut{clamp(c, 0.0h, 255.0h) * (1.0h / 255.0h), in.pos.z};
}

[[early_fragment_tests]]
fragment GsMrtOut gs_fs_opaque_3d_mod_mrt(
    GsVOut                      in         [[stage_in]],
    constant GsDrawUniform*     draws      [[buffer(1)]],
    texture2d<half>             tex        [[texture(0)]],
    texture2d<half>             clut_tex   [[texture(1)]],
    sampler                     samp_aniso [[sampler(0)]],
    sampler                     samp_lin   [[sampler(1)]],
    sampler                     samp_near  [[sampler(2)]]
) {
    GsDrawUniform u = draws[in.draw_idx];
    float q = (in.stq.z == 0.0f) ? 1.0f : in.stq.z;
    float2 uv = in.stq.xy / q;
    float mxl = float((u.modes >> 13u) & 7u);
    float min_valid_lod = min(float((u.flags >> 17u) & 7u), mxl);
    half4 tc = tex.sample(samp_aniso, uv, min_lod_clamp(min_valid_lod));
    half4 col = clamp(in.color, 0.0h, 255.0h);
    half4 t255 = rint(tc * 255.0h);
    half3 rgb = clamp((t255.rgb * col.rgb) * (1.0h / 128.0h), 0.0h, 255.0h);
    half  a   = ((u.flags & F_TCC) != 0u) ? clamp((t255.a * col.a) * (1.0h / 128.0h), 0.0h, 255.0h) : col.a;
    if ((u.flags & F_FGE) != 0u) {
        rgb = mix(half3(u.fog_color.rgb) * 255.0h, rgb, clamp(in.fog, 0.0h, 1.0h));
    }
    if ((u.flags & F_FBA) != 0u && a < 128.0h) a += 128.0h;
    return GsMrtOut{half4(rgb, clamp(a, 0.0h, 255.0h)) * (1.0h / 255.0h), in.pos.z};
}

fragment GsMrtOut gs_fs_atest_mrt(
    GsVOut                      in         [[stage_in]],
    constant GsDrawUniform*     draws      [[buffer(1)]],
    texture2d<half>             tex        [[texture(0)]],
    texture2d<half>             clut_tex   [[texture(1)]],
    sampler                     samp_aniso [[sampler(0)]],
    sampler                     samp_lin   [[sampler(1)]],
    sampler                     samp_near  [[sampler(2)]]
) {
    GsDrawUniform u = draws[in.draw_idx];
    float2 uv, gx, gy;
    float q;
    gs_prep_uv_grad<false>(in, u, uv, q, gx, gy);
    bool disc = false, wr_rgb = true, wr_a = true;
    half4 c = gs_shade_core<true, false>(in, u, tex, clut_tex, samp_aniso, samp_lin, samp_near, uv, q, gx, gy, disc, wr_rgb, wr_a);
    if (disc) discard_fragment();
    if ((u.flags & F_FBA) != 0u && c.a < 128.0h) c.a += 128.0h;
    return GsMrtOut{clamp(c, 0.0h, 255.0h) * (1.0h / 255.0h), in.pos.z};
}

fragment GsMrtOut gs_fs_prog_blend_mrt(
    GsVOut                      in         [[stage_in]],
    half4                       dst        [[color(0)]],
    constant GsDrawUniform*     draws      [[buffer(1)]],
    texture2d<half>             tex        [[texture(0)]],
    texture2d<half>             clut_tex   [[texture(1)]],
    sampler                     samp_aniso [[sampler(0)]],
    sampler                     samp_lin   [[sampler(1)]],
    sampler                     samp_near  [[sampler(2)]]
) {
    GsDrawUniform u = draws[in.draw_idx];
    float2 uv, gx, gy;
    float q;
    gs_prep_uv_grad<true>(in, u, uv, q, gx, gy);
    if ((u.flags & F_DATE) != 0u) {
        uint da = uint(rint(dst.a * 255.0h));
        bool datm = (u.flags & F_DATM) != 0u;
        if (((da & 0x80u) != 0u) != datm) {
            discard_fragment();
        }
    }
    bool disc = false, wr_rgb = true, wr_a = true;
    half4 c = gs_shade_core<true, true>(in, u, tex, clut_tex, samp_aniso, samp_lin, samp_near, uv, q, gx, gy, disc, wr_rgb, wr_a);
    if (disc) discard_fragment();
    return GsMrtOut{gs_apply_ps2_blend(c, dst, u, wr_rgb, wr_a), in.pos.z};
}

[[early_fragment_tests]]
fragment GsMrtOut gs_fs_prog_blend_earlyz_mrt(
    GsVOut                      in         [[stage_in]],
    half4                       dst        [[color(0)]],
    constant GsDrawUniform*     draws      [[buffer(1)]],
    texture2d<half>             tex        [[texture(0)]],
    texture2d<half>             clut_tex   [[texture(1)]],
    sampler                     samp_aniso [[sampler(0)]],
    sampler                     samp_lin   [[sampler(1)]],
    sampler                     samp_near  [[sampler(2)]]
) {
    GsDrawUniform u = draws[in.draw_idx];
    float2 uv, gx, gy;
    float q;
    gs_prep_uv_grad<false>(in, u, uv, q, gx, gy);
    bool disc = false, wr_rgb = true, wr_a = true;
    half4 c = gs_shade_core<false, false>(in, u, tex, clut_tex, samp_aniso, samp_lin, samp_near, uv, q, gx, gy, disc, wr_rgb, wr_a);
    return GsMrtOut{gs_apply_ps2_blend(c, dst, u, wr_rgb, wr_a), in.pos.z};
}

[[early_fragment_tests]]
fragment GsMrtOut gs_fs_hw_add_mrt(
    GsVOut                      in         [[stage_in]],
    constant GsDrawUniform*     draws      [[buffer(1)]],
    texture2d<half>             tex        [[texture(0)]],
    texture2d<half>             clut_tex   [[texture(1)]],
    sampler                     samp_aniso [[sampler(0)]],
    sampler                     samp_lin   [[sampler(1)]],
    sampler                     samp_near  [[sampler(2)]]
) {
    GsDrawUniform u = draws[in.draw_idx];
    float2 uv, gx, gy;
    float q;
    gs_prep_uv_grad<false>(in, u, uv, q, gx, gy);
    bool disc = false, wr_rgb = true, wr_a = true;
    half4 c = gs_shade_core<false, false>(in, u, tex, clut_tex, samp_aniso, samp_lin, samp_near, uv, q, gx, gy, disc, wr_rgb, wr_a);
    half c_fac = (((u.blend >> 4u) & 3u) == 0u) ? c.a : half((u.blend >> 8u) & 0xFFu);
    half3 premul = clamp((c.rgb * c_fac) * (1.0h / 128.0h), 0.0h, 255.0h);
    half out_a = ((u.flags & F_FBA) != 0u && c.a < 128.0h) ? (c.a + 128.0h) : c.a;
    return GsMrtOut{half4(premul, clamp(out_a, 0.0h, 255.0h)) * (1.0h / 255.0h), in.pos.z};
}

fragment GsMrtOut gs_fs_hw_add_atest_mrt(
    GsVOut                      in         [[stage_in]],
    constant GsDrawUniform*     draws      [[buffer(1)]],
    texture2d<half>             tex        [[texture(0)]],
    texture2d<half>             clut_tex   [[texture(1)]],
    sampler                     samp_aniso [[sampler(0)]],
    sampler                     samp_lin   [[sampler(1)]],
    sampler                     samp_near  [[sampler(2)]]
) {
    GsDrawUniform u = draws[in.draw_idx];
    float2 uv, gx, gy;
    float q;
    gs_prep_uv_grad<false>(in, u, uv, q, gx, gy);
    bool disc = false, wr_rgb = true, wr_a = true;
    half4 c = gs_shade_core<true, false>(in, u, tex, clut_tex, samp_aniso, samp_lin, samp_near, uv, q, gx, gy, disc, wr_rgb, wr_a);
    if (disc) discard_fragment();
    half c_fac = (((u.blend >> 4u) & 3u) == 0u) ? c.a : half((u.blend >> 8u) & 0xFFu);
    half3 premul = clamp((c.rgb * c_fac) * (1.0h / 128.0h), 0.0h, 255.0h);
    half out_a = ((u.flags & F_FBA) != 0u && c.a < 128.0h) ? (c.a + 128.0h) : c.a;
    return GsMrtOut{half4(premul, clamp(out_a, 0.0h, 255.0h)) * (1.0h / 255.0h), in.pos.z};
}

// Single-Source Hardware Alpha / RevSub-Scale MRT Shaders (100% MRT-legal, ZERO Tile-SRAM interlocks!)
// Used with colorAttachments[0].writeMask = RGB whenever RT.a is masked (fbmsk=0xFF000000) or provably dead before fog!
[[early_fragment_tests]]
fragment GsMrtOut gs_fs_hw_alpha_ss_mrt(
    GsVOut                      in         [[stage_in]],
    constant GsDrawUniform*     draws      [[buffer(1)]],
    texture2d<half>             tex        [[texture(0)]],
    texture2d<half>             clut_tex   [[texture(1)]],
    sampler                     samp_aniso [[sampler(0)]],
    sampler                     samp_lin   [[sampler(1)]],
    sampler                     samp_near  [[sampler(2)]]
) {
    GsDrawUniform u = draws[in.draw_idx];
    float2 uv, gx, gy;
    float q;
    gs_prep_uv_grad<false>(in, u, uv, q, gx, gy);
    bool disc = false, wr_rgb = true, wr_a = true;
    half4 c = gs_shade_core<false, false>(in, u, tex, clut_tex, samp_aniso, samp_lin, samp_near, uv, q, gx, gy, disc, wr_rgb, wr_a);
    half c_fac = (((u.blend >> 4u) & 3u) == 0u) ? c.a : half((u.blend >> 8u) & 0xFFu);
    half blend_a = clamp(c_fac * (1.0h / 128.0h), 0.0h, 1.0h);
    return GsMrtOut{half4(clamp(c.rgb, 0.0h, 255.0h) * (1.0h / 255.0h), blend_a), in.pos.z};
}

fragment GsMrtOut gs_fs_hw_alpha_ss_atest_mrt(
    GsVOut                      in         [[stage_in]],
    constant GsDrawUniform*     draws      [[buffer(1)]],
    texture2d<half>             tex        [[texture(0)]],
    texture2d<half>             clut_tex   [[texture(1)]],
    sampler                     samp_aniso [[sampler(0)]],
    sampler                     samp_lin   [[sampler(1)]],
    sampler                     samp_near  [[sampler(2)]]
) {
    GsDrawUniform u = draws[in.draw_idx];
    float2 uv, gx, gy;
    float q;
    gs_prep_uv_grad<false>(in, u, uv, q, gx, gy);
    bool disc = false, wr_rgb = true, wr_a = true;
    half4 c = gs_shade_core<true, false>(in, u, tex, clut_tex, samp_aniso, samp_lin, samp_near, uv, q, gx, gy, disc, wr_rgb, wr_a);
    if (disc) discard_fragment();
    half c_fac = (((u.blend >> 4u) & 3u) == 0u) ? c.a : half((u.blend >> 8u) & 0xFFu);
    half blend_a = clamp(c_fac * (1.0h / 128.0h), 0.0h, 1.0h);
    return GsMrtOut{half4(clamp(c.rgb, 0.0h, 255.0h) * (1.0h / 255.0h), blend_a), in.pos.z};
}

[[early_fragment_tests]]
fragment GsMrtOut gs_fs_hw_alpha_3d_mod_ss_mrt(
    GsVOut                      in         [[stage_in]],
    constant GsDrawUniform*     draws      [[buffer(1)]],
    texture2d<half>             tex        [[texture(0)]],
    texture2d<half>             clut_tex   [[texture(1)]],
    sampler                     samp_aniso [[sampler(0)]],
    sampler                     samp_lin   [[sampler(1)]],
    sampler                     samp_near  [[sampler(2)]]
) {
    GsDrawUniform u = draws[in.draw_idx];
    float q = (in.stq.z == 0.0f) ? 1.0f : in.stq.z;
    float2 uv = in.stq.xy / q;
    float mxl = float((u.modes >> 13u) & 7u);
    float min_valid_lod = min(float((u.flags >> 17u) & 7u), mxl);
    half4 tc = tex.sample(samp_aniso, uv, min_lod_clamp(min_valid_lod));
    half4 col = clamp(in.color, 0.0h, 255.0h);
    half4 t255 = rint(tc * 255.0h);
    half3 rgb = clamp((t255.rgb * col.rgb) * (1.0h / 128.0h), 0.0h, 255.0h);
    half  a   = ((u.flags & F_TCC) != 0u) ? clamp((t255.a * col.a) * (1.0h / 128.0h), 0.0h, 255.0h) : col.a;
    if ((u.flags & F_FGE) != 0u) {
        rgb = mix(half3(u.fog_color.rgb) * 255.0h, rgb, clamp(in.fog, 0.0h, 1.0h));
    }
    half c_fac = (((u.blend >> 4u) & 3u) == 0u) ? a : half((u.blend >> 8u) & 0xFFu);
    half blend_a = clamp(c_fac * (1.0h / 128.0h), 0.0h, 1.0h);
    return GsMrtOut{half4(rgb * (1.0h / 255.0h), blend_a), in.pos.z};
}

[[early_fragment_tests]]
fragment GsMrtOut gs_fs_hw_alpha_3d_mod_lin_ss_mrt(
    GsVOut                      in         [[stage_in]],
    constant GsDrawUniform*     draws      [[buffer(1)]],
    texture2d<half>             tex        [[texture(0)]],
    texture2d<half>             clut_tex   [[texture(1)]],
    sampler                     samp_aniso [[sampler(0)]],
    sampler                     samp_lin   [[sampler(1)]],
    sampler                     samp_near  [[sampler(2)]]
) {
    GsDrawUniform u = draws[in.draw_idx];
    float q = (in.stq.z == 0.0f) ? 1.0f : in.stq.z;
    float2 uv = in.stq.xy / q;
    half4 tc = tex.sample(samp_lin, uv, level(0.0f));
    half4 col = clamp(in.color, 0.0h, 255.0h);
    half4 t255 = rint(tc * 255.0h);
    half3 rgb = clamp((t255.rgb * col.rgb) * (1.0h / 128.0h), 0.0h, 255.0h);
    half  a   = ((u.flags & F_TCC) != 0u) ? clamp((t255.a * col.a) * (1.0h / 128.0h), 0.0h, 255.0h) : col.a;
    if ((u.flags & F_FGE) != 0u) {
        rgb = mix(half3(u.fog_color.rgb) * 255.0h, rgb, clamp(in.fog, 0.0h, 1.0h));
    }
    half c_fac = (((u.blend >> 4u) & 3u) == 0u) ? a : half((u.blend >> 8u) & 0xFFu);
    half blend_a = clamp(c_fac * (1.0h / 128.0h), 0.0h, 1.0h);
    return GsMrtOut{half4(rgb * (1.0h / 255.0h), blend_a), in.pos.z};
}

fragment GsMrtOut gs_fs_depth_fog_intile(
    GsVOut                      in         [[stage_in]],
    half4                       dst        [[color(0)]],
    float                       d_screen   [[color(1)]],
    constant GsDrawUniform*     draws      [[buffer(1)]],
    texture2d<half>             clut_tex   [[texture(1)]],
    sampler                     samp_aniso [[sampler(0)]],
    sampler                     samp_lin   [[sampler(1)]],
    sampler                     samp_near  [[sampler(2)]]
) {
    GsDrawUniform u = draws[in.draw_idx];
    uint d2a_shift = (u.blend >> 16u) & 31u;
    uint zpsm_code = (u.blend >> 21u) & 3u;
    uint ztst      = (u.blend >> 23u) & 3u;
    bool mirror_a  = ((u.blend >> 25u) & 1u) != 0u;
    float z_max    = (zpsm_code == 0u) ? 16777215.0f : ((zpsm_code == 1u) ? 65535.0f : 4294967295.0f);

    bool z_pass = true;
    if (ztst == 0u) {
        z_pass = false;
    } else if (ztst == 2u) {
        z_pass = (in.pos.z >= d_screen);
    } else if (ztst == 3u) {
        z_pass = (in.pos.z > d_screen);
    }
    uint z_int_scr = uint(clamp(rint(d_screen * z_max), 0.0f, z_max));
    uint a8_scr    = (z_int_scr >> d2a_shift) & 0xFFu;
    if (!z_pass) {
        if (!mirror_a) discard_fragment();
        return GsMrtOut{half4(dst.rgb, half(a8_scr) * (1.0h / 255.0h)), d_screen};
    }

    uint rtt_clut_mode = (u.modes >> 30u) & 3u;
    uint idx = (rtt_clut_mode == 1u) ? a8_scr : ((rtt_clut_mode == 2u) ? (a8_scr & 0x0Fu) : ((a8_scr >> 4u) & 0x0Fu));
    half4 t255 = rint(clut_tex.read(uint2(idx, 0u)) * 255.0h);

    half4 col = clamp(in.color, 0.0h, 255.0h);
    uint tfx = u.modes & 3u;
    bool tcc = (u.flags & F_TCC) != 0u;
    half4 c;
    if (tfx == 0u) {
        c.rgb = clamp((t255.rgb * col.rgb) * (1.0h / 128.0h), 0.0h, 255.0h);
        c.a   = tcc ? clamp((t255.a * col.a) * (1.0h / 128.0h), 0.0h, 255.0h) : col.a;
    } else if (tfx == 1u) {
        c.rgb = t255.rgb;
        c.a   = tcc ? t255.a : col.a;
    } else if (tfx == 2u) {
        c.rgb = clamp((t255.rgb * col.rgb) * (1.0h / 128.0h) + col.aaa, 0.0h, 255.0h);
        c.a   = tcc ? clamp(col.a + t255.a, 0.0h, 255.0h) : col.a;
    } else {
        c.rgb = clamp((t255.rgb * col.rgb) * (1.0h / 128.0h) + col.aaa, 0.0h, 255.0h);
        c.a   = tcc ? t255.a : col.a;
    }
    if ((u.flags & F_FGE) != 0u) {
        c.rgb = mix(half3(u.fog_color.rgb) * 255.0h, c.rgb, clamp(in.fog, 0.0h, 1.0h));
    }

    bool write_rgb = true, write_alpha = true;
    if ((u.flags & F_ATE) != 0u) {
        uint atst  = (u.modes >> 6u) & 7u;
        uint afail = (u.modes >> 9u) & 3u;
        uint aref  = (u.modes >> 22u) & 0xFFu;
        uint av    = uint(clamp(rint(c.a), 0.0h, 255.0h));
        bool pass  = false;
        switch (atst) {
            case 0u: pass = false; break;
            case 1u: pass = true; break;
            case 2u: pass = av < aref; break;
            case 3u: pass = av <= aref; break;
            case 4u: pass = av == aref; break;
            case 5u: pass = av >= aref; break;
            case 6u: pass = av > aref; break;
            default: pass = av != aref; break;
        }
        if (!pass) {
            if (afail == 0u) {
                if (!mirror_a) discard_fragment();
                return GsMrtOut{half4(dst.rgb, half(a8_scr) * (1.0h / 255.0h)), d_screen};
            } else if (afail == 2u) {
                write_rgb = false; write_alpha = false;
            } else if (afail == 3u) {
                write_alpha = false;
            }
        }
    }
    half4 dst_in = mirror_a ? half4(dst.rgb, half(a8_scr) * (1.0h / 255.0h)) : dst;
    if (mirror_a) {
        GsDrawUniform u_m = u;
        u_m.fbmsk |= 0xFF000000u;
        return GsMrtOut{gs_apply_ps2_blend(c, dst_in, u_m, write_rgb, false), d_screen};
    }
    return GsMrtOut{gs_apply_ps2_blend(c, dst_in, u, write_rgb, write_alpha), d_screen};
}

// ============================================================================
// Presentation & HUD Overlay Shaders (4K Catmull-Rom + Ultrawide Fit)
// ============================================================================

struct PresentVOut {
    float4 pos [[position]];
    float2 uv;
};

struct PresentUniform {
    float2 src_size;
    float2 inv_src_size;
    float4 viewport_uv; // xy = scale, zw = offset
    uint   use_bicubic;
    uint   pad0;
    uint   pad1;
    uint   pad2;
};

vertex PresentVOut present_vs(uint vid [[vertex_id]]) {
    // Fullscreen triangle covering [-1..1]
    float2 pos = float2((vid == 1u) ? 3.0f : -1.0f, (vid == 2u) ? -3.0f : 1.0f);
    float2 uv  = float2((vid == 1u) ? 2.0f : 0.0f,  (vid == 2u) ? 2.0f  : 0.0f);
    PresentVOut out;
    out.pos = float4(pos, 0.0f, 1.0f);
    out.uv  = uv;
    return out;
}

// Fast 5-tap Apple Silicon Catmull-Rom bicubic filter (razor-sharp 4K upscaling)
static inline half4 sample_catmull_rom(texture2d<half> tex, sampler s, float2 uv,
                                       float2 tex_size, float2 inv_size,
                                       float2 uv_min, float2 uv_max) {
    float2 sample_pos = uv * tex_size;
    float2 tc1 = floor(sample_pos - 0.5f) + 0.5f;
    float2 f = sample_pos - tc1;
    float2 f2 = f * f;
    float2 f3 = f2 * f;

    float2 w0 = f2 - 0.5f * (f3 + f);
    float2 w1 = 1.5f * f3 - 2.5f * f2 + 1.0f;
    float2 w3 = 0.5f * (f3 - f2);
    float2 w2 = 1.0f - w0 - w1 - w3;

    float2 w12 = w1 + w2;
    float2 tc0  = clamp((tc1 - 1.0f) * inv_size, uv_min, uv_max);
    float2 tc3  = clamp((tc1 + 2.0f) * inv_size, uv_min, uv_max);
    float2 tc12 = clamp((tc1 + w2 / max(w12, float2(1e-5f))) * inv_size, uv_min, uv_max);

    half4 result = half4(0.0h);
    result += tex.sample(s, float2(tc12.x, tc0.y))  * half(w12.x * w0.y);
    result += tex.sample(s, float2(tc0.x,  tc12.y)) * half(w0.x  * w12.y);
    result += tex.sample(s, float2(tc12.x, tc12.y)) * half(w12.x * w12.y);
    result += tex.sample(s, float2(tc3.x,  tc12.y)) * half(w3.x  * w12.y);
    result += tex.sample(s, float2(tc12.x, tc3.y))  * half(w12.x * w3.y);

    half wsum = half(w12.x * w0.y + w0.x * w12.y + w12.x * w12.y + w3.x * w12.y + w12.x * w3.y);
    return clamp(result / max(wsum, 0.001h), 0.0h, 1.0h);
}

fragment half4 present_fs(
    PresentVOut               in   [[stage_in]],
    constant PresentUniform&  u    [[buffer(0)]],
    texture2d<half>           src  [[texture(0)]],
    sampler                   samp [[sampler(0)]]
) {
    float2 uv_min = u.viewport_uv.zw + 0.5f * u.inv_src_size;
    float2 uv_max = max(uv_min, u.viewport_uv.zw + u.viewport_uv.xy - 0.5f * u.inv_src_size);
    float2 uv = clamp(in.uv * u.viewport_uv.xy + u.viewport_uv.zw, uv_min, uv_max);
    half4 c;
    if (u.use_bicubic != 0u) {
        c = sample_catmull_rom(src, samp, uv, u.src_size, u.inv_src_size, uv_min, uv_max);
    } else {
        c = src.sample(samp, uv);
    }
    return half4(c.rgb, 1.0h);
}

fragment half4 overlay_fs(
    PresentVOut     in   [[stage_in]],
    texture2d<half> ov   [[texture(0)]],
    sampler         samp [[sampler(0)]]
) {
    return ov.sample(samp, in.uv);
}

// ============================================================================
// PS2 PSMZ16 -> PSMCT16 Full-Resolution Depth-to-Alpha Post-Process Pass
//   Copies exact (Z_int >> shift) & 0xFF into RT.a with MTLColorWriteMaskAlpha
//   (RGB untouched in hardware! Eliminates COD3 Saint-Lo 8px fog stripes!)
// ============================================================================
struct DepthToAlphaUniform {
    float z_max;
    uint  shift;
    uint  pad0;
    uint  pad1;
};

fragment half4 depth_to_alpha_fs(
    PresentVOut                   in   [[stage_in]],
    constant DepthToAlphaUniform& u    [[buffer(0)]],
    texture2d<float>              ztex [[texture(0)]]
) {
    uint2 coord = min(uint2(in.pos.xy), uint2(ztex.get_width() - 1u, ztex.get_height() - 1u));
    float d = ztex.read(coord).r;
    uint z_int = uint(clamp(rint(d * u.z_max), 0.0f, u.z_max));
    uint byte_val = (z_int >> u.shift) & 0xFFu;
    half v = half(byte_val) * (1.0h / 255.0h);
    return half4(v, 0.0h, 0.0h, v);
}
