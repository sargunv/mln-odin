#+test
#+private file
package mln_engine

import "core:slice"
import "core:strings"
import "core:testing"

import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// Expects a range from `base_vertex` to draw a geometry from the vertex `start`
// at the base vertex `base`.
expect_segment_start :: proc(t: ^testing.T, base_vertex: i32, start: int, base: u16, loc := #caller_location) {
	actual_start, actual_base, err := segment_start(base_vertex)
	testing.expect(t, err == nil, loc = loc)
	testing.expect_value(t, actual_start, start, loc = loc)
	testing.expect_value(t, actual_base, base, loc = loc)
}

// Expects a range from `base_vertex` to be invalid.
expect_invalid_segment_start :: proc(t: ^testing.T, base_vertex: i32, loc := #caller_location) {
	_, _, err := segment_start(base_vertex)
	_, invalid := err.(mln_gfx.Gpu_Error_Invalid)
	testing.expect(t, invalid, loc = loc)
}

@(test)
draw__objects__tests__a_base_vertex_within_u16_draws_from_the_shared_geometry :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_segment_start(t, 0, 0, 0)
	expect_segment_start(t, 4, 0, 4)
	expect_segment_start(t, 65_535, 0, max(u16))
}

@(test)
draw__objects__tests__a_base_vertex_past_u16_starts_its_own_geometry :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_segment_start(t, 65_536, 65_536, 0)
	expect_segment_start(t, max(i32), int(max(i32)), 0)
}

@(test)
draw__objects__tests__a_negative_base_vertex_is_invalid :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_invalid_segment_start(t, -1)
	expect_invalid_segment_start(t, min(i32))
}

// What the draws of a mesh ask of the GPU.

drawn_program := mln_gfx.Program {
	name                = "Drawn",
	buffers             = []mln_gfx.Program_Buffer{mln_gfx.program_buffer_vertices("pulled", 0, .Uint)},
	paint_params        = nil,
	projection          = .None,
	clip_layer_depth    = false,
	attributes          = []mln_gfx.Attribute{POS, {name = "extra", format = .Float}},
	instance_attributes = []mln_gfx.Attribute{{name = "offset", format = .Float2}, {name = "tint", format = .Float}},
	textures            = []mln_gfx.Program_Texture {
		{name = "image", stages = .Fragment},
		{name = "mask", stages = .Fragment},
	},
	properties          = nil,
	defines             = []string{"EXTRA"},
	sources             = mln_gfx.SOURCES_NONE,
}

// A vertex of the test meshes: `pos` and `extra` in one buffer.
Drawn_Vertex :: struct {
	pos:   [2]i16,
	extra: f32,
}

Asked_Geometry :: struct {
	id:           mln_gfx.Geometry_Id,
	index_buffer: mln_gfx.Buffer_Id,
	slices:       [SLOTS]mln_gfx.Buffer_Slice,
	count:        int,
}

SLOTS :: 8

Asked_Bindings :: struct {
	id:      mln_gfx.Bindings_Id,
	entries: [dynamic]mln_gfx.Bind_Group_Entry,
}

// A `Fake_Gpu` that also remembers what it was asked for.
Asked :: struct {
	fake:       Fake_Gpu,
	real:       mln_gfx.Gpu_VTable,
	recording:  mln_gfx.Gpu_VTable,
	// Whether buffers fail to be made.
	no_buffers: bool,
	draws:      [dynamic]mln_gfx.Draw,
	geometries: [dynamic]Asked_Geometry,
	bindings:   [dynamic]Asked_Bindings,
	pipelines:  [dynamic]mln_gfx.Pipeline_Key,
}

asked_of :: proc(gpu: ^mln_gfx.Gpu) -> ^Asked {
	return container_of(container_of(gpu, Fake_Gpu, "gpu"), Asked, "fake")
}

asked_create_buffer :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Buffer_Desc,
) -> (
	id: mln_gfx.Buffer_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := asked_of(gpu)
	if self.no_buffers {
		return {}, mln_gfx.Gpu_Error_Out_Of_Memory("no buffer")
	}
	return self.real.create_buffer(gpu, desc)
}

asked_draw :: proc(gpu: ^mln_gfx.Gpu, draw: ^mln_gfx.Draw) -> mln_gfx.Gpu_Error {
	self := asked_of(gpu)
	append(&self.draws, draw^)
	return self.real.draw(gpu, draw)
}

asked_create_geometry :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Geometry_Desc,
) -> (
	id: mln_gfx.Geometry_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := asked_of(gpu)
	id = self.real.create_geometry(gpu, desc) or_return
	asked := Asked_Geometry {
		id           = id,
		index_buffer = desc.index_buffer,
		count        = len(desc.vertex_buffers),
	}
	for binding, i in desc.vertex_buffers {
		asked.slices[i] = binding.slice
	}
	append(&self.geometries, asked)
	return id, nil
}

asked_create_bindings :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Bindings_Desc,
) -> (
	id: mln_gfx.Bindings_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := asked_of(gpu)
	id = self.real.create_bindings(gpu, desc) or_return
	append(&self.bindings, Asked_Bindings{id, slice.clone_to_dynamic(desc.entries)})
	return id, nil
}

asked_create_pipeline :: proc(
	gpu: ^mln_gfx.Gpu,
	desc: ^mln_gfx.Pipeline_Desc,
) -> (
	id: mln_gfx.Pipeline_Id,
	err: mln_gfx.Gpu_Error,
) {
	self := asked_of(gpu)
	id = self.real.create_pipeline(gpu, desc) or_return
	append(&self.pipelines, mln_gfx.pipeline_desc_to_key(desc^))
	return id, nil
}

// A context over such a GPU, a texture to draw into and a frame's buffers.
Scene :: struct {
	asked:      Asked,
	context_:   Draw_Context,
	target:     mln_gfx.Texture_Id,
	parameters: Paint_Parameters,
	frame:      Draw_Buffers,
}

SCISSOR :: mln_gfx.Scissor{1, 2, 3, 4}

