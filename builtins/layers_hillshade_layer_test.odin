#+test
#+private file
package mln_builtins

import "base:intrinsics"
import "core:math"
import "core:mem"
import "core:testing"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// The world of `crs`. Takes ownership of `crs`; free the result with
// `mln_style.world_mapping_destroy`.
mapping_of :: proc(crs: mln_style.Crs) -> mln_style.World_Mapping {
	return mln_style.world_mapping_make(support.arc_create(crs, mln_style.crs_destroy))
}

// The slopes are scaled by the width of the map's world: the equator's
// length on a Mercator map, and `extent_at_zoom0 * meters_per_unit` of
// another CRS.
@(test)
layers__hillshade__layer__tests__the_slopes_are_prepared_for_the_width_of_the_maps_world :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Mercator's world is the equator's length, 40,075,016.69 m.
	mercator_world := mln_style.World_Mapping{}
	mercator := log2_world_width(&mercator_world)
	testkit.expect_abs_diff_eq(t, mercator, f32(25.2562), epsilon = 2e-6)
	// The identity's world is 180 units wide, with meters_per_unit = 1.0 -> log2(180) ≈ 7.491853.
	identity := mapping_of(mln_style.crs_identity())
	defer mln_style.world_mapping_destroy(&identity)
	testkit.expect_abs_diff_eq(t, log2_world_width(&identity), f32(7.491_853), epsilon = 1e-6)
	// Doubling meters_per_unit adds 1.0 to log2_world_width.
	crs := mln_style.crs_identity()
	crs.meters_per_unit = 2.0
	scaled := mapping_of(crs)
	defer mln_style.world_mapping_destroy(&scaled)
	testkit.expect_abs_diff_eq(t, log2_world_width(&scaled), f32(8.491_853), epsilon = 1e-6)
}

@(test)
layers__hillshade__layer__tests__prepared_slopes_uses_rg8_and_releases_dem_once_held :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_resources(
		t,
		proc(t: ^testing.T, res: ^mln_engine.Resources) {
			image := mln_style.bitmap_image_make(mln_style.Premultiplied, mln_style.Size{8, 8})
			dem_image := mln_style.shared_premultiplied_image_create(image)
			defer support.arc_release(dem_image)
			geometry := Masked_Tile_Geometry {
				globe_meshes = globe_tile_mesh_cache_make(),
			}
			defer masked_tile_geometry_destroy(&geometry)
			quad := masked_tile_geometry_quad(&geometry, res)
			shader := mln_engine.resources_shader_key(res, &programs_hillshade_prepare, {}, .Mercator)
			slopes := prepared_slopes_make(res, {6, 6}, dem_image, shader, quad)
			defer prepared_slopes_destroy(&slopes)

			format, ok := mln_engine.target_format(&slopes.target, res)
			testing.expect(t, ok)
			testing.expect_value(t, format, mln_gfx.Texture_Format.Rg8_Unorm)
			testing.expect(t, prepared_slopes_sync(&slopes, res, dem_image, &geometry) != nil)
			testing.expect(t, slopes.prepare != nil)

			// Once the target holds its slopes, the DEM's texture and the mesh go.
			mln_engine.resources_set_target_holds(res, &slopes.target, true)
			testing.expect(t, prepared_slopes_sync(&slopes, res, dem_image, &geometry) == nil)
			testing.expect(t, slopes.prepare == nil)

			// A target that lost its contents has them made again.
			mln_engine.resources_set_target_holds(res, &slopes.target, false)
			testing.expect(t, prepared_slopes_sync(&slopes, res, dem_image, &geometry) != nil)
			testing.expect(t, slopes.prepare != nil)
		},
	)
}

