package mln_plugins_debug_overlays

// The program both overlays draw with: solid-colored triangles whose vertices
// are in logical pixels from the view's top-left corner.

import mln_plugin "mln:plugin_sdk"

when ODIN_OS == .Darwin {
	// A raw string cannot hold a backtick, so those of the comment are joined
	// in.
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
