#+test
#+private file
package mln_engine

import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support/testkit"

test_raw_program := mln_gfx.Program {
	name                = "TestRawProgram",
	buffers             = []mln_gfx.Program_Buffer {
		mln_gfx.program_buffer_storage(&layer_composite_ubo_block, "per_draw", .Both),
		mln_gfx.program_buffer_uniform(&sky_props_ubo_block, "group_block", 0, .Fragment),
	},
	paint_params        = nil,
	projection          = .Per_Draw,
	clip_layer_depth    = false,
	attributes          = []mln_gfx.Attribute{POS},
	instance_attributes = {},
	textures            = {},
	properties          = {},
	defines             = {},
	sources             = mln_gfx.SOURCES_NONE,
}

test_own_proj_program := mln_gfx.Program {
	name                = "TestOwnProjProgram",
	buffers             = {},
	paint_params        = nil,
	projection          = .Own,
	clip_layer_depth    = false,
	attributes          = []mln_gfx.Attribute{POS},
	instance_attributes = {},
	textures            = {},
	properties          = {},
	defines             = {},
	sources             = mln_gfx.SOURCES_NONE,
}

// The caller frees the mesh with `objects_mesh_destroy`.
test_mesh :: proc(context_: ^Draw_Context, program: ^mln_gfx.Program) -> Objects_Mesh {
	shader := draw_context_shader_key(context_, program, Uniforms{}, .Mercator)
	verts := draw_context_add_vertices(context_, slice.clone_to_dynamic([][2]i16{{0, 0}, {1, 0}, {0, 1}}))
	attrs := vertex_attribute_array_make()
	vertex_attribute_array_set(&attrs, "pos", shared_attribute_make(verts, .Short2, 0, 4))
	geometry := Draw_Geometry {
		vertices     = attrs,
		vertex_count = 3,
		mode         = mln_gfx.DRAW_MODE_TRIANGLES,
		indexes      = indexes_make(slice.clone_to_dynamic([]u16{0, 1, 2})),
		ranges       = slice.clone_to_dynamic([]Draw_Range{draw_range_indexes(0)}),
		instances    = nil,
	}
	return objects_mesh_make(
		context_,
		shader,
		mln_gfx.COLOR_MODE_ALPHA_BLENDED,
		mln_gfx.CULL_FACE_MODE_DISABLED,
		geometry,
		Textures{},
	)
}

@(test)
draw__draws__tests__raw_draw_and_block_validation_checks_errors_and_accepts_valid_inputs :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			raw_mesh := test_mesh(context_, &test_raw_program)
			defer objects_mesh_destroy(&raw_mesh)
			own_proj_mesh := test_mesh(context_, &test_own_proj_program)
			defer objects_mesh_destroy(&own_proj_mesh)
			tile := overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0))
			proj: mln_gfx.Projection_UBO
			draw := DRAW_DEFAULT
			clipped := DRAW_DEFAULT
			clipped.clip = true

			group := group_default()
			defer group_destroy(&group)

			// Projection::Own rejected.
			testing.expect(t, group_push_raw(&group, &own_proj_mesh, draw, {}) != nil)

			// Clip without tile rejected.
			per_draw := make([]u8, size_of(Layer_Composite_UBO), context.temp_allocator)
			testing.expect(t, group_push_raw(&group, &raw_mesh, clipped, {per_draw}) != nil)

			// Wrong per-draw block count rejected.
			testing.expect(t, group_push_raw(&group, &raw_mesh, draw, {}) != nil)
			testing.expect(t, group_push_raw(&group, &raw_mesh, draw, {per_draw, per_draw}) != nil)

			// Wrong per-draw block byte length rejected.
			wrong_len: [4]u8
			testing.expect(t, group_push_raw(&group, &raw_mesh, draw, {wrong_len[:]}) != nil)

			// Group block same name with different byte length rejected.
			block_ok := make([]u8, size_of(Sky_Props_UBO), context.temp_allocator)
			slice.fill(block_ok, 1)
			block_wrong: [8]u8
			slice.fill(block_wrong[:], 2)
			testing.expect(t, group_block_raw(&group, &sky_props_ubo_block, block_ok) == nil)
			testing.expect(t, group_block_raw(&group, &sky_props_ubo_block, block_wrong[:]) != nil)
			// Updating same name with same length succeeds.
			block_ok_2 := make([]u8, size_of(Sky_Props_UBO), context.temp_allocator)
			slice.fill(block_ok_2, 3)
			testing.expect(t, group_block_raw(&group, &sky_props_ubo_block, block_ok_2) == nil)

			// Valid push_raw and push_at_raw succeed and finish cleanly.
			testing.expect(t, group_push_raw(&group, &raw_mesh, draw, {per_draw}) == nil)
			testing.expect(t, group_push_at_raw(&group, &raw_mesh, tile, &proj, clipped, {per_draw}) == nil)
			group_finish(&group, gpu, context_, nil, {overscaled_tile_id_to_unwrapped(tile)})
			group_upload(&group, gpu, context_, nil)
			testing.expect_value(t, len(group.draws), 2)
			testing.expectf(
				t,
				slice.equal(group.stencil_tiles[:], []Unwrapped_Tile_ID{overscaled_tile_id_to_unwrapped(tile)}),
				"stencil_tiles = %v",
				group.stencil_tiles[:],
			)
		},
	)
}

@(test)
draw__draws__tests__mesh_bind_vertices_replaces_bound_vertices_and_uploads :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		mesh := test_mesh(context_, &test_raw_program)
		defer objects_mesh_destroy(&mesh)
		extra := draw_context_add_vertices(context_, slice.clone_to_dynamic([][2]i16{{10, 20}, {30, 40}, {50, 60}}))
		defer vertex_buffer_destroy(&extra)
		res := Resources {
			gpu      = gpu,
			context_ = context_,
		}
		binding := vertex_binding_make(
			&extra,
			4,
			slice.clone_to_dynamic([]Vertex_Attribute{{name = "pos", format = .Short2, offset = 0}}),
		)
		defer vertex_binding_destroy(&binding)
		objects_mesh_bind_vertices(&mesh, &res, &binding)
		objects_mesh_upload(&mesh, res.gpu, res.context_)
		stored := draw_context_vertices(res.context_, &extra)
		testing.expect(t, stored != nil && !vertices_needs_upload(stored))
	})
}

test_clip_depth_program := mln_gfx.Program {
	name                = "TestClipDepthProgram",
	buffers             = {},
	paint_params        = nil,
	projection          = .Per_Draw,
	clip_layer_depth    = true,
	attributes          = []mln_gfx.Attribute{POS},
	instance_attributes = {},
	textures            = {},
	properties          = {},
	defines             = {},
	sources             = mln_gfx.SOURCES_NONE,
}

@(test)
draw__draws__tests__clip_layer_depth_patches_eligible_2d_draws :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			opt_in := test_mesh(context_, &test_clip_depth_program)
			defer objects_mesh_destroy(&opt_in)
			opt_out := test_mesh(context_, &test_raw_program)
			defer objects_mesh_destroy(&opt_out)
			tile := overscaled_tile_id_make(0, 0, mln_style.canonical_tile_id_make(0, 0, 0))
			proj: mln_gfx.Projection_UBO
			depth := Clip_Layer_Depth {
				depth_range_size = 0.9,
				current_layer    = 4,
			}

			group := group_default()
			defer group_destroy(&group)
			// 0: ReadOnly on opt-in program -> clip-space layer depth with fixed [0, 1] viewport.
			draw := DRAW_DEFAULT
			draw.order = 0
			draw.depth = Depth_Layer {
				sub_layer = .L2,
				mask      = .Read_Only,
			}
			group_push_at(&group, &opt_in, tile, &proj, draw)
			// 1: ReadWrite on opt-in program -> keeps viewport depth range (avoids self-z-fighting)
			//    with negative depth_offset sentinel to flatten clip Z to 0.
			draw = DRAW_DEFAULT
			draw.order = 1
			draw.depth = Depth_Layer {
				sub_layer = .L1,
				mask      = .Read_Write,
			}
			group_push_at(&group, &opt_in, tile, &proj, draw)
			// 2: ReadOnly on non-opt-in program -> untouched.
			per_draw := make([]u8, size_of(Layer_Composite_UBO), context.temp_allocator)
			draw = DRAW_DEFAULT
			draw.order = 2
			draw.depth = Depth_Layer {
				sub_layer = .L0,
				mask      = .Read_Only,
			}
			if err := group_push_at_raw(&group, &opt_out, tile, &proj, draw, {per_draw}); err != nil {
				testing.fail_now(t, err.message)
			}
			group_block(&group, &sky_props_ubo_block, &Sky_Props_UBO{})

			group_finish(&group, gpu, context_, nil, {})
			group_upload(&group, gpu, context_, depth)

			expected_z := paint_parameters_sublayer_depth(depth.depth_range_size, depth.current_layer, .L2)
			testing.expect_value(t, group.draws[0].clip_depth_patch, Clip_Depth_Patch.Fixed_Viewport)
			testing.expect_value(t, group.projections[0].depth_offset, expected_z)
			testing.expect_value(t, group.draws[1].clip_depth_patch, Clip_Depth_Patch.Flat_Zero)
			testing.expect_value(t, group.projections[1].depth_offset, -1.0)
			testing.expect_value(t, group.draws[2].clip_depth_patch, Clip_Depth_Patch.None)
			testing.expect_value(t, group.projections[2].depth_offset, 0.0)

			// Retained group without a new finish(): changing clip_depth
			// re-patches depth_offset and resets both ReadOnly and ReadWrite to 0 when disabled.
			depth2 := Clip_Layer_Depth {
				depth_range_size = 0.9,
				current_layer    = 7,
			}
			group_upload(&group, gpu, context_, depth2)
			expected_z2 := paint_parameters_sublayer_depth(depth2.depth_range_size, depth2.current_layer, .L2)
			testing.expect_value(t, group.draws[0].clip_depth_patch, Clip_Depth_Patch.Fixed_Viewport)
			testing.expect_value(t, group.projections[0].depth_offset, expected_z2)
			testing.expect_value(t, group.draws[1].clip_depth_patch, Clip_Depth_Patch.Flat_Zero)
			testing.expect_value(t, group.projections[1].depth_offset, -1.0)

			group_upload(&group, gpu, context_, nil)
			testing.expect_value(t, group.draws[0].clip_depth_patch, Clip_Depth_Patch.None)
			testing.expect_value(t, group.projections[0].depth_offset, 0.0)
			testing.expect_value(t, group.draws[1].clip_depth_patch, Clip_Depth_Patch.None)
			testing.expect_value(t, group.projections[1].depth_offset, 0.0)

			// Without ClipLayerDepth (e.g. globe, horizon, terrain), caller-supplied
			// depth_offset (such as a globe layer offset) stays untouched.
			globe_proj := mln_gfx.Projection_UBO {
				depth_offset = 0.25,
			}
			draw = DRAW_DEFAULT
			draw.order = 0
			draw.depth = Depth_Layer {
				sub_layer = .L0,
				mask      = .Read_Only,
			}
			group_push_at(&group, &opt_in, tile, &globe_proj, draw)
			group_finish(&group, gpu, context_, nil, {})
			group_upload(&group, gpu, context_, nil)
			testing.expect_value(t, group.draws[0].clip_depth_patch, Clip_Depth_Patch.None)
			testing.expect_value(t, group.projections[0].depth_offset, 0.25)
		},
	)
}

