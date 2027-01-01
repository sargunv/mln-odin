package mln_engine

import "core:math"
import "core:math/linalg"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// Pure `f64` ground-aligned oblique shadow frustum fitting and tile-matrix
// builders for flat Mercator, terrain, and globe projections.

// Maximum polar angle (in degrees) used for projecting shadow rays so
// grazing sunlight does not stretch the shadow footprint to infinity.
@(private = "file")
MAX_PROJECTION_POLAR_DEG :: f64(80.0)

// Polar angle (in degrees) where shadow intensity starts fading smoothly to
// zero as the sun approaches the horizon at 90°.
@(private = "file")
HORIZON_FADE_START_POLAR_DEG :: f64(85.0)

// Cutoff of the camera frustum along the view ray, in multiples of
// `view_camera_to_center_distance`, so pitched views concentrate shadow
// resolution near the camera instead of the far horizon.
@(private = "file")
VIEW_DISTANCE_CUTOFF_FACTOR :: f64(2.5)

// Vertical padding (in meters) added above `z_hi` and below `z_lo` so tops
// and bottoms of the elevation slab stay strictly inside `[0, 1]` depth.
@(private = "file")
SLAB_PADDING_METERS :: f64(16.0)

// Minimum vertical slab thickness (in meters) to prevent degeneracy on flat
// scenes with no tall extrusions.
@(private = "file")
MIN_SLAB_THICKNESS_METERS :: f64(64.0)

// Viewport corners and edge midpoints sampled when fitting the visible shadow
// frustum and terrain elevation range.
@(private = "file")
FRUSTUM_NDCS :: [8][2]f64 {
	{-1.0, -1.0},
	{1.0, -1.0},
	{1.0, 1.0},
	{-1.0, 1.0},
	{0.0, -1.0},
	{0.0, 1.0},
	{-1.0, 0.0},
	{1.0, 0.0},
}

// Scalar shadow parameters passed to shadow-receiving shaders.
Shadow_Params :: struct {
	// Effective shadow intensity in `[0, 1]` after horizon fade.
	intensity:        f32,
	// Neutral darkening factor for ground and terrain surfaces:
	// `intensity * d / (1 - light_intensity + d)` with `d = light_intensity * cos(polar)`.
	ground_darkening: f32,
	// Receiver normal-offset bias in meters (proportional to one shadow texel).
	normal_bias_m:    f32,
	// Constant receiver depth bias in normalized `[0, 1]` light-depth space.
	depth_bias:       f32,
	// Additional receiver depth bias scaled by `1 - N·L`.
	slope_bias:       f32,
	// Reciprocal of the shadow map resolution (`1.0 / map_size`).
	texel_size:       f32,
}

// Packed `{intensity, normal_bias_m, depth_bias, slope_bias}` for UBOs.
@(require_results)
shadow_params_packed :: proc "contextless" (self: ^Shadow_Params) -> [4]f32 {
	return {self.intensity, self.normal_bias_m, self.depth_bias, self.slope_bias}
}

// Per-frame affine shadow receiver transform shared by all tiles of a frame.
//
// Paired with `Shadow_Tile_Receiver` (`32` bytes per tile instead of `128`
// bytes for two `mat4`s):
// - Flat Mercator: `u = flat.x + pos.x * flat.z + flat_z.x * elev`,
//   `v = flat.y + pos.y * flat.w + flat_z.y * elev`,
//   `depth = flat_z.w + flat_z.z * elev`.
// - Globe: `coord = globe.xyz + vec3(dot(globe_rows[0].xyz, offset), dot(globe_rows[1].xyz, offset), dot(globe_rows[2].xyz, offset))`.
Shadow_Frame_Receiver :: struct {
	// `{shear_u, shear_v, z_scale, z_offset}` for flat Mercator elevation terms.
	flat_z:     [4]f32,
	// Rows 0..2 of the globe shadow linear 3×3 transform (`w = 0`).
	globe_rows: [3][4]f32,
}

// Per-tile affine shadow receiver coordinates (`32` bytes total).
Shadow_Tile_Receiver :: struct {
	// `{u_offset, v_offset, u_scale, v_scale}` for flat Mercator tile coordinates.
	flat:  [4]f32,
	// `{origin_u, origin_v, origin_z, 0.0}` for globe anchor-relative offsets.
	globe: [4]f32,
}