// Runs `f` with a scene, then tears it down, checking that nothing stays live.
with_scene :: proc(t: ^testing.T, f: proc(t: ^testing.T, scene: ^Scene, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context)) {
	scene := new(Scene)
	defer free(scene)
	asked := &scene.asked
	asked.fake = fake_gpu_default()
	defer {
		fake_gpu_destroy(&asked.fake)
		delete(asked.draws)
		delete(asked.geometries)
		for bindings in asked.bindings {
			delete(bindings.entries)
		}
		delete(asked.bindings)
		support.destroy_list(&asked.pipelines, mln_gfx.pipeline_key_destroy)
	}
	asked.real = asked.fake.gpu.vtable^
	asked.recording = asked.real
	asked.recording.create_buffer = asked_create_buffer
	asked.recording.draw = asked_draw
	asked.recording.create_geometry = asked_create_geometry
	asked.recording.create_bindings = asked_create_bindings
	asked.recording.create_pipeline = asked_create_pipeline
	asked.fake.gpu.vtable = &asked.recording
	gpu := &asked.fake.gpu
	scene.context_ = draw_context_make(mln_gfx.gpu_caps(gpu)^)
	defer draw_context_destroy(&scene.context_)
	target_desc := mln_gfx.Texture_Desc {
		label = "target",
		size = {8, 8},
		format = .Rgba8_Unorm,
		usage = {render_target = true},
		sample_count = 1,
	}
	err: mln_gfx.Gpu_Error
	scene.target, err = mln_gfx.gpu_create_texture(gpu, &target_desc)
	testing.expect(t, err == nil, "a target")
	scene.parameters.context_ = &scene.context_
	scene.parameters.pass_state.scissor_rect = SCISSOR
	scene.parameters.pass_state.open_pass = Open_Pass {
		label = "test",
		color = mln_gfx.Color_Attachment{texture = scene.target, load = mln_gfx.Load_Op_Load{}},
		size = {8, 8},
		targets = {color = .Rgba8_Unorm, sample_count = 1},
	}
	scene.frame = draw_buffers_default()

	f(t, scene, gpu, &scene.context_)

	draw_buffers_destroy(&scene.frame)
	testing.expect(t, mln_gfx.gpu_destroy(gpu, scene.target) == nil)
	draw_context_tear_down(&scene.context_, gpu)
	testing.expect_value(t, fake_gpu_live(&asked.fake), 0)
}

TRIANGLE :: Draw_Range {
	first_index    = 0,
	index_count    = 3,
	instance_count = 1,
}

// `count` vertices of the test program, in the context's store.
drawn_vertices :: proc(context_: ^Draw_Context, count: int) -> Vertex_Buffer {
	return draw_context_add_vertices(context_, make([dynamic]Drawn_Vertex, count))
}

// A binding of `vertices` as `pos` and `extra`.
drawn_binding :: proc(vertices: ^Vertex_Buffer) -> Vertex_Binding {
	return vertex_binding_make(
		vertices,
		u32(size_of(Drawn_Vertex)),
		slice.clone_to_dynamic([]Vertex_Attribute{{"pos", .Short2, 0}, {"extra", .Float, 4}}),
	)
}

// A mesh of the test program: a buffer of 4 vertices, and one of 4 offsets for
// `instances`.
drawn_mesh :: proc(
	context_: ^Draw_Context,
	ranges: []Draw_Range,
	mode := mln_gfx.Draw_Mode{.Triangles, 1.0},
	instances := false,
) -> Objects_Mesh {
	vertices := drawn_vertices(context_, 4)
	defer vertex_buffer_destroy(&vertices)
	desc := Mesh_Desc {
		shader = mln_gfx.Shader_Key{program = &drawn_program},
		color_mode = mln_gfx.COLOR_MODE_ALPHA_BLENDED,
		cull_face_mode = mln_gfx.CULL_FACE_MODE_DISABLED,
		mode = mode,
		vertices = slice.clone_to_dynamic([]Vertex_Binding{drawn_binding(&vertices)}),
		vertex_count = 4,
		indexes = draw_context_add_indexes(context_, indexes_make(slice.clone_to_dynamic([]u16{0, 1, 2, 2, 1, 3}))),
		ranges = slice.clone_to_dynamic(ranges),
	}
	if instances {
		offsets := draw_context_add_vertices(context_, make([dynamic][2]f32, 4))
		defer vertex_buffer_destroy(&offsets)
		desc.instances = slice.clone_to_dynamic(
			[]Vertex_Binding {
				vertex_binding_make(&offsets, 8, slice.clone_to_dynamic([]Vertex_Attribute{{"offset", .Float2, 0}})),
			},
		)
	}
	return objects_mesh_of(context_, desc)
}

// Uploads the mesh and draws it as `at` says, in a pass of its own.
draw_it :: proc(
	t: ^testing.T,
	scene: ^Scene,
	mesh: ^Objects_Mesh,
	at := Draw_At{},
	depth := mln_gfx.Depth_Mode{func = .Less, mask = .Read_Write, range = {0.25, 0.75}},
	stencil: u8 = 7,
	loc := #caller_location,
) -> bool {
	gpu, context_ := &scene.asked.fake.gpu, &scene.context_
	objects_mesh_upload(mesh, gpu, context_)
	pass := scene.parameters.pass_state.open_pass.? or_else {}
	desc := mln_gfx.Pass_Desc {
		label = pass.label,
		color = pass.color,
	}
	testing.expect(t, mln_gfx.gpu_begin_pass(gpu, &desc) == nil, loc = loc)
	objects := draw_context_take_mesh(context_, mesh)
	stencil_mode := mln_gfx.STENCIL_MODE_DISABLED
	stencil_mode.ref = stencil
	drawn := draw_objects_draw(objects, gpu, &scene.parameters, &scene.frame, depth, stencil_mode, at)
	draw_context_put_mesh(context_, mesh, objects)
	testing.expect(t, mln_gfx.gpu_end_pass(gpu) == nil, loc = loc)
	return drawn
}

// What a scene made so far: its pipelines, geometries and bindings.
made :: proc(scene: ^Scene) -> [3]int {
	return {len(scene.asked.pipelines), len(scene.asked.geometries), len(scene.asked.bindings)}
}

