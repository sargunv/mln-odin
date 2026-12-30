package mln_builtins

// The HLSL of the fills' programs.

import mln_gfx "mln:gfx"

// `get_pattern_pos`. It exists only with a layer type that draws patterns,
// while this file compiles without one too, where no registry has its programs.
when FEATURE_LAYER_FILL {
	@(private = "file")
	PATTERN_POS :: HLSL_PATTERN_POS
} else {
	@(private = "file")
	PATTERN_POS :: ""
}

// `round_corner`, where a vertex of a fill with rounded corners is.
@(private = "file")
ROUND_CORNER ::
	`
` +
	"// Where the vertex at `pos` is with the corners rounded `distance` tile units\n" +
	"// from them: `arc` is how it moves with the distance (`FillArcVertex`).\n" +
	`float2 round_corner(float2 pos, float4 arc, float distance) {
    return pos + arc.xy / 16384.0 * clamp(distance, arc.w, arc.z);
}
`

// `outline_corner`, a corner of the quad that draws a segment of an outline: an
// outline is two pixels wide.
@(private = "file")
OUTLINE_CORNER ::
	`
// The width of the outline in pixels.
static const float LINE_WIDTH = 2.0;

` +
	"// A corner of the quad that draws the segment from `start` to `end`, of clip\n" +
	`// space, as a wide line covers it: LINE_WIDTH pixels across its minor axis
// (vertically when it runs more across the screen than up it), from one end
// to the other, with the attributes of its end as a wide line's fragments get
` +
	"// them: `pos`, the end in pixels from the bottom left, and `t`, how far along\n" +
	`// the segment that is, from 0 at its start to 1 at its end.
float4 outline_corner(float4 start, float4 end, float2 corner, out float2 pos, out float t) {
    pos = (float2)0.0;
    t = 0.0;
    // The part of the segment in front of the camera, which the GPU clips
    // further: its ends have to be on screen to widen it.
    float near_w = max(start.w, end.w) * 1e-4;
    if (start.w <= near_w && end.w <= near_w) {
        return (float4)0.0;
    }
    float4 a = start;
    float4 b = end;
    float ta = 0.0;
    float tb = 1.0;
    if (a.w < near_w) {
        ta = (a.w - near_w) / (a.w - b.w);
        a = lerp(start, end, ta);
    }
    if (b.w < near_w) {
        tb = (start.w - near_w) / (start.w - b.w);
        b = lerp(start, end, tb);
    }

    float2 world = paintParams.world_size;
    float2 sa = (a.xy / a.w + 1.0) / 2.0 * world;
    float2 sb = (b.xy / b.w + 1.0) / 2.0 * world;
    float2 d = sb - sa;
    if (all(d == 0.0)) {
        return (float4)0.0;
    }
    float2 across = abs(d.x) >= abs(d.y) ? float2(0.0, 1.0) : float2(1.0, 0.0);
    float2 offset = across * (corner.y - 0.5) * LINE_WIDTH;

    bool at_end = corner.x != 0.0;
    float4 clip = at_end ? b : a;
    pos = at_end ? sb : sa;
    t = at_end ? tb : ta;
    return clip + float4(offset * 2.0 / world * clip.w, 0.0, 0.0);
}
`

// The `Varyings` of the pattern fills and their outlines, up to a field of the
// program's own and the closing brace.
@(private = "file")
PATTERN_VARYINGS :: `
struct Varyings {
    float4 position : SV_Position;
    float2 pos_a : TEXCOORD0;
    float2 pos_b : TEXCOORD1;
#if !defined(HAS_UNIFORM_u_color)
    float4 color : TEXCOORD2;
#endif
#if !defined(HAS_UNIFORM_u_pattern_from)
    nointerpolation float4 pattern_from : TEXCOORD3;
#endif
#if !defined(HAS_UNIFORM_u_pattern_to)
    nointerpolation float4 pattern_to : TEXCOORD4;
#endif
#if !defined(HAS_UNIFORM_u_opacity)
    float opacity : TEXCOORD5;
#endif
#ifdef PROJECTION_GLOBE
    float3 globe_normal : TEXCOORD7;
#endif
`

