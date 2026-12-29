package mln_plugins_space

import "base:intrinsics"
import "core:mem"
import "core:slice"
import mln_plugin "mln:plugin_sdk"

@(private)
Stars :: struct {
	projection: [16]f32,
	color:      [4]f32,
	// Pole direction and inverse angular width (zero for uniform).
	band:       [4]f32,
	// Diameter in clip units, blur, size variation.
	shape:      [4]f32,
	// Target population, seed, brightness variation, twinkle amplitude.
	population: [4]f32,
	// Twinkle phase, sprite mode, aspect ratio and density map flag.
	appearance: [4]f32,
}
#assert(!intrinsics.type_struct_has_implicit_padding(Stars))
#assert(size_of(Stars) == 144)
#assert(offset_of(Stars, projection) == 0)
#assert(offset_of(Stars, color) == 64)
#assert(offset_of(Stars, band) == 80)
#assert(offset_of(Stars, shape) == 96)
#assert(offset_of(Stars, population) == 112)
#assert(offset_of(Stars, appearance) == 128)

// Registers the starfield's program with `host`. Free the result with
// `mln_plugin.program_destroy`.
@(private)
starfield :: proc(host: ^mln_plugin.Host) -> (program: ^mln_plugin.Program, err: mln_plugin.Error) {
	members := [?]mln_plugin.Block_Member {
		{"projection", mln_plugin.Block_Member_Type_Mat4{}, u32(offset_of(Stars, projection))},
		{"color", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Stars, color))},
		{"band", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Stars, band))},
		{"shape", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Stars, shape))},
		{"population", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Stars, population))},
		{"appearance", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Stars, appearance))},
	}
	block := mln_plugin.Block_Desc {
		name      = "StarfieldUBO",
		byte_size = size_of(Stars),
		members   = members[:],
	}
	instances := [?]mln_plugin.Attribute_Desc{{name = "slot", format = .Float}}
	textures := [?]mln_plugin.Texture_Desc {
		{name = "sprite_tex", read = .Filtered, stages = .Fragment, variants = mln_plugin.Variants_All{}},
		{name = "density_tex", read = .Filtered, stages = .Vertex, variants = mln_plugin.Variants_All{}},
	}
	return create(host, "StarfieldShader", block, instances[:], textures[:], STARS_WGSL, STARS_MSL, STARS_HLSL)
}

// The uniform block of the backdrop's program.
@(private)
Program_Backdrop :: struct {
	rays:      [16]f32,
	color:     [4]f32,
	end_color: [4]f32,
	// Screen-space axis, gradient kind and first stop.
	axis:      [4]f32,
	// Inverse stop interval and panorama opacity.
	params:    [4]f32,
}
#assert(!intrinsics.type_struct_has_implicit_padding(Program_Backdrop))
#assert(size_of(Program_Backdrop) == 128)
#assert(offset_of(Program_Backdrop, rays) == 0)
#assert(offset_of(Program_Backdrop, color) == 64)
#assert(offset_of(Program_Backdrop, end_color) == 80)
#assert(offset_of(Program_Backdrop, axis) == 96)
#assert(offset_of(Program_Backdrop, params) == 112)

// Registers the backdrop's program with `host`. Free the result with
// `mln_plugin.program_destroy`.
@(private)
backdrop :: proc(host: ^mln_plugin.Host) -> (program: ^mln_plugin.Program, err: mln_plugin.Error) {
	members := [?]mln_plugin.Block_Member {
		{"rays", mln_plugin.Block_Member_Type_Mat4{}, u32(offset_of(Program_Backdrop, rays))},
		{"color", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Program_Backdrop, color))},
		{"end_color", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Program_Backdrop, end_color))},
		{"axis", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Program_Backdrop, axis))},
		{"params", mln_plugin.Block_Member_Type_Vec4{}, u32(offset_of(Program_Backdrop, params))},
	}
	block := mln_plugin.Block_Desc {
		name      = "BackdropUBO",
		byte_size = size_of(Program_Backdrop),
		members   = members[:],
	}
	textures := [?]mln_plugin.Texture_Desc {
		{name = "sky_tex", read = .Filtered, stages = .Fragment, variants = mln_plugin.Variants_All{}},
	}
	return create(host, "BackdropShader", block, nil, textures[:], BACKDROP_WGSL, BACKDROP_MSL, BACKDROP_HLSL)
}

