package mln_engine

import "core:math"
import "core:math/linalg"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// Pure `f64` sun-aligned shadow frustum fitting and tile-matrix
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

// The far map covers three times the near width at half the resolution. One far
// texel spans exactly six near texels, so both grids stay locked as the camera
// moves. Keep in sync with the receiver shaders, `SHADOW_SAMPLE_*_BODY` of the
// plugin SDK.
@(private)
FAR_SCALE :: 3.0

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
	// Constant receiver depth bias in normalized `[0, 1]` light-depth space.
	depth_bias:       f32,
	// Normalized depth interval subtended by a one-texel solar penumbra.
	penumbra:         f32,
	// Reciprocal of the near shadow map width (`1.0 / map_size`).
	texel_size:       f32,
}

// Packed `{intensity, depth_bias, penumbra, texel_size}` for UBOs.
@(require_results)
shadow_params_packed :: proc "contextless" (self: ^Shadow_Params) -> [4]f32 {
	return {self.intensity, self.depth_bias, self.penumbra, self.texel_size}
}

// Per-frame affine shadow receiver transform shared by all tiles of a frame.
//
// The sun's image plane has one axis across its rays and another along their
// ground projection, foreshortened by the elevation of the sun.
Shadow_Frame_Receiver :: struct {
	// `{foreshortening, dv_dz, depth_scale, depth_offset}` for flat Mercator elevation terms.
	flat_z:     [4]f32,
	// Rows 0..2 of the globe shadow linear 3×3 transform (`w = 0`).
	globe_rows: [3][4]f32,
}