@(test)
draw__draws__tests__sub_layers_of_a_layer_stay_below_the_next_layers :: proc(t: ^testing.T) {
	testkit.begin(t)
	range: f32 = 0.5
	for layer in u32(0) ..< 4 {
		depths: [3]f32
		for sub_layer, i in ([3]Sub_Layer{.L0, .L1, .L2}) {
			depths[i] = paint_parameters_sublayer_depth(range, layer, sub_layer)
		}
		next := paint_parameters_sublayer_depth(range, layer + 1, .L0)
		testing.expectf(
			t,
			depths[0] < depths[1] && depths[1] < depths[2] && depths[2] < next,
			"layer %d: %v",
			layer,
			depths,
		)
	}
}

@(test)
draw__draws__tests__horizon_depth_layout_keeps_sublayer_intervals_disjoint :: proc(t: ^testing.T) {
	testkit.begin(t)
	for groups in ([4]int{1, 8, 60, 300}) {
		layout := layer_depth_layout_for_groups(groups, true)
		testing.expectf(t, layout.range_size >= 0.74 && layout.range_size < 1.0, "groups=%d: %v", groups, layout)
		testing.expectf(t, layout.span > 0.0 && layout.span < layout.step, "groups=%d: %v", groups, layout)

		// Topmost 2D sub-layer interval stays strictly behind 3D volumes `[0, range_size]`.
		top_hi := layer_depth_layout_sublayer_depth(layout, 0, .L0)
		testing.expectf(t, top_hi - layout.span > layout.range_size, "groups=%d", groups)

		// Every consecutive sub-layer interval `[d - span, d]` is strictly disjoint.
		prev_hi := layout.range_size
		for layer in u32(0) ..< u32(groups) {
			for sub_layer in ([3]Sub_Layer{.L0, .L1, .L2}) {
				hi := layer_depth_layout_sublayer_depth(layout, layer, sub_layer)
				lo := hi - layout.span
				testing.expectf(
					t,
					prev_hi < lo && lo < hi && hi < 1.0,
					"groups=%d layer=%d: %v..%v..%v",
					groups,
					layer,
					prev_hi,
					lo,
					hi,
				)
				prev_hi = hi
			}
		}

		// Sky sits behind the bottommost map layer and clamps cleanly at 1.0.
		sky_hi := layer_depth_layout_sublayer_depth(layout, u32(groups) + 1, .L0)
		testing.expectf(t, sky_hi - layout.span > prev_hi, "groups=%d", groups)
		testing.expectf(t, math.abs(sky_hi - 1.0) <= 1e-6, "groups=%d sky_hi=%v", groups, sky_hi)
	}
}

// The first draw and the number of tiles of each run of draws that
// clip, one after another, to the tiles at `xs` on zoom 9's first row. In temp
// memory.
runs_of_tiles :: proc(xs: []i64) -> [][2]int {
	tiles := make([dynamic]Maybe(Unwrapped_Tile_ID), 0, len(xs), context.temp_allocator)
	for x in xs {
		append(&tiles, unwrapped_tile_id_make(9, x, 0))
	}
	runs := stencil_run_of_tiles(tiles[:], context.temp_allocator)
	counts := make([dynamic][2]int, 0, len(runs), context.temp_allocator)
	for &run in runs {
		append(&counts, [2]int{run.first_draw, mln_style.sorted_set_len(&run.tiles)})
	}
	return counts[:]
}

// The columns from `start` to before `end`, in temp memory.
columns :: proc(start, end: i64) -> [dynamic]i64 {
	xs := make([dynamic]i64, 0, int(end - start), context.temp_allocator)
	for x in start ..< end {
		append(&xs, x)
	}
	return xs
}

expect_runs :: proc(t: ^testing.T, runs: [][2]int, expected: [][2]int, loc := #caller_location) {
	testing.expectf(t, slice.equal(runs, expected), "expected %v, got %v", expected, runs, loc = loc)
}

@(test)
draw__draws__tests__stencil_runs_split_only_where_a_tile_would_pass_the_stencils_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	xs := columns(0, 255)
	expect_runs(t, runs_of_tiles(xs[:]), {{0, 255}})
	xs = columns(0, 362)
	expect_runs(t, runs_of_tiles(xs[:]), {{0, 255}, {255, 107}})
}

@(test)
draw__draws__tests__stencil_runs_keep_a_draw_in_the_run_that_masks_its_tile :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Fills of 300 tiles and then their outlines: three runs, where
	// masks of 255 tiles at a time in the tiles' order would take four.
	xs := columns(0, 300)
	for x in i64(0) ..< 300 {
		append(&xs, x)
	}
	expect_runs(t, runs_of_tiles(xs[:]), {{0, 255}, {255, 255}, {510, 90}})
	// Draws that alternate between tiles far apart in the tiles' order.
	clear(&xs)
	for x in i64(0) ..< 200 {
		append(&xs, x, x + 200)
	}
	expect_runs(t, runs_of_tiles(xs[:]), {{0, 255}, {255, 145}})
}

@(test)
draw__draws__tests__stencil_runs_skip_draws_that_dont_clip :: proc(t: ^testing.T) {
	testkit.begin(t)
	tiles := make([dynamic]Maybe(Unwrapped_Tile_ID), 0, 300, context.temp_allocator)
	for x in i64(0) ..< 300 {
		tile: Maybe(Unwrapped_Tile_ID)
		if x % 2 == 0 {
			tile = unwrapped_tile_id_make(9, x, 0)
		}
		append(&tiles, tile)
	}
	runs := stencil_run_of_tiles(tiles[:], context.temp_allocator)
	testing.expect_value(t, len(runs), 1)
	if len(runs) != 1 {
		return
	}
	testing.expect_value(t, mln_style.sorted_set_len(&runs[0].tiles), 150)
}

// The bytes a group writes, the passes, depths, stencils and pipelines it draws
// with, and the bookkeeping of a layer's draws.

TEST_SIZE :: mln_gfx.Size{64, 64}
TARGETS :: mln_gfx.Target_Formats {
	color         = .Rgba8_Unorm,
	depth_stencil = .Depth24_Plus_Stencil8,
	sample_count  = 1,
}

// A draw that a `Recorder` drew, with its pipeline's depth and stencil.
Recorded_Draw :: struct {
	pass:         int, // the passes begun before it, its own included
	global_index: u32,
	index_count:  u32,
	reference:    u8,
	range:        [2]f32,
	depth:        mln_gfx.Depth_State,
	stencil:      mln_gfx.Stencil_State,
}

// A `Fake_Gpu` that keeps its draws. It must not move once `recorder_init` ran.
Recorder :: struct {
	fake:   Fake_Gpu,
	vtable: mln_gfx.Gpu_VTable, // the fake's, but for what records
	fakes:  ^mln_gfx.Gpu_VTable, // Borrowed: static.
	states: map[mln_gfx.Pipeline_Id]mln_gfx.Fixed_State, // Owned.
	draws:  [dynamic]Recorded_Draw, // Owned.
	writes: [dynamic]mln_gfx.Buffer_Id, // Owned. The buffers written, in order.
}

