package mln_builtins

// The WGSL of the conformance cases' programs.

@(require) import mln_engine "mln:engine" // feature: gpu-conformance
@(require) import mln_gfx "mln:gfx" // feature: gpu-conformance

when FEATURE_GPU_CONFORMANCE {
	// For the backend conformance cases: quads at clip positions,
	// each vertex colored by the texel of `image` it names, which the
	// vertex stage loads.
	@(private, rodata)
	wgsl_vertex_texel := mln_gfx.Wgsl_Source {
		vertex   = `
struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) color: vec4<f32>,
};

@vertex
fn main(in: VertexInput) -> VertexOutput {
    var out: VertexOutput;
    out.position = vec4<f32>(vec2<f32>(in.pos_texel.xy), 0.0, 1.0);
    out.color = textureLoad(image, in.pos_texel.zw, 0);
    return out;
}
`,
		fragment = `
@fragment
fn main(@location(0) color: vec4<f32>) -> @location(0) vec4<f32> {
    return color;
}
`,
	}

	// For the backend conformance cases: probes of the terrain's
	// height rule. Each probe is a quad at clip positions whose vertices read
	// the height at a place of a tile, and whose fragments write that height's
	// bits, least significant byte first, as the texel's channels.
	@(private, rodata)
	wgsl_terrain_probe := mln_gfx.Wgsl_Source {
		vertex   = `
struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) @interpolate(flat) height: f32,
};

@vertex
fn main(in: VertexInput) -> VertexOutput {
    var out: VertexOutput;
    out.position = vec4<f32>(in.pos.xy, 0.0, 1.0);
    out.height = ground_height(in.pos.zw, in.dem_coords);
    return out;
}
`,
		fragment = `
@fragment
fn main(@location(0) @interpolate(flat) height: f32) -> @location(0) vec4<f32> {
    let bits = bitcast<u32>(height);
    let bytes = vec4<u32>(bits, bits >> 8u, bits >> 16u, bits >> 24u) & vec4<u32>(255u);
    return vec4<f32>(bytes) / 255.0;
}
`,
		prelude  = mln_engine.TERRAIN_WGSL_PRELUDE,
	}

	// For the backend conformance cases: samples `shadow` with a hardware
	// comparison sampler at reference depth 0.5.
	@(private, rodata)
	wgsl_depth_compare := mln_gfx.Wgsl_Source {
		vertex   = `
struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) uv: vec2<f32>,
};

@vertex
fn main(in: VertexInput) -> VertexOutput {
    var out: VertexOutput;
    out.position = vec4<f32>(in.pos_uv.xy, 0.0, 1.0);
    out.uv = in.pos_uv.zw;
    return out;
}
`,
		fragment = `
@fragment
fn main(@location(0) uv: vec2<f32>) -> @location(0) vec4<f32> {
    let lit = textureSampleCompareLevel(shadow, shadow_sampler, uv, 0.5);
    return vec4<f32>(lit, lit, lit, 1.0);
}
`,
	}
}
