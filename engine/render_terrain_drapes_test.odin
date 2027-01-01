#+test
#+private file
package mln_engine

import "base:runtime"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import glam "mln:third_party/glam"
import serde_json "mln:third_party/serde_json"

// The bytes that the drapes of tiles whose drapes take `sizes` hold, where
// `held` drapes of each tile have a texture, with a depth and stencil of
// each side they have.
held_bytes :: proc(sizes: []u32, held: []int) -> u64 {
	no_lit := make([]int, len(sizes), context.temp_allocator)
	return held_bytes_with_lit(sizes, held, no_lit, 0)
}

// Lowers `sizes`, each the side of the drapes of a tile of which `held`
// have a texture, nearest the view's center first, until they hold at
// most `cap_` bytes (`held_bytes`): the largest side allowed halves a
// step at a time, for the tiles farthest from the center first, down to a
// texel.
cap_sizes :: proc(sizes: []u32, held: []int, cap_: u64) {
	no_lit := make([]int, len(sizes), context.temp_allocator)
	cap_sizes_with_lit(sizes, held, no_lit, 0, cap_)
}

// A view of the globe at `zoom` over 512 by 512 pixels. Free it with
// `view_destroy`.
globe :: proc(t: ^testing.T, center: mln_style.Lat_Lng, zoom: f64) -> View {
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	resize_err := transform_resize(&transform, {512, 512})
	testing.expectf(t, resize_err == nil, "resizes: %v", resize_err)
	transform_set_projection(&transform, view_projection_vertical_perspective())
	camera := Camera_Options {
		center = center,
		zoom   = zoom,
	}
	transform_jump_to(&transform, &camera)
	testing.expect(t, view_is_globe(&transform.state.view))
	return view_clone(&transform.state.view)
}

location :: proc(t: ^testing.T, lat, lon: f64) -> mln_style.Lat_Lng {
	lat_lng, err := mln_style.lat_lng_make(lat, lon)
	testing.expectf(t, err == nil, "a location: %v", err)
	return lat_lng
}

// The cover of the one tile `id` in `view`. Free it with
// `terrain_cover_destroy`.
cover_of :: proc(view: ^View, id: Overscaled_Tile_ID) -> Terrain_Cover {
	return Terrain_Cover {
		source_id = strings.clone("dem"),
		tile_size = 512,
		tiles = slice.clone_to_dynamic([]Terrain_Tile{{id = id, dem = nil}}),
		center = nil,
		dem_tiles = make([dynamic]Data_Tile_ID),
		ranges = elevation_ranges_default(),
		world = mln_style.World_Mapping{},
		full_globe = camera_view_projection_transition(view) >= 1.0,
		allocator = context.allocator,
	}
}

// On the globe, a drape draws its layers as on Mercator, so they draw as
// flat as on a Mercator map: its view isn't the globe's, and its tile
// projects through the Mercator matrix onto its texture.
@(test)
render__terrain__drapes__tests__a_globe_drape_draws_on_mercator :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := globe(t, location(t, 30.0, 20.0), 3.0)
	defer view_destroy(&view)
	id := overscaled_tile_id_make(3, 0, mln_style.canonical_tile_id_make(3, 4, 3))
	cover := cover_of(&view, id)
	defer terrain_cover_destroy(&cover)
	drapes := drapes_default()
	defer drapes_destroy(&drapes)
	drapes_begin(&drapes, &view, view_projection_matrix(&view), 1.0, &cover, 1, max(u64), 4096)
	transform := &drapes.drapes[0].transform
	testing.expect(t, !view_is_globe(&transform.view))
	tile := overscaled_tile_id_to_unwrapped(id)
	projection := transform_parameters_projection_data_for_tile(transform, tile, false)
	flat := view_mercator(&view)
	defer view_destroy(&flat)
	mercator := transform_parameters_for_drape(&flat, 1.0, tile)
	defer transform_parameters_destroy(&mercator)
	testing.expect_value(
		t,
		projection.main_matrix,
		glam.d_mat4_mul_mat4(mercator.proj_matrix, view_tile_matrix(&flat, tile)),
	)
	testing.expect_value(t, projection.projection_transition, 0.0)
}

// The most texels a side of a drape fit the device; each tile's drapes take the
// smallest power of two that serves the tile's span on screen, and keep it a
// while past there.
@(test)
render__terrain__drapes__tests__drape_size_tracks_screen_span_with_hysteresis_and_device_cap :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, max_drape_size(512, 1.0, 16384), 1024)
	testing.expect_value(t, max_drape_size(512, 2.0, 16384), 2048)
	testing.expect_value(t, max_drape_size(128, 2.0, 16384), 512)
	testing.expect_value(t, max_drape_size(512, 2.0, 1024), 1024)
	testing.expect_value(t, max_drape_size(512, 2.0, 0), 1)

	// On a screen of ratio 1 the most is twice the tile's side, whatever it spans.
	testing.expect_value(t, drape_size_for_span(512, 1.0, 2000.0, nil, 4096), 1024)

	// New drapes have no less, and more once the span is past 1.25 times that.
	testing.expect_value(t, drape_size_for_span(512, 2.0, 512.0, nil, 4096), 1024)
	testing.expect_value(t, drape_size_for_span(512, 2.0, 1280.0, nil, 4096), 1024)
	testing.expect_value(t, drape_size_for_span(512, 2.0, 1281.0, nil, 4096), 2048)
	testing.expect_value(t, drape_size_for_span(512, 3.0, 3200.0, nil, 4096), 2048)

	// Those of 2048 stay so down to 1.1 times 1024.
	testing.expect_value(t, drape_size_for_span(512, 2.0, 1200.0, 2048, 4096), 2048)
	testing.expect_value(t, drape_size_for_span(512, 2.0, 1127.0, 2048, 4096), 2048)
	testing.expect_value(t, drape_size_for_span(512, 2.0, 1126.0, 2048, 4096), 1024)

	// Those of 1024 stay so up to 1.25 times it, and never get smaller.
	testing.expect_value(t, drape_size_for_span(512, 2.0, 1200.0, 1024, 4096), 1024)
	testing.expect_value(t, drape_size_for_span(512, 2.0, 1281.0, 1024, 4096), 2048)
	testing.expect_value(t, drape_size_for_span(512, 2.0, 400.0, 1024, 4096), 1024)
}

// The bytes of three tiles' two drapes each, of `sizes`, and of the
// depth and stencil of each side.
held :: proc(sizes: [3]u32) -> u64 {
	sizes_ := sizes
	return held_bytes(sizes_[:], {2, 2, 2})
}

// The cap counts a depth and stencil for each side the drapes have, and
// nothing for a tile whose drapes hold no texture.
@(test)
render__terrain__drapes__tests__the_cap_counts_the_depth_and_stencil_of_each_side :: proc(t: ^testing.T) {
	testkit.begin(t)
	side :: proc(size: u32) -> u64 {
		return attachment_bytes({size, size}, DEPTH_STENCIL)
	}
	testing.expect_value(
		t,
		held({2048, 2048, 1024}),
		4 * texture_bytes(2048) + 2 * texture_bytes(1024) + side(2048) + side(1024),
	)
	testing.expect_value(t, held_bytes({2048, 1024}, {0, 1}), texture_bytes(1024) + side(1024))
}

// The cap lowers the largest side of three tiles' two drapes each, from
// 2048 texels, a step at a time, for the tiles farthest from the center
// first, as far as it needs, to a texel: every tile takes a side before
// any takes the next one down.
@(test)
render__terrain__drapes__tests__the_cap_lowers_the_sides_of_the_farthest_tiles_first :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		cap:      u64,
		expected: [3]u32,
	}
	cases := [?]Case {
		{max(u64), {2048, 2048, 2048}},
		{held({2048, 2048, 1024}), {2048, 2048, 1024}},
		{held({2048, 1024, 1024}), {2048, 1024, 1024}},
		{held({2048, 1024, 1024}) - 1, {1024, 1024, 1024}},
		{held({1024, 1024, 1024}) - 1, {1024, 1024, 512}},
		{held({1024, 1024, 512}) - 1, {1024, 512, 512}},
		{held({128, 128, 128}) - 1, {128, 128, 64}},
		{0, {1, 1, 1}},
	}
	for c_ in cases {
		sizes := [3]u32{2048, 2048, 2048}
		cap_sizes(sizes[:], {2, 2, 2}, c_.cap)
		testing.expectf(t, c_.expected == sizes, "cap %d: expected %v, got %v", c_.cap, c_.expected, sizes)
	}
}

// The tile z/x/y of the world copy `wrap`, at its own zoom.
tile_of :: proc(z: u8, x, y: u32, wrap: i16) -> Overscaled_Tile_ID {
	return overscaled_tile_id_make(z, wrap, mln_style.canonical_tile_id_make(z, x, y))
}

@(test)
render__terrain__drapes__tests__ancestor_drape_coords_maps_child_subrect :: proc(t: ^testing.T) {
	testkit.begin(t)
	Case :: struct {
		child, parent: Overscaled_Tile_ID,
		globe:         bool,
		expected:      Maybe([4]f32),
	}
	cases := [?]Case {
		// Direct children of (2, 1, 1):
		{tile_of(3, 2, 2, 0), tile_of(2, 1, 1, 0), false, [4]f32{0.5, 0.0, 0.0, 0.0}},
		{tile_of(3, 3, 2, 0), tile_of(2, 1, 1, 0), false, [4]f32{0.5, 0.5, 0.0, 0.0}},
		{tile_of(3, 2, 3, 0), tile_of(2, 1, 1, 0), false, [4]f32{0.5, 0.0, 0.5, 0.0}},
		{tile_of(3, 3, 3, 0), tile_of(2, 1, 1, 0), false, [4]f32{0.5, 0.5, 0.5, 0.0}},
		// Grandchild two zooms deeper:
		{tile_of(4, 7, 5, 0), tile_of(2, 1, 1, 0), false, [4]f32{0.25, 0.75, 0.25, 0.0}},
		// Different world copy: rejected on Mercator, allowed on globe:
		{tile_of(3, 3, 2, 1), tile_of(2, 1, 1, 0), false, nil},
		{tile_of(3, 3, 2, 1), tile_of(2, 1, 1, 0), true, [4]f32{0.5, 0.5, 0.0, 0.0}},
		// Same zoom or non-ancestor:
		{tile_of(2, 1, 1, 0), tile_of(2, 1, 1, 0), false, nil},
		{tile_of(3, 0, 0, 0), tile_of(2, 1, 1, 0), false, nil},
	}
	for c_ in cases {
		coords := testkit.maybe(ancestor_drape_coords(c_.child, c_.parent, c_.globe))
		testing.expectf(
			t,
			c_.expected == coords,
			"%v in %v globe=%v: expected %v, got %v",
			c_.child,
			c_.parent,
			c_.globe,
			c_.expected,
			coords,
		)
	}
}

