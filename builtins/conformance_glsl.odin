package mln_builtins

// The GLSL (for Vulkan, OpenGL, and OpenGL ES) of the programs that
// only the conformance cases draw with.

import mln_engine "mln:engine"
import mln_gfx "mln:gfx"

// The DEM, which GL ES samples at `highp`. Not written after start.
@(private = "file")
glsl_terrain_probe_declarations := mln_gfx.Glsl_Es_Declarations {
	highp_samplers = {"ground_dem"},
}

// The texture, which GL ES samples at `highp`. Not written after start.
@(private = "file")
glsl_vertex_texel_declarations := mln_gfx.Glsl_Es_Declarations {
	highp_samplers = {"image"},
}

// For the backend conformance cases: quads at clip positions,
// each vertex colored by the texel of `u_image` it names, which the vertex
// stage fetches without a sampler.
@(private, rodata)
glsl_vertex_texel := mln_gfx.Glsl_Source {
	vertex   = `

MLN_LOC(0) out vec4 v_color;

void main() {
    v_color = texelFetch(u_image, ivec2(a_pos_texel.zw), 0);
    gl_Position = vec4(vec2(a_pos_texel.xy), 0.0, 1.0);
}
`,
	fragment = `

MLN_LOC(0) in vec4 v_color;

void main() {
    fragColor = v_color;
}
`,
}

// Not written after start.
@(private)
glsl_vertex_texel_es := mln_gfx.glsl_source_es(&glsl_vertex_texel, &glsl_vertex_texel_declarations)

// For the backend conformance cases: probes of the terrain's
// height rule. Each probe is a quad at clip positions whose vertices read
// the height at a place of a tile, and whose fragments write that height's
// bits, least significant byte first, as the texel's channels.
@(private, rodata)
glsl_terrain_probe := mln_gfx.Glsl_Source {
	vertex   = mln_engine.TERRAIN_GLSL_TERRAIN_PROPS + `

MLN_LOC(0) flat out highp float v_height;

void main() {
    v_height = ground_height(a_pos.zw, a_dem_coords);
    gl_Position = vec4(a_pos.xy, 0.0, 1.0);
}
`,
	fragment = `

MLN_LOC(0) flat in highp float v_height;

void main() {
    // A fragment shader's integers are mediump unless said otherwise, which
    // Mesa lowers to 16 bits.
    highp uint bits = floatBitsToUint(v_height);
    highp uvec4 bytes = uvec4(bits, bits >> 8u, bits >> 16u, bits >> 24u) & uvec4(255u);
    fragColor = vec4(bytes) / 255.0;
}
`,
}

// Not written after start.
@(private)
glsl_terrain_probe_es := mln_gfx.glsl_source_es(&glsl_terrain_probe, &glsl_terrain_probe_declarations)

// For the backend conformance cases: samples `u_shadow` with a hardware
// comparison sampler at reference depth 0.5.
@(private, rodata)
glsl_depth_compare := mln_gfx.Glsl_Source {
	vertex   = `

MLN_LOC(0) out vec2 v_uv;

void main() {
    v_uv = a_pos_uv.zw;
    gl_Position = vec4(a_pos_uv.xy, 0.0, 1.0);
}
`,
	fragment = `

MLN_LOC(0) in vec2 v_uv;

void main() {
    float lit = MLN_SAMPLE_SHADOW(u_shadow, vec3(v_uv, 0.5));
    fragColor = vec4(lit, lit, lit, 1.0);
}
`,
}

// Not written after start.
@(private)
glsl_depth_compare_es := mln_gfx.glsl_source_es(&glsl_depth_compare, &mln_gfx.glsl_es_declarations_default)