// Each range draws its indexes and instances with the state of the draw, from
// the shared geometry, or past `u16`'s vertices from one of its own whose
// per-vertex buffers start there.
@(test)
port__draw__objects__a_draw_draws_its_ranges_with_its_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_scene(
		t,
		proc(t: ^testing.T, scene: ^Scene, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			far :: 65_536 + 10
			ranges := []Draw_Range {
				TRIANGLE,
				{first_index = 9, index_count = 0, base_vertex = -1},
				{first_index = 3, index_count = 3, base_vertex = far, first_instance = 2, instance_count = 5},
				{first_index = 6, index_count = 9, base_vertex = 3, first_instance = 1, instance_count = 2},
				{first_index = 7, index_count = 3, base_vertex = far, instance_count = 1},
			}
			mesh := drawn_mesh(context_, ranges, instances = true)
			defer objects_mesh_destroy(&mesh)
			calls := context_.device.stats.num_draw_calls
			testing.expect(t, draw_it(t, scene, &mesh, {global_index = 11}))
			testing.expect_value(t, context_.device.stats.num_draw_calls, calls + 4)
			testing.expect_value(t, made(scene), [3]int{1, 2, 1})

			draws := scene.asked.draws[:]
			if !testing.expect_value(t, len(draws), 4) {
				return
			}
			shared, own := scene.asked.geometries[0], scene.asked.geometries[1]
			expected := [4]struct {
				range:    Draw_Range,
				geometry: mln_gfx.Geometry_Id,
				base:     u16,
			}{{ranges[0], shared.id, 0}, {ranges[2], own.id, 0}, {ranges[3], shared.id, 3}, {ranges[4], own.id, 0}}
			for draw, i in draws {
				range := expected[i].range
				testing.expect_value(t, draw.geometry, expected[i].geometry)
				testing.expect_value(t, draw.base_vertex, expected[i].base)
				testing.expect_value(t, draw.first_index, range.first_index)
				testing.expect_value(t, draw.index_count, range.index_count)
				testing.expect_value(t, draw.first_instance, range.first_instance)
				testing.expect_value(t, draw.instance_count, range.instance_count)
				testing.expect_value(t, draw.global_index, 11)
				testing.expect_value(t, draw.dynamic_.depth_range.near, 0.25)
				testing.expect_value(t, draw.dynamic_.depth_range.far, 0.75)
				testing.expect_value(t, draw.dynamic_.scissor, SCISSOR)
				testing.expect_value(t, draw.dynamic_.stencil_reference, 7)
				testing.expect_value(t, draw.dynamic_.line_width, 1.0)
			}
			// `pos` and `extra` share a slot; the instances' are not moved, and
			// `tint`, which the mesh lacks, has a default for each of the 4.
			testing.expect_value(t, shared.count, 3)
			testing.expect_value(t, own.count, 3)
			testing.expect_value(t, own.slices[2], shared.slices[2])
			defaults := fake_gpu_buffer_bytes(&scene.asked.fake, shared.slices[2].buffer)
			testing.expect(t, len(defaults) >= 4 * size_of(f32))
			testing.expect_value(t, own.slices[0].buffer, shared.slices[0].buffer)
			testing.expect_value(t, own.slices[0].offset, shared.slices[0].offset + far * size_of(Drawn_Vertex))
			testing.expect_value(t, own.slices[1], shared.slices[1])
			// Each geometry holds the vertices, the offsets, the defaults and the
			// indexes, which others share, and no more memory than that takes.
			geometry := &draw_context_mesh(context_, &mesh).geometry.?
			for segment in geometry.segments {
				testing.expect_value(t, len(segment.geometry._held), 4)
				testing.expect_value(t, cap(segment.geometry._held), 4)
			}

			key := &scene.asked.pipelines[0]
			testing.expect(t, key.state.primitive == .Triangles && key.state.blend == mesh_color_mode().blend_function)
			testing.expect_value(t, key.state.depth.compare, mln_gfx.Compare_Function.Less)
			testing.expect_value(t, key.targets.color, mln_gfx.Texture_Format.Rgba8_Unorm)
			if testing.expect_value(t, len(key.vertex_buffers), 3) {
				vertex, instance := &key.vertex_buffers[0], &key.vertex_buffers[1]
				testing.expect(t, vertex.step == .Vertex && vertex.stride == size_of(Drawn_Vertex))
				testing.expect(
					t,
					slice.equal(vertex.attributes[:], []mln_gfx.Vertex_Attribute{{0, .Short2, 0}, {1, .Float, 4}}),
				)
				testing.expect(t, instance.step == .Instance && instance.stride == 8)
				testing.expect(t, slice.equal(instance.attributes[:], []mln_gfx.Vertex_Attribute{{2, .Float2, 0}}))
				tint := &key.vertex_buffers[2]
				testing.expect(
					t,
					tint.step == .Instance &&
					slice.equal(tint.attributes[:], []mln_gfx.Vertex_Attribute{{3, .Float, 0}}),
				)
			}
		},
	)
}

mesh_color_mode :: proc() -> mln_gfx.Color_Mode {
	return mln_gfx.COLOR_MODE_ALPHA_BLENDED
}

// A selection draws its ranges alone, and one past the ranges draws none; what
// draws nothing makes nothing, and lines draw at their width whatever is
// culled.
@(test)
port__draw__objects__a_selection_draws_its_ranges_alone :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_scene(t, proc(t: ^testing.T, scene: ^Scene, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		ranges := []Draw_Range{TRIANGLE, {first_index = 3, index_count = 3, instance_count = 1}, {instance_count = 1}}
		mesh := drawn_mesh(context_, ranges)
		defer objects_mesh_destroy(&mesh)
		for nothing in ([4]support.Range(int){{1, 4}, {2, 1}, {0, 0}, {2, 3}}) {
			testing.expect(t, draw_it(t, scene, &mesh, {ranges = nothing}))
		}
		testing.expect_value(t, made(scene), [3]int{0, 0, 0})
		testing.expect(t, draw_it(t, scene, &mesh, {ranges = support.Range(int){1, 3}}))
		testing.expect_value(t, len(scene.asked.draws), 1)
		testing.expect_value(t, scene.asked.draws[0].first_index, 3)

		res := Resources {
			gpu      = gpu,
			context_ = context_,
		}
		both := mln_gfx.Cull_Face_Mode {
			enabled = false,
			side    = .Front_And_Back,
			winding = .Counter_Clockwise,
		}
		objects_mesh_set_cull_face_mode(&mesh, &res, both)
		testing.expect(t, draw_it(t, scene, &mesh, {ranges = support.Range(int){1, 2}}))
		testing.expect_value(t, len(scene.asked.draws), 2)
		both.enabled = true
		objects_mesh_set_cull_face_mode(&mesh, &res, both)
		testing.expect(t, draw_it(t, scene, &mesh))
		testing.expect_value(t, len(scene.asked.draws), 2)

		lines := drawn_mesh(context_, ranges[:1], mln_gfx.draw_mode_lines(2.5))
		defer objects_mesh_destroy(&lines)
		objects_mesh_set_cull_face_mode(&lines, &res, both)
		testing.expect(t, draw_it(t, scene, &lines))
		if testing.expect_value(t, len(scene.asked.draws), 3) {
			testing.expect_value(t, scene.asked.draws[2].dynamic_.line_width, 2.5)
		}
	})
}