// The style's light vector in the map's local tangent frame at `view`'s center
// (`x` east, `y` south, `z` up), rotated with the viewport when
// `light.anchor == .Viewport` and projected from Earth's fixed 3D frame when
// `light.anchor == .Planet`.
//
// Note that `mln_style.position_cartesian` stores `x` and `y` pointing *away*
// from the light (in the shadow direction) and `z` pointing *up* toward the
// light, matching `fill-extrusion`'s inward normals.
@(require_results)
light_position :: proc(light: ^Evaluated_Light, view: ^View) -> [3]f32 {
	raw := mln_style.position_cartesian(mln_style.evaluated_uniform(&light.position))
	switch mln_style.evaluated_uniform(&light.anchor) {
	case .Map:
	case .Viewport:
		angle := view_bearing_rad(view) + view_roll(view) - view_north_orientation_angle(view)
		return glam.mat3_mul_vec3(glam.mat3_from_rotation_z(f32(angle)), raw)
	case .Planet:
		sun := [3]f64{-f64(raw.x), f64(raw.y), f64(raw.z)}
		east, south, up := globe_tangent_frame(view)
		return {f32(-linalg.dot(sun, east)), f32(-linalg.dot(sun, south)), f32(linalg.dot(sun, up))}
	}
	return raw
}

// The vector toward the sun in the globe's unit-sphere frame, preserving the
// style's radial distance.
@(require_results)
globe_light_position :: proc(light: ^Evaluated_Light, view: ^View) -> [3]f32 {
	if mln_style.evaluated_uniform(&light.anchor) == .Planet {
		position := mln_style.position_cartesian(mln_style.evaluated_uniform(&light.position))
		return {-position.x, position.y, position.z}
	}
	position := ([3]f64)(light_position(light, view))
	east, south, up := globe_tangent_frame(view)
	// Only the horizontal components of the map light point away from the sun.
	return ([3]f32)(up * position.z - east * position.x - south * position.y)
}

// Orthonormal `(east, south, up)` tangent frame on the unit sphere at `view`'s
// center. `up` is also the unit-sphere position of the map center.
@(private)
globe_tangent_frame :: proc(view: ^View) -> (east, south, up: [3]f64) {
	center := view_center(view, .Unwrapped)
	sin_lng, cos_lng := support.sin_cos(math.to_radians(center.lon))
	sin_lat, cos_lat := support.sin_cos(math.to_radians(center.lat))
	east = {cos_lng, 0.0, -sin_lng}
	south = {sin_lng * sin_lat, -cos_lat, cos_lng * sin_lat}
	up = {sin_lng * cos_lat, sin_lat, cos_lng * cos_lat}
	return east, south, up
}

// Unprojected frustum ray in uniform world-pixel coordinates `(wx, wy, z_px)`.
@(private = "file")
Frustum_Ray :: struct {
	origin_px:  [3]f64,
	unit_dir:   [3]f64,
	origin_z_m: f64,
	dir_z_m:    f64,
}

// The types of the fields that only test builds have.
when ODIN_TEST {
	@(private = "file")
	Test_Center :: [2]f64
	@(private = "file")
	Test_Side :: f64
} else {
	@(private = "file")
	Test_Center :: struct {}
	@(private = "file")
	Test_Side :: struct {}
}

// A footprint's least x and y, then its greatest.
@(private)
Shadow_Fit_Flat_Ground_Bounds :: struct {
	min: [2]f64,
	max: [2]f64,
}

// Fitted ground-aligned oblique shadow frustum for one frame.
//
// Compare two with `shadow_fit_equal`: `==` compares a struct's matrices as
// memory, where 0 is not -0.
@(private)
Shadow_Fit :: struct {
	params:                Shadow_Params,
	frame_receiver:        Shadow_Frame_Receiver,
	// Depth bias including the normal offset for a horizontal receiver.
	receiver_bias:         f32,
	// Mercator world `(world_px_x, world_px_y, elev_m)` to light NDC.
	flat_caster_matrix:    matrix[4, 4]f64,
	// Mercator world `(world_px_x, world_px_y, elev_m)` to shadow `(u, v, depth)`.
	flat_receiver_matrix:  matrix[4, 4]f64,
	// Globe unit-sphere position `P` to light NDC (the identity when `!view_is_globe(view)`).
	globe_caster_matrix:   matrix[4, 4]f64,
	// Globe unit-sphere position `P` to shadow `(u, v, depth)` (the identity when `!view_is_globe(view)`).
	globe_receiver_matrix: matrix[4, 4]f64,
	// World-pixel `(min, max)` footprint on the flat `z = 0` plane covered by
	// the shadow map, used to size the flat ground-shadow quad.
	flat_ground_bounds:    Shadow_Fit_Flat_Ground_Bounds,
	// World-pixel center and side length of the snapped flat shadow square, in
	// test builds.
	flat_center:           Test_Center,
	flat_side:             Test_Side,
}

