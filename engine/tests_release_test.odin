#+test
#+private file
package mln_engine

import "core:fmt"
import "core:slice"
import "core:testing"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"

// Whether `err` is of an id that names no object of `kind`.
is_unknown_id :: proc(err: mln_gfx.Gpu_Error, kind: string) -> bool {
	unknown, ok := err.(mln_gfx.Gpu_Error_Unknown_Id)
	return ok && string(unknown) == kind
}

// A texture that a resize replaced, and vertices and indexes of the
// context's stores that their owners let go of, stay while the bindings and
// geometry made of them do, and go after them, out of the stats too. A
// buffer dropped with the bindings made of it goes after them. A backend
// refuses, in debug builds, to destroy one before them, which fails the
// destroy.
@(test)
tests__release_test__bindings_and_geometry_go_before_what_they_were_made_of :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		projection := size_of(mln_gfx.Projection_UBO)
		slot: Maybe(Buffer)
		defer if ubo, ok := &slot.?; ok {
			buffer_destroy(ubo)
		}
		zeros := make([]u8, projection)
		defer delete(zeros)
		resources_device_write_uniforms(&context_.device, gpu, &slot, zeros, true)
		ubo, has_ubo := &slot.?
		if !testing.expect(t, has_ubo, "a uniform buffer") {
			return
		}
		ubo_id := ubo.id
		sized := TEXTURE2_D_DEFAULT
		sized.size = {2, 2}
		texture := draw_context_add_texture(context_, sized)
		defer store_shared_destroy(&texture)
		texture_id, sampler, texture_err := draw_context_texture_binding(context_, gpu, &texture, nil)
		testing.expectf(t, texture_err == nil, "the texture: %v", texture_err)
		vertices := draw_context_add_vertices(context_, slice.clone_to_dynamic([][2]i16{{}, {}, {}, {}}))
		defer vertex_buffer_destroy(&vertices)
		vertices_id, has_vertices, vertices_err := draw_context_upload_vertices(context_, gpu, &vertices)
		testing.expectf(t, vertices_err == nil, "vertices: %v", vertices_err)
		testing.expect(t, has_vertices, "a buffer")
		indexes := draw_context_add_indexes(context_, indexes_make(slice.clone_to_dynamic([]u16{0, 1, 2, 3})))
		defer store_shared_destroy(&indexes)
		indexes_err := draw_context_upload_indexes(context_, gpu, &indexes)
		testing.expectf(t, indexes_err == nil, "indexes: %v", indexes_err)
		shared := Draw_Indexes(store_shared_clone(&indexes))
		indices_id, has_indices := draw_indexes_buffer(&shared, context_)
		draw_indexes_destroy(&shared)
		testing.expect(t, has_indices, "a buffer")

		key := mln_gfx.Shader_Key {
			program = &programs_clipping_mask,
		}
		defer mln_gfx.shader_key_destroy(&key)
		shader, shader_err := draw_context_shader(context_, gpu, &key)
		testing.expectf(t, shader_err == nil, "the shader: %v", shader_err)
		entries := [2]mln_gfx.Bind_Group_Entry {
			mln_gfx.Bind_Group_Entry_Buffer {
				id = mln_gfx.PROJECTION_ID,
				buffer = ubo_id,
				offset = 0,
				size = u64(projection),
			},
			mln_gfx.Bind_Group_Entry_Texture{slot = 0, texture = texture_id, sampler = sampler},
		}
		bindings_desc := mln_gfx.Bindings_Desc {
			label   = "test",
			shader  = shader,
			entries = entries[:],
		}
		bindings_id, bindings_err := mln_gfx.gpu_create_bindings(gpu, &bindings_desc)
		testing.expectf(t, bindings_err == nil, "the bindings: %v", bindings_err)
		layout := position_layout()
		defer mln_gfx.vertex_buffer_layout_destroy(&layout)
		geometry_desc := mln_gfx.Geometry_Desc {
			shader         = shader,
			vertex_buffers = []mln_gfx.Vertex_Buffer_Binding {
				{layout = &layout, slice = {buffer = vertices_id, offset = 0}},
			},
			index_buffer   = indices_id,
		}
		geometry_id, geometry_err := mln_gfx.gpu_create_geometry(gpu, &geometry_desc)
		testing.expectf(t, geometry_err == nil, "the geometry: %v", geometry_err)
		gpu_texture := draw_context_gpu_texture(context_, &texture)
		if !testing.expect(t, gpu_texture != nil, "the texture's") {
			return
		}
		bindings := draw_context_own(
			context_,
			bindings_id,
			slice.clone_to_dynamic([]Held{Shared_Gpu_Texture(support.arc_clone(gpu_texture))}),
		)
		defer owned_destroy(&bindings)
		geometry := draw_context_own(
			context_,
			geometry_id,
			slice.clone_to_dynamic([]Held{vertex_buffer_held(&vertices), store_shared_clone(&indexes)}),
		)
		defer owned_destroy(&geometry)
		vertex_buffer_destroy(&vertices)
		store_shared_destroy(&indexes)
		texture_mut := draw_context_texture(context_, &texture)
		if !testing.expect(t, texture_mut != nil, "the texture") {
			return
		}
		texture2_d_set_size(texture_mut, {4, 4})
		_, _, resized_err := draw_context_texture_binding(context_, gpu, &texture, nil)
		testing.expectf(t, resized_err == nil, "the resized texture: %v", resized_err)

		stats := context_.device.stats
		draw_context_destroy_released(context_, gpu)
		testing.expect(t, context_.device.stats == stats, "nothing went")
		word := [4]u8{}
		for buffer in ([2]mln_gfx.Buffer_Id{vertices_id, indices_id}) {
			err := mln_gfx.gpu_write_buffer(gpu, buffer, 0, word[:])
			testing.expectf(t, err == nil, "%v stays: %v", buffer, err)
		}
		texel := mln_gfx.Texture_Region {
			x    = 0,
			y    = 0,
			size = {1, 1},
		}
		texel_err := mln_gfx.gpu_write_texture(gpu, texture_id, texel, word[:])
		testing.expectf(t, texel_err == nil, "the replaced texture stays: %v", texel_err)

		buffer_destroy(ubo)
		slot = nil
		owned_destroy(&bindings)
		owned_destroy(&geometry)
		draw_context_destroy_released(context_, gpu)
		for buffer in ([3]mln_gfx.Buffer_Id{ubo_id, vertices_id, indices_id}) {
			testing.expect(t, is_unknown_id(mln_gfx.gpu_write_buffer(gpu, buffer, 0, word[:]), "buffer"))
		}
		testing.expect(t, is_unknown_id(mln_gfx.gpu_write_texture(gpu, texture_id, texel, word[:]), "texture"))
		gone := context_.device.stats
		testing.expect_value(t, gone.num_buffers, stats.num_buffers - 3)
		testing.expect_value(t, gone.num_active_textures, stats.num_active_textures - 1)
		testing.expect_value(t, gone.mem_textures, stats.mem_textures - 2 * 2 * 4)
	})
}