// The pattern's paint values and display size in the vertex stages.
@(private = "file")
PATTERN_VERTEX_SETUP :: `
#if !defined(HAS_UNIFORM_u_color)
    output.color = row_color(ROW_DATA, input.a_feature, drawableVector[ubo_index].row_layout, 4u, drawableVector[ubo_index].color_t);
#endif

#if defined(HAS_UNIFORM_u_pattern_from)
    float4 pattern_from = tilePropsVector[ubo_index].pattern_from;
#else
    float4 pattern_from = row_block(ROW_DATA, input.a_feature, drawableVector[ubo_index].row_layout, 16u);
    output.pattern_from = pattern_from;
#endif

#if defined(HAS_UNIFORM_u_pattern_to)
    float4 pattern_to = tilePropsVector[ubo_index].pattern_to;
#else
    float4 pattern_to = row_block(ROW_DATA, input.a_feature, drawableVector[ubo_index].row_layout, 16u);
    output.pattern_to = pattern_to;
#endif

#if !defined(HAS_UNIFORM_u_opacity)
    output.opacity = row_number(ROW_DATA, input.a_feature, drawableVector[ubo_index].row_layout, 12u, drawableVector[ubo_index].opacity_t);
#endif

#if defined(HAS_UNIFORM_u_pattern_pixel_ratio)
    float pixel_ratio_a = tilePropsVector[ubo_index].pixel_ratio_from;
    float pixel_ratio_b = tilePropsVector[ubo_index].pixel_ratio_to;
#else
    float pixel_ratio_a = row_number(ROW_DATA, input.a_feature, drawableVector[ubo_index].row_layout, 20u, 0.0);
    float pixel_ratio_b = row_number(ROW_DATA, input.a_feature, drawableVector[ubo_index].row_layout, 20u, 0.0);
#endif
    float2 display_size_a = (pattern_from.zw - pattern_from.xy) / pixel_ratio_a;
    float2 display_size_b = (pattern_to.zw - pattern_to.xy) / pixel_ratio_b;
`

// The vertex stage of `hlsl_fill_pattern` and `hlsl_fill_outline_pattern`: this,
// what the program adds, and `PATTERN_VERTEX_END`.
@(private = "file")
PATTERN_VERTEX ::
	`
Varyings main(VertexInput input) {
    Varyings output = (Varyings)0;` +
	PATTERN_VERTEX_SETUP +
	`
#ifndef ROUNDED_CORNERS
    float2 rounded_pos = float2(input.a_pos);
#else
    float2 rounded_pos = round_corner(float2(input.a_pos), float4(input.a_arc), drawableVector[ubo_index].corner_distance);
#endif
    output.position = projectTile(rounded_pos, rounded_pos);
#ifdef PROJECTION_GLOBE
    output.globe_normal = globeSurfaceNormal(rounded_pos, rounded_pos);
#endif

    output.pos_a = get_pattern_pos(drawableVector[ubo_index].pixel_coord_upper, drawableVector[ubo_index].pixel_coord_lower, props.from_scale * display_size_a, drawableVector[ubo_index].tile_ratio, rounded_pos);
    output.pos_b = get_pattern_pos(drawableVector[ubo_index].pixel_coord_upper, drawableVector[ubo_index].pixel_coord_lower, props.to_scale * display_size_b, drawableVector[ubo_index].tile_ratio, rounded_pos);
`

@(private = "file")
PATTERN_VERTEX_END :: `    return output;
}
`