@(test)
render__terrain__drapes__tests__tile_distance_sq_ranks_mixed_lod_and_wrapped_tiles :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Where `at`, 0 to 1 over the world, is among `tiles` tiles.
	index :: proc(at, tiles: f64) -> u32 {
		return support.saturating_cast(u32, at * tiles)
	}
	// View centered in world copy 0 at (0.52, 0.52):
	// a nearby z=14 tile beats a coarse z=12 tile farther away.
	near_z14 := tile_of(14, index(0.52, 16384.0), index(0.52, 16384.0), 0)
	far_z12 := tile_of(12, index(0.60, 4096.0), index(0.60, 4096.0), 0)
	testing.expect(t, tile_distance_sq(near_z14, {0.52, 0.52}, false) < tile_distance_sq(far_z12, {0.52, 0.52}, false))

	// On Mercator with center in world copy 1 (x = 1.1), a tile in copy 1
	// beats the same canonical tile in copy 0.
	same_copy := tile_of(2, 0, 2, 1)
	other_copy := tile_of(2, 0, 2, 0)
	testing.expect(t, tile_distance_sq(same_copy, {1.1, 0.6}, false) < tile_distance_sq(other_copy, {1.1, 0.6}, false))
}

// Whether a `Scheduled_Layer` asks for a frame at a later time.
Scheduled_Flag :: struct {
	using arc: support.Arc,
	scheduled: bool, // atomic
}

Scheduled_Style :: struct {
	layout:        mln_style.No_Properties,
	paint:         mln_style.No_Properties,
	transitioning: mln_style.No_Properties,
	evaluated:     mln_style.No_Properties,
	extra:         ^Scheduled_Flag, // Strong.
}

scheduled_style_style_layer_type := mln_style.Style_Layer_Type_Type(Scheduled_Style) {
	INFO = {name = "test.drape-scheduled", source = .None, from_json = false},
	clone_extra = proc(
		extra: ^^Scheduled_Flag,
		allocator := context.allocator,
	) -> ^Scheduled_Flag {return support.arc_clone(extra^)},
	destroy_extra = proc(extra: ^^Scheduled_Flag, allocator := context.allocator) {
		support.arc_release(extra^)
		extra^ = nil
	},
}

Scheduled_Layer :: struct {
	flag: ^Scheduled_Flag, // Strong.
}

scheduled_layer_make :: proc(values: ^Layer_Values(Scheduled_Style), allocator: runtime.Allocator) -> Scheduled_Layer {
	return {support.arc_clone(values.style.extra)}
}

scheduled_layer_evaluate :: proc(self: ^Scheduled_Layer, cx: Evaluate_Cx(Scheduled_Style)) -> Evaluation {
	evaluation := EVALUATION_TRANSLUCENT
	evaluation.repaint = Repaint_Idle{}
	if sync.atomic_load_explicit(&self.flag.scheduled, .Relaxed) {
		// The test's parameters have a time.
		now, ok := cx.parameters.now.?
		assert(ok)
		evaluation.repaint = Repaint_At(time.tick_add(now, 50 * time.Millisecond))
	}
	return evaluation
}

scheduled_layer_prepare :: proc(
	self: ^Scheduled_Layer,
	cx: ^Render_Layer_Prepare_Cx(Scheduled_Style, struct {}),
	tiles: []Frame_Tile(No_Tiles),
	out: ^Draws,
) {
}

scheduled_layer_type := Layer_Type(Scheduled_Layer, Scheduled_Style, No_Tiles, struct {}) {
	style = &scheduled_style_style_layer_type,
	new = scheduled_layer_make,
	evaluate = scheduled_layer_evaluate,
	prepare = scheduled_layer_prepare,
	destroy = proc(layer: ^Scheduled_Layer) {
		support.arc_release(layer.flag)
		layer.flag = nil
	},
}

@(test)
render__terrain__drapes__tests__a_change_in_baked_lighting_invalidates_blended_drapes_even_during_zoom :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	drawn, current := Drape_Key{}, Drape_Key{}
	drawn.blend_light = [4]f32{1.0, 1.0, 1.0, 1.0}
	current.blend_light = drawn.blend_light
	testing.expect(t, drape_key_same(&current, &drawn))
	testing.expect(t, drape_key_same_except_zoom(&current, &drawn))
	current.blend_light = [4]f32{0.6, 0.7, 0.8, 1.0}
	testing.expect(t, !drape_key_same(&current, &drawn))
	testing.expect(t, !drape_key_same_except_zoom(&current, &drawn))
	current.blend_light = [4]f32{1.0, 1.0, 1.0, 0.5}
	testing.expect(t, !drape_key_same(&current, &drawn))
	testing.expect(t, !drape_key_can_stand_in(&current, &drawn))
}

// The key that `layer` gives the drape of a tile in a view at `zoom`. Free it
// with `drape_key_destroy`.
key_at :: proc(t: ^testing.T, layer: ^Render_Layer, zoom: f64) -> Drape_Key {
	view := globe(t, location(t, 30.0, 20.0), zoom)
	defer view_destroy(&view)
	id := overscaled_tile_id_make(3, 0, mln_style.canonical_tile_id_make(3, 4, 3))
	cover := cover_of(&view, id)
	defer terrain_cover_destroy(&cover)
	drapes := drapes_default()
	defer drapes_destroy(&drapes)
	drapes_begin(&drapes, &view, view_projection_matrix(&view), 1.0, &cover, 1, max(u64), 4096)
	drapes_key_layer(&drapes, 0, layer, nil, false, nil)
	drapes.drapes[0].stacks[0].key.zoom = zoom
	key := drapes.drapes[0].stacks[0].key
	drapes.drapes[0].stacks[0].key = drape_key_default()
	return key
}

@(test)
render__terrain__drapes__tests__scheduled_repaint_disables_zoom_deferral :: proc(t: ^testing.T) {
	testkit.begin(t)
	builder := registry_builder_make()
	defer registry_builder_destroy(&builder)
	register_err := registry_builder_add_layer_type(&builder, &scheduled_layer_type)
	testing.expectf(t, register_err == nil, "registers: %v", register_err)
	registry := registry_builder_build(builder)
	builder = {}
	defer support.arc_release(registry)
	layer_type := registry_layer_type(registry, scheduled_style_style_layer_type.INFO.name)
	testing.expect(t, layer_type != nil)
	if layer_type == nil {
		return
	}
	defer erased_layer_type_release(layer_type)

	scheduled := support.arc_create(Scheduled_Flag{scheduled = true})
	defer support.arc_release(scheduled)
	style := mln_style.layer_style_create(
		&scheduled_style_style_layer_type,
		strings.clone("scheduled"),
		strings.clone(""),
	)
	defer mln_style.erased_layer_style_release(&style.erased_layer_style)
	support.arc_release(style.extra)
	style.extra = support.arc_clone(scheduled)
	render_layer := erased_layer_type_create_render_layer(layer_type, &style.erased_layer_style)
	testing.expect(t, render_layer != nil)
	if render_layer == nil {
		return
	}
	defer render_layer_destroy(render_layer)

	t0 := mln_style.clock_now(nil)
	eval_params := mln_style.property_evaluation_parameters_make(3.0)
	defer mln_style.property_evaluation_parameters_destroy(&eval_params)
	eval_params.now = t0
	render_layer_evaluate(render_layer, &eval_params)
	drawn_with_deadline := key_at(t, render_layer, 3.0)
	defer drape_key_destroy(&drawn_with_deadline)
	testing.expect(t, drawn_with_deadline.has_transition)

	// When the scheduled deadline fires during an active zoom gesture and the
	// animation finishes (and asks for no other frame), the cached drape must
	// not stand in for the updated evaluation.
	sync.atomic_store_explicit(&scheduled.scheduled, false, .Relaxed)
	eval_params.now = time.tick_add(t0, 50 * time.Millisecond)
	render_layer_evaluate(render_layer, &eval_params)
	after_deadline := key_at(t, render_layer, 3.05)
	defer drape_key_destroy(&after_deadline)
	testing.expect(t, !after_deadline.has_transition)
	testing.expect(t, !drape_key_same_except_zoom(&after_deadline, &drawn_with_deadline))

	// Once redrawn in the idle state, normal zoom deferral resumes.
	idle_next := key_at(t, render_layer, 3.10)
	defer drape_key_destroy(&idle_next)
	testing.expect(t, drape_key_same_except_zoom(&idle_next, &after_deadline))
}

// The drapes' lifecycle. These tests drive `Drapes` as the renderer does, with
// one layer of their own, and check what each step keeps, gives back and draws.
// Every run is leak-checked, and `with_context` checks that no GPU resource
// outlives the drapes.

