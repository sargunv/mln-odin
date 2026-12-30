package mln_engine

// One view of a map: what its camera sees, with the matrices that draw it and
// convert between the screen and the map.

import "core:math"
import "core:math/linalg"
import "core:sync"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// The largest pitch the Mercator horizon is computed for, in radians. Past
// it the distance to the horizon grows without bound, and with it the tiles
// the view needs.
@(private)
max_mercator_horizon_angle :: proc() -> f64 {
	return mln_style.deg2rad(89.25)
}

// `x` rounded to the nearest integer when it is within a billionth of it,
// so that a zoom of 13.9999999 draws as 14.
@(private = "file")
round_for_accuracy :: proc(x: f64) -> f64 {
	round_x := support.round(x)
	diff := abs(round_x - x)
	return round_x if diff < 1e-9 && diff > 0.0 else x
}

@(private = "file")
PI :: f64(math.PI)

// The scale of `zoom`: 2 to its power.
@(require_results)
zoom_scale :: proc(zoom: f64) -> f64 {
	// Not `math.pow`, whose last bit differs now and then.
	return round_for_accuracy(support.exp2(zoom))
}

// The zoom of `scale`: its base-2 logarithm.
@(require_results)
scale_zoom :: proc(scale: f64) -> f64 {
	return round_for_accuracy(support.log2(scale))
}

// How many pixels apart the places are whose ground distance gives a
// registered projection's ground scale.
@(private = "file")
SCALE_SPAN_PX :: f64(100.0)

// The fractional part of `x`, with the sign of `x`.
@(private = "file")
modf_fraction :: proc(x: f64) -> f64 {
	if math.is_inf(x) {
		return math.copy_sign(f64(0.0), x)
	}
	return math.copy_sign(x - support.trunc(x), x)
}

// Navigation state in world units and radians, independent of viewport,
// clipping planes, and the matrices used to display it.
@(private)
Pose :: struct {
	// Where the center draws in the visible area.
	focus:           Focus,
	// World units from the middle of the world, retaining the unwrapped copy.
	// Keeping the origin here preserves precision near the prime meridian.
	center_point:    [2]f64,
	// The center's altitude, in meters. It holds through changes of the
	// zoom and the center; the matrices derive its pixels.
	center_altitude: f64,
	// 2^zoom for the public Mercator zoom, which sets the ground scale at
	// the center and selects the projection. On the globe, apparent zoom
	// (`zoom - log2(planet_scale(latitude))`) sets the planet's screen size.
	// The zoom floor, pitch curve, bearing lock, globe radius, pan speed
	// and globe paths use that apparent zoom.
	scale:           f64,
	// Clockwise radians from map north.
	bearing:         f64,
	pitch:           f64,
	roll:            f64,
	fov:             f64,
}

@(private)
pose_center :: proc(self: ^Pose, world: ^mln_style.World_Mapping) -> mln_style.Lat_Lng {
	return mln_style.world_mapping_unproject_from_center(
		world,
		&self.center_point,
		1.0 / mln_style.TILE_SIZE_D,
		.Unwrapped,
	)
}

@(private)
pose_apparent_zoom :: proc(self: ^Pose, projection: ^View_Projection) -> Apparent_Zoom {
	latitude := f64(0.0)
	if view_projection_globe_transition(projection) > 0.0 {
		latitude = pose_center(self, view_projection_world(projection)).lat
	}
	return view_projection_apparent_zoom(projection, mercator_zoom_from_scale(self.scale), latitude)
}

@(private)
pose_ground_zoom :: proc(self: ^Pose, projection: ^View_Projection) -> Ground_Zoom {
	return view_projection_ground_zoom(projection, pose_apparent_zoom(self, projection))
}

// What a view shows, in the units its math works in.
//
// Free it with `view_params_destroy`.
@(private)
View_Params :: struct {
	size:                     mln_style.Size,
	// The viewport's padding, which leaves the visible area.
	padding:                  Edge_Insets,
	frustum_offset:           Edge_Insets,
	north_orientation:        North_Orientation,
	// Whether the center of the map the view comes from stands on its
	// terrain, which `view_map_view` reports.
	center_clamped_to_ground: bool,
	// How the camera projects the 3D scene onto the screen.
	camera_projection:        Camera_Projection,
	// What the view draws in: the resolved map projection at the camera's zoom.
	projection:               View_Projection, // Owned.
	pose:                     Pose,
	// While terrain draws, the lowest ground near the center, in meters,
	// exaggerated; the near and far planes then fit raised ground.
	terrain_min_elevation:    Maybe(f64),
	// The lowest content below ground (0 or negative), in meters, used to
	// extend the far plane without affecting `near_z`.
	min_content_elevation:    f64,
}

// Returns memory from `allocator`; free it with `view_params_destroy`.
@(private, require_results)
view_params_clone :: proc(self: ^View_Params, allocator := context.allocator) -> View_Params {
	params := self^
	params.projection = view_projection_clone(&self.projection, allocator)
	return params
}

@(private)
view_params_destroy :: proc(self: ^View_Params) {
	view_projection_destroy(&self.projection)
	self^ = {}
}

// Every field equal, floats as IEEE 754 compares them: a NaN equals nothing.
@(private, require_results)
view_params_equal :: proc(a, b: ^View_Params) -> bool {
	// Copies: `==` through two pointers to one view says true at once, though a
	// NaN in it equals nothing.
	x, y := a^, b^
	return(
		x.size == y.size &&
		x.padding == y.padding &&
		x.frustum_offset == y.frustum_offset &&
		x.north_orientation == y.north_orientation &&
		x.center_clamped_to_ground == y.center_clamped_to_ground &&
		x.camera_projection == y.camera_projection &&
		view_projection_equal(&a.projection, &b.projection) &&
		x.pose == y.pose &&
		x.terrain_min_elevation == y.terrain_min_elevation &&
		x.min_content_elevation == y.min_content_elevation \
	)
}

// Returns memory from `allocator`; free it with `view_params_destroy`.
@(private, require_results)
view_params_make :: proc(allocator := context.allocator) -> View_Params {
	// Mercator's projection allocates nothing.
	return {
		north_orientation = .Upwards,
		center_clamped_to_ground = true,
		camera_projection = Camera_Projection_Perspective{},
		projection = view_projection_mercator(),
		pose = {focus = FOCUS_DEFAULT, scale = 1.0, fov = DEFAULT_FOV},
	}
}

// The matrices of a view, zero while its size is empty or its projection
// can't be inverted. The globe's are zero unless it renders the globe.
@(private = "file")
Matrices :: struct {
	projection:                matrix[4, 4]f64,
	inv_projection:            matrix[4, 4]f64,
	coord:                     matrix[4, 4]f64,
	// The inverse of `coord` from the center of the map: it takes a screen
	// point to its offset from the center, which keeps the precision that
	// the whole world's coordinates would lose.
	inverted_from_center:      matrix[4, 4]f64,
	globe_view_projection:     matrix[4, 4]f64,
	inv_globe_view_projection: matrix[4, 4]f64,
	globe_clipping_plane:      [4]f64,
	globe_camera_position:     [3]f64,
}

// A rectangle in a view, its edges in pixels from the view's top left.
@(private)
Screen_Rect :: struct {
	left:   f64,
	top:    f64,
	right:  f64,
	bottom: f64,
}

@(private)
screen_rect_width :: proc(self: ^Screen_Rect) -> f64 {
	return self.right - self.left
}

@(private)
screen_rect_height :: proc(self: ^Screen_Rect) -> f64 {
	return self.bottom - self.top
}

// This rectangle less `insets` on each side.
@(private)
screen_rect_inset :: proc(self: ^Screen_Rect, insets: ^Edge_Insets) -> Screen_Rect {
	return {
		left = self.left + insets.left,
		top = self.top + insets.top,
		right = self.right - insets.right,
		bottom = self.bottom - insets.bottom,
	}
}

// Whether `point` is inside this rectangle or on its edge: never for an
// empty one.
@(private)
screen_rect_contains :: proc(self: ^Screen_Rect, point: Screen_Coordinate) -> bool {
	return(
		self.left < self.right &&
		self.top < self.bottom &&
		self.left <= point.x &&
		point.x <= self.right &&
		self.top <= point.y &&
		point.y <= self.bottom \
	)
}

// The largest rectangle inside this one with `point` in its middle, its
// half extent on each axis how far the nearer edge is, or none where
// `point` isn't inside this one, off its edges.
@(private)
screen_rect_centered_on :: proc(self: ^Screen_Rect, point: Screen_Coordinate) -> (centered: Screen_Rect, ok: bool) {
	half_width := support.min_num(point.x - self.left, self.right - point.x)
	half_height := support.min_num(point.y - self.top, self.bottom - point.y)
	if !(half_width > 0.0 && half_height > 0.0) {
		return {}, false
	}
	centered = {
		left   = point.x - half_width,
		top    = point.y - half_height,
		right  = point.x + half_width,
		bottom = point.y + half_height,
	}
	return centered, true
}

// One view of a map: its camera, size and projection, and the matrices it
// draws with. A view never changes: a map that moves its camera makes a new
// one.
//
// Angles are in radians. A view with an empty size, or a camera whose
// projection can't be inverted, shows nothing.
//
// A refcounted handle: `view_clone` makes another handle to the same view, and
// each one is freed with `view_destroy`. Crosses threads.
View :: distinct ^View_Data // Strong.

