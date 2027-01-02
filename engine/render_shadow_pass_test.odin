#+test
#+private file
package mln_engine

import "core:fmt"
import "core:strings"
import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// Free the view with `view_destroy`.
test_view :: proc(width, height: u32) -> (view: View, proj: matrix[4, 4]f64) {
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	_ = transform_resize(&transform, {width, height})
	center, err := mln_style.lat_lng_make(0.0, 0.0)
	fmt.assertf(err == nil, "0, 0 is no location")
	transform_jump_to(&transform, &{center = center, zoom = 16.0, pitch = 45.0})
	view = view_clone(&transform.state.view)
	proj = view_projection_matrix_with(&view, view_horizon_near_z(&view), false)
	return view, proj
}

// Free the light with `mln_style.light_properties_destroy`.
eval_light :: proc(intensity, shadow_intensity: f32) -> Evaluated_Light {
	light := mln_style.Light{}
	light.properties.anchor.value = mln_style.Light_Anchor_Type.Map
	light.properties.position.value = mln_style.position_make({1.5, 250.0, 50.0})
	light.properties.intensity.value = intensity
	light.properties.shadow_intensity.value = shadow_intensity
	render_light := render_light_make(support.arc_create(light, mln_style.light_destroy))
	defer render_light_destroy(&render_light)
	parameters := mln_style.property_evaluation_parameters_make(16.0)
	defer mln_style.property_evaluation_parameters_destroy(&parameters)
	render_light_evaluate(&render_light, &parameters)
	return mln_style.light_properties_clone(&render_light.evaluated)
}

@(test)
render__shadow__pass__tests__shadow_pass_allocates_nothing_when_disabled_or_zero_intensity :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	context_ := draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
	defer draw_context_destroy(&context_)
	pass: Shadow_Pass
	defer shadow_pass_destroy(&pass)
	view, proj := test_view(1024, 1024)
	defer view_destroy(&view)
	size := mln_gfx.Size{1024, 1024}

	{
		// shadow-intensity == 0
		light := eval_light(0.5, 0.0)
		defer mln_style.light_properties_destroy(&light)
		testing.expect(
			t,
			shadow_pass_update(&pass, &context_, &view, &light, &proj, size, nil, {0.0, 30.0}, true, true) == nil,
		)
		testing.expect(t, testkit.maybe(shadow_pass_targets(&pass)) == nil)
		testing.expect(t, testkit.maybe(shadow_pass_pass(&pass, &gpu.gpu, &context_)) == nil)
	}

	{
		// light.intensity == 0
		light := eval_light(0.0, 1.0)
		defer mln_style.light_properties_destroy(&light)
		testing.expect(
			t,
			shadow_pass_update(&pass, &context_, &view, &light, &proj, size, nil, {0.0, 30.0}, true, true) == nil,
		)
		testing.expect(t, testkit.maybe(shadow_pass_pass(&pass, &gpu.gpu, &context_)) == nil)
	}

	{
		// No caster layer (`enabled == false`)
		light := eval_light(0.6, 1.0)
		defer mln_style.light_properties_destroy(&light)
		testing.expect(
			t,
			shadow_pass_update(&pass, &context_, &view, &light, &proj, size, nil, {0.0, 30.0}, false, false) == nil,
		)
		testing.expect(t, testkit.maybe(shadow_pass_pass(&pass, &gpu.gpu, &context_)) == nil)
	}

	draw_context_tear_down(&context_, &gpu.gpu)
}