probe_program := mln_gfx.Program {
	name                = "TestDrapeProbeProgram",
	buffers             = {},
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

// A layer that draws one mesh, clipped to the tile, in each drape, while it
// `draws`.
Probe_Layer :: struct {
	using render_layer: Render_Layer,
	base:               ^Render_Layer_Base, // Borrowed: valid while the layer it is of lives.
	mesh:               Objects_Mesh, // Owned.
	draws:              bool,
	composite:          Maybe(Composite),
	repaint:            Repaint,
	// What `repaint` is once its draws in a drape were made.
	repaint_after:      Maybe(Repaint),
	transitions:        bool,
	crossfades:         bool,
	// How many drapes the last frame made its draws for, and how many of those
	// had draws of the layer before.
	updates:            int,
	reused:             int,
}

probe_layer_of :: proc(layer: ^Render_Layer) -> ^Probe_Layer {
	return container_of(layer, Probe_Layer, "render_layer")
}

@(rodata)
probe_layer_vtable := Render_Layer_VTable {
	base = proc(self: ^Render_Layer) -> ^Render_Layer_Base {return probe_layer_of(self).base},
	has_transition = proc(self: ^Render_Layer) -> bool {return probe_layer_of(self).transitions},
	has_crossfade = proc(self: ^Render_Layer) -> bool {return probe_layer_of(self).crossfades},
	found = proc(self: ^Render_Layer) -> Maybe(support.Range(int)) {return nil},
	repaint = proc(self: ^Render_Layer) -> Repaint {return probe_layer_of(self).repaint},
	update_drape_draws = proc(
		self: ^Render_Layer,
		gpu: ^mln_gfx.Gpu,
		parameters: ^Paint_Parameters,
		source: Maybe(Frame_Source_Tiles),
		drape: Drape_Tile,
		draws: ^Draws,
	) {
		layer := probe_layer_of(self)
		layer.updates += 1
		layer.reused += int(draws.started)
		layer.repaint = layer.repaint_after.? or_else layer.repaint
		draws_begin(draws)
		if layer.draws {
			group := &draws.main
			group_composite(group, layer.composite)
			draw := DRAW_DEFAULT
			draw.clip = true
			projection: mln_gfx.Projection_UBO
			group_push_at(group, &layer.mesh, drape.tile, &projection, draw)
		}
		paint := paint_parameters_global_paint_params(parameters)
		draws_finish(draws, gpu, parameters.context_, &paint, {overscaled_tile_id_to_unwrapped(drape.tile)})
	},
}

// What the frames of a lifecycle test share.
Lifecycle :: struct {
	drapes:          Drapes, // Owned.
	layer:           Probe_Layer, // Its mesh is owned.
	global_state:    ^mln_style.Shared_Global_State_Map, // Strong.
	clip_masks:      Clip_Masks, // Owned.
	layer_composite: Layer_Composite, // Owned.
}

// Runs `f` with a fake GPU, its context and drapes with a layer that draws.
with_lifecycle :: proc(
	t: ^testing.T,
	f: proc(t: ^testing.T, self: ^Lifecycle, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context),
) {
	f := f
	with_context(
		t,
		proc(
			t: ^testing.T,
			gpu: ^mln_gfx.Gpu,
			context_: ^Draw_Context,
			f: ^proc(t: ^testing.T, self: ^Lifecycle, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context),
		) {
			layer_type := layer_type_entry(&scheduled_layer_type)
			defer erased_layer_type_release(layer_type)
			style := mln_style.layer_style_create(
				&scheduled_style_style_layer_type,
				strings.clone("probe"),
				strings.clone(""),
			)
			defer mln_style.erased_layer_style_release(&style.erased_layer_style)
			support.arc_release(style.extra)
			style.extra = support.arc_create(Scheduled_Flag{})
			render_layer := erased_layer_type_create_render_layer(layer_type, &style.erased_layer_style)
			defer render_layer_destroy(render_layer)
			base := render_layer_base(render_layer)
			base.evaluation.drapes_by_zoom = true

			verts := draw_context_add_vertices(context_, slice.clone_to_dynamic([][2]i16{{0, 0}, {1, 0}, {0, 1}}))
			attrs := vertex_attribute_array_make()
			vertex_attribute_array_set(&attrs, "pos", shared_attribute_make(verts, .Short2, 0, 4))
			self := Lifecycle {
				drapes = drapes_default(),
				layer = {
					render_layer = {vtable = &probe_layer_vtable},
					base = base,
					mesh = objects_mesh_make(
						context_,
						draw_context_shader_key(context_, &probe_program, Uniforms{}, .Mercator),
						mln_gfx.COLOR_MODE_ALPHA_BLENDED,
						mln_gfx.CULL_FACE_MODE_DISABLED,
						{
							vertices = attrs,
							vertex_count = 3,
							mode = mln_gfx.DRAW_MODE_TRIANGLES,
							indexes = indexes_make(slice.clone_to_dynamic([]u16{0, 1, 2})),
							ranges = slice.clone_to_dynamic([]Draw_Range{draw_range_indexes(0)}),
						},
						Textures{},
					),
					draws = true,
				},
				global_state = support.arc_create(mln_style.Shared_Global_State_Map{}),
				clip_masks = clip_masks_default(),
				layer_composite = layer_composite_default(),
			}
			f^(t, &self, gpu, context_)
			drapes_destroy(&self.drapes)
			objects_mesh_destroy(&self.layer.mesh)
			support.arc_release(self.global_state)
			clip_masks_destroy(&self.clip_masks)
			layer_composite_destroy(&self.layer_composite)
		},
		&f,
	)
}

// A frame of the drapes of `tiles` in `stacks` stacks (0 or 1), at `zoom`: the
// renderer's calls, up to the upload or the render.
Lifecycle_Frame :: struct {
	tiles:    []Overscaled_Tile_ID,
	stacks:   int,
	zoom:     f64,
	now:      time.Tick,
	moving:   bool,
	byte_cap: u64,
	// Whether to render the drapes, rather than only to note those that would
	// draw as drawn.
	render:   bool,
	// Whether the surface lights the stack.
	lit:      bool,
	// How far east the center is, and the bearing and the pitch, in degrees.
	east:     f64,
	bearing:  f64,
	pitch:    f64,
	// How what fails the frame starts; "" for a frame that doesn't fail.
	fails:    string,
}

lifecycle_frame :: proc(
	t: ^testing.T,
	self: ^Lifecycle,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	desc: Lifecycle_Frame,
	loc := #caller_location,
) {
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	resize_err := transform_resize(&transform, {512, 512})
	testing.expectf(t, resize_err == nil, "resizes: %v", resize_err, loc = loc)
	testing.expect(t, transform_set_limits(&transform, camera_limits_fixed()) == nil, loc = loc)
	// At (0.3, 0.31) in the world square.
	camera := Camera_Options {
		center  = location(t, 56.27947291667037, -72.0 + desc.east),
		zoom    = desc.zoom,
		bearing = desc.bearing,
		pitch   = desc.pitch,
	}
	transform_jump_to(&transform, &camera)
	view := &transform.state.view
	cover := cover_of(view, desc.tiles[0])
	defer terrain_cover_destroy(&cover)
	clear(&cover.tiles)
	for id in desc.tiles {
		append(&cover.tiles, Terrain_Tile{id = id})
	}
	frame := render_frame_make(view, desc.moving, desc.now)
	defer render_frame_destroy(&frame)
	size := mln_gfx.Size{512, 512}
	target := Paint_Target {
		pixel_ratio     = 1.0,
		renderable_size = size,
		scissor_rect    = mln_gfx.scissor_whole(size),
	}
	parameters := paint_parameters_make(context_, &self.clip_masks, &self.layer_composite, &frame, target)
	defer paint_parameters_destroy(&parameters)

	layer := &self.layer.render_layer
	self.layer.updates, self.layer.reused = 0, 0
	drapes_begin(&self.drapes, view, view_projection_matrix(view), 1.0, &cover, desc.stacks, desc.byte_cap, 4096)
	if desc.stacks > 0 {
		drapes_key_layer(&self.drapes, 0, layer, nil, desc.lit, nil)
	}
	drapes_choose(&self.drapes, &parameters, self.global_state, desc.now, true)
	if desc.stacks > 0 {
		drapes_update_layer(&self.drapes, 0, gpu, &parameters, layer, nil, {})
	}
	drapes_finish_update(&self.drapes, context_)
	drapes_upload(&self.drapes, gpu, &parameters)
	if desc.render {
		drapes_render(&self.drapes, gpu, &parameters)
	} else {
		for &drape in self.drapes.drapes {
			for &stack in drape.stacks {
				if stack.updated {
					if drawn, ok := &stack.drawn.?; ok {
						drape_key_destroy(drawn)
					}
					stack.drawn = stack.key
					stack.key = drape_key_default()
				}
			}
		}
	}
	draw_context_destroy_released(context_, gpu)
	failure, failed := resources_device_take_failure(&context_.device).?
	testing.expectf(
		t,
		failed == (desc.fails != "") && strings.has_prefix(failure, desc.fails),
		"the frame failed: %q, not %q",
		failure,
		desc.fails,
		loc = loc,
	)
}

// Expects the drapes that have a texture, and those that the last frame drew,
// all of stack 0, to be of `textured` and `drawn`.
expect_drapes :: proc(
	t: ^testing.T,
	self: ^Lifecycle,
	textured, drawn: []Overscaled_Tile_ID,
	loc := #caller_location,
) {
	lists := [2][]Drapes_Textured_Result{drapes_textured(&self.drapes), drapes_drawn(&self.drapes)}
	for expected, i in ([2][]Overscaled_Tile_ID{textured, drawn}) {
		actual := lists[i]
		defer delete(actual, context.allocator)
		same := len(actual) == len(expected)
		if same {
			for id, j in expected {
				same &&= actual[j] == Drapes_Textured_Result{id, 0}
			}
		}
		testing.expectf(
			t,
			same,
			"%s: expected %v, got %v",
			"drawn" if i == 1 else "textured",
			expected,
			actual,
			loc = loc,
		)
	}
	testing.expect_value(t, self.layer.updates, len(drawn), loc = loc)
}

@(test)
port__render__terrain__drapes__lifecycle_defers_stands_in_and_recycles :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_lifecycle(
		t,
		proc(t: ^testing.T, self: ^Lifecycle, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			drapes := &self.drapes
			t0 := time.Tick{1_000_000_000}
			at :: proc(t0: time.Tick, ms: int) -> time.Tick {
				return time.tick_add(t0, time.Duration(ms) * time.Millisecond)
			}
			parent := tile_of(2, 1, 1, 0)
			// In the cover's order, not that of their distances from the center.
			children := [4]Overscaled_Tile_ID {
				tile_of(3, 3, 3, 0),
				tile_of(3, 3, 2, 0),
				tile_of(3, 2, 3, 0),
				tile_of(3, 2, 2, 0),
			}
			desc := Lifecycle_Frame {
				tiles    = {parent},
				stacks   = 1,
				zoom     = 3.0,
				now      = t0,
				moving   = true,
				byte_cap = max(u64),
			}

			// A new drape draws, and has a texture of twice its tile's side.
			lifecycle_frame(t, self, gpu, context_, desc)
			expect_drapes(t, self, {parent}, {parent})
			testing.expect_value(t, drapes.repaint, Repaint(Repaint_Idle{}))
			sizes := drapes_sizes(drapes)
			defer delete(sizes, context.allocator)
			testing.expect_value(t, len(sizes), 1)
			testing.expect_value(t, sizes[0], Drapes_Sizes_Result{parent, 1024})
			texture, coords, ok := drapes_texture(drapes, 0, parent)
			testing.expect(t, ok && texture != nil)
			testing.expect_value(t, coords, [4]f32{1.0, 0.0, 0.0, 0.0})
			_, _, ok = drapes_texture(drapes, 1, parent)
			testing.expect(t, !ok)
			meshes := drapes_meshes(drapes, 0)
			testing.expect_value(t, len(meshes), 1)
			testing.expect(t, slice.equal(meshes[0].meshes[:], []i64{objects_mesh_seq(&self.layer.mesh)}))
			for mesh in meshes {
				delete(mesh.meshes)
			}
			delete(meshes, context.allocator)

			// The same frame again draws nothing.
			desc.now = at(t0, 16)
			lifecycle_frame(t, self, gpu, context_, desc)
			expect_drapes(t, self, {parent}, {})

			// A small zoom defers the drape until the zoom settles.
			desc.now, desc.zoom = at(t0, 32), 3.25
			lifecycle_frame(t, self, gpu, context_, desc)
			expect_drapes(t, self, {parent}, {})
			testing.expect_value(t, drapes.repaint, Repaint(Repaint_At(at(t0, 132))))
			desc.now = at(t0, 132)
			lifecycle_frame(t, self, gpu, context_, desc)
			expect_drapes(t, self, {parent}, {parent})

			// The children of a tile take its place: the two nearest draw, and the
			// others show its texture.
			desc.now, desc.tiles = at(t0, 148), children[:]
			lifecycle_frame(t, self, gpu, context_, desc)
			expect_drapes(t, self, {children[2], children[3]}, {children[2], children[3]})
			testing.expect_value(t, drapes.repaint, Repaint(Repaint_Now{}))
			testing.expect_value(t, drapes_retired_count(drapes), 1)
			stand_ins := drapes_stand_ins(drapes)
			defer delete(stand_ins, context.allocator)
			testing.expect_value(t, len(stand_ins), 2)
			testing.expect_value(t, stand_ins[0], Drapes_Stand_Ins_Result{children[0], 0, {0.5, 0.5, 0.5, 0.0}})
			testing.expect_value(t, stand_ins[1], Drapes_Stand_Ins_Result{children[1], 0, {0.5, 0.5, 0.0, 0.0}})
			texture, coords, ok = drapes_texture(drapes, 0, children[1])
			testing.expect(t, ok && texture != nil)
			testing.expect_value(t, coords, [4]f32{0.5, 0.5, 0.0, 0.0})

			// They draw in the next, after which the parent's is kept.
			desc.now = at(t0, 164)
			lifecycle_frame(t, self, gpu, context_, desc)
			expect_drapes(t, self, children[:], children[:2])
			testing.expect_value(t, drapes_retired_count(drapes), 0)
			testing.expect_value(t, drapes_cached_count(drapes), 1)
			testing.expect_value(t, drapes_pooled_count(drapes), 0)

			// Another state of the style draws them all again, two a frame.
			state := self.global_state
			self.global_state = support.arc_create(mln_style.Shared_Global_State_Map{})
			support.arc_release(state)
			drapes_redraw(drapes)
			desc.now = at(t0, 180)
			lifecycle_frame(t, self, gpu, context_, desc)
			expect_drapes(t, self, children[:], children[:])

			// The drapes of the tiles that leave are kept.
			desc.now, desc.tiles, desc.zoom = at(t0, 196), children[2:3], 3.3
			lifecycle_frame(t, self, gpu, context_, desc)
			testing.expect_value(t, drapes_retired_count(drapes), 0)
			testing.expect_value(t, drapes_cached_count(drapes), 3)
			testing.expect_value(t, drapes_pooled_count(drapes), 0)

			// A byte cap that they are over drops them.
			desc.now, desc.byte_cap = at(t0, 212), held_bytes({1024}, {1})
			lifecycle_frame(t, self, gpu, context_, desc)
			testing.expect_value(t, drapes_cached_count(drapes), 0)
			testing.expect_value(t, drapes_pooled_count(drapes), 0)

			// A layer that draws nothing any more leaves no texture.
			self.layer.draws = false
			drapes_redraw(drapes)
			desc.now = at(t0, 228)
			lifecycle_frame(t, self, gpu, context_, desc)
			testing.expect_value(t, self.layer.updates, 1)
			_, _, ok = drapes_texture(drapes, 0, children[2])
			testing.expect(t, !ok)

			// Without stacks, nothing is left.
			desc.now, desc.stacks, desc.moving = at(t0, 1000), 0, false
			lifecycle_frame(t, self, gpu, context_, desc)
			testing.expect_value(t, drapes_stacks(drapes), 0)
			testing.expect_value(t, drapes_pooled_count(drapes), 0)
		},
	)
}