@(private = "file")
View_Data :: struct {
	using arc:     support.Arc,
	params:        View_Params, // Owned.
	// Computed at the first read, which `matrices_once` guards.
	matrices_once: sync.Once,
	matrices:      Matrices, // guarded by matrices_once
}

@(private = "file")
view_data_destroy :: proc(self: ^View_Data) {
	view_params_destroy(&self.params)
}

// Another handle to the same view; free it with `view_destroy`.
@(require_results)
view_clone :: proc(self: ^View) -> View {
	return View(support.arc_clone((^View_Data)(self^)))
}

view_destroy :: proc(self: ^View) {
	if self^ == nil {
		return
	}
	support.arc_release(&self^.arc)
	self^ = nil
}

// Two views are equal if they show the same: the matrices follow.
@(require_results)
view_equal :: proc(a, b: ^View) -> bool {
	return view_params_equal(&a^.params, &b^.params)
}

// The view of `view_params_make`. Returns memory from `allocator`; free it with
// `view_destroy`.
@(require_results)
view_default :: proc(allocator := context.allocator) -> View {
	return view_make(view_params_make(allocator), allocator)
}

// Takes ownership of `params`. Returns memory from `allocator`; free it with
// `view_destroy`.
@(private, require_results)
view_make :: proc(params: View_Params, allocator := context.allocator) -> View {
	return View(support.arc_create(View_Data{params = params}, view_data_destroy, allocator))
}

// Reuse the allocation while a command owns the only copy. Published
// snapshots retain their own immutable parameters and geometry.
//
// Takes ownership of `params`. A view that another handle shares is replaced
// by a new one from `allocator`.
@(private)
view_replace :: proc(self: ^View, params: View_Params, allocator := context.allocator) {
	if support.arc_is_unique(&self^.arc) {
		view_params_destroy(&self^.params)
		self^.params = params
		self^.matrices_once = {}
		self^.matrices = {}
	} else {
		view := view_make(params, allocator)
		view_destroy(self)
		self^ = view
	}
}

// Constraint and animation samples often never need a projection matrix.
//
// Borrowed: valid while a handle to the view lives and `view_replace` doesn't
// change it.
@(private = "file")
view_matrices :: proc(self: ^View) -> ^Matrices {
	sync.once_do(&self^.matrices_once, proc(data: rawptr) {
			self := (^View)(data)
			self^.matrices = view_compute_matrices(self)
		}, self)
	return &self^.matrices
}

// Borrowed: valid while a handle to the view lives and `view_replace` doesn't
// change it.
@(private)
view_params :: proc(self: ^View) -> ^View_Params {
	return &self^.params
}

// This view with its far plane extended to cover content down to
// `min_content_elevation` meters below ground (0 or lower). Returns memory
// from `allocator`, or another handle to this view when nothing changes; free
// it with `view_destroy`.
@(private, require_results)
view_with_min_content_elevation :: proc(
	self: ^View,
	min_content_elevation: f64,
	allocator := context.allocator,
) -> View {
	elevation := support.min_num(min_content_elevation, 0.0) if support.is_finite(min_content_elevation) else 0.0
	if elevation == view_params(self).min_content_elevation {
		return view_clone(self)
	}
	params := view_params_clone(view_params(self), allocator)
	params.min_content_elevation = elevation
	return view_make(params, allocator)
}

// The matrices, from the view's parameters alone.
@(private = "file")
view_compute_matrices :: proc(self: ^View) -> Matrices {
	if mln_style.size_is_empty(view_params(self).size) {
		return {}
	}
	projection := view_projection_matrix_with(self, view_near_z(self), false)
	coord := view_coordinate_point_matrix(self, &projection)
	from_center := glam.d_mat4_mul_mat4(coord, glam.d_mat4_from_translation(view_center_coordinate(self)))
	inv_projection, projection_ok := glam.d_mat4_try_inverse(projection)
	inverted_from_center, from_center_ok := glam.d_mat4_try_inverse(from_center)
	if !projection_ok || !from_center_ok {
		return {}
	}
	matrices := Matrices {
		projection           = projection,
		inv_projection       = inv_projection,
		coord                = coord,
		inverted_from_center = inverted_from_center,
	}
	if view_is_globe(self) {
		globe_radius := view_globe_radius(self)
		globe_view_projection := vertical_perspective_projection_globe_view_projection_matrix(self, globe_radius)
		matrices.globe_view_projection = globe_view_projection
		matrices.inv_globe_view_projection =
			glam.d_mat4_try_inverse(globe_view_projection) or_else linalg.MATRIX4F64_IDENTITY
		matrices.globe_clipping_plane = vertical_perspective_projection_clipping_plane(self, globe_radius)
		matrices.globe_camera_position = vertical_perspective_projection_camera_position(self, globe_radius)
	}
	return matrices
}

// Dimensions

// The size, in logical pixels.
@(require_results)
view_size :: proc(self: ^View) -> mln_style.Size {
	return view_params(self).size
}

// Insets that move the vanishing point off the center of the view.
@(private, require_results)
view_frustum_offset :: proc(self: ^View) -> Edge_Insets {
	return view_params(self).frustum_offset
}

// The viewport's padding: insets from the view's edges that leave the
// visible area.
@(private, require_results)
view_padding :: proc(self: ^View) -> Edge_Insets {
	return view_params(self).padding
}

// Where the center draws, as a fraction of the visible area.
@(private, require_results)
view_focus :: proc(self: ^View) -> Focus {
	return view_params(self).pose.focus
}

@(private, require_results)
view_north_orientation :: proc(self: ^View) -> North_Orientation {
	return view_params(self).north_orientation
}

// Whether the active projection represents geographic coordinates with a
// meaningful North direction (`true` on Mercator, the globe, and
// spherical registered projections; `false` on planar projections such as
// `identity` or `org.maplibre.mlnrs.plugin.planar`).
@(require_results)
view_is_geographic :: proc(self: ^View) -> bool {
	return(
		view_is_globe(self) ||
		mln_style.world_mapping_is_geographic(view_projection_world(&view_params(self).projection)) \
	)
}

// Where true geographic North points on screen at the camera's center,
// ignoring pitch perspective.
@(require_results)
view_north_direction :: proc(self: ^View) -> mln_style.North_Direction {
	center := view_center(self, .Unwrapped)
	return view_north_direction_at(self, &center)
}

// Where true geographic North points on screen at `lat_lng`, ignoring
// pitch perspective.
//
// Accounts for the projection's local meridian orientation (or spherical
// meridian orientation on the globe), camera bearing, roll, and
// `north_orientation`. Returns its `Pole` at either pole, and
// `North_Direction_Unavailable` on non-geographic projections, outside the
// projection's domain, or on the occluded far side of the globe.
@(require_results)
view_north_direction_at :: proc(self: ^View, lat_lng: ^mln_style.Lat_Lng) -> mln_style.North_Direction {
	if !view_is_geographic(self) {
		return mln_style.North_Direction_Unavailable{}
	}
	lat := lat_lng^.lat
	lon := lat_lng^.lon
	if !support.is_finite(lat) || !support.is_finite(lon) || abs(lat) > 90.0 {
		return mln_style.North_Direction_Unavailable{}
	}
	bearing_deg := mln_style.rad2deg(view_params(self).pose.bearing)
	roll_deg := mln_style.rad2deg(view_params(self).pose.roll)
	north_orient_deg := mln_style.rad2deg(view_north_orientation_angle(self))

	transition := camera_view_projection_transition(self)
	if transition == 0.0 {
		world := view_projection_world(&view_params(self).projection)
		switch frame in mln_style.world_mapping_local_ground_frame_at(world, lat_lng) {
		case mln_style.Local_Ground_Frame_Geographic:
			north_az := mln_style.ground_frame_north_azimuth_deg(mln_style.Ground_Frame(frame))
			return mln_style.wrap_degrees_signed(north_az + north_orient_deg - bearing_deg - roll_deg)
		case mln_style.Local_Ground_Frame_At_Pole:
			return frame.pole
		case mln_style.Local_Ground_Frame_Planar, mln_style.Local_Ground_Frame_Unavailable:
		}
		return mln_style.North_Direction_Unavailable{}
	}

	if view_is_location_occluded(self, lat_lng) {
		return mln_style.North_Direction_Unavailable{}
	}
	if abs(lat) >= 90.0 - mln_style.POLE_EPSILON_DEG {
		return mln_style.Pole.North if lat >= 0.0 else mln_style.Pole.South
	}

	sin_phi, cos_phi := support.sin_cos(mln_style.deg2rad(lat))
	sin_lam, cos_lam := support.sin_cos(mln_style.deg2rad(lon))
	tangent_north := [3]f64{-sin_lam * sin_phi, cos_phi, -cos_lam * sin_phi}
	center := view_center(self, .Unwrapped)
	rot := glam.d_mat3_from_rotation_z(-view_north_orientation_angle(self))
	rot = glam.d_mat3_mul_mat3(rot, glam.d_mat3_from_rotation_z(view_params(self).pose.roll))
	rot = glam.d_mat3_mul_mat3(rot, glam.d_mat3_from_rotation_z(view_params(self).pose.bearing))
	rot = glam.d_mat3_mul_mat3(rot, glam.d_mat3_from_rotation_x(mln_style.deg2rad(center.lat)))
	rot = glam.d_mat3_mul_mat3(rot, glam.d_mat3_from_rotation_y(-mln_style.deg2rad(center.lon)))
	v := glam.d_mat3_mul_vec3(rot, tangent_north)
	length := support.hypot(v.x, v.y)
	if !support.is_finite(length) || length < 1e-9 {
		return mln_style.North_Direction_Unavailable{}
	}
	if transition < 1.0 {
		flat_deg := mln_style.wrap_degrees_signed(north_orient_deg - bearing_deg - roll_deg)
		sin_f, cos_f := support.sin_cos(mln_style.deg2rad(flat_deg))
		bx := (1.0 - transition) * sin_f + transition * (v.x / length)
		by := (1.0 - transition) * cos_f + transition * (v.y / length)
		if support.hypot(bx, by) >= 1e-9 {
			return mln_style.wrap_degrees_signed(mln_style.rad2deg(support.atan2(bx, by)))
		}
	}
	return mln_style.wrap_degrees_signed(mln_style.rad2deg(support.atan2(v.x, v.y)))
}