@(test)
render__shadow__pass__tests__shadow_pass_allocates_depth16_and_releases_when_disabled :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	context_ := draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
	defer draw_context_destroy(&context_)
	pass: Shadow_Pass
	defer shadow_pass_destroy(&pass)
	light := eval_light(0.6, 1.0)
	defer mln_style.light_properties_destroy(&light)

	// Small viewport -> 1024 + 512 cascaded atlas
	view_sm, proj_sm := test_view(256, 256)
	defer view_destroy(&view_sm)
	frame_sm := shadow_pass_update(
		&pass,
		&context_,
		&view_sm,
		&light,
		&proj_sm,
		{256, 256},
		nil,
		{0.0, 30.0},
		true,
		true,
	)
	if !testing.expect(t, frame_sm != nil, "active shadow") {
		return
	}
	testing.expect_value(t, frame_sm.fit.params.texel_size, f32(1.0) / f32(SMALL_MAP_SIZE))
	open, began := shadow_pass_pass(&pass, &gpu.gpu, &context_)
	testing.expect(t, began, "shadow pass")
	testing.expect_value(t, open.size, {SMALL_MAP_SIZE * 3 / 2, SMALL_MAP_SIZE})
	testing.expect_value(
		t,
		open.targets,
		mln_gfx.Target_Formats{color = nil, depth_stencil = mln_gfx.Texture_Format.Depth16_Unorm, sample_count = 1},
	)

	// Narrow high-density screen -> compact 1536 + 768 atlas
	phone, proj_phone := test_view(390, 844)
	defer view_destroy(&phone)
	frame_phone := shadow_pass_update(
		&pass,
		&context_,
		&phone,
		&light,
		&proj_phone,
		{1170, 2532},
		nil,
		{0.0, 30.0},
		true,
		true,
	)
	defer support.arc_release(frame_phone)
	open, began = shadow_pass_pass(&pass, &gpu.gpu, &context_)
	testing.expect(t, began, "shadow pass")
	testing.expect_value(t, open.size, {COMPACT_MAP_SIZE * 3 / 2, COMPACT_MAP_SIZE})

	// Full viewport -> 2048 + 1024 cascaded atlas
	view_lg, proj_lg := test_view(1024, 768)
	defer view_destroy(&view_lg)
	frame_lg := shadow_pass_update(
		&pass,
		&context_,
		&view_lg,
		&light,
		&proj_lg,
		{1024, 768},
		nil,
		{0.0, 30.0},
		true,
		true,
	)
	if !testing.expect(t, frame_lg != nil, "active shadow") {
		return
	}
	testing.expect_value(t, frame_lg.fit.params.texel_size, f32(1.0) / f32(DEFAULT_MAP_SIZE))
	open, began = shadow_pass_pass(&pass, &gpu.gpu, &context_)
	testing.expect(t, began, "shadow pass")
	testing.expect_value(t, open.size, {DEFAULT_MAP_SIZE * 3 / 2, DEFAULT_MAP_SIZE})

	// Disabling releases the texture and bumps epoch
	prev_epoch := frame_lg.epoch
	support.arc_release(frame_sm)
	support.arc_release(frame_lg)
	off := eval_light(0.6, 0.0)
	defer mln_style.light_properties_destroy(&off)
	testing.expect(
		t,
		shadow_pass_update(&pass, &context_, &view_lg, &off, &proj_lg, {1024, 768}, nil, {0.0, 30.0}, true, true) ==
		nil,
	)
	testing.expect(t, testkit.maybe(shadow_pass_targets(&pass)) == nil)
	testing.expect(t, pass.texture == nil)
	testing.expect(t, pass.epoch > prev_epoch)

	draw_context_tear_down(&context_, &gpu.gpu)
}

// The epoch counts the changes of the map and of the fit, and no frame that
// changes neither.
@(test)
port__render__shadow__pass__the_epoch_follows_the_map_and_the_fit :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	caps := mln_gfx.gpu_caps(&gpu.gpu)^
	context_ := draw_context_make(caps)
	defer draw_context_destroy(&context_)
	pass: Shadow_Pass
	defer shadow_pass_destroy(&pass)
	light := sunlight()
	view, proj := test_view(1024, 1024)
	defer view_destroy(&view)

	// The size of the target, the height of the content, whether a layer casts
	// shadows, then the epoch and the size of the map.
	Case :: struct {
		width, height: u32,
		high:          f64,
		enabled:       bool,
		epoch:         u64,
		map_size:      u32,
	}
	cases := [8]Case {
		{1024, 1024, 30.0, true, 1, DEFAULT_MAP_SIZE},
		{1024, 1024, 30.0, true, 1, DEFAULT_MAP_SIZE},
		{1024, 1024, 90.0, true, 2, DEFAULT_MAP_SIZE},
		{512, 513, 90.0, true, 2, DEFAULT_MAP_SIZE},
		{512, 512, 90.0, true, 3, SMALL_MAP_SIZE},
		{1024, 1024, 90.0, false, 4, 0},
		{1024, 1024, 90.0, false, 4, 0},
		{1024, 1024, 90.0, true, 5, DEFAULT_MAP_SIZE},
	}
	for test_case, index in cases {
		shadow := shadow_pass_update(
			&pass,
			&context_,
			&view,
			&light,
			&proj,
			{test_case.width, test_case.height},
			nil,
			{0.0, test_case.high},
			test_case.enabled,
			test_case.enabled,
		)
		defer support.arc_release(shadow)
		testing.expectf(t, (shadow != nil) == test_case.enabled, "case %d", index)
		testing.expectf(t, pass.epoch == test_case.epoch, "case %d: epoch %d", index, pass.epoch)
		if shadow != nil {
			testing.expectf(t, shadow.epoch == test_case.epoch, "case %d", index)
			map_ := draw_context_texture(&context_, &shadow.map_)
			testing.expect_value(t, map_.size, {test_case.map_size * 3 / 2, test_case.map_size})
			testing.expect_value(t, map_.format, mln_gfx.Texture_Format.Depth16_Unorm)
			testing.expect(t, map_.render_target)
			sampler := mln_gfx.SAMPLER_STATE_DEFAULT
			sampler.filter = .Linear
			sampler.compare = mln_gfx.Compare_Function.Less_Equal
			testing.expect_value(t, map_.sampler.filter, sampler.filter)
			testing.expect(t, map_.sampler == sampler)
		}
	}
	shadow_pass_clear(&pass)
	draw_context_tear_down(&context_, &gpu.gpu)
	testing.expect_value(t, fake_gpu_live(&gpu), 0)
}

