package mln_builtins

// The HLSL of the backend conformance cases' programs.

@(require) import mln_engine "mln:engine" // feature: gpu-conformance
@(require) import mln_gfx "mln:gfx" // feature: gpu-conformance

when FEATURE_GPU_CONFORMANCE {
	@(private, rodata)
	hlsl_vertex_texel := mln_gfx.Hlsl_Source {
		shared   = `
struct Varyings {
    float4 position : SV_Position;
    float4 color : TEXCOORD0;
};
`,
		vertex   = []string {
			`
Varyings main(VertexInput input) {
    Varyings output = (Varyings)0;
    output.color = image_texture.Load(int3(int2(input.a_pos_texel.zw), 0));
    output.position = float4(float2(input.a_pos_texel.xy), 0.0, 1.0);
    return output;
}
`,
		},
		fragment = []string{`
float4 main(Varyings input) : SV_Target {
    return input.color;
}
`},
	}

	@(private, rodata)
	hlsl_terrain_probe := mln_gfx.Hlsl_Source {
		shared   = `
struct Varyings {
    float4 position : SV_Position;
    nointerpolation float height : TEXCOORD0;
};
`,
		vertex   = []string {
			mln_engine.TERRAIN_HLSL_GROUND_HEIGHT,
			`
Varyings main(VertexInput input) {
    Varyings output = (Varyings)0;
    output.height = ground_height(input.a_pos.zw, input.a_dem_coords);
    output.position = float4(input.a_pos.xy, 0.0, 1.0);
    return output;
}
`,
		},
		fragment = []string {
			`
float4 main(Varyings input) : SV_Target {
    // Preserve the exact height bits through the RGBA8 readback.
    uint bits = asuint(input.height);
    uint4 bytes = uint4(bits, bits >> 8u, bits >> 16u, bits >> 24u) & (uint4)255u;
    return float4(bytes) / 255.0;
}
`,
		},
	}

	@(private, rodata)
	hlsl_depth_compare := mln_gfx.Hlsl_Source {
		shared   = `
struct Varyings {
    float4 position : SV_Position;
    float2 uv : TEXCOORD0;
};
`,
		vertex   = []string {
			`
Varyings main(VertexInput input) {
    Varyings output = (Varyings)0;
    output.uv = input.a_pos_uv.zw;
    output.position = float4(input.a_pos_uv.xy, 0.0, 1.0);
    return output;
}
`,
		},
		fragment = []string {
			`
float4 main(Varyings input) : SV_Target {
    float lit = shadow_texture.SampleCmpLevelZero(shadow_sampler, input.uv, 0.5);
    return float4(lit, lit, lit, 1.0);
}
`,
		},
	}

}