// A mesh keeps its pipelines, geometry and bindings while what they were made
// of stays, and makes again only what a change touches.
@(test)
port__draw__objects__a_change_remakes_what_it_touches :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_scene(
		t,
		proc(t: ^testing.T, scene: ^Scene, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			mesh := drawn_mesh(context_, {TRIANGLE})
			defer objects_mesh_destroy(&mesh)
			device := &context_.device
			projection: mln_gfx.Projection_UBO
			projections: [2]mln_gfx.Projection_UBO
			draw_buffers_write_pod(&scene.frame, gpu, mln_gfx.PROJECTION_ID, &projection, device)
			sized := TEXTURE2_D_DEFAULT
			sized.size = {2, 2}
			texture := draw_context_add_texture(context_, sized)
			defer store_shared_destroy(&texture)
			res := Resources {
				gpu      = gpu,
				context_ = context_,
			}
			define, has_define := mln_gfx.program_define(&drawn_program, "EXTRA")
			testing.expect(t, has_define)

			// Draws and compares what the scene made in all. What a change let go of
			// stays while the geometry or bindings made of it do.
			expect_made :: proc(
				t: ^testing.T,
				scene: ^Scene,
				mesh: ^Objects_Mesh,
				all: [3]int,
				loc := #caller_location,
			) {
				for _ in 0 ..< 2 {
					draw_context_destroy_released(&scene.context_, &scene.asked.fake.gpu)
					testing.expect(t, !resources_device_failed(&scene.context_.device), loc = loc)
					testing.expect(t, draw_it(t, scene, mesh, loc = loc), loc = loc)
					testing.expect_value(t, made(scene), all, loc = loc)
				}
			}
			expect_made(t, scene, &mesh, {1, 1, 1})

			objects_mesh_set_cull_face_mode(&mesh, &res, mln_gfx.CULL_FACE_MODE_DISABLED)
			objects_mesh_set_color_mode(&mesh, &res, mln_gfx.COLOR_MODE_ALPHA_BLENDED)
			objects_mesh_set_shader_define(&mesh, &res, define, false)
			objects_mesh_set_texture(&mesh, &res, 0, nil)
			testing.expect_value(t, len(draw_context_mesh(context_, &mesh).pipelines), 1)
			draw_buffers_write_pod(&scene.frame, gpu, mln_gfx.PROJECTION_ID, &projection, device)
			expect_made(t, scene, &mesh, {1, 1, 1})

			objects_mesh_set_cull_face_mode(&mesh, &res, mln_gfx.CULL_FACE_MODE_BACK_CCW)
			expect_made(t, scene, &mesh, {2, 1, 1})
			testing.expect_value(t, scene.asked.pipelines[1].state.cull, mln_gfx.CULL_FACE_MODE_BACK_CCW)
			additive := mln_gfx.COLOR_MODE_ADDITIVE
			additive.blend_color = {0.1, 0.2, 0.3, 0.4}
			objects_mesh_set_color_mode(&mesh, &res, additive)
			expect_made(t, scene, &mesh, {3, 1, 1})
			testing.expect_value(t, slice.last(scene.asked.draws[:]).dynamic_.blend_constant, additive.blend_color)
			testing.expect(t, scene.asked.pipelines[2].state.blend == mln_gfx.COLOR_MODE_ADDITIVE.blend_function)

			// Another depth test draws with another pipeline, which stays beside it.
			always := mln_gfx.Depth_Mode {
				func  = .Always,
				mask  = .Read_Only,
				range = {0.0, 1.0},
			}
			testing.expect(t, draw_it(t, scene, &mesh, {}, always))
			testing.expect_value(t, made(scene), [3]int{4, 1, 1})
			expect_made(t, scene, &mesh, {4, 1, 1})
			testing.expect(t, draw_it(t, scene, &mesh, {}, always))
			testing.expect_value(t, made(scene), [3]int{4, 1, 1})

			objects_mesh_set_texture(&mesh, &res, 1, &texture)
			testing.expect(t, objects_mesh_texture(&mesh, &res, 0) == nil)
			bound := objects_mesh_texture(&mesh, &res, 1)
			testing.expect(t, bound != nil && store_shared_equal(bound, &texture))
			expect_made(t, scene, &mesh, {4, 1, 2})
			objects_mesh_set_sampler(&mesh, &res, 1, mln_gfx.Sampler_State{filter = .Linear, max_anisotropy = 1})
			expect_made(t, scene, &mesh, {4, 1, 3})
			objects_mesh_set_texture(&mesh, &res, 1, nil)
			expect_made(t, scene, &mesh, {4, 1, 4})

			// The global buffers' epoch, a frame's buffer that no longer fits, and
			// the vertices read as a storage buffer.
			draw_context_write_global_uniform_buffer(context_, gpu, mln_gfx.PAINT_PARAMS_ID, &projection)
			expect_made(t, scene, &mesh, {4, 1, 5})
			draw_buffers_write_pod(&scene.frame, gpu, mln_gfx.PROJECTION_ID, &projections, device)
			expect_made(t, scene, &mesh, {4, 1, 6})
			pulled, has_pulled := mln_gfx.program_vertices_binding(&drawn_program, "pulled")
			testing.expect(t, has_pulled)
			vertices := drawn_vertices(context_, 4)
			defer vertex_buffer_destroy(&vertices)
			epoch := draw_context_mesh(context_, &mesh).storage_epoch
			objects_mesh_read_as_storage(&mesh, &res, pulled, vertex_buffer_clone(&vertices))
			expect_made(t, scene, &mesh, {4, 1, 7})
			// The change and the buffer that the upload made.
			testing.expect_value(t, draw_context_mesh(context_, &mesh).storage_epoch, epoch + 2)
			objects_mesh_read_as_storage(&mesh, &res, pulled, nil)
			expect_made(t, scene, &mesh, {4, 1, 8})

			// Other vertices of the layout keep the pipelines; the indexes and the
			// define remake what they are baked into.
			binding := drawn_binding(&vertices)
			defer vertex_binding_destroy(&binding)
			pipelines := len(draw_context_mesh(context_, &mesh).pipelines)
			objects_mesh_set_vertices(&mesh, &res, {&binding})
			expect_made(t, scene, &mesh, {4, 2, 8})
			testing.expect_value(t, len(draw_context_mesh(context_, &mesh).pipelines), pipelines)
			more := slice.clone_to_dynamic([]Draw_Range{TRIANGLE, TRIANGLE})
			indexes := draw_context_add_indexes(context_, indexes_make(slice.clone_to_dynamic([]u16{2, 1, 0})))
			objects_mesh_replace_indexes(&mesh, &res, indexes, more)
			testing.expect(t, draw_context_mesh(context_, &mesh).geometry != nil)
			draw_context_destroy_released(context_, gpu)
			testing.expect(t, !resources_device_failed(device), "the geometry holds the old indexes")
			before := len(scene.asked.draws)
			testing.expect(t, draw_it(t, scene, &mesh))
			testing.expect_value(t, len(scene.asked.draws), before + 2)
			expect_made(t, scene, &mesh, {4, 3, 8})
			objects_mesh_set_shader_define(&mesh, &res, define, true)
			expect_made(t, scene, &mesh, {5, 4, 9})
			testing.expect(t, scene.asked.pipelines[4].shader != scene.asked.pipelines[3].shader)

			// Indexes of the mesh's own go, and with them the geometry, though a
			// new buffer could take the old one's place.
			own := draw_context_mesh(context_, &mesh)
			draw_objects_replace_indexes(
				own,
				indexes_make(slice.clone_to_dynamic([]u16{0, 1, 2})),
				slice.clone_to_dynamic([]Draw_Range{TRIANGLE}),
			)
			expect_made(t, scene, &mesh, {5, 5, 9})
			objects_mesh_replace_indexes(
				&mesh,
				&res,
				draw_context_add_indexes(context_, indexes_make(slice.clone_to_dynamic([]u16{0, 1, 2}))),
				slice.clone_to_dynamic([]Draw_Range{TRIANGLE}),
			)
			testing.expect(t, draw_context_mesh(context_, &mesh).geometry == nil)
			expect_made(t, scene, &mesh, {5, 6, 9})
			draw_context_destroy_released(context_, gpu)
			testing.expect(t, !resources_device_failed(device))
		},
	)
}