// The map is as small as a backend asks for, and a frame whose map can't be
// made draws none.
@(test)
port__render__shadow__pass__the_map_fits_the_backend :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	light := sunlight()
	view, proj := test_view(1024, 1024)
	defer view_destroy(&view)
	size := mln_gfx.Size{1024, 1024}
	// The widest texture of each has room for the far cascade or not.
	for expected, index in ([4]mln_gfx.Size{{SMALL_MAP_SIZE * 3 / 2, SMALL_MAP_SIZE}, {SMALL_MAP_SIZE * 3 / 2, SMALL_MAP_SIZE}, {SMALL_MAP_SIZE, SMALL_MAP_SIZE}, {512, 512}}) {
		caps := mln_gfx.gpu_caps(&gpu.gpu)^
		caps.cpu_rasterizer = index == 0
		widest := [4]u32{8192, DEFAULT_MAP_SIZE, 1200, 512}
		caps.max_texture_size = widest[index]
		context_ := draw_context_make(caps)
		defer draw_context_destroy(&context_)
		pass: Shadow_Pass
		defer shadow_pass_destroy(&pass)
		shadow := shadow_pass_update(&pass, &context_, &view, &light, &proj, size, nil, {0.0, 30.0}, true, true)
		if !testing.expect(t, shadow != nil) {
			return
		}
		defer support.arc_release(shadow)
		testing.expect_value(t, shadow.fit.params.texel_size, 1.0 / f32(expected.height))

		gpu.next_texture_creation_error = mln_gfx.Gpu_Error_Out_Of_Memory("no room")
		testing.expect(t, testkit.maybe(shadow_pass_pass(&pass, &gpu.gpu, &context_)) == nil)
		failure, _ := resources_device_take_failure(&context_.device).?
		error_text := strings.builder_make(context.temp_allocator)
		mln_gfx.gpu_error_format(&error_text, mln_gfx.Gpu_Error_Out_Of_Memory("no room"))
		testing.expect_value(
			t,
			failure,
			fmt.tprintf("Making the shadow map failed: %s", strings.to_string(error_text)),
		)

		open, began := shadow_pass_pass(&pass, &gpu.gpu, &context_)
		testing.expect(t, began)
		testing.expect_value(t, open.label, "shadow map")
		testing.expect_value(t, open.size, expected)
		testing.expect(t, open.color == nil)
		attachment, ok := open.depth_stencil.?
		testing.expect(t, ok && attachment == mln_gfx.depth_stencil_attachment_cleared(attachment.texture, .Store))
		draw_context_tear_down(&context_, &gpu.gpu)
	}
}

// The tests from here on are of what the ground's shadow pass, the globe's
// depth pass and the sky's pass keep between frames and give up on every path.

// A pitched 1024 by 768 view of 0°, 0° at zoom 4. Takes ownership of
// `projection`; free the view with `view_destroy`.
pitched_view :: proc(projection: View_Projection) -> View {
	params := view_params_make()
	params.size = {1024, 768}
	params.projection = projection
	params.pose.scale = zoom_scale(4.0)
	params.pose.pitch = 0.5
	return view_make(params)
}

// A view that shows the horizon and, on the globe, the atmosphere from within a
// few of its heights, so that both the sky and the atmosphere draw.
sky_view :: proc(projection: View_Projection) -> View {
	params := view_params_make()
	params.size = {1024, 768}
	params.projection = projection
	params.pose.scale = zoom_scale(6.0)
	params.pose.pitch = 1.3
	return view_make(params)
}

