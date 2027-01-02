package mln_builtins

// The MSL of the symbols' programs.
//
// The text that programs share with parts of their own between is a constant
// for each stretch, named by the part it follows.

import mln_gfx "mln:gfx"
import mln_plugin "mln:plugin_sdk"

// `unpack_opacity`, a symbol's fade opacity from its packed attribute.
@(private = "file")
UNPACK_OPACITY :: `
float2 unpack_opacity(const float packedOpacity) {
    return float2(float(int(packedOpacity) / 2) / 127.0, glMod(packedOpacity, 2.0));
}
`

// Shared `FragmentStage` fields for `msl_symbol_sdf` and
// `msl_symbol_text_and_icon`: this, the field of the program's own, if any, and
// `SYMBOL_SDF_STAGE_END`.
@(private = "file")
SYMBOL_SDF_STAGE_START :: `
#define SDF_PX 8.0

struct FragmentStage {
    float anchor_inv_w [[flat]];
#if defined(PROJECTION_GLOBE)
    float3 globe_normal [[flat]];
#endif
    float4 position [[position, invariant]];

#if !defined(HAS_UNIFORM_u_fill_color)
    half4 fill_color;
#endif
#if !defined(HAS_UNIFORM_u_halo_color)
    half4 halo_color;
#endif

    // The texture coordinate relative to the quad's atlas origin, which
    // atlas_pos adds back.
    float2 tex;
    float2 tex_origin [[flat]];
    // A glyph's edge's gamma, scaled by clip w, and the inner edge of its
    // halo.
    half gamma_scaled;
    half halo_edge;
    // Bit 0: halo pass (first instance when drawing halos); bit 1: text symbol.
    uint flags [[flat]];
    // The fade opacity, times the opacity when it's per vertex.
    half fade_opacity;
`

// What follows `SYMBOL_SDF_STAGE_START` and the program's own field.
@(private = "file")
SYMBOL_SDF_STAGE_END :: `};
`

// The shared vertex stage of all three symbol programs is these, with a part of
// the program's own after each but the last:
//
//     SYMBOL_VERTEX_START + stage + SYMBOL_VERTEX_AFTER_STAGE + params +
//     SYMBOL_VERTEX_AFTER_PARAMS + early_cull +
//     SYMBOL_VERTEX_AFTER_EARLY_CULL + pos_offset +
//     SYMBOL_VERTEX_AFTER_POS_OFFSET + texsize + SYMBOL_VERTEX_AFTER_TEXSIZE +
//     tail + SYMBOL_VERTEX_AFTER_TAIL + result + SYMBOL_VERTEX_END
@(private = "file")
SYMBOL_VERTEX_START ::
	UNPACK_OPACITY +
	mln_plugin.TERRAIN_MSL_GROUND_VISIBILITY +
	`
#define c_offscreen_degenerate_triangle_location -2.0
`

@(private = "file")
SYMBOL_VERTEX_AFTER_STAGE :: `
FragmentStage vertex vertexMain(`

@(private = "file")
SYMBOL_VERTEX_AFTER_PARAMS :: `) {
    device const SymbolDrawableUBO& drawable = drawableVector[uboIndex];

    float2 a_tex = float2(vertx.data.xy);
    const float2 a_size = float2(vertx.data.zw);
    const float a_size_min = floor(a_size[0] * 0.5);
`