@(test)
layers__hillshade__layer__tests__rotated_light_dirs_match_direct_trig :: proc(t: ^testing.T) {
	testkit.begin(t)
	alt := mln_style.deg2radf(45.0)
	az := mln_style.deg2radf(335.0)
	bearing := mln_style.deg2radf(37.5)
	dirs := [1][4]f32{light_dir(alt, az)}
	sin_az, cos_az := support.sin_cos(az)
	azimuth_dir := [2]f32{-sin_az, cos_az}
	rotate_light_dirs(dirs[:], &azimuth_dir, bearing)
	expected := light_dir(alt, az - bearing)
	for actual, i in dirs[0] {
		testkit.expect_abs_diff_eq(t, actual, expected[i], epsilon = 1e-6)
	}
	sin_rotated, cos_rotated := support.sin_cos(az - bearing)
	testkit.expect_abs_diff_eq(t, azimuth_dir[0], -sin_rotated, epsilon = 1e-6)
	testkit.expect_abs_diff_eq(t, azimuth_dir[1], cos_rotated, epsilon = 1e-6)
}

// The block has the transforms of the drapes that the surface composites under and
// over the slopes, and the layer's own says whether there are any.
@(test)
layers__hillshade__layer__tests__surface_shading_encodes_neighbor_composite_coords_and_flags :: proc(t: ^testing.T) {
	testkit.begin(t)
	layer := hillshade_surface_shading_default()
	shading := &layer.surface_shading
	testing.expect(t, mln_engine.surface_shading_composites_neighbors(shading))
	standard := Maybe(mln_gfx.Define)(mln_gfx.Define(HILLSHADE_STANDARD_DEFINE))
	testing.expect_value(t, mln_engine.surface_shading_define(shading), standard)
	layer.props.method = i32(mln_style.Hillshade_Method_Type.Basic)
	testing.expect_value(t, mln_engine.surface_shading_define(shading), nil)
	layer.props.method = i32(mln_style.Hillshade_Method_Type.Standard)
	tile := mln_style.canonical_tile_id_make(4, 2, 3)

	mln_engine.surface_shading_set_neighbors(shading, true, true)
	testing.expect_value(t, layer.props.has_below, 1)
	testing.expect_value(t, layer.props.has_above, 1)
	mln_engine.surface_shading_set_neighbors(shading, true, false)
	testing.expect_value(t, layer.props.has_below, 1)
	testing.expect_value(t, layer.props.has_above, 0)

	for coords in ([?][2][4]f32{{}, {{0.5, 0.25, 0.75, 0.0}, {0.25, 0.5, 0.125, 0.0}}}) {
		bytes_ := make([dynamic]u8, context.temp_allocator)
		mln_engine.surface_shading_write_tile_block(shading, tile, coords[0], coords[1], &bytes_)
		block: Hillshade_Tile_Props_UBO
		if !testing.expect_value(t, len(bytes_), size_of(block)) do return
		copy(mem.ptr_to_bytes(&block), bytes_[:])
		testing.expect_value(t, block.below_coords, coords[0])
		testing.expect_value(t, block.above_coords, coords[1])
	}
}

// The slot that the layer binds is the program's.
@(test)
port__layers__hillshade__layer__const_asserts :: proc(t: ^testing.T) {
	testkit.begin(t)
	slot, ok := mln_gfx.program_texture_slot(&programs_hillshade, "image")
	testing.expect(t, ok)
	testing.expect_value(t, slot, HILLSHADE_LAYER_IMAGE_SLOT)
}

// The engine's `Transform_Parameters` and `Render_Layer_Base`, whose names it
// keeps to itself.
Transform_Parameters :: intrinsics.type_elem_type(
	intrinsics.type_field_type(mln_engine.Layer_Frame, "transform_params"),
)
Render_Layer_Base :: intrinsics.type_elem_type(
	intrinsics.type_field_type(mln_engine.Tile_Cx(mln_style.Hillshade), "base"),
)

// The evaluation of a hillshade of exaggeration 0.5, without lights, whose
// light is anchored to `anchor`. The caller releases it with
// `support.arc_release` and gives it its lists, which it doesn't own.
evaluation_of :: proc(
	anchor: mln_style.Hillshade_Illumination_Anchor_Type,
) -> ^mln_engine.Evaluated_Layer(mln_style.Hillshade) {
	layer := support.arc_create(mln_engine.Evaluated_Layer(mln_style.Hillshade){})
	layer.paint.hillshade_exaggeration = f32(0.5)
	layer.paint.hillshade_illumination_anchor = anchor
	return layer
}

