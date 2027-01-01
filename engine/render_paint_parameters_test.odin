#+test
#+private file
package mln_engine

import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import glam "mln:third_party/glam"

TEST_SIZE :: mln_gfx.Size{64, 64}
DEPTH_STENCIL :: mln_gfx.Texture_Format.Depth24_Plus_Stencil8
TARGETS :: mln_gfx.Target_Formats {
	color         = .Rgba8_Unorm,
	depth_stencil = DEPTH_STENCIL,
	sample_count  = 1,
}

// Free the frame with `render_frame_destroy`.
test_frame :: proc(t: ^testing.T, loc := #caller_location) -> Render_Frame {
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	err := transform_resize(&transform, {TEST_SIZE.width, TEST_SIZE.height})
	testing.expectf(t, err == nil, "%v", err, loc = loc)
	return render_frame_make(&transform.state.view, false, nil)
}

test_open_pass :: proc(t: ^testing.T, gpu: ^Fake_Gpu, loc := #caller_location) -> Open_Pass {
	desc :: proc(format: mln_gfx.Texture_Format) -> mln_gfx.Texture_Desc {
		return {
			label = "test",
			size = TEST_SIZE,
			format = format,
			usage = {render_target = true},
			mipmapped = false,
			sample_count = 1,
		}
	}
	color_desc := desc(.Rgba8_Unorm)
	color, color_err := mln_gfx.gpu_create_texture(&gpu.gpu, &color_desc)
	testing.expectf(t, color_err == nil, "%v", color_err, loc = loc)
	depth_stencil_desc := desc(DEPTH_STENCIL)
	depth_stencil, depth_stencil_err := mln_gfx.gpu_create_texture(&gpu.gpu, &depth_stencil_desc)
	testing.expectf(t, depth_stencil_err == nil, "%v", depth_stencil_err, loc = loc)
	return Open_Pass {
		label = "main",
		color = mln_gfx.Color_Attachment{texture = color, load = {0.0, 0.0, 0.0, 1.0}},
		depth_stencil = mln_gfx.depth_stencil_attachment_cleared(depth_stencil, .Discard),
		size = TEST_SIZE,
		targets = TARGETS,
	}
}

test_target :: proc() -> Paint_Target {
	return {
		pixel_ratio = 1.0,
		renderable_size = TEST_SIZE,
		scissor_rect = mln_gfx.scissor_whole(TEST_SIZE),
		composites_with_frame_depth = false,
	}
}

// A projection of each tile, in temp memory, whose depth offset is `offset` and
// `step` for each column.
projections_of :: proc(tiles: []Unwrapped_Tile_ID, offset: f32, step: f32 = 0.0) -> []mln_gfx.Projection_UBO {
	projections := make([]mln_gfx.Projection_UBO, len(tiles), context.temp_allocator)
	for tile, i in tiles {
		projections[i].depth_offset = offset + step * f32(tile.canonical.x)
	}
	return projections
}

// The depth and stencil attachments of the passes that `body` drew in, which
// the caller frees with `delete`. `configure`, nil for none, changes the state
// before the pass begins.
run_pass :: proc {
	run_pass_plain,
	run_pass_data,
}

run_pass_plain :: proc(
	t: ^testing.T,
	stencil_clear: mln_gfx.Stencil_Clear_Method,
	composite: Maybe(Draw_Groups_Composited),
	configure: proc(state: ^Pass_State),
	body: proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters),
	loc := #caller_location,
) -> []mln_gfx.Depth_Stencil_Attachment {
	return run_pass_data(
		t,
		stencil_clear,
		composite,
		configure,
		proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters, body: proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters)) {
			body(gpu, params)
		},
		body,
		loc,
	)
}

run_pass_data :: proc(
	t: ^testing.T,
	stencil_clear: mln_gfx.Stencil_Clear_Method,
	composite: Maybe(Draw_Groups_Composited),
	configure: proc(state: ^Pass_State),
	body: proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters, data: $D),
	data: D,
	loc := #caller_location,
) -> []mln_gfx.Depth_Stencil_Attachment {
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	caps := mln_gfx.gpu_caps(&gpu.gpu)^
	caps.stencil_clear = stencil_clear
	fake_gpu_set_caps(&gpu, caps)
	context_ := draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
	defer draw_context_destroy(&context_)
	clip_masks, layer_composite := clip_masks_default(), layer_composite_default()
	if entry, ok := composite.?; ok {
		layer_composite_update(
			&layer_composite,
			&gpu.gpu,
			&context_,
			{size = TEST_SIZE, sample_count = 1, allow_frame_depth = true},
			{entry},
		)
	}
	frame := test_frame(t, loc)
	defer render_frame_destroy(&frame)
	pass := test_open_pass(t, &gpu, loc)
	state := pass_state_make(.Translucent, LAYER_DEPTH_LAYOUT_DEFAULT, mln_gfx.scissor_whole(TEST_SIZE))
	if configure != nil {
		configure(&state)
	}
	params := paint_parameters_make(&context_, &clip_masks, &layer_composite, &frame, test_target())
	defer paint_parameters_destroy(&params)
	outer, err := paint_parameters_enter_pass(&params, &gpu.gpu, pass, state)
	testing.expectf(t, err == nil, "%v", err, loc = loc)
	body(&gpu.gpu, &params, data)
	err = paint_parameters_leave_pass(&params, &gpu.gpu, outer)
	testing.expectf(t, err == nil, "%v", err, loc = loc)
	failure, failed := resources_device_take_failure(&context_.device).?
	testing.expectf(t, !failed, "%s", failure, loc = loc)
	ds := make([dynamic]mln_gfx.Depth_Stencil_Attachment)
	for pass in gpu.passes {
		attachment, ok := pass.depth_stencil.?
		testing.expect(t, ok, loc = loc)
		append(&ds, attachment)
	}
	clip_masks_destroy(&clip_masks)
	layer_composite_destroy(&layer_composite)
	draw_context_tear_down(&context_, &gpu.gpu)
	return ds[:]
}

// Expects the pass to store its depth and its stencil as `depth` and `stencil`
// say.
expect_stores :: proc(
	t: ^testing.T,
	pass: mln_gfx.Depth_Stencil_Attachment,
	depth, stencil: mln_gfx.Store_Op,
	loc := #caller_location,
) {
	testing.expect_value(t, pass.depth_store, depth, loc = loc)
	testing.expect_value(t, pass.stencil_store, stencil, loc = loc)
}

// Expects the pass to load its depth and its stencil as `depth` and `stencil`
// say.
expect_loads :: proc(
	t: ^testing.T,
	pass: mln_gfx.Depth_Stencil_Attachment,
	depth: mln_gfx.Load_Op(f32),
	stencil: mln_gfx.Load_Op(u32),
	loc := #caller_location,
) {
	testing.expect_value(t, pass.depth, depth, loc = loc)
	testing.expect_value(t, pass.stencil, stencil, loc = loc)
}

restarts_for_stencil :: proc(state: ^Pass_State) {
	state.restarts_for_stencil = true
}

// What the bodies of the composite tests capture.
Composite_Env :: struct {
	t:     ^testing.T,
	group: Simple_Identity,
}

// Begins a composite of the group, and ends it.
begin_and_end_composited :: proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters, env: ^Composite_Env) {
	c, ok := paint_parameters_begin_composited(params, gpu, env.group, false).?
	if !testing.expect(env.t, ok, "composited") {
		return
	}
	paint_parameters_end_composited(params, gpu, c)
}

@(test)
render__paint_parameters__tests__new_pass_without_stencil_overflow_discards_depth_and_stencil :: proc(t: ^testing.T) {
	testkit.begin(t)
	passes := run_pass(t, .New_Pass, nil, nil, proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters) {})
	defer delete(passes, context.allocator)
	testing.expect_value(t, len(passes), 1)
	expect_stores(t, passes[0], .Discard, .Discard)
}

@(test)
render__paint_parameters__tests__new_pass_with_stencil_overflow_stores_depth_and_restarts_cleanly :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	passes := run_pass(t, .New_Pass, nil, restarts_for_stencil, proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters) {
		paint_parameters_clear_stencil(params, gpu)
	})
	defer delete(passes, context.allocator)
	testing.expect_value(t, len(passes), 2)
	expect_stores(t, passes[0], .Store, .Discard)
	expect_loads(t, passes[1], mln_gfx.Load_Op_Load{}, u32(0))
}

@(test)
render__paint_parameters__tests__own_stencil_composite_discards_stencil_and_final_pass_discards_depth :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	group := simple_identity_make()
	composite := Composite {
		opacity     = 0.5,
		blend       = .Normal,
		frame_depth = false,
	}
	env := Composite_Env{t, group}
	passes := run_pass(
		t,
		.Draw,
		Draw_Groups_Composited{group, composite},
		proc(state: ^Pass_State) {state.remaining_composites = 1},
		begin_and_end_composited,
		&env,
	)
	defer delete(passes, context.allocator)
	testing.expect_value(t, len(passes), 3)
	expect_stores(t, passes[0], .Store, .Discard)
	expect_stores(t, passes[1], .Discard, .Discard)
	expect_loads(t, passes[2], mln_gfx.Load_Op_Load{}, u32(0))
	expect_stores(t, passes[2], .Discard, .Discard)
}

@(test)
render__paint_parameters__tests__frame_depth_composite_stores_stencil_until_final_pass :: proc(t: ^testing.T) {
	testkit.begin(t)
	group := simple_identity_make()
	composite := Composite {
		opacity     = 0.5,
		blend       = .Normal,
		frame_depth = true,
	}
	env := Composite_Env{t, group}
	passes := run_pass(t, .Draw, Draw_Groups_Composited{group, composite}, proc(state: ^Pass_State) {
			state.remaining_composites = 1
			state.remaining_frame_depth_composites = 1
		}, begin_and_end_composited, &env)
	defer delete(passes, context.allocator)
	testing.expect_value(t, len(passes), 3)
	expect_stores(t, passes[0], .Store, .Store)
	expect_loads(t, passes[1], mln_gfx.Load_Op_Load{}, mln_gfx.Load_Op_Load{})
	expect_stores(t, passes[1], .Store, .Store)
	expect_loads(t, passes[2], mln_gfx.Load_Op_Load{}, mln_gfx.Load_Op_Load{})
	expect_stores(t, passes[2], .Discard, .Discard)
}

@(test)
render__paint_parameters__tests__with_pass_restores_enclosing_pass_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	context_ := draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
	defer draw_context_destroy(&context_)
	clip_masks, layer_composite := clip_masks_default(), layer_composite_default()
	frame := test_frame(t)
	defer render_frame_destroy(&frame)
	pass := test_open_pass(t, &gpu)
	params := paint_parameters_make(&context_, &clip_masks, &layer_composite, &frame, test_target())
	defer paint_parameters_destroy(&params)
	params.pass_state.current_layer = 7
	params.pass_state.depth_test_cutoff = 3
	inner_scissor := mln_gfx.Scissor {
		x      = 4,
		y      = 4,
		width  = 16,
		height = 16,
	}
	state := pass_state_make(.Opaque, LAYER_DEPTH_LAYOUT_DEFAULT, inner_scissor)
	outer, err := paint_parameters_enter_pass(&params, &gpu.gpu, pass, state)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect_value(t, params.pass_state.current_layer, 0)
	testing.expect_value(t, params.pass_state.depth_test_cutoff, 0)
	testing.expect_value(t, params.pass_state.scissor_rect, inner_scissor)
	params.pass_state.current_layer = 42
	err = paint_parameters_leave_pass(&params, &gpu.gpu, outer)
	testing.expectf(t, err == nil, "%v", err)
	testing.expect_value(t, params.pass_state.current_layer, 7)
	testing.expect_value(t, params.pass_state.depth_test_cutoff, 3)
	testing.expect_value(t, params.pass_state.scissor_rect, mln_gfx.scissor_whole(TEST_SIZE))
	clip_masks_destroy(&clip_masks)
	layer_composite_destroy(&layer_composite)
	draw_context_tear_down(&context_, &gpu.gpu)
}

@(test)
render__paint_parameters__tests__tile_clipping_masks_fit_all_255_values_before_clearing :: proc(t: ^testing.T) {
	testkit.begin(t)
	tiles: [256]Unwrapped_Tile_ID
	for &tile, x in tiles {
		tile = unwrapped_tile_id_make(8, i64(x), 0)
	}
	Env :: struct {
		t:     ^testing.T,
		tiles: []Unwrapped_Tile_ID,
	}
	env := Env{t, tiles[:]}
	passes := run_pass(
		t,
		.New_Pass,
		nil,
		restarts_for_stencil,
		proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters, env: ^Env) {
			t, tiles := env.t, env.tiles
			paint_parameters_render_tile_clipping_masks(params, gpu, tiles[:255])
			testing.expect_value(t, params.context_.device.stats.stencil_clears, 0)
			testing.expect_value(t, paint_parameters_stencil_mode_for_clipping(params, tiles[0]).ref, 1)
			testing.expect_value(t, paint_parameters_stencil_mode_for_clipping(params, tiles[254]).ref, 255)

			// The 256th tile exhausts the stencil and triggers a clear, restarting at 1.
			paint_parameters_render_tile_clipping_masks(params, gpu, tiles[255:])
			testing.expect_value(t, params.context_.device.stats.stencil_clears, 1)
			testing.expect_value(t, paint_parameters_stencil_mode_for_clipping(params, tiles[255]).ref, 1)
		},
		&env,
	)
	defer delete(passes, context.allocator)
	testing.expect_value(t, len(passes), 2)
}