// The fragment stage of the two patterns is these four in turn. An outline puts
// its own lines between them: what computes its `alpha`, and the factor
// `alpha` after the products of `PATTERN_FRAGMENT_SDF` and
// `PATTERN_FRAGMENT_MIX`.
@(private = "file")
PATTERN_FRAGMENT :: `
float4 main(Varyings input) : SV_Target {
    float4 fragColor = 0;
#if defined(HAS_UNIFORM_u_pattern_from)
    float4 pattern_from = tilePropsVector[ubo_index].pattern_from;
#else
    float4 pattern_from = input.pattern_from;
#endif

#if defined(HAS_UNIFORM_u_pattern_to)
    float4 pattern_to = tilePropsVector[ubo_index].pattern_to;
#else
    float4 pattern_to = input.pattern_to;
#endif

#if defined(HAS_UNIFORM_u_opacity)
    float opacity = props.opacity;
#else
    float opacity = input.opacity;
#endif

#if defined(HAS_UNIFORM_u_color)
    float4 color = props.color;
#else
    float4 color = input.color;
#endif

    float2 pattern_tl_a = pattern_from.xy;
    float2 pattern_br_a = pattern_from.zw;
    float2 pattern_tl_b = pattern_to.xy;
    float2 pattern_br_b = pattern_to.zw;
    float2 texsize = tilePropsVector[ubo_index].texsize;

    // A crossfade at 0 or 1 shows one pattern, so skip the other.
    float4 color1 = (float4)0.0;
    if (props.fade < 1.0) {
        float2 imagecoord = modulo(input.pos_a, 1.0);
        float2 pos = atlas_pos(pattern_tl_a / texsize, (pattern_br_a - pattern_tl_a) / texsize * imagecoord);
        color1 = image_texture.Sample(image_sampler, pos);
    }
    float4 color2 = (float4)0.0;
    if (props.fade > 0.0) {
        float2 imagecoord_b = modulo(input.pos_b, 1.0);
        float2 pos2 = atlas_pos(pattern_tl_b / texsize, (pattern_br_b - pattern_tl_b) / texsize * imagecoord_b);
        color2 = image_texture.Sample(image_sampler, pos2);
    }
`

@(private = "file")
PATTERN_FRAGMENT_SDF :: `
    if (tilePropsVector[ubo_index].sdf > 0.5) {
        float sdf_edge = (256.0 - 64.0) / 256.0;
        float sdf_gamma_a = max(fwidth(color1.a) * 0.5, 1.0 / 255.0 / 16.0);
        float sdf_gamma_b = max(fwidth(color2.a) * 0.5, 1.0 / 255.0 / 16.0);
        float sdf_alpha_a = smoothstep(sdf_edge - sdf_gamma_a, sdf_edge + sdf_gamma_a, color1.a);
        float sdf_alpha_b = smoothstep(sdf_edge - sdf_gamma_b, sdf_edge + sdf_gamma_b, color2.a);
        fragColor = lerp(color * sdf_alpha_a, color * sdf_alpha_b, props.fade)`

@(private = "file")
PATTERN_FRAGMENT_MIX :: ` * opacity;
    } else {
        fragColor = lerp(color1, color2, props.fade)`

@(private = "file")
PATTERN_FRAGMENT_END :: ` * opacity;
    }
#ifdef PROJECTION_GLOBE
    float ndotl = mln_globe_ndotl(input.globe_normal);
#else
    float ndotl = paintParams.light_ambient.w;
#endif
    return mln_fog(mln_light(fragColor, ndotl, props.lighting_mix), input.position);
}
`

@(private, rodata)
hlsl_fill := mln_gfx.Hlsl_Source {
	shared   = `
struct Varyings {
    float4 position : SV_Position;
#if !defined(HAS_UNIFORM_u_color)
    float4 color : TEXCOORD0;
#endif
#if !defined(HAS_UNIFORM_u_opacity)
    float opacity : TEXCOORD1;
#endif
#ifdef PROJECTION_GLOBE
    float3 globe_normal : TEXCOORD2;
#endif
};
`,
	vertex   = []string {
		ROUND_CORNER,
		`
Varyings main(VertexInput input) {
    Varyings output = (Varyings)0;
#if !defined(HAS_UNIFORM_u_color)
    output.color = row_color(ROW_DATA, input.a_feature, drawableVector[ubo_index].row_layout, 4u, drawableVector[ubo_index].color_t);
#endif

#if !defined(HAS_UNIFORM_u_opacity)
    output.opacity = row_number(ROW_DATA, input.a_feature, drawableVector[ubo_index].row_layout, 12u, drawableVector[ubo_index].opacity_t);
#endif

#ifndef ROUNDED_CORNERS
    float2 rounded_pos = float2(input.a_pos);
#else
    float2 rounded_pos = round_corner(float2(input.a_pos), float4(input.a_arc), drawableVector[ubo_index].corner_distance);
#endif
    output.position = projectTile(rounded_pos, rounded_pos);
#ifdef PROJECTION_GLOBE
    output.globe_normal = globeSurfaceNormal(rounded_pos, rounded_pos);
#endif
    return output;
}
`,
	},
	fragment = []string {
		`
float4 main(Varyings input) : SV_Target {
#if defined(HAS_UNIFORM_u_color)
    float4 color = props.color;
#else
    float4 color = input.color;
#endif

#if defined(HAS_UNIFORM_u_opacity)
    float opacity = props.opacity;
#else
    float opacity = input.opacity;
#endif

#ifdef PROJECTION_GLOBE
    float ndotl = mln_globe_ndotl(input.globe_normal);
#else
    float ndotl = paintParams.light_ambient.w;
#endif
    return mln_fog(mln_light(color * opacity, ndotl, props.lighting_mix), input.position);
}
`,
	},
}