// A list of `values` in temp memory.
numbers :: proc(values: ..f32) -> mln_style.Number_Array {
	list := make([dynamic]f32, context.temp_allocator)
	append(&list, ..values)
	return mln_style.number_array_make(list)
}

// A list of opaque grays in temp memory.
grays :: proc(values: ..f32) -> mln_style.Color_Array {
	list := make([dynamic]mln_style.Color, context.temp_allocator)
	for value in values {
		append(&list, mln_style.Color{value, value, value, 1.0})
	}
	return mln_style.color_array_make(list)
}

// The premultiplied opaque gray `value`.
gray :: proc(value: f32) -> [4]f32 {
	return {value, value, value, 1.0}
}

// A 512 px square Mercator view of the null island at zoom 1, whose camera has
// `bearing` degrees. Free it with `mln_engine.view_destroy`.
view_at :: proc(t: ^testing.T, bearing: f64) -> mln_engine.View {
	camera := mln_engine.CAMERA_DEFAULT
	camera.zoom = 1.0
	camera.bearing = bearing
	camera.fov = 36.87
	map_view := mln_engine.Map_View {
		camera = camera,
		extent = mln_engine.Logical_Extent{size = {512, 512}, scale_factor = 1.0},
		viewport = mln_engine.VIEWPORT_DEFAULT,
		projection = mln_engine.view_projection_mercator(),
	}
	defer mln_engine.map_view_destroy(&map_view)
	state, err := mln_engine.map_view_to_state(&map_view)
	defer mln_engine.transform_state_destroy(&state)
	if !testing.expect(t, err == nil) {
		testing.fail_now(t)
	}
	return mln_engine.view_clone(&state.view)
}

// The lists of the lights' properties are as long as the longest, the shorter
// ones repeating their last value; the block holds the first four lights, and a
// layer without values has one light.
@(test)
port__layers__hillshade__layer__shorter_light_lists_repeat_their_last_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	hillshade := &render_hillshade_layer_type
	view := view_at(t, 0.0)
	defer mln_engine.view_destroy(&view)
	frame := mln_engine.Layer_Frame {
		view = &view,
	}
	Case :: struct {
		directions, altitudes: mln_style.Number_Array,
		highlights, shadows:   mln_style.Color_Array,
		expected_directions:   [4]f32,
		expected_altitudes:    [4]f32,
		expected_highlights:   [4][4]f32,
		expected_shadows:      [4][4]f32,
		num_lights:            i32,
	}
	cases := [?]Case {
		{
			directions = numbers(10.0, 20.0),
			altitudes = numbers(45.0),
			highlights = grays(0.25, 0.5),
			shadows = grays(0.125, 0.25, 0.75),
			expected_directions = {10.0, 20.0, 20.0, 0.0},
			expected_altitudes = {45.0, 45.0, 45.0, 0.0},
			expected_highlights = {gray(0.25), gray(0.5), gray(0.5), {}},
			expected_shadows = {gray(0.125), gray(0.25), gray(0.75), {}},
			num_lights = 3,
		},
		// Past four, only the directions count the lights.
		{
			directions = numbers(1.0, 2.0, 3.0, 4.0, 5.0),
			altitudes = numbers(30.0, 60.0),
			highlights = grays(0.5),
			shadows = grays(),
			expected_directions = {1.0, 2.0, 3.0, 4.0},
			expected_altitudes = {30.0, 60.0, 60.0, 60.0},
			expected_highlights = {gray(0.5), gray(0.5), gray(0.5), gray(0.5)},
			expected_shadows = {},
			num_lights = 5,
		},
		{
			directions = numbers(7.0),
			altitudes = numbers(1.0, 2.0, 3.0, 4.0, 5.0),
			highlights = grays(),
			shadows = grays(0.5),
			expected_directions = {7.0, 7.0, 7.0, 7.0},
			expected_altitudes = {1.0, 2.0, 3.0, 4.0},
			expected_highlights = {},
			expected_shadows = {gray(0.5), gray(0.5), gray(0.5), gray(0.5)},
			num_lights = 4,
		},
		{num_lights = 1},
	}
	for c in cases {
		evaluated := evaluation_of(.Viewport)
		defer support.arc_release(evaluated)
		evaluated.paint.hillshade_illumination_direction = c.directions
		evaluated.paint.hillshade_illumination_altitude = c.altitudes
		evaluated.paint.hillshade_highlight_color = c.highlights
		evaluated.paint.hillshade_shadow_color = c.shadows
		values := mln_engine.Layer_Values(mln_style.Hillshade) {
			evaluated = evaluated,
		}
		layer := hillshade.new(&values, context.allocator)
		defer hillshade.destroy(&layer)
		testing.expect(t, hillshade.surface_shading(&layer, &values, &frame) == &layer.surface.surface_shading)
		props := layer.surface.props
		for i in 0 ..< 4 {
			expected: [4]f32
			if i < int(c.num_lights) {
				expected = light_dir(
					mln_style.deg2radf(c.expected_altitudes[i]),
					mln_style.deg2radf(c.expected_directions[i]),
				)
			}
			testing.expect_value(t, props.light_dirs[i], expected)
		}
		testing.expect_value(t, props.highlights, c.expected_highlights)
		testing.expect_value(t, props.shadows, c.expected_shadows)
		testing.expect_value(t, props.num_lights, c.num_lights)
		testing.expect_value(t, props.exaggeration, 0.5)
		testing.expect_value(t, props.standard_intensity, 1.0)
	}
}