// Whether the fits are equal as numbers: 0 equals -0, and a NaN equals nothing.
@(private, require_results)
shadow_fit_equal :: proc(a, b: ^Shadow_Fit) -> bool {
	x, y := a^, b^
	return(
		x.params == y.params &&
		x.frame_receiver == y.frame_receiver &&
		x.receiver_bias == y.receiver_bias &&
		x.flat_caster_matrix == y.flat_caster_matrix &&
		x.flat_receiver_matrix == y.flat_receiver_matrix &&
		x.globe_caster_matrix == y.globe_caster_matrix &&
		x.globe_receiver_matrix == y.globe_receiver_matrix &&
		x.flat_ground_bounds == y.flat_ground_bounds &&
		x.flat_center == y.flat_center &&
		x.flat_side == y.flat_side \
	)
}

// The `{min_rel, max_rel}` content height range that `shadow_fit_compute` takes.
//
// Preserve the shadow map's precision near the ground even with orbits
// hundreds of kilometers up. Receivers at source heights, `raised`, contribute up
// to one camera distance. Higher casters still project their footprints
// from the light's near plane.
@(private, require_results)
shadow_fit_receiver_bounds :: proc(view: ^View, content, raised: mln_style.Range(f32)) -> [2]f64 {
	limit := view_camera_to_center_distance(view) * view_meters_per_pixel(view)
	return {
		support.min_num(f64(content.min), support.max_num(f64(raised.min), -limit)),
		support.max_num(f64(content.max), support.min_num(f64(raised.max), limit)),
	}
}