sunlight :: proc() -> Evaluated_Light {
	return {
		anchor = mln_style.Light_Anchor_Type.Map,
		position = mln_style.position_make({1.5, 210.0, 30.0}),
		intensity = f32(0.5),
		shadow_intensity = f32(1.0),
	}
}

// The mesh cache of either pass drops what it evicts.
@(test)
port__render__globe__depth_pass__eviction_drops_the_meshes :: proc(t: ^testing.T) {
	testkit.begin(t)
	meshes := mln_style.sorted_map_make(
		Depth_Pass_Mesh_Key,
		Evict_Meshes_Mesh(string),
		nil,
		proc(mesh: ^Evict_Meshes_Mesh(string)) {delete(mesh.mesh)},
		depth_pass_mesh_key_cmp,
	)
	defer mln_style.sorted_map_destroy(&meshes)
	for index in 0 ..< MAX_MESHES + 3 {
		mln_style.sorted_map_insert(
			&meshes,
			Depth_Pass_Mesh_Key{0, index & 1 != 0, false} if index < 2 else {u8(index), false, false},
			Evict_Meshes_Mesh(string){strings.clone("a mesh"), u64(index)},
		)
	}
	evict_meshes(&meshes, MAX_MESHES + 3)
	testing.expect_value(t, mln_style.sorted_map_len(&meshes), MAX_MESHES)
	testing.expect_value(t, mln_style.sorted_map_keys(&meshes)[0], Depth_Pass_Mesh_Key{3, false, false})
}

@(test)
render__shadow__pass__tests__retained_casters_reuse_depth_until_draws_or_texture_change :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	context_ := draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
	defer draw_context_destroy(&context_)
	pass: Shadow_Pass
	defer shadow_pass_destroy(&pass)
	view, proj := test_view(800, 600)
	defer view_destroy(&view)
	light := eval_light(0.6, 1.0)
	defer mln_style.light_properties_destroy(&light)

	first, changed := simple_identity_make(), simple_identity_make()
	// Each frame's caster, the side of its target, the id of its ground, whether
	// the shadow map is lost before it, and whether it draws the map.
	Case :: struct {
		group:   Simple_Identity,
		side:    u32,
		terrain: u64,
		lost:    bool,
		draws:   bool,
	}
	cases := [?]Case {
		{first, 800, 0, false, true},
		{first, 800, 0, false, false},
		{changed, 800, 0, false, true},
		{changed, 800, 0, false, false},
		{changed, 256, 0, false, true},
		{changed, 256, 1, false, true},
		{changed, 256, 1, false, false},
		{changed, 256, 2, false, true},
		{changed, 256, 0, false, true},
		{changed, 256, 0, true, true},
	}
	for test_case, index in cases {
		if test_case.lost {
			shadow_pass_invalidate(&pass)
		}
		size := mln_gfx.Size{test_case.side, test_case.side}
		shadow := shadow_pass_update(&pass, &context_, &view, &light, &proj, size, nil, {0.0, 100.0}, true, true)
		support.arc_release(shadow)
		shadow_pass_set_casters(&pass, test_case.terrain, {test_case.group})
		_, began := shadow_pass_pass(&pass, &gpu.gpu, &context_)
		testing.expectf(t, began == test_case.draws, "case %d", index)
		if began {
			shadow_pass_finish_pass(&pass)
		}
	}
	draw_context_tear_down(&context_, &gpu.gpu)
}