// A light anchored to the viewport turns with the map, from the illumination
// that the layer keeps of its evaluation, which it holds until it draws with
// another.
@(test)
port__layers__hillshade__layer__a_viewport_light_turns_from_the_kept_illumination :: proc(t: ^testing.T) {
	testkit.begin(t)
	hillshade := &render_hillshade_layer_type
	first := evaluation_of(.Viewport)
	defer support.arc_release(first)
	first.paint.hillshade_illumination_direction = numbers(30.0, 60.0)
	second := evaluation_of(.Viewport)
	defer support.arc_release(second)
	second.paint.hillshade_illumination_direction = numbers(120.0)
	values := mln_engine.Layer_Values(mln_style.Hillshade) {
		evaluated = first,
	}
	layer := hillshade.new(&values, context.allocator)
	defer {
		hillshade.destroy(&layer)
		testing.expect_value(t, support.arc_strong_count(second), 1)
	}
	for bearing in ([?]f64{0.0, 90.0, 45.0}) {
		view := view_at(t, bearing)
		defer mln_engine.view_destroy(&view)
		frame := mln_engine.Layer_Frame {
			view = &view,
		}
		hillshade.surface_shading(&layer, &values, &frame)
		dirs := layer.surface.props.light_dirs
		for direction, i in ([?]f64{30.0, 60.0}) {
			azimuth := math.to_radians(direction + bearing)
			testkit.expect_abs_diff_eq(t, dirs[i][0], f32(math.sin(azimuth)), epsilon = 1e-6)
			testkit.expect_abs_diff_eq(t, dirs[i][1], f32(-math.cos(azimuth)), epsilon = 1e-6)
			testing.expect_value(t, dirs[i][2], 0.0)
			testkit.expect_abs_diff_eq(t, dirs[i][3], f32(azimuth), epsilon = 1e-6)
		}
		first_azimuth := math.to_radians(30.0 + bearing)
		testkit.expect_abs_diff_eq(
			t,
			layer.surface.props.azimuth_dir[0],
			f32(-math.sin(first_azimuth)),
			epsilon = 1e-6,
		)
		testkit.expect_abs_diff_eq(t, layer.surface.props.azimuth_dir[1], f32(math.cos(first_azimuth)), epsilon = 1e-6)
		// Only the lights turn.
		testing.expect_value(t, dirs[2], [4]f32{})
		testing.expect_value(t, support.arc_strong_count(first), 2)
	}
	view := view_at(t, 0.0)
	defer mln_engine.view_destroy(&view)
	frame := mln_engine.Layer_Frame {
		view = &view,
	}
	values.evaluated = second
	hillshade.surface_shading(&layer, &values, &frame)
	testing.expect_value(t, layer.surface.props.light_dirs, [4][4]f32{0 = light_dir(0.0, mln_style.deg2radf(120.0))})
	testing.expect_value(t, layer.surface.props.num_lights, 1)
	testing.expect_value(t, support.arc_strong_count(first), 1)
	testing.expect_value(t, support.arc_strong_count(second), 2)
}