recorder_init :: proc(self: ^Recorder) {
	self.fake = fake_gpu_default()
	self.fakes = self.fake.gpu.vtable
	self.vtable = self.fakes^
	self.vtable.create_pipeline = proc(
		gpu: ^mln_gfx.Gpu,
		desc: ^mln_gfx.Pipeline_Desc,
	) -> (
		id: mln_gfx.Pipeline_Id,
		err: mln_gfx.Gpu_Error,
	) {
		self := recorder_of(gpu)
		id = self.fakes.create_pipeline(gpu, desc) or_return
		self.states[id] = desc.state
		return id, nil
	}
	self.vtable.write_buffer = proc(
		gpu: ^mln_gfx.Gpu,
		buffer: mln_gfx.Buffer_Id,
		offset: u64,
		data: []u8,
	) -> mln_gfx.Gpu_Error {
		self := recorder_of(gpu)
		append(&self.writes, buffer)
		return self.fakes.write_buffer(gpu, buffer, offset, data)
	}
	self.vtable.draw = proc(gpu: ^mln_gfx.Gpu, draw: ^mln_gfx.Draw) -> mln_gfx.Gpu_Error {
		self := recorder_of(gpu)
		self.fakes.draw(gpu, draw) or_return
		state := self.states[draw.pipeline]
		append(
			&self.draws,
			Recorded_Draw {
				pass = len(self.fake.passes),
				global_index = draw.global_index,
				index_count = draw.index_count,
				reference = draw.dynamic_.stencil_reference,
				range = {draw.dynamic_.depth_range.near, draw.dynamic_.depth_range.far},
				depth = state.depth,
				stencil = state.stencil,
			},
		)
		return nil
	}
	self.fake.gpu.vtable = &self.vtable
}

recorder_of :: proc(gpu: ^mln_gfx.Gpu) -> ^Recorder {
	return container_of(container_of(gpu, Fake_Gpu, "gpu"), Recorder, "fake")
}

recorder_destroy :: proc(self: ^Recorder) {
	fake_gpu_destroy(&self.fake)
	delete(self.states)
	delete(self.draws)
	delete(self.writes)
}

// A frame of a flat map and what an encode of it needs. It must not move once
// `scene_init` ran.
Scene :: struct {
	recorder:        Recorder,
	context_:        Draw_Context,
	clip_masks:      Clip_Masks,
	layer_composite: Layer_Composite,
	frame:           Render_Frame,
	params:          Paint_Parameters,
	target:          Open_Pass,
}

scene_init :: proc(
	t: ^testing.T,
	self: ^Scene,
	stencil_clear := mln_gfx.Stencil_Clear_Method.Draw,
) -> (
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
) {
	recorder_init(&self.recorder)
	caps := mln_gfx.gpu_caps(&self.recorder.fake.gpu)^
	caps.stencil_clear = stencil_clear
	fake_gpu_set_caps(&self.recorder.fake, caps)
	gpu, context_ = &self.recorder.fake.gpu, &self.context_
	context_^ = draw_context_make(mln_gfx.gpu_caps(gpu)^)
	self.clip_masks = clip_masks_default()
	self.layer_composite = layer_composite_default()
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	err := transform_resize(&transform, {TEST_SIZE.width, TEST_SIZE.height})
	testing.expectf(t, err == nil, "%v", err)
	self.frame = render_frame_make(&transform.state.view, false, nil)
	self.params = paint_parameters_make(
		context_,
		&self.clip_masks,
		&self.layer_composite,
		&self.frame,
		{
			pixel_ratio = 1.0,
			renderable_size = TEST_SIZE,
			scissor_rect = mln_gfx.scissor_whole(TEST_SIZE),
			composites_with_frame_depth = false,
		},
	)
	attachment :: proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, format: mln_gfx.Texture_Format) -> mln_gfx.Texture_Id {
		desc := mln_gfx.Texture_Desc {
			label = "test",
			size = TEST_SIZE,
			format = format,
			usage = {render_target = true},
			sample_count = 1,
		}
		id, err := mln_gfx.gpu_create_texture(gpu, &desc)
		testing.expectf(t, err == nil, "%v", err)
		return id
	}
	color, depth_stencil := attachment(t, gpu, .Rgba8_Unorm), attachment(t, gpu, .Depth24_Plus_Stencil8)
	self.target = {
		label = "main",
		color = mln_gfx.Color_Attachment{texture = color, load = {0.0, 0.0, 0.0, 1.0}},
		depth_stencil = mln_gfx.depth_stencil_attachment_cleared(depth_stencil, .Store),
		size = TEST_SIZE,
		targets = TARGETS,
	}
	return
}

// Checks that nothing failed, and drops the scene.
scene_destroy :: proc(t: ^testing.T, self: ^Scene, loc := #caller_location) {
	failure, failed := resources_device_take_failure(&self.context_.device).?
	testing.expectf(t, !failed, "%s", failure, loc = loc)
	paint_parameters_destroy(&self.params)
	render_frame_destroy(&self.frame)
	clip_masks_destroy(&self.clip_masks)
	layer_composite_destroy(&self.layer_composite)
	draw_context_tear_down(&self.context_, &self.recorder.fake.gpu)
	draw_context_destroy(&self.context_)
	// The two attachments.
	testing.expect_value(t, fake_gpu_live(&self.recorder.fake), 2, loc = loc)
	recorder_destroy(&self.recorder)
}

// Draws `group` in a pass of `state`, which it takes ownership of, and returns
// whether no draw failed.
render_in_pass :: proc(
	params: ^Paint_Parameters,
	gpu: ^mln_gfx.Gpu,
	pass: Open_Pass,
	state: Pass_State,
	group: ^Group,
) -> (
	drawn: bool,
	err: mln_gfx.Gpu_Error,
) {
	outer := paint_parameters_enter_pass(params, gpu, pass, state) or_return
	drawn = group_render(group, gpu, params)
	return drawn, paint_parameters_leave_pass(params, gpu, outer)
}

// Draws `group` in a pass of `state`, and returns the draws it made, borrowed
// until the next pass. Takes ownership of `state`.
scene_render :: proc(t: ^testing.T, self: ^Scene, group: ^Group, state: Pass_State) -> []Recorded_Draw {
	clear(&self.recorder.draws)
	drawn, err := render_in_pass(&self.params, &self.recorder.fake.gpu, self.target, state, group)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect(t, drawn, "no draw failed")
	return self.recorder.draws[:]
}

state_of :: proc(pass: Pass, current_layer: u32) -> Pass_State {
	state := pass_state_make(pass, layer_depth_layout_for_groups(4, false), mln_gfx.scissor_whole(TEST_SIZE))
	state.current_layer = current_layer
	return state
}

plain_program := mln_gfx.Program {
	name       = "TestPlainProgram",
	projection = .Per_Draw,
	attributes = []mln_gfx.Attribute{POS},
	sources    = mln_gfx.SOURCES_NONE,
}

// `test_mesh`, but for its one range, which draws its three indexes.
drawn_mesh :: proc(context_: ^Draw_Context, program: ^mln_gfx.Program) -> Objects_Mesh {
	mesh := test_mesh(context_, program)
	objects := draw_context_mesh(context_, &mesh)
	objects.ranges[0] = draw_range_indexes(3)
	return mesh
}

draw_of :: proc(order: i64, depth: Depth, clip := false, opaque := false) -> Draw {
	return {order = order, opaque = opaque, depth = depth, clip = clip}
}

stencil_state :: proc(mode: mln_gfx.Stencil_Mode) -> mln_gfx.Stencil_State {
	mode := mode
	return mln_gfx.stencil_state_from_stencil_mode(&mode)
}

expect_draws :: proc(t: ^testing.T, draws: []Recorded_Draw, expected: []Recorded_Draw, loc := #caller_location) {
	if !testing.expect_value(t, len(draws), len(expected), loc = loc) {
		return
	}
	for draw, i in draws {
		testing.expectf(t, draw == expected[i], "draw %d: expected %v, got %v", i, expected[i], draw, loc = loc)
	}
}