// Fits the ground-aligned oblique shadow frustum for `view` and `light`.
//
// `content_elevation_m` is the `{min_rel, max_rel}` content height range
// relative to the ground surface; when `ground` is not nil, its visible
// terrain elevation range is sampled once using the same unprojected
// frustum rays used to fit the shadow footprint.
//
// `ok` is false when shadows are effectively off (`shadow_intensity <= 0`,
// `light.intensity <= 0`, sun at or below the horizon, or degenerate view).
@(private, require_results)
shadow_fit_compute :: proc(
	view: ^View,
	light: ^Evaluated_Light,
	proj_matrix: ^matrix[4, 4]f64,
	ground: ^Terrain_Elevation,
	content_elevation_m: [2]f64,
	map_size: u32,
	clip_depth: mln_gfx.Clip_Depth_Range,
	framebuffer_origin: mln_gfx.Framebuffer_Origin,
) -> (
	fit: Shadow_Fit,
	ok: bool,
) {
	size := view_size(view)
	if mln_style.size_is_empty(size) || map_size == 0 {
		return
	}
	raw_shadow_intensity := f64(support.clamp_nan(mln_style.evaluated_uniform(&light.shadow_intensity), 0.0, 1.0))
	light_intensity := f64(support.clamp_nan(mln_style.evaluated_uniform(&light.intensity), 0.0, 1.0))
	if raw_shadow_intensity <= 0.0 || light_intensity <= 0.0 {
		return
	}

	light_pos := light_position(light, view)
	raw_light := ([3]f64)(light_pos)
	length := linalg.length(raw_light)
	if !support.is_finite(length) || length <= 1e-6 {
		return
	}
	unit := raw_light / length
	// `unit.z == cos(polar)`. Sun is at or below the horizon when <= 0.
	cos_polar := unit.z
	if cos_polar <= 0.0 {
		return
	}
	fade_start_cos := math.cos(math.to_radians(HORIZON_FADE_START_POLAR_DEG))
	horizon_fade := support.clamp_nan(cos_polar / fade_start_cos, 0.0, 1.0)
	intensity := raw_shadow_intensity * horizon_fade
	if intensity <= 1e-5 {
		return
	}

	// Clamp the projection polar angle at 80° so grazing light rays do not
	// blow up the shadow footprint.
	min_proj_cos := math.cos(math.to_radians(MAX_PROJECTION_POLAR_DEG))
	shear_x, shear_y: f64
	if cos_polar < min_proj_cos {
		horiz_len := support.max_num(support.hypot(unit.x, unit.y), 1e-9)
		max_tan := support.tan(math.to_radians(MAX_PROJECTION_POLAR_DEG))
		shear_x, shear_y = unit.x / horiz_len * max_tan, unit.y / horiz_len * max_tan
	} else {
		shear_x, shear_y = unit.x / cos_polar, unit.y / cos_polar
	}

	meters_per_pixel := view_meters_per_pixel(view)
	if !support.is_finite(meters_per_pixel) || meters_per_pixel <= 0.0 {
		return
	}
	pixels_per_meter := 1.0 / meters_per_pixel

	inv_proj := glam.d_mat4_inverse(proj_matrix^)
	if !glam.d_mat4_is_finite(inv_proj) {
		return
	}
	ws := world_size(view_scale(view))
	center_px := mercator_center_px(view)
	max_dist_px := support.max_num(
		VIEW_DISTANCE_CUTOFF_FACTOR * view_camera_to_center_distance(view),
		1.5 * f64(max(size.width, size.height)),
	)
	rays := build_frustum_rays(view, &inv_proj, ws, pixels_per_meter)

	ground_lo, ground_hi := ground_range_in_view(
		ground,
		&rays,
		ws,
		center_px,
		max_dist_px,
		pixels_per_meter,
		shear_x,
		shear_y,
		content_elevation_m,
	)
	raw_lo := ground_lo + content_elevation_m[0]
	raw_hi := ground_hi + content_elevation_m[1]
	z_lo_m := raw_lo - SLAB_PADDING_METERS
	z_hi_m := support.max_num(raw_hi, z_lo_m + MIN_SLAB_THICKNESS_METERS) + SLAB_PADDING_METERS
	slab_m := support.max_num(z_hi_m - z_lo_m, MIN_SLAB_THICKNESS_METERS)

	// Compute the visible footprint in world pixels projected along the
	// light onto the `z = 0` reference plane.
	min_xy, max_xy, visible := visible_light_footprint(
		&rays,
		center_px,
		max_dist_px,
		pixels_per_meter,
		z_lo_m,
		z_hi_m,
		shear_x,
		shear_y,
	)
	if !visible {
		return
	}

	// Dilate slightly for shadow casters just outside the frustum edge,
	// capped so grazing sun cannot balloon the footprint.
	slab_px := slab_m * pixels_per_meter
	raw_span := support.max_num(support.max_num(max_xy.x - min_xy.x, max_xy.y - min_xy.y), 1.0)
	dilate_x := support.min_num(slab_px * abs(shear_x), 0.25 * raw_span)
	dilate_y := support.min_num(slab_px * abs(shear_y), 0.25 * raw_span)
	min_x := min_xy.x - dilate_x
	max_x := max_xy.x + dilate_x
	min_y := min_xy.y - dilate_y
	max_y := max_xy.y + dilate_y

	raw_side := support.max_num(support.max_num(max_x - min_x, max_y - min_y), 1.0)
	// Quantize the side length in 1/4-octave steps so minor pitch or zoom
	// jitter keeps texel size stable.
	quantized_side := support.exp2(support.ceil(support.log2(raw_side) * 4.0) / 4.0)
	texel_px := quantized_side / f64(map_size)
	raw_center := [2]f64{support.midpoint(min_x, max_x), support.midpoint(min_y, max_y)}
	is_globe := view_is_globe(view)
	// Snap center to exact shadow-texel multiples in world ground space.
	snapped_center := raw_center if is_globe else linalg.round(raw_center / texel_px) * texel_px

	half_side := 0.5 * quantized_side
	inv_half := 1.0 / half_side
	inv_slab := 1.0 / slab_m

	// Ground-aligned oblique projection for flat Mercator:
	//   nx = (wx + shear_x * ppm * zm - cx) / half_side
	//   ny = -(wy + shear_y * ppm * zm - cy) / half_side
	//   nz_01 = (z_hi_m - zm) / slab_m
	flat_ndc_01 := glam.d_mat4_from_cols(
		{inv_half, 0.0, 0.0, 0.0},
		{0.0, -inv_half, 0.0, 0.0},
		{shear_x * pixels_per_meter * inv_half, -shear_y * pixels_per_meter * inv_half, -inv_slab, 0.0},
		{-snapped_center.x * inv_half, snapped_center.y * inv_half, z_hi_m * inv_slab, 1.0},
	)
	flat_caster_matrix := flat_ndc_01
	if clip_depth == .Negative_One_To_One {
		zero_to_one_clip_z(&flat_caster_matrix)
	}
	ndc_to_uvz := ndc_to_shadow_uvz(framebuffer_origin)
	flat_receiver_matrix := glam.d_mat4_mul_mat4(ndc_to_uvz, flat_ndc_01)

	globe_caster_matrix, globe_receiver_matrix: matrix[4, 4]f64
	effective_slab_m: f64
	if is_globe {
		// Globe oblique projection in the map-center tangent frame `(E, S, U)`,
		// matched in scale and offset to Mercator at the map center so the
		// globe<->Mercator projection transition blends seamlessly.
		radius_m := VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS
		side_radii := support.clamp_nan(quantized_side * meters_per_pixel / radius_m, 1e-7, 1.4)
		half_radii := 0.5 * side_radii
		inv_half_radii := 1.0 / half_radii

		// Account for sphere curvature across the diagonal of the shadow box.
		diag_r := support.min_num(half_radii * f64(math.SQRT_TWO), 0.95)
		sagitta_radii := 1.0 - math.sqrt(1.0 - diag_r * diag_r)
		h_hi := z_hi_m / radius_m
		h_lo := (z_lo_m / radius_m) - sagitta_radii
		globe_slab_radii := support.max_num(h_hi - h_lo, MIN_SLAB_THICKNESS_METERS / radius_m)
		inv_globe_slab := 1.0 / globe_slab_radii

		east, south, up := globe_tangent_frame(view)
		offset := (snapped_center - center_px) * meters_per_pixel / radius_m

		// Express `(u, v, h) = (dot(P - up, E), dot(P - up, S), dot(P - up, U))`:
		// note `dot(up, E) == 0`, `dot(up, S) == 0`, `dot(up, U) == 1`.
		//   nx = ((dot(P, E) + shear_x * (dot(P, U) - 1)) - offset.x) / half_radii
		//   ny = -((dot(P, S) + shear_y * (dot(P, U) - 1)) - offset.y) / half_radii
		//   nz_01 = (h_hi - (dot(P, U) - 1)) / globe_slab_radii
		row_x := (east + up * shear_x) * inv_half_radii
		row_y := -(south + up * shear_y) * inv_half_radii
		row_z := -up * inv_globe_slab
		tx := (-shear_x - offset.x) * inv_half_radii
		ty := (shear_y + offset.y) * inv_half_radii
		tz := (h_hi + 1.0) * inv_globe_slab

		globe_ndc_01 := glam.d_mat4_from_cols(
			{row_x.x, row_y.x, row_z.x, 0.0},
			{row_x.y, row_y.y, row_z.y, 0.0},
			{row_x.z, row_y.z, row_z.z, 0.0},
			{tx, ty, tz, 1.0},
		)
		globe_caster_matrix = globe_ndc_01
		if clip_depth == .Negative_One_To_One {
			zero_to_one_clip_z(&globe_caster_matrix)
		}
		globe_receiver_matrix = glam.d_mat4_mul_mat4(ndc_to_uvz, globe_ndc_01)
		effective_slab_m = globe_slab_radii * radius_m
	} else {
		globe_caster_matrix, globe_receiver_matrix = linalg.MATRIX4F64_IDENTITY, linalg.MATRIX4F64_IDENTITY
		effective_slab_m = slab_m
	}

	flat_z := [4]f32 {
		f32(flat_receiver_matrix[2].x),
		f32(flat_receiver_matrix[2].y),
		f32(flat_receiver_matrix[2].z),
		f32(flat_receiver_matrix[3].z),
	}
	globe_rows: [3][4]f32
	if is_globe {
		r0 := glam.d_mat4_row(globe_receiver_matrix, 0)
		r1 := glam.d_mat4_row(globe_receiver_matrix, 1)
		r2 := glam.d_mat4_row(globe_receiver_matrix, 2)
		globe_rows = {
			{f32(r0.x), f32(r0.y), f32(r0.z), 0.0},
			{f32(r1.x), f32(r1.y), f32(r1.z), 0.0},
			{f32(r2.x), f32(r2.y), f32(r2.z), 0.0},
		}
	}
	frame_receiver := Shadow_Frame_Receiver {
		flat_z     = flat_z,
		globe_rows = globe_rows,
	}

	direct := light_intensity * cos_polar
	ambient := 1.0 - light_intensity
	if _, strength, lit := mln_style.light_properties_ambient(light); lit {
		ambient = f64(support.clamp_nan(strength, 0.0, 1.0))
	}
	total := ambient + direct
	ground_darkening := f32(intensity * direct / total) if total > 1e-6 else 0.0

	texel_meters := texel_px * meters_per_pixel
	// Normal offset proportional to 1.5 shadow texels keeps self-shadowing
	// acne off walls and roofs without detaching shadows from ground bases.
	normal_bias :: proc(texel_meters, slab: f64) -> f64 {
		return support.min_num(1.5 * texel_meters, 0.15 * slab)
	}
	normal_bias_m := normal_bias(texel_meters, effective_slab_m)
	// Depth bias covers 16-bit depth quantization plus residual grazing slope.
	quant := f64(2.0) / f64(65535.0)
	depth_bias := support.min_num(quant + 0.15 * texel_meters / effective_slab_m, 0.01)
	slope_bias := support.min_num(2.0 * quant + 0.45 * texel_meters / effective_slab_m, 0.025)

	// Curvature widens the globe slab. Convert the normal offset to
	// depth in each slab before blending, just as shadow_coord_3d does.
	t := camera_view_projection_transition(view)
	flat := normal_bias(texel_meters, slab_m) / slab_m
	globe := normal_bias_m / effective_slab_m
	receiver_bias := depth_bias + (globe if t > 0.999 else flat * (1.0 - t) + globe * t)

	params := Shadow_Params {
		intensity        = f32(intensity),
		ground_darkening = ground_darkening,
		normal_bias_m    = f32(normal_bias_m),
		depth_bias       = f32(depth_bias),
		slope_bias       = f32(slope_bias),
		texel_size       = 1.0 / f32(map_size),
	}

	flat_ground_bounds := Shadow_Fit_Flat_Ground_Bounds{snapped_center - half_side, snapped_center + half_side}

	fit = {
		params                = params,
		frame_receiver        = frame_receiver,
		receiver_bias         = f32(receiver_bias),
		flat_caster_matrix    = flat_caster_matrix,
		flat_receiver_matrix  = flat_receiver_matrix,
		globe_caster_matrix   = globe_caster_matrix,
		globe_receiver_matrix = globe_receiver_matrix,
		flat_ground_bounds    = flat_ground_bounds,
	}
	when ODIN_TEST {
		fit.flat_center = snapped_center
		fit.flat_side = quantized_side
	}
	return fit, true
}