// The surface shades each of its tiles with the ground's viewport frame at it,
// which it keeps while the tile stays and the world is the same. A light
// anchored to the map has no surface shading, and keeps no frame.
@(test)
port__layers__hillshade__layer__the_surface_shades_a_tile_with_its_ground_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	hillshade := &render_hillshade_layer_type
	viewport := evaluation_of(.Viewport)
	defer support.arc_release(viewport)
	map_ := evaluation_of(.Map)
	defer support.arc_release(map_)
	values := mln_engine.Layer_Values(mln_style.Hillshade) {
		evaluated = viewport,
	}
	layer := hillshade.new(&values, context.allocator)
	defer hillshade.destroy(&layer)
	view := view_at(t, 0.0)
	defer mln_engine.view_destroy(&view)
	frame := mln_engine.Layer_Frame {
		view = &view,
	}
	shading := hillshade.surface_shading(&layer, &values, &frame)
	if !testing.expect(t, shading != nil) do return

	tile_block :: proc(
		shading: ^mln_engine.Surface_Shading,
		tile: mln_style.Canonical_Tile_ID,
	) -> Hillshade_Tile_Props_UBO {
		bytes_ := make([dynamic]u8, context.temp_allocator)
		shading.vtable.write_tile_block(shading, tile, {}, {}, &bytes_)
		ubo: Hillshade_Tile_Props_UBO
		assert(len(bytes_) == size_of(ubo))
		copy(([^]u8)(&ubo)[:size_of(ubo)], bytes_[:])
		return ubo
	}
	block_of :: proc(frame: Hillshade_Ground_Frame) -> Hillshade_Tile_Props_UBO {
		return {ground_frames = frame.corners, scale_curve = frame.scale_curve}
	}

	mercator := mln_style.World_Mapping{}
	whole := mln_style.canonical_tile_id_make(0, 0, 0)
	north := mln_style.canonical_tile_id_make(2, 1, 0)
	south := mln_style.canonical_tile_id_make(2, 1, 3)
	whole_frame := hillshade_ground_frames(whole, &mercator).viewport
	north_frame := hillshade_ground_frames(north, &mercator).viewport
	testing.expect(t, whole_frame.scale_curve != {} && north_frame != whole_frame)
	shading.vtable.set_tiles(shading, {whole, north}, &mercator)
	testing.expect_value(t, tile_block(shading, whole), block_of(whole_frame))
	testing.expect_value(t, tile_block(shading, north), block_of(north_frame))
	// A tile that the surface wasn't given.
	testing.expect_value(t, tile_block(shading, south), block_of(HILLSHADE_SQUARE_AXES))

	// The tiles that leave go, and those that stay keep their frame.
	marked := north_frame
	marked.scale_curve = {1.0, 2.0}
	layer.surface.ground_frames[north] = marked
	shading.vtable.set_tiles(shading, {north}, &mercator)
	testing.expect_value(t, len(layer.surface.ground_frames), 1)
	testing.expect_value(t, tile_block(shading, north), block_of(marked))

	// Another world has frames of its own.
	planar := mapping_of(mln_style.crs_identity())
	defer mln_style.world_mapping_destroy(&planar)
	shading.vtable.set_tiles(shading, {north}, &planar)
	testing.expect_value(t, tile_block(shading, north), block_of(hillshade_ground_frames(north, &planar).viewport))

	values.evaluated = map_
	testing.expect(t, hillshade.surface_shading(&layer, &values, &frame) == nil)
	testing.expect_value(t, len(layer.surface.ground_frames), 0)
}