@(test)
render__paint_parameters__tests__volume_stencil_uses_all_255_values_before_clearing :: proc(t: ^testing.T) {
	testkit.begin(t)
	passes := run_pass(
		t,
		.New_Pass,
		nil,
		restarts_for_stencil,
		proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters, t: ^testing.T) {
			for expected in 1 ..= int(max(u8)) {
				testing.expect_value(t, paint_parameters_stencil_mode_for_3d(params, gpu).ref, u8(expected))
			}
			testing.expect_value(t, params.context_.device.stats.stencil_clears, 0)

			testing.expect_value(t, paint_parameters_stencil_mode_for_3d(params, gpu).ref, 1)
			testing.expect_value(t, params.context_.device.stats.stencil_clears, 1)
		},
		t,
	)
	defer delete(passes, context.allocator)
	testing.expect_value(t, len(passes), 2)
}

// A group whose blend the shader computes draws into the layer's texture, over
// a copy of the frame that the frame's own texture was copied into, and the
// frame is presented from that texture.
@(test)
port__render__layer_composite__a_shader_blend_draws_over_a_copy_of_the_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	context_ := draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
	defer draw_context_destroy(&context_)
	clip_masks, layer_composite := clip_masks_default(), layer_composite_default()
	group := Draw_Groups_Composited{simple_identity_make(), {opacity = 0.5, blend = .Multiply, frame_depth = false}}
	formats := Frame_Copy_Formats {
		color         = .Rgba8_Unorm,
		depth_stencil = DEPTH_STENCIL,
	}
	layer_composite_update(
		&layer_composite,
		&gpu.gpu,
		&context_,
		{size = TEST_SIZE, formats = formats, sample_count = 1, allow_frame_depth = true},
		{group},
	)
	// Three colors, of the layer, the frame and its copy, and two depths and
	// stencils, of the layer and the frame.
	testing.expect_value(t, layer_composite_bytes(&layer_composite), 5 * 4 * 64 * 64)
	frame_texture, has_frame := layer_composite_frame_texture_for(&layer_composite, {group})
	testing.expect(t, has_frame)
	frame_depth, has_depth := layer_composite_frame_depth_stencil(&layer_composite).?
	testing.expect(t, has_depth)

	// Each compiles once, before its draw makes it.
	jobs := make([dynamic]mln_gfx.Compile_Job)
	defer delete(jobs)

	layer_composite_prepare_pipeline(&layer_composite, &gpu.gpu, &context_, group.id, TARGETS, false, &jobs)
	layer_composite_prepare_copy_pipeline(&layer_composite, &gpu.gpu, &context_, &jobs)
	run_compile_jobs(&jobs)

	frame := test_frame(t)
	defer render_frame_destroy(&frame)
	main := test_open_pass(t, &gpu)
	target_color := main.color.?.texture
	main.color = mln_gfx.Color_Attachment {
		texture = frame_texture,
		load    = {0.0, 0.0, 0.0, 1.0},
	}
	main.depth_stencil = mln_gfx.depth_stencil_attachment_cleared(frame_depth, .Discard)
	state := pass_state_make(.Translucent, LAYER_DEPTH_LAYOUT_DEFAULT, mln_gfx.scissor_whole(TEST_SIZE))
	state.remaining_composites = 1
	params := paint_parameters_make(&context_, &clip_masks, &layer_composite, &frame, test_target())
	present := Open_Pass {
		label = "present",
		color = mln_gfx.Color_Attachment{texture = target_color, load = mln_gfx.Load_Op_Load{}},
		depth_stencil = nil,
		size = TEST_SIZE,
		targets = {color = .Rgba8_Unorm, depth_stencil = nil, sample_count = 1},
	}
	outer, err := paint_parameters_enter_pass(&params, &gpu.gpu, main, state)
	testing.expectf(t, err == nil, "%v", err)
	begin_and_end_composited(&gpu.gpu, &params, &{t, group.id})
	present_err := paint_parameters_present_frame(&params, &gpu.gpu, present)
	testing.expectf(t, present_err == nil, "%v", present_err)
	err = paint_parameters_leave_pass(&params, &gpu.gpu, outer)
	testing.expectf(t, err == nil, "%v", err)
	failure, failed := resources_device_take_failure(&context_.device).?
	testing.expectf(t, !failed, "%s", failure)
	labels := [?]string{"main", "layer composite backdrop", "layer composite", "main", "present"}
	passes := gpu.passes[:]
	testing.expect_value(t, len(passes), len(labels))
	for label, i in labels[:min(len(labels), len(passes))] {
		testing.expect_value(t, passes[i].label, label)
	}
	// The backdrop's copy, the composite and the frame's copy.
	testing.expect_value(t, context_.device.stats.num_draw_calls, 3)

	// Without a group and an alpha to keep, it holds no textures.
	layer_composite_update(
		&layer_composite,
		&gpu.gpu,
		&context_,
		{size = TEST_SIZE, formats = formats, sample_count = 1, allow_frame_depth = true},
		{},
	)
	testing.expect_value(t, layer_composite_bytes(&layer_composite), 0)
	testing.expect(t, layer_composite_frame_texture(&layer_composite) == nil)

	paint_parameters_destroy(&params)
	clip_masks_destroy(&clip_masks)
	layer_composite_destroy(&layer_composite)
	draw_context_tear_down(&context_, &gpu.gpu)
	// The two textures of `test_open_pass`.
	testing.expect_value(t, fake_gpu_live(&gpu), 2)
}

// The composite's precomputed ids, slots and location are the program's.
@(test)
port__render__layer_composite__const_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	program := &programs_layer_composite
	props_id, props_ok := mln_gfx.program_block_binding(program, "props")
	testing.expect(t, props_ok)
	testing.expect_value(t, LAYER_COMPOSITE_PROPS_ID, props_id)
	image_slot, image_ok := mln_gfx.program_texture_slot(program, "image")
	testing.expect(t, image_ok)
	testing.expect_value(t, LAYER_COMPOSITE_IMAGE_SLOT, image_slot)
	backdrop_slot, backdrop_ok := mln_gfx.program_texture_slot(program, "backdrop")
	testing.expect(t, backdrop_ok)
	testing.expect_value(t, LAYER_COMPOSITE_BACKDROP_SLOT, backdrop_slot)
	location, location_ok := mln_gfx.program_location(program, "pos")
	testing.expect(t, location_ok)
	testing.expect_value(t, LAYER_COMPOSITE_POS_LOCATION, u32(location))
}

// A `Fake_Gpu` that also keeps what it draws, binds and clears, and fails to
// begin or end the passes it is told to. Make it with `recording_gpu_init`, as
// it points into itself; free it with `recording_gpu_destroy`.
Recording_Gpu :: struct {
	fake:           Fake_Gpu, // Owned.
	vtable:         mln_gfx.Gpu_VTable,
	base:           ^mln_gfx.Gpu_VTable, // Borrowed: static.
	draws:          [dynamic]mln_gfx.Draw, // Owned.
	bound:          [dynamic]Recording_Gpu_Bound, // Owned.
	cleared:        [dynamic]u32, // Owned.
	begun:          [dynamic]mln_gfx.Pass_Desc, // Owned, with static labels.
	// Whether writes to buffers fail, and stencil clears.
	failing_writes: bool,
	// The label of the passes that fail to begin, and how many begin before
	// they do; "" for none.
	failing_begin:  string, // Borrowed: static.
	begins:         int,
	// How many passes end before ending one fails; -1 for all.
	ends:           int,
}

Recording_Gpu_Bound :: struct {
	id:      mln_gfx.Bindings_Id,
	entries: []mln_gfx.Bind_Group_Entry, // Owned.
}

recording_gpu_of :: proc(gpu: ^mln_gfx.Gpu) -> ^Recording_Gpu {
	return container_of(container_of(gpu, Fake_Gpu, "gpu"), Recording_Gpu, "fake")
}

recording_gpu_init :: proc(self: ^Recording_Gpu) {
	self.fake = fake_gpu_default()
	self.base = self.fake.gpu.vtable
	self.vtable = self.base^
	self.ends = -1
	self.vtable.create_bindings = proc(
		gpu: ^mln_gfx.Gpu,
		desc: ^mln_gfx.Bindings_Desc,
	) -> (
		id: mln_gfx.Bindings_Id,
		err: mln_gfx.Gpu_Error,
	) {
		self := recording_gpu_of(gpu)
		id = self.base.create_bindings(gpu, desc) or_return
		append(&self.bound, Recording_Gpu_Bound{id, slice.clone(desc.entries)})
		return id, nil
	}
	self.vtable.draw = proc(gpu: ^mln_gfx.Gpu, draw: ^mln_gfx.Draw) -> mln_gfx.Gpu_Error {
		self := recording_gpu_of(gpu)
		self.base.draw(gpu, draw) or_return
		append(&self.draws, draw^)
		return nil
	}
	self.vtable.clear_stencil = proc(gpu: ^mln_gfx.Gpu, value: u32) -> mln_gfx.Gpu_Error {
		self := recording_gpu_of(gpu)
		if self.failing_writes {
			return mln_gfx.Gpu_Error_Out_Of_Memory("clear")
		}
		append(&self.cleared, value)
		return nil
	}
	self.vtable.write_buffer = proc(
		gpu: ^mln_gfx.Gpu,
		buffer: mln_gfx.Buffer_Id,
		offset: u64,
		data: []u8,
	) -> mln_gfx.Gpu_Error {
		self := recording_gpu_of(gpu)
		if self.failing_writes {
			return mln_gfx.Gpu_Error_Out_Of_Memory("write")
		}
		return self.base.write_buffer(gpu, buffer, offset, data)
	}
	self.vtable.begin_pass = proc(gpu: ^mln_gfx.Gpu, desc: ^mln_gfx.Pass_Desc) -> mln_gfx.Gpu_Error {
		self := recording_gpu_of(gpu)
		if self.failing_begin != "" && desc.label == self.failing_begin {
			if self.begins == 0 {
				return mln_gfx.Gpu_Error_Out_Of_Memory("begin")
			}
			self.begins -= 1
		}
		self.base.begin_pass(gpu, desc) or_return
		append(&self.begun, desc^)
		return nil
	}
	self.vtable.end_pass = proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		self := recording_gpu_of(gpu)
		self.base.end_pass(gpu) or_return
		if self.ends == 0 {
			self.ends = -1
			return mln_gfx.Gpu_Error_Out_Of_Memory("end")
		}
		self.ends = max(self.ends - 1, -1)
		return nil
	}
	self.fake.gpu.vtable = &self.vtable
}

recording_gpu_destroy :: proc(self: ^Recording_Gpu) {
	for bound in self.bound {
		delete(bound.entries)
	}
	delete(self.bound)
	delete(self.draws)
	delete(self.cleared)
	delete(self.begun)
	fake_gpu_destroy(&self.fake)
}

// The entries of the bindings `id`.
recording_gpu_entries :: proc(self: ^Recording_Gpu, id: mln_gfx.Bindings_Id) -> []mln_gfx.Bind_Group_Entry {
	for bound in self.bound {
		if bound.id == id {
			return bound.entries
		}
	}
	return nil
}

// The keys of the pipelines made, in order: `create`, of the draws', or those
// that only started compiling. Borrowed, in temp memory.
recording_gpu_pipelines :: proc(self: ^Recording_Gpu, create: bool) -> []mln_gfx.Pipeline_Key {
	keys := make([dynamic]mln_gfx.Pipeline_Key, context.temp_allocator)
	for call in self.fake.shader_calls {
		#partial switch key in call {
		case Shader_Call_Prepare_Pipeline:
			if !create do append(&keys, mln_gfx.Pipeline_Key(key))
		case Shader_Call_Create_Pipeline:
			if create do append(&keys, mln_gfx.Pipeline_Key(key))
		}
	}
	return keys[:]
}

View_Of :: enum {
	// Mercator, seen from above.
	Flat,
	// Mercator, pitched until the horizon shows.
	Horizon,
	Globe,
}

// What `paint_parameters_make` takes and the parameters it makes, over a
// `Recording_Gpu`.
Fixture :: struct {
	gpu:             Recording_Gpu,
	context_:        Draw_Context,
	clip_masks:      Clip_Masks,
	layer_composite: Layer_Composite,
	frame:           Render_Frame,
	params:          Paint_Parameters,
	main:            Open_Pass,
}

VIEW_SIZE :: mln_gfx.Size{101, 67}

fixture_init :: proc(
	t: ^testing.T,
	f: ^Fixture,
	view: View_Of = .Flat,
	stencil_clear: mln_gfx.Stencil_Clear_Method = .Draw,
	loc := #caller_location,
) {
	recording_gpu_init(&f.gpu)
	caps := mln_gfx.gpu_caps(&f.gpu.fake.gpu)^
	caps.stencil_clear = stencil_clear
	fake_gpu_set_caps(&f.gpu.fake, caps)
	f.context_ = draw_context_make(caps)
	f.clip_masks, f.layer_composite = clip_masks_default(), layer_composite_default()

	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	err := transform_resize(&transform, {VIEW_SIZE.width, VIEW_SIZE.height})
	testing.expectf(t, err == nil, "%v", err, loc = loc)
	switch view {
	case .Flat:
		transform_jump_to(&transform, &Camera_Options{zoom = 3.0})
	case .Horizon:
		limit_err := limit(&transform, proc(limits: ^Camera_Limits) {
			limits.max_pitch = 85.0
		})
		testing.expectf(t, limit_err == nil, "%v", limit_err, loc = loc)
		transform_jump_to(&transform, &Camera_Options{zoom = 12.0, pitch = 85.0})
	case .Globe:
		transform_set_projection(&transform, view_projection_vertical_perspective())
		transform_jump_to(&transform, &Camera_Options{zoom = 3.0})
	}
	f.frame = render_frame_make(&transform.state.view, true, nil)
	testing.expect_value(t, view_is_globe(&f.frame.transform.view), view == .Globe, loc = loc)
	testing.expect_value(t, view_shows_horizon(&f.frame.transform.view), view == .Horizon, loc = loc)

	f.main = test_open_pass(t, &f.gpu.fake, loc)
	f.params = paint_parameters_make(&f.context_, &f.clip_masks, &f.layer_composite, &f.frame, test_target())
}