// The interface between the stages of `hlsl_fill_outline` and of others.
@(private = "file")
FILL_OUTLINE_SHARED :: `
struct Varyings {
    float4 position : SV_Position;
#if !defined(HAS_UNIFORM_u_outline_color)
    float4 color : TEXCOORD0;
#endif
#if !defined(HAS_UNIFORM_u_opacity)
    float opacity : TEXCOORD1;
#endif
    float2 pos : TEXCOORD2;
#ifdef PROJECTION_GLOBE
    float3 globe_normal : TEXCOORD3;
#endif
};
`

// Its fragment stage, which others share.
@(private = "file", rodata)
fill_outline_fragment := [?]string {
	`
float4 main(Varyings input) : SV_Target {
#if defined(HAS_UNIFORM_u_outline_color)
    float4 color = props.outline_color;
#else
    float4 color = input.color;
#endif

#if defined(HAS_UNIFORM_u_opacity)
    float opacity = props.opacity;
#else
    float opacity = input.opacity;
#endif

    float dist = length(input.pos - input.position.xy);
    float alpha = 1.0 - smoothstep(0.0, 1.0, dist);
#ifdef PROJECTION_GLOBE
    float ndotl = mln_globe_ndotl(input.globe_normal);
#else
    float ndotl = paintParams.light_ambient.w;
#endif
    return mln_fog(mln_light(color * (alpha * opacity), ndotl, props.lighting_mix), input.position);
}
`,
}

// Not written after start.
@(private)
hlsl_fill_outline := mln_gfx.Hlsl_Source {
	shared   = FILL_OUTLINE_SHARED,
	vertex   = []string {
		ROUND_CORNER,
		`
Varyings main(VertexInput input) {
    Varyings output = (Varyings)0;
#if !defined(HAS_UNIFORM_u_outline_color)
    output.color = row_color(ROW_DATA, input.a_feature, drawableVector[ubo_index].row_layout, 8u, drawableVector[ubo_index].outline_color_t);
#endif

#if !defined(HAS_UNIFORM_u_opacity)
    output.opacity = row_number(ROW_DATA, input.a_feature, drawableVector[ubo_index].row_layout, 12u, drawableVector[ubo_index].opacity_t);
#endif

#ifndef ROUNDED_CORNERS
    float2 rounded_pos = float2(input.a_pos);
#else
    float2 rounded_pos = round_corner(float2(input.a_pos), float4(input.a_arc), drawableVector[ubo_index].corner_distance);
#endif
    output.position = projectTile(rounded_pos, rounded_pos);
#ifdef PROJECTION_GLOBE
    output.globe_normal = globeSurfaceNormal(rounded_pos, rounded_pos);
#endif

    // Pixel coordinates start at the top left.
    output.pos = (float2(1.0, -1.0) * output.position.xy / output.position.w + 1.0) / 2.0 * paintParams.world_size;
    return output;
}
`,
	},
	fragment = fill_outline_fragment[:],
}