// Each draw draws in one of the frame's passes, in order, at its sub-layer's
// depth or none, over its tile's mask where it clips.
@(test)
port__draw__draws__a_group_draws_each_draw_in_one_pass_at_its_depth_and_mask :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	gpu, context_ := scene_init(t, &scene)
	defer scene_destroy(t, &scene)
	mesh, clip_mesh := drawn_mesh(context_, &plain_program), drawn_mesh(context_, &test_clip_depth_program)
	defer objects_mesh_destroy(&mesh)
	defer objects_mesh_destroy(&clip_mesh)
	west, east := overscaled_tile_id_with_zxy(1, 0, 1, 0, 0), overscaled_tile_id_with_zxy(1, 0, 1, 1, 0)
	tiles := [2]Unwrapped_Tile_ID{overscaled_tile_id_to_unwrapped(west), overscaled_tile_id_to_unwrapped(east)}
	proj: mln_gfx.Projection_UBO

	group := group_default()
	defer group_destroy(&group)
	// Pushed out of their order.
	group_push(&group, &mesh, draw_of(9, Depth_Off{}))
	group_push_at(&group, &clip_mesh, east, &proj, draw_of(4, Depth_Layer{.L2, .Read_Only}, clip = true))
	group_push_at(&group, &mesh, west, &proj, draw_of(4, Depth_Layer{.L1, .Read_Only}, clip = true))
	group_push_at(&group, &mesh, west, &proj, draw_of(-1, Depth_Layer{.L0, .Read_Write}, opaque = true, clip = true))
	// Past the mesh's one range: it draws nothing.
	group_push_ranges_at(&group, &mesh, {1, 2}, west, &proj, draw_of(5, Depth_Off{}))
	group_finish(&group, gpu, context_, nil, tiles[:])
	testing.expect_value(t, len(group_stencil_tiles(&group)), 2)
	testing.expect(t, group_draws(&group))
	testing.expect(t, group_bypasses_depth(&group))
	testing.expect_value(t, group_stencil_budget(&group), 4)
	layout := layer_depth_layout_for_groups(4, false)
	group_upload(&group, gpu, context_, Clip_Layer_Depth{layout.range_size, 2})

	flat := mln_gfx.Depth_State {
		compare = .Always,
		write   = false,
	}
	reads := mln_gfx.Depth_State {
		compare = .Less_Equal,
		write   = false,
	}
	writes := mln_gfx.Depth_State {
		compare = .Less_Equal,
		write   = true,
	}
	clips := stencil_state(paint_parameters_clipping_stencil(0))
	free_ := stencil_state(mln_gfx.STENCIL_MODE_DISABLED)
	d0 := layer_depth_layout_sublayer_depth(layout, 2, .L0)
	d1 := layer_depth_layout_sublayer_depth(layout, 2, .L1)
	opaque_ := Recorded_Draw{1, 0, 3, 1, {d0, d0}, writes, clips}
	east_ := Recorded_Draw{2, 1, 3, 2, {0.0, 1.0}, reads, clips}
	west_ := Recorded_Draw{2, 2, 3, 1, {d1, d1}, reads, clips}
	off := Recorded_Draw{2, 4, 3, 0, {0.0, 1.0}, flat, free_}
	expect_draws(t, scene_render(t, &scene, &group, state_of(.Opaque, 2)), {opaque_})
	expect_draws(t, scene_render(t, &scene, &group, state_of(.Translucent, 2)), {east_, west_, off})
	testing.expect_value(t, context_.device.stats.stencil_updates, 2)

	// A layer kept out of the opaque pass draws all in the translucent one.
	state := state_of(.Opaque, 2)
	state.opaque_pass_cutoff = 3
	expect_draws(t, scene_render(t, &scene, &group, state), {})
	state = state_of(.Translucent, 2)
	state.opaque_pass_cutoff = 3
	for expected in ([4]^Recorded_Draw{&opaque_, &east_, &west_, &off}) {
		expected.pass = 4
	}
	expect_draws(t, scene_render(t, &scene, &group, state), {opaque_, east_, west_, off})

	// Outside a pass, and without draws, there is nothing to draw.
	testing.expect(t, group_render(&group, gpu, &scene.params))
	group_clear(&group)
	testing.expect(t, !group_draws(&group))
	testing.expect_value(t, len(group.projections), 0)
	testing.expect_value(t, group_stencil_budget(&group), 0)
	expect_draws(t, scene_render(t, &scene, &group, state_of(.Translucent, 2)), {})
}

// The 3D draws that clip share one stencil value, those that don't use none, and
// where there are any the tiles' masks don't draw.
@(test)
port__draw__draws__volumes_share_one_stencil_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	gpu, context_ := scene_init(t, &scene)
	defer scene_destroy(t, &scene)
	mesh := drawn_mesh(context_, &plain_program)
	defer objects_mesh_destroy(&mesh)
	group := group_default()
	defer group_destroy(&group)
	group_push(&group, &mesh, draw_of(0, Depth_Volume{.Read_Write}, clip = true))
	group_push(&group, &mesh, draw_of(1, Depth_Volume{.Read_Only}))
	group_push(&group, &mesh, draw_of(2, Depth_Volume{.Read_Only}, clip = true))
	group_finish(&group, gpu, context_, nil, nil)
	group_upload(&group, gpu, context_, nil)
	testing.expect(t, group_stencil_tiles(&group) == nil)
	testing.expect(t, !group_bypasses_depth(&group))
	testing.expect_value(t, group_stencil_budget(&group), 2)

	size := layer_depth_layout_for_groups(4, false).range_size
	reads, writes := mln_gfx.Depth_State {
			compare = .Less_Equal,
		}, mln_gfx.Depth_State {
			compare = .Less_Equal,
			write   = true,
		}
	clips := stencil_state(paint_parameters_volume_stencil(0))
	free_ := stencil_state(mln_gfx.STENCIL_MODE_DISABLED)
	expected := []Recorded_Draw {
		{1, 0, 3, 1, {0.0, size}, writes, clips},
		{1, 1, 3, 0, {0.0, size}, reads, free_},
		{1, 2, 3, 1, {0.0, size}, reads, clips},
	}
	expect_draws(t, scene_render(t, &scene, &group, state_of(.Translucent, 0)), expected)

	group_push(&group, &mesh, draw_of(0, Depth_Volume{.Read_Only}))
	group_finish(&group, gpu, context_, nil, nil)
	testing.expect_value(t, group_stencil_budget(&group), 0)

	// Beside one, a 2D draw's tile has no mask.
	tile := overscaled_tile_id_with_zxy(0, 0, 0, 0, 0)
	proj: mln_gfx.Projection_UBO
	group_push(&group, &mesh, draw_of(0, Depth_Volume{.Read_Only}))
	group_push_at(&group, &mesh, tile, &proj, draw_of(1, Depth_Off{}, clip = true))
	group_finish(&group, gpu, context_, nil, {overscaled_tile_id_to_unwrapped(tile)})
	group_upload(&group, gpu, context_, nil)
	draws := scene_render(t, &scene, &group, state_of(.Translucent, 0))
	testing.expect_value(t, len(draws), 2)
	testing.expect_value(t, draws[1].reference, 0)
	testing.expect(t, draws[1].stencil == stencil_state(paint_parameters_clipping_stencil(0)))
	testing.expect_value(t, context_.device.stats.stencil_updates, 0)
}

// For more tiles than the stencil has values, the masks of each run draw before
// its first draw.
@(test)
port__draw__draws__runs_of_draws_mask_their_own_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	gpu, context_ := scene_init(t, &scene)
	defer scene_destroy(t, &scene)
	mesh := drawn_mesh(context_, &plain_program)
	defer objects_mesh_destroy(&mesh)
	group := group_default()
	defer group_destroy(&group)
	proj: mln_gfx.Projection_UBO
	// A draw that doesn't clip takes no value for its tile.
	beside := overscaled_tile_id_with_zxy(9, 0, 9, 400, 0)
	group_push_at(&group, &mesh, beside, &proj, draw_of(-1, Depth_Off{}))
	tiles: [300]Unwrapped_Tile_ID
	for &tile, x in tiles {
		id := overscaled_tile_id_with_zxy(9, 0, 9, u32(x), 0)
		tile = overscaled_tile_id_to_unwrapped(id)
		group_push_at(&group, &mesh, id, &proj, draw_of(0, Depth_Off{}, clip = true))
	}
	group_push(&group, &mesh, draw_of(1, Depth_Off{}))
	group_finish(&group, gpu, context_, nil, tiles[:])
	group_upload(&group, gpu, context_, nil)
	testing.expect_value(t, group_stencil_budget(&group), 256)
	draws := scene_render(t, &scene, &group, state_of(.Translucent, 0))
	testing.expect_value(t, len(draws), 302)
	for draw, i in draws {
		testing.expect_value(t, draw.global_index, u32(i))
		// The first and the last don't clip.
		expected := i if i <= 255 else i - 255
		testing.expect_value(t, int(draw.reference), 0 if i == 301 else expected)
	}
	stats := &context_.device.stats
	testing.expect_value(t, stats.stencil_clears, 2)
	testing.expect_value(t, stats.stencil_updates, 2)

	// Beside a 3D draw, none masks its tiles.
	for tile in tiles {
		id := overscaled_tile_id_make(9, 0, tile.canonical)
		group_push_at(&group, &mesh, id, &proj, draw_of(0, Depth_Off{}, clip = true))
	}
	group_push(&group, &mesh, draw_of(1, Depth_Volume{.Read_Only}))
	group_finish(&group, gpu, context_, nil, tiles[:])
	group_upload(&group, gpu, context_, nil)
	draws = scene_render(t, &scene, &group, state_of(.Translucent, 0))
	testing.expect_value(t, len(draws), 301)
	testing.expect(t, draws[0].reference == 0 && draws[299].reference == 0)
	testing.expect_value(t, context_.device.stats.stencil_clears, 2)

	// As many tiles as values need no runs.
	for tile in tiles[:255] {
		id := overscaled_tile_id_make(9, 0, tile.canonical)
		group_push_at(&group, &mesh, id, &proj, draw_of(0, Depth_Off{}, clip = true))
	}
	group_finish(&group, gpu, context_, nil, tiles[:255])
	testing.expect_value(t, len(group.stencil_runs), 0)
	testing.expect_value(t, group_stencil_budget(&group), 510)
}