@(test)
render__shadow__pass__tests__empty_shadow_pass_clears_once_and_skips_until_casters_or_invalidation :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	context_ := draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
	defer draw_context_destroy(&context_)
	pass: Shadow_Pass
	defer shadow_pass_destroy(&pass)
	light := eval_light(0.6, 1.0)
	defer mln_style.light_properties_destroy(&light)
	view_sm, proj_sm := test_view(256, 256)
	defer view_destroy(&view_sm)
	view_lg, proj_lg := test_view(1024, 768)
	defer view_destroy(&view_lg)

	// Updates `pass` for a frame, with casters if `casts`, and expects its pass
	// to begin if `begins`, which then ends.
	frame :: proc(
		t: ^testing.T,
		pass: ^Shadow_Pass,
		gpu: ^mln_gfx.Gpu,
		context_: ^Draw_Context,
		light: ^Evaluated_Light,
		view: ^View,
		proj: ^matrix[4, 4]f64,
		size: mln_gfx.Size,
		casts, begins: bool,
		what: string,
		loc := #caller_location,
	) {
		shadow := shadow_pass_update(pass, context_, view, light, proj, size, nil, {0.0, 30.0}, true, true)
		defer support.arc_release(shadow)
		testing.expect(t, shadow != nil, what, loc = loc)
		shadow_pass_set_casters(pass, 1 if casts else 0, nil)
		targets, draws := shadow_pass_targets(pass)
		testing.expect_value(t, draws, casts, loc = loc)
		open, begun := shadow_pass_pass(pass, gpu, context_)
		testing.expect(t, begun == begins, what, loc = loc)
		if draws && begun {
			// The pipelines are prepared for the pass that draws with them.
			testing.expect_value(t, targets, open.targets, loc = loc)
		}
		if begun {
			shadow_pass_finish_pass(pass)
		}
	}
	small, large := mln_gfx.Size{256, 256}, mln_gfx.Size{1024, 768}
	fake := &gpu.gpu
	frame(t, &pass, fake, &context_, &light, &view_sm, &proj_sm, small, false, true, "a new texture clears")
	frame(t, &pass, fake, &context_, &light, &view_sm, &proj_sm, small, false, false, "then nothing draws")
	frame(t, &pass, fake, &context_, &light, &view_lg, &proj_lg, large, false, true, "a new size clears")
	frame(t, &pass, fake, &context_, &light, &view_lg, &proj_lg, large, false, false, "then nothing draws")
	// A failed submission may have dropped the cleared depth.
	shadow_pass_invalidate(&pass)
	frame(t, &pass, fake, &context_, &light, &view_lg, &proj_lg, large, false, true, "after a failure")
	// Casters leave their depth for the next empty frame to clear.
	frame(t, &pass, fake, &context_, &light, &view_lg, &proj_lg, large, true, true, "casters draw")
	frame(t, &pass, fake, &context_, &light, &view_lg, &proj_lg, large, false, true, "after casters")
	frame(t, &pass, fake, &context_, &light, &view_lg, &proj_lg, large, false, false, "then nothing draws")

	draw_context_tear_down(&context_, &gpu.gpu)
}

// Updates `ground` with `shadow`, over `terrain` if set, under a layer that
// draws in 3D.
update_ground :: proc(
	ground: ^Ground_Shadow_Pass,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	transform: ^Transform_Parameters,
	light: ^Evaluated_Light,
	update: ^Update_Parameters,
	shadow: ^Frame_Shadow,
	terrain: bool,
	cover: []Overscaled_Tile_ID,
) {
	caster: Ground_Layer
	ground_layer_init(&caster, true)
	defer ground_layer_destroy(&caster)
	parameters := Paint_Parameters {
		context_         = context_,
		transform_params = transform,
		light            = light,
		shadow           = shadow,
		terrain          = terrain,
	}
	ground_shadow_pass_update(ground, gpu, &parameters, update, nil, {&caster.render_layer}, cover)
}

@(test)
port__render__shadow__ground__meshes_last_while_the_shadow_map_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			ground := ground_shadow_pass_default()
			defer ground_shadow_pass_destroy(&ground)
			shadows: Shadow_Pass
			defer shadow_pass_destroy(&shadows)
			light := sunlight()
			parameters := Update_Parameters {
				tile_lod_zoom_tolerance = 4.0,
			}
			for projection in ([2]View_Projection{view_projection_mercator(), view_projection_vertical_perspective()}) {
				view := pitched_view(projection)
				defer view_destroy(&view)
				transform := transform_parameters_make(&view)
				defer transform_parameters_destroy(&transform)
				shadow := shadow_pass_update(
					&shadows,
					context_,
					&view,
					&light,
					&transform.proj_matrix,
					{1024, 768},
					nil,
					{0.0, 30.0},
					true,
					true,
				)
				if !testing.expect(t, shadow != nil) {
					return
				}
				defer support.arc_release(shadow)

				update_ground(&ground, gpu, context_, &transform, &light, &parameters, shadow, false, nil)
				testing.expect(t, ground_shadow_pass_is_active(&ground))
				ground_shadow_pass_upload(&ground, gpu, context_)
				globe := view_is_globe(&view)
				testing.expect(t, ground.meshes.flat_mesh != nil)
				testing.expect(t, (mln_style.sorted_map_len(&ground.meshes.globe_meshes) > 0) == globe)

				// The next frame draws the same meshes.
				flat := ground.meshes.flat_mesh.?
				update_ground(&ground, gpu, context_, &transform, &light, &parameters, shadow, false, nil)
				testing.expect(t, ground.meshes.flat_mesh.?.id == flat.id)
				testing.expect(t, ground.meshes.frames == (2 if globe else 0))
			}
			// Terrain samples the shadow map itself.
			view := pitched_view(view_projection_mercator())
			defer view_destroy(&view)
			transform := transform_parameters_make(&view)
			defer transform_parameters_destroy(&transform)
			shadow := shadow_pass_update(
				&shadows,
				context_,
				&view,
				&light,
				&transform.proj_matrix,
				{1024, 768},
				nil,
				{0.0, 30.0},
				true,
				true,
			)
			defer support.arc_release(shadow)
			update_ground(&ground, gpu, context_, &transform, &light, &parameters, shadow, true, nil)
			testing.expect(t, !ground_shadow_pass_is_active(&ground))
			testing.expect(t, ground.meshes.flat_mesh == nil && ground.meshes.texture_key == nil)
			testing.expect_value(t, mln_style.sorted_map_len(&ground.meshes.globe_meshes), 0)

			// A pass that goes with its draws gives them up too.
			update_ground(&ground, gpu, context_, &transform, &light, &parameters, shadow, false, nil)
			testing.expect(t, ground_shadow_pass_is_active(&ground))
		},
	)
}