@(private, rodata)
hlsl_fill_pattern := mln_gfx.Hlsl_Source {
	shared   = PATTERN_VARYINGS + "};\n",
	vertex   = []string{PATTERN_POS, ROUND_CORNER, PATTERN_VERTEX + PATTERN_VERTEX_END},
	fragment = []string{PATTERN_FRAGMENT + PATTERN_FRAGMENT_SDF + PATTERN_FRAGMENT_MIX + PATTERN_FRAGMENT_END},
}

// The interface between the stages of `hlsl_fill_outline_pattern` and of others.
@(private = "file")
FILL_OUTLINE_PATTERN_SHARED :: PATTERN_VARYINGS + "    float2 pos : TEXCOORD6;\n" + "};\n"

// Its fragment stage, which others share.
@(private = "file", rodata)
fill_outline_pattern_fragment := [?]string {
	PATTERN_FRAGMENT +
	`
    float dist = length(input.pos - input.position.xy);
    float alpha = 1.0 - smoothstep(0.0, 1.0, dist);
` +
	PATTERN_FRAGMENT_SDF +
	" * alpha" +
	PATTERN_FRAGMENT_MIX +
	" * alpha" +
	PATTERN_FRAGMENT_END,
}

// Not written after start.
@(private)
hlsl_fill_outline_pattern := mln_gfx.Hlsl_Source {
	shared   = FILL_OUTLINE_PATTERN_SHARED,
	vertex   = []string {
		PATTERN_POS,
		ROUND_CORNER,
		PATTERN_VERTEX +
		`    // Pixel coordinates start at the top left.
    output.pos = (float2(1.0, -1.0) * output.position.xy / output.position.w + 1.0) / 2.0 * paintParams.world_size;
` +
		PATTERN_VERTEX_END,
	},
	fragment = fill_outline_pattern_fragment[:],
}

// Not written after start.
@(private)
hlsl_fill_outline_instanced := mln_gfx.Hlsl_Source {
	shared   = FILL_OUTLINE_SHARED,
	vertex   = []string {
		OUTLINE_CORNER,
		ROUND_CORNER,
		`
Varyings main(VertexInput input) {
    Varyings output = (Varyings)0;
#ifndef ROUNDED_CORNERS
    float2 start = float2(input.a_outline_pos);
#else
    float2 start = round_corner(float2(input.a_outline_pos), float4(input.a_outline_pos_arc), drawableVector[ubo_index].corner_distance);
#endif
#ifndef ROUNDED_CORNERS
    float2 end = float2(input.a_outline_end);
#else
    float2 end = round_corner(float2(input.a_outline_end), float4(input.a_outline_end_arc), drawableVector[ubo_index].corner_distance);
#endif
    if (all(start == end)) {
        return output;
    }

#if !defined(HAS_UNIFORM_u_outline_color)
    output.color = row_color(ROW_DATA, input.a_feature, drawableVector[ubo_index].row_layout, 8u, drawableVector[ubo_index].outline_color_t);
#endif

#if !defined(HAS_UNIFORM_u_opacity)
    output.opacity = row_number(ROW_DATA, input.a_feature, drawableVector[ubo_index].row_layout, 12u, drawableVector[ubo_index].opacity_t);
#endif

    float2 pos;
    float t;
    output.position = outline_corner(projectTile(start, start), projectTile(end, end), float2(input.a_pos), pos, t);
#ifdef PROJECTION_GLOBE
    float2 globe_pos = lerp(start, end, t);
    output.globe_normal = globeSurfaceNormal(globe_pos, globe_pos);
#endif

    // Pixel coordinates start at the top left.
    output.pos = float2(pos.x, paintParams.world_size.y - pos.y);
    return output;
}
`,
	},
	fragment = fill_outline_fragment[:],
}