@(private = "file")
SYMBOL_VERTEX_AFTER_EARLY_CULL :: `
    const float2 raw_fade_opacity = unpack_opacity(vertx.fade_opacity);
    const float fade_change = raw_fade_opacity[1] > 0.5 ? paintParams.symbol_fade_change : -paintParams.symbol_fade_change;
    const float base_fade = clamp(raw_fade_opacity[0] + fade_change, 0.0, 1.0);
#if defined(HAS_UNIFORM_u_opacity)
    const bool invisible = base_fade == 0.0 || vertx.projected_pos.x < -1e30;
#else
    const float paint_opacity = row_number(ROW_DATA, vertx.feature, drawable.row_layout, 12u, drawable.opacity_t);
    const bool invisible = base_fade == 0.0 || paint_opacity == 0.0 || vertx.projected_pos.x < -1e30;
#endif

    // This will check to see if the opacity is zero and push the triangle offscreen if it is
    // so the GPU will cull the vertex and never send it to the fragment shader
    if (invisible) {
        return {
            .position     = float4(c_offscreen_degenerate_triangle_location,
                                   c_offscreen_degenerate_triangle_location,
                                   c_offscreen_degenerate_triangle_location, 1.0),
        };
    }

    device const ProjectionUBO& projection = projectionVector[uboIndex];
    const float2 a_pos = float2(vertx.pos_offset.xy);
    const float2 translated_a_pos = a_pos + drawable.translation;
    const float4 projectedPoint = projectTileWithElevation(translated_a_pos, vertx.height_offset, projection);
    if (!drawable.pitch_with_map) {
#if defined(PROJECTION_GLOBE)
        const bool past_horizon = vertx.height_offset <= 0.0 && projectedPoint.z > projectedPoint.w;
#else
        const bool past_horizon = paintParams.shows_horizon != 0 && projectedPoint.z > projectedPoint.w;
#endif
        if (projectedPoint.w <= 0.0 || past_horizon) {
            return {
                .position = float4(c_offscreen_degenerate_triangle_location,
                                   c_offscreen_degenerate_triangle_location,
                                   c_offscreen_degenerate_triangle_location, 1.0),
            };
        }
    }

    // How much of the symbol the ground in front of its anchor leaves.
#if defined(TERRAIN)
    const float ground_visible = ground_visibility(
        projectedPoint, paintParams.world_size.y / paintParams.pixel_ratio, ground_depth);
    const float fade_opacity = min(ground_visible, base_fade);
    if (fade_opacity == 0.0) {
        return {
            .position = float4(c_offscreen_degenerate_triangle_location,
                               c_offscreen_degenerate_triangle_location,
                               c_offscreen_degenerate_triangle_location, 1.0),
        };
    }
#else
    const float fade_opacity = base_fade;
#endif
#if defined(HAS_UNIFORM_u_opacity)
    const half visible_opacity = half(fade_opacity);
#else
    const half visible_opacity = half(fade_opacity * paint_opacity);
#endif

    const float2 a_offset = float2(vertx.pos_offset.zw);
    const float segment_angle = -vertx.projected_pos[2];

    float size;
    if (drawable.size_stops == 2) {
        size = mix(a_size_min, a_size.y, drawable.size_t) / 128.0;
    } else if (drawable.size_stops == 1) {
        size = a_size_min / 128.0;
    } else {
        size = drawable.size;
    }
    const float camera_to_anchor_distance = projectedPoint.w;
    // If the label is pitched with the map, layout is done in pitched space,
    // which makes labels in the distance smaller relative to viewport space.
    // We counteract part of that effect by multiplying by the perspective ratio.
    // If the label isn't pitched with the map, we do layout in viewport space,
    // which makes labels in the distance larger relative to the features around
    // them. We counteract part of that effect by dividing by the perspective ratio.
    const float distance_ratio = drawable.pitch_with_map ?
        camera_to_anchor_distance / paintParams.camera_to_center_distance :
        paintParams.camera_to_center_distance / camera_to_anchor_distance;
    const float perspective_ratio = clamp(
        0.5 + 0.5 * distance_ratio,
        0.0, // Prevents oversized near-field symbols in pitched/overzoomed tiles
        4.0);

    if (!drawable.is_offset) {
        size *= perspective_ratio;
    }

    const float fontScale = drawable.is_text_prop ? size / 24.0 : size;

    float symbol_rotation = 0.0;
    if (drawable.rotate_symbol) {
        // Point labels with 'rotation-alignment: map' are horizontal with respect to tile units
        // To figure out that angle in projected space, we draw a short horizontal line in tile
        // space, project it, and measure its angle in projected space.
        const float4 offsetProjectedPoint = projectTileWithElevation(translated_a_pos + float2(1, 0), vertx.height_offset, projection);

        const float2 a = projectedPoint.xy / projectedPoint.w;
        const float2 b = offsetProjectedPoint.xy / offsetProjectedPoint.w;

        symbol_rotation = atan2((b.y - a.y) / paintParams.aspect_ratio, b.x - a.x);
    }

    const float angle_sin = sin(segment_angle + symbol_rotation);
    const float angle_cos = cos(segment_angle + symbol_rotation);
    const float2x2 rotation_matrix = float2x2(angle_cos, -1.0 * angle_sin, angle_sin, angle_cos);

    const float2 projected_pos_xy = vertx.projected_pos.xy;
    float4 projected_pos;
    float2 variable_shift = float2(0.0);
    if (drawable.is_along_line || drawable.is_variable_anchor == 1) {
        // A glyph along a line stands at its own height, which the label's
        // layout gives it; a label at a variable anchor at its anchor's.
        const float height = drawable.is_along_line ? vertx.projected_pos.w : vertx.height_offset;
        projected_pos = float4(projected_pos_xy, height, 1.0);
    } else if (drawable.is_variable_anchor == 2) {
        projected_pos = drawable.label_plane_matrix * projectedPoint;
        const float variable_scale = drawable.is_offset ? fontScale * perspective_ratio : fontScale;
        variable_shift = projected_pos_xy * variable_scale;
    } else if (drawable.pitch_with_map) {
        projected_pos = drawable.label_plane_matrix * float4(projected_pos_xy + drawable.translation, vertx.height_offset, 1.0);
    } else if (all(projected_pos_xy == a_pos)) {
        projected_pos = drawable.label_plane_matrix * projectedPoint;
    } else {
        projected_pos = drawable.label_plane_matrix * projectTileWithElevation(projected_pos_xy + drawable.translation, vertx.height_offset, projection);
    }

    const float z = float(drawable.pitch_with_map) * projected_pos.z / projected_pos.w;

    float projectionScaling = 1.0;
#if defined(PROJECTION_GLOBE)
    if (drawable.pitch_with_map) {
        const float anchor_pos_tile_y = (drawable.coord_matrix * float4(projected_pos.xy / projected_pos.w, z, 1.0)).y;
        projectionScaling = mix(projectionScaling, 1.0 / circumferenceRatioAtTileY(anchor_pos_tile_y, projection) * drawable.pitched_scale, projection.projection_transition);
    }
#endif

`