// Each frame binds a mesh with its own buffers, once while they and the
// mesh's textures stay. Its bindings of the mesh go with the mesh, and all
// of its bindings with a buffer it replaces, before that buffer goes.
@(test)
tests__release_test__a_frames_bindings_of_a_mesh_go_with_the_mesh_and_with_its_buffers :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			// Binds `mesh`; an error fails the test with `message`.
			bind :: proc(
				t: ^testing.T,
				buffers: ^Draw_Buffers,
				gpu: ^mln_gfx.Gpu,
				context_: ^Draw_Context,
				mesh: ^Objects_Mesh,
				message: string,
				loc := #caller_location,
			) -> mln_gfx.Bindings_Id {
				bindings, err := draw_buffers_bind(buffers, gpu, context_, mesh)
				testing.expectf(t, err == nil, "%s: %v", message, err, loc = loc)
				return bindings
			}

			geometry := Draw_Geometry {
				vertices     = vertex_attribute_array_make(),
				vertex_count = 0,
				mode         = mln_gfx.DRAW_MODE_TRIANGLES,
				indexes      = indexes_make(slice.clone_to_dynamic([]u16{0, 1, 2})),
				ranges       = make([dynamic]Draw_Range),
				instances    = nil,
			}
			shader := mln_gfx.Shader_Key {
				program = &programs_clipping_mask,
			}
			mesh := objects_mesh_make(
				context_,
				shader,
				mln_gfx.Color_Mode{},
				mln_gfx.CULL_FACE_MODE_DISABLED,
				geometry,
				Textures{},
			)
			defer objects_mesh_destroy(&mesh)
			frame, other := draw_buffers_default(), draw_buffers_default()
			defer draw_buffers_destroy(&other)
			defer draw_buffers_destroy(&frame)
			projection: mln_gfx.Projection_UBO
			for buffers in ([2]^Draw_Buffers{&frame, &other}) {
				draw_buffers_write_pod(buffers, gpu, mln_gfx.PROJECTION_ID, &projection, &context_.device)
			}

			bound := bind(t, &frame, gpu, context_, &mesh, "the frame's bindings")
			testing.expect(t, bind(t, &frame, gpu, context_, &mesh, "the frame's bindings") == bound)
			testing.expect(t, bind(t, &other, gpu, context_, &mesh, "the other frame's bindings") != bound)
			draw_buffers_write_pod(&frame, gpu, mln_gfx.PROJECTION_ID, &projection, &context_.device)
			testing.expect(
				t,
				bind(t, &frame, gpu, context_, &mesh, "the frame's bindings") == bound,
				"a write that fits",
			)

			// A larger value replaces the buffer, and the bindings made of it.
			projections: [2]mln_gfx.Projection_UBO
			draw_buffers_write_pod(&frame, gpu, mln_gfx.PROJECTION_ID, &projections, &context_.device)
			testing.expect_value(t, draw_buffers_bound_meshes(&frame), 0)
			_ = bind(t, &frame, gpu, context_, &mesh, "the frame's new bindings")
			draw_context_destroy_released(context_, gpu)
			testing.expect(
				t,
				!resources_device_failed(&context_.device),
				"the replaced buffer went after its bindings",
			)

			objects_mesh_destroy(&mesh)
			draw_buffers_sweep(&frame)
			testing.expect_value(t, draw_buffers_bound_meshes(&frame), 0)
			testing.expect_value(t, draw_buffers_bound_meshes(&other), 1)
			draw_buffers_sweep(&other)
			testing.expect_value(t, draw_buffers_bound_meshes(&other), 0)
			draw_buffers_destroy(&frame)
			draw_buffers_destroy(&other)
			draw_context_destroy_released(context_, gpu)
			testing.expect(t, !resources_device_failed(&context_.device))
		},
	)
}