// Registers a program of `block`'s `props` uniform buffer, the `corner`
// attribute, `instances` and `textures`, with the shader text `wgsl` where
// WebGPU can draw it, `msl` on Apple platforms and `hlsl` on Windows.
@(private = "file")
create :: proc(
	host: ^mln_plugin.Host,
	name: string,
	block: mln_plugin.Block_Desc,
	instances: []mln_plugin.Attribute_Desc,
	textures: []mln_plugin.Texture_Desc,
	wgsl: mln_plugin.Wgsl_Source,
	msl: string,
	hlsl: mln_plugin.Hlsl_Source,
) -> (
	program: ^mln_plugin.Program,
	err: mln_plugin.Error,
) {
	buffers := [?]mln_plugin.Buffer_Desc {
		{
			name = "props",
			kind = .Uniform,
			slot = 0,
			stages = .Both,
			variants = mln_plugin.Variants_All{},
			block = block,
		},
	}
	attributes := [?]mln_plugin.Attribute_Desc{{name = "corner", format = .Short2}}
	desc := mln_plugin.Program_Desc {
		name                = name,
		buffers             = buffers[:],
		projection          = .None,
		attributes          = attributes[:],
		instance_attributes = instances,
		textures            = textures,
	}
	when mln_plugin.FEATURE_WGSL {
		desc.wgsl = wgsl
	}
	when mln_plugin.FEATURE_HLSL {
		desc.hlsl = hlsl
	}
	when ODIN_OS == .Darwin {
		desc.msl = mln_plugin.Msl_Source {
			vertex_main_function   = "vertexMain",
			fragment_main_function = "fragmentMain",
			source                 = msl,
			fast_math              = true,
		}
	}
	return mln_plugin.host_create_program(host, &desc)
}

// The variant and instance count a mesh was built for, and the mesh.
@(private = "file")
Built_Quad :: struct {
	variant: mln_plugin.Projection_Variant,
	count:   Maybe(u32),
	mesh:    ^mln_plugin.Mesh, // Owned.
}

// Reuse one mesh across frames, including density changes within its capacity.
@(private)
Quad :: struct {
	built: Maybe(Built_Quad),
}

// Returns the mesh for the current projection variant and instance `count`,
// rebuilding it only when either changed. The mesh is borrowed: valid until
// the next `quad_mesh` or `quad_destroy`.
@(private)
quad_mesh :: proc(
	quad: ^Quad,
	cx: ^mln_plugin.Prepare_Cx(struct {}),
	program: ^mln_plugin.Program,
	count: Maybe(u32),
) -> (
	mesh: ^mln_plugin.Mesh,
	err: mln_plugin.Error,
) {
	variant := cx.projection_variant
	if built, ok := &quad.built.?; !ok || built.variant != variant || built.count != count {
		res := mln_plugin.prepare_cx_resources(cx)
		corners := [4][2]i16{{-1, -1}, {1, -1}, {-1, 1}, {1, 1}}
		vertices := mln_plugin.resources_create_vertices(res, mem.ptr_to_bytes(&corners), 4, 4) or_return
		defer mln_plugin.vertex_buffer_destroy(vertices)
		indexes := mln_plugin.resources_quad_indexes(res) or_return
		defer mln_plugin.index_buffer_destroy(indexes)
		slots: ^mln_plugin.Vertex_Buffer
		defer mln_plugin.vertex_buffer_destroy(slots)
		binding: [1]mln_plugin.Vertex_Binding
		attributes := [?]mln_plugin.Vertex_Attribute{{"slot", .Float, 0}}
		instances: []mln_plugin.Vertex_Binding
		if n, has_count := count.?; has_count {
			ranks := make([]f32, n, context.temp_allocator)
			for &rank, i in ranks {
				rank = f32(i)
			}
			slots = mln_plugin.resources_create_vertices(res, slice.to_bytes(ranks), len(ranks), 4) or_return
			binding = {{buffer = slots, stride = 4, attributes = attributes[:]}}
			instances = binding[:]
		}
		corner_attributes := [?]mln_plugin.Vertex_Attribute{{"corner", .Short2, 0}}
		vertex_bindings := [?]mln_plugin.Vertex_Binding {
			{buffer = vertices, stride = 4, attributes = corner_attributes[:]},
		}
		range := mln_plugin.draw_range_indexes(6)
		range.instance_count = count.? or_else 1
		ranges := [?]mln_plugin.Draw_Range{range}
		desc := mln_plugin.Mesh_Desc {
			program            = program,
			projection_variant = variant,
			color_mode         = .Destination_Over,
			cull_face_mode     = mln_plugin.CULL_FACE_MODE_DISABLED,
			draw_mode          = mln_plugin.Draw_Mode_Triangles{},
			vertex_bindings    = vertex_bindings[:],
			vertex_count       = 4,
			instance_bindings  = instances,
			indexes            = indexes,
			ranges             = ranges[:],
		}
		new_mesh := mln_plugin.resources_create_mesh(res, &desc) or_return
		quad_destroy(quad)
		quad.built = Built_Quad{variant, count, new_mesh}
	}
	built, ok := &quad.built.?
	if !ok {
		return nil, mln_plugin.error_invalid_state("missing space mesh")
	}
	return built.mesh, nil
}

@(private)
quad_destroy :: proc(quad: ^Quad) {
	if built, ok := &quad.built.?; ok {
		mln_plugin.mesh_destroy(built.mesh)
	}
	quad^ = {}
}

@(private)
draw :: proc(
	draws: ^mln_plugin.Draws,
	program: ^mln_plugin.Program,
	mesh: ^mln_plugin.Mesh,
	props: []u8,
) -> (
	err: mln_plugin.Error,
) {
	main := mln_plugin.draws_main(draws)
	mln_plugin.draw_group_set_block(main, program, "props", props) or_return
	return mln_plugin.draw_group_push(main, mesh, {depth = mln_plugin.Depth_Mode_Off{}}, nil)
}