@(private = "file")
SYMBOL_VERTEX_AFTER_POS_OFFSET :: `
    float4 position = drawable.coord_matrix * float4(projected_pos.xy / projected_pos.w + variable_shift + rotation_matrix * posOffset * projectionScaling, z, 1.0);
    if (drawable.pitch_with_map) {
        position = projectTileWithElevation(position.xy, position.z, projection);
    }
    position = applyLayerDepth(position, projection);
    const float2 texsize = `

@(private = "file")
SYMBOL_VERTEX_AFTER_TEXSIZE :: `;
    const float2 tex_origin = float2(vertx.tex_origin);
`

@(private = "file")
SYMBOL_VERTEX_AFTER_TAIL :: `
    return {
        .anchor_inv_w = 1.0 / camera_to_anchor_distance,
#if defined(PROJECTION_GLOBE)
        .globe_normal = globeSurfaceNormal(translated_a_pos, float2(0.0, 0.0), projection),
#endif
        .position     = position,
        .tex          = (a_tex - tex_origin) / texsize,
        .tex_origin   = tex_origin / texsize,
        .fade_opacity = visible_opacity,
`

@(private = "file")
SYMBOL_VERTEX_END :: `    };
}
`

// Leave one bilinear footprint beyond the visible edge. For pitched
// labels the far plane bounds clip w across the entire quad.
@(private = "file")
SYMBOL_SDF_OFFSET :: `
#if defined(HAS_UNIFORM_u_halo_width)
    const float halo_width = drawable.is_text_prop ? props.text_halo_width : props.icon_halo_width;
#else
    const float halo_width = row_number(ROW_DATA, vertx.feature, drawable.row_layout, 16u, drawable.halo_width_t);
#endif
#if defined(HAS_UNIFORM_u_halo_blur)
    const float halo_blur = drawable.is_text_prop ? props.text_halo_blur : props.icon_halo_blur;
#else
    const float halo_blur = row_number(ROW_DATA, vertx.feature, drawable.row_layout, 20u, drawable.halo_blur_t);
#endif
    float4 offset = float4(vertx.pixeloffset);
    bool outline = drawable.is_text_prop && offset.w != 0.0;
    float EDGE_GAMMA = (outline ? 0.0798 : 0.105) / paintParams.pixel_ratio;
    float2 posOffset = a_offset / 32.0 * fontScale;
    if (outline) {
        float max_gamma = drawable.pitch_with_map ? paintParams.far_z / drawable.gamma_scale : 1.0;
        float extent = (is_halo ? halo_width : 0.0) + max_gamma * (EDGE_GAMMA * SDF_PX + (is_halo ? 1.19 * halo_blur : 0.0));
        float inset = max(0.0, 5.25 - extent / max(fontScale, 0.001)) * (4.0 / 3.0);
        posOffset += offset.xy * (fontScale * inset / 2048.0);
        a_tex += offset.zw * inset;
    } else if (!drawable.is_text_prop) {
        posOffset += offset.xy;
    }
`