// Checks that no operation of the GPU failed, or that the first that did failed
// with `failure`, and frees it all.
fixture_destroy :: proc(t: ^testing.T, f: ^Fixture, failure: Maybe(string) = nil, loc := #caller_location) {
	found := resources_device_take_failure(&f.context_.device)
	testing.expect_value(t, found, failure, loc = loc)
	paint_parameters_destroy(&f.params)
	render_frame_destroy(&f.frame)
	clip_masks_destroy(&f.clip_masks)
	layer_composite_destroy(&f.layer_composite)
	draw_context_tear_down(&f.context_, &f.gpu.fake.gpu)
	// The two textures of `test_open_pass`.
	testing.expect_value(t, fake_gpu_live(&f.gpu.fake), 2, loc = loc)
	draw_context_destroy(&f.context_)
	recording_gpu_destroy(&f.gpu)
}

// Runs `body` in the fixture's main pass, which `composites` groups suspend,
// `frame_depth_composites` of them to draw with its depth and stencil.
fixture_pass :: proc {
	fixture_pass_plain,
	fixture_pass_data,
}

fixture_pass_plain :: proc(
	t: ^testing.T,
	f: ^Fixture,
	body: proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters),
	loc := #caller_location,
) {
	fixture_pass_data(
		t,
		f,
		proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters, body: proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters)) {
			body(gpu, params)
		},
		body,
		loc = loc,
	)
}

fixture_pass_data :: proc(
	t: ^testing.T,
	f: ^Fixture,
	body: proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters, data: $D),
	data: D,
	composites := 0,
	frame_depth_composites := 0,
	loc := #caller_location,
) {
	state := pass_state_make(.Translucent, LAYER_DEPTH_LAYOUT_DEFAULT, mln_gfx.scissor_whole(TEST_SIZE))
	state.remaining_composites = composites
	state.remaining_frame_depth_composites = frame_depth_composites
	gpu := &f.gpu.fake.gpu
	outer, err := paint_parameters_enter_pass(&f.params, gpu, f.main, state)
	testing.expectf(t, err == nil, "%v", err, loc = loc)
	body(gpu, &f.params, data)
	err = paint_parameters_leave_pass(&f.params, gpu, outer)
	testing.expectf(t, err == nil, "%v", err, loc = loc)
}

@(test)
port__render__paint_parameters__the_depth_layout_keeps_the_sublayers_above_the_volumes :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Two groups more than there are, of three sublayers each.
	flat := layer_depth_layout_for_groups(3, false)
	testing.expect_value(t, flat, Layer_Depth_Layout{1.0 - 15.0 / 65536.0, 1.0 / 65536.0, 0.0})
	horizon := layer_depth_layout_for_groups(3, true)
	testing.expect_value(t, horizon, Layer_Depth_Layout{1.0 - 15.0 / 512.0, 1.0 / 512.0, 0.75 / 512.0})
	many := layer_depth_layout_for_groups(254, true)
	testing.expect_value(
		t,
		many,
		Layer_Depth_Layout{0.75, f32(0.25) / f32(768.0), f32(0.75) * (f32(0.25) / f32(768.0))},
	)
	most := layer_depth_layout_for_groups(10000, true)
	testing.expect_value(t, most, Layer_Depth_Layout{1.0 - 30006.0 / 65536.0, 1.0 / 65536.0, 0.75 / 65536.0})

	layout := Layer_Depth_Layout{0.5, 0.0078125, 0.25}
	testing.expect_value(t, layer_depth_layout_sublayer_depth(layout, 0, .L0), 0.5 + 3 * 0.0078125)
	testing.expect_value(t, layer_depth_layout_sublayer_depth(layout, 2, .L1), 0.5 + 10 * 0.0078125)
	// `max(u32)`, the place below the first layer's, wraps.
	testing.expect_value(t, layer_depth_layout_sublayer_depth(layout, max(u32), .L2), 0.5 + 2 * 0.0078125)
	testing.expect_value(t, paint_parameters_sublayer_depth(0.5, 1, .L2), 0.5 + 8.0 / 65536.0)
}

@(test)
port__render__paint_parameters__draws_test_depth_where_their_layer_and_the_view_keep_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(t, &f)
	defer fixture_destroy(t, &f)
	params := &f.params
	state := &params.pass_state
	disabled := mln_gfx.DEPTH_MODE_DISABLED
	state.depth_layout = {0.5, 0.0078125, 0.01171875}
	state.current_layer = 4
	state.depth_test_cutoff = 4
	state.opaque_pass_cutoff = 4

	at := f32(0.5 + 16 * 0.0078125)
	depth := paint_parameters_depth_mode_for_sublayer(params, .L1, .Read_Write)
	testing.expect_value(t, depth, mln_gfx.Depth_Mode{.Less_Equal, .Read_Write, {at - 0.01171875, at}})
	testing.expect_value(t, paint_parameters_layer_depth(params), 0.5 + 15 * 0.0078125)
	depth = paint_parameters_depth_mode_for_clip_sublayer(params, .Read_Only)
	testing.expect_value(t, depth, mln_gfx.Depth_Mode{.Less_Equal, .Read_Only, {0.0, 1.0}})
	depth = paint_parameters_depth_mode_for_3d(params, .Read_Write)
	testing.expect_value(t, depth, mln_gfx.Depth_Mode{.Less_Equal, .Read_Write, {0.0, 0.5}})
	// The range stays within 0 and 1.
	state.depth_layout.range_size = 0.95
	depth = paint_parameters_depth_mode_for_sublayer(params, .L0, .Read_Only)
	testing.expect_value(t, depth.range.far, 1.0)
	state.depth_layout = {0.0, 0.0078125, 0.5}
	depth = paint_parameters_depth_mode_for_sublayer(params, .L0, .Read_Only)
	testing.expect_value(t, depth.range.near, 0.0)

	// The opaque pass draws only with a depth buffer.
	testing.expect(t, !paint_parameters_opaque_pass_enabled_for_layer(params))
	pass := f.main
	pass.targets.depth_stencil = nil
	state.open_pass = pass
	testing.expect(t, !paint_parameters_opaque_pass_enabled_for_layer(params))
	state.open_pass = f.main
	testing.expect(t, paint_parameters_opaque_pass_enabled_for_layer(params))
	state.opaque_pass_cutoff = 5
	testing.expect(t, !paint_parameters_opaque_pass_enabled_for_layer(params))
	testing.expect(t, paint_parameters_depth_test_enabled_for_layer(params))
	state.opaque_pass_cutoff = 4

	state.depth_test_cutoff = 5
	testing.expect(t, paint_parameters_opaque_pass_enabled_for_layer(params))
	testing.expect_value(t, paint_parameters_depth_mode_for_sublayer(params, .L0, .Read_Write), disabled)
	testing.expect_value(t, paint_parameters_depth_mode_for_clip_sublayer(params, .Read_Write), disabled)
	state.depth_test_cutoff = 4

	params.terrain = true
	testing.expect(t, !paint_parameters_opaque_pass_enabled_for_layer(params))
	testing.expect(t, !paint_parameters_depth_test_enabled_for_layer(params))
	testing.expect(t, !paint_parameters_needs_horizon_depth_span(params))
	params.terrain = false
	testing.expect(t, !paint_parameters_needs_horizon_depth_span(params))
	state.open_pass = nil

	horizon: Fixture
	fixture_init(t, &horizon, .Horizon)
	defer fixture_destroy(t, &horizon)
	testing.expect(t, paint_parameters_needs_horizon_depth_span(&horizon.params))
	horizon.params.terrain = true
	testing.expect(t, !paint_parameters_needs_horizon_depth_span(&horizon.params))

	globe: Fixture
	fixture_init(t, &globe, .Globe)
	defer fixture_destroy(t, &globe)
	globe.params.pass_state.open_pass = globe.main
	testing.expect(t, !paint_parameters_opaque_pass_enabled_for_layer(&globe.params))
	testing.expect(t, !paint_parameters_depth_test_enabled_for_layer(&globe.params))
	testing.expect(t, !paint_parameters_needs_horizon_depth_span(&globe.params))
	globe.params.pass_state.open_pass = nil
}

@(test)
port__render__paint_parameters__a_pass_accounts_for_its_composites_and_its_stencil_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(t, &f)
	defer fixture_destroy(t, &f)
	make_group :: proc(composite: Maybe(Composite), clips: bool) -> Group {
		group := group_default()
		append(&group.draws, Group_Draw{depth = Depth_Volume{}, clip = clips})
		group.composite = composite
		return group
	}
	own := make_group(Composite{0.5, .Normal, false}, false)
	defer group_destroy(&own)
	with_frame := make_group(Composite{0.5, .Normal, true}, true)
	defer group_destroy(&with_frame)
	elsewhere := make_group(Composite{0.5, .Normal, true}, true)
	defer group_destroy(&elsewhere)
	plain := make_group(nil, true)
	defer group_destroy(&plain)
	layer_composite_update(
		&f.layer_composite,
		&f.gpu.fake.gpu,
		&f.context_,
		{size = TEST_SIZE, sample_count = 1, allow_frame_depth = true},
		{{own.id, own.composite.?}, {with_frame.id, with_frame.composite.?}},
	)

	state := &f.params.pass_state
	budget := 0
	pass_state_account_group(state, &own, &f.layer_composite, &budget, false)
	testing.expect_value(t, [2]int{state.remaining_composites, state.remaining_frame_depth_composites}, [2]int{1, 0})
	pass_state_account_group(state, &with_frame, &f.layer_composite, &budget, false)
	testing.expect_value(t, [2]int{state.remaining_composites, state.remaining_frame_depth_composites}, [2]int{2, 1})
	pass_state_account_group(state, &elsewhere, &f.layer_composite, &budget, false)
	pass_state_account_group(state, &with_frame, nil, &budget, false)
	pass_state_account_group(state, &plain, &f.layer_composite, &budget, false)
	testing.expect_value(t, [2]int{state.remaining_composites, state.remaining_frame_depth_composites}, [2]int{2, 1})
	testing.expect_value(t, budget, 0)

	budget = 251
	pass_state_account_group(state, &plain, nil, &budget, true)
	pass_state_account_group(state, &own, nil, &budget, true)
	pass_state_account_group(state, &plain, nil, &budget, true)
	testing.expect_value(t, budget, 255)
	testing.expect(t, !state.restarts_for_stencil)
	pass_state_account_group(state, &plain, nil, &budget, true)
	testing.expect_value(t, budget, 257)
	testing.expect(t, state.restarts_for_stencil)
	budget = max(int) - 1
	pass_state_account_group(state, &plain, nil, &budget, true)
	testing.expect_value(t, budget, max(int))
}

@(test)
port__render__paint_parameters__draws_draw_where_the_scissor_is_within_the_pass :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(t, &f)
	defer fixture_destroy(t, &f)
	params := &f.params
	params.frame_scissor = {10, 20, 31, 41}
	testing.expect_value(t, paint_parameters_frame_scissor_in(params, TEST_SIZE), params.frame_scissor)
	// Half as wide and one and a half times as high, rounded away from zero.
	testing.expect_value(t, paint_parameters_frame_scissor_in(params, {32, 96}), mln_gfx.Scissor{5, 30, 16, 62})
	params.renderable_size = {0, 0}
	testing.expect_value(t, paint_parameters_frame_scissor_in(params, {2, 3}), mln_gfx.Scissor{20, 60, 62, 123})
	params.renderable_size = TEST_SIZE

	_, _, open := paint_parameters_pass_target(params)
	testing.expect(t, !open)
	testing.expect(t, testkit.maybe(paint_parameters_draw_target(params)) == nil)
	params.pass_state.open_pass = f.main
	size, targets, now_open := paint_parameters_pass_target(params)
	testing.expect(t, now_open)
	testing.expect_value(t, size, TEST_SIZE)
	testing.expect_value(t, targets, TARGETS)
	params.pass_state.scissor_rect = {60, 8, 100, 4}
	target, ok := paint_parameters_draw_target(params)
	testing.expect(t, ok)
	testing.expect_value(t, target.targets, TARGETS)
	testing.expect_value(t, target.scissor, mln_gfx.Scissor{60, 8, 4, 4})
	params.pass_state.scissor_rect = {64, 0, 1, 1}
	testing.expect(t, testkit.maybe(paint_parameters_draw_target(params)) == nil)
	params.pass_state.open_pass = nil
}