// A frame of the drapes, `ms` after the first, that updates `updates` of them.
expect_updates :: proc(
	t: ^testing.T,
	self: ^Lifecycle,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	desc: Lifecycle_Frame,
	ms: int,
	updates: int,
	loc := #caller_location,
) {
	desc := desc
	desc.now = lifecycle_time(ms)
	lifecycle_frame(t, self, gpu, context_, desc, loc)
	testing.expect_value(t, self.layer.updates, updates, loc = loc)
}

lifecycle_time :: proc(ms: int) -> time.Tick {
	return time.Tick{1_000_000_000 + i64(ms) * 1_000_000}
}

// Has every drape hold what a layer of other values drew, which can still stand
// in for what the frame's would draw.
make_stale :: proc(self: ^Lifecycle) {
	for &drape in self.drapes.drapes {
		for &stack in drape.stacks {
			if drawn, ok := &stack.drawn.?; ok {
				erased_evaluated_layer_release(drawn.layers[0].evaluated)
				drawn.layers[0].evaluated = nil
			}
		}
	}
}

// The tile at zoom 2 over the center, and its children, not in the order of
// their distances from the center: the last two are the nearest.
FAMILY_PARENT :: Overscaled_Tile_ID {
	overscaled_z = 2,
	canonical = {z = 2, x = 1, y = 1},
}

family_children :: proc() -> [4]Overscaled_Tile_ID {
	return {tile_of(3, 3, 3, 0), tile_of(3, 3, 2, 0), tile_of(3, 2, 3, 0), tile_of(3, 2, 2, 0)}
}

// Two frames, in one stack at zoom 3 while the camera moves, after which two
// children have a drape and two show their parent's.
family_frames :: proc(
	t: ^testing.T,
	self: ^Lifecycle,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	loc := #caller_location,
) {
	children := family_children()
	desc := Lifecycle_Frame {
		tiles    = {FAMILY_PARENT},
		stacks   = 1,
		zoom     = 3.0,
		moving   = true,
		byte_cap = max(u64),
	}
	expect_updates(t, self, gpu, context_, desc, 0, 1, loc)
	desc.tiles = children[:]
	expect_updates(t, self, gpu, context_, desc, 16, 2, loc)
	testing.expect_value(t, drapes_retired_count(&self.drapes), 1, loc = loc)
}

drape_key_clone :: proc(key: ^Drape_Key) -> Drape_Key {
	clone := key^
	clone.layers = slice.clone_to_dynamic(key.layers[:])
	for layer in clone.layers {
		mln_style.erased_layer_style_retain(layer.style)
		erased_evaluated_layer_retain(layer.evaluated)
	}
	clone.tiles = slice.clone_to_dynamic(key.tiles[:])
	support.arc_retain(key.global_state)
	return clone
}

// A drape draws again where what it was drawn from differs from its key, in any
// of what the key tells, and what zoomed a little defers only where nothing
// but what the zoom changes does.
@(test)
port__render__terrain__drapes__a_drape_draws_again_for_what_its_key_tells :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_lifecycle(
		t,
		proc(t: ^testing.T, self: ^Lifecycle, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			Change :: struct {
				what:  string,
				// Whether the drape draws again.
				draws: bool,
				// Whether it could wait for the end of a zoom.
				waits: bool,
				apply: proc(drawn: ^Drape_Key),
			}
			changes := [?]Change {
				{"nothing", false, true, proc(drawn: ^Drape_Key) {}},
				{"the lighting", true, false, proc(drawn: ^Drape_Key) {drawn.lit = true}},
				{"the light under a blend", true, false, proc(drawn: ^Drape_Key) {drawn.blend_light = [4]f32{}}},
				{"a tile", true, false, proc(drawn: ^Drape_Key) {append(&drawn.tiles, Tile_Stamp{})}},
				{"the bearing", true, false, proc(drawn: ^Drape_Key) {drawn.bearing = 1.0}},
				{"no paint values", true, false, proc(drawn: ^Drape_Key) {drawn.paint = nil}},
				{"the zoom of the paint values", true, true, proc(drawn: ^Drape_Key) {
						paint := &drawn.paint.?
						paint.map_zoom += 1.0
					}},
				{"the aspect ratio", true, false, proc(drawn: ^Drape_Key) {
						paint := &drawn.paint.?
						paint.aspect_ratio += 1.0
					}},
				{"the pixel ratio", true, true, proc(drawn: ^Drape_Key) {
						paint := &drawn.paint.?
						paint.pixel_ratio += 1.0
					}},
				{"the camera's distance", true, false, proc(drawn: ^Drape_Key) {
						paint := &drawn.paint.?
						paint.camera_to_center_distance += 1.0
					}},
				{"the symbols' fade", true, false, proc(drawn: ^Drape_Key) {
						paint := &drawn.paint.?
						paint.symbol_fade_change += 1.0
					}},
				{"the horizon", true, false, proc(drawn: ^Drape_Key) {
						paint := &drawn.paint.?
						paint.shows_horizon = 1 - paint.shows_horizon
					}},
				{"another layer", true, false, proc(drawn: ^Drape_Key) {
						resize(&drawn.layers, len(drawn.layers) + 1)
					}},
				{"a layer's values", true, true, proc(drawn: ^Drape_Key) {
						erased_evaluated_layer_release(drawn.layers[0].evaluated)
						drawn.layers[0].evaluated = nil
					}},
				{"a layer's tiles", true, false, proc(drawn: ^Drape_Key) {drawn.layers[0].tiles += 1}},
				{"a layer's resources", true, false, proc(drawn: ^Drape_Key) {drawn.layers[0].resources[0] += 1}},
				{"a layer's requested resources", true, false, proc(drawn: ^Drape_Key) {
						drawn.layers[0].resources[1] += 1
					}},
				{"a layer's style", false, false, proc(drawn: ^Drape_Key) {
						mln_style.erased_layer_style_release(drawn.layers[0].style)
						drawn.layers[0].style = nil
					}},
				{"a layer's passes", false, false, proc(drawn: ^Drape_Key) {drawn.layers[0].passes ~= PASSES_ALL}},
				{"the global state", false, false, proc(drawn: ^Drape_Key) {
						support.arc_release(drawn.global_state)
						drawn.global_state = nil
					}},
				{"a transition", false, false, proc(drawn: ^Drape_Key) {drawn.has_transition = true}},
				{"a little zoom", false, true, proc(drawn: ^Drape_Key) {drawn.zoom -= 0.49}},
				{"half a zoom", false, false, proc(drawn: ^Drape_Key) {drawn.zoom -= 0.5}},
			}
			tile := FAMILY_PARENT
			desc := Lifecycle_Frame {
				tiles    = {tile},
				stacks   = 1,
				zoom     = 3.0,
				byte_cap = max(u64),
			}
			expect_updates(t, self, gpu, context_, desc, 0, 1)
			stack := &self.drapes.drapes[0].stacks[0]
			for change in changes {
				drawn := &stack.drawn.?
				key := drape_key_clone(drawn)
				defer drape_key_destroy(&key)
				change.apply(drawn)
				testing.expectf(
					t,
					drape_key_same_except_zoom(&key, drawn) == change.waits &&
					drape_key_same_except_zoom(drawn, &key) == change.waits,
					"%s: expected to wait: %v",
					change.what,
					change.waits,
				)
				lifecycle_frame(t, self, gpu, context_, desc)
				testing.expectf(
					t,
					self.layer.updates == int(change.draws),
					"%s: %d drawn",
					change.what,
					self.layer.updates,
				)
				testing.expect_value(t, self.layer.reused, self.layer.updates)
				if !change.draws {
					// It has what it was drawn from back.
					drape_key_destroy(&stack.drawn.?)
					stack.drawn = drape_key_clone(&key)
				}
			}
		},
	)
}