// A group that composites draws its translucent draws into a texture, which then
// draws onto the frame, and its opaque ones onto the frame.
@(test)
port__draw__draws__a_group_composites_in_the_translucent_pass :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	gpu, context_ := scene_init(t, &scene)
	defer scene_destroy(t, &scene)
	mesh := drawn_mesh(context_, &plain_program)
	defer objects_mesh_destroy(&mesh)
	group := group_default()
	defer group_destroy(&group)
	composite := Composite {
		opacity = 0.5,
		blend   = .Normal,
	}
	group_composite(&group, composite)
	_, _, before := group_composited(&group)
	testing.expect(t, !before, "a group without draws doesn't composite")
	group_push(&group, &mesh, draw_of(0, Depth_Layer{.L0, .Read_Write}, opaque = true))
	group_push(&group, &mesh, draw_of(1, Depth_Layer{.L1, .Read_Only}))
	group_finish(&group, gpu, context_, nil, nil)
	group_upload(&group, gpu, context_, nil)
	id, how, composited := group_composited(&group)
	testing.expect(t, composited && id == group.id && how == composite)
	layer_composite_update(
		&scene.layer_composite,
		gpu,
		context_,
		{size = TEST_SIZE, sample_count = 1, allow_frame_depth = true},
		{{id, how}},
	)

	draws := scene_render(t, &scene, &group, state_of(.Opaque, 1))
	testing.expect(t, len(draws) == 1 && draws[0].pass == 1 && draws[0].global_index == 0)
	state := state_of(.Translucent, 1)
	state.remaining_composites = 1
	draws = scene_render(t, &scene, &group, state)
	// In passes 2 the frame's, 3 the texture's and 4 the frame's.
	if testing.expect_value(t, len(draws), 2) {
		testing.expect(t, draws[0].pass == 3 && draws[0].global_index == 1)
		testing.expect_value(t, draws[1].pass, 4)
	}

	// A frame that doesn't composite the group draws it in the pass begun, and a
	// cleared group doesn't composite.
	layer_composite_update(
		&scene.layer_composite,
		gpu,
		context_,
		{size = TEST_SIZE, sample_count = 1, allow_frame_depth = true},
		{},
	)
	draws = scene_render(t, &scene, &group, state_of(.Translucent, 1))
	testing.expect(t, len(draws) == 1 && draws[0].pass == 5 && draws[0].global_index == 1)
	group_clear(&group)
	testing.expect(t, group.composite == nil)
}

// The texture's pass keeps its depth only for a group that can clear the stencil
// within it.
@(test)
port__draw__draws__a_composite_of_runs_keeps_its_depth_for_the_next_pass :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	gpu, context_ := scene_init(t, &scene, .New_Pass)
	defer scene_destroy(t, &scene)
	mesh := drawn_mesh(context_, &plain_program)
	defer objects_mesh_destroy(&mesh)
	group := group_default()
	defer group_destroy(&group)
	proj: mln_gfx.Projection_UBO
	for count in ([2]u32{127, 256}) {
		tiles := make([dynamic]Unwrapped_Tile_ID, context.temp_allocator)
		for x in 0 ..< count {
			id := overscaled_tile_id_with_zxy(9, 0, 9, x, 0)
			append(&tiles, overscaled_tile_id_to_unwrapped(id))
			group_push_at(&group, &mesh, id, &proj, draw_of(0, Depth_Off{}, clip = true))
		}
		composite := Composite {
			opacity = 0.5,
			blend   = .Normal,
		}
		group_composite(&group, composite)
		group_finish(&group, gpu, context_, nil, tiles[:])
		group_upload(&group, gpu, context_, nil)
		layer_composite_update(
			&scene.layer_composite,
			gpu,
			context_,
			{size = TEST_SIZE, sample_count = 1, allow_frame_depth = true},
			{{group.id, composite}},
		)
		state := state_of(.Translucent, 0)
		state.remaining_composites = 1
		before := len(scene.recorder.fake.passes)
		scene_render(t, &scene, &group, state)
		passes := scene.recorder.fake.passes[before:]
		testing.expect_value(t, passes[1].label, "layer composite")
		attachment := passes[1].depth_stencil.?
		testing.expect_value(t, attachment.depth_store, mln_gfx.Store_Op.Store if count > 255 else .Discard)
	}
}

// A group that draws straight onto the frame needs its alpha where a mesh blends
// by it.
@(test)
port__draw__draws__draws_that_blend_by_the_frames_alpha_need_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		over, under := drawn_mesh(context_, &plain_program), drawn_mesh(context_, &plain_program)
		defer objects_mesh_destroy(&over)
		defer objects_mesh_destroy(&under)
		draw_context_mesh(context_, &under).color_mode = mln_gfx.COLOR_MODE_DESTINATION_OVER
		group := group_default()
		defer group_destroy(&group)
		group_push(&group, &over, DRAW_DEFAULT)
		group_finish(&group, gpu, context_, nil, nil)
		testing.expect(t, !group_needs_frame_alpha(&group, context_))
		group_push(&group, &over, DRAW_DEFAULT)
		group_push(&group, &under, DRAW_DEFAULT)
		group_finish(&group, gpu, context_, nil, nil)
		testing.expect(t, group_needs_frame_alpha(&group, context_))
		group_composite(&group, Composite{opacity = 0.5, blend = .Normal})
		testing.expect(t, !group_needs_frame_alpha(&group, context_))
	})
}

// The pipelines prepared ahead are those the draws draw with.
@(test)
port__draw__draws__draws_take_the_pipelines_prepared_for_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	jobs := make([dynamic]mln_gfx.Compile_Job)
	defer delete(jobs)
	for layer_depth_test in ([2]bool{true, false}) {
		scene: Scene
		gpu, context_ := scene_init(t, &scene)
		defer scene_destroy(t, &scene)
		mesh := drawn_mesh(context_, &plain_program)
		defer objects_mesh_destroy(&mesh)
		tile := overscaled_tile_id_with_zxy(0, 0, 0, 0, 0)
		proj: mln_gfx.Projection_UBO
		draws := [?]Draw {
			draw_of(0, Depth_Layer{.L0, .Read_Write}),
			draw_of(1, Depth_Layer{.L1, .Read_Only}, clip = true),
			draw_of(2, Depth_Off{}, clip = true),
			draw_of(3, Depth_Off{}),
			draw_of(4, Depth_Volume{.Read_Write}, clip = true),
			draw_of(5, Depth_Volume{.Read_Only}),
		}
		group := group_default()
		defer group_destroy(&group)
		testing.expect(
			t,
			group_prepare_pipelines(&group, gpu, context_, &scene.layer_composite, TARGETS, layer_depth_test, &jobs) ==
			TARGETS,
		)
		run_compile_jobs(&jobs)
		for draw in draws {
			group_push_at(&group, &mesh, tile, &proj, draw)
		}
		group_finish(&group, gpu, context_, nil, {overscaled_tile_id_to_unwrapped(tile)})
		group_upload(&group, gpu, context_, nil)
		targets := group_prepare_pipelines(
			&group,
			gpu,
			context_,
			&scene.layer_composite,
			TARGETS,
			layer_depth_test,
			&jobs,
		)
		run_compile_jobs(&jobs)
		testing.expect(t, targets == TARGETS)
		state := state_of(.Translucent, 1)
		if !layer_depth_test {
			state.depth_test_cutoff = 2
		}
		scene_render(t, &scene, &group, state)

		prepared, created := 0, 0
		calls := scene.recorder.fake.shader_calls[:]
		for &call in calls {
			#partial switch &key in call {
			case Shader_Call_Prepare_Pipeline:
				prepared += 1
			case Shader_Call_Create_Pipeline:
				created += 1
				known := false
				for &earlier in calls {
					if ahead, ok := &earlier.(Shader_Call_Prepare_Pipeline); ok {
						known |= mln_gfx.pipeline_key_equal(
							(^mln_gfx.Pipeline_Key)(ahead),
							(^mln_gfx.Pipeline_Key)(&key),
						)
					}
				}
				testing.expectf(t, known, "a draw made a pipeline that wasn't prepared: %v", key.state)
			case:
			}
		}
		// Of six kinds of draws, or where the layer doesn't test depth, four.
		expected := 6 if layer_depth_test else 4
		testing.expect_value(t, prepared, expected)
		testing.expect_value(t, created, expected)

		// One that composites draws into the composite's texture.
		composite := Composite {
			opacity = 0.5,
			blend   = .Normal,
		}
		group_composite(&group, composite)
		layer_composite_update(
			&scene.layer_composite,
			gpu,
			context_,
			{size = TEST_SIZE, sample_count = 1, allow_frame_depth = true},
			{{group.id, composite}},
		)
		onto := mln_gfx.Target_Formats {
			color         = .Bgra8_Unorm,
			depth_stencil = .Depth24_Plus_Stencil8,
			sample_count  = 1,
		}
		targets = group_prepare_pipelines(&group, gpu, context_, &scene.layer_composite, onto, layer_depth_test, &jobs)
		run_compile_jobs(&jobs)
		testing.expect(t, targets == TARGETS)
		after := 0
		for &call in scene.recorder.fake.shader_calls {
			#partial switch _ in call {
			case Shader_Call_Prepare_Pipeline:
				after += 1
			case:
			}
		}
		// The composite's own pipeline: the draws have theirs.
		testing.expect_value(t, after, prepared + 1)
	}
}