// Returns the `Camera_Options.bearing` value in `(-180, 180]` that aligns
// geographic `heading_deg` (degrees clockwise from true North) with the
// map's up axis at `lat_lng` (when the camera is centered at `lat_lng` on
// the globe, or anywhere on flat projections).
//
// Pass `0.0` to align true North with map-up (for example, when resetting
// a compass), or a course heading for heading-up navigation. Returns
// none on non-geographic projections, at either pole, or outside the
// projection's domain.
@(require_results)
view_bearing_for_heading_at :: proc(
	self: ^View,
	lat_lng: ^mln_style.Lat_Lng,
	heading_deg: f64,
) -> (
	degrees: f64,
	ok: bool,
) {
	if !view_is_geographic(self) || !support.is_finite(heading_deg) {
		return 0, false
	}
	lat := lat_lng^.lat
	lon := lat_lng^.lon
	if !support.is_finite(lat) || !support.is_finite(lon) || abs(lat) > 90.0 {
		return 0, false
	}
	if view_is_globe(self) {
		if abs(lat) >= 90.0 - mln_style.POLE_EPSILON_DEG {
			return 0, false
		}
		return mln_style.wrap_degrees_signed(heading_deg), true
	}
	world := view_projection_world(&view_params(self).projection)
	switch frame in mln_style.world_mapping_local_ground_frame_at(world, lat_lng) {
	case mln_style.Local_Ground_Frame_Geographic:
		return mln_style.ground_frame_grid_azimuth_deg(mln_style.Ground_Frame(frame), heading_deg), true
	case mln_style.Local_Ground_Frame_At_Pole,
	     mln_style.Local_Ground_Frame_Planar,
	     mln_style.Local_Ground_Frame_Unavailable:
	}
	return 0, false
}

// The rotation that the north orientation adds, in radians.
@(private, require_results)
view_north_orientation_angle :: proc(self: ^View) -> f64 {
	switch view_params(self).north_orientation {
	case .Upwards:
		return 0.0
	case .Rightwards:
		return PI / 2.0
	case .Downwards:
		return PI
	case .Leftwards:
		return -PI / 2.0
	}
	return 0.0
}

// Whether the map's center stands on its terrain
// (`Viewport.center_clamped_to_ground`).
@(private, require_results)
view_center_clamped_to_ground :: proc(self: ^View) -> bool {
	return view_params(self).center_clamped_to_ground
}

// The visible area: the view less the viewport's padding.
@(private)
view_visible_area :: proc(self: ^View) -> Screen_Rect {
	size := view_size(self)
	view := Screen_Rect {
		left   = 0.0,
		top    = 0.0,
		right  = f64(size.width),
		bottom = f64(size.height),
	}
	padding := view_padding(self)
	return screen_rect_inset(&view, &padding)
}

// The pixel, from the top left, where the center would draw at `focus`,
// its fraction of the way across the visible area.
@(private)
view_focal_point_for :: proc(self: ^View, focus: Focus) -> Screen_Coordinate {
	// Interpolating between the edges puts a focus of 0 or 1 exactly on
	// one.
	area := view_visible_area(self)
	return {
		mln_style.interpolate(area.left, area.right, focus.x),
		mln_style.interpolate(area.top, area.bottom, focus.y),
	}
}

// The focal point: the pixel, from the top left, where the center
// draws, the focus's fraction of the way across the visible area.
@(private)
view_focal_point :: proc(self: ^View) -> Screen_Coordinate {
	return view_focal_point_for(self, view_focus(self))
}

// The focal point's offset from the middle of the view, in pixels.
@(private)
view_center_offset :: proc(self: ^View) -> Screen_Coordinate {
	focal, size := view_focal_point(self), view_size(self)
	return focal - 0.5 * [2]f64{f64(size.width), f64(size.height)}
}

// Camera

// The center. `.Unwrapped` keeps the copy of the world that
// the camera is in; a world that doesn't wrap has no copies.
@(require_results)
view_center :: proc(self: ^View, wrap_mode: mln_style.Wrap_Mode) -> mln_style.Lat_Lng {
	return mln_style.world_mapping_unproject_from_center(
		view_world(self),
		&view_params(self).pose.center_point,
		1.0 / mln_style.TILE_SIZE_D,
		wrap_mode,
	)
}

// Zoom in the units used for motion.
@(private)
view_apparent_zoom :: proc(self: ^View) -> Apparent_Zoom {
	return pose_apparent_zoom(&view_params(self).pose, &view_params(self).projection)
}

// Zoom in the units used for dynamic limits.
@(private)
view_ground_zoom :: proc(self: ^View) -> Ground_Zoom {
	return pose_ground_zoom(&view_params(self).pose, &view_params(self).projection)
}

// The globe's radius in logical pixels.
@(private)
view_globe_radius :: proc(self: ^View) -> f64 {
	return vertical_perspective_projection_globe_radius_at(view_apparent_zoom(self))
}

// The center in the world copy the camera is in.
@(require_results)
view_center_unwrapped :: proc(self: ^View) -> mln_style.Unwrapped_Lat_Lng {
	return mln_style.Unwrapped_Lat_Lng(view_center(self, .Unwrapped))
}

// The world copy of `location` nearest the center, which bounds can keep
// past the antimeridian; `location` itself in a world that doesn't wrap.
@(require_results)
view_lat_lng_near_center :: proc(self: ^View, location: ^mln_style.Lat_Lng) -> mln_style.Lat_Lng {
	if !mln_style.world_mapping_wraps(view_projection_world(&view_params(self).projection)) {
		return location^
	}
	center := view_center(self, .Unwrapped)
	wrapped_center := mln_style.lat_lng_wrapped(center)
	nearest := mln_style.lat_lng_wrapped(location^)
	mln_style.lat_lng_unwrap_for_shortest_path(&nearest, wrapped_center)
	return mln_style.lat_lng_saturating(nearest.lat, nearest.lon + center.lon - wrapped_center.lon, .Unwrapped)
}

// The center's altitude, in meters.
@(require_results)
view_center_altitude :: proc(self: ^View) -> f64 {
	return view_params(self).pose.center_altitude
}

// Meters per pixel at the zoom, as at the center: the scale of every
// height the matrices place, so that a point at the center's altitude
// draws at the center.
@(private)
view_meters_per_pixel :: proc(self: ^View) -> f64 {
	// At a zoom in the zoom range: the globe's zooms below it scale
	// heights as zoom 0 does.
	scale := support.exp2(mln_style.clamp_f64(view_zoom(self), MIN_ZOOM, MAX_ZOOM))
	center := view_center(self, .Unwrapped)
	world := view_projection_world(&view_params(self).projection)
	return mln_style.world_mapping_height_meters_per_world_unit(world, &center) / world_size(scale)
}

// How many meters on the ground a world unit spans at `lat_lng`, whatever
// the pitch, as the map's world mapping measures them
// (`world_mapping_ground_meters_per_world_unit`): Web Mercator's scale
// at its latitude, also on the globe; in a registered projection, along
// the screen's x axis across 100 pixels of the flat map at the zoom,
// without the pitch's perspective. NaN where the projection has no place
// there.
@(require_results)
view_ground_meters_per_world_unit_at :: proc(self: ^View, lat_lng: ^mln_style.Lat_Lng) -> f64 {
	return view_ground_meters_per_world_unit_at_lng_lat(self, {lat_lng^.lon, lat_lng^.lat})
}

// `view_ground_meters_per_world_unit_at` a lng/lat in degrees.
@(private = "file")
view_ground_meters_per_world_unit_at_lng_lat :: proc(self: ^View, lng_lat: [2]f64) -> f64 {
	world := view_projection_world(&view_params(self).projection)
	coord := mln_style.Crs_Lat_Lng{lng_lat[1], lng_lat[0]}
	place: [1][2]f64
	mln_style.world_mapping_world_from_lat_lngs(world, {coord}, place[:])
	direction := view_screen_x_axis_at(self, &place[0])
	span := SCALE_SPAN_PX / world_size(view_scale(self))
	return mln_style.world_mapping_ground_meters_per_world_unit(world, coord, direction * span)
}

