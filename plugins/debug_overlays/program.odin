package mln_plugins_debug_overlays

// The program both overlays draw with: solid-colored triangles whose vertices
// are in logical pixels from the view's top-left corner.

import mln_plugin "mln:plugin_sdk"

// The WGSL's and the MSL's comments quote names in backticks, which a raw
// string cannot hold, so those are joined in.

@(private = "file")
WGSL_VERTEX ::
	`
struct VertexOutput {
    @builtin(position) position: vec4<f32>,
    @location(0) color: vec4<f32>,
};

@vertex
fn main(in: VertexInput) -> VertexOutput {
    var out: VertexOutput;
    // ` +
	"`" +
	`units_to_pixels` +
	"`" +
	` is half the view's size in logical pixels, its y
    // negated: down the view is down clip space.
    out.position = vec4<f32>(in.pos / paintParams.units_to_pixels + vec2<f32>(-1.0, 1.0), 0.0, 1.0);
    out.color = in.color;
    return out;
}
`

@(private = "file")
WGSL_FRAGMENT :: `
struct FragmentInput {
    @location(0) color: vec4<f32>,
};

@fragment
fn main(in: FragmentInput) -> @location(0) vec4<f32> {
    return in.color;
}
`

when ODIN_OS == .Darwin {
	@(private = "file")
	MSL ::
		`
struct FragmentStage {
    float4 position [[position, invariant]];
    float4 color;
};

FragmentStage vertex vertexMain(thread const VertexStage vertx [[stage_in]] MLN_VERTEX_BINDINGS) {
    // ` +
		"`" +
		`units_to_pixels` +
		"`" +
		` is half the view's size in logical pixels, its y
    // negated: down the view is down clip space.
    return {
        .position = float4(vertx.pos / paintParams.units_to_pixels + float2(-1.0, 1.0), 0.0, 1.0),
        .color = vertx.color,
    };
}

half4 fragment fragmentMain(FragmentStage in [[stage_in]] MLN_FRAGMENT_BINDINGS) {
    return half4(in.color);
}
`
}

@(private)
create_program :: proc(host: ^mln_plugin.Host, name: string) -> (program: ^mln_plugin.Program, err: mln_plugin.Error) {
	attributes := [?]mln_plugin.Attribute_Desc{{name = "pos", format = .Float2}, {name = "color", format = .Float4}}
	desc := mln_plugin.Program_Desc {
		name         = name,
		paint_params = mln_plugin.Shader_Stages.Vertex,
		projection   = .None,
		attributes   = attributes[:],
	}
	when mln_plugin.FEATURE_WGSL {
		desc.wgsl = mln_plugin.Wgsl_Source {
			vertex   = WGSL_VERTEX,
			fragment = WGSL_FRAGMENT,
		}
	}
	when mln_plugin.FEATURE_HLSL {
		desc.hlsl = mln_plugin.Hlsl_Source {
			shared   = HLSL_SHARED,
			vertex   = HLSL_VERTEX,
			fragment = HLSL_FRAGMENT,
		}
	}
	when ODIN_OS == .Darwin {
		desc.msl = mln_plugin.Msl_Source {
			vertex_main_function   = "vertexMain",
			fragment_main_function = "fragmentMain",
			source                 = MSL,
			fast_math              = true,
		}
	}
	return mln_plugin.host_create_program(host, &desc)
}