// A draw binds the frame's buffer at an id rather than the global one, then the
// vertices it reads as a storage buffer, whole, then the textures with their
// samplers.
@(test)
port__draw__objects__bindings_name_what_the_shader_reads :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_scene(
		t,
		proc(t: ^testing.T, scene: ^Scene, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			mesh := drawn_mesh(context_, {TRIANGLE})
			defer objects_mesh_destroy(&mesh)
			device := &context_.device
			projection: mln_gfx.Projection_UBO
			size := u64(size_of(projection))
			draw_context_write_global_uniform_buffer(context_, gpu, mln_gfx.PAINT_PARAMS_ID, &projection)
			draw_context_write_global_uniform_buffer(context_, gpu, mln_gfx.PROJECTION_ID, &projection)
			draw_buffers_write_uniform(&scene.frame, gpu, mln_gfx.PROJECTION_ID, mln_gfx_bytes(&projection), device)
			res := Resources {
				gpu      = gpu,
				context_ = context_,
			}
			sized := TEXTURE2_D_DEFAULT
			sized.size = {2, 2}
			texture := draw_context_add_texture(context_, sized)
			defer store_shared_destroy(&texture)
			objects_mesh_set_texture(&mesh, &res, 1, &texture)
			pulled, _ := mln_gfx.program_vertices_binding(&drawn_program, "pulled")
			vertices := drawn_vertices(context_, 5)
			defer vertex_buffer_destroy(&vertices)
			objects_mesh_read_as_storage(&mesh, &res, pulled, vertex_buffer_clone(&vertices))
			testing.expect(t, draw_it(t, scene, &mesh))

			entries := scene.asked.bindings[0].entries[:]
			if !testing.expect_value(t, len(entries), 4) {
				return
			}
			global := &context_.global_uniform_buffers
			storage, some, err := draw_context_upload_vertices(context_, gpu, &vertices)
			testing.expect(t, some && err == nil)
			buffers := [3]mln_gfx.Bind_Group_Entry_Buffer {
				{
					mln_gfx.PROJECTION_ID,
					uniform_buffer_array_get(&scene.frame.buffers, mln_gfx.PROJECTION_ID).id,
					0,
					size,
				},
				{mln_gfx.PAINT_PARAMS_ID, uniform_buffer_array_get(global, mln_gfx.PAINT_PARAMS_ID).id, 0, size},
				{pulled, storage, 0, 5 * size_of(Drawn_Vertex)},
			}
			for buffer in buffers {
				found := 0
				for entry in entries {
					if entry == buffer {
						found += 1
					}
				}
				testing.expectf(t, found == 1, "%v in %v", buffer, entries)
			}
			id, sampler, texture_err := draw_context_texture_binding(context_, gpu, &texture, nil)
			testing.expect(t, texture_err == nil)
			testing.expect(t, entries[3] == mln_gfx.Bind_Group_Entry_Texture{1, id, sampler})
			testing.expect(t, entries[2] == buffers[2])
			testing.expect_value(t, scene.asked.draws[0].bindings, scene.asked.bindings[0].id)

			// The bindings keep the replaced texture's and vertices' buffers.
			objects_mesh_set_texture(&mesh, &res, 1, nil)
			objects_mesh_read_as_storage(&mesh, &res, pulled, nil)
			vertex_buffer_destroy(&vertices)
			store_shared_destroy(&texture)
			draw_context_destroy_released(context_, gpu)
			word: [4]u8
			testing.expect(t, mln_gfx.gpu_write_buffer(gpu, storage, 0, word[:]) == nil, "the vertices stay")
			draw_buffers_destroy(&scene.frame)
			scene.frame = draw_buffers_default()
			draw_context_destroy_released(context_, gpu)
			testing.expect(t, mln_gfx.gpu_write_buffer(gpu, storage, 0, word[:]) != nil, "and go with the bindings")
		},
	)
}

mln_gfx_bytes :: proc(value: ^$T) -> []u8 {
	return slice.bytes_from_ptr(value, size_of(T))
}

// Attributes that read one buffer from different vertices, or with other
// strides, read it through slots of their own, and slots past the limit are
// left out with a warning.
many_program := mln_gfx.Program {
	name       = "Many",
	projection = .None,
	attributes = []mln_gfx.Attribute {
		{name = "a0", format = .Float},
		{name = "a1", format = .Float},
		{name = "a2", format = .Float},
		{name = "a3", format = .Float},
		{name = "a4", format = .Float},
		{name = "a5", format = .Float},
		{name = "a6", format = .Float},
		{name = "a7", format = .Float},
		{name = "a8", format = .Float},
		{name = "a9", format = .Float},
	},
	sources    = mln_gfx.SOURCES_NONE,
}

@(test)
port__draw__objects__vertex_slots_split_by_offset_and_stop_at_the_limit :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_scene(
		t,
		proc(t: ^testing.T, scene: ^Scene, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			names := [?]string{"a0", "a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8", "a9"}
			vertices := draw_context_add_vertices(context_, make([dynamic][4]f32, 16))
			defer vertex_buffer_destroy(&vertices)
			attributes := vertex_attribute_array_make()
			for name, i in names {
				// "a1" starts where "a0" does; the others a vertex further each.
				shared := shared_attribute_make(vertex_buffer_clone(&vertices), .Float, u32(4 * (i % 4)), 16)
				shared = shared_attribute_starting_at(shared, u32(max(i - 1, 0)))
				vertex_attribute_array_set(&attributes, name, shared)
			}
			geometry := Draw_Geometry {
				vertices     = attributes,
				vertex_count = 4,
				mode         = mln_gfx.DRAW_MODE_TRIANGLES,
				indexes      = indexes_make(slice.clone_to_dynamic([]u16{0, 1, 2})),
				ranges       = slice.clone_to_dynamic([]Draw_Range{TRIANGLE}),
			}
			mesh := objects_mesh_make(
				context_,
				mln_gfx.Shader_Key{program = &many_program},
				mln_gfx.COLOR_MODE_UNBLENDED,
				mln_gfx.CULL_FACE_MODE_DISABLED,
				geometry,
				Textures{},
			)
			defer objects_mesh_destroy(&mesh)
			logs := log_capture_make()
			defer log_capture_destroy(&logs)
			context.logger = logs.logger
			testing.expect(t, draw_it(t, scene, &mesh))
			testing.expect_value(
				t,
				log_capture_count(
					&logs,
					.Warn,
					LOG_TARGET_RENDER,
					"A program uses more vertex buffers than the limit program=Many count=9 expected=8",
				),
				1,
			)
			asked, key := scene.asked.geometries[0], &scene.asked.pipelines[0]
			testing.expect_value(t, asked.count, 8)
			testing.expect_value(t, len(key.vertex_buffers), 8)
			for i in 0 ..< 8 {
				testing.expect_value(t, asked.slices[i].offset, u64(16 * i))
				testing.expect_value(t, len(key.vertex_buffers[i].attributes), 2 if i == 0 else 1)
			}
		},
	)
}