vertex_block := mln_gfx.Block {
	name = "TestVertexBlock",
	size = 32,
}
short_block := mln_gfx.Block {
	name = "TestShortBlock",
	size = 16,
}
fragment_block := mln_gfx.Block {
	name = "TestFragmentBlock",
	size = 16,
}
shared_block := mln_gfx.Block {
	name = "TestSharedBlock",
	size = 16,
}
own_block := mln_gfx.Block {
	name = "TestOwnBlock",
	size = 16,
}

two_blocks := mln_gfx.Program {
	name       = "TestTwoBlocks",
	buffers    = []mln_gfx.Program_Buffer {
		mln_gfx.program_buffer_storage(&fragment_block, "in_fragment", .Fragment),
		mln_gfx.program_buffer_uniform(&shared_block, "shared", 0, .Fragment),
		mln_gfx.program_buffer_storage(&vertex_block, "in_vertex", .Vertex),
	},
	projection = .Per_Draw,
	attributes = []mln_gfx.Attribute{POS},
	sources    = mln_gfx.SOURCES_NONE,
}

// Its block of each draw is shorter than the storage buffer's elements.
short_program := mln_gfx.Program {
	name         = "TestShort",
	buffers      = []mln_gfx.Program_Buffer {
		mln_gfx.program_buffer_union_storage(&short_block, [32]u8, "in_vertex", .Vertex),
	},
	paint_params = mln_gfx.Stages.Both,
	projection   = .None,
	attributes   = []mln_gfx.Attribute{POS},
	sources      = mln_gfx.SOURCES_NONE,
}

own_program := mln_gfx.Program {
	name       = "TestOwnBlockProgram",
	buffers    = []mln_gfx.Program_Buffer{mln_gfx.program_buffer_draw_uniform(&own_block, "own", .Fragment)},
	projection = .None,
	attributes = []mln_gfx.Attribute{POS},
	sources    = mln_gfx.SOURCES_NONE,
}

// The bytes `group` last wrote to the buffer `id`; nil without one.
written_bytes :: proc(gpu: ^mln_gfx.Gpu, group: ^Group, id: mln_gfx.Block_Binding) -> []u8 {
	buffer := uniform_buffer_array_get(&group.buffers.buffers, id)
	if buffer == nil {
		return nil
	}
	return fake_gpu_buffer_bytes(container_of(gpu, Fake_Gpu, "gpu"), buffer.id)
}

// Checks that the first bytes written to `id` are `expected`, words of which
// each is repeated over 16 bytes.
expect_written :: proc(
	t: ^testing.T,
	gpu: ^mln_gfx.Gpu,
	group: ^Group,
	id: mln_gfx.Block_Binding,
	expected: []u8,
	loc := #caller_location,
) {
	bytes_ := written_bytes(gpu, group, id)
	if !testing.expectf(t, len(bytes_) >= 16 * len(expected), "%d bytes", len(bytes_), loc = loc) {
		return
	}
	for value, i in expected {
		for byte_ in bytes_[16 * i:][:16] {
			testing.expectf(t, byte_ == value, "part %d: expected %d, got %d", i, value, byte_, loc = loc)
		}
	}
}

Bytes :: [32]u8

filled :: proc(value: u8) -> (block: [16]u8) {
	slice.fill(block[:], value)
	return block
}

// A group writes each draw's blocks at its place in the drawing order, zeros for
// a draw without one, and the last value given of a shared block.
@(test)
port__draw__draws__blocks_are_written_in_drawing_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	{
		// The shared blocks' buffers are written first, and each once.
		scene: Scene
		gpu, context_ := scene_init(t, &scene)
		defer scene_destroy(t, &scene)
		two, short := drawn_mesh(context_, &two_blocks), drawn_mesh(context_, &short_program)
		defer objects_mesh_destroy(&two)
		defer objects_mesh_destroy(&short)
		group := group_default()
		defer group_destroy(&group)
		block, long: Bytes
		shared := filled(1)
		group_block(&group, &shared_block, &shared)
		err := group_push_raw(&group, &short, draw_of(0, Depth_Off{}), {block[:16]})
		testing.expect(t, err == nil)
		err = group_push_raw(&group, &two, draw_of(1, Depth_Off{}), {block[:16], long[:]})
		testing.expect(t, err == nil)
		params: mln_gfx.Global_Paint_Params_UBO
		clear(&scene.recorder.writes)
		group_finish(&group, gpu, context_, &params, nil)
		order := [?]mln_gfx.Block_Binding {
			mln_gfx.FIRST_UNIFORM_ID,
			mln_gfx.VERTEX_DRAW_ID,
			mln_gfx.FRAGMENT_DRAW_ID,
			mln_gfx.PAINT_PARAMS_ID,
		}
		testing.expect_value(t, len(scene.recorder.writes), len(order))
		for id, i in order[:min(len(order), len(scene.recorder.writes))] {
			buffer := uniform_buffer_array_get(&group.buffers.buffers, id)
			testing.expectf(t, buffer != nil && buffer.id == scene.recorder.writes[i], "the write %d", i)
		}
	}
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			two, short := drawn_mesh(context_, &two_blocks), drawn_mesh(context_, &short_program)
			defer objects_mesh_destroy(&two)
			defer objects_mesh_destroy(&short)
			own, plain := drawn_mesh(context_, &own_program), drawn_mesh(context_, &plain_program)
			defer objects_mesh_destroy(&own)
			defer objects_mesh_destroy(&plain)
			tile := overscaled_tile_id_with_zxy(0, 0, 0, 0, 0)
			projections: [2]mln_gfx.Projection_UBO
			projections[0].depth_offset = 0.25
			projections[1].depth_offset = 0.5
			Pair :: struct {
				fragment: [16]u8,
				vertex:   [2][16]u8,
			}
			layouts := []^mln_gfx.Block{&fragment_block, &vertex_block}
			blocks := Pair{filled(1), {filled(2), filled(3)}}

			group := group_default()
			defer group_destroy(&group)
			for _ in 0 ..< 2 {
				group_push_at(&group, &two, tile, &projections[0], draw_of(5, Depth_Off{}), layouts, blocks)
				shared := filled(9)
				group_block(&group, &shared_block, &shared)
				again := Pair{filled(4), {filled(5), filled(6)}}
				group_push_at(&group, &two, tile, &projections[1], draw_of(5, Depth_Off{}), layouts, again)
				group_push(&group, &short, draw_of(1, Depth_Off{}), {&short_block}, filled(7))
				shared = filled(10)
				group_block(&group, &shared_block, &shared)
				// Nothing reads it.
				group_block(&group, &own_block, &shared)
				params: mln_gfx.Global_Paint_Params_UBO
				params.map_zoom = 3.0
				group_finish(&group, gpu, context_, &params, nil)
				group_upload(&group, gpu, context_, nil)

				expect_written(t, gpu, &group, mln_gfx.VERTEX_DRAW_ID, {7, 0, 2, 3, 5, 6})
				expect_written(t, gpu, &group, mln_gfx.FRAGMENT_DRAW_ID, {0, 1, 4})
				expect_written(t, gpu, &group, mln_gfx.FIRST_UNIFORM_ID, {10})
				paint_params := written_bytes(gpu, &group, mln_gfx.PAINT_PARAMS_ID)
				testing.expect(t, slice.has_prefix(paint_params, bytes_of(&params)))
				offsets := [3]f32{0.0, 0.25, 0.5}
				testing.expect_value(t, len(group.projections), 3)
				written := slice.reinterpret(
					[]mln_gfx.Projection_UBO,
					written_bytes(gpu, &group, mln_gfx.PROJECTION_ID),
				)
				for offset, i in offsets {
					testing.expect_value(t, group.projections[i].depth_offset, offset)
					testing.expect_value(t, written[i].depth_offset, offset)
				}
				testing.expect_value(t, len(group.pushes.programs), 2)
				testing.expect(t, len(group.pushes.bytes) == 0 && len(group.pushes.shared) == 0)
			}

			// A program that no draw of the frame draws with writes nothing, nor
			// do paint parameters or projections that none reads.
			one := group_default()
			defer group_destroy(&one)
			group_push(&one, &short, draw_of(0, Depth_Off{}), {&short_block}, filled(7))
			group_finish(&one, gpu, context_, nil, nil)
			testing.expect(t, written_bytes(gpu, &one, mln_gfx.PAINT_PARAMS_ID) == nil, "the frame's are global")
			testing.expect_value(t, len(one.projections), 0)
			params: mln_gfx.Global_Paint_Params_UBO
			group_push(&one, &own, draw_of(1, Depth_Off{}), {&own_block}, filled(8))
			group_push(&one, &plain, draw_of(0, Depth_Off{}))
			group_finish(&one, gpu, context_, &params, nil)
			testing.expect(t, written_bytes(gpu, &one, mln_gfx.PAINT_PARAMS_ID) == nil, "none reads them")
			expect_written(t, gpu, &one, mln_gfx.FRAGMENT_DRAW_ID, {8})
			testing.expect_value(t, len(one.projections), 2)
			group_finish(&one, gpu, context_, &params, nil)
			testing.expect(t, !group_draws(&one) && len(one.projections) == 0)
		},
	)
}