// Shared SDF vertex tail and return fields.
@(private = "file")
SYMBOL_SDF_VERTEX_TAIL :: `
    const float haloBlurGamma = is_halo ? halo_blur * 1.19 / SDF_PX : 0.0;
    const float gamma_scaled = (haloBlurGamma + EDGE_GAMMA) / (sdf_scale * drawable.gamma_scale) * position.w;
    const float halo_edge = (6.0 - halo_width / sdf_scale) / SDF_PX;
`

// The result of the shared SDF vertex stage: this, and the field of the
// program's own, if any.
@(private = "file")
SYMBOL_SDF_RESULT :: `#if !defined(HAS_UNIFORM_u_fill_color)
        .fill_color   = half4(row_color(ROW_DATA, vertx.feature, drawable.row_layout, 4u, drawable.fill_color_t)),
#endif
#if !defined(HAS_UNIFORM_u_halo_color)
        .halo_color   = half4(row_color(ROW_DATA, vertx.feature, drawable.row_layout, 8u, drawable.halo_color_t)),
#endif
        .gamma_scaled = half(gamma_scaled),
        .halo_edge    = half(halo_edge),
        .flags        = (is_halo ? 1u : 0u) | (drawable.is_text_prop != 0 ? 2u : 0u),
`

// Shared fragment stage for `msl_symbol_sdf` and `msl_symbol_text_and_icon`:
// this, the program's branch for icons, if any,
// `SYMBOL_SDF_FRAGMENT_AFTER_ICON_BRANCH`, its sample of the distance field and
// `SYMBOL_SDF_FRAGMENT_END`.
@(private = "file")
SYMBOL_SDF_FRAGMENT_START :: `
half4 fragment fragmentMain(FragmentStage in [[stage_in]] MLN_FRAGMENT_BINDINGS) {
    const bool is_halo = (in.flags & 1u) != 0u;
    const bool is_text = (in.flags & 2u) != 0u;

#if defined(HAS_UNIFORM_u_fill_color)
    const half4 fill_color = half4(is_text ? props.text_fill_color : props.icon_fill_color);
#else
    const half4 fill_color = in.fill_color;
#endif
#if defined(HAS_UNIFORM_u_halo_color)
    const half4 halo_color = half4(is_text ? props.text_halo_color : props.icon_halo_color);
#else
    const half4 halo_color = in.halo_color;
#endif
#if defined(HAS_UNIFORM_u_opacity)
    const float opacity = (is_text ? props.text_opacity : props.icon_opacity) * in.fade_opacity;
#else
    const float opacity = in.fade_opacity;
#endif

    const float2 uv = atlas_pos(in.tex_origin, in.tex);
`

@(private = "file")
SYMBOL_SDF_FRAGMENT_AFTER_ICON_BRANCH :: `
    const float gammaScaled = in.gamma_scaled;
    const half4 color = is_halo ? halo_color : fill_color;
    // A halo's inner edge sits a gamma outside the fill's.
    const float fillInnerEdge = (256.0 - 64.0) / 256.0;
    const float innerEdge = is_halo ? fillInnerEdge + gammaScaled : fillInnerEdge;
`

@(private = "file")
SYMBOL_SDF_FRAGMENT_END :: `

    float alpha = smoothstep(innerEdge - gammaScaled, innerEdge + gammaScaled, dist);
    if (is_halo) {
        // When drawing halos, if the fill is translucent we want the inside of the halo to be translucent as well
        const float haloEdge = in.halo_edge;
        alpha = min(smoothstep(haloEdge - gammaScaled, haloEdge + gammaScaled, dist), 1.0 - alpha);
    }

#if defined(PROJECTION_GLOBE)
    const float ndotl = mln_globe_ndotl(in.globe_normal, paintParams);
#else
    const float ndotl = paintParams.light_ambient.w;
#endif
    return half4(mln_fog_at(mln_light(float4(color * (alpha * opacity)), ndotl, props.lighting_mix, paintParams), in.anchor_inv_w, in.position.xy, paintParams));
}
`