// A refresh binds a layer's paint values again, in the attributes of the
// instances where the mesh draws some, only where the changes name them.
@(test)
port__draw__objects__paint_values_go_to_the_instances :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_scene(
		t,
		proc(t: ^testing.T, scene: ^Scene, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			Env :: struct {
				offsets: Vertex_Buffer,
				calls:   int,
				some:    bool,
			}
			env := Env{draw_context_add_vertices(context_, make([dynamic][2]f32, 8)), 0, false}
			defer vertex_buffer_destroy(&env.offsets)
			refresh :: proc(res: ^Resources, env: ^Env) -> (paint: Vertex_Binding, ok: bool) {
				env.calls += 1
				if !env.some {
					return {}, false
				}
				attribute := slice.clone_to_dynamic([]Vertex_Attribute{{"offset", .Float2, 0}})
				return vertex_binding_make(&env.offsets, 8, attribute), true
			}
			res := Resources {
				gpu      = gpu,
				context_ = context_,
			}
			for instances in ([2]bool{true, false}) {
				mesh := drawn_mesh(context_, {TRIANGLE}, instances = instances)
				defer objects_mesh_destroy(&mesh)
				testing.expect_value(t, objects_mesh_has_instances(&mesh, &res), instances)
				testing.expect(t, draw_it(t, scene, &mesh))
				geometries, calls := len(scene.asked.geometries), env.calls
				env.some = false
				refresh_paint_attributes(&mesh, &res, {}, refresh, &env)
				testing.expect_value(t, env.calls, calls)
				refresh_paint_attributes(&mesh, &res, {paint = true}, refresh, &env)
				testing.expect_value(t, env.calls, calls + 1)
				testing.expect(t, draw_it(t, scene, &mesh))
				testing.expect_value(t, len(scene.asked.geometries), geometries)
				env.some = true
				refresh_paint_attributes(&mesh, &res, {paint = true}, refresh, &env)
				testing.expect(t, draw_it(t, scene, &mesh))
				// The program reads "offset" of the instances alone.
				testing.expect_value(t, len(scene.asked.geometries), geometries + (1 if instances else 0))
				if instances {
					buffer, _, _ := draw_context_upload_vertices(context_, gpu, &env.offsets)
					testing.expect_value(t, scene.asked.geometries[geometries].slices[1].buffer, buffer)
					objects := draw_context_mesh(context_, &mesh)
					testing.expect(t, !objects.vertex_attributes_changed && !objects.instance_attributes_changed)
					testing.expect(t, draw_objects_change_paint_attributes(objects) == &objects.instance_attributes.?)
					testing.expect(t, !objects.vertex_attributes_changed && objects.instance_attributes_changed)
				}
			}
		},
	)
}

// Values of the mesh's own are uploaded again after a change, and the geometry
// that read their old buffer goes before it.
@(test)
port__draw__objects__own_attributes_drop_the_geometry :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_scene(t, proc(t: ^testing.T, scene: ^Scene, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		attributes := raw_vertices("pos", make([dynamic]u8, 16), 4, .Short2)
		testing.expect(t, vertex_attribute_array_has_own(&attributes))
		none := raw_vertices("pos", make([dynamic]u8, 16), 0, .Short2)
		testing.expect(t, !vertex_attribute_array_has_own(&none))
		vertex_attribute_array_destroy(&none)
		geometry := Draw_Geometry {
			vertices     = attributes,
			vertex_count = 4,
			mode         = mln_gfx.DRAW_MODE_TRIANGLES,
			indexes      = indexes_make(slice.clone_to_dynamic([]u16{0, 1, 2})),
			ranges       = slice.clone_to_dynamic([]Draw_Range{TRIANGLE}),
		}
		mesh := objects_mesh_make(
			context_,
			mln_gfx.Shader_Key{program = &drawn_program},
			mln_gfx.COLOR_MODE_UNBLENDED,
			mln_gfx.CULL_FACE_MODE_DISABLED,
			geometry,
			Textures{},
		)
		defer objects_mesh_destroy(&mesh)
		testing.expect(t, draw_it(t, scene, &mesh))
		objects := draw_context_mesh(context_, &mesh)
		testing.expect(t, objects.geometry != nil && !objects.vertex_attributes_changed)
		own := objects_mesh_change_vertex_attributes(&mesh, context_)
		testing.expect(t, objects.geometry == nil && objects.vertex_attributes_changed)
		vertex_attribute_array_set_own(own, "pos", .Short2, make([dynamic]u8, 32))
		testing.expect(t, draw_it(t, scene, &mesh))
		testing.expect_value(t, len(scene.asked.geometries), 2)
		testing.expect(t, scene.asked.geometries[0].slices[0].buffer != scene.asked.geometries[1].slices[0].buffer)
		testing.expect(t, draw_objects_change_paint_attributes(objects) == &objects.vertex_attributes)
		testing.expect(t, objects.geometry == nil && objects.vertex_attributes_changed)
		draw_context_destroy_released(context_, gpu)
		testing.expect(t, !resources_device_failed(&context_.device))
	})
}

// A build that fails fails the draw and the frame, with the program's name; an
// upload that fails leaves the mesh to be uploaded again.
@(test)
port__draw__objects__failures_name_the_program :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_scene(
		t,
		proc(t: ^testing.T, scene: ^Scene, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			expect_failure :: proc(t: ^testing.T, context_: ^Draw_Context, text: string, loc := #caller_location) {
				failure := resources_device_take_failure(&context_.device).? or_else ""
				testing.expect_value(t, failure, text, loc = loc)
			}
			mesh := drawn_mesh(context_, {TRIANGLE})
			defer objects_mesh_destroy(&mesh)
			res := Resources {
				gpu      = gpu,
				context_ = context_,
			}
			pixels := mln_style.bitmap_image_make(mln_style.Premultiplied, {2, 2})
			image := mln_style.shared_premultiplied_image_create(pixels)
			texture := resources_image_texture(&res, image, mln_gfx.SAMPLER_STATE_DEFAULT)
			defer store_shared_destroy(&texture)
			fake_gpu_fail_builds(&scene.asked.fake, .Pipelines, mln_gfx.Gpu_Error_Unsupported("no pipeline"))
			testing.expect(t, !draw_it(t, scene, &mesh))
			text := strings.builder_make(context.temp_allocator)
			strings.write_string(&text, "Drawing Drawn failed: ")
			mln_gfx.gpu_error_format(&text, mln_gfx.Gpu_Error_Unsupported("no pipeline"))
			expect_failure(t, context_, strings.to_string(text))
			testing.expect_value(t, made(scene), [3]int{0, 0, 0})

			// Without indexes nothing was uploaded.
			empty := drawn_mesh(context_, {TRIANGLE})
			defer objects_mesh_destroy(&empty)
			objects_mesh_replace_indexes(
				&empty,
				&res,
				draw_context_add_indexes(context_, indexes_make(make([dynamic]u16))),
				slice.clone_to_dynamic([]Draw_Range{TRIANGLE}),
			)
			testing.expect(t, !draw_it(t, scene, &empty))
			text = strings.builder_make(context.temp_allocator)
			strings.write_string(&text, "Drawing Drawn failed: ")
			mln_gfx.gpu_error_format(&text, mln_gfx.Gpu_Error_Invalid("its indexes aren't uploaded"))
			expect_failure(t, context_, strings.to_string(text))

			// A texture that fails doesn't stop the upload; a buffer does, and the
			// geometry goes, as its attributes are to be bound again.
			fake_gpu_fail_builds(&scene.asked.fake, .Shaders, mln_gfx.Gpu_Error_Unsupported("no shader"))
			fine := drawn_mesh(context_, {TRIANGLE})
			defer objects_mesh_destroy(&fine)
			objects_mesh_set_texture(&fine, &res, 0, &texture)
			scene.asked.fake.next_texture_creation_error = mln_gfx.Gpu_Error_Out_Of_Memory("no texture")
			objects_mesh_upload(&fine, gpu, context_)
			text = strings.builder_make(context.temp_allocator)
			strings.write_string(&text, "Uploading a texture failed: ")
			mln_gfx.gpu_error_format(&text, mln_gfx.Gpu_Error_Out_Of_Memory("no texture"))
			expect_failure(t, context_, strings.to_string(text))
			testing.expect(t, draw_context_gpu_texture(context_, &texture) == nil)
			pixels = mln_style.bitmap_image_make(mln_style.Premultiplied, {2, 2})
			resources_set_image(&res, &texture, mln_style.shared_premultiplied_image_create(pixels))
			objects_mesh_upload(&fine, gpu, context_)
			testing.expect(t, draw_context_gpu_texture(context_, &texture) != nil)

			// Another blend, as the context remembers the refused pipeline.
			objects_mesh_set_color_mode(&fine, &res, mln_gfx.COLOR_MODE_ADDITIVE)
			testing.expect(t, draw_it(t, scene, &fine))
			objects_fine := draw_context_mesh(context_, &fine)
			testing.expect(t, objects_fine.geometry != nil && !objects_fine.vertex_attributes_changed)
			vertices := drawn_vertices(context_, 4)
			defer vertex_buffer_destroy(&vertices)
			binding := drawn_binding(&vertices)
			defer vertex_binding_destroy(&binding)
			objects_mesh_bind_vertices(&fine, &res, &binding)
			scene.asked.no_buffers = true
			objects_mesh_upload(&fine, gpu, context_)
			scene.asked.no_buffers = false
			text = strings.builder_make(context.temp_allocator)
			strings.write_string(&text, "Uploading Drawn failed: ")
			mln_gfx.gpu_error_format(&text, mln_gfx.Gpu_Error_Out_Of_Memory("no buffer"))
			expect_failure(t, context_, strings.to_string(text))
			testing.expect(t, objects_fine.geometry == nil && objects_fine.vertex_attributes_changed)

			// Outside a pass a draw does nothing.
			open := scene.parameters.pass_state.open_pass
			scene.parameters.pass_state.open_pass = nil
			objects := draw_context_take_mesh(context_, &empty)
			testing.expect(
				t,
				draw_objects_draw(
					objects,
					gpu,
					&scene.parameters,
					&scene.frame,
					mln_gfx.DEPTH_MODE_DISABLED,
					mln_gfx.STENCIL_MODE_DISABLED,
					{},
				),
			)
			draw_context_put_mesh(context_, &empty, objects)
			scene.parameters.pass_state.open_pass = open
		},
	)
}