// How a draw draws: what its pipeline is made of, and its depth and mask.
Draw_State :: struct {
	program:    ^mln_gfx.Program,
	projection: mln_gfx.Projection_Variant,
	color_mode: mln_gfx.Color_Mode,
	cull_face:  mln_gfx.Cull_Face_Mode,
	depth:      Depth,
	clip:       bool,
	indexes:    int,
}

// Expects the draws of `group`, of its tiles at `zoom` or with nil every one,
// to draw as `expected` says, and all of their mesh, in the translucent pass,
// and to sample `textures` alone.
expect_draws :: proc(
	t: ^testing.T,
	context_: ^Draw_Context,
	group: ^Group,
	expected: Draw_State,
	textures: map[int]^Texture,
	zoom: Maybe(u8) = nil,
	loc := #caller_location,
) {
	checked := 0
	defer testing.expect(t, checked > 0, loc = loc)
	for &draw in group.draws {
		if only, ok := zoom.?; ok && draw.tile.?.canonical.z != only {
			continue
		}
		checked += 1
		objects := draw_context_mesh(context_, &draw.mesh)
		if !testing.expect(t, objects != nil, loc = loc) {
			return
		}
		testing.expect(t, draw.passes == {.Translucent}, loc = loc)
		testing.expect(t, draw.ranges == nil, loc = loc)
		testing.expect(t, objects.shader.program == expected.program, loc = loc)
		testing.expect(t, objects.shader.projection == expected.projection, loc = loc)
		testing.expect(t, objects.color_mode == expected.color_mode, loc = loc)
		testing.expect(t, objects.cull_face_mode == expected.cull_face, loc = loc)
		testing.expect(t, objects.mode == mln_gfx.DRAW_MODE_TRIANGLES, loc = loc)
		testing.expect(t, draw.depth == expected.depth, loc = loc)
		testing.expect(t, draw.clip == expected.clip, loc = loc)
		testing.expect_value(t, len(objects.ranges), 1, loc = loc)
		testing.expect(t, objects.ranges[0] == draw_range_indexes(expected.indexes), loc = loc)
		for &bound, slot in objects.textures {
			texture, ok := &bound.?
			testing.expect(t, ok == (slot in textures), loc = loc)
			if ok && slot in textures {
				testing.expect(t, store_shared_equal(texture, textures[slot]), loc = loc)
			}
		}
	}
}