@(test)
port__render__paint_parameters__an_encode_projects_with_two_near_planes_and_the_pixel_grid :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Seen from above the first near plane is nearer than the other, and at the
	// horizon farther than the view's own.
	for of in ([2]View_Of{.Flat, .Horizon}) {
		f: Fixture
		fixture_init(t, &f, of)
		defer fixture_destroy(t, &f)
		transform := &f.frame.transform
		view := &transform.view
		near_z, far_near_z := view_horizon_near_z(view), 67.0 / 50.0
		testing.expect(t, (near_z == far_near_z) != (near_z == view_near_z(view)))
		testing.expect_value(t, transform.proj_matrix, view_projection_matrix_with(view, near_z, false))
		testing.expect_value(t, transform.aligned_proj_matrix, view_projection_matrix_with(view, near_z, true))
		testing.expect(t, transform.aligned_proj_matrix != transform.proj_matrix)
		near_clipped := view_projection_matrix_with(view, far_near_z, false)
		testing.expect_value(t, transform.near_clipped_proj_matrix, near_clipped)
		testing.expect_value(t, transform.pixel_scale, 1.0)

		tile := unwrapped_tile_id_make(2, 5, 1)
		data := transform_parameters_projection_data_for_tile(transform, tile, false)
		expected := view_projection_data_with(view, tile, &transform.proj_matrix)
		testing.expect_value(t, data.main_matrix, expected.main_matrix)
		data = transform_parameters_projection_data_for_tile(transform, tile, true)
		expected = view_projection_data_with(view, tile, &transform.aligned_proj_matrix)
		testing.expect_value(t, data.main_matrix, expected.main_matrix)
	}
	// On the globe the pixels are the globe's.
	globe: Fixture
	fixture_init(t, &globe, .Globe)
	defer fixture_destroy(t, &globe)
	view := &globe.frame.transform.view
	testing.expect_value(t, globe.frame.transform.pixel_scale, projection_pixel_scale(view_projection(view), view))
}

@(test)
port__render__paint_parameters__a_drape_draws_its_tile_into_the_whole_target :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(t, &f, .Horizon)
	defer fixture_destroy(t, &f)
	view := &f.frame.transform.view
	tile := unwrapped_tile_id_make(2, 5, 1)

	// The tile's north-west corner is at the target's top left, and its
	// south-east one at the bottom right, at depth 0.
	drape := transform_parameters_for_drape(view, 2.0, tile)
	defer transform_parameters_destroy(&drape)
	testing.expect_value(t, drape.aligned_proj_matrix, drape.proj_matrix)
	testing.expect_value(t, drape.near_clipped_proj_matrix, drape.proj_matrix)
	testing.expect_value(t, drape.pixel_scale, 2.0)
	corners := glam.d_mat4_mul_mat4(drape.proj_matrix, view_tile_matrix(view, tile))
	extent := f64(mln_style.EXTENT)
	north_west := corners * [4]f64{0, 0, 5, 1}
	south_east := corners * [4]f64{extent, extent, 5, 1}
	testkit.expect_abs_diff_eq(t, north_west, [4]f64{-1, 1, 0, 1}, epsilon = 1e-9)
	testkit.expect_abs_diff_eq(t, south_east, [4]f64{1, -1, 0, 1}, epsilon = 1e-9)

	masks, composite := clip_masks_default(), layer_composite_default()
	defer clip_masks_destroy(&masks)
	defer layer_composite_destroy(&composite)
	params := &f.params
	params.composites_with_frame_depth = true
	params.terrain = true
	params.pixel_ratio = 3.0
	params.draw_epochs.ground = 9
	params.shared_target_size = mln_gfx.Size{8, 8}
	drawn := paint_parameters_drape(params, &drape, &masks, &composite, {16, 32}, Draws_Into_Drape{lit = true})
	defer paint_parameters_destroy(&drawn)
	testing.expect(t, &drawn.transform_params.view == &drape.view)
	testing.expect(t, drawn.context_ == &f.context_ && drawn.light == &f.frame.light)
	testing.expect(t, drawn.clip_masks == &masks && drawn.layer_composite == &composite)
	testing.expect(t, drawn.camera_moving && !drawn.composites_with_frame_depth && !drawn.terrain)
	testing.expect_value(t, drawn.into, Draws_Into(Draws_Into_Drape{lit = true}))
	testing.expect_value(t, drawn.frame_scissor, mln_gfx.Scissor{0, 0, 16, 32})
	testing.expect_value(t, drawn.pass_state.scissor_rect, mln_gfx.Scissor{0, 0, 16, 32})
	testing.expect_value(t, drawn.pass_state.pass, Pass.Opaque)
	testing.expect_value(t, drawn.pass_state.depth_layout, LAYER_DEPTH_LAYOUT_DEFAULT)
	testing.expect_value(t, drawn.draw_epochs.ground, 9)
	testing.expect_value(t, drawn.fog, FOG_NONE)
	testing.expect(t, drawn.shared_target_size == nil)

	// Its paint parameters are its own, with the pixels of its projection.
	units := [2]f32{f32(drape.proj_matrix[0, 0] / 2.0), f32(drape.proj_matrix[1, 1] / 2.0)}
	testing.expect_value(t, drawn.pixels_to_gl_units, units)
	ubo, own := paint_parameters_own_paint_params(&drawn)
	testing.expect(t, own)
	keyed := ubo
	keyed.world_size, keyed.pixel_ratio = {}, 0.0
	testing.expect_value(t, keyed, drape_paint_params(&drape))
	testing.expect_value(t, ubo.units_to_pixels, [2]f32{1.0 / units[0], 1.0 / units[1]})
	testing.expect_value(t, ubo.world_size, [2]f32{16, 32})
	testing.expect_value(t, ubo.symbol_fade_change, 1.0)
	// Its texels per logical pixel, not the screen's.
	testing.expect_value(t, ubo.pixel_ratio, 8.0 * units[0])
	testing.expect_value(t, ubo.fog_ground_blend, FOG_NONE.ground_blend)
	testing.expect_value(t, ubo.fog_horizon_blend, FOG_NONE.horizon_blend)
}

@(test)
render__paint_parameters__tests__drape_pixel_ratio_tracks_drape_texels_per_logical_pixel :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(t, &f)
	defer fixture_destroy(t, &f)
	f.params.pixel_ratio = 3.0
	masks := clip_masks_default()
	defer clip_masks_destroy(&masks)
	Case :: struct {
		zoom, pixel_scale: f64,
		side:              u32,
		expected:          f32,
	}
	cases := [?]Case {
		// At zoom 3 a tile of zoom 3 is 512 logical pixels wide, whatever the
		// screen's pixel ratio.
		{3.0, 1.0, 1024, 2.0},
		// Half a zoom deeper it is 512 * sqrt(2).
		{3.5, 1.0, 1024, math.SQRT_TWO},
		{3.0, 1.0, 512, 1.0},
		// The globe's pixel scale scales the logical pixels inversely.
		{3.0, 0.5, 1024, 4.0},
	}
	for c in cases {
		transform := transform_make(.Height_Only)
		defer transform_destroy(&transform)
		testing.expect(t, transform_resize(&transform, {512, 512}) == nil)
		transform_jump_to(&transform, &Camera_Options{zoom = c.zoom})
		drape_transform := transform_parameters_for_drape(
			&transform.state.view,
			c.pixel_scale,
			unwrapped_tile_id_make(3, 0, 0),
		)
		defer transform_parameters_destroy(&drape_transform)
		into := Draws_Into_Drape {
			lit = false,
		}
		drape := paint_parameters_drape(&f.params, &drape_transform, &masks, nil, {c.side, c.side}, into)
		defer paint_parameters_destroy(&drape)
		frame := paint_parameters_frame(&drape)
		defer layer_frame_destroy(&frame)
		testkit.expect_relative_eq(t, frame.pixel_ratio, c.expected, epsilon = 1e-5)
		testkit.expect_relative_eq(
			t,
			paint_parameters_global_paint_params(&drape).pixel_ratio,
			c.expected,
			epsilon = 1e-5,
		)
	}
}

@(test)
port__render__paint_parameters__a_frame_gives_layers_and_draws_its_values :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(t, &f, .Horizon)
	defer fixture_destroy(t, &f)
	view := &f.frame.transform.view
	f.frame.sky = Evaluated_Sky {
		fog_color         = mln_style.color_rgba(1.0, 0.5, 0.0, 0.5),
		horizon_color     = mln_style.color_rgba(0.0, 0.0, 1.0, 1.0),
		fog_ground_blend  = f32(0.5),
		horizon_fog_blend = f32(0.8),
	}
	f.frame.terrain = true
	f.frame.symbol_fade_change = 0.25
	target := Paint_Target{2.0, {202, 134}, {1, 2, 3, 4}, true}
	params := paint_parameters_make(&f.context_, &f.clip_masks, &f.layer_composite, &f.frame, target)
	defer paint_parameters_destroy(&params)
	testing.expect_value(t, params.frame_scissor, target.scissor_rect)
	testing.expect_value(t, params.pass_state.scissor_rect, target.scissor_rect)
	testing.expect_value(t, params.pixels_to_gl_units, [2]f32{f32(2.0) / f32(101.0), f32(-2.0) / f32(67.0)})
	fog := fog_evaluate(&f.frame.sky.?, view)
	testing.expect_value(t, params.fog, fog)

	ubo := paint_parameters_global_paint_params(&params)
	units := params.pixels_to_gl_units
	light := ground_light_of(params.light, view)
	expected := mln_gfx.Global_Paint_Params_UBO {
		units_to_pixels           = 1.0 / units,
		world_size                = {202, 134},
		camera_to_center_distance = f32(view_camera_to_center_distance(view)),
		symbol_fade_change        = 0.25,
		aspect_ratio              = f32(101.0) / f32(67.0),
		pixel_ratio               = 2.0,
		map_zoom                  = 12.0,
		shows_horizon             = 1,
		far_z                     = f32(view_far_z(view)),
		fog_color                 = fog.fog_color,
		fog_horizon_color         = fog.horizon_color,
		fog_depth_range           = fog.depth_range,
		fog_sky_color             = fog.sky_color,
		fog_sky_gradient          = fog.sky_gradient,
		fog_ground_blend          = 0.5,
		fog_horizon_blend         = 0.8,
		light_ambient             = {light.ambient.r, light.ambient.g, light.ambient.b, light.flat_ndotl},
		light_direct              = {light.direct.r, light.direct.g, light.direct.b, 0.0},
		light_globe_dir           = {light.globe_dir.x, light.globe_dir.y, light.globe_dir.z, 0.0},
	}
	testing.expect_value(t, ubo, expected)
	testing.expect(t, fog.fog_color != fog.horizon_color)

	// A shared target of another size has its own, with the pixel ratio of its
	// height.
	testing.expect(t, testkit.maybe(paint_parameters_own_paint_params(&params)) == nil)
	params.shared_target_size = mln_gfx.Size{50, 67}
	own, ok := paint_parameters_own_paint_params(&params)
	testing.expect(t, ok)
	expected.world_size = {50, 67}
	expected.pixel_ratio = 1.0
	testing.expect_value(t, own, expected)
	params.shared_target_size = mln_gfx.Size{50, 0}
	own, _ = paint_parameters_own_paint_params(&params)
	testing.expect_value(t, own.pixel_ratio, 1e-6)

	// What a layer reads holds the ground and the shadow.
	ground, shadow := support.arc_create(Frame_Ground{}), support.arc_create(Frame_Shadow{})
	params.ground, params.shadow = ground, shadow
	params.time_point = time.Tick{42}
	frame := paint_parameters_frame(&params)
	testing.expect_value(t, support.arc_strong_count(ground), 2)
	testing.expect_value(t, support.arc_strong_count(shadow), 2)
	testing.expect(t, frame.ground == ground && frame.shadow == shadow)
	testing.expect(t, frame.view == view && frame.transform_params == &f.frame.transform)
	testing.expect(t, frame.camera_moving && frame.terrain && frame.fog && frame.composites_with_frame_depth)
	testing.expect_value(t, frame.pixel_ratio, 2.0)
	testing.expect_value(t, frame.renderable_size, target.renderable_size)
	testing.expect_value(t, frame.pixels_to_gl_units, units)
	testing.expect_value(t, frame.placement_fade, 0.25)
	testing.expect_value(t, frame.time_point, params.time_point)
	testing.expect_value(t, frame.clip_depth, f.context_.caps.clip_depth)
	testing.expect_value(t, frame.into, Draws_Into(Draws_Into_Map{}))
	support.arc_release(frame.ground)
	support.arc_release(frame.shadow)
	testing.expect_value(t, support.arc_strong_count(ground), 1)
}