// How many meters a pixel spans at `lat_lng`, whatever the pitch: on the
// globe, the sphere's ground scale (`GLOBE_RADIUS_METERS / globe_radius`,
// blended with Web Mercator during a projection transition); on flat
// projections, the ground meters a world unit spans there
// (`view_ground_meters_per_world_unit_at`)
// over the pixels a world unit spans at the zoom within the zoom range.
// NaN where the projection has no place there.
@(require_results)
view_meters_per_pixel_at :: proc(self: ^View, lat_lng: ^mln_style.Lat_Lng) -> f64 {
	return view_meters_per_pixel_at_lng_lat(self, {lat_lng^.lon, lat_lng^.lat})
}

// What expressions that read the camera evaluate in the view.
@(require_results)
view_camera_context :: proc(self: ^View) -> mln_style.Camera_Context {
	camera := view_camera(self)
	size := view_size(self)
	return mln_style.Camera_Context {
		zoom = camera.zoom,
		bearing = camera.bearing,
		pitch = camera.pitch,
		roll = camera.roll,
		field_of_view = camera.fov,
		center = camera.center,
		center_altitude = camera.center_altitude,
		viewport_width = f64(size.width),
		viewport_height = f64(size.height),
		meters_per_pixel = view_meters_per_pixel_at(self, &camera.center),
		is_globe = view_is_globe(self),
	}
}

// `view_meters_per_pixel_at` a lng/lat in degrees.
@(private)
view_meters_per_pixel_at_lng_lat :: proc(self: ^View, lng_lat: [2]f64) -> f64 {
	transition := camera_view_projection_transition(self)
	if transition > 0.0 {
		if !support.is_finite(lng_lat[0]) || !support.is_finite(lng_lat[1]) {
			return math.nan_f64()
		}
		globe_mpp := VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS / view_globe_radius(self)
		if transition >= 1.0 {
			return globe_mpp
		}
		flat_mpp := view_ground_meters_per_world_unit_at_lng_lat(self, lng_lat) / world_size(view_scale(self))
		return 1.0 / mln_style.interpolate(1.0 / flat_mpp, 1.0 / globe_mpp, transition)
	}
	scale := support.exp2(mln_style.clamp_f64(view_zoom(self), MIN_ZOOM, MAX_ZOOM))
	return view_ground_meters_per_world_unit_at_lng_lat(self, lng_lat) / world_size(scale)
}

// The direction in the world square of the screen's x axis at the place
// `at` on the flat map, a unit vector: the world square's x axis where
// the screen has no direction there, as while the size is empty.
@(private = "file")
view_screen_x_axis_at :: proc(self: ^View, at: ^[2]f64) -> [2]f64 {
	screen := view_world_to_pixel(self, at)
	next := view_screen_coordinate_to_world_at(self, &Screen_Coordinate{screen.x + 1.0, screen.y}, 0.0)
	d := next - at^
	length := support.hypot(d.x, d.y)
	return d / length if length > 0.0 && support.is_finite(length) else {1.0, 0.0}
}

// The center's altitude in pixels at the zoom.
@(private = "file")
view_center_altitude_pixels :: proc(self: ^View) -> f64 {
	// A center at sea level, as on most maps, spares the conversion's
	// transcendental functions on every new view.
	if view_params(self).pose.center_altitude == 0.0 {
		return view_params(self).pose.center_altitude
	}
	return view_params(self).pose.center_altitude / view_meters_per_pixel(self)
}

@(require_results)
view_zoom :: proc(self: ^View) -> f64 {
	return f64(view_mercator_zoom(self))
}

@(private)
view_mercator_zoom :: proc(self: ^View) -> Mercator_Zoom {
	return mercator_zoom_from_scale(view_scale(self))
}

// The zoom, rounded down and clamped to the `u8` range.
@(require_results)
view_integer_zoom :: proc(self: ^View) -> u8 {
	return support.saturating_cast(u8, support.max_num(0.0, view_zoom(self)))
}

// 2 to the power of the zoom.
@(private, require_results)
view_scale :: proc(self: ^View) -> f64 {
	return view_params(self).pose.scale
}

when ODIN_TEST {
	// The map's offset from the world's center along x, in pixels at the
	// scale: the negated center.
	@(private, require_results)
	view_x :: proc(self: ^View) -> f64 {
		return -view_params(self).pose.center_point.x * world_size(view_scale(self))
	}

	// The map's offset from the world's center along y.
	@(private, require_results)
	view_y :: proc(self: ^View) -> f64 {
		return -view_params(self).pose.center_point.y * world_size(view_scale(self))
	}
}

// How lng/lat maps to the world square: Mercator, or the registered
// projection the map draws in. Borrowed: valid as `view_params` is.
@(require_results)
view_world :: proc(self: ^View) -> ^mln_style.World_Mapping {
	return view_projection_world(&view_params(self).projection)
}

// The center's place in the world square.
@(private)
view_center_world :: proc(self: ^View) -> [2]f64 {
	return 0.5 + view_params(self).pose.center_point
}

// The center's longitude, unwrapped, which tiles follow into another
// world copy as the center crosses the antimeridian; 0 on the full globe
// and in a world that doesn't wrap, which have no copies.
@(require_results)
view_world_copy_longitude :: proc(self: ^View) -> f64 {
	if mln_style.world_mapping_wraps(view_projection_world(&view_params(self).projection)) &&
	   camera_view_projection_transition(self) < 1.0 {
		return view_center(self, .Unwrapped).lon
	}
	return 0.0
}

// The map's rotation, clockwise in radians.
@(require_results)
view_bearing_rad :: proc(self: ^View) -> f64 {
	return view_params(self).pose.bearing
}

// The tilt toward the horizon. 0 looks straight down. A negative pitch,
// which a gesture stretching past a flat map reaches, leans the camera
// the other way, toward the bottom of the view: the same camera as the
// positive pitch with the map turned and the view rolled half a turn.
@(require_results)
view_pitch :: proc(self: ^View) -> f64 {
	return view_params(self).pose.pitch
}

// The pitch and roll of the same camera with a pitch of at least 0: a
// negative pitch is its opposite rolled half a turn, which puts the far
// side of the map, its horizon and its far plane, up the view.
@(private)
view_upright_pitch_and_roll :: proc(self: ^View) -> (pitch, roll: f64) {
	pose := &view_params(self).pose
	if pose.pitch < 0.0 {
		return -pose.pitch, mln_style.wrap(pose.roll + PI, -PI, PI)
	}
	return pose.pitch, pose.roll
}

// Clockwise ground bearing in the same basis as
// `view_upright_pitch_and_roll`.
@(private)
view_upright_bearing_rad :: proc(self: ^View) -> f64 {
	return view_bearing_rad(self) - PI if view_pitch(self) < 0.0 else view_bearing_rad(self)
}

@(require_results)
view_roll :: proc(self: ^View) -> f64 {
	return view_params(self).pose.roll
}

// The vertical field of view in radians.
@(require_results)
view_fov :: proc(self: ^View) -> f64 {
	return view_params(self).pose.fov
}

// The field of view that the perspective projections use: `view_fov`
// rounded to `f32`, the precision of the camera that drew the render
// tests' expected images. At full precision, edges land a fraction of a
// pixel away from theirs.
@(private)
view_perspective_fov :: proc(self: ^View) -> f64 {
	return f64(f32(view_params(self).pose.fov))
}

// The distance from the camera to the center, in pixels.
@(require_results)
view_camera_to_center_distance :: proc(self: ^View) -> f64 {
	return 0.5 * f64(view_params(self).size.height) / support.tan(view_params(self).pose.fov / 2.0)
}

// How far up the map the horizon can lie from the focal point, in
// pixels. Past 89.25 degrees of pitch it lies behind the focal point.
@(private = "file")
view_horizon_limit :: proc(self: ^View, distance: f64) -> f64 {
	pitch, _ := view_upright_pitch_and_roll(self)
	return distance * support.tan(max_mercator_horizon_angle() - pitch)
}

// Signed distance up the map from the focal point to the viewport center.
@(private = "file")
view_focal_to_center_up :: proc(self: ^View) -> f64 {
	offset := view_center_offset(self)
	return linalg.dot([2]f64{-offset.x, offset.y}, view_up_the_map(self))
}

// The horizon for a centered view, 0.85 of the way to the flat map's
// geometric horizon, within the limit on tile coverage.
@(private, require_results)
view_mercator_horizon :: proc(self: ^View) -> f64 {
	pitch, _ := view_upright_pitch_and_roll(self)
	distance := view_camera_to_center_distance(self)
	return support.min_num(distance * (support.tan(PI / 2.0 - pitch) * 0.85), view_horizon_limit(self, distance))
}

// How far up the map from the focal point a flat map ends and the sky
// starts, in pixels. A focal point up the map from the viewport center
// takes the horizon with it, so the sky never covers ground that a
// centered view shows. One down the map leaves the horizon in place, so
// the ground fills the room above it as far as it can reach.
@(private = "file")
view_focal_to_horizon :: proc(self: ^View) -> f64 {
	limit := view_horizon_limit(self, view_camera_to_center_distance(self))
	up := support.max_num(view_focal_to_center_up(self), 0.0)
	return support.min_num(view_mercator_horizon(self) + up, limit)
}