// The lowest and highest ground that `rays` see, in meters: the part of
// `shadow_fit_compute` that samples the terrain, 0 without `ground`.
@(private = "file")
ground_range_in_view :: proc(
	ground: ^Terrain_Elevation,
	rays: ^[8]Maybe(Frustum_Ray),
	ws: f64,
	center_px: [2]f64,
	max_dist_px: f64,
	pixels_per_meter: f64,
	shear_x, shear_y: f64,
	content_elevation_m: [2]f64,
) -> (
	low, high: f64,
) {
	if ground == nil {
		return 0.0, 0.0
	}
	fallback_lo, fallback_hi, drawn := elevation_range(&ground.elevation)
	if !drawn {
		fallback_lo, fallback_hi = 0.0, 0.0
	}
	if !support.is_finite(ws) || ws <= 0.0 {
		return fallback_lo, fallback_hi
	}
	center_elev, over_tile := elevation_surface_at(&ground.elevation, center_px / ws)
	if !over_tile {
		center_elev = support.midpoint(fallback_lo, fallback_hi)
	}

	Box :: struct {
		ground:              ^Terrain_Elevation,
		rays:                ^[8]Maybe(Frustum_Ray),
		ws:                  f64,
		center_px:           [2]f64,
		max_dist_px:         f64,
		pixels_per_meter:    f64,
		shear_x, shear_y:    f64,
		content_elevation_m: [2]f64,
	}
	sample_box :: proc(box: ^Box, z_lo, z_hi: f64) -> (low, high: f64, ok: bool) {
		fp_min, fp_max := visible_light_footprint(
			box.rays,
			box.center_px,
			box.max_dist_px,
			box.pixels_per_meter,
			z_lo,
			z_hi,
			0.0,
			0.0,
		) or_return
		span_px := support.max_num(support.max_num(fp_max.x - fp_min.x, fp_max.y - fp_min.y), 1.0)
		slab_px := (support.max_num(z_hi - z_lo, 0.0) + box.content_elevation_m[1]) * box.pixels_per_meter
		pad_x := support.min_num(slab_px * abs(box.shear_x), 0.25 * span_px)
		pad_y := support.min_num(slab_px * abs(box.shear_y), 0.25 * span_px)
		return terrain_elevation_range_in_world_box(
			box.ground,
			(fp_min.x - pad_x) / box.ws,
			(fp_min.y - pad_y) / box.ws,
			(fp_max.x + pad_x) / box.ws,
			(fp_max.y + pad_y) / box.ws,
		)
	}
	box := Box {
		ground              = ground,
		rays                = rays,
		ws                  = ws,
		center_px           = center_px,
		max_dist_px         = max_dist_px,
		pixels_per_meter    = pixels_per_meter,
		shear_x             = shear_x,
		shear_y             = shear_y,
		content_elevation_m = content_elevation_m,
	}
	lo0, hi0, sampled0 := sample_box(&box, center_elev, center_elev)
	if !sampled0 {
		lo0, hi0 = fallback_lo, fallback_hi
	}
	lo1, hi1, sampled1 := sample_box(&box, lo0 + content_elevation_m[0], hi0 + content_elevation_m[1])
	if !sampled1 {
		lo1, hi1 = lo0, hi0
	}
	return support.min_num(lo0, lo1), support.max_num(hi0, hi1)
}