// The draws of the tile masks: a slot and a stencil value for each tile, which
// the draws that clip to the tile test.
@(test)
port__render__paint_parameters__masks_take_new_stencil_values_until_none_are_left :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(t, &f)
	defer fixture_destroy(t, &f)
	Env :: struct {
		t:     ^testing.T,
		f:     ^Fixture,
		tiles: [4]Unwrapped_Tile_ID,
	}
	env := Env {
		t = t,
		f = &f,
	}
	for &tile, x in env.tiles {
		tile = unwrapped_tile_id_make(2, i64(x), 1)
	}
	clip_masks_update(
		&f.clip_masks,
		&f.gpu.fake.gpu,
		&f.context_,
		false,
		env.tiles[:],
		projections_of(env.tiles[:], 0.0, 1.0),
	)
	// Outside a pass there is nothing to draw them into.
	paint_parameters_render_tile_clipping_masks(&f.params, &f.gpu.fake.gpu, env.tiles[:])
	testing.expect_value(t, len(f.gpu.draws), 0)
	fixture_pass(
		t,
		&f,
		proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters, env: ^Env) {
			t, tiles, draws := env.t, env.tiles[:], &env.f.gpu.draws
			stats := &params.context_.device.stats
			// The draws since the last call: the slot and the stencil value of each.
			expect_masks :: proc(
				t: ^testing.T,
				draws: ^[dynamic]mln_gfx.Draw,
				masks: [][2]u32,
				loc := #caller_location,
			) {
				testing.expect_value(t, len(draws), len(masks), loc = loc)
				for draw, i in draws[:min(len(draws), len(masks))] {
					found := [2]u32{draw.global_index, u32(draw.dynamic_.stencil_reference)}
					testing.expect_value(t, found, masks[i], loc = loc)
					testing.expect_value(t, [2]u32{draw.index_count, draw.instance_count}, [2]u32{6, 1}, loc = loc)
				}
				clear(draws)
			}

			params.pass_state.scissor_rect = {1, 2, 3, 4}
			paint_parameters_render_tile_clipping_masks(params, gpu, tiles[1:3])
			first := draws[0]
			testing.expect_value(t, first.dynamic_.scissor, mln_gfx.Scissor{1, 2, 3, 4})
			testing.expect(t, first.dynamic_.depth_range == {0.0, 1.0})
			testing.expect_value(t, first.dynamic_.line_width, 1.0)
			expect_masks(t, draws, {{1, 1}, {2, 2}})
			testing.expect_value(t, stats.stencil_updates, 1)
			// What the stencil holds draws once.
			paint_parameters_render_tile_clipping_masks(params, gpu, tiles[1:3])
			expect_masks(t, draws, {})
			testing.expect_value(t, stats.stencil_updates, 1)
			paint_parameters_render_tile_clipping_masks(params, gpu, tiles[:3])
			expect_masks(t, draws, {{0, 3}, {1, 4}, {2, 5}})
			paint_parameters_render_tile_clipping_masks(params, gpu, tiles[1:])
			expect_masks(t, draws, {{1, 6}, {2, 7}, {3, 8}})
			testing.expect_value(t, stats.stencil_updates, 3)
			mode := paint_parameters_stencil_mode_for_clipping(params, tiles[2])
			testing.expect_value(t, mode, mln_gfx.Stencil_Mode{mln_gfx.Test_Equal{0xFF}, 7, 0, .Keep, .Keep, .Replace})
			// Without a mask it clips to 0, which no tile's holds.
			testing.expect_value(t, paint_parameters_stencil_mode_for_clipping(params, tiles[0]).ref, 0)

			// A volume's value takes the masks' place.
			mode = paint_parameters_stencil_mode_for_3d(params, gpu)
			testing.expect_value(
				t,
				mode,
				mln_gfx.Stencil_Mode{mln_gfx.Test_Not_Equal{0xFF}, 9, 0xFF, .Keep, .Keep, .Replace},
			)
			paint_parameters_render_tile_clipping_masks(params, gpu, tiles[1:])
			expect_masks(t, draws, {{1, 10}, {2, 11}, {3, 12}})
			testing.expect_value(t, stats.stencil_clears, 0)

			// With too few values left the clear draws first, and they start again.
			for id in 13 ..= 253 {
				testing.expect_value(t, paint_parameters_stencil_mode_for_3d(params, gpu).ref, u8(id))
			}
			paint_parameters_render_tile_clipping_masks(params, gpu, tiles[:2])
			expect_masks(t, draws, {{0, 254}, {1, 255}})
			paint_parameters_render_tile_clipping_masks(params, gpu, tiles[:1])
			expect_masks(t, draws, {{0, 0}, {0, 1}})
			testing.expect_value(t, stats.stencil_clears, 1)

			// A run gives values to its own tiles alone.
			run := mln_style.sorted_set_make(Unwrapped_Tile_ID, nil, unwrapped_tile_id_cmp)
			defer mln_style.sorted_set_destroy(&run)
			mln_style.sorted_set_insert(&run, tiles[1])
			mln_style.sorted_set_insert(&run, tiles[3])
			updates := stats.stencil_updates
			paint_parameters_render_tile_clipping_mask_run(params, gpu, tiles, &run)
			expect_masks(t, draws, {{0, 0}, {0, 0}, {1, 1}, {2, 0}, {3, 2}})
			testing.expect_value(t, stats.stencil_updates, updates + 1)
			testing.expect_value(t, stats.stencil_clears, 2)
			testing.expect_value(t, paint_parameters_stencil_mode_for_clipping(params, tiles[3]).ref, 2)
			testing.expect_value(t, paint_parameters_stencil_mode_for_clipping(params, tiles[2]).ref, 0)
		},
		&env,
	)
	// Outside a pass a run clears nothing.
	run := mln_style.sorted_set_make(Unwrapped_Tile_ID, nil, unwrapped_tile_id_cmp)
	defer mln_style.sorted_set_destroy(&run)
	paint_parameters_render_tile_clipping_mask_run(&f.params, &f.gpu.fake.gpu, env.tiles[:], &run)
	testing.expect_value(t, f.context_.device.stats.stencil_clears, 2)

	// One pipeline clears and draws the masks: it writes the stencil alone.
	keys := recording_gpu_pipelines(&f.gpu, true)
	testing.expect_value(t, len(keys), 1)
	state := keys[0].state
	testing.expect_value(t, state.stencil, mln_gfx.Stencil_State{mln_gfx.Test_Always{}, 0xFF, .Keep, .Keep, .Replace})
	testing.expect_value(t, state.depth, mln_gfx.Depth_State{.Always, false})
	testing.expect_value(t, state.color_mask, mln_gfx.Mask{})
	testing.expect_value(t, state.blend, mln_gfx.Blend_Function(mln_gfx.Blend_Function_Replace{}))
	testing.expect(t, !state.cull.enabled)
	testing.expect_value(t, keys[0].targets, TARGETS)
	// The clear's projection stretches the tile over clip space.
	clear_bytes := fake_gpu_buffer_bytes(&f.gpu.fake, (&f.clip_masks.clear.?).projection.id)
	stretch := (^mln_gfx.Projection_UBO)(raw_data(clear_bytes))^
	scale := 2.0 / f32(mln_style.EXTENT)
	testing.expect_value(t, stretch.matrix_, [16]f32{scale, 0, 0, 0, 0, scale, 0, 0, 0, 0, 1, 0, -1, -1, 0, 1})
	// The masks bind the projections of the four tiles, in their order.
	projections := &f.clip_masks.projections.?
	bytes_ := fake_gpu_buffer_bytes(&f.gpu.fake, projections.id)
	of_tiles := slice.reinterpret([]mln_gfx.Projection_UBO, bytes_)
	for ubo, i in of_tiles[:4] {
		testing.expect_value(t, ubo.depth_offset, f32(i))
	}
	entry := mln_gfx.Bind_Group_Entry_Buffer {
		mln_gfx.PROJECTION_ID,
		projections.id,
		0,
		4 * u64(size_of(mln_gfx.Projection_UBO)),
	}
	testing.expect_value(t, len(f.gpu.bound), 2)
	found := false
	for bound in f.gpu.bound {
		found |= slice.contains(bound.entries, mln_gfx.Bind_Group_Entry(entry))
	}
	testing.expect(t, found)

	// The tiles that stay take the slots of those that go.
	clip_masks_update(
		&f.clip_masks,
		&f.gpu.fake.gpu,
		&f.context_,
		false,
		env.tiles[2:],
		projections_of(env.tiles[2:], 0.0, 1.0),
	)
	clear(&f.gpu.draws)
	fixture_pass(t, &f, proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters, env: ^Env) {
			paint_parameters_render_tile_clipping_masks(params, gpu, env.tiles[2:])
		}, &env)
	testing.expect_value(t, len(f.gpu.draws), 2)
	for draw, i in f.gpu.draws {
		testing.expect_value(t, draw.global_index, u32(i))
	}
}

// On the globe each mask draws with a border and then without, culled, and tiles
// of one row share their meshes.
@(test)
port__render__paint_parameters__globe_masks_draw_with_a_border_and_then_exactly :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(t, &f, .Globe)
	defer fixture_destroy(t, &f)
	Env :: struct {
		t:     ^testing.T,
		f:     ^Fixture,
		tiles: [5]Unwrapped_Tile_ID,
	}
	env := Env{t, &f, {}}
	// The four rows of zoom 2, and a second tile of the first.
	for &tile, i in env.tiles[:2] {
		tile = unwrapped_tile_id_make(2, i64(i), 0)
	}
	for &tile, i in env.tiles[2:] {
		tile = unwrapped_tile_id_make(2, 2, i64(i) + 1)
	}
	gpu := &f.gpu.fake.gpu
	stats := &f.context_.device.stats
	// Drawing them in the projection of before makes meshes the globe drops.
	clip_masks_update(&f.clip_masks, gpu, &f.context_, false, env.tiles[:1], projections_of(env.tiles[:1], 0.0))
	draw_context_destroy_released(&f.context_, gpu)
	// The square's and the clear's vertices, indices and projections.
	testing.expect_value(t, stats.num_buffers, 6)
	clear_projection := (&f.clip_masks.clear.?).projection.id
	clip_masks_update(&f.clip_masks, gpu, &f.context_, true, env.tiles[:], projections_of(env.tiles[:], 0.0))
	draw_context_destroy_released(&f.context_, gpu)
	// Three rows' meshes with a border and without, their projections and the
	// clear, which stays.
	testing.expect_value(t, stats.num_buffers, 2 * 2 * 3 + 1 + 3)
	testing.expect_value(t, (&f.clip_masks.clear.?).projection.id, clear_projection)
	fixture_pass(t, &f, proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters, env: ^Env) {
			paint_parameters_render_tile_clipping_masks(params, gpu, env.tiles[:])
		}, &env)
	draws := f.gpu.draws[:]
	testing.expect_value(t, len(draws), 10)
	if len(draws) == 10 {
		for draw, i in draws {
			testing.expect_value(t, draw.global_index, u32(i % 5))
			testing.expect_value(t, draw.dynamic_.stencil_reference, u8(i % 5) + 1)
		}
		for borders in 0 ..< 2 {
			row := draws[borders * 5:][:5]
			testing.expect_value(t, row[0].geometry, row[1].geometry)
			testing.expect(t, row[1].geometry != row[2].geometry)
			testing.expect_value(t, row[2].geometry, row[3].geometry)
			testing.expect(t, row[3].geometry != row[4].geometry && row[4].geometry != row[0].geometry)
		}
		granularity := mln_style.SUBDIVISION_GRANULARITY_SETTING_GLOBE.stencil
		for borders in 0 ..< 2 {
			for tile, i in env.tiles {
				mesh := tile_mesh(tile.canonical, borders == 0, granularity)
				defer tile_mesh_destroy(&mesh)
				testing.expect_value(t, draws[borders * 5 + i].index_count, u32(len(mesh.triangles) * 3))
			}
		}
		testing.expect(t, draws[2].index_count > draws[7].index_count)
	}
	key := recording_gpu_pipelines(&f.gpu, true)[0]
	testing.expect_value(t, key.state.cull, mln_gfx.CULL_FACE_MODE_BACK_CCW)
	shader := draw_context_shader_key(&f.context_, &programs_clipping_mask, {}, .Globe)
	defer mln_gfx.shader_key_destroy(&shader)
	testing.expect(t, mln_gfx.shader_key_equal(&f.clip_masks.shader.?, &shader))

	// The meshes of the rows without tiles go.
	clip_masks_update(&f.clip_masks, gpu, &f.context_, true, env.tiles[3:4], projections_of(env.tiles[3:4], 0.0))
	draw_context_destroy_released(&f.context_, gpu)
	testing.expect_value(t, stats.num_buffers, 2 * 2 + 1 + 3)
}

@(test)
port__render__paint_parameters__a_masks_pipeline_compiles_once_where_there_are_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(t, &f)
	defer fixture_destroy(t, &f)
	gpu := &f.gpu.fake.gpu
	Env :: struct {
		f:    ^Fixture,
		tile: Unwrapped_Tile_ID,
	}
	env := Env {
		f    = &f,
		tile = unwrapped_tile_id_make(0, 0, 0),
	}
	jobs := make([dynamic]mln_gfx.Compile_Job)
	defer delete(jobs)

	clip_masks_prepare_pipeline(&f.clip_masks, gpu, &f.context_, TARGETS, &jobs)
	clip_masks_update(&f.clip_masks, gpu, &f.context_, false, {}, {})
	clip_masks_prepare_pipeline(&f.clip_masks, gpu, &f.context_, TARGETS, &jobs)
	testing.expect_value(t, len(jobs), 0)
	clip_masks_update(&f.clip_masks, gpu, &f.context_, false, {env.tile}, projections_of({env.tile}, 0.0))
	clip_masks_prepare_pipeline(&f.clip_masks, gpu, &f.context_, TARGETS, &jobs)
	testing.expect_value(t, len(jobs), 1)
	run_compile_jobs(&jobs)
	for _ in 0 ..< 2 {
		fixture_pass(t, &f, proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters, env: ^Env) {
				paint_parameters_render_tile_clipping_masks(params, gpu, {env.tile})
			}, &env)
	}
	clip_masks_prepare_pipeline(&f.clip_masks, gpu, &f.context_, TARGETS, &jobs)
	testing.expect_value(t, len(jobs), 0)
	// The draw makes the pipeline that compiled, once, and its bindings.
	prepared, made := recording_gpu_pipelines(&f.gpu, false), recording_gpu_pipelines(&f.gpu, true)
	testing.expect_value(t, len(prepared), 1)
	testing.expect_value(t, len(made), 1)
	testing.expect(t, mln_gfx.pipeline_key_equal(&prepared[0], &made[0]))
	testing.expect_value(t, len(f.gpu.bound), 1)
	testing.expect_value(t, len(f.gpu.draws), 2)
	// Its shader made, the draw needs no other to compile the next.
	color := mln_gfx.Target_Formats{.Rgba8_Unorm, nil, 1}
	clip_masks_prepare_pipeline(&f.clip_masks, gpu, &f.context_, color, &jobs)
	testing.expect_value(t, len(jobs), 1)
	run_compile_jobs(&jobs)
	testing.expect_value(t, f.gpu.fake.shaders_made, 1)
}