// The `FragmentStage` of `msl_symbol_icon`.
@(private = "file")
SYMBOL_ICON_STAGE :: `
struct FragmentStage {
    float anchor_inv_w [[flat]];
#if defined(PROJECTION_GLOBE)
    float3 globe_normal [[flat]];
#endif
    float4 position [[position, invariant]];
    // The texture coordinate relative to the quad's atlas origin, which
    // atlas_pos adds back.
    float2 tex;
    float2 tex_origin [[flat]];
    // The fade opacity, times the opacity when it's per vertex.
    half fade_opacity;
};
`

// The start of the vertex stage of `msl_symbol_text_and_icon`, which culls its
// icons from the halos.
@(private = "file")
TEXT_AND_ICON_CULL :: `    const bool is_halo = drawable.draws_halo && instance_id == 0;
    const bool is_icon = a_size[0] - 2.0 * a_size_min == 0.0;
    const uint color_planes = is_icon ? (uint(vertx.pixeloffset.x) | (uint(vertx.pixeloffset.y) << 15u)) : 0u;
    if (is_halo && color_planes != 0u) {
        return {
            .position     = float4(c_offscreen_degenerate_triangle_location,
                                   c_offscreen_degenerate_triangle_location,
                                   c_offscreen_degenerate_triangle_location, 1.0),
        };
    }
`

// The branch of the fragment stage of `msl_symbol_text_and_icon` that draws its
// icons and color glyphs.
@(private = "file")
TEXT_AND_ICON_BRANCH :: `    if (in.planes != 0u) {
        float4 texel = texture_icon.sample(texture_icon_sampler, uv, level(0.0));
        float4 shaded = in.planes == 2u ? float4(fill_color) * texel.a : texel;
        if (in.planes > 2u || (in.planes == 2u && (texel.r + texel.g + texel.b) > 0.0)) {
            // Compose the glyph in linear light before fading it as a unit.
            float4 tint = linear_paint(float4(fill_color));
            float4 result = float4(0.0);
            float4 gradient = float4(0.0);
            float2 coord = uv;
            uint planes = in.planes;
            for (;;) {
                uint kind = planes & 3u;
                float4 src;
                if (kind == 2u) {
                    // Alpha includes foreground. Filtering and byte rounding
                    // can make the weights exceed the remaining opacity.
                    float sum = texel.r + texel.g + texel.b;
                    float coverage = min(texel.a, 1.0 - gradient.a);
#ifdef HAS_UNIFORM_u_palette
                    src = props.palette_1 * texel.r + props.palette_2 * texel.g + props.palette_3 * texel.b;
#else
                    src = in.palette_1 * texel.r + in.palette_2 * texel.g + in.palette_3 * texel.b;
#endif
                    src = src * min(1.0, coverage / max(sum, 0.000001)) + tint * max(0.0, coverage - sum);
                } else {
                    src = linear_paint(texel);
                }
                if (kind == 3u) {
                    gradient = src;
                } else {
                    src += gradient;
                    gradient = float4(0.0);
                    result = src + result * (1.0 - src.a);
                }
                planes >>= 2u;
                if (planes == 0u) { break; }
                coord.y += in.plane_step;
                texel = texture_icon.sample(texture_icon_sampler, coord, level(0.0));
            }
            float3 c = result.rgb / max(result.a, 0.000001);
            float3 rgb = select(c * 12.92, 1.055 * pow(max(c, 0.0), float3(1.0 / 2.4)) - 0.055, c > 0.0031308);
            shaded = float4(rgb * result.a, result.a);
        }
        shaded *= opacity;
#if defined(PROJECTION_GLOBE)
        const float ndotl = mln_globe_ndotl(in.globe_normal, paintParams);
#else
        const float ndotl = paintParams.light_ambient.w;
#endif
        return half4(mln_fog_at(mln_light(shaded, ndotl, props.lighting_mix, paintParams), in.anchor_inv_w, in.position.xy, paintParams));
    }
`