// A bucket that changed draws again the drapes that show it, in their own copy of
// the world or their source tile's, and drops the retired ones that do.
@(test)
port__render__terrain__drapes__a_changed_bucket_draws_its_drapes_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_lifecycle(t, proc(t: ^testing.T, self: ^Lifecycle, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		drapes := &self.drapes
		family_frames(t, self, gpu, context_)
		own, other := simple_identity_make(), simple_identity_make()
		near, nearest := &drapes.drapes[2].stacks[0], &drapes.drapes[3].stacks[0]
		retired := &drapes.retired[0].stacks[0].?
		shows :: proc(key: ^Drape_Key, bucket: Simple_Identity, source_wrap: i16) {
			append(&key.tiles, Tile_Stamp{tile = FAMILY_PARENT, source_wrap = source_wrap, bucket = bucket})
		}
		shows(&near.drawn.?, own, 0)
		shows(&nearest.drawn.?, other, 1)
		shows(&retired.drawn, other, 0)
		mark :: proc(drapes: ^Drapes, bucket: Simple_Identity, wrap: Maybe(i16)) {
			changed := changed_buckets_default()
			defer changed_buckets_destroy(&changed)
			if copy_, ok := wrap.?; ok {
				changed_buckets_mark_wrap(&changed, bucket, copy_, BUCKET_CHANGES_ALL)
			} else {
				changed_buckets_mark(&changed, bucket, BUCKET_CHANGES_ALL)
			}
			drapes_mark_changed(drapes, &changed)
		}
		mark(drapes, simple_identity_make(), nil)
		mark(drapes, own, 1)
		mark(drapes, other, 2)
		testing.expect(t, near.drawn != nil && nearest.drawn != nil && drapes.retired[0].stacks[0] != nil)
		mark(drapes, other, 1)
		testing.expect(t, near.drawn != nil && nearest.drawn == nil && drapes.retired[0].stacks[0] != nil)
		mark(drapes, other, 0)
		testing.expect(t, near.drawn != nil && drapes.retired[0].stacks[0] == nil)
		mark(drapes, own, nil)
		testing.expect(t, near.drawn == nil && near.texture != nil)
	})
}

// Begins a frame of `tiles`, up to the layers' keys.
begin_drapes :: proc(
	t: ^testing.T,
	self: ^Lifecycle,
	tiles: []Overscaled_Tile_ID,
	stacks := 1,
	bearing := 0.0,
	on_globe := false,
) {
	transform := transform_make(.Height_Only)
	defer transform_destroy(&transform)
	testing.expect(t, transform_resize(&transform, {512, 512}) == nil)
	testing.expect(t, transform_set_limits(&transform, camera_limits_fixed()) == nil)
	camera := Camera_Options {
		center  = location(t, 30.0, 20.0),
		zoom    = 3.0,
		bearing = bearing,
	}
	if on_globe {
		transform_set_projection(&transform, view_projection_vertical_perspective())
	}
	transform_jump_to(&transform, &camera)
	cover := cover_of(&transform.state.view, tiles[0])
	defer terrain_cover_destroy(&cover)
	for id in tiles[1:] {
		append(&cover.tiles, Terrain_Tile{id = id})
	}
	view := &transform.state.view
	drapes_begin(&self.drapes, view, view_projection_matrix(view), 1.0, &cover, stacks, max(u64), 4096)
}

// `drapes_begin` starts the keys afresh, and what it drops goes to the retired
// drapes or the pool; `drapes_key_layer` keys what the layer tells.
@(test)
port__render__terrain__drapes__a_frame_begins_with_fresh_keys :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_lifecycle(
		t,
		proc(t: ^testing.T, self: ^Lifecycle, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			drapes := &self.drapes
			children := family_children()

			// The tiles are in the order of their ids, and what the last frame keyed is
			// gone.
			family_frames(t, self, gpu, context_)
			testing.expect_value(t, len(drapes.tiles), 4)
			testing.expect(t, slice.is_sorted_by_cmp(drapes.tiles[:], overscaled_tile_id_cmp))
			stack := &drapes.drapes[0].stacks[0]
			stack.key.bearing, stack.key.lit, stack.key.has_transition = 1.0, true, true
			stack.by_zoom, stack.crossfading, stack.zoom_deferred, stack.budget_deferred = true, true, true, true
			begin_drapes(t, self, children[:])
			testing.expect(t, !drapes.globe)
			stack = &drapes.drapes[0].stacks[0]
			testing.expect(t, stack.key.bearing == nil && !stack.key.lit && !stack.key.has_transition)
			testing.expect(t, stack.key.global_state == nil && len(stack.key.layers) == 0 && stack.stand_in == nil)
			testing.expect(t, !stack.by_zoom && !stack.crossfading && !stack.zoom_deferred && !stack.budget_deferred)

			// The layer's evaluation, transitions and crossfades, which a layer over it
			// doesn't undo.
			base := self.layer.base
			layer := &self.layer.render_layer
			base.evaluation.drapes_by_bearing = true
			append(&stack.key.tiles, Tile_Stamp{})
			drapes_key_layer(drapes, 0, layer, nil, true, nil)
			testing.expect(t, stack.key.lit && stack.key.bearing == nil && !stack.by_zoom)
			testing.expect_value(t, stack.key.layers[0].tiles, 0)
			self.layer.crossfades = true
			drapes_key_layer(drapes, 0, layer, nil, false, nil)
			self.layer.crossfades = false
			testing.expect(t, !stack.key.lit && stack.key.bearing != nil && stack.by_zoom && stack.crossfading)
			testing.expect(t, !stack.key.has_transition)
			self.layer.transitions = true
			drapes_key_layer(drapes, 0, layer, nil, false, nil)
			self.layer.transitions = false
			testing.expect(t, stack.key.has_transition)
			drapes_key_layer(drapes, 0, layer, nil, false, nil)
			testing.expect(t, stack.key.has_transition && stack.crossfading)
			testing.expect_value(t, len(stack.key.layers), 4)
			begin_drapes(t, self, children[:], bearing = 90.0)
			drapes_key_layer(drapes, 0, layer, nil, false, nil)
			bearing, _ := drapes.drapes[0].stacks[0].key.bearing.?
			testkit.expect_abs_diff_eq(t, abs(bearing), 1.5707963267948966, epsilon = 1e-12)
			base.evaluation.drapes_by_bearing = false

			// Of another number of stacks, the retired drapes' textures and those of the
			// tiles that leave go to the pool, and the rest stay.
			testing.expect_value(t, drapes_pooled_count(drapes), 0)
			begin_drapes(t, self, {children[0], children[3]}, stacks = 2)
			testing.expect_value(t, drapes_retired_count(drapes), 0)
			testing.expect_value(t, drapes_pooled_count(drapes), 2)
			testing.expect_value(t, len(drapes.drapes[1].stacks), 2)
			testing.expect(t, drapes.drapes[1].stacks[0].texture != nil)
			begin_drapes(t, self, {children[3]}, on_globe = true)
			testing.expect(t, drapes.globe)
			testing.expect_value(t, len(drapes.drapes[0].stacks), 1)

			// A drape that must draw again has nothing to stand in with: its texture goes
			// to the pool.
			drapes_redraw(drapes)
			begin_drapes(t, self, {children[0]})
			testing.expect_value(t, drapes_retired_count(drapes), 0)
			testing.expect_value(t, drapes_pooled_count(drapes), 3)
		},
	)
}

// A tile that comes back while its retired drape still stands in takes it, and
// retires it again.
@(test)
port__render__terrain__drapes__a_tile_retires_once :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_lifecycle(t, proc(t: ^testing.T, self: ^Lifecycle, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
		drapes := &self.drapes
		children := family_children()
		family_frames(t, self, gpu, context_)
		desc := Lifecycle_Frame {
			tiles    = {FAMILY_PARENT, children[0], children[1]},
			stacks   = 1,
			zoom     = 3.0,
			moving   = true,
			byte_cap = max(u64),
		}
		expect_updates(t, self, gpu, context_, desc, 32, 2)
		testing.expect_value(t, drapes_retired_count(drapes), 0)
		testing.expect_value(t, drapes_cached_count(drapes), 2)
		testing.expect_value(t, drapes_pooled_count(drapes), 0)
		begin_drapes(t, self, children[:2])
		testing.expect_value(t, drapes_retired_count(drapes), 1)
		testing.expect_value(t, drapes_pooled_count(drapes), 0)
	})
}

// Of the retired ancestors, the deepest stands in, and those that don't go.
@(test)
port__render__terrain__drapes__the_deepest_ancestor_stands_in :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_lifecycle(
		t,
		proc(t: ^testing.T, self: ^Lifecycle, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			drapes := &self.drapes
			children := family_children()
			desc := Lifecycle_Frame {
				tiles    = {FAMILY_PARENT, tile_of(1, 0, 0, 0)},
				stacks   = 1,
				zoom     = 3.0,
				moving   = true,
				byte_cap = max(u64),
			}
			expect_updates(t, self, gpu, context_, desc, 0, 2)
			desc.tiles = children[:]
			expect_updates(t, self, gpu, context_, desc, 16, 2)
			testing.expect_value(t, drapes_retired_count(drapes), 1)
			stand_ins := drapes_stand_ins(drapes)
			defer delete(stand_ins, context.allocator)
			testing.expect_value(t, len(stand_ins), 2)
			testing.expect_value(t, stand_ins[0], Drapes_Stand_Ins_Result{children[0], 0, {0.5, 0.5, 0.5, 0.0}})

			// What makes every drape draw again leaves none.
			drapes.last_zoom_moved_at = desc.now
			drapes_redraw(drapes)
			testing.expect_value(t, drapes_retired_count(drapes), 0)
			testing.expect(t, drapes.last_zoom_moved_at == nil)
			for drape in drapes.drapes {
				testing.expect(t, drape.stacks[0].stand_in == nil && drape.stacks[0].drawn == nil)
			}
		},
	)
}