@(test)
port__render__paint_parameters__the_stencil_clears_as_the_backend_clears_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	clear_stencil :: proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters) {
		paint_parameters_clear_stencil(params, gpu)
	}
	command: Fixture
	fixture_init(t, &command, stencil_clear = .Command)
	defer fixture_destroy(t, &command)
	paint_parameters_clear_stencil(&command.params, &command.gpu.fake.gpu)
	testing.expect_value(t, len(command.gpu.cleared), 0)
	fixture_pass(t, &command, clear_stencil)
	testing.expect(t, slice.equal(command.gpu.cleared[:], []u32{0}))
	testing.expect_value(t, command.context_.device.stats.stencil_clears, 2)
	testing.expect_value(t, len(command.gpu.fake.passes), 1)

	draw: Fixture
	fixture_init(t, &draw, .Globe)
	defer fixture_destroy(t, &draw)
	clip_masks_update(&draw.clip_masks, &draw.gpu.fake.gpu, &draw.context_, true, {}, {})
	fixture_pass(t, &draw, clear_stencil)
	testing.expect_value(t, len(draw.gpu.draws), 1)
	testing.expect_value(t, draw.gpu.draws[0].index_count, 6)
	testing.expect_value(t, draw.gpu.draws[0].dynamic_.stencil_reference, 0)
	testing.expect(t, !recording_gpu_pipelines(&draw.gpu, true)[0].state.cull.enabled)
	// The clear's shader is Mercator's on the globe too.
	made: mln_gfx.Shader_Key
	for call in draw.gpu.fake.shader_calls {
		if key, ok := call.(Shader_Call_Create); ok {
			made = mln_gfx.Shader_Key(key)
		}
	}
	mercator := draw_context_shader_key(&draw.context_, &programs_clipping_mask, {}, .Mercator)
	defer mln_gfx.shader_key_destroy(&mercator)
	testing.expect(t, mln_gfx.shader_key_equal(&made, &mercator))
}

// Each failure of the GPU fails the frame with the text of what it did, and the
// passes go on.
@(test)
port__render__paint_parameters__failed_passes_fail_the_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	clear_stencil :: proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters) {
		paint_parameters_clear_stencil(params, gpu)
	}
	{
		// A pass that doesn't begin draws nothing, and leaves the state around it.
		f: Fixture
		fixture_init(t, &f)
		defer fixture_destroy(t, &f)
		f.gpu.failing_begin = "main"
		f.params.pass_state.current_layer = 7
		state := pass_state_make(.Translucent, LAYER_DEPTH_LAYOUT_DEFAULT, mln_gfx.scissor_whole(TEST_SIZE))
		gpu := &f.gpu.fake.gpu
		_, err := paint_parameters_enter_pass(&f.params, gpu, f.main, state)
		testing.expect(t, err != nil)
		testing.expect_value(t, f.params.pass_state.current_layer, 7)
		f.gpu.failing_begin = ""
		f.gpu.ends = 0
		state = pass_state_make(.Translucent, LAYER_DEPTH_LAYOUT_DEFAULT, mln_gfx.scissor_whole(TEST_SIZE))
		outer: Pass_State
		outer, err = paint_parameters_enter_pass(&f.params, gpu, f.main, state)
		testing.expect(t, err == nil)
		err = paint_parameters_leave_pass(&f.params, gpu, outer)
		testing.expect(t, err != nil)
		testing.expect_value(t, f.params.pass_state.current_layer, 7)
	}
	{
		f: Fixture
		fixture_init(t, &f, stencil_clear = .New_Pass)
		defer fixture_destroy(t, &f, "Restarting the main pass failed: out of memory: end")
		f.gpu.ends = 0
		fixture_pass(t, &f, clear_stencil)
	}
	{
		f: Fixture
		fixture_init(t, &f, stencil_clear = .New_Pass)
		defer fixture_destroy(t, &f, "Restarting the main pass failed: out of memory: begin")
		f.gpu.failing_begin, f.gpu.begins = "main", 1
		fixture_pass(t, &f, clear_stencil)
	}
	// What a composite's passes fail with, and the passes that began.
	Case :: struct {
		failing_begin: string,
		begins:        int,
		ends:          int,
		failure:       string,
		draws:         bool,
		passes:        string,
	}
	cases := [?]Case {
		{"", 0, -1, "", true, "main layer composite main"},
		{"", 0, 0, "Beginning the layer composite's pass failed: out of memory: end", false, "main main"},
		{
			"layer composite",
			0,
			-1,
			"Beginning the layer composite's pass failed: out of memory: begin",
			false,
			"main main",
		},
		{"", 0, 1, "Ending the layer composite's pass failed: out of memory: end", true, "main layer composite main"},
		{"main", 1, -1, "Resuming the main pass failed: out of memory: begin", true, "main layer composite"},
	}
	for &c in cases {
		f: Fixture
		fixture_init(t, &f)
		failure: Maybe(string) = c.failure if c.failure != "" else nil
		defer fixture_destroy(t, &f, failure)
		f.gpu.failing_begin, f.gpu.begins = c.failing_begin, c.begins
		group := simple_identity_make()
		composites := []Draw_Groups_Composited{{group, {0.5, .Normal, false}}}
		layer_composite_update(
			&f.layer_composite,
			&f.gpu.fake.gpu,
			&f.context_,
			{size = TEST_SIZE, sample_count = 1, allow_frame_depth = true},
			composites,
		)
		Env :: struct {
			t:     ^testing.T,
			f:     ^Fixture,
			group: Simple_Identity,
			c:     ^Case,
		}
		env := Env{t, &f, group, &c}
		fixture_pass(
			t,
			&f,
			proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters, env: ^Env) {
				t, state := env.t, &params.pass_state
				testing.expect(t, paint_parameters_begin_composited(params, gpu, simple_identity_make(), true) == nil)
				state.remaining_composites = 3
				state.remaining_frame_depth_composites = 2
				state.restarts_for_stencil = true
				state.next_stencil_id = 9
				env.f.gpu.ends = env.c.ends
				composited, ok := paint_parameters_begin_composited(params, gpu, env.group, true).?
				testing.expect(t, ok)
				testing.expect_value(t, composited.began, env.c.draws)
				testing.expect_value(t, state.remaining_composites, 0)
				testing.expect_value(t, state.remaining_frame_depth_composites, 0)
				// The stencil clears by drawing, so this pass doesn't restart.
				testing.expect(t, !state.restarts_for_stencil)
				testing.expect_value(t, state.next_stencil_id, 1 if env.c.draws else 9)
				state.next_stencil_id = 5
				paint_parameters_end_composited(params, gpu, composited)
				testing.expect_value(t, state.remaining_composites, 2)
				testing.expect_value(t, state.remaining_frame_depth_composites, 2)
				testing.expect(t, state.restarts_for_stencil)
				testing.expect_value(t, state.next_stencil_id, 1)
			},
			&env,
			1,
		)
		labels := make([dynamic]string, context.temp_allocator)
		for pass in f.gpu.fake.passes {
			append(&labels, pass.label)
		}
		testing.expect_value(t, strings.join(labels[:], " ", context.temp_allocator), c.passes)
		testing.expect_value(t, len(f.gpu.draws), 1 if c.draws && c.failing_begin != "main" else 0)
		if c.failure == "" {
			// The frame's color goes on, and the texture starts transparent.
			begun := f.gpu.begun
			testing.expect_value(t, begun[0].color, f.main.color)
			composite_color := begun[1].color.?
			testing.expect_value(t, composite_color.load, mln_gfx.Load_Op(mln_gfx.Rgba)(mln_gfx.Rgba{}))
			testing.expect(t, composite_color.texture != f.main.color.?.texture)
			resumed := begun[2].color.?
			testing.expect_value(t, resumed.texture, f.main.color.?.texture)
			testing.expect_value(t, resumed.load, mln_gfx.Load_Op(mln_gfx.Rgba)(mln_gfx.Load_Op_Load{}))
			// It composites at its layer's depth.
			testing.expect(t, f.gpu.draws[0].dynamic_.depth_range == {1.0, 1.0})
			compare := recording_gpu_pipelines(&f.gpu, true)[0].state.depth
			testing.expect_value(t, compare, mln_gfx.Depth_State{.Less_Equal, false})
		}
	}
}

// A draw that fails fails the frame alike, and the draws after it go on.
@(test)
port__render__paint_parameters__failed_draws_fail_the_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(t, &f)
	defer fixture_destroy(t, &f)
	gpu := &f.gpu.fake.gpu
	take_failure :: proc(f: ^Fixture) -> string {
		return resources_device_take_failure(&f.context_.device).? or_else ""
	}
	offset := f32(1.0)
	tiles := []Unwrapped_Tile_ID{unwrapped_tile_id_make(0, 0, 0)}
	// Neither the clear nor the mask has a mesh without its buffers.
	f.gpu.failing_writes = true
	clip_masks_update(&f.clip_masks, gpu, &f.context_, false, tiles, projections_of(tiles, offset))
	testing.expect_value(t, take_failure(&f), "Making a clipping mask's mesh failed: out of memory: write")
	testing.expect(t, f.clip_masks.clear == nil)
	testing.expect(t, mln_style.sorted_map_is_empty(&f.clip_masks.meshes))
	f.gpu.failing_writes = false

	group := Draw_Groups_Composited{simple_identity_make(), {0.5, .Normal, false}}
	clip_masks_update(&f.clip_masks, gpu, &f.context_, false, {}, {})
	clip_masks_update(&f.clip_masks, gpu, &f.context_, false, tiles, projections_of(tiles, offset))
	layer_composite_update(
		&f.layer_composite,
		gpu,
		&f.context_,
		{size = TEST_SIZE, sample_count = 1, allow_frame_depth = true},
		{group},
	)
	fake_gpu_fail_builds(&f.gpu.fake, .Pipelines, mln_gfx.Gpu_Error_Invalid("no"))
	Env :: struct {
		t:     ^testing.T,
		f:     ^Fixture,
		tiles: []Unwrapped_Tile_ID,
		group: Simple_Identity,
	}
	env := Env{t, &f, tiles, group.id}
	fixture_pass(
		t,
		&f,
		proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters, env: ^Env) {
			t := env.t
			invalid := draw_error_message("", mln_gfx.Gpu_Error_Invalid("no"))
			paint_parameters_clear_stencil(params, gpu)
			testing.expect_value(
				t,
				take_failure(env.f),
				strings.concatenate({"Clearing the stencil failed", invalid}, context.temp_allocator),
			)
			paint_parameters_render_tile_clipping_masks(params, gpu, env.tiles)
			testing.expect_value(
				t,
				take_failure(env.f),
				strings.concatenate({"Drawing the clipping masks failed", invalid}, context.temp_allocator),
			)
			target := testkit.maybe(paint_parameters_draw_target(params)).?
			depth := mln_gfx.DEPTH_MODE_DISABLED
			layer_composite_draw(params.layer_composite, gpu, target, depth, params.context_, env.group)
			testing.expect_value(
				t,
				take_failure(env.f),
				strings.concatenate({"Compositing a layer failed", invalid}, context.temp_allocator),
			)
			// Without a frame of its own there is nothing to copy.
			testing.expect(t, layer_composite_copy_frame(params.layer_composite, gpu, target, params.context_) == nil)
		},
		&env,
	)
	testing.expect_value(t, len(f.gpu.draws), 0)
	testing.expect_value(t, f.context_.device.stats.num_draw_calls, 0)

	// The projections of a write that failed write again.
	offset_of :: proc(f: ^Fixture) -> f32 {
		bytes_ := fake_gpu_buffer_bytes(&f.gpu.fake, f.clip_masks.projections.?.id)
		return (^mln_gfx.Projection_UBO)(raw_data(bytes_)).depth_offset
	}
	testing.expect_value(t, offset_of(&f), 1.0)
	offset = 2.0
	f.gpu.failing_writes = true
	clip_masks_update(&f.clip_masks, gpu, &f.context_, false, tiles, projections_of(tiles, offset))
	testing.expect(t, take_failure(&f) != "")
	testing.expect_value(t, offset_of(&f), 1.0)
	f.gpu.failing_writes = false
	clip_masks_update(&f.clip_masks, gpu, &f.context_, false, tiles, projections_of(tiles, offset))
	testing.expect_value(t, offset_of(&f), 2.0)

	command: Fixture
	fixture_init(t, &command, stencil_clear = .Command)
	defer fixture_destroy(t, &command, "Clearing the stencil failed: out of memory: clear")
	command.gpu.failing_writes = true
	fixture_pass(t, &command, proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters) {
		paint_parameters_clear_stencil(params, gpu)
	})
}