// Not written after start.
@(private)
hlsl_fill_outline_pulled := mln_gfx.Hlsl_Source {
	shared   = FILL_OUTLINE_SHARED,
	vertex   = []string {
		`
float2 tile_position(const uint word) {
    return float2(int(word << 16u) >> 16, int(word) >> 16);
}
`,
		OUTLINE_CORNER,
		`
Varyings main(uint vertex_id : SV_VertexID, uint instance_id : SV_InstanceID) {
    Varyings output = (Varyings)0;

    // Four vertices a segment, in the order of the instanced quad's corners. The draw's
` +
		"    // first segment is its instance index (`RenderStaticData::pulled_quads_segments`).\n" +
		`    const uint segment = (instance_id + first_instance) + (vertex_id + first_vertex) / 4u;
    const uint vertex_at = segment << (drawableVector[ubo_index].row_layout >> 31u);
    const uint start_word = outlineVertices[vertex_at];
    const uint end_word = outlineEnds[segment];
    if (start_word == end_word) {
        return output;
    }
    const uint quad_corner = (vertex_id + first_vertex) % 4u;

#ifndef HAS_UNIFORM_u_outline_color
    output.color = row_color(ROW_DATA, outlineVertices[vertex_at + 1u], drawableVector[ubo_index].row_layout, 8u, drawableVector[ubo_index].outline_color_t);
#endif
#ifndef HAS_UNIFORM_u_opacity
    output.opacity = row_number(ROW_DATA, outlineVertices[vertex_at + 1u], drawableVector[ubo_index].row_layout, 12u, drawableVector[ubo_index].opacity_t);
#endif

    // The fill's vertices and the ends of the outline segments that start at
    // them, a word each: x and y in its halves.
    const float2 start = tile_position(start_word);
    const float2 end = tile_position(end_word);
    const float2 corner = float2(float(quad_corner >> 1u), float(quad_corner & 1u));
    float2 pos;
    float t;
    output.position = outline_corner(projectTile(start, start), projectTile(end, end), corner, pos, t);
#ifdef PROJECTION_GLOBE
    float2 globe_pos = lerp(start, end, t);
    output.globe_normal = globeSurfaceNormal(globe_pos, globe_pos);
#endif

    // Pixel coordinates start at the top left.
    output.pos = float2(pos.x, paintParams.world_size.y - pos.y);
    return output;
}
`,
	},
	fragment = fill_outline_fragment[:],
}

// Not written after start.
@(private)
hlsl_fill_outline_pattern_instanced := mln_gfx.Hlsl_Source {
	shared   = FILL_OUTLINE_PATTERN_SHARED,
	vertex   = []string {
		PATTERN_POS,
		OUTLINE_CORNER,
		ROUND_CORNER,
		`
Varyings main(VertexInput input) {
    Varyings output = (Varyings)0;
#ifndef ROUNDED_CORNERS
    float2 start = float2(input.a_outline_pos);
#else
    float2 start = round_corner(float2(input.a_outline_pos), float4(input.a_outline_pos_arc), drawableVector[ubo_index].corner_distance);
#endif
#ifndef ROUNDED_CORNERS
    float2 end = float2(input.a_outline_end);
#else
    float2 end = round_corner(float2(input.a_outline_end), float4(input.a_outline_end_arc), drawableVector[ubo_index].corner_distance);
#endif
    if (all(start == end)) {
        return output;
    }
`,
		PATTERN_VERTEX_SETUP,
		`
    float2 pos;
    float t;
    output.position = outline_corner(projectTile(start, start), projectTile(end, end), float2(input.a_pos), pos, t);

    float2 position = lerp(start, end, t);
#ifdef PROJECTION_GLOBE
    output.globe_normal = globeSurfaceNormal(position, position);
#endif
    output.pos_a = get_pattern_pos(drawableVector[ubo_index].pixel_coord_upper, drawableVector[ubo_index].pixel_coord_lower, props.from_scale * display_size_a, drawableVector[ubo_index].tile_ratio, position);
    output.pos_b = get_pattern_pos(drawableVector[ubo_index].pixel_coord_upper, drawableVector[ubo_index].pixel_coord_lower, props.to_scale * display_size_b, drawableVector[ubo_index].tile_ratio, position);
    // Pixel coordinates start at the top left.
    output.pos = float2(pos.x, paintParams.world_size.y - pos.y);
    return output;
}
`,
	},
	fragment = fill_outline_pattern_fragment[:],
}