// Stale drapes that can stand in draw two a frame while the camera moves or
// something else is under way, the nearest first, and all at once else.
@(test)
port__render__terrain__drapes__stale_drapes_stagger_while_something_moves :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_lifecycle(
		t,
		proc(t: ^testing.T, self: ^Lifecycle, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			drapes := &self.drapes
			self.layer.base.evaluation.drapes_by_zoom = false
			desc := Lifecycle_Frame {
				tiles    = {tile_of(3, 0, 0, 0), tile_of(3, 1, 1, 0), tile_of(3, 3, 2, 0)},
				stacks   = 1,
				zoom     = 3.0,
				byte_cap = max(u64),
			}
			f :: expect_updates
			f(t, self, gpu, context_, desc, 0, 3)
			f(t, self, gpu, context_, desc, 10, 0)
			make_stale(self)
			f(t, self, gpu, context_, desc, 20, 3)

			// The camera moves; what's left draws in the next frame.
			make_stale(self)
			desc.moving = true
			f(t, self, gpu, context_, desc, 30, 2)
			testing.expect_value(t, drapes.repaint, Repaint(Repaint_Now{}))
			desc.moving = false
			f(t, self, gpu, context_, desc, 40, 1)
			testing.expect_value(t, drapes.repaint, Repaint(Repaint_Idle{}))

			// It moved in the frame before, by any of what it is.
			moves := [3]proc(desc: ^Lifecycle_Frame) {
				proc(desc: ^Lifecycle_Frame) {desc.bearing += 10.0},
				proc(desc: ^Lifecycle_Frame) {desc.pitch += 10.0},
				proc(desc: ^Lifecycle_Frame) {desc.east += 1.0},
			}
			for move, i in moves {
				at := 100 + 100 * i
				move(&desc)
				f(t, self, gpu, context_, desc, at, 0)
				testing.expect(t, drapes.camera_changing)
				make_stale(self)
				f(t, self, gpu, context_, desc, at + 10, 2)
				testing.expect(t, !drapes.camera_changing)
				f(t, self, gpu, context_, desc, at + 20, 1)
			}

			// It zoomed two frames in a row, a moment ago.
			desc.zoom = 3.1
			f(t, self, gpu, context_, desc, 500, 0)
			testing.expect(t, drapes.zoom_changing && drapes.last_zoom_moved_at == nil)
			desc.zoom = 3.2
			f(t, self, gpu, context_, desc, 510, 0)
			f(t, self, gpu, context_, desc, 520, 0)
			testing.expect(t, drapes.zoom_changing && drapes.camera_changing)
			make_stale(self)
			f(t, self, gpu, context_, desc, 640, 2)
			f(t, self, gpu, context_, desc, 650, 1)
			// A zoom that ends a gesture isn't one under way.
			f(t, self, gpu, context_, desc, 700, 0)
			testing.expect(t, !drapes.zoom_changing)
			desc.moving = true
			f(t, self, gpu, context_, desc, 710, 0)
			desc.moving, desc.zoom = false, 3.0
			f(t, self, gpu, context_, desc, 720, 0)
			testing.expect(t, !drapes.zoom_changing)
			f(t, self, gpu, context_, desc, 730, 0)

			// Drapes wait since the frame before.
			desc.tiles = {
				tile_of(3, 0, 0, 0),
				tile_of(3, 1, 1, 0),
				tile_of(3, 3, 2, 0),
				tile_of(3, 3, 3, 0),
				tile_of(3, 5, 5, 0),
			}
			f(t, self, gpu, context_, desc, 800, 2)
			make_stale(self)
			desc.moving = true
			f(t, self, gpu, context_, desc, 810, 2)
			desc.moving = false
			f(t, self, gpu, context_, desc, 820, 2)
			f(t, self, gpu, context_, desc, 830, 1)

			// Their tiles changed, or a layer crossfades.
			for &drape in drapes.drapes {
				drawn := &drape.stacks[0].drawn.?
				append(&drawn.tiles, Tile_Stamp{})
			}
			f(t, self, gpu, context_, desc, 900, 2)
			f(t, self, gpu, context_, desc, 910, 2)
			f(t, self, gpu, context_, desc, 920, 1)
			self.layer.crossfades = true
			make_stale(self)
			f(t, self, gpu, context_, desc, 1000, 2)
			self.layer.crossfades = false
			f(t, self, gpu, context_, desc, 1010, 2)
			f(t, self, gpu, context_, desc, 1020, 1)

			// A nearer new drape, which has nothing to show, or one that nothing can
			// stand in for, counts against the two.
			nearest := tile_of(3, 2, 2, 0)
			desc.tiles = {tile_of(3, 0, 0, 0), tile_of(3, 1, 1, 0), tile_of(3, 3, 2, 0), nearest}
			make_stale(self)
			desc.moving = true
			f(t, self, gpu, context_, desc, 1100, 2)
			testing.expect(t, drapes.drapes[3].stacks[0].updated && drapes.drapes[2].stacks[0].updated)
			f(t, self, gpu, context_, desc, 1110, 2)
			f(t, self, gpu, context_, desc, 1120, 0)
			make_stale(self)
			drawn := &drapes.drapes[3].stacks[0].drawn.?
			drawn.layers[0].resources[0] += 1
			f(t, self, gpu, context_, desc, 1130, 2)
			testing.expect(t, drapes.drapes[3].stacks[0].updated && drapes.drapes[2].stacks[0].updated)
		},
	)
}

// A drape waits for the end of a zoom of less than half a level.
@(test)
port__render__terrain__drapes__a_drape_waits_for_the_end_of_a_zoom :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_lifecycle(
		t,
		proc(t: ^testing.T, self: ^Lifecycle, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			drapes := &self.drapes
			desc := Lifecycle_Frame {
				tiles    = {FAMILY_PARENT},
				stacks   = 1,
				zoom     = 3.0,
				moving   = true,
				byte_cap = max(u64),
			}
			f :: expect_updates
			f(t, self, gpu, context_, desc, 0, 1)
			desc.zoom = 3.1
			f(t, self, gpu, context_, desc, 16, 0)
			// The frames in which the zoom rests don't put its end off.
			f(t, self, gpu, context_, desc, 32, 0)
			testing.expect_value(t, drapes.repaint, Repaint(Repaint_At(lifecycle_time(116))))
			// The end of the gesture is that of the zoom.
			desc.moving = false
			f(t, self, gpu, context_, desc, 48, 1)

			// Without a gesture, as when the application sets the camera in each frame,
			// the second zoom in a row tells that it zooms.
			desc.zoom = 3.2
			f(t, self, gpu, context_, desc, 200, 1)
			desc.zoom = 3.3
			f(t, self, gpu, context_, desc, 216, 0)
			testing.expect_value(t, drapes.repaint, Repaint(Repaint_At(lifecycle_time(316))))
			f(t, self, gpu, context_, desc, 315, 0)
			f(t, self, gpu, context_, desc, 316, 1)
			testing.expect_value(t, drapes.repaint, Repaint(Repaint_Idle{}))
		},
	)
}

// The byte cap lowers the drapes' sides, counting the drapes that wait, and
// drops the retired ones where they don't fit beside the others.
@(test)
port__render__terrain__drapes__the_byte_cap_sizes_and_drops :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_lifecycle(
		t,
		proc(t: ^testing.T, self: ^Lifecycle, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			drapes := &self.drapes
			children := family_children()
			expect_sizes :: proc(t: ^testing.T, drapes: ^Drapes, expected: []u32, loc := #caller_location) {
				sizes := drapes_sizes(drapes)
				defer delete(sizes, context.allocator)
				equal := len(sizes) == len(expected)
				if equal {
					for size, i in expected {
						equal &&= sizes[i].size == size
					}
				}
				testing.expectf(t, equal, "expected %v, got %v", expected, sizes, loc = loc)
			}
			side_of :: proc(drapes: ^Drapes, index: int) -> u32 {
				texture, _ := drapes.drapes[index].stacks[0].texture.?
				return texture.size
			}
			f :: expect_updates

			// The two that wait count as the others do.
			desc := Lifecycle_Frame {
				tiles    = {FAMILY_PARENT},
				stacks   = 1,
				zoom     = 3.0,
				moving   = true,
				byte_cap = max(u64),
			}
			f(t, self, gpu, context_, desc, 0, 1)
			desc.tiles, desc.byte_cap = children[:], held_bytes({1024}, {4}) - 1
			f(t, self, gpu, context_, desc, 16, 2)
			expect_sizes(t, drapes, {1024, 1024, 1024, 512})
			testing.expect_value(t, side_of(drapes, 2), 1024)
			testing.expect_value(t, side_of(drapes, 3), 512)
			testing.expect_value(t, drapes_retired_count(drapes), 1)

			// The retired drape doesn't fit: nothing waits.
			desc.tiles, desc.byte_cap = {FAMILY_PARENT}, max(u64)
			drapes_redraw(drapes)
			f(t, self, gpu, context_, desc, 32, 1)
			desc.tiles, desc.byte_cap = children[:], held_bytes({512}, {4})
			f(t, self, gpu, context_, desc, 48, 4)
			expect_sizes(t, drapes, {512, 512, 512, 512})
			testing.expect_value(t, drapes_retired_count(drapes), 0)
			testing.expect_value(t, drapes.repaint, Repaint(Repaint_Idle{}))

			// Drapes that may be larger grow two a frame while the camera moves, and
			// those that must be smaller shrink at once.
			desc.byte_cap = max(u64)
			f(t, self, gpu, context_, desc, 64, 2)
			testing.expect_value(t, drapes.repaint, Repaint(Repaint_Now{}))
			testing.expect_value(t, [2]u32{side_of(drapes, 0), side_of(drapes, 3)}, [2]u32{512, 1024})
			f(t, self, gpu, context_, desc, 80, 2)
			testing.expect_value(t, [2]u32{side_of(drapes, 0), side_of(drapes, 3)}, [2]u32{1024, 1024})
			f(t, self, gpu, context_, desc, 96, 0)
			desc.byte_cap = held_bytes({512}, {4})
			f(t, self, gpu, context_, desc, 112, 4)
			testing.expect_value(t, [2]u32{side_of(drapes, 0), side_of(drapes, 3)}, [2]u32{512, 512})

			// A drape that the surface lights takes half the side, for which the cap counts it.
			desc.tiles, desc.lit = children[:1], true
			desc.byte_cap = held_bytes({512}, {1})
			f(t, self, gpu, context_, desc, 128, 1)
			expect_sizes(t, drapes, {1024})
			testing.expect_value(t, side_of(drapes, 0), 512)
			desc.byte_cap = max(u64)
			drapes_redraw(drapes)
			f(t, self, gpu, context_, desc, 144, 1)
			testing.expect_value(t, side_of(drapes, 0), 512)
		},
	)
}