// A hillshade without exaggeration draws nothing. A drape of it holds at every
// zoom, and at every bearing where its light is the map's.
@(test)
port__layers__hillshade__layer__how_it_draws_follows_the_exaggeration_and_the_anchor :: proc(t: ^testing.T) {
	testkit.begin(t)
	hillshade := &render_hillshade_layer_type
	for anchor in mln_style.Hillshade_Illumination_Anchor_Type {
		evaluated := evaluation_of(anchor)
		defer support.arc_release(evaluated)
		for exaggeration in ([?]f32{0.0, 0.25}) {
			evaluated.paint.hillshade_exaggeration = exaggeration
			evaluation := hillshade.evaluate(nil, {evaluated = evaluated})
			testing.expect_value(t, evaluation.draws, exaggeration > 0.0)
			testing.expect_value(t, evaluation.opaque, false)
			testing.expect_value(t, evaluation.drapes_by_bearing, anchor == .Viewport)
			testing.expect_value(t, evaluation.drapes_by_zoom, false)
		}
	}
}

// A tile turns its slopes with the ground's frame that its light's anchor
// takes, and lies on the pixel grid while the camera rests.
@(test)
port__layers__hillshade__layer__a_tile_draws_with_its_anchors_ground_frame :: proc(t: ^testing.T) {
	testkit.begin(t)
	view := view_at(t, 0.0)
	defer mln_engine.view_destroy(&view)
	transform := Transform_Parameters {
		view = view,
	}
	defer delete(transform.tile_projections.projections)
	frame := mln_engine.Layer_Frame {
		view             = &view,
		transform_params = &transform,
	}
	frames: Hillshade_Ground_Frames
	frames.map_ = HILLSHADE_SQUARE_AXES
	frames.map_.scale_curve = {1.0, 2.0}
	frames.viewport = HILLSHADE_SQUARE_AXES
	frames.viewport.corners[2] = {1.0, 0.0, 3.0, 4.0}
	tile := mln_engine.unwrapped_tile_id_make(1, 0, 0)
	Case :: struct {
		anchor: mln_style.Hillshade_Illumination_Anchor_Type,
		frame:  Hillshade_Ground_Frame,
	}
	for c in ([?]Case{{.Map, frames.map_}, {.Viewport, frames.viewport}}) {
		evaluated := evaluation_of(c.anchor)
		defer support.arc_release(evaluated)
		props, _ := render_hillshade_layer_uniforms(&evaluated.paint, tile, &frames, &frame)
		testing.expect_value(
			t,
			props,
			Hillshade_Tile_Props_UBO{ground_frames = c.frame.corners, scale_curve = c.frame.scale_curve},
		)
	}
}