// The shaders and pipelines that the context released go with the next
// destroy, and the context makes new ones for their keys.
@(test)
tests__release_test__released_shaders_and_pipelines_go :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		key := mln_gfx.Shader_Key {
			program = &programs_clipping_mask,
		}
		defer mln_gfx.shader_key_destroy(&key)
		shader, shader_err := draw_context_shader(context_, gpu, &key)
		testing.expectf(t, shader_err == nil, "the shader: %v", shader_err)
		pipeline_key := clip_mask_pipeline(shader)
		defer mln_gfx.pipeline_key_destroy(&pipeline_key)
		pipeline, pipeline_err := draw_context_pipeline(context_, gpu, &pipeline_key)
		testing.expectf(t, pipeline_err == nil, "the pipeline: %v", pipeline_err)
		draw_context_release_shaders(context_)
		draw_context_destroy_released(context_, gpu)

		pipeline_desc := mln_gfx.pipeline_key_desc(&pipeline_key)
		_, gone := mln_gfx.gpu_create_pipeline(gpu, &pipeline_desc)
		testing.expectf(t, is_unknown_id(gone, "shader"), "%v", gone)
		size := mln_gfx.Size{1, 1}
		usage := mln_gfx.Texture_Usage {
			render_target = true,
		}
		target_desc := mln_gfx.Texture_Desc {
			label        = "target",
			size         = size,
			format       = .Rgba8_Unorm,
			usage        = usage,
			mipmapped    = false,
			sample_count = 1,
		}
		target, target_err := mln_gfx.gpu_create_texture(gpu, &target_desc)
		testing.expectf(t, target_err == nil, "a target: %v", target_err)
		color := mln_gfx.Color_Attachment {
			texture = target,
			load    = mln_gfx.Load_Op_Load{},
		}
		pass_desc := mln_gfx.Pass_Desc {
			label         = "test",
			color         = color,
			depth_stencil = nil,
		}
		begin_err := mln_gfx.gpu_begin_pass(gpu, &pass_desc)
		testing.expectf(t, begin_err == nil, "the pass: %v", begin_err)
		dynamic_ := mln_gfx.Dynamic_State {
			depth_range = {0.0, 1.0},
			scissor = {x = 0, y = 0, width = 1, height = 1},
			stencil_reference = 0,
			blend_constant = {0.0, 0.0, 0.0, 1.0},
			line_width = 1.0,
		}
		draw := mln_gfx.Draw {
			pipeline       = pipeline,
			bindings       = mln_gfx.Bindings_Id{},
			geometry       = mln_gfx.Geometry_Id{},
			first_index    = 0,
			index_count    = 3,
			base_vertex    = 0,
			first_instance = 0,
			instance_count = 1,
			global_index   = 0,
			dynamic_       = dynamic_,
		}
		testing.expect(t, is_unknown_id(mln_gfx.gpu_draw(gpu, &draw), "pipeline"), "a draw of the pipeline")
		end_err := mln_gfx.gpu_end_pass(gpu)
		testing.expectf(t, end_err == nil, "the pass's end: %v", end_err)
		destroy_err := mln_gfx.gpu_destroy(gpu, target)
		testing.expectf(t, destroy_err == nil, "the target's destroy: %v", destroy_err)
		remade, remade_err := draw_context_shader(context_, gpu, &key)
		testing.expectf(t, remade_err == nil, "a new shader: %v", remade_err)
		testing.expect(t, remade != shader)
		remade_key := clip_mask_pipeline(remade)
		defer mln_gfx.pipeline_key_destroy(&remade_key)
		remade_pipeline, remade_pipeline_err := draw_context_pipeline(context_, gpu, &remade_key)
		testing.expectf(t, remade_pipeline_err == nil, "a new pipeline: %v", remade_pipeline_err)
		testing.expect(t, remade_pipeline != pipeline)
	})
}

