#+test
package mln_engine

import "core:testing"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// A layer as the ground's shadow reads it. Set up by `ground_layer_init`; free
// it with `ground_layer_destroy`.
@(private)
Ground_Layer :: struct {
	render_layer: Render_Layer,
	base:         Render_Layer_Base,
	main:         Group, // Owned.
	// Whether it draws in 3D, which the ground's shadow draws under.
	volume:       bool,
	routed:       bool,
}

@(private = "file")
ground_layer_of :: proc(self: ^Render_Layer) -> ^Ground_Layer {
	return container_of(self, Ground_Layer, "render_layer")
}

@(private = "file", rodata)
ground_layer_vtable := Render_Layer_VTable {
	base = proc(self: ^Render_Layer) -> ^Render_Layer_Base {return &ground_layer_of(self).base},
	geometry = proc(
		self: ^Render_Layer,
	) -> Scene_Geometry {return .Volume if ground_layer_of(self).volume else .Planar},
	is_routed = proc(self: ^Render_Layer) -> bool {return ground_layer_of(self).routed},
	main_group = proc(self: ^Render_Layer) -> ^Group {return &ground_layer_of(self).main},
}

// Sets up `self`, a layer that draws, which stays where it is until
// `ground_layer_destroy`.
@(private)
ground_layer_init :: proc(self: ^Ground_Layer, volume: bool) {
	self.render_layer.vtable = &ground_layer_vtable
	self.base.is_renderable = true
	self.main = group_default()
	self.volume = volume
}

@(private)
ground_layer_destroy :: proc(self: ^Ground_Layer) {
	group_destroy(&self.main)
}

// The layers under the first 3D one share a shadow while its colors agree;
// from the first that differs on, each takes its own in its composite, and the
// shared one draws under it. Without a shadow, none keeps one.
@(test)
port__render__shadow__ground__layers_of_another_mix_take_their_own_shadow :: proc(t: ^testing.T) {
	testkit.begin(t)
	gpu := fake_gpu_default()
	defer fake_gpu_destroy(&gpu)
	context_ := draw_context_make(mln_gfx.gpu_caps(&gpu.gpu)^)
	defer {
		draw_context_tear_down(&context_, &gpu.gpu)
		draw_context_destroy(&context_)
	}
	transform_ := transform_make(.Height_Only)
	defer transform_destroy(&transform_)
	testing.expect(t, transform_resize(&transform_, {1024, 768}) == nil)
	transform_jump_to(&transform_, &{zoom = 16.0, pitch = 45.0})
	view := view_clone(&transform_.state.view)
	defer view_destroy(&view)
	transform := transform_parameters_make(&view)
	defer transform_parameters_destroy(&transform)
	// A red sun over blue ambient light, so shadows of each mix have a color of
	// their own.
	light := Evaluated_Light {
		anchor            = mln_style.Light_Anchor_Type.Map,
		position          = mln_style.position_make({1.5, 250.0, 50.0}),
		color             = mln_style.color_rgba(1.0, 0.0, 0.0, 1.0),
		intensity         = f32(0.5),
		ambient_color     = mln_style.color_rgba(0.0, 0.0, 1.0, 1.0),
		ambient_intensity = f32(0.5),
		shadow_intensity  = f32(1.0),
	}
	shadows: Shadow_Pass
	defer shadow_pass_destroy(&shadows)
	size := mln_gfx.Size{1024, 768}
	shadow := shadow_pass_update(
		&shadows,
		&context_,
		&view,
		&light,
		&transform.proj_matrix,
		size,
		nil,
		{0.0, 30.0},
		true,
		true,
	)
	if !testing.expect(t, shadow != nil) {
		return
	}
	defer support.arc_release(shadow)

	ground := ground_shadow_pass_default()
	defer ground_shadow_pass_destroy(&ground)
	layers: [5]Ground_Layer
	defer for &layer in layers {
		ground_layer_destroy(&layer)
	}
	// Two unlit, one lit, one unlit and the 3D one.
	mixes := [5]Maybe(f32){nil, f32(0.0), f32(1.0), nil, nil}
	rendered: [5]^Render_Layer
	for &layer, i in layers {
		ground_layer_init(&layer, i == 4)
		layer.base.evaluation.lighting_mix = mixes[i]
		rendered[i] = &layer.render_layer
		mesh := ground_test_mesh(&context_)
		defer objects_mesh_destroy(&mesh)
		group_push(&layer.main, &mesh, DRAW_DEFAULT)
		group_finish(&layer.main, &gpu.gpu, &context_, nil, nil)
	}
	parameters := Paint_Parameters {
		context_         = &context_,
		transform_params = &transform,
		light            = &light,
		pixel_ratio      = 1.0,
		renderable_size  = size,
		shadow           = shadow,
	}
	update := Update_Parameters {
		tile_lod_zoom_tolerance = 4.0,
	}
	ground_shadow_pass_update(&ground, &gpu.gpu, &parameters, &update, nil, rendered[:], nil)
	testing.expect(t, ground_shadow_pass_is_active(&ground))
	testing.expect_value(t, ground.before_layer, 2)
	for own, i in ([5]bool{false, false, true, true, false}) {
		testing.expectf(t, (layers[i].main.ground_shadow != nil) == own, "layer %d", i)
	}
	_, composite, composites := group_composited(&layers[2].main)
	testing.expect(t, composites && composite == COMPOSITE_NORMAL)
	_, _, composites = group_composited(&layers[0].main)
	testing.expect(t, !composites)

	// A background of another mix is the shared shadow's: every layer over it
	// takes its own.
	ground_shadow_pass_update(&ground, &gpu.gpu, &parameters, &update, 0.5, rendered[:], nil)
	testing.expect_value(t, ground.before_layer, 0)
	for own, i in ([5]bool{true, true, true, true, false}) {
		testing.expectf(t, (layers[i].main.ground_shadow != nil) == own, "layer %d over the background", i)
	}

	// Terrain reads the shadow map itself.
	parameters.terrain = true
	ground_shadow_pass_update(&ground, &gpu.gpu, &parameters, &update, nil, rendered[:], nil)
	testing.expect(t, !ground_shadow_pass_is_active(&ground))
	for &layer in layers {
		testing.expect(t, layer.main.ground_shadow == nil)
	}
}

// The mesh of a quad, which clears a tile's stencil. The caller owns the
// handle: free it with `objects_mesh_destroy`.
@(private)
ground_test_mesh :: proc(context_: ^Draw_Context) -> Objects_Mesh {
	vertices := make([dynamic]u8, 4 * size_of([2]i16), context_.allocator)
	indices := make([dynamic]u16, context_.allocator)
	append(&indices, 0, 1, 2, 0, 2, 3)
	ranges := make([dynamic]Draw_Range, context_.allocator)
	append(&ranges, draw_range_indexes(len(indices)))
	geometry := Draw_Geometry {
		vertices     = raw_vertices("pos", vertices, 4, .Short2, context_.allocator),
		vertex_count = 4,
		mode         = mln_gfx.DRAW_MODE_TRIANGLES,
		ranges       = ranges,
		indexes      = indexes_make(indices),
	}
	return objects_mesh_make(
		context_,
		draw_context_shader_key(context_, &programs_clipping_mask, {}, .Mercator),
		mln_gfx.COLOR_MODE_UNBLENDED,
		mln_gfx.CULL_FACE_MODE_DISABLED,
		geometry,
		{},
	)
}