// A prepared pipeline is the one that a draw makes, and a mesh that drew with
// it, or draws nothing, prepares none.
@(test)
port__draw__objects__a_draw_takes_the_pipeline_prepared_for_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_scene(
		t,
		proc(t: ^testing.T, scene: ^Scene, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			prepare :: proc(
				t: ^testing.T,
				scene: ^Scene,
				mesh: ^Objects_Mesh,
				ranges: Maybe(support.Range(int)),
				loc := #caller_location,
			) -> int {
				context_ := &scene.context_
				objects := draw_context_take_mesh(context_, mesh)
				defer draw_context_put_mesh(context_, mesh, objects)
				jobs := make([dynamic]mln_gfx.Compile_Job)
				defer delete(jobs)
				depth := mln_gfx.Depth_Mode {
					func  = .Less,
					mask  = .Read_Write,
					range = {0.0, 1.0},
				}
				stencil := mln_gfx.STENCIL_MODE_DISABLED
				err := draw_objects_prepare_pipeline(
					objects,
					&scene.asked.fake.gpu,
					context_,
					{
						depth = mln_gfx.depth_state_from_depth_mode(&depth),
						stencil = mln_gfx.stencil_state_from_stencil_mode(&stencil),
						targets = scene.parameters.pass_state.open_pass.?.targets,
					},
					ranges,
					&jobs,
				)
				testing.expect(t, err == nil, loc = loc)
				made := len(jobs)
				run_compile_jobs(&jobs)
				return made
			}
			mesh := drawn_mesh(context_, {TRIANGLE})
			defer objects_mesh_destroy(&mesh)
			objects_mesh_upload(&mesh, gpu, context_)
			testing.expect_value(t, prepare(t, scene, &mesh, support.Range(int){0, 0}), 0)
			testing.expect_value(t, len(scene.asked.fake.shader_calls), 0)
			testing.expect_value(t, prepare(t, scene, &mesh, nil), 1)
			testing.expect_value(t, prepare(t, scene, &mesh, nil), 0)
			testing.expect(t, draw_it(t, scene, &mesh))
			prepared: ^mln_gfx.Pipeline_Key
			for &call in scene.asked.fake.shader_calls {
				if key, ok := &call.(Shader_Call_Prepare_Pipeline); ok {
					prepared = (^mln_gfx.Pipeline_Key)(key)
				}
			}
			testing.expect(t, prepared != nil && mln_gfx.pipeline_key_equal(prepared, &scene.asked.pipelines[0]))

			// Another mesh of the same key takes the pipeline that the draw made.
			other := drawn_mesh(context_, {TRIANGLE})
			defer objects_mesh_destroy(&other)
			objects_mesh_upload(&other, gpu, context_)
			testing.expect_value(t, prepare(t, scene, &other, nil), 0)
			testing.expect_value(t, len(draw_context_mesh(context_, &other).pipelines), 1)
			testing.expect(t, draw_it(t, scene, &other))
			testing.expect_value(t, len(scene.asked.pipelines), 1)
		},
	)
}

@(test)
port__draw__objects__blends_that_read_the_destinations_alpha :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		mesh := drawn_mesh(context_, {TRIANGLE})
		defer objects_mesh_destroy(&mesh)
		objects := draw_context_mesh(context_, &mesh)
		for factor in mln_gfx.Color_Blend_Factor_Type {
			reads := factor == .Dst_Alpha || factor == .One_Minus_Dst_Alpha
			mode := mln_gfx.COLOR_MODE_ALPHA_BLENDED
			mode.blend_function = mln_gfx.Blend_Function_Add{factor, .One}
			draw_objects_set_color_mode(objects, mode)
			testing.expectf(
				t,
				draw_objects_reads_destination_alpha(objects) == (reads || factor == .Src_Alpha_Saturate),
				"a source factor of %v",
				factor,
			)
			mode.blend_function = mln_gfx.Blend_Function_Subtract{.One, factor}
			draw_objects_set_color_mode(objects, mode)
			testing.expectf(
				t,
				draw_objects_reads_destination_alpha(objects) == reads,
				"a destination factor of %v",
				factor,
			)
		}
	})
}