// The key of a pipeline of the clipping mask program `shader`, drawing into
// RGBA8 without depth or stencil. Returns memory from `allocator`; free it with
// `mln_gfx.pipeline_key_destroy`.
@(require_results)
clip_mask_pipeline :: proc(shader: mln_gfx.Shader_Id, allocator := context.allocator) -> mln_gfx.Pipeline_Key {
	color := mln_gfx.COLOR_MODE_UNBLENDED
	depth := mln_gfx.DEPTH_MODE_DISABLED
	stencil := mln_gfx.STENCIL_MODE_DISABLED
	return {
		shader = shader,
		vertex_buffers = slice.clone_to_dynamic([]mln_gfx.Vertex_Buffer_Layout{position_layout(allocator)}, allocator),
		state = mln_gfx.Fixed_State {
			primitive = .Triangles,
			cull = mln_gfx.CULL_FACE_MODE_DISABLED,
			blend = color.blend_function,
			color_mask = color.mask,
			depth = mln_gfx.depth_state_from_depth_mode(&depth),
			stencil = mln_gfx.stencil_state_from_stencil_mode(&stencil),
		},
		targets = mln_gfx.Target_Formats{color = .Rgba8_Unorm, depth_stencil = nil, sample_count = 1},
	}
}

// The clipping mask program's vertex layout: a position of two shorts. Returns
// memory from `allocator`; free it with `mln_gfx.vertex_buffer_layout_destroy`.
@(require_results)
position_layout :: proc(allocator := context.allocator) -> mln_gfx.Vertex_Buffer_Layout {
	location, ok := mln_gfx.program_location(&programs_clipping_mask, "pos")
	fmt.assertf(ok, "the clipping mask program has a position")
	return {
		stride = 4,
		step = .Vertex,
		attributes = slice.clone_to_dynamic(
			[]mln_gfx.Vertex_Attribute{{location = u32(location), format = .Short2, offset = 0}},
			allocator,
		),
	}
}