// The state of the passes' draws, which their buffers don't show.
@(test)
port__render__shadow__ground__draws_have_their_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			light := sunlight()
			update := Update_Parameters {
				tile_lod_zoom_tolerance = 4.0,
			}
			multiply := mln_gfx.Color_Mode {
				blend_function = mln_gfx.Blend_Function_Add{src_factor = .Zero, dst_factor = .Src_Color},
				mask = {r = true, g = true, b = true, a = false},
			}
			slot, _ := mln_gfx.program_texture_slot(&programs_ground_shadow, "shadow_map")
			none: map[int]^Texture
			// A tile of the globe that touches no pole: 32 quads and a border.
			TILE_INDEXES :: 34 * 34 * 6
			cover := [1]Overscaled_Tile_ID{overscaled_tile_id_make(4, 0, mln_style.canonical_tile_id_make(4, 8, 7))}

			for projection in ([2]View_Projection{view_projection_mercator(), view_projection_vertical_perspective()}) {
				view := pitched_view(projection)
				defer view_destroy(&view)
				globe := view_is_globe(&view)
				transform := transform_parameters_make(&view)
				defer transform_parameters_destroy(&transform)

				shadows: Shadow_Pass
				defer shadow_pass_destroy(&shadows)
				shadow := shadow_pass_update(
					&shadows,
					context_,
					&view,
					&light,
					&transform.proj_matrix,
					{1024, 768},
					nil,
					{0.0, 30.0},
					true,
					true,
				)
				defer support.arc_release(shadow)
				ground := ground_shadow_pass_default()
				defer ground_shadow_pass_destroy(&ground)
				update_ground(&ground, gpu, context_, &transform, &light, &update, shadow, false, cover[:])
				textures := make(map[int]^Texture)
				defer delete(textures)
				textures[int(slot)] = &shadow.map_
				expect_draws(
					t,
					context_,
					&ground.frame,
					{
						program = &programs_ground_shadow,
						projection = .Globe if globe else .Mercator,
						color_mode = multiply,
						cull_face = mln_gfx.CULL_FACE_MODE_BACK_CCW if globe else mln_gfx.CULL_FACE_MODE_DISABLED,
						depth = Depth_Volume{mask = .Read_Only},
						clip = globe,
						indexes = TILE_INDEXES if globe else 6,
					},
					textures,
				)

				sky_pass: Sky_Pass
				defer sky_pass_destroy(&sky_pass)
				horizon_view := sky_view(projection)
				defer view_destroy(&horizon_view)
				horizon_transform := transform_parameters_make(&horizon_view)
				defer transform_parameters_destroy(&horizon_transform)
				parameters := Paint_Parameters {
					context_         = context_,
					transform_params = &horizon_transform,
					light            = &light,
					pixel_ratio      = 1.0,
					renderable_size  = {1024, 768},
					frame_scissor    = {0, 0, 1024, 768},
				}
				sky := Evaluated_Sky {
					sky_color        = mln_style.color_rgba(0.0, 0.0, 1.0, 1.0),
					horizon_color    = mln_style.color_rgba(1.0, 1.0, 1.0, 1.0),
					atmosphere_blend = f32(0.8),
				}
				sky_pass_update(&sky_pass, gpu, &parameters, &sky)
				expect_draws(
					t,
					context_,
					&sky_pass_sky(&sky_pass).group,
					{
						program = &programs_sky,
						projection = .Mercator,
						color_mode = mln_gfx.COLOR_MODE_ALPHA_BLENDED,
						cull_face = mln_gfx.CULL_FACE_MODE_DISABLED,
						depth = Depth_Layer{sub_layer = .L0, mask = .Read_Write},
						clip = false,
						indexes = 6,
					},
					none,
				)
				if !globe {
					continue
				}
				expect_draws(
					t,
					context_,
					&sky_pass_atmosphere(&sky_pass).group,
					{
						program = &programs_atmosphere,
						projection = .Globe,
						color_mode = mln_gfx.COLOR_MODE_SCREEN,
						cull_face = mln_gfx.CULL_FACE_MODE_DISABLED,
						depth = Depth_Volume{mask = .Read_Only},
						clip = false,
						indexes = 6,
					},
					none,
				)

				depth_pass := globe_depth_pass_default()
				defer globe_depth_pass_destroy(&depth_pass)
				drawn := globe_depth_pass_update(&depth_pass, gpu, context_, &view, &update, true)
				defer delete(drawn, context.allocator)
				expect_draws(
					t,
					context_,
					&depth_pass.frame,
					{
						program = &programs_globe_depth,
						projection = .Globe,
						color_mode = mln_gfx.Color_Mode{},
						cull_face = mln_gfx.CULL_FACE_MODE_BACK_CCW,
						depth = Depth_Volume{mask = .Read_Write},
						clip = false,
						indexes = TILE_INDEXES,
					},
					none,
					zoom = 4,
				)
			}
		},
	)
}