// How far up the map from the viewport center the sky starts, in pixels.
@(private, require_results)
view_sky_horizon :: proc(self: ^View) -> f64 {
	horizon := view_focal_to_horizon(self)
	offset := view_focal_to_center_up(self)
	if view_is_globe(self) || !view_shows_horizon(self) {
		return horizon - offset
	}

	// Close to the ground the far plane reaches below it to leave room
	// for low geometry. Project its intersection with the ground onto
	// the view, keeping a pixel of sky behind the edge for rounding.
	pitch, _ := view_upright_pitch_and_roll(self)
	sin, cos := support.sin_cos(pitch)
	distance := view_camera_to_center_distance(self)
	altitude := view_center_altitude(self)
	ground := support.min_num(support.min_num(view_terrain_min_elevation(self).? or_else 0.0, 0.0), altitude)
	height := distance * cos + (altitude - ground) / view_meters_per_pixel(self)
	if sin <= 0.0 || height <= 0.0 {
		return horizon - offset
	}
	edge := distance * (cos - height / view_far_z(self)) / sin
	return support.max_num(horizon, edge - 1.0) - offset
}

@(private, require_results)
view_camera_projection :: proc(self: ^View) -> Camera_Projection {
	return view_params(self).camera_projection
}

// The camera, in degrees, as the map reports it.
@(private, require_results)
view_camera :: proc(self: ^View) -> Camera {
	return {
		center = view_center(self, .Unwrapped),
		center_altitude = view_center_altitude(self),
		focus = view_focus(self),
		zoom = view_zoom(self),
		bearing = mln_style.rad2deg(view_params(self).pose.bearing),
		pitch = mln_style.rad2deg(view_params(self).pose.pitch),
		roll = mln_style.rad2deg(view_params(self).pose.roll),
		fov = mln_style.rad2deg(view_params(self).pose.fov),
	}
}

// The view as its public description, at `scale_factor` physical pixels
// in each logical pixel. Returns memory from `allocator`; free it with
// `map_view_destroy`.
@(require_results)
view_map_view :: proc(self: ^View, scale_factor: f64, allocator := context.allocator) -> Map_View {
	return {
		camera = view_camera(self),
		extent = Logical_Extent{size = view_params(self).size, scale_factor = scale_factor},
		viewport = Viewport {
			padding = view_params(self).padding,
			north_orientation = view_params(self).north_orientation,
			center_clamped_to_ground = view_params(self).center_clamped_to_ground,
			frustum_offset = view_params(self).frustum_offset,
			camera_projection = view_params(self).camera_projection,
		},
		projection = view_projection_clone(&view_params(self).projection, allocator),
	}
}

// Whether the view shows anything: it has a size and a scale.
@(private, require_results)
view_is_valid :: proc(self: ^View) -> bool {
	return(
		!mln_style.size_is_empty(view_params(self).size) &&
		support.is_finite(view_scale(self)) &&
		view_scale(self) > 0.0 \
	)
}

// The camera's position and orientation, or the default pose while the
// view isn't valid.
@(private)
view_camera_pose :: proc(self: ^View) -> Camera_Pose {
	if !view_is_valid(self) {
		return CAMERA_POSE_DEFAULT
	}
	world_size_ := world_size(view_scale(self))
	point := view_params(self).pose.center_point
	center := [3]f64{(0.5 + point.x) * world_size_, (0.5 + point.y) * world_size_, view_center_altitude_pixels(self)}
	// Orient the camera, then move it back from the center along its line
	// of sight.
	camera := camera_pose_from_angles(
		{},
		view_params(self).pose.roll,
		view_params(self).pose.pitch,
		view_bearing_rad(self),
	)
	camera.position = (center - camera_pose_forward(&camera) * view_camera_to_center_distance(self)) / world_size_
	return camera
}

// The camera's position and orientation.
@(private, require_results)
view_free_camera_options :: proc(self: ^View) -> Free_Camera_Options {
	camera := view_camera_pose(self)
	return {position = camera.position, orientation = camera.orientation}
}

// Where the camera's eye is: its point in the world square at zoom 0,
// Web Mercator's or a registered projection's (from 0 to 1 across, y
// south), and its altitude in meters, of the meters the
// view places heights in (`view_center_altitude`).
// On the globe it is the point under the eye, in the world copy nearest
// the center, with y past 0 or 1 over a polar cap, and the eye's height
// above the sea-level sphere.
@(require_results)
view_eye_position :: proc(self: ^View) -> [3]f64 {
	if view_is_globe(self) && view_is_valid(self) {
		eye := view_matrices(self).globe_camera_position
		return vertical_perspective_projection_sphere_point_to_world(self, eye) or_else eye
	}
	position := view_camera_pose(self).position
	world_size_ := world_size(view_scale(self))
	return {position.x, position.y, position.z * world_size_ * view_meters_per_pixel(self)}
}

// A 3 by 3 grid over the plane where the renderer clips the terrain and
// what stands on it, its corners, the middles of its edges and its
// center, in the units of `view_eye_position`: ground
// above a point shows as a hole into it. That plane is where the
// projection matrix's clip z is 0, about twice as far as its near
// plane, as every backend's 3D layers drop what is nearer
// (render_frame_projection.odin). On the globe it is the globe matrix's,
// which OpenGL clips nearer, at its near plane, so the points are
// farther than they need to be there, never nearer. All are the eye
// while the view shows nothing.
@(private, require_results)
view_near_plane_points :: proc(self: ^View) -> [9][3]f64 {
	eye := view_eye_position(self)
	points: [9][3]f64
	if view_matrices(self).projection == {} {
		points = eye
		return points
	}
	clip :: proc(index: int) -> [3]f64 {
		return {f64(index % 3) - 1.0, f64(index / 3) - 1.0, 0.0}
	}
	if view_is_globe(self) {
		inverse := view_matrices(self).inv_globe_view_projection
		for &out, index in points {
			point := glam.d_mat4_project_point3(inverse, clip(index))
			out = vertical_perspective_projection_sphere_point_to_world(self, point) or_else eye
		}
		return points
	}
	world_size_ := world_size(view_scale(self))
	for &out, index in points {
		point := glam.d_mat4_project_point3(view_matrices(self).inv_projection, clip(index))
		out = {point.x / world_size_, point.y / world_size_, point.z}
	}
	return points
}

// Projection

// 0 is flat, 1 is the globe, in between is the transition.
@(private, require_results)
camera_view_projection_transition :: proc(self: ^View) -> f64 {
	return view_projection_globe_transition(&view_params(self).projection)
}

// Whether the view draws the globe, also while it hands over to or from
// Mercator.
@(require_results)
view_is_globe :: proc(self: ^View) -> bool {
	return view_projection_globe_transition(&view_params(self).projection) > 0.0
}

// The globe while `view_is_globe`, Mercator otherwise.
@(require_results)
view_projection :: proc(self: ^View) -> Projection {
	return .Vertical_Perspective if view_is_globe(self) else .Mercator
}

// The same camera, size and center altitude on Mercator: the view at a
// projection transition of 0. A view on Mercator is its own. Returns memory
// from `allocator`, or another handle to a view on Mercator; free it with
// `view_destroy`.
@(private, require_results)
view_mercator :: proc(self: ^View, allocator := context.allocator) -> View {
	if !view_is_globe(self) {
		return view_clone(self)
	}
	// Without a copy of the projection, which Mercator's replaces.
	params := view_params(self)^
	params.projection = view_projection_mercator()
	return view_make(params, allocator)
}

// The tile-to-world matrix of a tile at the view's scale.
@(private, require_results)
view_tile_matrix :: proc(self: ^View, tile_id: Unwrapped_Tile_ID) -> matrix[4, 4]f64 {
	return mercator_tile_matrix(tile_id, view_scale(self))
}

// The projection of a tile, through `proj_matrix`.
@(private, require_results)
view_projection_data_with :: proc(
	self: ^View,
	tile_id: Unwrapped_Tile_ID,
	proj_matrix: ^matrix[4, 4]f64,
) -> Projection_Data {
	mercator_matrix := glam.d_mat4_mul_mat4(proj_matrix^, view_tile_matrix(self, tile_id))
	return projection_projection_data(view_projection(self), self, tile_id, &mercator_matrix)
}

// The projection of a tile, through the projection matrix.
@(require_results)
view_projection_data :: proc(self: ^View, tile_id: Unwrapped_Tile_ID) -> Projection_Data {
	return view_projection_data_with(self, tile_id, &view_matrices(self).projection)
}

// The projection of a tile whose Mercator tile-to-clip matrix is
// `mercator_matrix`.
@(private, require_results)
view_projection_data_for_matrix :: proc(
	self: ^View,
	tile_id: Unwrapped_Tile_ID,
	mercator_matrix: ^matrix[4, 4]f64,
) -> Projection_Data {
	return projection_projection_data(view_projection(self), self, tile_id, mercator_matrix)
}

// The lowest ground near the center while terrain draws, in meters,
// exaggerated; nil without terrain
// (`transform_state_set_terrain_min_elevation`).
@(require_results)
view_terrain_min_elevation :: proc(self: ^View) -> Maybe(f64) {
	return view_params(self).terrain_min_elevation
}

// The distance from the camera to the near plane of the projection matrix,
// in pixels: 1, or a fiftieth of the view's height while terrain draws,
// for the depth precision raised ground needs. The globe's matrix takes it
// while terrain draws too.
@(private, require_results)
view_near_z :: proc(self: ^View) -> f64 {
	return view_volume_near_z(self) if view_params(self).terrain_min_elevation != nil else 1.0
}

// Matrix near plane for terrain and raised geometry. A fiftieth of the
// height preserves depth precision without cutting off nearby roofs.
@(private, require_results)
view_volume_near_z :: proc(self: ^View) -> f64 {
	return f64(view_size(self).height) / 50.0
}