// The drapes of the last tiles that left the view are kept until the camera has
// been at rest for a while, and a tile that comes back shows its own again.
@(test)
port__render__terrain__drapes__tiles_out_of_view_keep_their_drapes :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_lifecycle(
		t,
		proc(t: ^testing.T, self: ^Lifecycle, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			drapes := &self.drapes
			row: [15]Overscaled_Tile_ID
			for &id, x in row {
				id = tile_of(4, u32(x), 0, 0)
			}
			desc := Lifecycle_Frame {
				tiles    = row[:],
				stacks   = 1,
				zoom     = 3.0,
				moving   = true,
				byte_cap = max(u64),
			}
			f :: expect_updates
			f(t, self, gpu, context_, desc, 0, 15)
			// Twelve drapes of 1024 texels a side are what 64 MiB hold: two of the
			// fourteen go.
			desc.tiles = row[:1]
			desc.east = 1.0
			f(t, self, gpu, context_, desc, 1000, 0)
			testing.expect_value(t, drapes_cached_count(drapes), 12)
			testing.expect_value(t, drapes_pooled_count(drapes), 2)
			testing.expect_value(t, drapes.repaint, Repaint(Repaint_At(lifecycle_time(1100))))

			// The last to leave comes back without a draw, and one that went draws.
			kept := drapes.cached[11].tile
			gone: Overscaled_Tile_ID
			find: for id in row[1:] {
				for entry in drapes.cached {
					if entry.tile == id {
						continue find
					}
				}
				gone = id
			}
			desc.tiles = {row[0], kept}
			f(t, self, gpu, context_, desc, 1010, 0)
			testing.expect_value(t, drapes_cached_count(drapes), 11)
			desc.tiles = {row[0], gone}
			f(t, self, gpu, context_, desc, 1020, 1)
			testing.expect_value(t, drapes_cached_count(drapes), 12)
			testing.expect_value(t, drapes.cached[11].tile, kept)

			// A changed bucket takes the drapes that show it with it, and a repaint that
			// a layer asks for keeps the others from standing in.
			bucket := simple_identity_make()
			drawn, _ := &drapes.cached[0].stacks[0].?
			append(&drawn.drawn.tiles, Tile_Stamp{bucket = bucket})
			changed := changed_buckets_default()
			defer changed_buckets_destroy(&changed)
			changed_buckets_mark(&changed, bucket, BUCKET_CHANGES_ALL)
			drapes_mark_changed(drapes, &changed)
			testing.expect_value(t, drapes_cached_count(drapes), 11)
			drapes_mark_repainting(drapes, 0)
			for entry in drapes.cached {
				slot, _ := entry.stacks[0].?
				testing.expect(t, slot.drawn.has_transition)
			}

			// They go 5 s after the camera moved last.
			f(t, self, gpu, context_, desc, 5990, 0)
			testing.expect_value(t, drapes_cached_count(drapes), 11)
			testing.expect_value(t, drapes.repaint, Repaint(Repaint_At(lifecycle_time(6000))))
			f(t, self, gpu, context_, desc, 6000, 0)
			testing.expect_value(t, drapes_cached_count(drapes), 0)
			testing.expect_value(t, drapes.repaint, Repaint(Repaint_Idle{}))
		},
	)
}

// A few textures wait in the pool for another drape while the camera moves.
@(test)
port__render__terrain__drapes__the_pool_keeps_a_few_textures_for_a_moment :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_lifecycle(
		t,
		proc(t: ^testing.T, self: ^Lifecycle, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			drapes := &self.drapes
			row: [8]Overscaled_Tile_ID
			for &id, x in row {
				id = tile_of(3, u32(x), 0, 0)
			}
			desc := Lifecycle_Frame {
				tiles    = row[:],
				stacks   = 1,
				zoom     = 3.0,
				moving   = true,
				byte_cap = max(u64),
			}
			f :: expect_updates
			f(t, self, gpu, context_, desc, 0, 8)
			desc.tiles = {tile_of(3, 2, 2, 0)}
			// What the drapes show is out of date, so none is kept for its tile.
			drapes_redraw(drapes)
			f(t, self, gpu, context_, desc, 10, 1)
			testing.expect_value(t, drapes_cached_count(drapes), 0)
			// Six of the eight, less the one that the new drape took.
			testing.expect_value(t, drapes_pooled_count(drapes), 5)
			testing.expect_value(t, drapes.repaint, Repaint(Repaint_At(lifecycle_time(110))))
			drapes_redraw(drapes)
			testing.expect_value(t, drapes.repaint, Repaint(Repaint_At(lifecycle_time(110))))

			// A drape without draws gives back its own, which starts the moment again; it
			// stays as it is while nothing changes.
			self.layer.draws = false
			f(t, self, gpu, context_, desc, 60, 1)
			testing.expect_value(t, drapes_pooled_count(drapes), 6)
			testing.expect_value(t, drapes.repaint, Repaint(Repaint_At(lifecycle_time(160))))
			f(t, self, gpu, context_, desc, 159, 0)
			testing.expect_value(t, drapes_pooled_count(drapes), 6)
			f(t, self, gpu, context_, desc, 160, 0)
			testing.expect_value(t, drapes_pooled_count(drapes), 0)
			testing.expect_value(t, drapes.repaint, Repaint(Repaint_Idle{}))

			// Once nothing moves, they go.
			self.layer.draws = true
			drapes_redraw(drapes)
			f(t, self, gpu, context_, desc, 200, 1)
			self.layer.draws = false
			drapes_redraw(drapes)
			f(t, self, gpu, context_, desc, 210, 1)
			testing.expect_value(t, drapes_pooled_count(drapes), 1)
			desc.moving = false
			f(t, self, gpu, context_, desc, 220, 0)
			testing.expect_value(t, drapes_pooled_count(drapes), 0)
		},
	)
}

// A layer that first asks for a repaint as it makes its draws leaves nothing that
// can stand in for the next frame's.
@(test)
port__render__terrain__drapes__a_layer_that_asks_for_a_repaint_keeps_its_drapes_from_waiting :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_lifecycle(
		t,
		proc(t: ^testing.T, self: ^Lifecycle, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			drapes := &self.drapes
			children := family_children()
			elsewhere := tile_of(3, 6, 6, 0)
			desc := Lifecycle_Frame {
				tiles    = {FAMILY_PARENT, elsewhere},
				stacks   = 1,
				zoom     = 3.0,
				moving   = true,
				byte_cap = max(u64),
			}
			expect_updates(t, self, gpu, context_, desc, 0, 2)
			tiles := [5]Overscaled_Tile_ID{children[0], children[1], children[2], children[3], elsewhere}
			desc.tiles = tiles[:]
			self.layer.repaint_after = Repaint(Repaint_Now{})
			expect_updates(t, self, gpu, context_, desc, 16, 2)
			for i in 2 ..< 5 {
				drawn, ok := drapes.drapes[i].stacks[0].drawn.?
				testing.expectf(t, ok && drawn.has_transition, "the drape %d", i)
			}
			testing.expect_value(t, drapes_retired_count(drapes), 1)
			retired, _ := drapes.retired[0].stacks[0].?
			testing.expect(t, retired.drawn.has_transition)

			// Nothing waits on the retired drape any more.
			expect_updates(t, self, gpu, context_, desc, 32, 2)
			testing.expect_value(t, drapes_retired_count(drapes), 0)
		},
	)
}

// What the drapes of a side draw with goes with the last of them, and the stats
// count every texture that the GPU has. A frame that fails draws its drape again.
@(test)
port__render__terrain__drapes__targets_and_failures :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_lifecycle(
		t,
		proc(t: ^testing.T, self: ^Lifecycle, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			fake := container_of(gpu, Fake_Gpu, "gpu")
			drapes := &self.drapes
			children := family_children()
			stats := &context_.device.stats.terrain
			f :: expect_updates
			desc := Lifecycle_Frame {
				tiles    = {FAMILY_PARENT},
				stacks   = 1,
				zoom     = 3.0,
				moving   = true,
				byte_cap = held_bytes({512}, {1}),
				render   = true,
			}

			// Without a depth and stencil, no drape of the side draws.
			fake.next_texture_creation_error = mln_gfx.Gpu_Error_Out_Of_Memory("a depth")
			desc.fails = "Making the drapes' depth and stencil failed: "
			f(t, self, gpu, context_, desc, 0, 1)
			testing.expect_value(t, len(fake.passes), 0)
			desc.fails = ""
			f(t, self, gpu, context_, desc, 10, 1)
			testing.expect_value(t, stats.drapes_drawn, 1)
			testing.expect_value(t, len(drapes.targets), 1)
			texture, _, _ := drapes_texture(drapes, 0, FAMILY_PARENT)
			made := draw_context_texture(context_, texture)
			testing.expect_value(t, made.size, mln_gfx.Size{512, 512})
			sampler := made.sampler
			testing.expect(t, sampler.filter == .Linear && sampler.wrap_u == .Clamp && sampler.wrap_v == .Clamp)
			testing.expect(t, sampler.max_anisotropy == 16 && sampler.mipmapped && sampler.compare == nil)

			// The larger drape draws with others.
			desc.byte_cap = max(u64)
			f(t, self, gpu, context_, desc, 20, 1)
			testing.expect_value(t, len(drapes.targets), 1)
			testing.expect_value(t, drapes.targets[0].side, 1024)

			// The parent's counts while the children show it.
			desc.tiles = children[:]
			f(t, self, gpu, context_, desc, 30, 2)
			drapes_count(drapes, context_)
			testing.expect_value(t, stats.drapes, 3)
			// The smaller texture that the parent drew into before is in the pool.
			testing.expect_value(t, drapes_pooled_count(drapes), 1)
			testing.expect_value(t, u64(stats.mem_drapes), held_bytes({1024, 512}, {3, 1}) - depth_bytes(512))

			// A drape that fails to draw is drawn again in the next frame.
			f(t, self, gpu, context_, desc, 40, 2)
			testing.expect_value(t, stats.drapes_drawn, 6)
			desc.tiles = {tile_of(3, 5, 5, 0)}
			drapes_redraw(drapes)
			f(t, self, gpu, context_, desc, 200, 1)
			// By then the pool has none left.
			f(t, self, gpu, context_, desc, 310, 0)
			testing.expect_value(t, drapes_pooled_count(drapes), 0)
			desc.tiles = {tile_of(3, 5, 5, 0), tile_of(3, 6, 6, 0)}
			fake.next_texture_creation_error = mln_gfx.Gpu_Error_Out_Of_Memory("a texture")
			desc.fails = "Making a drape's texture failed: "
			f(t, self, gpu, context_, desc, 400, 1)
			testing.expect_value(t, stats.drapes_drawn, 7)
			desc.fails = ""
			f(t, self, gpu, context_, desc, 410, 1)
			testing.expect_value(t, stats.drapes_drawn, 8)

			// No drape that draws, no depth and stencil made for it.
			targets := &drapes.targets[0]
			gpu_texture_destroy(&targets.depth_stencil.?)
			targets.depth_stencil = nil
			f(t, self, gpu, context_, desc, 420, 0)
			testing.expect(t, drapes.targets[0].depth_stencil == nil)
		},
	)
}

// The bytes of the depth and stencil of a side.
depth_bytes :: proc(side: u32) -> u64 {
	return attachment_bytes({side, side}, .Depth24_Plus_Stencil8)
}