bytes_of :: proc(value: ^$T) -> []u8 {
	return slice.bytes_from_ptr(value, size_of(T))
}

// The messages of the errors of raw draws and blocks, which reach C hosts.
@(test)
port__draw__draws__raw_errors_say_what_is_wrong :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			two, own := drawn_mesh(context_, &two_blocks), drawn_mesh(context_, &test_own_proj_program)
			defer objects_mesh_destroy(&two)
			defer objects_mesh_destroy(&own)
			group := group_default()
			defer group_destroy(&group)
			expect_error :: proc(t: ^testing.T, err: mln_style.Error, message: string, loc := #caller_location) {
				if testing.expect(t, err != nil, message, loc = loc) {
					testing.expect_value(t, err.message, message, loc = loc)
				}
			}
			block: [16]u8
			long: [32]u8
			draw := DRAW_DEFAULT
			clipped := draw
			clipped.clip = true
			expect_error(t, group_push_raw(&group, &two, clipped, {}), "a non-volume draw that clips requires a tile")
			expect_error(
				t,
				group_push_raw(&group, &own, draw, {}),
				"program 'TestOwnProjProgram' uses Projection::Own and cannot be pushed through Group",
			)
			expect_error(
				t,
				group_push_raw(&group, &two, draw, {block[:], long[:], block[:]}),
				"program 'TestTwoBlocks' received too many per-draw blocks (unexpected block at index 2)",
			)
			expect_error(
				t,
				group_push_raw(&group, &two, draw, {block[:], block[:]}),
				"program 'TestTwoBlocks' per-draw block 'TestVertexBlock' expects 32 bytes, got 16",
			)
			expect_error(
				t,
				group_push_raw(&group, &two, draw, {block[:]}),
				"program 'TestTwoBlocks' missing per-draw block 'TestVertexBlock' (got 1 blocks)",
			)
			testing.expect(t, len(group.pending) == 0 && len(group.pushes.bytes) == 0, "an error adds no draw")
			expect_error(
				t,
				group_block_raw(&group, &shared_block, long[:]),
				"uniform block 'TestSharedBlock' expects 16 bytes, got 32",
			)
			testing.expect(t, group_block_raw(&group, &shared_block, block[:]) == nil)
			namesake := mln_gfx.Block {
				name = "TestSharedBlock",
				size = 32,
			}
			expect_error(
				t,
				group_block_raw(&group, &namesake, long[:]),
				"uniform block 'TestSharedBlock' size 32 conflicts with existing block 'TestSharedBlock' of size 16",
			)
			// A 3D draw clips without a tile.
			clipped.depth = Depth_Volume{.Read_Only}
			testing.expect(t, group_push_raw(&group, &two, clipped, {block[:], long[:]}) == nil)
			testing.expect_value(t, len(group.pending), 1)
		},
	)
}

// The shadow casters draw once into each cascade that they cast into, the near
// one's first, projected into its part of the shadow map.
@(test)
port__draw__draws__shadow_casters_draw_into_their_cascades :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	gpu, context_ := scene_init(t, &scene)
	defer scene_destroy(t, &scene)
	mesh := drawn_mesh(context_, &plain_program)
	defer objects_mesh_destroy(&mesh)
	tile := overscaled_tile_id_with_zxy(0, 0, 0, 0, 0)
	volume := Depth_Volume{.Read_Write}

	group := group_default()
	defer group_destroy(&group)
	for two_cascades in ([3]bool{true, false, true}) {
		// Pushed out of their order, with the identity scaled by 2, 4, 6 and 8.
		cascades := [4]Shadow_Cascades{{.Far}, SHADOW_CASCADES_ALL, {.Near}, {.Near}}
		orders := [4]i64{0, 2, 1, 2}
		for cast_, i in cascades {
			proj: mln_gfx.Projection_UBO
			scale := f32(2 * (i + 1))
			proj.matrix_[0], proj.matrix_[5], proj.matrix_[12], proj.matrix_[15] = scale, scale, 0.5, 1.0
			group_push_at(&group, &mesh, tile, &proj, draw_of(orders[i], volume))
			group_cast_into(&group, cast_)
		}
		group_project_cascades(&group, two_cascades)
		group_finish(&group, gpu, context_, nil, nil)
		group_upload(&group, gpu, context_, nil)
		testing.expect(t, group.cascade_split == (Maybe(int)(3) if two_cascades else nil))

		drawn: [Shadow_Cascade]int
		for cascade in Shadow_Cascade {
			clear(&scene.recorder.draws)
			outer, err := paint_parameters_enter_pass(&scene.params, gpu, scene.target, state_of(.Translucent, 0))
			testing.expectf(t, err == nil, "%v", err)
			testing.expect(t, group_render_cascade(&group, gpu, &scene.params, cascade))
			err = paint_parameters_leave_pass(&scene.params, gpu, outer)
			testing.expectf(t, err == nil, "%v", err)
			drawn[cascade] = len(scene.recorder.draws)
			for draw, i in scene.recorder.draws {
				testing.expect_value(t, draw.global_index, u32(i + (drawn[.Near] if cascade == .Far else 0)))
			}
		}
		x, y: [dynamic; 8]f32
		for projection in group.projections {
			append(&x, projection.matrix_[0])
			append(&y, projection.matrix_[5])
		}
		if !two_cascades {
			testing.expect_value(t, drawn, [Shadow_Cascade]int{.Near = 4, .Far = 0})
			testing.expect(t, slice.equal(x[:], []f32{2, 6, 4, 8}))
			continue
		}
		testing.expect_value(t, drawn, [Shadow_Cascade]int{.Near = 3, .Far = 2})
		NEAR, FAR :: f32(2.0 / 3.0), f32(1.0 / 3.0) / 3.0
		testing.expect(t, slice.equal(x[:], []f32{NEAR * 6, NEAR * 4, NEAR * 8, FAR * 2, FAR * 4}))
		HALF :: f32(1.0 / 3.0) / 2.0
		testing.expect(t, slice.equal(y[:], []f32{6, 4, 8, HALF * 2, HALF * 4}))
		// The near part's center is left of the map's, and the far part's right.
		testing.expect_value(t, group.projections[0].matrix_[12], NEAR * 0.5 - f32(1.0 / 3.0))
		testing.expect_value(t, group.projections[3].matrix_[12], FAR * 0.5 + f32(2.0 / 3.0))
	}
}