// Builds a `mln_gfx.Projection_UBO` that projects `tile_id` (with
// `transform`'s layer translation) into the shadow map's clip space.
@(private, require_results)
shadow_fit_caster_projection :: proc(
	self: ^Shadow_Fit,
	tile_id: Unwrapped_Tile_ID,
	view: ^View,
	transform: Tile_Transform,
) -> mln_gfx.Projection_UBO {
	tile_to_world := translated_tile_matrix(tile_id, view, transform)
	fallback_matrix := glam.d_mat4_mul_mat4(self.flat_caster_matrix, tile_to_world)
	data := view_projection_data_for_matrix(view, tile_id, &fallback_matrix)
	translate := render_tile_tile_unit_translation(tile_id, transform.translate, transform.anchor, view)
	data.translate = ([2]f64)(translate)
	if view_is_globe(view) {
		data.main_matrix = self.globe_caster_matrix
		data.fallback_matrix = fallback_matrix
	}
	return projection_data_ubo(&data)
}

// Compact per-tile shadow coordinates (`32` bytes) paired with
// `Shadow_Frame_Receiver`.
@(private, require_results)
shadow_fit_tile_receiver :: proc(
	self: ^Shadow_Fit,
	tile_id: Unwrapped_Tile_ID,
	view: ^View,
	transform: Tile_Transform,
) -> Shadow_Tile_Receiver {
	is_globe := view_is_globe(view)
	needs_flat := !is_globe || camera_view_projection_transition(view) <= 0.999
	flat: [4]f32
	if needs_flat {
		tile_to_world := translated_tile_matrix(tile_id, view, transform)
		flat = shadow_fit_flat_tile_for_world_matrix(self, &tile_to_world)
	}
	globe: [4]f32
	if is_globe {
		origin := glam.d_mat4_transform_point3(self.globe_receiver_matrix, tile_sphere_anchor(view, tile_id))
		globe = {f32(origin.x), f32(origin.y), f32(origin.z), 0.0}
	}
	return {flat = flat, globe = globe}
}