// Distances at clip Z zero and W. The matrix itself maps the near
// plane to -W, but the renderer clips Mercator volumes at zero.
@(private, require_results)
view_volume_clip_distances :: proc(self: ^View, terrain: bool) -> (near_distance, far_distance: f64) {
	near := view_near_z(self) if terrain else view_volume_near_z(self)
	far := view_far_z(self)
	return 2.0 * near * far / (far + near), far
}

// A tighter near plane for flat 2D layers when the horizon is visible:
// half the minimum eye-space depth of any point on the `z = 0` plane
// inside the viewport, bounded between `view_near_z` and the
// 3D near-clipped plane (`height / 50`). Keeping `far_z / near_z` smaller
// steepens the NDC depth gradient across the horizon so GPUs that clip
// against quantized window depth still cut cleanly at the far plane.
@(private, require_results)
view_horizon_near_z :: proc(self: ^View) -> f64 {
	base := view_near_z(self)
	if view_is_globe(self) || !view_shows_horizon(self) || view_params(self).terrain_min_elevation != nil {
		return base
	}
	params := view_params(self)
	half_width := 0.5 * f64(params.size.width)
	half_height := 0.5 * f64(params.size.height)
	if half_height <= 0.0 {
		return base
	}
	camera_altitude :=
		math.cos(params.pose.pitch) * view_camera_to_center_distance(self) + view_center_altitude_pixels(self)
	if camera_altitude <= 0.0 {
		return base
	}
	offset := view_center_offset(self)
	max_dx := half_width + abs(offset.x)
	max_dy := half_height + abs(offset.y)
	tan_corner := (support.hypot(max_dx, max_dy) / half_height) * support.tan(view_perspective_fov(self) / 2.0)
	cos_corner := 1.0 / math.sqrt(1.0 + tan_corner * tan_corner)
	max_near := support.max_num(support.min_num(view_volume_near_z(self), view_far_z(self) * 0.1), base)
	return support.clamp_nan(0.5 * camera_altitude * cos_corner, base, max_near)
}

// In pixels at the zoom, how far the camera is from sea level along the
// view, past the center by its altitude, at the pitch up to the horizon's
// limit, and at least half the distance to the center.
@(private, require_results)
view_camera_to_sea_level_distance :: proc(self: ^View) -> f64 {
	camera_to_center_distance := view_camera_to_center_distance(self)
	pitch, _ := view_upright_pitch_and_roll(self)
	limited_pitch := support.min_num(pitch, max_mercator_horizon_angle())
	return support.max_num(
		camera_to_center_distance / 2.0,
		camera_to_center_distance + view_center_altitude_pixels(self) / math.cos(limited_pitch),
	)
}

// The distance from the camera to the far plane of the projection matrix,
// in pixels at the zoom: where the top of the view or the horizon,
// whichever is nearer, meets the plane of the lowest of the center, the
// ground and 100 m below the camera. The ground is sea level, or the
// terrain's lowest ground while terrain draws. The frustum offset shortens
// it. In a registered projection the depth below the camera is the same
// share of its world as 100 m is of Mercator's, so that its far plane is
// Mercator's for a view of the same share of the world.
@(private, require_results)
view_far_z :: proc(self: ^View) -> f64 {
	return view_far_z_with(self, view_params(self).min_content_elevation)
}

// `view_far_z` for the ground plane or terrain surface, ignoring any
// below-ground content extension (for fog depth normalization).
@(private, require_results)
view_ground_far_z :: proc(self: ^View) -> f64 {
	return view_far_z_with(self, 0.0)
}

@(private = "file")
view_far_z_with :: proc(self: ^View, min_content_elevation: f64) -> f64 {
	params := view_params(self)
	camera_to_center_distance := view_camera_to_center_distance(self)
	pixels_per_meter := 1.0 / view_meters_per_pixel(self)

	// Heights in pixels at the zoom.
	ground :=
		((params.terrain_min_elevation.? or_else 0.0) + support.min_num(min_content_elevation, 0.0)) * pixels_per_meter
	center_altitude := view_center_altitude_pixels(self)
	pitch, _ := view_upright_pitch_and_roll(self)
	limited_pitch := support.min_num(pitch, max_mercator_horizon_angle())
	camera_to_sea_level_distance := view_camera_to_sea_level_distance(self)
	camera_altitude := math.cos(pitch) * camera_to_center_distance + center_altitude
	// A fixed 100 m would reach far below the ground of a small world,
	// such as the identity's 180 m one, and draw it to the horizon.
	world := view_projection_world(&params.projection)
	below_camera :=
		100.0 *
		(mln_style.world_mapping_world_extent_meters(world) /
				mln_style.world_mapping_world_extent_meters(&mln_style.mercator))
	lowest := support.min_num(
		support.min_num(center_altitude, ground),
		camera_altitude - below_camera * pixels_per_meter,
	)
	// This cosine and the sine below aren't the pair that `support.sin_cos`
	// gives, whose last bit differs now and then.
	lowest_plane := camera_to_sea_level_distance
	if lowest < 0.0 {
		lowest_plane -= lowest / math.cos(limited_pitch)
	}

	return (math.sin(limited_pitch) * view_distance_past_center(self, lowest_plane) + lowest_plane) * 1.01
}

// How far past the center of the view, along a plane under the camera
// that the line of sight meets `plane` pixels away, the view draws the
// plane: to where the ray to its edge farthest up the map meets it, or
// the ray to the horizon where that is nearer. The law of sines in the
// triangle of the camera, the center and that place, whose angle there
// is taken as no less than 0.01 radians.
@(private = "file")
view_distance_past_center :: proc(self: ^View, plane: f64) -> f64 {
	pitch, _ := view_upright_pitch_and_roll(self)
	ground_angle := PI / 2.0 + pitch
	along :: proc(ground_angle, plane, angle: f64) -> f64 {
		return math.sin(angle) * plane / math.sin(mln_style.clamp_f64(PI - ground_angle - angle, 0.01, PI - 0.01))
	}
	return support.min_num(
		along(ground_angle, plane, support.atan(view_tan_fov_above_center(self))),
		along(ground_angle, plane, view_fov_center_to_horizon(self)),
	)
}

// Whether a flat map ends inside the view: its edge farthest up the map
// reaches past the horizon, where the sky starts.
@(private, require_results)
view_shows_horizon :: proc(self: ^View) -> bool {
	return view_fov_center_to_horizon(self) < support.atan(view_tan_fov_above_center(self))
}

// The tangent of the angle from the focal point to the view's edge
// farthest up the map, in units where 1 is a pixel at the center of the
// map: to the top edge of an upright view, and to its farthest corner as
// the view turns.
@(private = "file")
view_tan_fov_above_center :: proc(self: ^View) -> f64 {
	params := view_params(self)
	half_width := 0.5 * f64(params.size.width)
	half_height := 0.5 * f64(params.size.height)
	offset := view_center_offset(self)
	// The view's reach from its focal point to each edge, in pixels.
	left, right := half_width + offset.x, half_width - offset.x
	top, bottom := half_height + offset.y - params.frustum_offset.top, half_height - offset.y
	up := view_up_the_map(self)
	reach := support.max_num(up.x * right, -up.x * left) + support.max_num(up.y * top, -up.y * bottom)
	return reach / half_height * support.tan(params.pose.fov / 2.0)
}

// The angle from the focal point up the map to the ground's horizon.
// The ground must reach the focal point even when the sky starts below it.
@(private = "file")
view_fov_center_to_horizon :: proc(self: ^View) -> f64 {
	horizon := support.atan(view_focal_to_horizon(self) / view_camera_to_center_distance(self))
	return support.max_num(horizon, PI / 2.0 - max_mercator_horizon_angle())
}

// How far up the map from the focal point, in pixels, the view draws a
// flat map's sea level: where the place `view_far_z` reaches
// on a plane at sea level draws, whatever the zoom and the center's
// altitude. The far plane of a view whose lowest plane is under sea
// level is farther.
@(private)
view_sea_level_reach :: proc(self: ^View) -> f64 {
	pitch, _ := view_upright_pitch_and_roll(self)
	sin_, cos_ := support.sin_cos(support.min_num(pitch, max_mercator_horizon_angle()))
	past := view_distance_past_center(self, 1.0)
	return view_camera_to_center_distance(self) * past * cos_ / (1.0 + past * sin_)
}

// The unit direction up the map in the view, toward its far side, x
// right and y up, which the roll and the north orientation turn: a roll
// of 90 degrees turns the left edge up, and a negative pitch the bottom
// edge.
@(private)
view_up_the_map :: proc(self: ^View) -> [2]f64 {
	_, roll := view_upright_pitch_and_roll(self)
	sin_, cos_ := support.sin_cos(roll)
	return glam.d_vec2_rotate(glam.d_vec2_from_angle(-view_north_orientation_angle(self)), {-sin_, cos_})
}