// Lit from the viewport over terrain, the layer compiles ahead the shader of
// the surface that shades its drapes, with shadows where they fall, and lit
// where its lighting mix says or else the light.
@(test)
port__layers__hillshade__layer__the_surfaces_shader_compiles_ahead_as_the_frame_draws_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_resources(t, proc(t: ^testing.T, res: ^mln_engine.Resources) {
		SHADOWS :: mln_engine.SHADOWS_DEFINE
		LIGHTING :: mln_engine.LIGHTING_DEFINE
		INHERITS :: f32(mln_style.NO_NUMBER)
		cases := [?]struct {
			anchor:  mln_style.Hillshade_Illumination_Anchor_Type,
			env:     mln_engine.Shader_Env,
			mix:     f32,
			globe:   bool,
			defines: Maybe([]string),
			method:  mln_style.Hillshade_Method_Type,
		}{{.Viewport, {}, INHERITS, false, nil, .Standard}, {.Map, {terrain = true}, INHERITS, false, nil, .Standard}, {.Viewport, {terrain = true}, INHERITS, false, []string{}, .Standard}, {.Viewport, {terrain = true}, INHERITS, false, []string{}, .Basic}, {.Viewport, {terrain = true, globe = true, shadows = true}, INHERITS, true, []string{SHADOWS}, .Igor}, {.Viewport, {terrain = true, ground_lighting = true}, INHERITS, false, []string{LIGHTING}, .Standard}, {.Viewport, {terrain = true, ground_lighting = true}, 0.0, false, []string{}, .Standard}, {.Viewport, {terrain = true, shadows = true}, 0.5, false, []string{SHADOWS, LIGHTING}, .Standard}}
		for &c in cases {
			evaluated := evaluation_of(c.anchor)
			defer support.arc_release(evaluated)
			evaluated.paint.hillshade_lighting_mix = c.mix
			evaluated.paint.hillshade_method = c.method
			values := mln_engine.Layer_Values(mln_style.Hillshade) {
				evaluated = evaluated,
			}
			keys: [dynamic]mln_gfx.Shader_Key
			defer {
				support.destroy_list(&keys, mln_gfx.shader_key_destroy)
			}
			cx := mln_engine.Shaders_Cx(mln_style.Hillshade) {
				values     = &values,
				res        = res^,
				projection = .Mercator,
				env        = c.env,
				keys       = &keys,
			}
			render_hillshade_layer_type.shaders(nil, &cx)
			defines, has_surface := c.defines.?
			if !testing.expect_value(t, len(keys), 3 if has_surface else 2) do continue
			if !has_surface do continue
			variant: mln_gfx.Projection_Variant = .Globe if c.globe else .Mercator
			expected := mln_engine.resources_shader_key(res, &programs_terrain_hillshade, {}, variant)
			defer mln_gfx.shader_key_destroy(&expected)
			for define in defines {
				mln_gfx.shader_key_set_define(&expected, mln_gfx.Define(define), true)
			}
			standard := mln_gfx.Define(HILLSHADE_STANDARD_DEFINE)
			mln_gfx.shader_key_set_define(&expected, standard, c.method == .Standard)
			testing.expectf(t, mln_gfx.shader_key_equal(&keys[2], &expected), "%v", c)
		}
	})
}