// How the text with color glyphs takes a color into linear light.
@(private = "file")
LINEAR_PAINT :: `float4 linear_paint(float4 color) {
    float3 fg = float4(color).rgb / max(float(color.a), 0.000001);
    float3 fgLinear = select(fg / 12.92, pow(max((fg + 0.055) / 1.055, 0.0), float3(2.4)), fg > 0.04045);
    return float4(fgLinear * float(color.a), float(color.a));
}
`

// The scale of a quad's distances: an inline image's counts its own scale too.
@(private = "file")
TEXT_AND_ICON_SCALE :: "    float sdf_scale = is_icon && color_planes == 0u ? fontScale * offset.z / 256.0 : fontScale;\n"

// The distance at a texel of `msl_symbol_sdf`, and of `msl_symbol_text_and_icon`,
// whose inline images have theirs in the atlas of the icons.
@(private = "file")
SYMBOL_SDF_SAMPLE :: `    const float4 texel = texture.sample(texture_sampler, uv);
    const float dist = is_text ? texel.r : texel.a;`

@(private = "file")
TEXT_AND_ICON_SAMPLE :: "    float dist = in.plane_step > 0.0 ? texture_icon.sample(texture_icon_sampler, uv, level(0.0)).a : texture.sample(texture_sampler, uv, level(0.0)).r;"

// The fields of the vertex stage's result that only `msl_symbol_text_and_icon` has.
@(private = "file")
TEXT_AND_ICON_VARYINGS :: `    uint planes [[flat]];
    float plane_step [[flat]];
#ifndef HAS_UNIFORM_u_palette
    float4 palette_1 [[flat]];
    float4 palette_2 [[flat]];
    float4 palette_3 [[flat]];
#endif
`

// The values of `TEXT_AND_ICON_VARYINGS`.
@(private = "file")
TEXT_AND_ICON_RESULT :: `        .planes = color_planes,
        .plane_step = is_icon ? offset.z / texsize.y : 0.0,
#ifndef HAS_UNIFORM_u_palette
        .palette_1 = (is_icon && (drawable.palette_layout & 65536u) != 0u)
            ? linear_paint(row_color(ROW_DATA, vertx.feature, drawable.palette_layout, 4u, drawable.palette_1_t)) : props.palette_1,
        .palette_2 = (is_icon && (drawable.palette_layout & 131072u) != 0u)
            ? linear_paint(row_color(ROW_DATA, vertx.feature, drawable.palette_layout, 8u, drawable.palette_2_t)) : props.palette_2,
        .palette_3 = (is_icon && (drawable.palette_layout & 262144u) != 0u)
            ? linear_paint(row_color(ROW_DATA, vertx.feature, drawable.palette_layout, 12u, drawable.palette_3_t)) : props.palette_3,
#endif
`

// The text of `msl_symbol_icon`.
@(private = "file")
SYMBOL_ICON_SOURCE ::
	SYMBOL_VERTEX_START +
	SYMBOL_ICON_STAGE +
	SYMBOL_VERTEX_AFTER_STAGE +
	"thread const VertexStage vertx [[stage_in]] MLN_VERTEX_BINDINGS" +
	SYMBOL_VERTEX_AFTER_PARAMS +
	SYMBOL_VERTEX_AFTER_EARLY_CULL +
	"    float2 posOffset = a_offset * max(float2(vertx.pixeloffset.zw) / 256.0, fontScale) / 32.0 + float2(vertx.pixeloffset.xy) / 16.0;\n" +
	SYMBOL_VERTEX_AFTER_POS_OFFSET +
	"drawable.texsize" +
	SYMBOL_VERTEX_AFTER_TEXSIZE +
	SYMBOL_VERTEX_AFTER_TAIL +
	SYMBOL_VERTEX_END +
	`
half4 fragment fragmentMain(FragmentStage in [[stage_in]] MLN_FRAGMENT_BINDINGS) {
#if defined(HAS_UNIFORM_u_opacity)
    const float opacity = props.icon_opacity * in.fade_opacity;
#else
    const float opacity = in.fade_opacity; // fade_opacity is baked in for this case
#endif

    const float4 shaded = float4(texture.sample(texture_sampler, atlas_pos(in.tex_origin, in.tex)) * opacity);
#if defined(PROJECTION_GLOBE)
    const float ndotl = mln_globe_ndotl(in.globe_normal, paintParams);
#else
    const float ndotl = paintParams.light_ambient.w;
#endif
    return half4(mln_fog_at(mln_light(shaded, ndotl, props.lighting_mix, paintParams), in.anchor_inv_w, in.position.xy, paintParams));
}
`