// The groups of a layer's targets are the frame's in the order it asks for them,
// keep their buffers from frame to frame, and go when a frame doesn't ask.
@(test)
port__draw__draws__targets_shadows_and_lends_are_the_frames :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	gpu, context_ := scene_init(t, &scene)
	defer scene_destroy(t, &scene)
	mesh := drawn_mesh(context_, &plain_program)
	defer objects_mesh_destroy(&mesh)
	res := Resources {
		gpu      = gpu,
		context_ = context_,
	}
	targets: [3]Target
	for &target in targets {
		target = resources_target(&res, {8, 8}, .Unsigned_Byte, {0.0, 0.0, 0.0, 0.0})
	}
	defer for &target in targets {
		target_destroy(&target)
	}
	a, b, c := &targets[0], &targets[1], &targets[2]

	draws := draws_default()
	defer draws_destroy(&draws)
	testing.expect(t, len(draws_groups(&draws)) == 0 && !draws.started, "no frame started them")
	group_push(draws_shadow(&draws), &mesh, draw_of(0, Depth_Volume{.Read_Write}))
	draws_finish(&draws, gpu, context_, nil, nil)
	testing.expect(t, draws_shadow_group(&draws) == nil && draws.shadow != nil, "nor its shadow's")
	draws_begin(&draws)
	testing.expect_value(t, len(draws_groups(&draws)), 1)
	ids: [3]Simple_Identity
	for &target, i in targets {
		ids[i] = draws_target(&draws, &target).id
	}
	testing.expect(t, draws_target(&draws, b).id == ids[1] && draws.frame_targets == 3, "asked for twice")
	testing.expect(t, draws_has_targets(&draws) && !draws_lends_any(&draws))
	draws_lend(&draws, .Pass)
	testing.expect(t, draws.lends[.Pass] && !draws.lends[.Before_Passes] && draws_lends_any(&draws))
	group_push(draws_target(&draws, a), &mesh, draw_of(0, Depth_Off{}))
	group_push(draws_shadow(&draws), &mesh, draw_of(0, Depth_Volume{.Read_Write}))
	group_push(&draws.main, &mesh, draw_of(0, Depth_Off{}))
	testing.expect(t, draws_shadow_group(&draws) == nil)
	draws_finish(&draws, gpu, context_, nil, nil)
	testing.expect(t, draws_shadow_group(&draws) == draws.shadow)
	testing.expect(t, target_holds(a, &res) && target_holds(c, &res))
	draws_upload(&draws, gpu, context_, nil)
	testing.expect(t, !draws.main.meshes_dirty && !draws.shadow.meshes_dirty && !draws.targets[0].group.meshes_dirty)

	// Each target's passes: the opaque and the translucent draw in one pass.
	draws_render_targets(&draws, gpu, &scene.params)
	testing.expect_value(t, len(scene.recorder.fake.passes), 3)
	testing.expect(t, len(scene.recorder.draws) == 1 && scene.recorder.draws[0].pass == 1)
	outer, err := paint_parameters_enter_pass(&scene.params, gpu, scene.target, state_of(.Translucent, 0))
	testing.expectf(t, err == nil, "%v", err)
	draws_render_shadows(&draws, gpu, &scene.params, .Near)
	draws_render_shadows(&draws, gpu, &scene.params, .Far)
	err = paint_parameters_leave_pass(&scene.params, gpu, outer)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect(t, len(scene.recorder.draws) == 2 && scene.recorder.draws[1].depth.write, "the shadow's 3D draw")

	// The next frame asks for the third and then the first, which keep their
	// groups; the second goes. Its shadow group has no draws, and goes too.
	draws_begin(&draws)
	testing.expect(t, !draws_lends_any(&draws) && !draws_has_targets(&draws))
	testing.expect(t, draws.shadow != nil && !group_draws(draws.shadow) && !group_draws(&draws.main))
	testing.expect(t, draws_target(&draws, c).id == ids[2] && draws_target(&draws, a).id == ids[0])
	testing.expect_value(t, len(draws.targets), 3)
	draws_finish(&draws, gpu, context_, nil, nil)
	testing.expect_value(t, len(draws.targets), 2)
	testing.expect(t, draws.targets[0].group.id == ids[2] && draws.targets[1].group.id == ids[0])
	testing.expect(t, draws.shadow == nil)

	// The main group draws, then what runs in its pass, before the depth steps.
	outer, err = paint_parameters_enter_pass(&scene.params, gpu, scene.target, state_of(.Translucent, 1))
	testing.expectf(t, err == nil, "%v", err)
	layer := &scene.params.pass_state.current_layer
	runs := 0
	for order in ([2]Draw_Order{.Top_Down, .Bottom_Up}) {
		if draws_render_main(&draws, gpu, &scene.params) {
			runs += 1
			testing.expect_value(t, layer^, u32(runs))
			draw_order_step(order, &scene.params)
		}
		testing.expect_value(t, layer^, 2 if order == .Top_Down else 1)
	}
	draws_render(&draws, gpu, &scene.params, .Bottom_Up)
	draws_skip(&draws, &scene.params, .Bottom_Up)
	testing.expect_value(t, layer^, 0)
	draws_skip(&draws, &scene.params, .Top_Down)
	testing.expect_value(t, layer^, 1)
	err = paint_parameters_leave_pass(&scene.params, gpu, outer)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect_value(t, runs, 2)

	draws_shadow(&draws)
	draws_clear(&draws)
	testing.expect(t, len(draws.targets) == 0 && draws.shadow == nil && !draws.started)
}

// The passes' groups: how many, the tiles they clip to, each once and in order,
// and which composite.
@(test)
port__draw__draws__draw_groups_gather_what_the_passes_need :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			mesh := drawn_mesh(context_, &plain_program)
			defer objects_mesh_destroy(&mesh)
			tile_at :: proc(x: i64) -> Unwrapped_Tile_ID {
				return unwrapped_tile_id_make(3, x, 0)
			}
			lists := [4][]Unwrapped_Tile_ID {
				{tile_at(4), tile_at(5)},
				{tile_at(4), tile_at(5)},
				nil,
				{tile_at(1), tile_at(4)},
			}
			groups: [4]Group
			for &group, i in groups {
				group = group_default()
				draw := draw_of(0, Depth_Off{}, clip = lists[i] != nil)
				proj: mln_gfx.Projection_UBO
				tile := overscaled_tile_id_with_zxy(3, 0, 3, 4, 0)
				group_push_at(&group, &mesh, tile, &proj, draw)
				if i > 1 {
					group_composite(&group, Composite{opacity = f32(i), blend = .Normal})
				}
				group_finish(&group, gpu, context_, nil, lists[i])
			}
			defer for &group in groups {
				group_destroy(&group)
			}
			found := draw_groups_make()
			defer draw_groups_destroy(&found)
			draw_groups_add(&found, groups[:1])
			draw_groups_add(&found, groups[1:])
			draw_groups_finish(&found)
			testing.expect_value(t, found.count, 4)
			expected := []Unwrapped_Tile_ID{tile_at(1), tile_at(4), tile_at(5)}
			testing.expectf(t, slice.equal(found.clip_tiles[:], expected), "%v", found.clip_tiles)
			if testing.expect_value(t, len(found.composited), 2) {
				testing.expect(
					t,
					found.composited[0].id == groups[2].id && found.composited[0].composite.opacity == 2.0,
				)
				testing.expect(
					t,
					found.composited[1].id == groups[3].id && found.composited[1].composite.opacity == 3.0,
				)
			}
			// 1 - (groups + 2) * 3 sub-layers of 2^-16 each.
			testing.expect_value(t, depth_range_size(4), 1.0 - f32(18.0) / f32(65536.0))
		},
	)
}

other_own_program := mln_gfx.Program {
	name       = "TestOtherOwnBlockProgram",
	buffers    = []mln_gfx.Program_Buffer{mln_gfx.program_buffer_draw_uniform(&fragment_block, "own", .Fragment)},
	projection = .None,
	attributes = []mln_gfx.Attribute{POS},
	sources    = mln_gfx.SOURCES_NONE,
}

// A uniform block of a draw's own is the one of its layout, though a draw before
// it has another at the same id; a group whose draws don't clip has no masks;
// and a new depth writes the projections again only where it moves one.
@(test)
port__draw__draws__a_group_writes_what_its_draws_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	gpu, context_ := scene_init(t, &scene)
	defer scene_destroy(t, &scene)
	own, other := drawn_mesh(context_, &own_program), drawn_mesh(context_, &other_own_program)
	defer objects_mesh_destroy(&own)
	defer objects_mesh_destroy(&other)
	group := group_default()
	defer group_destroy(&group)
	group_push(&group, &own, draw_of(1, Depth_Off{}), {&own_block}, filled(8))
	group_push(&group, &other, draw_of(0, Depth_Off{}), {&fragment_block}, filled(9))
	group_finish(&group, gpu, context_, nil, {unwrapped_tile_id_make(0, 0, 0)})
	expect_written(t, gpu, &group, mln_gfx.FRAGMENT_DRAW_ID, {8})
	testing.expect(t, group_stencil_tiles(&group) == nil)

	flat, layered := drawn_mesh(context_, &test_clip_depth_program), drawn_mesh(context_, &test_clip_depth_program)
	defer objects_mesh_destroy(&flat)
	defer objects_mesh_destroy(&layered)
	tile := overscaled_tile_id_with_zxy(0, 0, 0, 0, 0)
	projection: mln_gfx.Projection_UBO
	// One that writes depth is flattened at any depth; one that reads it moves.
	for mask in mln_gfx.Depth_Mask_Type {
		mesh := &flat if mask == .Read_Write else &layered
		group_push_at(&group, mesh, tile, &projection, draw_of(0, Depth_Layer{.L0, mask}))
		group_finish(&group, gpu, context_, nil, nil)
		size := layer_depth_layout_for_groups(4, false).range_size
		group_upload(&group, gpu, context_, Clip_Layer_Depth{size, 1})
		clear(&scene.recorder.writes)
		group_upload(&group, gpu, context_, Clip_Layer_Depth{size, 2})
		testing.expect_value(t, len(scene.recorder.writes), 0 if mask == .Read_Write else 1)
		group_upload(&group, gpu, context_, Clip_Layer_Depth{size, 2})
		testing.expect_value(t, len(scene.recorder.writes), 0 if mask == .Read_Write else 1)
	}
}

// A draw that fails fails the group's, and the draws after it still draw.
@(test)
port__draw__draws__a_group_says_whether_a_draw_failed :: proc(t: ^testing.T) {
	testkit.begin(t)
	scene: Scene
	gpu, context_ := scene_init(t, &scene)
	defer scene_destroy(t, &scene)
	fine, bare := drawn_mesh(context_, &plain_program), drawn_mesh(context_, &plain_program)
	defer objects_mesh_destroy(&fine)
	defer objects_mesh_destroy(&bare)
	draw_objects_replace_indexes(
		draw_context_mesh(context_, &bare),
		indexes_make(make([dynamic]u16)),
		slice.clone_to_dynamic([]Draw_Range{draw_range_indexes(3)}),
	)
	group := group_default()
	defer group_destroy(&group)
	group_push(&group, &bare, draw_of(0, Depth_Off{}))
	group_push(&group, &fine, draw_of(1, Depth_Off{}))
	group_finish(&group, gpu, context_, nil, nil)
	group_upload(&group, gpu, context_, nil)
	drawn, err := render_in_pass(&scene.params, gpu, scene.target, state_of(.Translucent, 0), &group)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect(t, !drawn)
	testing.expect_value(t, len(scene.recorder.draws), 1)
	failure, failed := resources_device_take_failure(&context_.device).?
	testing.expect(t, failed && strings.has_prefix(failure, "Drawing TestPlainProgram failed: "), failure)
}