// Attributes of one buffer with another stride, or that step by instance, read
// it through slots of their own, and instances that change are uploaded again.
@(test)
port__draw__objects__vertex_slots_split_by_stride_and_step :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_scene(
		t,
		proc(t: ^testing.T, scene: ^Scene, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			values: [16][2]f32
			vertices := draw_context_add_dynamic_vertices(context_, values[:])
			defer vertex_buffer_destroy(&vertices)
			attribute :: proc(
				attributes: ^Vertex_Attribute_Array,
				vertices: ^Vertex_Buffer,
				name: string,
				format: mln_gfx.Attribute_Data_Type,
				stride: u32,
			) {
				shared := shared_attribute_make(vertex_buffer_clone(vertices), format, 0, stride)
				vertex_attribute_array_set(attributes, name, shared)
			}
			attributes, instances := vertex_attribute_array_make(), vertex_attribute_array_make()
			attribute(&attributes, &vertices, "pos", .Short2, 8)
			attribute(&attributes, &vertices, "extra", .Float, 16)
			attribute(&instances, &vertices, "offset", .Float2, 8)
			attribute(&instances, &vertices, "tint", .Float, 8)
			mesh := objects_mesh_make(
				context_,
				mln_gfx.Shader_Key{program = &drawn_program},
				mln_gfx.COLOR_MODE_UNBLENDED,
				mln_gfx.CULL_FACE_MODE_DISABLED,
				{
					vertices = attributes,
					vertex_count = 4,
					mode = mln_gfx.DRAW_MODE_TRIANGLES,
					indexes = indexes_make(slice.clone_to_dynamic([]u16{0, 1, 2})),
					ranges = slice.clone_to_dynamic([]Draw_Range{TRIANGLE}),
					instances = instances,
				},
				Textures{},
			)
			defer objects_mesh_destroy(&mesh)
			testing.expect(t, draw_it(t, scene, &mesh))
			key := &scene.asked.pipelines[0]
			if testing.expect_value(t, len(key.vertex_buffers), 3) {
				Slot :: struct {
					stride: u32,
					step:   mln_gfx.Vertex_Step,
					count:  int,
				}
				for slot, i in ([3]Slot{{8, .Vertex, 1}, {16, .Vertex, 1}, {8, .Instance, 2}}) {
					layout := &key.vertex_buffers[i]
					testing.expect(
						t,
						layout.stride == slot.stride &&
						layout.step == slot.step &&
						len(layout.attributes) == slot.count,
					)
				}
			}

			// The mesh reads updates in its instances too.
			for vertex_attributes in ([2]bool{true, false}) {
				if !vertex_attributes {
					replaced := draw_context_mesh(context_, &mesh)
					plain := drawn_vertices(context_, 4)
					defer vertex_buffer_destroy(&plain)
					binding := drawn_binding(&plain)
					defer vertex_binding_destroy(&binding)
					replace_attributes(draw_objects_change_vertex_attributes(replaced), {&binding})
					testing.expect(t, draw_it(t, scene, &mesh))
				}
				values[3] += 1.0
				testing.expect(t, draw_context_update_vertices(context_, &vertices, values[:]))
				testing.expect(t, vertices_needs_upload(draw_context_vertices(context_, &vertices)))
				objects_mesh_upload(&mesh, gpu, context_)
				testing.expect(t, !vertices_needs_upload(draw_context_vertices(context_, &vertices)))
			}
		},
	)
}

// Vertices of another layout draw with another pipeline, attributes of two
// buffers read them through slots of their own, points draw at a line width of
// 1, and vertices that change under a mesh are uploaded with it.
@(test)
port__draw__objects__vertices_of_other_layouts_and_buffers_remake_the_draw :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_scene(t, proc(t: ^testing.T, scene: ^Scene, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		mesh := drawn_mesh(context_, {TRIANGLE}, {.Points, 5.0})
		defer objects_mesh_destroy(&mesh)
		testing.expect(t, draw_it(t, scene, &mesh))
		testing.expect_value(t, scene.asked.draws[0].dynamic_.line_width, 1.0)

		res := Resources {
			gpu      = gpu,
			context_ = context_,
		}
		values: [4][4]f32
		wide := draw_context_add_dynamic_vertices(context_, values[:])
		defer vertex_buffer_destroy(&wide)
		wide_binding := vertex_binding_make(
			&wide,
			16,
			slice.clone_to_dynamic([]Vertex_Attribute{{"pos", .Short2, 0}, {"extra", .Float, 4}}),
		)
		defer vertex_binding_destroy(&wide_binding)
		objects_mesh_set_vertices(&mesh, &res, {&wide_binding})
		testing.expect(t, draw_it(t, scene, &mesh))
		if testing.expect_value(t, len(scene.asked.pipelines), 2) {
			testing.expect_value(t, scene.asked.pipelines[1].vertex_buffers[0].stride, 16)
			testing.expect(t, scene.asked.draws[1].pipeline != scene.asked.draws[0].pipeline)
		}
		values[2] = 1.0
		testing.expect(t, draw_context_update_vertices(context_, &wide, values[:]))
		objects_mesh_upload(&mesh, gpu, context_)
		testing.expect(t, !vertices_needs_upload(draw_context_vertices(context_, &wide)))

		buffers: [2]Vertex_Buffer
		bindings: [2]Vertex_Binding
		for name, i in ([2]string{"pos", "extra"}) {
			buffers[i] = drawn_vertices(context_, 4)
			attribute := Vertex_Attribute{name, .Short2 if i == 0 else .Float, 0}
			bindings[i] = vertex_binding_make(
				&buffers[i],
				u32(size_of(Drawn_Vertex)),
				slice.clone_to_dynamic([]Vertex_Attribute{attribute}),
			)
		}
		defer for i in 0 ..< 2 {
			vertex_binding_destroy(&bindings[i])
			vertex_buffer_destroy(&buffers[i])
		}
		objects_mesh_set_vertices(&mesh, &res, {&bindings[0], &bindings[1]})
		testing.expect(t, draw_it(t, scene, &mesh))
		asked := slice.last(scene.asked.geometries[:])
		testing.expect_value(t, asked.count, 2)
		testing.expect(t, asked.slices[0].buffer != asked.slices[1].buffer)
		testing.expect(t, asked.slices[0].offset == 0 && asked.slices[1].offset == 0)
	})
}

// A frame's bindings of a mesh go with the next sweep after the mesh does.
@(test)
port__draw__objects__a_sweep_drops_the_bindings_of_dropped_meshes :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_scene(t, proc(t: ^testing.T, scene: ^Scene, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		kept, dropped := drawn_mesh(context_, {TRIANGLE}), drawn_mesh(context_, {TRIANGLE})
		defer objects_mesh_destroy(&kept)
		testing.expect(t, draw_it(t, scene, &kept) && draw_it(t, scene, &dropped))
		draw_buffers_sweep(&scene.frame)
		testing.expect_value(t, draw_buffers_bound_meshes(&scene.frame), 2)
		objects_mesh_destroy(&dropped)
		testing.expect_value(t, draw_buffers_bound_meshes(&scene.frame), 2)
		draw_buffers_sweep(&scene.frame)
		testing.expect_value(t, draw_buffers_bound_meshes(&scene.frame), 1)
		testing.expect(t, draw_it(t, scene, &kept))
		testing.expect_value(t, len(scene.asked.bindings), 2)
	})
}