@(private, rodata)
msl_symbol_icon := mln_gfx.Msl_Source {
	vertex_main_function   = "vertexMain",
	fragment_main_function = "fragmentMain",
	source                 = SYMBOL_ICON_SOURCE,
	fast_math              = true,
}

// The text of `msl_symbol_sdf`.
@(private = "file")
SYMBOL_SDF_SOURCE ::
	SYMBOL_VERTEX_START +
	SYMBOL_SDF_STAGE_START +
	SYMBOL_SDF_STAGE_END +
	SYMBOL_VERTEX_AFTER_STAGE +
	"thread const VertexStage vertx [[stage_in]], uint instance_id [[instance_id]] MLN_VERTEX_BINDINGS" +
	SYMBOL_VERTEX_AFTER_PARAMS +
	"    const bool is_halo = drawable.draws_halo && instance_id == 0;\n" +
	SYMBOL_VERTEX_AFTER_EARLY_CULL +
	SYMBOL_SDF_OFFSET +
	"    float sdf_scale = fontScale;\n" +
	SYMBOL_VERTEX_AFTER_POS_OFFSET +
	"drawable.texsize" +
	SYMBOL_VERTEX_AFTER_TEXSIZE +
	SYMBOL_SDF_VERTEX_TAIL +
	SYMBOL_VERTEX_AFTER_TAIL +
	SYMBOL_SDF_RESULT +
	SYMBOL_VERTEX_END +
	SYMBOL_SDF_FRAGMENT_START +
	SYMBOL_SDF_FRAGMENT_AFTER_ICON_BRANCH +
	SYMBOL_SDF_SAMPLE +
	SYMBOL_SDF_FRAGMENT_END

@(private, rodata)
msl_symbol_sdf := mln_gfx.Msl_Source {
	vertex_main_function   = "vertexMain",
	fragment_main_function = "fragmentMain",
	source                 = SYMBOL_SDF_SOURCE,
	fast_math              = true,
}

// The text of `msl_symbol_text_and_icon`.
@(private = "file")
SYMBOL_TEXT_AND_ICON_SOURCE ::
	LINEAR_PAINT +
	SYMBOL_VERTEX_START +
	SYMBOL_SDF_STAGE_START +
	TEXT_AND_ICON_VARYINGS +
	SYMBOL_SDF_STAGE_END +
	SYMBOL_VERTEX_AFTER_STAGE +
	"thread const VertexStage vertx [[stage_in]], uint instance_id [[instance_id]] MLN_VERTEX_BINDINGS" +
	SYMBOL_VERTEX_AFTER_PARAMS +
	TEXT_AND_ICON_CULL +
	SYMBOL_VERTEX_AFTER_EARLY_CULL +
	SYMBOL_SDF_OFFSET +
	TEXT_AND_ICON_SCALE +
	SYMBOL_VERTEX_AFTER_POS_OFFSET +
	"is_icon ? drawable.texsize_icon : drawable.texsize" +
	SYMBOL_VERTEX_AFTER_TEXSIZE +
	SYMBOL_SDF_VERTEX_TAIL +
	SYMBOL_VERTEX_AFTER_TAIL +
	SYMBOL_SDF_RESULT +
	TEXT_AND_ICON_RESULT +
	SYMBOL_VERTEX_END +
	SYMBOL_SDF_FRAGMENT_START +
	TEXT_AND_ICON_BRANCH +
	SYMBOL_SDF_FRAGMENT_AFTER_ICON_BRANCH +
	TEXT_AND_ICON_SAMPLE +
	SYMBOL_SDF_FRAGMENT_END

@(private, rodata)
msl_symbol_text_and_icon := mln_gfx.Msl_Source {
	vertex_main_function   = "vertexMain",
	fragment_main_function = "fragmentMain",
	source                 = SYMBOL_TEXT_AND_ICON_SOURCE,
	fast_math              = true,
}