// The drape of a layer that blends in the shader draws into the layer
// composite's frame texture, which a second pass copies into the drape's.
@(test)
port__render__terrain__drapes__lifecycle_renders_and_counts :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_lifecycle(
		t,
		proc(t: ^testing.T, self: ^Lifecycle, gpu: ^mln_gfx.Gpu, context_: ^Draw_Context) {
			fake := container_of(gpu, Fake_Gpu, "gpu")
			drapes := &self.drapes
			tiles := [2]Overscaled_Tile_ID{tile_of(3, 2, 2, 0), tile_of(3, 3, 2, 0)}
			desc := Lifecycle_Frame {
				tiles    = tiles[:],
				stacks   = 1,
				zoom     = 3.0,
				now      = time.Tick{1_000_000_000},
				byte_cap = max(u64),
				render   = true,
			}
			lifecycle_frame(t, self, gpu, context_, desc)
			expect_drapes(t, self, tiles[:], tiles[:])
			testing.expect_value(t, len(fake.passes), 2)
			for tile in tiles {
				texture, _, _ := drapes_texture(drapes, 0, tile)
				generations, mipmapped := fake_gpu_mip_generations(
					fake,
					draw_context_gpu_texture(context_, texture).id,
				)
				testing.expect(t, mipmapped)
				testing.expect_value(t, generations, 1)
			}
			drapes_count(drapes, context_)
			stats := &context_.device.stats.terrain
			testing.expect_value(t, stats.drapes, 2)
			testing.expect_value(t, stats.drapes_drawn, 2)
			testing.expect_value(t, u64(stats.mem_drapes), held_bytes({1024, 1024}, {1, 1}))

			// Nothing changed: no pass.
			lifecycle_frame(t, self, gpu, context_, desc)
			expect_drapes(t, self, tiles[:], {})
			testing.expect_value(t, len(fake.passes), 2)

			// The frame's copy, its backdrop's and the drape's own passes.
			self.layer.composite = composite_of(1.0, .Multiply)
			drapes_redraw(drapes)
			desc.tiles = tiles[:1]
			lifecycle_frame(t, self, gpu, context_, desc)
			expect_drapes(t, self, tiles[:1], tiles[:1])
			testing.expect(t, len(fake.passes) > 4)
			testing.expect_value(t, stats.drapes_drawn, 3)
			drapes_count(drapes, context_)
			testing.expect_value(t, stats.drapes, 1)
			testing.expect(t, u64(stats.mem_drapes) > held_bytes({1024}, {1}))
		},
	)
}

// Calls `replay` with each case of the replay oracle's corpus of `function`
// (testdata/replay/<function>.md), whose corpus has `cases`, up to the first
// that differs.
replay_corpus :: proc(
	t: ^testing.T,
	function: string,
	cases: int,
	replay: proc(t: ^testing.T, line: int, test: string, input, output: serde_json.Value) -> bool,
) {
	path := testkit.package_file(strings.concatenate({"testdata/replay/", function, ".jsonl"}, context.temp_allocator))
	text, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(read_err))
		return
	}
	defer delete(text)
	rest := string(text)
	line_number := 0
	for line in strings.split_lines_iterator(&rest) {
		line_number += 1
		doc: serde_json.Document
		defer serde_json.document_destroy(&doc)
		if err := serde_json.document_parse(&doc, line); err != nil {
			testing.expectf(t, false, "line %d is not JSON", line_number)
			return
		}
		test, _ := serde_json.value_as_str(replay_member(doc.root, "test"))
		if !replay(t, line_number, test, replay_member(doc.root, "in"), replay_member(doc.root, "out")) {
			return
		}
		free_all(context.temp_allocator)
	}
	testing.expect_value(t, line_number, cases)
}

@(test)
port__render__terrain__drapes__replay_lit_drape_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_corpus(
		t,
		"lit_drape_size",
		4,
		proc(t: ^testing.T, line: int, test: string, input, output: serde_json.Value) -> bool {
			tile_size := u16(replay_int(replay_member(input, "tile_size")))
			max_texture_size := u32(replay_int(replay_member(input, "max_texture_size")))
			expected := u32(replay_int(output))
			actual := lit_drape_size(tile_size, max_texture_size)
			return testing.expectf(
				t,
				actual == expected,
				"line %d (%s): expected %v, got %v",
				line,
				test,
				expected,
				actual,
			)
		},
	)
}

@(test)
port__render__terrain__drapes__replay_held_bytes_with_lit :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_corpus(
		t,
		"held_bytes_with_lit",
		29,
		proc(t: ^testing.T, line: int, test: string, input, output: serde_json.Value) -> bool {
			expected := replay_u64(output)
			actual := held_bytes_with_lit(
				replay_ints(u32, replay_member(input, "sizes")),
				replay_ints(int, replay_member(input, "held_plain")),
				replay_ints(int, replay_member(input, "held_lit")),
				u32(replay_int(replay_member(input, "largest_lit"))),
			)
			return testing.expectf(
				t,
				actual == expected,
				"line %d (%s): expected %d, got %d",
				line,
				test,
				expected,
				actual,
			)
		},
	)
}

@(test)
port__render__terrain__drapes__replay_cap_sizes_with_lit :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_corpus(
		t,
		"cap_sizes_with_lit",
		29,
		proc(t: ^testing.T, line: int, test: string, input, output: serde_json.Value) -> bool {
			sizes := replay_ints(u32, replay_member(input, "sizes"))
			cap_sizes_with_lit(
				sizes,
				replay_ints(int, replay_member(input, "held_plain")),
				replay_ints(int, replay_member(input, "held_lit")),
				u32(replay_int(replay_member(input, "largest_lit"))),
				replay_u64(replay_member(input, "cap")),
			)
			expected := replay_ints(u32, output)
			return testing.expectf(
				t,
				slice.equal(sizes, expected),
				"line %d (%s): expected %v, got %v",
				line,
				test,
				expected,
				sizes,
			)
		},
	)
}

// The ranking of tiles that `drapes_choose` makes, nearest the view's center
// first.
@(test)
port__render__terrain__drapes__replay_drapes_order :: proc(t: ^testing.T) {
	testkit.begin(t)
	replay_corpus(
		t,
		"drapes_order",
		83,
		proc(t: ^testing.T, line: int, test: string, input, output: serde_json.Value) -> bool {
			Ranking :: struct {
				tiles:  []Overscaled_Tile_ID,
				center: [2]f64,
				globe:  bool,
			}
			tiles := replay_array(replay_member(input, "tiles"))
			center := replay_array(replay_member(input, "center"))
			ranking := Ranking {
				tiles = make([]Overscaled_Tile_ID, len(tiles), context.temp_allocator),
			}
			ranking.globe, _ = replay_member(input, "globe").(bool)
			ranking.center.x, _ = serde_json.value_as_f64(center[0])
			ranking.center.y, _ = serde_json.value_as_f64(center[1])
			order := make([]int, len(tiles), context.temp_allocator)
			for value, i in tiles {
				id := replay_ints(i64, value)
				ranking.tiles[i] = Overscaled_Tile_ID {
					overscaled_z = u8(id[0]),
					wrap         = i16(id[1]),
					canonical    = {u8(id[2]), u32(id[3]), u32(id[4])},
				}
				order[i] = i
			}
			mln_style.sort_indices_by(order, proc(a, b: int, ranking: ^Ranking) -> slice.Ordering {
					return support.total_cmp(
						tile_distance_sq(ranking.tiles[a], ranking.center, ranking.globe),
						tile_distance_sq(ranking.tiles[b], ranking.center, ranking.globe),
					)
				}, &ranking)
			expected := replay_ints(int, output)
			return testing.expectf(
				t,
				slice.equal(order, expected),
				"line %d (%s): expected %v, got %v",
				line,
				test,
				expected,
				order,
			)
		},
	)
}

// The member `key` of `v`, or null.
replay_member :: proc(v: serde_json.Value, key: string) -> serde_json.Value {
	member, _ := serde_json.value_get(v, key)
	return member
}

replay_array :: proc(v: serde_json.Value) -> []serde_json.Value {
	array, _ := v.(serde_json.Array)
	return array[:]
}

replay_int :: proc(v: serde_json.Value) -> i64 {
	i, _ := serde_json.value_as_i64(v)
	return i
}

// A list of integers, in temp memory.
replay_ints :: proc($T: typeid, v: serde_json.Value) -> []T {
	values := replay_array(v)
	ints := make([]T, len(values), context.temp_allocator)
	for value, i in values {
		ints[i] = T(replay_int(value))
	}
	return ints
}

// A `u64`, which the corpus writes as a decimal string.
replay_u64 :: proc(v: serde_json.Value) -> u64 {
	text, _ := serde_json.value_as_str(v)
	value, _ := strconv.parse_u64_of_base(text, 10)
	return value
}

// A layer's tiles in a drape's key are those that change what it draws, in the
// order of their ids.
@(test)
port__render__terrain__drapes__a_key_has_the_tiles_that_draw :: proc(t: ^testing.T) {
	testkit.begin(t)
	id :: proc(wrap: i16, z: u8, x, y: u32) -> Overscaled_Tile_ID {
		return overscaled_tile_id_make(z, wrap, mln_style.canonical_tile_id_make(z, x, y))
	}
	bucket := simple_identity_make()
	first := Tile_Stamp{}
	above := Tile_Stamp {
		tile   = id(0, 2, 1, 1),
		bucket = bucket,
	}
	beside := Tile_Stamp {
		tile   = id(0, 2, 0, 1),
		bucket = bucket,
	}
	fading := Tile_Stamp {
		tile   = id(0, 3, 0, 2),
		fading = true,
	}
	covering := Tile_Stamp {
		tile = id(0, 3, 2, 2),
	}
	covering_copy := Tile_Stamp {
		tile = id(1, 3, 2, 2),
	}
	empty := Tile_Stamp {
		tile = id(0, 3, 7, 7),
	}
	Case :: struct {
		tiles, flat, globe: []Tile_Stamp,
	}
	cases := [?]Case {
		{},
		{tiles = {empty}},
		{tiles = {fading}, flat = {fading}, globe = {fading}},
		{tiles = {empty, covering}},
		{
			tiles = {covering_copy, empty, covering, above, fading, beside},
			flat = {beside, above, fading, covering},
			globe = {beside, above, fading, covering, covering_copy},
		},
	}
	for &case_, index in cases {
		for globe in ([2]bool{false, true}) {
			tiles := make([dynamic]Tile_Stamp, context.temp_allocator)
			append(&tiles, first)
			append(&tiles, ..case_.tiles)
			canonicalize_layer_tiles(&tiles, 1, globe)
			want := case_.globe if globe else case_.flat
			testing.expectf(t, slice.equal(tiles[1:], want), "%d, %v: %v, not %v", index, globe, tiles[1:], want)
			testing.expect_value(t, tiles[0], first)
		}
	}
}