// The layer compiles the shader that prepares the slopes and the one that
// shades them ahead, and gives a tile's value a new target only for another
// DEM, border or world.
@(test)
port__layers__hillshade__layer__a_tile_keeps_the_target_of_its_dems_slopes :: proc(t: ^testing.T) {
	testkit.begin(t)
	with_resources(
		t,
		proc(t: ^testing.T, res: ^mln_engine.Resources) {
			hillshade := &render_hillshade_layer_type
			evaluated := evaluation_of(.Map)
			defer support.arc_release(evaluated)
			values := mln_engine.Layer_Values(mln_style.Hillshade) {
				evaluated = evaluated,
			}
			layer := hillshade.new(&values, context.allocator)
			defer hillshade.destroy(&layer)

			keys: [dynamic]mln_gfx.Shader_Key
			defer {
				support.destroy_list(&keys, mln_gfx.shader_key_destroy)
			}
			shaders_cx := mln_engine.Shaders_Cx(mln_style.Hillshade) {
				values     = &values,
				res        = res^,
				projection = .Mercator,
				keys       = &keys,
			}
			hillshade.shaders(&layer, &shaders_cx)
			testing.expect_value(t, len(keys), 2)

			// A DEM of 4 texels a side, with its border of 2.
			image := mln_style.bitmap_image_make(mln_style.Premultiplied, mln_style.Size{8, 8})
			dem := mln_engine.Dem_Contents {
				id = 7,
				dem = {
					dim = 4,
					stride = 8,
					encoding = mln_style.Raster_Encoding_Mapbox{},
					image = mln_style.shared_premultiplied_image_create(image),
				},
			}
			defer support.arc_release(dem.dem.image)
			if !testing.expect(t, mln_engine.dem_contents_has_data(&dem)) do return
			render_tile := mln_engine.Render_Tile {
				id           = mln_engine.unwrapped_tile_id_make(3, 2, 1),
				overscaled_z = 3,
				mask         = mln_engine.Tile_Mask_Whole{},
			}
			tile := mln_engine.Frame_Tile(mln_engine.Dem_Tiles) {
				tile = &render_tile,
				data = &dem,
			}
			base := Render_Layer_Base {
				projection_variant = .Mercator,
			}
			cx := mln_engine.Tile_Cx(mln_style.Hillshade) {
				base   = &base,
				values = &values,
				res    = res^,
			}

			held := hillshade.tile(&layer, &cx, tile, &dem, nil)
			defer if kept, ok := &held.?; ok {
				hillshade.destroy_tile(kept)
			}
			made, ok := &held.?
			if !testing.expect(t, ok) do return
			// The slopes have a border of one texel, and the DEM one of two.
			testing.expect_value(t, mln_engine.resources_texture_size(res, &made.dem.slopes.target.texture), {6, 6})
			testing.expect_value(t, made.dem.blocks.tile_props.dimension, [2]f32{8.0, 8.0})
			testing.expect_value(t, made.dem.blocks.tile_props.zoom, 3.0)
			testing.expect_value(t, made.dem.blocks.tile_props.log2_world_width, log2_world_width(&layer.world))
			testing.expect(t, hillshade.keeps(&layer, &cx, made))
			// The shader that prepares the slopes reads exact heights.
			nearest := 0
			for chunk in res.context_.textures.chunks {
				for &slot in chunk.slots {
					if slot.held && !slot.value.render_target && slot.value.size == ({8, 8}) {
						testing.expect_value(t, slot.value.sampler.filter, mln_gfx.Texture_Filter_Type.Nearest)
						nearest += 1
					}
				}
			}
			testing.expect_value(t, nearest, 1)

			Change :: enum {
				None,
				Border,
				Contents,
				World,
			}
			planar := mapping_of(mln_style.crs_identity())
			defer mln_style.world_mapping_destroy(&planar)
			for change in Change {
				before := made.dem.slopes.target.key.holder.id
				switch change {
				case .None:
				case .Border:
					dem.generation += 1
				case .Contents:
					dem.id = 8
				case .World:
					layer.world = mln_style.world_mapping_clone(&planar)
					testing.expect(t, !hillshade.keeps(&layer, &cx, made))
				}
				previous := held
				held = nil
				held = hillshade.tile(&layer, &cx, tile, &dem, previous)
				made, ok = &held.?
				if !testing.expect(t, ok) do return
				testing.expectf(t, (made.dem.slopes.target.key.holder.id == before) == (change == .None), "%v", change)
				testing.expect_value(t, made.dem.generation, dem.generation)
				testing.expect_value(t, made.dem.log2_world_width, log2_world_width(&layer.world))
				testing.expect(t, hillshade.keeps(&layer, &cx, made))
			}

			// A frame draws the slopes into the target until it holds them, and
			// shades them in each.
			view := view_at(t, 0.0)
			defer mln_engine.view_destroy(&view)
			transform := Transform_Parameters {
				view = view,
			}
			defer delete(transform.tile_projections.projections)
			frame := mln_engine.Layer_Frame {
				view             = &view,
				transform_params = &transform,
			}
			tiles := mln_engine.tile_map_default(Hillshade_Tile, hillshade.destroy_tile)
			defer mln_engine.tile_map_destroy(&tiles)
			append(&tiles.set.ids, mln_engine.frame_tile_id(tile))
			resize(&tiles.set.states, 1)
			resize(&tiles.values, 1)
			tiles.values[0].value = held
			held = nil
			for holds in ([?]bool{false, false, true}) {
				for chunk in res.context_.targets.chunks {
					for &slot in chunk.slots {
						slot.value.holds = holds
					}
				}
				prepare_cx := mln_engine.Render_Layer_Prepare_Cx(mln_style.Hillshade, Hillshade_Tile) {
					base   = &base,
					values = &values,
					tiles  = &tiles,
					res    = res^,
					frame  = &frame,
				}
				draws := mln_engine.draws_default()
				defer mln_engine.draws_destroy(&draws)
				hillshade.prepare(&layer, &prepare_cx, {tile}, &draws)
				testing.expect_value(t, draws.frame_targets, 0 if holds else 1)
				testing.expect_value(t, len(draws.main.pending), 1)
			}
		},
	)
}