// The masks' bindings and the composite's go with a buffer they bind: the
// projections', which more tiles outgrow, and the context's global ones.
@(test)
port__render__paint_parameters__bindings_follow_the_buffers_they_bind :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(t, &f)
	defer fixture_destroy(t, &f)
	gpu := &f.gpu.fake.gpu
	Env :: struct {
		tiles: [16]Unwrapped_Tile_ID,
		count: int,
		group: Simple_Identity,
	}
	env: Env
	for &tile, x in env.tiles {
		tile = unwrapped_tile_id_make(4, i64(x), 0)
	}
	group := Draw_Groups_Composited{simple_identity_make(), {0.5, .Normal, false}}
	env.group = group.id
	layer_composite_update(
		&f.layer_composite,
		gpu,
		&f.context_,
		{size = TEST_SIZE, sample_count = 1, allow_frame_depth = true},
		{group},
	)
	draw :: proc(t: ^testing.T, f: ^Fixture, env: ^Env, loc := #caller_location) {
		body := proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters, env: ^Env) {
			paint_parameters_clear_stencil(params, gpu)
			paint_parameters_render_tile_clipping_masks(params, gpu, env.tiles[:env.count])
			target := testkit.maybe(paint_parameters_draw_target(params)).?
			depth := mln_gfx.DEPTH_MODE_DISABLED
			layer_composite_draw(params.layer_composite, gpu, target, depth, params.context_, env.group)
		}
		clip_masks_update(
			&f.clip_masks,
			&f.gpu.fake.gpu,
			&f.context_,
			false,
			env.tiles[:env.count],
			projections_of(env.tiles[:env.count], 0.0, 1.0),
		)
		clear(&f.gpu.draws)
		fixture_pass(t, f, body, env, loc = loc)
		testing.expect_value(t, len(f.gpu.draws), env.count + 2, loc = loc)
	}
	// The buffer that the bindings `id` bind at `binding`.
	buffer_at :: proc(
		f: ^Fixture,
		id: mln_gfx.Bindings_Id,
		binding: mln_gfx.Block_Binding,
	) -> Maybe(mln_gfx.Buffer_Id) {
		for entry in recording_gpu_entries(&f.gpu, id) {
			if e, ok := entry.(mln_gfx.Bind_Group_Entry_Buffer); ok && e.id == mln_gfx.Buffer_Binding(binding) {
				return e.buffer
			}
		}
		return nil
	}

	env.count = 1
	draw(t, &f, &env)
	// The clear's, the mask's, and the group's and the copy's.
	testing.expect_value(t, len(f.gpu.bound), 4)
	draw(t, &f, &env)
	testing.expect_value(t, len(f.gpu.bound), 4)
	env.count = 16
	draw(t, &f, &env)
	testing.expect_value(t, len(f.gpu.bound), 5)
	projections := buffer_at(&f, f.gpu.draws[1].bindings, mln_gfx.PROJECTION_ID)
	testing.expect_value(t, projections, f.clip_masks.projections.?.id)

	global: mln_gfx.Global_Paint_Params_UBO
	draw_context_write_global_uniform_buffer(&f.context_, gpu, 0, &global)
	draw(t, &f, &env)
	testing.expect_value(t, len(f.gpu.bound), 9)
	params := uniform_buffer_array_get(&f.context_.global_uniform_buffers, 0).id
	for drawn in f.gpu.draws {
		testing.expect_value(t, buffer_at(&f, drawn.bindings, 0), params)
	}
	draw(t, &f, &env)
	testing.expect_value(t, len(f.gpu.bound), 9)
}

// The frame's copy covers the whole of what it is copied into, whatever the
// frame's scissor.
@(test)
port__render__paint_parameters__a_frame_presents_its_whole_texture :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(t, &f)
	defer fixture_destroy(t, &f)
	gpu, composite := &f.gpu.fake.gpu, &f.layer_composite
	present := Open_Pass {
		label   = "present",
		color   = f.main.color,
		size    = {48, 32},
		targets = {.Rgba8_Unorm, nil, 1},
	}
	// A frame that drew into its target has nothing to present.
	testing.expect(t, paint_parameters_present_frame(&f.params, gpu, present) == nil)
	testing.expect_value(t, len(f.gpu.begun), 0)
	formats := Frame_Copy_Formats {
		color = .Rgba8_Unorm,
	}
	layer_composite_update(
		composite,
		gpu,
		&f.context_,
		{size = TEST_SIZE, formats = formats, copy_for_alpha = true, sample_count = 1, allow_frame_depth = true},
		{},
	)
	f.params.frame_scissor = {1, 2, 3, 4}
	f.params.pass_state.scissor_rect = f.params.frame_scissor
	testing.expect(t, paint_parameters_present_frame(&f.params, gpu, present) == nil)
	testing.expect_value(t, len(f.gpu.draws), 1)
	testing.expect_value(t, f.gpu.draws[0].dynamic_.scissor, mln_gfx.Scissor{0, 0, 48, 32})
	key := recording_gpu_pipelines(&f.gpu, true)[0]
	testing.expect_value(t, key.targets, present.targets)
	testing.expect_value(t, key.state.blend, mln_gfx.Blend_Function(mln_gfx.Blend_Function_Replace{}))
	// The pass that was open ends first; where that fails, none begins.
	f.gpu.ends = 0
	testing.expect(t, paint_parameters_present_frame(&f.params, gpu, present) != nil)
	testing.expect_value(t, len(f.gpu.begun), 1)
	testing.expect(t, f.params.pass_state.open_pass == nil)
}

// What drew with the frame's depth tested it as it drew: it composites without
// testing it again, and the frame's stencil values go on.
@(test)
port__render__paint_parameters__a_group_with_the_frames_depth_composites_without_testing_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(t, &f)
	defer fixture_destroy(t, &f)
	group := simple_identity_make()
	composites := []Draw_Groups_Composited{{group, {0.5, .Normal, true}}}
	layer_composite_update(
		&f.layer_composite,
		&f.gpu.fake.gpu,
		&f.context_,
		{size = TEST_SIZE, sample_count = 1, allow_frame_depth = true},
		composites,
	)
	env := Composite_Env{t, group}
	body := proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters, env: ^Composite_Env) {
		params.pass_state.next_stencil_id = 9
		begin_and_end_composited(gpu, params, env)
		testing.expect_value(env.t, params.pass_state.next_stencil_id, 9)
	}
	fixture_pass(t, &f, body, &env, 1, 1)
	testing.expect_value(t, len(f.gpu.draws), 1)
	testing.expect(t, f.gpu.draws[0].dynamic_.depth_range == {0.0, 1.0})
	compare := recording_gpu_pipelines(&f.gpu, true)[0].state.depth
	testing.expect_value(t, compare, mln_gfx.Depth_State{.Always, false})
}

// A backend that clears the stencil with a new pass restarts a composite's where
// its group can use up the stencil's values.
@(test)
port__render__paint_parameters__a_composite_restarts_where_its_group_can_clear :: proc(t: ^testing.T) {
	testkit.begin(t)
	for restarts in ([2]bool{false, true}) {
		f: Fixture
		fixture_init(t, &f, stencil_clear = .New_Pass)
		defer fixture_destroy(t, &f)
		Env :: struct {
			t:        ^testing.T,
			group:    Simple_Identity,
			restarts: bool,
		}
		env := Env{t, simple_identity_make(), restarts}
		composites := []Draw_Groups_Composited{{env.group, {0.5, .Normal, false}}}
		layer_composite_update(
			&f.layer_composite,
			&f.gpu.fake.gpu,
			&f.context_,
			{size = TEST_SIZE, sample_count = 1, allow_frame_depth = true},
			composites,
		)
		fixture_pass(t, &f, proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters, env: ^Env) {
				composited := paint_parameters_begin_composited(params, gpu, env.group, env.restarts).?
				testing.expect_value(env.t, params.pass_state.restarts_for_stencil, env.restarts)
				paint_parameters_end_composited(params, gpu, composited)
			}, &env, 1)
		expected := mln_gfx.Store_Op.Store if restarts else .Discard
		expect_stores(t, f.gpu.fake.passes[1].depth_stencil.?, expected, .Discard)
	}
}

@(test)
port__render__layer_composite__blends_that_no_function_expresses_read_the_backdrop :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, composite_of(1.0, .Normal) == nil)
	testing.expect_value(t, composite_of(0.5, .Normal), Maybe(Composite)(Composite{0.5, .Normal, false}))
	testing.expect_value(t, composite_of(1.0, .Screen), Maybe(Composite)(Composite{1.0, .Screen, false}))

	// The values the shader compares with.
	modes := [mln_style.Layer_Blend_Type]i32 {
		.Normal       = 0,
		.Multiply     = 1,
		.Color        = 3,
		.Luminosity   = 4,
		.Plus_Lighter = 0,
		.Screen       = 0,
		.Overlay      = 2,
		.Difference   = 6,
		.Exclusion    = 7,
		.Soft_Light   = 10,
		.Hard_Light   = 5,
		.Darken       = 8,
		.Lighten      = 9,
		.Color_Dodge  = 11,
		.Color_Burn   = 12,
		.Hue          = 13,
		.Saturation   = 14,
	}
	f: Fixture
	fixture_init(t, &f)
	defer fixture_destroy(t, &f)
	gpu, composite := &f.gpu.fake.gpu, &f.layer_composite
	groups: [len(mln_style.Layer_Blend_Type)]Draw_Groups_Composited
	for &group, i in groups {
		group = {simple_identity_make(), {f32(i) / 32.0, mln_style.Layer_Blend_Type(i), false}}
	}
	formats := Frame_Copy_Formats {
		color = .Rgba16_Float,
	}
	stride := support.next_multiple_of(16, int(f.context_.caps.buffer_offset_alignment))
	// The opacity and the blend of a slot, and its place in the buffer.
	slot_of :: proc(f: ^Fixture, stride, slot: int) -> Layer_Composite_UBO {
		bytes_ := fake_gpu_buffer_bytes(&f.gpu.fake, f.layer_composite.uniforms.?.id)
		return (^Layer_Composite_UBO)(raw_data(bytes_[slot * stride:]))^
	}

	layer_composite_update(
		composite,
		gpu,
		&f.context_,
		{size = TEST_SIZE, formats = formats, sample_count = 1, allow_frame_depth = true},
		groups[:],
	)
	for group, i in groups {
		blend := group.composite.blend
		reads := modes[blend] != 0
		testing.expect_value(t, reads_backdrop(blend), reads)
		testing.expect_value(t, slot_of(&f, stride, i), Layer_Composite_UBO{f32(i) / 32.0, modes[blend], 0, 0})
		pass, ok := layer_composite_backdrop_pass(composite, group.id)
		testing.expect_value(t, ok, reads)
		testing.expect_value(t, testkit.maybe(layer_composite_frame_texture_for(composite, {group})) != nil, reads)
		if ok {
			testing.expect_value(t, pass.targets, mln_gfx.Target_Formats{.Rgba16_Float, nil, 1})
			testing.expect_value(t, pass.size, TEST_SIZE)
			texture := (&(&composite.frame.?).backdrop.?).texture
			testing.expect_value(t, pass.color.?.texture, texture.id)
		}
	}
	// The copy's, after them.
	testing.expect_value(t, slot_of(&f, stride, len(groups)), Layer_Composite_UBO{1.0, 0, 0, 0})
	testing.expect_value(t, len(composite.bytes), (len(groups) + 1) * stride)
	testing.expect(t, testkit.maybe(layer_composite_backdrop_pass(composite, simple_identity_make())) == nil)

	// Without a frame to copy they blend as `normal`.
	layer_composite_update(
		composite,
		gpu,
		&f.context_,
		{size = TEST_SIZE, sample_count = 1, allow_frame_depth = true},
		groups[:],
	)
	testing.expect(t, layer_composite_frame_texture(composite) == nil)
	for group, i in groups {
		testing.expect_value(t, slot_of(&f, stride, i), Layer_Composite_UBO{f32(i) / 32.0, 0, 0, 0})
		blend := composite.groups[i].composite.blend
		testing.expect_value(t, blend, group.composite.blend if modes[group.composite.blend] == 0 else .Normal)
	}
}