// The ground's meshes are at most as many as the depth pass's: those drawn
// longest ago go.
@(test)
port__render__shadow__ground__keeps_the_globes_meshes_drawn_most_recently :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			light := sunlight()
			update: Update_Parameters
			view := pitched_view(view_projection_vertical_perspective())
			defer view_destroy(&view)
			transform := transform_parameters_make(&view)
			defer transform_parameters_destroy(&transform)
			shadows: Shadow_Pass
			defer shadow_pass_destroy(&shadows)
			shadow := shadow_pass_update(
				&shadows,
				context_,
				&view,
				&light,
				&transform.proj_matrix,
				{1024, 768},
				nil,
				{0.0, 30.0},
				true,
				true,
			)
			defer support.arc_release(shadow)
			ground := ground_shadow_pass_default()
			defer ground_shadow_pass_destroy(&ground)
			// A tile of each zoom level from 2, and the first tile again in every frame.
			first := overscaled_tile_id_make(2, 0, mln_style.canonical_tile_id_make(2, 1, 1))
			first_id: Simple_Identity
			for z in u8(3) ..< 3 + MAX_MESHES + 2 {
				y := u32(1) << (z - 1)
				cover := [2]Overscaled_Tile_ID {
					first,
					overscaled_tile_id_make(z, 0, mln_style.canonical_tile_id_make(z, y, y)),
				}
				update_ground(&ground, gpu, context_, &transform, &light, &update, shadow, false, cover[:])
				if z == 3 {
					first_id = mln_style.sorted_map_values(&ground.meshes.globe_meshes)[0].mesh.id
				}
			}
			keys := mln_style.sorted_map_keys(&ground.meshes.globe_meshes)
			testing.expect_value(t, len(keys), MAX_MESHES)
			testing.expect_value(t, mln_style.sorted_map_values(&ground.meshes.globe_meshes)[0].mesh.id, first_id)
			testing.expect_value(t, keys[0], Depth_Pass_Mesh_Key{2, false, false})
			testing.expect_value(t, keys[1], Depth_Pass_Mesh_Key{6, false, false})
		},
	)
}

@(test)
port__render__globe__depth_pass__draws_the_cover_while_needed :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(t, proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		pass := globe_depth_pass_default()
		defer globe_depth_pass_destroy(&pass)
		parameters := Update_Parameters {
			tile_lod_zoom_tolerance = 4.0,
		}
		view := pitched_view(view_projection_vertical_perspective())
		defer view_destroy(&view)
		for needed in ([4]bool{true, true, false, true}) {
			cover := globe_depth_pass_update(&pass, gpu, context_, &view, &parameters, needed)
			defer delete(cover, context.allocator)
			testing.expect(t, (len(cover) > 0) == needed)
			testing.expect(t, group_draws(&pass.frame) == needed)
			testing.expect(t, (mln_style.sorted_map_len(&pass.meshes) > 0) == needed)
			globe_depth_pass_upload(&pass, gpu, context_)
		}
	})
}

@(test)
port__render__sky_pass__draws_last_while_the_sky_shows :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_context(
		t,
		proc(t: ^testing.T, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			pass: Sky_Pass
			defer sky_pass_destroy(&pass)
			light := sunlight()
			sky := Evaluated_Sky {
				sky_color         = mln_style.color_rgba(0.0, 0.0, 1.0, 1.0),
				horizon_color     = mln_style.color_rgba(1.0, 1.0, 1.0, 1.0),
				sky_horizon_blend = f32(0.8),
				atmosphere_blend  = f32(0.8),
			}
			for projection in ([2]View_Projection{view_projection_mercator(), view_projection_vertical_perspective()}) {
				view := sky_view(projection)
				defer view_destroy(&view)
				transform := transform_parameters_make(&view)
				defer transform_parameters_destroy(&transform)
				parameters := Paint_Parameters {
					context_         = context_,
					transform_params = &transform,
					light            = &light,
					pixel_ratio      = 2.0,
					renderable_size  = {2048, 1536},
					frame_scissor    = {0, 0, 2048, 1536},
				}
				globe := view_is_globe(&view)
				for shown in ([3]bool{true, false, true}) {
					sky_pass_update(&pass, gpu, &parameters, &sky if shown else nil)
					testing.expect(t, (sky_pass_sky(&pass) != nil) == shown)
					testing.expect(t, (sky_pass_atmosphere(&pass) != nil) == (shown && globe))
					testing.expect(t, sky_pass_has_atmosphere(&pass) == (shown && globe))
				}
				// An empty target shows none.
				parameters.renderable_size = {0, 1536}
				sky_pass_update(&pass, gpu, &parameters, &sky)
				testing.expect(t, sky_pass_sky(&pass) == nil && sky_pass_atmosphere(&pass) == nil)
				parameters.renderable_size = {2048, 1536}
				sky_pass_update(&pass, gpu, &parameters, &sky)
			}
		},
	)
}