// The projection matrix with its near plane at `near_z` pixels, aligned
// to the pixel grid if `aligned`; zero while the size is empty.
@(private, require_results)
view_projection_matrix_with :: proc(self: ^View, near_z: f64, aligned: bool) -> matrix[4, 4]f64 {
	params := view_params(self)
	if mln_style.size_is_empty(params.size) {
		return {}
	}

	offset := view_center_offset(self)
	width := f64(params.size.width)
	height := f64(params.size.height)

	camera := view_camera_pose(self)
	pixels_per_meter := 1.0 / view_meters_per_pixel(self)
	world_to_camera := camera_pose_world_to_camera(&camera, view_scale(self), pixels_per_meter)
	camera_to_clip := glam.opengl_perspective(view_perspective_fov(self), width / height, near_z, view_far_z(self))

	// The vanishing point moves to the focal point, from -1 to 1 across
	// the view.
	camera_to_clip[0, 2] = -offset.x * 2.0 / width
	camera_to_clip[1, 2] = offset.y * 2.0 / height

	if params.north_orientation != .Upwards {
		glam.d_mat4_mul_assign(&camera_to_clip, glam.d_mat4_from_rotation_z(-view_north_orientation_angle(self)))
	}

	proj_matrix := glam.d_mat4_mul_mat4(camera_to_clip, world_to_camera)

	if oblique, ok := params.camera_projection.(Camera_Projection_Oblique); ok {
		height_offset := oblique.height_offset
		// Without perspective on height, z shifts x and y by `height_offset`
		// screen pixels (x right, y down) per pixel of height at camera
		// center. Apply the shear relative to `center_altitude` so the
		// camera center at its altitude stays centered with w = center_distance.
		center_distance := view_camera_to_center_distance(self)
		old_z := proj_matrix[2]
		new_z := [4]f64 {
			height_offset.x * pixels_per_meter * center_distance * 2.0 / width,
			-height_offset.y * pixels_per_meter * center_distance * 2.0 / height,
			old_z.z,
			0.0,
		}
		proj_matrix[2] = new_z
		if params.pose.center_altitude != 0.0 {
			proj_matrix[3] += (old_z - new_z) * params.pose.center_altitude
		}
	}

	// The pixel-aligned matrix, for raster tiles: the center moves to a
	// whole pixel, and by half a pixel more along a side of odd length,
	// with the shift turned by the bearing and kept within half a pixel,
	// so that rasters at right angles draw crisp.
	if aligned {
		world_size_ := world_size(view_scale(self))
		d := -(0.5 + params.pose.center_point) * world_size_

		x_shift := f64(params.size.width % 2) / 2.0
		y_shift := f64(params.size.height % 2) / 2.0
		bearing_sin, angle_cos := support.sin_cos(view_bearing_rad(self))
		angle_sin := -bearing_sin
		dxa := -modf_fraction(d.x) + angle_cos * x_shift + angle_sin * y_shift
		dya := -modf_fraction(d.y) + angle_cos * y_shift + angle_sin * x_shift
		glam.d_mat4_mul_assign(
			&proj_matrix,
			glam.d_mat4_from_translation({dxa - 1.0 if dxa > 0.5 else dxa, dya - 1.0 if dya > 0.5 else dya, 0.0}),
		)
	}
	return proj_matrix
}

when ODIN_TEST || FEATURE_BENCH {
	// The projection matrix: from world pixels at the scale, z in meters, to
	// clip space.
	@(private, require_results)
	view_projection_matrix :: proc(self: ^View) -> matrix[4, 4]f64 {
		return view_matrices(self).projection
	}
}

@(private, require_results)
view_inverse_projection_matrix :: proc(self: ^View) -> matrix[4, 4]f64 {
	return view_matrices(self).inv_projection
}

// The globe's view projection, from unit-sphere space to clip space,
// while `view_is_globe`.
@(private, require_results)
view_globe_view_projection_matrix :: proc(self: ^View) -> matrix[4, 4]f64 {
	return view_matrices(self).globe_view_projection
}

@(private, require_results)
view_inverse_globe_view_projection_matrix :: proc(self: ^View) -> matrix[4, 4]f64 {
	return view_matrices(self).inv_globe_view_projection
}

// The plane, as `ax + by + cz + d`, that separates the globe's visible
// hemisphere from its back.
@(private, require_results)
view_globe_clipping_plane :: proc(self: ^View) -> [4]f64 {
	return view_matrices(self).globe_clipping_plane
}

// The camera in unit-sphere space.
@(require_results)
view_globe_camera_position :: proc(self: ^View) -> [3]f64 {
	return view_matrices(self).globe_camera_position
}

// The center of the map in the units that `coord` takes: world pixels
// over the tile size, at the scale.
@(private = "file")
view_center_coordinate :: proc(self: ^View) -> [3]f64 {
	point := view_params(self).pose.center_point
	scale := view_scale(self)
	return {(0.5 + point.x) * scale, (0.5 + point.y) * scale, 0.0}
}

// The matrix from world space in tiles to screen pixels, y down.
@(private = "file")
view_coordinate_point_matrix :: proc(self: ^View, proj_matrix: ^matrix[4, 4]f64) -> matrix[4, 4]f64 {
	size := view_params(self).size
	pixel_matrix := glam.d_mat4_mul_mat4(
		glam.d_mat4_from_scale({f64(size.width) / 2.0, -f64(size.height) / 2.0, 1.0}),
		glam.d_mat4_from_translation({1.0, -1.0, 0.0}),
	)
	return glam.d_mat4_mul_mat4(
		glam.d_mat4_mul_mat4(pixel_matrix, proj_matrix^),
		glam.d_mat4_from_scale({mln_style.TILE_SIZE_D, mln_style.TILE_SIZE_D, 1.0}),
	)
}

// Conversions

// The screen point of a location, measured from the top edge (y down).
@(require_results)
view_lat_lng_to_screen_coordinate :: proc(self: ^View, lat_lng: ^mln_style.Lat_Lng) -> Screen_Coordinate {
	return view_lat_lng_to_screen_coordinate_at(self, lat_lng, 0.0)
}

// The screen point of a location `height` meters above sea level,
// measured from the top edge (y down). The globe raises it along its
// vertical.
@(private, require_results)
view_lat_lng_to_screen_coordinate_at :: proc(
	self: ^View,
	lat_lng: ^mln_style.Lat_Lng,
	height: f64,
) -> Screen_Coordinate {
	point, _ := view_clip_point_at(self, lat_lng, height)
	return point
}

when ODIN_TEST {
	// The screen point of a location and its clip-space position, whose w
	// is negative behind the camera. Both are zero while the size is empty.
	@(private, require_results)
	view_lat_lng_to_screen_coordinate_with_clip :: proc(
		self: ^View,
		lat_lng: ^mln_style.Lat_Lng,
	) -> (
		point: Screen_Coordinate,
		clip: [4]f64,
	) {
		return view_clip_point_at(self, lat_lng, 0.0)
	}
}

// The screen point of a location `height` meters above sea level, and how
// far in front of the camera's eye plane it lies, over the camera's
// distance to its center: zero or less behind the camera, where the
// point is the location's mirror image through the camera. Both are
// zero while the size is empty.
@(private, require_results)
view_lat_lng_to_screen_coordinate_and_depth_at :: proc(
	self: ^View,
	lat_lng: ^mln_style.Lat_Lng,
	height: f64,
) -> (
	point: Screen_Coordinate,
	depth: f64,
) {
	if mln_style.size_is_empty(view_params(self).size) {
		return {0.0, 0.0}, 0.0
	}
	clip: [4]f64
	point, clip = view_clip_point_at(self, lat_lng, height)
	return point, clip.w / view_camera_to_center_distance(self)
}

// Top-left pixel and homogeneous clip position, both zero for an empty view.
@(private = "file")
view_clip_point_at :: proc(
	self: ^View,
	lat_lng: ^mln_style.Lat_Lng,
	height: f64,
) -> (
	point: Screen_Coordinate,
	clip: [4]f64,
) {
	if mln_style.size_is_empty(view_params(self).size) {
		return {0.0, 0.0}, {}
	}

	if view_is_globe(self) {
		return vertical_perspective_projection_lat_lng_to_screen_coordinate(self, lat_lng, height)
	}

	pt := mln_style.world_mapping_project(
		view_projection_world(&view_params(self).projection),
		lat_lng,
		view_scale(self),
	)
	p := glam.d_mat4_mul_vec4(
		view_matrices(self).coord,
		{pt.x / mln_style.TILE_SIZE_D, pt.y / mln_style.TILE_SIZE_D, height, 1.0},
	)
	return p.xy / p.w, p
}

// The pixel, measured from the top left, of a place in
// the world square at sea level on the flat map; zero while the size is
// empty.
@(private)
view_world_to_pixel :: proc(self: ^View, world: ^[2]f64) -> Screen_Coordinate {
	if mln_style.size_is_empty(view_params(self).size) {
		return {0.0, 0.0}
	}
	p := view_world_to_homogeneous_pixel(self, world, 0.0)
	return p.xy / p.w
}

// The pixel, measured from the top left, of a place in the world square
// `height` meters above sea level on the flat map, in homogeneous
// coordinates: before the divide by w, which is negative behind the
// camera. Zero while the size is empty.
@(private)
view_world_to_homogeneous_pixel :: proc(self: ^View, world: ^[2]f64, height: f64) -> [4]f64 {
	world_size_ := world_size(view_scale(self))
	return glam.d_mat4_mul_vec4(
		view_matrices(self).coord,
		{world.x * world_size_ / mln_style.TILE_SIZE_D, world.y * world_size_ / mln_style.TILE_SIZE_D, height, 1.0},
	)
}