// A composite makes what it draws into once for a size, its formats and what
// its groups need.
@(test)
port__render__layer_composite__textures_stay_while_the_frame_needs_them :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(t, &f)
	defer fixture_destroy(t, &f)
	gpu, composite := &f.gpu.fake.gpu, &f.layer_composite
	stats := &f.context_.device.stats
	with_frame := Draw_Groups_Composited{simple_identity_make(), {0.5, .Normal, true}}
	own := Draw_Groups_Composited{simple_identity_make(), {0.5, .Normal, false}}
	shaded := Draw_Groups_Composited{simple_identity_make(), {0.5, .Multiply, false}}
	formats := Maybe(Frame_Copy_Formats)(Frame_Copy_Formats{color = .Rgba16_Float})
	texel_counts := u64(64 * 64)
	update :: proc(
		f: ^Fixture,
		size: mln_gfx.Size,
		formats: Maybe(Frame_Copy_Formats),
		alpha: bool,
		groups: []Draw_Groups_Composited,
	) {
		layer_composite_update(
			&f.layer_composite,
			&f.gpu.fake.gpu,
			&f.context_,
			{size = size, formats = formats, copy_for_alpha = alpha, sample_count = 1, allow_frame_depth = true},
			groups,
		)
	}

	// A group that draws with the frame's depth needs none of the texture's.
	update(&f, TEST_SIZE, formats, false, {with_frame})
	testing.expect_value(t, layer_composite_bytes(composite), 4 * texel_counts)
	testing.expect_value(t, stats.num_created_textures, 1)
	testing.expect(t, layer_composite_composites(composite, with_frame.id))
	testing.expect(t, !layer_composite_composites(composite, own.id))
	testing.expect(t, layer_composite_draws_with_frame_depth(composite, with_frame.id))
	frame_targets := mln_gfx.Target_Formats{.Rgba16_Float, .Depth32_Float, 1}
	testing.expect_value(
		t,
		layer_composite_group_targets(composite, with_frame.id, frame_targets),
		mln_gfx.Target_Formats{.Rgba8_Unorm, .Depth32_Float, 1},
	)
	pass := testkit.maybe(layer_composite_pass(composite, with_frame.id, &f.main)).?
	expect_loads(t, pass.depth_stencil.?, mln_gfx.Load_Op_Load{}, mln_gfx.Load_Op_Load{})
	expect_stores(t, pass.depth_stencil.?, .Store, .Store)
	testing.expect_value(t, pass.depth_stencil.?.texture, f.main.depth_stencil.?.texture)
	testing.expect_value(t, pass.targets, TARGETS)
	other := f.main
	other.targets = frame_targets
	pass = testkit.maybe(layer_composite_pass(composite, with_frame.id, &other)).?
	testing.expect_value(t, pass.targets.depth_stencil, frame_targets.depth_stencil)
	other.depth_stencil = nil
	pass = testkit.maybe(layer_composite_pass(composite, with_frame.id, &other)).?
	testing.expect(t, pass.depth_stencil == nil)

	update(&f, TEST_SIZE, formats, false, {with_frame, own})
	testing.expect_value(t, layer_composite_bytes(composite), 8 * texel_counts)
	testing.expect_value(t, stats.num_created_textures, 1)
	testing.expect(t, !layer_composite_draws_with_frame_depth(composite, own.id))
	testing.expect_value(t, layer_composite_group_targets(composite, own.id, frame_targets), TARGETS)
	pass = testkit.maybe(layer_composite_pass(composite, own.id, &f.main)).?
	expect_loads(t, pass.depth_stencil.?, f32(1.0), u32(0))
	expect_stores(t, pass.depth_stencil.?, .Discard, .Discard)
	testing.expect_value(t, pass.color.?.load, mln_gfx.Load_Op(mln_gfx.Rgba)(mln_gfx.Rgba{}))
	update(&f, TEST_SIZE, formats, false, {own})
	testing.expect_value(t, stats.num_created_textures, 1)

	// A copy of the frame for its alpha has no backdrop; a shader blend's does.
	update(&f, TEST_SIZE, formats, true, {own})
	testing.expect_value(t, layer_composite_bytes(composite), (8 + 8) * texel_counts)
	testing.expect_value(t, stats.num_created_textures, 2)
	testing.expect(t, testkit.maybe(layer_composite_frame_texture_for(composite, {own})) == nil)
	testing.expect(t, layer_composite_frame_depth_stencil(composite) == nil)
	update(&f, TEST_SIZE, formats, true, {shaded})
	testing.expect_value(t, layer_composite_bytes(composite), (8 + 16) * texel_counts)
	testing.expect_value(t, stats.num_created_textures, 4)
	update(&f, TEST_SIZE, formats, false, {shaded})
	testing.expect_value(t, stats.num_created_textures, 4)
	formats = Frame_Copy_Formats{.Rgba16_Float, .Depth24_Plus_Stencil8}
	update(&f, TEST_SIZE, formats, false, {shaded})
	testing.expect_value(t, layer_composite_bytes(composite), (8 + 16 + 4) * texel_counts)
	testing.expect_value(t, stats.num_created_textures, 6)
	testing.expect(t, layer_composite_frame_depth_stencil(composite) != nil)

	// Another size makes them all again.
	update(&f, {32, 64}, formats, false, {shaded})
	testing.expect_value(t, layer_composite_bytes(composite), (8 + 16 + 4) * texel_counts / 2)
	testing.expect_value(t, stats.num_created_textures, 9)
	// The frame's alpha alone needs no target, whose place the frame takes.
	update(&f, {32, 64}, formats, true, {})
	testing.expect_value(t, layer_composite_bytes(composite), (8 + 4) * texel_counts / 2)
	testing.expect(t, composite.target == nil)
	draw_context_destroy_released(&f.context_, gpu)
	testing.expect_value(t, stats.num_active_textures, 1)
	// The quad's two buffers, the uniforms and the projection.
	testing.expect_value(t, stats.num_buffers, 4)
	update(&f, {32, 0}, formats, true, {shaded})
	testing.expect_value(t, layer_composite_bytes(composite), 0)
	testing.expect(t, !layer_composite_composites(composite, shaded.id))
	draw_context_destroy_released(&f.context_, gpu)
	testing.expect_value(t, stats.num_active_textures, 0)
	testing.expect_value(t, stats.num_buffers, 2)

	// A texture that can't be made leaves nothing to draw into, nor what was
	// made for another size.
	update(&f, {32, 64}, formats, false, {shaded})
	testing.expect(t, layer_composite_composites(composite, shaded.id))
	f.gpu.fake.next_texture_creation_error = mln_gfx.Gpu_Error_Out_Of_Memory("texture")
	update(&f, TEST_SIZE, formats, false, {shaded})
	testing.expect(t, !layer_composite_composites(composite, shaded.id))
	testing.expect_value(t, layer_composite_bytes(composite), 0)
	failure := resources_device_take_failure(&f.context_.device)
	testing.expect_value(
		t,
		failure,
		Maybe(string)("Making the layer composite's textures failed: out of memory: texture"),
	)
	update(&f, TEST_SIZE, formats, false, {shaded})
	testing.expect(t, layer_composite_composites(composite, shaded.id))
}

// Each slot binds its uniforms and its textures, once while they stay, and a
// composite draws with the pipeline that compiled for it.
@(test)
port__render__layer_composite__slots_bind_their_uniforms_and_textures :: proc(t: ^testing.T) {
	testkit.begin(t)
	f: Fixture
	fixture_init(t, &f)
	defer fixture_destroy(t, &f)
	gpu, composite := &f.gpu.fake.gpu, &f.layer_composite
	groups := [?]Draw_Groups_Composited {
		{simple_identity_make(), {0.5, .Normal, false}},
		{simple_identity_make(), {0.5, .Screen, true}},
		{simple_identity_make(), {0.5, .Plus_Lighter, false}},
		{simple_identity_make(), {0.5, .Hue, false}},
	}
	formats := Frame_Copy_Formats {
		color = .Rgba8_Unorm,
	}
	layer_composite_update(
		composite,
		gpu,
		&f.context_,
		{size = TEST_SIZE, formats = formats, sample_count = 1, allow_frame_depth = true},
		groups[:],
	)

	jobs := make([dynamic]mln_gfx.Compile_Job)
	defer delete(jobs)

	for group in groups {
		layer_composite_prepare_pipeline(composite, gpu, &f.context_, group.id, TARGETS, true, &jobs)
	}
	layer_composite_prepare_pipeline(composite, gpu, &f.context_, groups[0].id, TARGETS, false, &jobs)
	layer_composite_prepare_pipeline(composite, gpu, &f.context_, simple_identity_make(), TARGETS, true, &jobs)
	layer_composite_prepare_copy_pipeline(composite, gpu, &f.context_, &jobs)
	run_compile_jobs(&jobs)
	prepared := recording_gpu_pipelines(&f.gpu, false)
	testing.expect_value(t, len(prepared), 6)
	add :: proc(dst: mln_gfx.Color_Blend_Factor_Type) -> mln_gfx.Blend_Function {
		return mln_gfx.Blend_Function_Add{.One, dst}
	}
	replace := mln_gfx.Blend_Function(mln_gfx.Blend_Function_Replace{})
	layer_depth, no_depth := mln_gfx.Depth_State{.Less_Equal, false}, mln_gfx.Depth_State{.Always, false}
	States :: struct {
		blend:   mln_gfx.Blend_Function,
		depth:   mln_gfx.Depth_State,
		targets: mln_gfx.Target_Formats,
	}
	color_alone := mln_gfx.Target_Formats{.Rgba8_Unorm, nil, 1}
	states := [?]States {
		{add(.One_Minus_Src_Alpha), layer_depth, TARGETS},
		{add(.One_Minus_Src_Color), no_depth, TARGETS},
		{add(.One), layer_depth, TARGETS},
		{replace, layer_depth, TARGETS},
		{add(.One_Minus_Src_Alpha), no_depth, TARGETS},
		{replace, no_depth, color_alone},
	}
	for key, i in prepared[:min(len(prepared), len(states))] {
		testing.expect_value(t, States{key.state.blend, key.state.depth, key.targets}, states[i])
		testing.expect_value(t, key.state.color_mask, mln_gfx.Mask{true, true, true, true})
		testing.expect(t, !key.state.cull.enabled)
		stencil := key.state.stencil
		testing.expect(t, mln_gfx.stencil_state_is_disabled(&stencil))
	}

	Env :: struct {
		t:      ^testing.T,
		groups: []Draw_Groups_Composited,
	}
	env := Env{t, groups[:]}
	body := proc(gpu: ^mln_gfx.Gpu, params: ^Paint_Parameters, env: ^Env) {
		params.pass_state.depth_layout = {0.5, 0.0078125, 0.0}
		target := testkit.maybe(paint_parameters_draw_target(params)).?
		target.scissor = {1, 2, 3, 4}
		for group in env.groups {
			depth := mln_gfx.DEPTH_MODE_DISABLED
			if !group.composite.frame_depth {
				depth = paint_parameters_depth_mode_for_sublayer(params, .L0, .Read_Only)
			}
			layer_composite_draw(params.layer_composite, gpu, target, depth, params.context_, group.id)
		}
		// One that the frame doesn't composite draws nothing.
		layer_composite_draw(
			params.layer_composite,
			gpu,
			target,
			mln_gfx.DEPTH_MODE_DISABLED,
			params.context_,
			simple_identity_make(),
		)
	}
	fixture_pass(t, &f, body, &env)
	made := recording_gpu_pipelines(&f.gpu, true)
	testing.expect_value(t, len(made), 4)
	for &key, i in made[:min(len(made), 4)] {
		testing.expect(t, mln_gfx.pipeline_key_equal(&key, &prepared[i]))
	}

	// Four groups' and the copy's.
	testing.expect_value(t, len(f.gpu.bound), 5)
	testing.expect_value(t, len(f.gpu.draws), 4)
	stride := u64(support.next_multiple_of(16, int(f.context_.caps.buffer_offset_alignment)))
	frame := &composite.frame.?
	layer_texture := (&composite.target.?).color.texture.id
	frame_texture := frame.frame.texture.id
	backdrop_texture := (&frame.backdrop.?).texture.id
	testing.expect(t, layer_texture != frame_texture && frame_texture != backdrop_texture)
	for bound, slot in f.gpu.bound {
		image, backdrop := layer_texture, backdrop_texture
		if slot == len(groups) {
			image, backdrop = frame_texture, frame_texture
		} else {
			draw := f.gpu.draws[slot]
			testing.expect_value(t, draw.bindings, bound.id)
			testing.expect_value(t, draw.index_count, 6)
			testing.expect_value(t, draw.instance_count, 1)
			depth := f32(0.5 + 3 * 0.0078125)
			testing.expect_value(
				t,
				draw.dynamic_,
				mln_gfx.Dynamic_State {
					depth_range = {0.0, 1.0} if groups[slot].composite.frame_depth else {depth, depth},
					scissor = {1, 2, 3, 4},
					line_width = 1.0,
				},
			)
		}
		props, projection: mln_gfx.Bind_Group_Entry_Buffer
		textures: [2]mln_gfx.Texture_Id
		for entry in recording_gpu_entries(&f.gpu, bound.id) {
			switch e in entry {
			case mln_gfx.Bind_Group_Entry_Buffer:
				if e.id == mln_gfx.Buffer_Binding(LAYER_COMPOSITE_PROPS_ID) do props = e
				if e.id == mln_gfx.Buffer_Binding(mln_gfx.PROJECTION_ID) do projection = e
			case mln_gfx.Bind_Group_Entry_Texture:
				textures[int(e.slot)] = e.texture
			}
		}
		testing.expect_value(
			t,
			props,
			mln_gfx.Bind_Group_Entry_Buffer{LAYER_COMPOSITE_PROPS_ID, composite.uniforms.?.id, u64(slot) * stride, 16},
		)
		testing.expect_value(
			t,
			projection,
			mln_gfx.Bind_Group_Entry_Buffer {
				mln_gfx.PROJECTION_ID,
				composite.projection.?.id,
				0,
				u64(size_of(mln_gfx.Projection_UBO)),
			},
		)
		testing.expect_value(t, textures, [2]mln_gfx.Texture_Id{image, backdrop})
	}

	// The bindings stay while what they bind does.
	layer_composite_update(
		composite,
		gpu,
		&f.context_,
		{size = TEST_SIZE, formats = formats, sample_count = 1, allow_frame_depth = true},
		groups[:],
	)
	fixture_pass(t, &f, body, &env)
	testing.expect_value(t, len(f.gpu.bound), 5)
	testing.expect_value(t, len(f.gpu.draws), 8)
	testing.expect_value(t, f.gpu.draws[7].bindings, f.gpu.draws[3].bindings)
	testing.expect_value(t, f.gpu.draws[7].geometry, f.gpu.draws[0].geometry)
	// Fewer groups move the copy's slot.
	layer_composite_update(
		composite,
		gpu,
		&f.context_,
		{size = TEST_SIZE, formats = formats, sample_count = 1, allow_frame_depth = true},
		groups[1:],
	)
	fixture_pass(t, &f, body, &env)
	testing.expect_value(t, len(f.gpu.bound), 9)
	testing.expect_value(t, len(f.gpu.draws), 11)
	// Without a frame to copy the backdrop is the layer.
	layer_composite_update(
		composite,
		gpu,
		&f.context_,
		{size = TEST_SIZE, sample_count = 1, allow_frame_depth = true},
		groups[:1],
	)
	fixture_pass(t, &f, body, &env)
	textures: [2]mln_gfx.Texture_Id
	for entry in f.gpu.bound[len(f.gpu.bound) - 2].entries {
		if e, ok := entry.(mln_gfx.Bind_Group_Entry_Texture); ok {
			textures[int(e.slot)] = e.texture
		}
	}
	layer_texture = (&composite.target.?).color.texture.id
	testing.expect_value(t, textures, [2]mln_gfx.Texture_Id{layer_texture, layer_texture})
}