// Compact flat shadow tile vector `{u_offset, v_offset, u_scale, v_scale}`
// for any axis-aligned tile-to-world matrix `tile_to_world`.
@(private, require_results)
shadow_fit_flat_tile_for_world_matrix :: proc(self: ^Shadow_Fit, tile_to_world: ^matrix[4, 4]f64) -> [4]f32 {
	sx := tile_to_world[0].x
	sy := tile_to_world[1].y
	ox := tile_to_world[3].x
	oy := tile_to_world[3].y
	ru := self.flat_receiver_matrix[0].x
	rv := self.flat_receiver_matrix[1].y
	tu := self.flat_receiver_matrix[3].x
	tv := self.flat_receiver_matrix[3].y
	return {f32(ru * ox + tu), f32(rv * oy + tv), f32(ru * sx), f32(rv * sy)}
}

// The anchor on the unit sphere of `tile_id`'s geometry in `view`.
@(private)
tile_sphere_anchor :: proc(view: ^View, tile_id: Unwrapped_Tile_ID) -> [3]f64 {
	anchor := vertical_perspective_projection_tile_anchor(view, tile_id)
	return vertical_perspective_projection_tile_coordinates_to_sphere(&anchor, tile_id)
}

// Maps light NDC (`x, y ∈ [-1, 1]`, `z ∈ [0, 1]`) to shadow texture `(u, v, depth)`.
@(private = "file")
ndc_to_shadow_uvz :: proc(origin: mln_gfx.Framebuffer_Origin) -> matrix[4, 4]f64 {
	v_scale := -0.5 if origin == .Top_Left else 0.5
	return glam.d_mat4_from_cols(
		{0.5, 0.0, 0.0, 0.0},
		{0.0, v_scale, 0.0, 0.0},
		{0.0, 0.0, 1.0, 0.0},
		{0.5, 0.5, 0.0, 1.0},
	)
}

// Map center in world pixels (`[0, world_size]`).
@(private)
mercator_center_px :: proc(view: ^View) -> [2]f64 {
	center := view_center(view, .Unwrapped)
	return mln_style.world_mapping_project(view_world(view), &center, view_scale(view))
}

// Unprojects the 8 viewport corner/midpoint rays once into world-pixel space.
@(private = "file")
build_frustum_rays :: proc(
	view: ^View,
	inv_proj: ^matrix[4, 4]f64,
	ws: f64,
	pixels_per_meter: f64,
) -> [8]Maybe(Frustum_Ray) {
	is_oblique := camera_projection_is_oblique(view_camera_projection(view))
	cam_pos_px := view_camera_pose(view).position * ws
	rays: [8]Maybe(Frustum_Ray)
	for ndc, index in FRUSTUM_NDCS {
		p0 := unproject(inv_proj, {ndc[0], ndc[1], 0.0, 1.0}) or_continue
		p1 := unproject(inv_proj, {ndc[0], ndc[1], 0.5, 1.0}) or_continue
		o_px := [3]f64{p0.x, p0.y, p0.z * pixels_per_meter}
		b_px := [3]f64{p1.x, p1.y, p1.z * pixels_per_meter}
		dir_px := b_px - o_px
		dir_len := linalg.length(dir_px)
		if dir_len <= 1e-9 {
			continue
		}
		unit_dir := dir_px / dir_len
		origin_px := o_px if is_oblique else cam_pos_px
		rays[index] = Frustum_Ray {
			origin_px  = origin_px,
			unit_dir   = unit_dir,
			origin_z_m = origin_px.z / pixels_per_meter,
			dir_z_m    = unit_dir.z / pixels_per_meter,
		}
	}
	return rays
}