// Per-tile affine shadow receiver coordinates (`32` bytes total).
Shadow_Tile_Receiver :: struct {
	// `{origin_u, origin_v, du_dx, du_dy}` for flat Mercator tile coordinates.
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

// Horizontal displacement of a shadow per meter of height, in map meters; 0 for a
// light that casts none.
@(private, require_results)
shadow_displacement :: proc(light: ^Evaluated_Light, view: ^View) -> [2]f64 {
	if mln_style.evaluated_uniform(&light.shadow_intensity) <= 0.0 ||
	   mln_style.evaluated_uniform(&light.intensity) <= 0.0 {
		return {}
	}
	dir, ok := glam.d_vec3_try_normalize(([3]f64)(light_position(light, view)))
	if !ok || dir.z <= 0.0 {
		return {}
	}
	return glam.d_vec2_clamp_length_max(dir.xy / dir.z, support.tan(math.to_radians(MAX_PROJECTION_POLAR_DEG)))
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

// Fitted sun-aligned shadow frustum for one frame.
//
// Compare two with `shadow_fit_equal`: `==` compares a struct's matrices as
// memory, where 0 is not -0.
@(private)
Shadow_Fit :: struct {
	params:                Shadow_Params,
	frame_receiver:        Shadow_Frame_Receiver,
	// Whether the frame needs a second, wider view of the same light.
	cascades:              bool,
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
	// The near map's center in light space and its width in world pixels, in test
	// builds.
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
		x.cascades == y.cascades &&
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

// Fits the sun-aligned orthographic shadow frustum for `view` and `light`.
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
	meters_per_pixel := view_meters_per_pixel(view)
	if !support.is_finite(meters_per_pixel) || meters_per_pixel <= 0.0 {
		return
	}
	pixels_per_meter := 1.0 / meters_per_pixel

	ws := world_size(view_scale(view))
	center_px := mercator_center_px(view)
	inv_proj := glam.d_mat4_inverse(proj_matrix^)
	rays: [8]Maybe(Frustum_Ray)
	has_rays := glam.d_mat4_is_finite(inv_proj) && support.is_finite(ws) && ws > 0.0
	if has_rays {
		rays = build_frustum_rays(view, &inv_proj, ws, pixels_per_meter)
	}

	ground_lo, ground_hi, ground_center: f64
	if ground != nil {
		ground_lo, ground_hi = ground_range_in_view(
			ground,
			&rays if has_rays else nil,
			ws,
			center_px,
			support.max_num(
				VIEW_DISTANCE_CUTOFF_FACTOR * view_camera_to_center_distance(view),
				1.5 * f64(max(size.width, size.height)),
			),
			FAR_SCALE * 1.18 * support.hypot(f64(size.width), f64(size.height)),
			pixels_per_meter,
			shadow_displacement(light, view),
			content_elevation_m,
		)
		if center, over_tile := elevation_surface_at(&ground.elevation, center_px / ws); over_tile {
			ground_center = center
		}
	}
	raw_lo := ground_lo + content_elevation_m[0]
	raw_hi := ground_hi + content_elevation_m[1]
	z_lo_m := raw_lo - SLAB_PADDING_METERS
	z_hi_m := support.max_num(raw_hi, z_lo_m + MIN_SLAB_THICKNESS_METERS) + SLAB_PADDING_METERS
	slab_m := support.max_num(z_hi_m - z_lo_m, MIN_SLAB_THICKNESS_METERS)

	// Orthographic image of the scene as seen from the sun. Store height
	// for depth: along any one ray it orders surfaces just like distance
	// from the sun, with much better D16 precision on a wide, flat map.
	along := glam.d_vec2_normalize_or(unit.xy, {0.0, 1.0})
	across := [2]f64{along.y, -along.x}
	cos := support.max_num(cos_polar, min_proj_cos)
	sin := math.sqrt(support.max_num(1.0 - cos * cos, 0.0))
	// A low sun compresses the ground into a narrow strip of the light
	// image. Recover resolution along V, limiting stretch to 2.5x so tall
	// buildings and ridges stay inside the near square.
	v_extent := support.max_num(cos, 0.4)
	v_scale := cos / v_extent
	v_axis := along * v_scale
	v_elevation := sin * pixels_per_meter / v_extent
	// Size the near map from viewport diagonal so rotation and tall
	// casters never coarsen XY resolution.
	diagonal := support.hypot(f64(size.width), f64(size.height))
	side := diagonal * 1.18
	texel_px := side / f64(map_size)
	is_globe := view_is_globe(view)
	// At globe scale the ground curves away from the tangent plane; enable
	// the wider cascade once that drop consumes the near map's margin.
	curvature: f64
	if is_globe {
		radius := VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS
		half := support.min_num(0.5 * diagonal * meters_per_pixel / radius, 1.0)
		curvature = radius * half * half / (1.0 + math.sqrt(1.0 - half * half))
	}
	offset := view_center_offset(view)
	half_span := support.hypot(0.5 * f64(size.width) + abs(offset.x), 0.5 * f64(size.height) + abs(offset.y))
	near_limit := 0.45 * side
	cascades :=
		abs(view_pitch(view)) > 0.25 ||
		half_span > near_limit ||
		!is_globe && see_past(&rays, center_px, ground_center, near_limit) ||
		support.max_num(raw_hi - ground_center, ground_center - raw_lo + curvature) * v_elevation > 0.04 * side
	center := [2]f64{linalg.dot(across, center_px), linalg.dot(v_axis, center_px) + v_elevation * ground_center}
	// Snap the center to whole texels of both maps.
	snap := 2.0 * FAR_SCALE * texel_px if cascades else texel_px
	snapped_center := center if is_globe else glam.d_vec2_round(center / snap) * snap
	scale := 2.0 / side
	flat_ndc_01 := glam.d_mat4_from_cols(
		{across.x * scale, -v_axis.x * scale, 0.0, 0.0},
		{across.y * scale, -v_axis.y * scale, 0.0, 0.0},
		{0.0, -v_elevation * scale, -1.0 / slab_m, 0.0},
		{-snapped_center.x * scale, snapped_center.y * scale, z_hi_m / slab_m, 1.0},
	)
	ndc_to_uvz := ndc_to_shadow_uvz(framebuffer_origin)
	flat_receiver_matrix := glam.d_mat4_mul_mat4(ndc_to_uvz, flat_ndc_01)
	flat_caster_matrix := flat_ndc_01
	if clip_depth == .Negative_One_To_One {
		zero_to_one_clip_z(&flat_caster_matrix)
	}

	outer_side := FAR_SCALE * side if cascades else side
	globe_caster_matrix, globe_receiver_matrix: matrix[4, 4]f64 =
		linalg.MATRIX4F64_IDENTITY, linalg.MATRIX4F64_IDENTITY
	globe_rows: [3][4]f32
	effective_slab_m := slab_m
	if is_globe {
		radius_m := VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS
		side_radii := support.clamp_nan(side * meters_per_pixel / radius_m, 1e-7, 1.4)
		diag := support.min_num(outer_side * meters_per_pixel / (radius_m * f64(math.SQRT_TWO) * v_scale), 0.95)
		sagitta := diag * diag / (1.0 + math.sqrt(1.0 - diag * diag))
		effective_slab_m = slab_m + sagitta * radius_m
		east, south, up := globe_tangent_frame(view)
		row_x := (east * across.x + south * across.y) * (2.0 / side_radii)
		row_y := -(east * v_axis.x + south * v_axis.y + up * (sin / v_extent)) * (2.0 / side_radii)
		row_z := -up * (radius_m / effective_slab_m)
		globe_ndc_01 := glam.d_mat4_mul_mat4(
			glam.d_mat4_from_cols(
				{row_x.x, row_y.x, row_z.x, 0.0},
				{row_x.y, row_y.y, row_z.y, 0.0},
				{row_x.z, row_y.z, row_z.z, 0.0},
				{0.0, 0.0, 0.0, 1.0},
			),
			glam.d_mat4_from_translation(-up),
		)
		globe_ndc_01[3].y += 2.0 * sin * ground_center / (side_radii * v_extent * radius_m)
		globe_ndc_01[3].z += z_hi_m / effective_slab_m
		globe_caster_matrix = globe_ndc_01
		if clip_depth == .Negative_One_To_One {
			zero_to_one_clip_z(&globe_caster_matrix)
		}
		globe_receiver_matrix = glam.d_mat4_mul_mat4(ndc_to_uvz, globe_ndc_01)
		for &row, i in globe_rows {
			of := glam.d_mat4_row(globe_receiver_matrix, i)
			row = {f32(of.x), f32(of.y), f32(of.z), 0.0}
		}
	}

	v_sign := 1.0 if framebuffer_origin == .Top_Left else -1.0
	frame_receiver := Shadow_Frame_Receiver {
		flat_z     = {
			f32(v_sign * v_scale),
			f32(flat_receiver_matrix[2].y),
			f32(flat_receiver_matrix[2].z),
			f32(flat_receiver_matrix[3].z),
		},
		globe_rows = globe_rows,
	}

	direct := light_intensity * cos_polar
	ambient := 1.0 - light_intensity
	if _, strength, lit := mln_style.light_properties_ambient(light); lit {
		ambient = f64(support.clamp_nan(strength, 0.0, 1.0))
	}
	total := ambient + direct
	ground_darkening := f32(intensity * direct / total) if total > 1e-6 else 0.0

	// The sun spans ~0.53° (0.0093 rad). A blocker deeper than this toward
	// the sun subtends more than one shadow texel and softens the edge.
	transition := camera_view_projection_transition(view)
	depth_per_meter := (1.0 - transition) / slab_m + transition / effective_slab_m
	penumbra := texel_px * meters_per_pixel * cos * depth_per_meter / 0.0093

	params := Shadow_Params {
		intensity        = f32(intensity),
		ground_darkening = ground_darkening,
		depth_bias       = 2.0 / 65535.0,
		penumbra         = f32(penumbra),
		texel_size       = 1.0 / f32(map_size),
	}

	// Invert the two light axes on the ground using an isotropic square
	// matching vector-tile coordinates.
	ground_origin := across * snapped_center.x + along * (snapped_center.y / v_scale)
	half := glam.d_vec2_max_element(linalg.abs(across) + linalg.abs(along) / v_scale) * 0.5 * outer_side
	flat_ground_bounds := Shadow_Fit_Flat_Ground_Bounds{ground_origin - half, ground_origin + half}

	fit = {
		params                = params,
		frame_receiver        = frame_receiver,
		cascades              = cascades,
		flat_caster_matrix    = flat_caster_matrix,
		flat_receiver_matrix  = flat_receiver_matrix,
		globe_caster_matrix   = globe_caster_matrix,
		globe_receiver_matrix = globe_receiver_matrix,
		flat_ground_bounds    = flat_ground_bounds,
	}
	when ODIN_TEST {
		fit.flat_center = snapped_center
		fit.flat_side = side
	}
	return fit, true
}

// Whether a ray of `rays` meets the ground, at `ground_m`, farther from the
// center than `limit_px`, or never.
@(private = "file", require_results)
see_past :: proc(rays: ^[8]Maybe(Frustum_Ray), center_px: [2]f64, ground_m, limit_px: f64) -> bool {
	for &ray_ in rays {
		ray := (&ray_.?) or_continue
		if abs(ray.dir_z_m) <= 1e-9 {
			return true
		}
		t := (ground_m - ray.origin_z_m) / ray.dir_z_m
		if !support.is_finite(t) || t <= 0.0 {
			return true
		}
		from_center := (ray.origin_px + ray.unit_dir * t).xy - center_px
		if !glam.d_vec2_is_finite(from_center) || linalg.length(from_center) > limit_px {
			return true
		}
	}
	return false
}

// The lowest and highest ground that `rays` see, in meters: the part of
// `shadow_fit_compute` that samples the terrain, with the ground toward the sun
// that can cast a shadow into view, but for what is farther from it than
// `max_reach_px`. Without `rays`, all of it.
@(private = "file")
ground_range_in_view :: proc(
	ground: ^Terrain_Elevation,
	rays: ^[8]Maybe(Frustum_Ray),
	ws: f64,
	center_px: [2]f64,
	max_dist_px, max_reach_px: f64,
	pixels_per_meter: f64,
	displacement: [2]f64,
	content_elevation_m: [2]f64,
) -> (
	low, high: f64,
) {
	fallback_lo, fallback_hi, drawn := elevation_range(&ground.elevation)
	if !drawn {
		fallback_lo, fallback_hi = 0.0, 0.0
	}
	if rays == nil {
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
		max_reach_px:        f64,
		pixels_per_meter:    f64,
		displacement:        [2]f64,
		highest:             f64, // of all the ground
		content_elevation_m: [2]f64,
	}
	sample_box :: proc(box: ^Box, z_lo, z_hi: f64) -> (low, high: f64, ok: bool) {
		fp_min, fp_max := visible_ground_bounds(box.rays, box.center_px, box.max_dist_px, z_lo, z_hi)
		slab_m := support.max_num(support.max_num(z_hi, box.highest) - z_lo, 0.0)
		slab_px := (slab_m + box.content_elevation_m[1]) * box.pixels_per_meter
		// Expand sunward (opposite shadow displacement) so loaded ridges
		// casting into the view are included in the depth slab.
		reach := glam.d_vec2_clamp_length_max(box.displacement * slab_px, box.max_reach_px)
		return terrain_elevation_range_in_world_box(
			box.ground,
			(fp_min.x - support.max_num(reach.x, 0.0)) / box.ws,
			(fp_min.y - support.max_num(reach.y, 0.0)) / box.ws,
			(fp_max.x - support.min_num(reach.x, 0.0)) / box.ws,
			(fp_max.y - support.min_num(reach.y, 0.0)) / box.ws,
		)
	}
	box := Box {
		ground              = ground,
		rays                = rays,
		ws                  = ws,
		center_px           = center_px,
		max_dist_px         = max_dist_px,
		max_reach_px        = max_reach_px,
		pixels_per_meter    = pixels_per_meter,
		displacement        = displacement,
		highest             = fallback_hi,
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

// Compact flat shadow tile vector `{origin_u, origin_v, du_dx, du_dy}` for any
// axis-aligned tile-to-world matrix `tile_to_world`. Tile pixels have the same
// scale on both axes, so the V gradient is a quarter-turn of the U gradient times
// the foreshortening.
@(private, require_results)
shadow_fit_flat_tile_for_world_matrix :: proc(self: ^Shadow_Fit, tile_to_world: ^matrix[4, 4]f64) -> [4]f32 {
	m := glam.d_mat4_mul_mat4(self.flat_receiver_matrix, tile_to_world^)
	return {f32(m[3].x), f32(m[3].y), f32(m[0].x), f32(m[1].x)}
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

// Bounds in world pixels the ground that `rays` see between the elevations
// `z_lo_m` and `z_hi_m`, no farther along them than `max_dist_px`.
@(private = "file", require_results)
visible_ground_bounds :: proc(
	rays: ^[8]Maybe(Frustum_Ray),
	center_px: [2]f64,
	max_dist_px: f64,
	z_lo_m, z_hi_m: f64,
) -> (
	min_, max_: [2]f64,
) {
	include :: proc(min_, max_: ^[2]f64, point: [3]f64) {
		if glam.d_vec3_is_finite(point) {
			min_^ = glam.d_vec2_min(min_^, point.xy)
			max_^ = glam.d_vec2_max(max_^, point.xy)
		}
	}
	min_, max_ = center_px, center_px
	z_mid_m := support.midpoint(z_lo_m, z_hi_m)
	for &ray_ in rays {
		ray := (&ray_.?) or_continue
		hit_any := false
		if abs(ray.dir_z_m) > 1e-9 {
			for plane_z_m in ([3]f64{z_lo_m, z_mid_m, z_hi_m}) {
				t := (plane_z_m - ray.origin_z_m) / ray.dir_z_m
				if t > 0.0 && t <= max_dist_px {
					include(&min_, &max_, ray.origin_px + ray.unit_dir * t)
					hit_any = true
				}
			}
		}
		if !hit_any {
			include(&min_, &max_, ray.origin_px + ray.unit_dir * max_dist_px)
		}
	}
	return min_, max_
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
