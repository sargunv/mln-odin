package mln_builtins

// The MSL of the programs that only the conformance cases draw with.

@(require) import mln_engine "mln:engine" // feature: gpu-conformance
@(require) import mln_gfx "mln:gfx" // feature: gpu-conformance

when FEATURE_GPU_CONFORMANCE {
	// For the backend conformance cases: quads at clip positions,
	// each vertex colored by the texel of `image` it names, which the vertex
	// function reads.
	@(private, rodata)
	msl_vertex_texel := mln_gfx.Msl_Source {
		vertex_main_function   = "vertexMain",
		fragment_main_function = "fragmentMain",
		source                 = `

struct FragmentStage {
    float4 position [[position, invariant]];
    float4 color;
};

FragmentStage vertex vertexMain(thread const VertexStage vertx [[stage_in]] MLN_VERTEX_BINDINGS) {
    return {
        .position = float4(float2(vertx.pos_texel.xy), 0.0, 1.0),
        .color = image.read(uint2(vertx.pos_texel.zw)),
    };
}

half4 fragment fragmentMain(FragmentStage in [[stage_in]] MLN_FRAGMENT_BINDINGS) {
    return half4(in.color);
}
`,
		fast_math              = true,
	}

	// What follows the engine's `ground_height` in `msl_terrain_probe`'s
	// source.
	@(private = "file")
	TERRAIN_PROBE_STAGES :: `

struct FragmentStage {
    float4 position [[position, invariant]];
    float height [[flat]];
};

FragmentStage vertex vertexMain(thread const VertexStage vertx [[stage_in]] MLN_VERTEX_BINDINGS) {
    return {
        .position = float4(vertx.pos.xy, 0.0, 1.0),
        .height = ground_height(vertx.pos.zw, vertx.dem_coords, ground_dem, terrain),
    };
}

float4 fragment fragmentMain(FragmentStage in [[stage_in]] MLN_FRAGMENT_BINDINGS) {
    const uint bits = as_type<uint>(in.height);
    const uint4 bytes = uint4(bits, bits >> 8, bits >> 16, bits >> 24) & uint4(255);
    return float4(bytes) / 255.0;
}
`

	// For the backend conformance cases: probes of the terrain's
	// height rule. Each probe is a quad at clip positions whose vertices read the
	// height at a place of a tile, and whose fragments write that height's bits,
	// least significant byte first, as the texel's channels.
	@(private, rodata)
	msl_terrain_probe := mln_gfx.Msl_Source {
		vertex_main_function   = "vertexMain",
		fragment_main_function = "fragmentMain",
		source                 = mln_engine.TERRAIN_MSL_GROUND_HEIGHT + TERRAIN_PROBE_STAGES,
		// Fast math would let the compiler fuse or reorder the f32 operations of
		// the terrain's height rule, which the CPU does one at a time, in order
		// (engine's tile_dem.odin).
	}

	// For the backend conformance cases: samples `shadow` with a hardware
	// comparison sampler at reference depth 0.5.
	@(private, rodata)
	msl_depth_compare := mln_gfx.Msl_Source {
		vertex_main_function   = "vertexMain",
		fragment_main_function = "fragmentMain",
		source                 = `

struct FragmentStage {
    float4 position [[position, invariant]];
    float2 uv;
};

FragmentStage vertex vertexMain(thread const VertexStage vertx [[stage_in]] MLN_VERTEX_BINDINGS) {
    return {
        .position = float4(vertx.pos_uv.xy, 0.0, 1.0),
        .uv = vertx.pos_uv.zw,
    };
}

half4 fragment fragmentMain(FragmentStage in [[stage_in]] MLN_FRAGMENT_BINDINGS) {
    const float lit = shadow.sample_compare(shadow_sampler, in.uv, 0.5);
    return half4(lit, lit, lit, 1.0);
}
`,
		fast_math              = true,
	}

}
