package mln_builtins

// The GLSL (for Vulkan, OpenGL, and OpenGL ES) of the backgrounds'
// programs.

import mln_gfx "mln:gfx"

when FEATURE_LAYER_BACKGROUND {
	@(private = "file")
	PATTERN_POS :: GLSL_PATTERN_POS
} else {
	@(private = "file")
	PATTERN_POS :: ""
}

@(private, rodata)
glsl_background := mln_gfx.Glsl_Source {
	vertex   = `
#ifdef PROJECTION_GLOBE
MLN_LOC(0) out highp vec3 v_globe_normal;
#endif

void main() {
    gl_Position = projectTile(vec2(a_pos), vec2(a_pos));
#ifdef PROJECTION_GLOBE
    v_globe_normal = globeSurfaceNormal(vec2(a_pos), vec2(a_pos));
#endif
}
`,
	fragment = `
#ifdef PROJECTION_GLOBE
MLN_LOC(0) in highp vec3 v_globe_normal;
#endif

void main() {
#ifdef PROJECTION_GLOBE
    highp float ndotl = mln_globe_ndotl(v_globe_normal);
#else
    highp float ndotl = paintParams.light_ambient.w;
#endif
    fragColor = mln_fog(mln_light(props.color * props.opacity, ndotl, props.lighting_mix), gl_FragCoord.w);
}
`,
}

// Not written after start.
@(private)
glsl_background_es := mln_gfx.glsl_source_es(&glsl_background, &mln_gfx.glsl_es_declarations_default)

@(private, rodata)
glsl_background_pattern := mln_gfx.Glsl_Source {
	vertex   = PATTERN_POS + `

MLN_LOC(0) out highp vec2 v_pos_a;
MLN_LOC(1) out highp vec2 v_pos_b;
#ifdef PROJECTION_GLOBE
MLN_LOC(2) out highp vec3 v_globe_normal;
#endif

void main() {
    v_pos_a = get_pattern_pos(MLN_ELEM(drawableVector).pixel_coord_upper,
                              MLN_ELEM(drawableVector).pixel_coord_lower,
                              props.scale_a * props.pattern_size_a,
                              MLN_ELEM(drawableVector).tile_units_to_pixels,
                              vec2(a_pos));
    v_pos_b = get_pattern_pos(MLN_ELEM(drawableVector).pixel_coord_upper,
                              MLN_ELEM(drawableVector).pixel_coord_lower,
                              props.scale_b * props.pattern_size_b,
                              MLN_ELEM(drawableVector).tile_units_to_pixels,
                              vec2(a_pos));

    gl_Position = projectTile(vec2(a_pos), vec2(a_pos));
#ifdef PROJECTION_GLOBE
    v_globe_normal = globeSurfaceNormal(vec2(a_pos), vec2(a_pos));
#endif
}
`,
	fragment = `
MLN_LOC(0) in highp vec2 v_pos_a;
MLN_LOC(1) in highp vec2 v_pos_b;
#ifdef PROJECTION_GLOBE
MLN_LOC(2) in highp vec3 v_globe_normal;
#endif

void main() {
    // A crossfade at 0 or 1 shows one pattern, so skip the other.
    vec4 color1 = vec4(0.0);
    if (props.mix < 1.0) {
        vec2 imagecoord = mod(v_pos_a, 1.0);
        highp vec2 pos = atlas_pos(props.pattern_tl_a / props.texsize, (props.pattern_br_a - props.pattern_tl_a) / props.texsize * imagecoord);
        color1 = texture(u_image, pos);
    }
    vec4 color2 = vec4(0.0);
    if (props.mix > 0.0) {
        vec2 imagecoord_b = mod(v_pos_b, 1.0);
        highp vec2 pos2 = atlas_pos(props.pattern_tl_b / props.texsize, (props.pattern_br_b - props.pattern_tl_b) / props.texsize * imagecoord_b);
        color2 = texture(u_image, pos2);
    }

#ifdef PROJECTION_GLOBE
    highp float ndotl = mln_globe_ndotl(v_globe_normal);
#else
    highp float ndotl = paintParams.light_ambient.w;
#endif
    fragColor = mln_fog(mln_light(mix(color1, color2, props.mix) * props.opacity, ndotl, props.lighting_mix), gl_FragCoord.w);
}
`,
}

// Not written after start.
@(private)
glsl_background_pattern_es := mln_gfx.glsl_source_es(&glsl_background_pattern, &mln_gfx.glsl_es_declarations_default)