// Whether a place in the world square, at sea level on the flat map, is
// in front of the camera and inside the view: never for a place that is
// NaN, or while the size is empty.
@(private)
view_world_point_on_screen :: proc(self: ^View, world: ^[2]f64) -> bool {
	if mln_style.size_is_empty(view_params(self).size) {
		return false
	}
	p := view_world_to_homogeneous_pixel(self, world, 0.0)
	width, height := f64(view_params(self).size.width), f64(view_params(self).size.height)
	x, y := p.x / p.w, p.y / p.w
	return p.w > 0.0 && 0.0 <= x && x <= width && 0.0 <= y && y <= height
}

// Whether the globe hides a location from the camera; a Mercator view
// hides nothing.
@(private, require_results)
view_is_location_occluded :: proc(self: ^View, lat_lng: ^mln_style.Lat_Lng) -> bool {
	return view_is_location_occluded_at(self, lat_lng, 0.0)
}

// Whether the globe hides a location `height` meters above sea level
// from the camera: its horizon hides a location on the surface, and only
// the planet itself hides a raised one, which can draw past the horizon.
// A Mercator view hides nothing.
@(private, require_results)
view_is_location_occluded_at :: proc(self: ^View, lat_lng: ^mln_style.Lat_Lng, height: f64) -> bool {
	if mln_style.size_is_empty(view_params(self).size) || !view_is_globe(self) {
		return false
	}
	return vertical_perspective_projection_hides(self, lat_lng, height)
}

// The tile coordinate under a screen point (y down) at `at_zoom`.
@(private, require_results)
view_tile_at_pixel :: proc(self: ^View, point: ^Screen_Coordinate, at_zoom: u8) -> Tile_Coordinate {
	if mln_style.size_is_empty(view_params(self).size) {
		return {}
	}

	if view_is_globe(self) {
		lat_lng, ok := vertical_perspective_projection_screen_coordinate_to_lat_lng(self, point, 0.0, .Unwrapped)
		if !ok {
			return {}
		}
		return tile_coordinate_from_lat_lng(f64(at_zoom), &lat_lng, view_world(self))
	}

	return view_mercator_screen_coordinate_to_tile_coordinate(self, point, at_zoom, 0.0)
}

// The tile coordinate at `at_zoom` where the line of sight through
// `point` (y down) meets the plane `height` meters above sea level; where
// the line doesn't descend, the point at clip depth 0.
@(private = "file")
view_mercator_screen_coordinate_to_tile_coordinate :: proc(
	self: ^View,
	point: ^Screen_Coordinate,
	at_zoom: u8,
	height: f64,
) -> Tile_Coordinate {
	// The point's depth isn't known: unproject it at two depths, and take
	// where the line between them meets the plane.
	inverted := view_matrices(self).inverted_from_center
	offset0 := glam.d_mat4_project_point3(inverted, {point.x, point.y, 0.0})
	offset1 := glam.d_mat4_project_point3(inverted, {point.x, point.y, 1.0})

	z0 := offset0.z
	z1 := offset1.z
	// `z0 - 0.0` is `z0`, so sea level is the flat map's plane to the bit.
	t := 0.0 if z0 <= z1 else -(z0 - height) / (z1 - z0)

	offset := offset0 + (offset1 - offset0) * t
	center := view_center_coordinate(self)
	factor := support.powi(f64(2.0), i32(at_zoom))
	scale := view_scale(self)
	return {p = (center.xy + offset.xy) / scale * factor, z = f64(at_zoom)}
}

// The location under `point`, measured from the top edge (y down).
// Fails with `.Invalid_Argument` for a NaN or infinite point.
view_screen_coordinate_to_lat_lng :: proc(
	self: ^View,
	point: ^Screen_Coordinate,
	wrap_mode: mln_style.Wrap_Mode,
) -> (
	lat_lng: mln_style.Lat_Lng,
	err: mln_style.Error,
) {
	return view_screen_coordinate_to_lat_lng_at(self, point, 0.0, wrap_mode)
}

// The location where the line of sight through `point`, measured from
// the top edge (y down), meets the plane `height` meters above sea
// level; where the line doesn't descend, as at sea level, the point it
// passes a little way from the camera. The globe meets the sphere
// `height` meters above sea level, and a line that misses it the
// nearest point of that sphere's horizon. Fails as
// `view_screen_coordinate_to_lat_lng`.
view_screen_coordinate_to_lat_lng_at :: proc(
	self: ^View,
	point: ^Screen_Coordinate,
	height: f64,
	wrap_mode: mln_style.Wrap_Mode,
) -> (
	lat_lng: mln_style.Lat_Lng,
	err: mln_style.Error,
) {
	// Without a size the point is Mercator's, as the tile coordinate is.
	if view_is_globe(self) && !mln_style.size_is_empty(view_params(self).size) {
		if math.is_nan(point.x) || math.is_nan(point.y) {
			return {}, mln_style.error_invalid_argument("screen coordinate must not be NaN")
		}
		if !support.is_finite(point.x) || !support.is_finite(point.y) {
			return {}, mln_style.error_invalid_argument("screen coordinate must not be infinite")
		}
		location, ok := vertical_perspective_projection_screen_coordinate_to_lat_lng(self, point, height, wrap_mode)
		if !ok {
			return {}, mln_style.error_invalid_argument("the camera shows no location")
		}
		return location, nil
	}
	coord: Tile_Coordinate
	if !mln_style.size_is_empty(view_params(self).size) {
		coord = view_mercator_screen_coordinate_to_tile_coordinate(self, point, 0, height)
	}
	return mln_style.world_mapping_unproject(
		view_projection_world(&view_params(self).projection),
		&coord.p,
		1.0 / mln_style.TILE_SIZE_D,
		wrap_mode,
	)
}

// Whether the line of sight through `point`, measured from the top
// edge (y down), meets the plane `height` meters above sea level at a
// place with a location of its own (`world_mapping_has_lat_lng`):
// anywhere on the globe, and on the flat map not past where a
// registered projection's converter answers, as above or below the
// identity's square, which the map shows as it shows the sky.
@(private)
view_has_lat_lng_at :: proc(self: ^View, point: ^Screen_Coordinate, height: f64) -> bool {
	if view_is_globe(self) {
		return true
	}
	world := view_screen_coordinate_to_world_at(self, point, height)
	return mln_style.world_mapping_has_lat_lng(view_projection_world(&view_params(self).projection), &world)
}

// The place in the world square where the line of sight through
// `point`, measured from the top edge (y down), meets the plane
// `height` meters above sea level on the flat map, where
// `view_screen_coordinate_to_lat_lng_at` finds its location.
@(require_results)
view_screen_coordinate_to_world_at :: proc(self: ^View, point: ^Screen_Coordinate, height: f64) -> [2]f64 {
	return view_mercator_screen_coordinate_to_tile_coordinate(self, point, 0, height).p
}

// The line of sight through `point`, measured from the top edge (y
// down), from the near plane to the far plane: each end's Web Mercator
// point at zoom 0 (x in the world copy the view shows it in) and its
// height in meters. `ok` is false on the globe, while the view shows nothing,
// and for a point that isn't finite.
@(require_results)
view_line_of_sight :: proc(self: ^View, point: ^Screen_Coordinate) -> (near, far: [3]f64, ok: bool) {
	if view_is_globe(self) || view_matrices(self).projection == {} {
		return {}, {}, false
	}
	// The matrices are OpenGL's: clip depth runs from -1 at the near plane
	// to 1 at the far plane.
	world :: proc(self: ^View, point: ^Screen_Coordinate, depth: f64) -> [3]f64 {
		center := view_center_coordinate(self)
		scale := view_scale(self)
		offset := glam.d_mat4_project_point3(view_matrices(self).inverted_from_center, {point.x, point.y, depth})
		return {(center.x + offset.x) / scale, (center.y + offset.y) / scale, offset.z}
	}
	near, far = world(self, point, -1.0), world(self, point, 1.0)
	if !glam.d_vec3_is_finite(near) || !glam.d_vec3_is_finite(far) {
		return {}, {}, false
	}
	return near, far, true
}

// How much farther the top-left corner of the view is from the
// camera than the center, by which queries pad what they look for; 0
// while the size is empty.
@(private, require_results)
view_max_pitch_scale_factor :: proc(self: ^View) -> f64 {
	if mln_style.size_is_empty(view_params(self).size) {
		return 0.0
	}
	// The globe pads queries with the Mercator factor, from the corner's
	// unclamped Mercator position.
	corner := view_mercator_screen_coordinate_to_tile_coordinate(self, &Screen_Coordinate{0.0, 0.0}, 0, 0.0)
	// A point on the screen has a location unless the view holds NaN.
	world := view_projection_world(&view_params(self).projection)
	lat_lng, err := mln_style.world_mapping_unproject(world, &corner.p, 1.0 / mln_style.TILE_SIZE_D, .Unwrapped)
	if err != nil {
		return 0.0
	}

	scale := view_scale(self)
	pt: [2]f64
	if view_is_globe(self) {
		pt = corner.p * scale
	} else {
		projected := mln_style.world_mapping_project(world, &lat_lng, scale)
		pt = projected / mln_style.TILE_SIZE_D
	}
	top_point := glam.d_mat4_mul_vec4(view_matrices(self).coord, {pt.x, pt.y, 0.0, 1.0})
	return top_point.w / view_camera_to_center_distance(self)
}