// Computes the world-pixel bounding box of the visible camera frustum
// (clamped to `max_dist_px` and the elevation slab from `z_lo_m` to `z_hi_m`)
// projected along the light onto `z = 0`.
@(private = "file")
visible_light_footprint :: proc(
	rays: ^[8]Maybe(Frustum_Ray),
	center_px: [2]f64,
	max_dist_px: f64,
	pixels_per_meter: f64,
	z_lo_m, z_hi_m: f64,
	shear_x, shear_y: f64,
) -> (
	min_xy, max_xy: [2]f64,
	ok: bool,
) {
	Bounds :: struct {
		min_x, min_y:     f64,
		max_x, max_y:     f64,
		pixels_per_meter: f64,
		shear_x, shear_y: f64,
	}
	bounds := Bounds {
		min_x            = math.INF_F64,
		min_y            = math.INF_F64,
		max_x            = -math.INF_F64,
		max_y            = -math.INF_F64,
		pixels_per_meter = pixels_per_meter,
		shear_x          = shear_x,
		shear_y          = shear_y,
	}

	include :: proc(bounds: ^Bounds, wx, wy, zm: f64) {
		if !support.is_finite(wx) || !support.is_finite(wy) || !support.is_finite(zm) {
			return
		}
		z_px := zm * bounds.pixels_per_meter
		gx := wx + bounds.shear_x * z_px
		gy := wy + bounds.shear_y * z_px
		bounds.min_x = support.min_num(bounds.min_x, gx)
		bounds.min_y = support.min_num(bounds.min_y, gy)
		bounds.max_x = support.max_num(bounds.max_x, gx)
		bounds.max_y = support.max_num(bounds.max_y, gy)
	}

	// Always include the map center at both ends of the slab so even extreme
	// camera states never yield an empty box.
	include(&bounds, center_px.x, center_px.y, z_lo_m)
	include(&bounds, center_px.x, center_px.y, z_hi_m)

	z_mid_m := support.midpoint(z_lo_m, z_hi_m)
	for ray_ in rays {
		ray := ray_.? or_continue
		hit_any := false
		if abs(ray.dir_z_m) > 1e-9 {
			for plane_z_m in ([3]f64{z_lo_m, z_mid_m, z_hi_m}) {
				t := (plane_z_m - ray.origin_z_m) / ray.dir_z_m
				if t > 0.0 && t <= max_dist_px {
					pt := ray.origin_px + ray.unit_dir * t
					include(&bounds, pt.x, pt.y, plane_z_m)
					hit_any = true
				}
			}
		}
		// If a corner ray points above the horizon (doesn't hit the slab within
		// `max_dist_px`), clamp it at `max_dist_px` and project to the slab.
		if !hit_any {
			far := ray.origin_px + ray.unit_dir * max_dist_px
			include(&bounds, far.x, far.y, support.clamp_nan(far.z / pixels_per_meter, z_lo_m, z_hi_m))
			include(&bounds, far.x, far.y, z_lo_m)
			include(&bounds, far.x, far.y, z_hi_m)
		}
	}

	if !support.is_finite(bounds.min_x) ||
	   !support.is_finite(bounds.max_x) ||
	   !support.is_finite(bounds.min_y) ||
	   !support.is_finite(bounds.max_y) {
		return {}, {}, false
	}
	return {bounds.min_x, bounds.min_y}, {bounds.max_x, bounds.max_y}, true
}

@(private = "file")
unproject :: proc(inv_proj: ^matrix[4, 4]f64, clip: [4]f64) -> (point: [3]f64, ok: bool) {
	p := glam.d_mat4_mul_vec4(inv_proj^, clip)
	if !glam.d_vec4_is_finite(p) || abs(p.w) <= 1e-12 {
		return
	}
	return p.xyz / p.w, true
}

@(private)
translated_tile_matrix :: proc(tile_id: Unwrapped_Tile_ID, view: ^View, transform: Tile_Transform) -> matrix[4, 4]f64 {
	matrix_ := view_tile_matrix(view, tile_id)
	if transform.translate != {} {
		d := render_tile_tile_unit_translation(tile_id, transform.translate, transform.anchor, view)
		glam.d_mat4_mul_assign(&matrix_, glam.d_mat4_from_translation({f64(d[0]), f64(d[1]), 0.0}))
	}
	return matrix_
}
