package mln_engine

import "core:math"
import "core:math/linalg"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

@(private = "file")
PI :: f64(math.PI)

@(private = "file", require_results)
extend :: #force_inline proc "contextless" (v: [3]f64, w: f64) -> [4]f64 {
	return {v.x, v.y, v.z, w}
}

// `mln_style.lat_lng_with_mode` without its error.
@(private = "file", require_results)
location_with_mode :: proc(lat, lon: f64, mode: mln_style.Wrap_Mode) -> (location: mln_style.Lat_Lng, ok: bool) {
	lat_lng, err := mln_style.lat_lng_with_mode(lat, lon, mode)
	if err != nil {
		return {}, false
	}
	return lat_lng, true
}

// The angle between two unit vectors, in radians.
@(private = "file", require_results)
arc_between :: proc(a, b: [3]f64) -> f64 {
	return support.acos(support.clamp_nan(linalg.dot(a, b), -1.0, 1.0))
}

// `vertical_perspective_projection_surface_vector` with a sine and a cosine of
// the latitude that aren't the pair `support.sin_cos` gives. The two differ in
// the last bit now and then, and the golden tests fix the bits of the callers'
// results.
@(private = "file", require_results)
surface_vector_taken_apart :: proc(lat_lng: ^mln_style.Lat_Lng) -> [3]f64 {
	lat := mln_style.deg2rad(lat_lng^.lat)
	sin_lng, cos_lng := support.sin_cos(mln_style.deg2rad(lat_lng^.lon))
	len_ := math.cos(lat)
	return {sin_lng * len_, math.sin(lat), cos_lng * len_}
}

// How far from the polar axis a unit-sphere point can be and still be on its
// pole, with no longitude of its own: such a point takes longitude 0.
@(private = "file")
POLE_AXIS_DISTANCE :: f64(1e-6)

@(private = "file")
rotate_x :: proc(v: [3]f64, rad: f64) -> [3]f64 {
	return glam.d_mat3_mul_vec3(glam.d_mat3_from_rotation_x(rad), v)
}

@(private = "file")
rotate_y :: proc(v: [3]f64, rad: f64) -> [3]f64 {
	return glam.d_mat3_mul_vec3(glam.d_mat3_from_rotation_y(rad), v)
}

@(private = "file")
rotate_z :: proc(v: [3]f64, rad: f64) -> [3]f64 {
	return glam.d_mat3_mul_vec3(glam.d_mat3_from_rotation_z(rad), v)
}

// Whether the planet stands between the camera and a point, both on the unit
// sphere's scale.
@(private = "file")
line_of_sight_blocked :: proc(camera, point: [3]f64) -> bool {
	to_point := point - camera
	length_sq := linalg.length2(to_point)
	if length_sq == 0.0 {
		return false
	}
	t := support.clamp_nan(-linalg.dot(camera, to_point) / length_sq, 0.0, 1.0)
	return linalg.length2(camera + to_point * t) < 1.0
}

// The distance along a ray to where it first meets the unit sphere at the
// origin, solved in a form that stays precise for rays that barely graze
// it.
@(private = "file")
ray_sphere_intersection :: proc(origin, direction: [3]f64) -> (distance: f64, ok: bool) {
	origin_dot_direction := linalg.dot(origin, direction)
	inner := origin - direction * origin_dot_direction
	discriminant := 1.0 - linalg.length2(inner)
	// A NaN ray, from a NaN point, hits nothing.
	if math.is_nan(discriminant) || discriminant < 0.0 {
		return 0, false
	}
	c := linalg.length2(origin) - 1.0
	q := -origin_dot_direction + (f64(1.0) if origin_dot_direction < 0.0 else f64(-1.0)) * math.sqrt(discriminant)
	t0 := c / q
	t1 := q
	// Both behind the ray's origin, as for a ray into the sky past a nearby
	// planet: no intersection.
	if support.max_num(t0, t1) < 0.0 {
		return 0, false
	}
	return support.min_num(t0, t1), true
}

@(private = "file")
point_plane_signed_distance :: proc(plane: [4]f64, point: [3]f64) -> f64 {
	return linalg.dot(plane, extend(point, 1.0))
}

// Whether the planet hides the point `height_scale` radii out along
// `surface`, a point on the unit sphere, from `camera`: the horizon plane
// hides a point on the surface, and only the planet itself hides a raised
// one.
@(private = "file")
planet_hides :: proc(clipping_plane: [4]f64, camera: [3]f64, surface: [3]f64, height_scale: f64) -> bool {
	if height_scale <= 1.0 {
		return point_plane_signed_distance(clipping_plane, surface) < 0.0
	}
	return line_of_sight_blocked(camera, surface * height_scale)
}

@(private = "file")
ray_direction_from_pixel :: proc(
	view: ^View,
	point: ^Screen_Coordinate,
	inverse_view_projection: ^matrix[4, 4]f64,
) -> [3]f64 {
	size := view_size(view)
	clip := [3]f64{point.x / f64(size.width) * 2.0 - 1.0, 1.0 - point.y / f64(size.height) * 2.0, 1.0}
	return glam.d_vec3_normalize(
		glam.d_mat4_project_point3(inverse_view_projection^, clip) - view_globe_camera_position(view),
	)
}

// Angle to rotate the vector `from` onto the direction of `to`.
@(private = "file")
angle_to_rotate_between_vectors_2d :: proc(from, to: [2]f64) -> f64 {
	u := from / linalg.length(from)
	v := to / linalg.length(to)
	angle := support.acos(support.clamp_nan(linalg.dot(u, v), -1.0, 1.0))
	return angle if linalg.cross(u, v) > 0.0 else -angle
}

@(private = "file")
distance_of_angles_radians :: proc(a, b: f64) -> f64 {
	two_pi := 2.0 * PI
	d := math.mod(math.mod(a - b, two_pi) + two_pi, two_pi)
	return support.min_num(d, two_pi - d)
}

// The integral of 1 / cos(x): where the longitude gets to when the globe
// turns at a steady rate.
@(private = "file")
integrate_secant :: proc(x: f64) -> f64 {
	half := 0.5 * x
	sin, cos := support.sin_cos(half)
	return support.ln(sin + cos) - support.ln(cos - sin)
}

@(private = "file")
sign :: proc(value: f64) -> i32 {
	return i32(value > 0.0) - i32(value < 0.0)
}

// The globe: tile geometry projected onto a unit sphere, viewed with a
// vertical perspective camera. Derived from MapLibre GL JS's
// `vertical_perspective_transform.ts`.
Vertical_Perspective_Projection :: struct {}

Center_And_Bearing :: struct {
	center:  mln_style.Lat_Lng,
	// In degrees, with the sign of `Camera_Options`.
	bearing: f64,
}

// Where a drag with the bearing free grabbed the planet: the view as the
// drag started and the direction of the point it grabbed, on the sphere the
// drag holds (`vertical_perspective_projection_trackball_drag`).
//
// Free it with `trackball_hold_destroy`.
@(private)
Trackball_Hold :: struct {
	start:   View, // Strong.
	grabbed: [3]f64,
}

// Another handle to the same view. Free it with `trackball_hold_destroy`.
@(private, require_results)
trackball_hold_clone :: proc(self: ^Trackball_Hold) -> Trackball_Hold {
	return {start = view_clone(&self.start), grabbed = self.grabbed}
}

@(private)
trackball_hold_destroy :: proc(self: ^Trackball_Hold) {
	view_destroy(&self.start)
	self^ = {}
}

// A turn of the planet about one axis, as a drag with the bearing free
// makes it: `axis` is a unit vector in the planet's frame, and the planet
// turns `radians_per_pixel` for each pixel of screen travel.
@(private)
Globe_Turn :: struct {
	axis:              [3]f64,
	radians_per_pixel: f64,
}

// How a zoom around a point near the horizon eases from the exact solution
// to the damped one.
@(private = "file")
RAY_SURFACE_DISTANCE_FOR_SLOWING_START :: f64(0.3)
@(private = "file")
SLOWING_MULTIPLIER :: f64(0.5)
@(private = "file")
INTERPOLATE_TO_HEURISTIC_START_LNG :: f64(45.0)
@(private = "file")
INTERPOLATE_TO_HEURISTIC_END_LNG :: f64(85.0)
@(private = "file")
INTERPOLATE_TO_HEURISTIC_EXPONENT :: f64(0.25)
@(private = "file")
INTERPOLATE_TO_HEURISTIC_START_HORIZON :: f64(0.95)
@(private = "file")
INTERPOLATE_TO_HEURISTIC_END_HORIZON :: f64(0.999)
@(private = "file")
SLOWING_RADIUS_START :: f64(0.9)
@(private = "file")
SLOWING_RADIUS_STOP :: f64(0.5)
@(private = "file")
SLOWING_RADIUS_SLOW_FACTOR :: f64(0.25)
// How a zoom out around a point eases into a zoom around the center, so the
// planet shrinks in place rather than turning the anchor's way. In the
// planet's radius over the viewport's shorter side: the anchor holds fully
// while the planet is wider than two and a half viewports, and gives way
// entirely once it all but fits, a tenth wider than the viewport.
@(private = "file")
ZOOM_OUT_ANCHOR_RADIUS_START :: f64(1.25)
@(private = "file")
ZOOM_OUT_ANCHOR_RADIUS_STOP :: f64(0.55)
// The same by the arc between the center and the anchored location, in
// degrees, which holding the anchor turns the center a share of. A view
// whose anchor can be this far round the planet shows its limb: towards it
// the anchor gives way, while across a city or a region, pitched or not, the
// arc stays small and the anchor holds.
@(private = "file")
ZOOM_OUT_ANCHOR_ARC_START_DEGREES :: f64(35.0)
@(private = "file")
ZOOM_OUT_ANCHOR_ARC_STOP_DEGREES :: f64(65.0)
// How many times the view the area past the Mercator range has grown to when
// the center is back on its edge.
@(private = "file")
POLE_AREA_FADE_SCALE :: f64(4.0)

@(private = "file")
remap_saturate :: proc(value, old_min, old_max, new_min, new_max: f64) -> f64 {
	t := support.clamp_nan((value - old_min) / (old_max - old_min), 0.0, 1.0)
	return new_min + (new_max - new_min) * t
}

// Where a bearing or pitch change stops pivoting around its anchor on the
// globe and starts pivoting around the view's center, by how far the
// anchor's location slides across the planet, in planet radii, for each
// radian the camera turns about the center: the chord from the center to the
// location over the cosine of the angle the ray through the anchor meets the
// surface at. Holding the location moves the center by about as much, which
// grows without bound as the ray nears the limb. Across a city the chord is
// tiny however slanted the ground, and the anchor holds.
@(private = "file")
PIVOT_SLIDE_ANCHORED :: f64(0.5)
@(private = "file")
PIVOT_SLIDE_CENTERED :: f64(1.5)
// The same, by how far the anchor's location is from the center: the sine of
// the arc between them, as a fraction of the cosine of the anchor's latitude.
// Holding a location with the bearing fixed has no center once that fraction
// reaches 1, and its two solutions meet and swap as it nears 1.
@(private = "file")
PIVOT_POLE_ANCHORED :: f64(0.40)
@(private = "file")
PIVOT_POLE_CENTERED :: f64(0.75)

// The planet's radius, `GLOBE_RADIUS` in the shaders: the meters an
// elevation is measured against.
VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS :: f64(6_371_008.8)

// The globe's radius in logical pixels at an apparent zoom.
@(private, require_results)
vertical_perspective_projection_globe_radius_at :: proc(apparent_zoom: Apparent_Zoom) -> f64 {
	return world_size(zoom_scale(f64(apparent_zoom))) / (2.0 * PI)
}

// The cosine of the center latitude the globe radius is divided by.
// Mercator ends at the edge of its range, so past it the globe keeps its
// size there.
@(private, require_results)
vertical_perspective_projection_planet_scale :: proc(center_latitude: f64) -> f64 {
	return math.cos(mln_style.deg2rad(support.min_num(abs(center_latitude), mln_style.LATITUDE_MAX)))
}

// The unit-sphere position of a point in tile units.
@(require_results)
vertical_perspective_projection_tile_coordinates_to_sphere :: proc(
	tile_point: ^[2]f64,
	tile_id: Unwrapped_Tile_ID,
) -> [3]f64 {
	angles := vertical_perspective_projection_tile_coordinates_to_angles(tile_point, tile_id)
	sin_x, cos_x, sin_y, cos_y := angles[0], angles[1], angles[2], angles[3]
	return {sin_x * cos_y, sin_y, cos_x * cos_y}
}

// The sine and cosine of the longitude, then of the latitude, of a point
// in tile units. The longitude is 0 at the antimeridian, where Web
// Mercator's X is 0, so the prime meridian is +Z.
@(private = "file")
vertical_perspective_projection_tile_coordinates_to_angles :: proc(
	tile_point: ^[2]f64,
	tile_id: Unwrapped_Tile_ID,
) -> [4]f64 {
	scale := 1.0 / f64(u64(1) << tile_id.canonical.z)
	tile := [2]f64{f64(tile_id.canonical.x), f64(tile_id.canonical.y)}
	mercator := tile_point^ / f64(mln_style.EXTENT) * scale + tile * scale
	spherical_x := mercator.x * PI * 2.0 + PI
	// sin/cos of the latitude from the Mercator Y through the tangent
	// half-angle identities, as the shaders do.
	t := math.exp(PI - (mercator.y * PI * 2.0))
	t2 := t * t
	sin_x, cos_x := support.sin_cos(spherical_x)
	return {sin_x, cos_x, (t2 - 1.0) / (t2 + 1.0), (2.0 * t) / (t2 + 1.0)}
}

// The center's distance from the planet's center, in radii: the camera
// looks at the center raised by its altitude along its vertical, as the
// globe raises any height.
@(private = "file")
vertical_perspective_projection_center_radius :: proc(view: ^View) -> f64 {
	return 1.0 + view_center_altitude(view) / VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS
}

// The distance from the camera to the near plane of the globe's
// matrix, in pixels: half a pixel, or the terrain's (`view_near_z`)
// while terrain draws.
@(private)
vertical_perspective_projection_near_z :: proc(view: ^View) -> f64 {
	return view_near_z(view) if view_terrain_min_elevation(view) != nil else 0.5
}

// The view-projection matrix that takes unit-sphere positions to clip
// space. It draws the center, at its altitude, at the view's focal
// point, from its near plane (`vertical_perspective_projection_near_z`).
@(private, require_results)
vertical_perspective_projection_globe_view_projection_matrix :: proc(view: ^View, radius: f64) -> matrix[4, 4]f64 {
	size := view_size(view)
	camera_to_center_distance := view_camera_to_center_distance(view)
	center := view_center(view, .Unwrapped)
	near := vertical_perspective_projection_near_z(view)
	center_radius := vertical_perspective_projection_center_radius(view)

	projection := glam.opengl_perspective(
		view_perspective_fov(view),
		f64(size.width) / f64(size.height),
		near,
		camera_to_center_distance + radius * (center_radius + 1.0),
	)
	// Move the vanishing point to the focal point.
	offset := view_center_offset(view)
	projection[0, 2] = -offset.x * 2.0 / f64(size.width)
	projection[1, 2] = offset.y * 2.0 / f64(size.height)

	if view_north_orientation(view) != .Upwards {
		glam.d_mat4_mul_assign(&projection, glam.d_mat4_from_rotation_z(-view_north_orientation_angle(view)))
	}

	// Multiplied from left to right: another grouping rounds differently.
	latitude := mln_style.deg2rad(center.lat)
	longitude := mln_style.deg2rad(center.lon)
	glam.d_mat4_mul_assign(&projection, glam.d_mat4_from_translation({0.0, 0.0, -camera_to_center_distance}))
	glam.d_mat4_mul_assign(&projection, glam.d_mat4_from_rotation_z(view_roll(view)))
	glam.d_mat4_mul_assign(&projection, glam.d_mat4_from_rotation_x(-view_pitch(view)))
	glam.d_mat4_mul_assign(&projection, glam.d_mat4_from_rotation_z(view_bearing_rad(view)))
	glam.d_mat4_mul_assign(&projection, glam.d_mat4_from_translation({0.0, 0.0, -radius * center_radius}))
	glam.d_mat4_mul_assign(&projection, glam.d_mat4_from_rotation_x(latitude))
	glam.d_mat4_mul_assign(&projection, glam.d_mat4_from_rotation_y(-longitude))
	glam.d_mat4_mul_assign(&projection, glam.d_mat4_from_scale({radius, radius, radius}))
	return projection
}

// The plane (as ax + by + cz + d) that separates the part of the
// sea-level sphere the camera sees from the back of the globe.
@(private, require_results)
vertical_perspective_projection_clipping_plane :: proc(view: ^View, radius: f64) -> [4]f64 {
	sin_pitch, cos_pitch := support.sin_cos(view_pitch(view))
	distance_camera_to_b := view_camera_to_center_distance(view) / radius
	distance_camera_to_a := sin_pitch * distance_camera_to_b
	distance_a_to_c := cos_pitch * distance_camera_to_b + vertical_perspective_projection_center_radius(view)
	distance_camera_to_c := math.sqrt(distance_camera_to_a * distance_camera_to_a + distance_a_to_c * distance_a_to_c)
	tangent_plane_distance_to_c := 1.0 / distance_camera_to_c

	plane := [3]f64{0.0, -distance_camera_to_a / distance_camera_to_c, distance_a_to_c / distance_camera_to_c}

	center := view_center(view, .Unwrapped)
	plane = rotate_z(plane, -view_bearing_rad(view))
	plane = rotate_x(plane, -mln_style.deg2rad(center.lat))
	plane = rotate_y(plane, mln_style.deg2rad(center.lon))

	return extend(plane, -tangent_plane_distance_to_c) / linalg.length(plane)
}

// Camera position in unit-sphere space, back from the center at its
// altitude.
@(private, require_results)
vertical_perspective_projection_camera_position :: proc(view: ^View, radius: f64) -> [3]f64 {
	center := view_center(view, .Unwrapped)
	position := [3]f64{0.0, 0.0, view_camera_to_center_distance(view) / radius}
	position = rotate_z(position, -view_roll(view))
	position = rotate_x(position, view_pitch(view))
	position = rotate_z(position, -view_bearing_rad(view))
	position += [3]f64{0, 0, 1} * vertical_perspective_projection_center_radius(view)
	position = rotate_x(position, -mln_style.deg2rad(center.lat))
	return rotate_y(position, mln_style.deg2rad(center.lon))
}

@(private, require_results)
vertical_perspective_projection_surface_vector :: proc(lat_lng: ^mln_style.Lat_Lng) -> [3]f64 {
	lng := mln_style.deg2rad(lat_lng^.lon)
	lat := mln_style.deg2rad(lat_lng^.lat)
	sin_lat, len_ := support.sin_cos(lat)
	sin_lng, cos_lng := support.sin_cos(lng)
	return {sin_lng * len_, sin_lat, cos_lng * len_}
}

// The location of a unit-sphere point, or none for a point that isn't
// a number, as a degenerate camera's can be.
@(private)
vertical_perspective_projection_surface_vector_to_lat_lng :: proc(
	surface: [3]f64,
) -> (
	location: mln_style.Lat_Lng,
	ok: bool,
) {
	latitude := mln_style.rad2deg(support.asin(support.clamp_nan(surface.y, -1.0, 1.0)))
	length_xz := linalg.length(surface.xz)
	if length_xz <= POLE_AXIS_DISTANCE {
		return location_with_mode(latitude, 0.0, .Unwrapped)
	}
	acos_z := support.acos(support.clamp_nan(surface.z / length_xz, -1.0, 1.0))
	longitude := mln_style.rad2deg(acos_z if surface.x > 0.0 else -acos_z)
	return location_with_mode(latitude, longitude, .Wrapped)
}

// The Web Mercator point at zoom 0 under the unit-sphere point `point`,
// in the world copy nearest the view's center, and its height in meters
// above the sea-level sphere; `ok` is false for a point that isn't a number.
// Over the polar caps, past the latitudes that Web Mercator's square
// holds, y is past 0 or 1, and at the poles infinite or far past.
@(private)
vertical_perspective_projection_sphere_point_to_world :: proc(
	view: ^View,
	point: [3]f64,
) -> (
	world: [3]f64,
	ok: bool,
) {
	length := linalg.length(point)
	lat_lng := vertical_perspective_projection_surface_vector_to_lat_lng(point / length) or_return
	location := view_lat_lng_near_center(view, &lat_lng)
	offset := mln_style.world_mapping_project_from_center(view_world(view), &location, 1.0 / mln_style.TILE_SIZE_D)
	height := (length - 1.0) * VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS
	return {0.5 + offset.x, 0.5 + offset.y, height}, true
}

// The direction from the planet's center, as a unit-sphere point, of
// where the ray through a screen pixel (y down, as `Transform_State` takes
// it) meets the sphere `height` meters above sea level; pixels off that
// sphere snap to the nearest point on its horizon. It solves on the unit
// sphere with the camera scaled by 1 / (1 + height / R), which at
// height 0 is the sea-level sphere's math to the bit.
@(private)
vertical_perspective_projection_screen_coordinate_to_surface :: proc(
	view: ^View,
	point: ^Screen_Coordinate,
	height: f64,
) -> [3]f64 {
	origin := camera_over_sphere(view, height)
	inverse := view_inverse_globe_view_projection_matrix(view)
	direction := ray_direction_from_pixel(view, point, &inverse)

	if t, hit := ray_sphere_intersection(origin, direction); hit {
		return glam.d_vec3_normalize(origin + direction * t)
	}

	// The ray misses the sphere: take the nearest point on the horizon,
	// the circle where the clipping plane cuts it.
	plane: [4]f64
	if height == 0.0 {
		plane = view_globe_clipping_plane(view)
	} else {
		distance := linalg.length(origin)
		plane = extend(origin / distance, -1.0 / distance)
	}
	normal := plane.xyz
	distance_to_intersection := -point_plane_signed_distance(plane, origin) / linalg.dot(direction, normal)

	plane_intersection: [3]f64
	if distance_to_intersection > 0.0 {
		plane_intersection = origin + direction * distance_to_intersection
	} else {
		MAX_RAY_LENGTH :: f64(2.0)
		distant_point := origin + direction * MAX_RAY_LENGTH
		plane_intersection = distant_point - normal * point_plane_signed_distance(plane, distant_point)
	}

	horizon_center := normal * -plane.w
	horizon_radius := math.sqrt(support.max_num(0.0, 1.0 - plane.w * plane.w))
	relative := plane_intersection - horizon_center
	return horizon_center + relative * (horizon_radius / linalg.length(relative))
}

// Whether a screen pixel (y down) looks at the sphere `height` meters
// above sea level rather than past it, from a camera outside it.
@(private, require_results)
vertical_perspective_projection_screen_coordinate_hits_globe :: proc(
	view: ^View,
	point: ^Screen_Coordinate,
	height: f64,
) -> bool {
	inverse := view_inverse_globe_view_projection_matrix(view)
	direction := ray_direction_from_pixel(view, point, &inverse)
	_, hits := ray_sphere_intersection(camera_over_sphere(view, height), direction)
	return hits
}

// The point (y down) a bearing or pitch change that keeps `anchor`'s
// location in place, on the sphere `height` meters above sea level,
// pivots around instead, or none to pivot around the view's center.
//
// Where the planet faces the camera and the anchor's location is close
// to the center for its latitude, that is the anchor itself. Toward the
// limb, or as the anchor's location nears where no center can hold it
// with the bearing fixed
// (`vertical_perspective_projection_center_for_location_at_point`), the
// point slides smoothly to the view's focal point, which it reaches
// before holding the location would make the center swing from step to
// step; an anchor off the planet gives none. Off the globe it is the
// anchor.
@(private, require_results)
vertical_perspective_projection_conditioned_pivot_anchor :: proc(
	view: ^View,
	anchor: ^Screen_Coordinate,
	height: f64,
	changes_pitch: bool,
) -> (
	anchor_: Screen_Coordinate,
	ok: bool,
) {
	if !view_is_globe(view) || mln_style.size_is_empty(view_size(view)) {
		return anchor^, true
	}
	origin := camera_over_sphere(view, height)
	inverse := view_inverse_globe_view_projection_matrix(view)
	ray := ray_direction_from_pixel(view, anchor, &inverse)
	t := ray_sphere_intersection(origin, ray) or_return
	surface := glam.d_vec3_normalize(origin + ray * t)
	center_lat_lng := view_center(view, .Unwrapped)
	center := vertical_perspective_projection_surface_vector(&center_lat_lng)
	focal_point := view_focal_point(view)

	cos_incidence := support.max_num(linalg.dot(-ray, surface), 1e-9)
	slide := linalg.length(surface - center) / cos_incidence
	rim_weight := smoothstep(PIVOT_SLIDE_CENTERED, PIVOT_SLIDE_ANCHORED, slide)

	arc_cos := support.clamp_nan(linalg.dot(surface, center), -1.0, 1.0)

	arc_sin := math.sqrt(support.max_num(1.0 - arc_cos * arc_cos, 0.0))
	latitude_cos := linalg.length(surface.xz)
	pole_weight := f64(0.0)
	if !(latitude_cos <= 1e-4) {
		pole_weight = smoothstep(PIVOT_POLE_CENTERED, PIVOT_POLE_ANCHORED, arc_sin / latitude_cos)
	}

	// At high zoom and high tilt, the planet-radius `slide` stays tiny even
	// thousands of ground pixels from center. Apply the same viewport-
	// relative ground reach / pitch sensitivity limits used on flat maps.
	radius_px := view_globe_radius(view)
	ground_px := support.acos(arc_cos) * radius_px
	norm_reach := ground_px / anchor_reach_unit(view)
	px_weight := smoothstep(PIVOT_BEARING_CENTERED_REACH, PIVOT_BEARING_EXACT_REACH, norm_reach)
	if changes_pitch {
		px_weight = support.min_num(
			px_weight,
			smoothstep(PIVOT_PITCH_CENTERED_SENSITIVITY, PIVOT_PITCH_EXACT_SENSITIVITY, norm_reach / cos_incidence),
		)
	}

	weight := rim_weight * pole_weight * px_weight
	if weight <= 0.0 {
		return {}, false
	}
	if weight >= 1.0 {
		return anchor^, true
	}
	return focal_point + (anchor^ - focal_point) * weight, true
}

// The location under a screen pixel (y down) on the sphere `height`
// meters above sea level
// (`vertical_perspective_projection_screen_coordinate_to_surface`),
// unwrapped in the copy of the world nearest the view's center.
@(private)
vertical_perspective_projection_screen_coordinate_to_lat_lng :: proc(
	view: ^View,
	point: ^Screen_Coordinate,
	height: f64,
	wrap_mode: mln_style.Wrap_Mode,
) -> (
	location: mln_style.Lat_Lng,
	ok: bool,
) {
	surface := vertical_perspective_projection_screen_coordinate_to_surface(view, point, height)
	lat_lng := vertical_perspective_projection_surface_vector_to_lat_lng(surface) or_return
	if wrap_mode == .Wrapped {
		return mln_style.lat_lng_wrapped(lat_lng), true
	}
	return view_lat_lng_near_center(view, &lat_lng), true
}

// The screen point (y down) of a location `height` meters above sea level
// on the globe, raised along its vertical, and its clip-space position.
@(private, require_results)
vertical_perspective_projection_lat_lng_to_screen_coordinate :: proc(
	view: ^View,
	lat_lng: ^mln_style.Lat_Lng,
	height: f64,
) -> (
	point: Screen_Coordinate,
	clip: [4]f64,
) {
	sphere :=
		vertical_perspective_projection_surface_vector(lat_lng) *
		(1.0 + height / VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS)
	clip = glam.d_mat4_mul_vec4(view_globe_view_projection_matrix(view), extend(sphere, 1.0))
	size := view_size(view)
	point = {(clip.x / clip.w * 0.5 + 0.5) * f64(size.width), (0.5 - clip.y / clip.w * 0.5) * f64(size.height)}
	return point, clip
}

// Whether the planet hides `lat_lng`, `height` meters above sea level,
// from the camera.
@(private)
vertical_perspective_projection_hides :: proc(view: ^View, lat_lng: ^mln_style.Lat_Lng, height: f64) -> bool {
	return planet_hides(
		view_globe_clipping_plane(view),
		view_globe_camera_position(view),
		vertical_perspective_projection_surface_vector(lat_lng),
		1.0 + height / VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS,
	)
}

// The center that puts `lat_lng`, on the sphere `height` meters above
// sea level, under `anchor` with the bearing unchanged, if one exists.
@(private)
vertical_perspective_projection_center_for_location_at_point :: proc(
	view: ^View,
	lat_lng: ^mln_style.Lat_Lng,
	anchor: ^Screen_Coordinate,
	height: f64,
) -> (
	center: mln_style.Lat_Lng,
	ok: bool,
) {
	// Solve the rotation that carries the surface point under the pixel
	// onto the target. Turning the planet carries every sphere about its
	// center with it, so the solve takes the direction of the point under
	// the pixel on the sphere at `height`.
	LIMIT :: PI * 0.5
	center = view_center(view, .Unwrapped)
	center_latitude := mln_style.deg2rad(center.lat)
	center_longitude := mln_style.deg2rad(center.lon)
	vec_to_pixel_current := vertical_perspective_projection_screen_coordinate_to_surface(view, anchor, height)
	vec_to_target := surface_vector_taken_apart(lat_lng)

	rotated_pixel_vector := rotate_x(rotate_y(vec_to_pixel_current, -center_longitude), center_latitude)

	vec_to_target_xz_length_squared := linalg.length2(vec_to_target.xz)
	target_x_squared := rotated_pixel_vector.x * rotated_pixel_vector.x
	if vec_to_target_xz_length_squared < target_x_squared {
		return {}, false
	}

	intersection_a := math.sqrt(vec_to_target_xz_length_squared - target_x_squared)
	intersection_b := -intersection_a

	solve :: proc(target, pixel: [3]f64, intersection: f64) -> (lng, lat: f64) {
		lng = angle_to_rotate_between_vectors_2d(target.xz, {pixel.x, intersection})
		target_lng := rotate_y(target, -lng)
		lat = angle_to_rotate_between_vectors_2d(target_lng.yz, pixel.yz)
		return lng, lat
	}
	lng_a, lat_a := solve(vec_to_target, rotated_pixel_vector, intersection_a)
	lng_b, lat_b := solve(vec_to_target, rotated_pixel_vector, intersection_b)

	valid_a := -LIMIT <= lat_a && lat_a <= LIMIT
	valid_b := -LIMIT <= lat_b && lat_b <= LIMIT

	lng, lat: f64
	if valid_a && valid_b {
		distance_a :=
			distance_of_angles_radians(lng_a, center_longitude) + distance_of_angles_radians(lat_a, center_latitude)
		distance_b :=
			distance_of_angles_radians(lng_b, center_longitude) + distance_of_angles_radians(lat_b, center_latitude)
		if distance_a < distance_b {
			lng, lat = lng_a, lat_a
		} else {
			lng, lat = lng_b, lat_b
		}
	} else if valid_a {
		lng, lat = lng_a, lat_a
	} else if valid_b {
		lng, lat = lng_b, lat_b
	} else {
		return {}, false
	}
	location := mln_style.lat_lng_saturating(
		support.clamp_nan(mln_style.rad2deg(lat), -90.0, 90.0),
		mln_style.rad2deg(lng),
		.Unwrapped,
	)
	return view_lat_lng_near_center(view, &location), true
}

// After the zoom changed by `zoom_delta`, move the center so that
// `zoom_location` stays under `anchor`, exactly where that is well posed
// and by a damped heuristic near the horizon, where a pixel is worth
// degrees of arc and the exact solution jumps or does not exist. With
// `free_bearing` the planet turns as one body instead and the bearing
// follows it, so near a pole, where the longitude of the center swings,
// the view does not spin: the exact part is the rotation that brings
// `zoom_location` back under `anchor`, the heuristic part moves the center
// along the great circle towards it. `zoom_location` stands on the sphere
// `height` meters above sea level, which the exact part solves on.
//
// A zoom out holds the anchor less as the whole planet comes into view
// or as the anchor lies far round the planet from the center, towards
// the limb, down to a zoom around the center, so the planet shrinks in
// place instead of the center running towards a pole. A zoom in always
// holds it.
//
// `bearing`, in radians, is nil when the bearing stays. `ok` is false when
// the zoom leaves the center where it is.
@(private)
vertical_perspective_projection_zoom_around_point :: proc(
	view: ^View,
	anchor: ^Screen_Coordinate,
	zoom_location: ^mln_style.Lat_Lng,
	height: f64,
	zoom_delta: f64,
	free_bearing: bool,
) -> (
	center: mln_style.Lat_Lng,
	bearing: Maybe(f64),
	ok: bool,
) {
	if zoom_delta == 0.0 {
		return {}, nil, false
	}
	view_center_ := view_center(view, .Unwrapped)
	center_latitude := view_center_.lat
	center_longitude := view_center_.lon
	// A location on a pole has no longitude of its own, so the zoom keeps
	// the center's meridian rather than turning the planet about the pole
	// towards the longitude the location was given.
	on_pole := math.cos(mln_style.deg2rad(zoom_location^.lat)) <= POLE_AXIS_DISTANCE
	d_lng_raw := f64(0.0)
	if !on_pole {
		d_lng_raw = vertical_perspective_projection_difference_of_angles_degrees(center_longitude, zoom_location^.lon)
	}
	d_lng := d_lng_raw / (abs(d_lng_raw / 180.0) + 1.0)
	d_lat := vertical_perspective_projection_difference_of_angles_degrees(center_latitude, zoom_location^.lat)

	// Slow the movement down when the anchor's ray passes far from the
	// planet.
	ray_origin := camera_over_sphere(view, height)
	inverse := view_inverse_globe_view_projection_matrix(view)
	ray_direction := ray_direction_from_pixel(view, anchor, &inverse)
	closest_point := ray_origin - ray_direction * linalg.dot(ray_origin, ray_direction)
	ray_distance_from_globe_center := linalg.length(closest_point)
	distance_factor := math.exp(
		-support.max_num(ray_distance_from_globe_center - 1.0 - RAY_SURFACE_DISTANCE_FOR_SLOWING_START, 0.0) *
		SLOWING_MULTIPLIER,
	)
	interpolation_factor_horizon := remap_saturate(
		ray_distance_from_globe_center,
		INTERPOLATE_TO_HEURISTIC_START_HORIZON,
		INTERPOLATE_TO_HEURISTIC_END_HORIZON,
		0.0,
		1.0,
	)

	// And when the globe is small on the viewport, where that is a
	// stand-in for the anchor being near the horizon.
	size := view_size(view)
	radius := view_globe_radius(view) / f64(min(size.width, size.height))
	// The arc between the center and the zoom location, in radians, as
	// `vertical_perspective_projection_surface_distance_pixels` measures it.
	arc := arc_between(
		vertical_perspective_projection_surface_vector(&view_center_),
		surface_vector_taken_apart(zoom_location),
	)
	anchor_weight := f64(1.0)
	if zoom_delta < 0.0 {
		anchor_weight =
			smoothstep(ZOOM_OUT_ANCHOR_RADIUS_STOP, ZOOM_OUT_ANCHOR_RADIUS_START, radius) *
			smoothstep(ZOOM_OUT_ANCHOR_ARC_STOP_DEGREES, ZOOM_OUT_ANCHOR_ARC_START_DEGREES, mln_style.rad2deg(arc))
	}
	// Bound ground-pixel reach and sky fade at high zoom and tilt using the
	// same viewport-relative limits as flat maps, where planet-radius and
	// degree thresholds are orders of magnitude too wide.
	unit := anchor_reach_unit(view)
	r_exact := ZOOM_ANCHOR_EXACT_REACH * unit
	r_max := ZOOM_ANCHOR_MAX_REACH * unit
	radius_before := vertical_perspective_projection_globe_radius_at(
		view_apparent_zoom(view) - Apparent_Zoom(zoom_delta),
	)
	ground_px_before := arc * radius_before
	if ground_px_before > r_exact {
		anchor_weight *= saturate_reach(ground_px_before, r_exact, r_max) / ground_px_before
	}
	if _, hits := ray_sphere_intersection(ray_origin, ray_direction); !hits {
		d_origin := linalg.length(ray_origin)
		if d_origin > 1.0 {
			limb_angle := support.asin(1.0 / d_origin)
			ray_cos := linalg.dot(-ray_direction, ray_origin / d_origin)
			ray_angle := support.acos(support.clamp_nan(ray_cos, -1.0, 1.0))
			sky_px := support.max_num(ray_angle - limb_angle, 0.0) * view_camera_to_center_distance(view)
			anchor_weight *= smoothstep(ZOOM_SKY_FADE_HEIGHT * f64(size.height), 0.0, sky_px)
		}
	}
	if anchor_weight <= 0.0 {
		return {}, nil, false
	}
	radius_factor := remap_saturate(radius, SLOWING_RADIUS_START, SLOWING_RADIUS_STOP, 1.0, SLOWING_RADIUS_SLOW_FACTOR)
	slowing_factor := support.min_num(distance_factor, 1.0 + (radius_factor - 1.0) * interpolation_factor_horizon)

	factor := (1.0 - support.exp2(-zoom_delta)) * slowing_factor
	if free_bearing {
		camera := zoom_turning_the_planet(
			view,
			anchor,
			zoom_location,
			height,
			factor,
			interpolation_factor_horizon,
			anchor_weight,
		)
		return camera.center, mln_style.deg2rad(camera.bearing), true
	}
	heuristic_center := mln_style.lat_lng_saturating(
		support.clamp_nan(center_latitude + d_lat * factor, -90.0, 90.0),
		center_longitude + d_lng * factor,
		.Unwrapped,
	)

	exact_center :=
		vertical_perspective_projection_center_for_location_at_point(
			view,
			zoom_location,
			anchor,
			height,
		) or_else view_center_
	if on_pole {
		exact_center = mln_style.lat_lng_saturating(exact_center.lat, center_longitude, .Unwrapped)
	}

	interpolation_factor_longitude := remap_saturate(
		abs(d_lng_raw),
		INTERPOLATE_TO_HEURISTIC_START_LNG,
		INTERPOLATE_TO_HEURISTIC_END_LNG,
		0.0,
		1.0,
	)
	heuristic_factor := math.pow(
		support.max_num(interpolation_factor_longitude, interpolation_factor_horizon),
		INTERPOLATE_TO_HEURISTIC_EXPONENT,
	)
	anchored := vertical_perspective_projection_blend_lat_lng(&exact_center, &heuristic_center, heuristic_factor)
	if anchor_weight < 1.0 {
		return vertical_perspective_projection_blend_lat_lng(&view_center_, &anchored, anchor_weight), nil, true
	}
	return anchored, nil, true
}

// The location a `t` of the way from `from` to `to` in latitude and in
// longitude, each the short way round. The longitude is unwrapped and
// the latitude clamped to the poles.
@(private = "file")
vertical_perspective_projection_blend_lat_lng :: proc(from, to: ^mln_style.Lat_Lng, t: f64) -> mln_style.Lat_Lng {
	from_lat, from_lng := from^.lat, from^.lon
	to_lat, to_lng := to^.lat, to^.lon
	return mln_style.lat_lng_saturating(
		support.clamp_nan(
			from_lat + vertical_perspective_projection_difference_of_angles_degrees(from_lat, to_lat) * t,
			-90.0,
			90.0,
		),
		from_lng + vertical_perspective_projection_difference_of_angles_degrees(from_lng, to_lng) * t,
		.Unwrapped,
	)
}

// How close to a pole the center can be at this apparent zoom. Past
// the Mercator range there are no tiles, so the center reaches the pole
// only while that area fits in the view, and eases back to the edge of
// the range as the area outgrows the view.
@(private)
vertical_perspective_projection_max_latitude :: proc(size: mln_style.Size, apparent_zoom: Apparent_Zoom) -> f64 {
	area_radians := mln_style.deg2rad(90.0 - mln_style.LATITUDE_MAX)
	area_pixels := vertical_perspective_projection_globe_radius_at(apparent_zoom) * area_radians
	reach_pixels := f64(min(size.width, size.height)) / 2.0
	center_pixels :=
		support.min_num(area_pixels, reach_pixels) *
		remap_saturate(area_pixels, reach_pixels, reach_pixels * POLE_AREA_FADE_SCALE, 1.0, 0.0)
	return mln_style.LATITUDE_MAX + mln_style.rad2deg(area_radians * center_pixels / area_pixels)
}

// The center after a pan of `offset` pixels, turning the planet by degrees
// per pixel at the center's latitude. The longitude is unwrapped and the
// latitude clamped to the poles.
@(private, require_results)
vertical_perspective_projection_pan_center :: proc(view: ^View, offset: ^Screen_Coordinate) -> mln_style.Lat_Lng {
	sin_bearing, cos_bearing := support.sin_cos(view_bearing_rad(view))
	x := offset.x * cos_bearing - offset.y * sin_bearing
	y := offset.x * sin_bearing + offset.y * cos_bearing

	center := view_center(view, .Unwrapped)
	latitude := center.lat
	inverse_scale :: proc(lat: f64) -> f64 {
		return 1.0 / vertical_perspective_projection_planet_scale(lat)
	}
	// Longitude speeds up towards the poles, where the planet is
	// narrower, but as the globe zooms out from 7 to 3 the latitude it
	// speeds up for is capped at 60°, so that a pan far out stays
	// steady near the poles.
	zoomed_out := support.clamp_nan(f64(Apparent_Zoom(7.0) - view_apparent_zoom(view)) / 4.0, 0.0, 1.0)
	longitude_speed := mln_style.interpolate(
		inverse_scale(latitude),
		inverse_scale(support.min_num(abs(latitude), 60.0)),
		zoomed_out,
	)
	degrees_per_pixel := 360.0 / (2.0 * PI * view_globe_radius(view))
	return mln_style.lat_lng_saturating(
		support.clamp_nan(latitude + y * degrees_per_pixel, -90.0, 90.0),
		center.lon - x * degrees_per_pixel * longitude_speed,
		.Unwrapped,
	)
}

// The whole rotation that brings the location under `point - pan_delta`
// under `point` (both y down), so the grabbed location tracks the cursor
// exactly and the bearing turns with the planet, over the poles too. The
// location is on the sphere `height` meters above sea level. The longitude
// stays unwrapped around the current center, the latitude is not yet
// constrained.
@(private, require_results)
vertical_perspective_projection_drag_camera :: proc(
	view: ^View,
	point: ^Screen_Coordinate,
	pan_delta: ^Screen_Coordinate,
	height: f64,
) -> Center_And_Bearing {
	from := point^ - pan_delta^
	center := view_center(view, .Unwrapped)
	return center_and_bearing(
		turned(
			camera_orientation(view),
			pan_surface_vector(view, &from, height),
			pan_surface_vector(view, point, height),
		),
		&center,
	)
}

// Grabs the planet under `point` (y down), on the sphere `height` meters
// above sea level, for `vertical_perspective_projection_trackball_drag`.
// The hold keeps a handle of its own to `view`; free it with
// `trackball_hold_destroy`.
@(private, require_results)
vertical_perspective_projection_trackball_grab :: proc(
	view: ^View,
	point: ^Screen_Coordinate,
	height: f64,
) -> Trackball_Hold {
	return {start = view_clone(view), grabbed = pan_surface_vector(view, point, height)}
}

// The camera that brings the point `hold` grabbed under `point` (y down), on
// the sphere `height` meters above sea level, in one turn from the view the
// drag started with, the bearing carried along. The camera depends only on
// where the cursor is, not on the path it took there, so that a drag that
// returns to where it started returns the camera too, which steps of
// `vertical_perspective_projection_drag_camera` don't: each turns the view a
// little about its own axis. `ok` is false where the hold ends and the drag
// goes on step by step: with `point` off the planet, or so far round from the
// grabbed point that the axis of the turn between them is ill-conditioned. The
// longitude stays unwrapped around `near`, the latitude is not yet constrained.
@(private, require_results)
vertical_perspective_projection_trackball_drag :: proc(
	hold: ^Trackball_Hold,
	point: ^Screen_Coordinate,
	height: f64,
	near: ^mln_style.Lat_Lng,
) -> (
	dragged: Center_And_Bearing,
	ok: bool,
) {
	if !vertical_perspective_projection_screen_coordinate_hits_globe(&hold.start, point, height) {
		return {}, false
	}
	to := pan_surface_vector(&hold.start, point, height)
	if linalg.dot(hold.grabbed, to) < TRACKBALL_MIN_COS {
		return {}, false
	}
	return center_and_bearing(turned(camera_orientation(&hold.start), hold.grabbed, to), near), true
}

// The turn a drag with the bearing free makes at `point` (y down, nil for
// none) as it moves in the unit direction `direction` (y down), on the
// sphere `height` meters above sea level, where
// `vertical_perspective_projection_drag_camera` would grab it: at `point`
// while it is on the planet, and at the view's focal point otherwise or
// without one. Near the planet's edge, where
// a pixel turns it several times as far as at the center, the rate is
// capped at `FLING_MAX_GAIN` times the center's. `ok` is false where a drag
// doesn't turn the planet.
@(private, require_results)
vertical_perspective_projection_drag_turn :: proc(
	view: ^View,
	point: ^Screen_Coordinate,
	direction: ^Screen_Coordinate,
	height: f64,
) -> (
	turn: Globe_Turn,
	ok: bool,
) {
	focal_point := view_focal_point(view)
	at_center := turn_at(view, &focal_point, direction, height) or_return
	if point == nil || !vertical_perspective_projection_screen_coordinate_hits_globe(view, point, height) {
		return at_center, true
	}
	at_point := turn_at(view, point, direction, height) or_return
	turn = {
		axis              = at_point.axis,
		radians_per_pixel = support.min_num(at_point.radians_per_pixel, FLING_MAX_GAIN * at_center.radians_per_pixel),
	}
	return turn, true
}

// The camera after `turn` turns the planet by `angle` radians, the
// bearing carried along. The longitude stays unwrapped around the
// current center, the latitude is not yet constrained.
@(private, require_results)
vertical_perspective_projection_turn_camera :: proc(view: ^View, turn: ^Globe_Turn, angle: f64) -> Center_And_Bearing {
	center := view_center(view, .Unwrapped)
	return center_and_bearing(glam.d_quat_mul_quat(camera_orientation(view), rotation(turn.axis, angle)), &center)
}

// Where a fling of `offset` pixels (y down) ends with the bearing free:
// the planet turns about the axis a drag in that direction at `center`
// (y down) turns it about, by a pan's degrees per pixel at the center's
// latitude and short of half a turn, the orientation carried along. Its
// axis is the sea-level sphere's, as its pace is.
@(private, require_results)
vertical_perspective_projection_fling_camera :: proc(
	view: ^View,
	center, offset: ^Screen_Coordinate,
) -> Center_And_Bearing {
	lat_lng := view_center(view, .Unwrapped)
	pixels := support.hypot(offset.x, offset.y)
	if pixels == 0.0 {
		return {center = lat_lng, bearing = mln_style.rad2deg(view_bearing_rad(view))}
	}
	before := center^ - offset^ / pixels
	axis := linalg.cross(pan_surface_vector(view, &before, 0.0), pan_surface_vector(view, center, 0.0))
	degrees_per_pixel := 360.0 / (2.0 * PI * view_globe_radius(view))
	turn := rotation(axis, mln_style.deg2rad(support.min_num(pixels * degrees_per_pixel, 179.5)))
	return center_and_bearing(glam.d_quat_mul_quat(camera_orientation(view), turn), &lat_lng)
}

// The camera `t` of the way from one camera to another, the planet
// turning about one axis.
@(private, require_results)
vertical_perspective_projection_interpolate_camera :: proc(
	from, to: ^Center_And_Bearing,
	t: f64,
) -> Center_And_Bearing {
	return center_and_bearing(
		glam.d_quat_slerp(
			orientation_from_lat_lng_bearing(&from.center, from.bearing),
			orientation_from_lat_lng_bearing(&to.center, to.bearing),
			t,
		),
		&from.center,
	)
}

// With the bearing held, as a drag holds it: the center after the one
// rotation that brings the location under `point - pan_delta` back under
// `point` (both y down), on the sphere `height` meters above sea level.
// Within 12 degrees of the pole's edge the cursor turns a dial around the
// pole, and a swing over a pole stops on it. The longitude stays unwrapped
// around the current center, the latitude is not yet constrained.
@(private, require_results)
vertical_perspective_projection_drag_center :: proc(
	view: ^View,
	point: ^Screen_Coordinate,
	pan_delta: ^Screen_Coordinate,
	height: f64,
) -> mln_style.Lat_Lng {
	center := view_center(view, .Unwrapped)
	center_latitude := center.lat
	center_longitude := center.lon
	bearing := mln_style.rad2deg(view_bearing_rad(view))
	from := point^ - pan_delta^
	swung := orientation_to_lat_lng_bearing(
		turned(
			camera_orientation(view),
			pan_surface_vector(view, &from, height),
			pan_surface_vector(view, point, height),
		),
	)

	// A swing over a pole turns the bearing around; with the bearing held,
	// the center stops on that pole.
	latitude: f64
	if abs(vertical_perspective_projection_difference_of_angles_degrees(bearing, swung.bearing)) <= 90.0 {
		latitude = swung.latitude
	} else if swung.latitude > 0.0 {
		latitude = 90.0
	} else {
		latitude = -90.0
	}

	// The swing's longitude is ill-conditioned near the pole, so within
	// the last 12 degrees before the pole's edge the cursor turns a dial
	// around the pole instead, blended in with a smoothstep and in full
	// from the edge on. The sweep is taken on the screen with y down.
	pole_latitude := f64(90.0) if center_latitude >= 0.0 else f64(-90.0)
	pole_location := mln_style.lat_lng_saturating(pole_latitude, 0.0, .Unwrapped)
	pole, _ := vertical_perspective_projection_lat_lng_to_screen_coordinate(view, &pole_location, height)
	rx := point.x - pole.x
	ry := pole.y - point.y
	ramp := support.clamp_nan(1.0 - (mln_style.LATITUDE_MAX - abs(center_latitude)) / DIAL_RAMP_DEGREES, 0.0, 1.0)
	dial := ramp * ramp * (3.0 - 2.0 * ramp)
	d_lng_swing := mln_style.wrap(swung.longitude - center_longitude + 180.0, 0.0, 360.0) - 180.0
	d_lng_dial := f64(0.0)
	if dial > 0.0 {
		radius_squared := support.max_num(rx * rx + ry * ry, DIAL_MIN_RADIUS_PIXELS * DIAL_MIN_RADIUS_PIXELS)
		d_theta := (rx * pan_delta.y + ry * pan_delta.x) / radius_squared
		d_lng_dial = (f64(1.0) if pole_latitude > 0.0 else f64(-1.0)) * mln_style.rad2deg(d_theta)
	}
	return mln_style.lat_lng_saturating(
		latitude,
		center_longitude + (1.0 - dial) * d_lng_swing + dial * d_lng_dial,
		.Unwrapped,
	)
}

// The center that puts `location`, on the sphere `height` meters above
// sea level, under `point` (y down) with the bearing held, where a drag
// can hold a location exactly. Elsewhere none, and
// `vertical_perspective_projection_drag_center` makes the step:
//
// - `point` is off the planet, or in the band at its edge where the
//   drag eases off;
// - the center is where the cursor turns the dial around a pole;
// - no center puts `location` there, or the one that does turns more
//   than `DRAG_HOLD_MAX_GAIN` times as far as the cursor moves, as for
//   a location near a pole or a quarter turn of longitude from the
//   center.
//
// The planet keeps its size on screen as the center changes latitude.
// The center holds `location` at the adjusted zoom. The longitude stays
// unwrapped around the current center. The latitude is unconstrained.
@(private, require_results)
vertical_perspective_projection_drag_center_holding :: proc(
	view: ^View,
	location: ^mln_style.Lat_Lng,
	point: ^Screen_Coordinate,
	height: f64,
) -> (
	center: mln_style.Lat_Lng,
	ok: bool,
) {
	if abs(view_center(view, .Unwrapped).lat) > mln_style.LATITUDE_MAX - DIAL_RAMP_DEGREES ||
	   !vertical_perspective_projection_screen_coordinate_hits_globe(view, point, height) {
		return {}, false
	}
	if _, eases := pan_falloff(view, point, height); eases {
		return {}, false
	}
	held := vertical_perspective_projection_center_for_location_at_point(view, location, point, height) or_return
	// A pixel of cursor travel turns the center 1 / (cos(latitude) *
	// cos(longitude from the center)) times as far as it does for a
	// location at the center.
	gain := math.cos(mln_style.deg2rad(location^.lat)) * math.cos(mln_style.deg2rad(location^.lon - held.lon))
	if abs(gain) * DRAG_HOLD_MAX_GAIN < 1.0 {
		return {}, false
	}
	return held, true
}

// The shorter signed way around from one angle to the other, in degrees.
@(private, require_results)
vertical_perspective_projection_difference_of_angles_degrees :: proc(from, to: f64) -> f64 {
	a := mln_style.wrap(from, 0.0, 360.0)
	b := mln_style.wrap(to, 0.0, 360.0)
	direct := b - a
	around := direct - 360.0 if b > a else direct + 360.0
	return direct if abs(direct) < abs(around) else around
}

// Distance between two locations along the surface, in pixels at the
// given globe radius.
@(private, require_results)
vertical_perspective_projection_surface_distance_pixels :: proc(radius: f64, a, b: ^mln_style.Lat_Lng) -> f64 {
	radians := arc_between(
		vertical_perspective_projection_surface_vector(a),
		vertical_perspective_projection_surface_vector(b),
	)
	return radians * radius
}

// The location `t` of the way from `start` to `start + delta`, the
// longitude paced at 1 / cos(latitude) so the globe appears to turn at a
// steady rate. The pace grows without bound towards the poles, so past
// the Mercator range it keeps its value at the edge.
@(private, require_results)
vertical_perspective_projection_interpolate_lat_lng :: proc(
	start: ^mln_style.Lat_Lng,
	delta_latitude: f64,
	delta_longitude: f64,
	t: f64,
) -> mln_style.Lat_Lng {
	from_latitude := start^.lat
	from_longitude := start^.lon
	latitude := support.clamp_nan(from_latitude + delta_latitude * t, -90.0, 90.0)
	start_latitude := support.clamp_nan(from_latitude, -mln_style.LATITUDE_MAX, mln_style.LATITUDE_MAX)
	end_latitude := support.clamp_nan(from_latitude + delta_latitude, -mln_style.LATITUDE_MAX, mln_style.LATITUDE_MAX)
	if abs(end_latitude - start_latitude) <= 1.0 {
		return mln_style.lat_lng_saturating(latitude, from_longitude + delta_longitude * t, .Unwrapped)
	}
	on_different_hemispheres := sign(end_latitude) != sign(start_latitude)
	sample_start := mln_style.deg2rad(-abs(start_latitude) if on_different_hemispheres else abs(start_latitude))
	sample_end := mln_style.deg2rad(abs(end_latitude))
	value_start := integrate_secant(sample_start)
	value_end := integrate_secant(sample_end)
	value_t := integrate_secant(sample_start + t * (sample_end - sample_start))
	longitude_t := (value_t - value_start) / (value_end - value_start)
	return mln_style.lat_lng_saturating(latitude, from_longitude + delta_longitude * longitude_t, .Unwrapped)
}

// How a drag eases off past the planet's silhouette and turns into a dial
// around a pole.
@(private = "file")
PAN_FALLOFF_BAND :: f64(0.1)
@(private = "file")
DIAL_MIN_RADIUS_PIXELS :: f64(20.0)
@(private = "file")
DIAL_RAMP_DEGREES :: f64(12.0)
@(private = "file")
PAN_MAX_ANGLE :: PI * f64(0.98)

// The most a held location may turn the center per pixel, relative to a
// location at the center, before the drag stops holding it exactly.
@(private = "file")
DRAG_HOLD_MAX_GAIN :: f64(2.5)

// The cosine of the widest angle, about 154°, between the point a drag
// with the bearing free grabbed and the point under the cursor at which
// the drag still turns the planet from its start. Nearer half a turn, the
// two points are nearly opposite and the axis of the turn between them
// swings with every pixel.
@(private = "file")
TRACKBALL_MIN_COS :: f64(-0.9)

// The most a fling with the bearing free turns the planet per pixel,
// relative to a drag at the view's center. Near the planet's edge a pixel
// turns it ever farther, and a flick there would send it spinning.
@(private = "file")
FLING_MAX_GAIN :: f64(2.5)

// The turn of a drag at `point` (y down) that moves in the unit direction
// `direction` (y down), on the sphere `height` meters above sea level,
// measured across one pixel centered on `point`.
@(private = "file")
turn_at :: proc(view: ^View, point, direction: ^Screen_Coordinate, height: f64) -> (turn: Globe_Turn, ok: bool) {
	half := direction^ / 2.0
	before := point^ - half
	after := point^ + half
	from := pan_surface_vector(view, &before, height)
	to := pan_surface_vector(view, &after, height)
	axis := linalg.cross(from, to)
	length := linalg.length(axis)
	radians_per_pixel := arc_between(from, to)
	if length > 0.0 && length < math.INF_F64 && radians_per_pixel > 0.0 {
		return {axis = axis / length, radians_per_pixel = radians_per_pixel}, true
	}
	return {}, false
}

// The rotation by `-longitude` about x, then `-latitude` about y, then
// `bearing_degrees` about z.
@(private = "file")
orientation_from_lat_lng_bearing :: proc(center: ^mln_style.Lat_Lng, bearing_degrees: f64) -> quaternion256 {
	return glam.d_quat_from_euler(
		.ZYX,
		mln_style.deg2rad(bearing_degrees),
		mln_style.deg2rad(-center^.lat),
		mln_style.deg2rad(-center^.lon),
	)
}

@(private = "file")
Orientation :: struct {
	latitude:  f64,
	longitude: f64,
	bearing:   f64,
}

// The center and bearing of the rotation
// `orientation_from_lat_lng_bearing` makes.
@(private = "file")
orientation_to_lat_lng_bearing :: proc(q: quaternion256) -> Orientation {
	return {
		latitude = -mln_style.rad2deg(support.asin(support.clamp_nan(2.0 * (q.w * q.y - q.z * q.x), -1.0, 1.0))),
		longitude = -mln_style.rad2deg(
			support.atan2(2.0 * (q.w * q.x + q.y * q.z), 1.0 - 2.0 * (q.x * q.x + q.y * q.y)),
		),
		bearing = mln_style.rad2deg(support.atan2(2.0 * (q.w * q.z + q.x * q.y), 1.0 - 2.0 * (q.y * q.y + q.z * q.z))),
	}
}

// A drag's ray through a point in the falloff band of
// `pan_surface_vector`, or past it.
@(private = "file")
Pan_Falloff :: struct {
	// The direction from the planet's center to the camera.
	toward_camera:  [3]f64,
	// The camera's distance from the planet's center, in radii of the
	// sphere the drag holds.
	distance:       f64,
	// The part of the ray's direction across `toward_camera`, and its
	// length.
	lateral:        [3]f64,
	lateral_length: f64,
	// The ray's angle from the line to the planet's center, and the angle
	// the band starts at.
	angle:          f64,
	handover_angle: f64,
}

// The falloff a drag towards `point` on the sphere `height` meters above sea
// level is in, if any: none while the ray is well inside that sphere's
// silhouette, where the drag aims at the point under `point`.
@(private = "file")
pan_falloff :: proc(view: ^View, point: ^Screen_Coordinate, height: f64) -> (falloff: Pan_Falloff, ok: bool) {
	origin := camera_over_sphere(view, height)
	distance := linalg.length(origin)
	if distance <= 1.0 {
		return {}, false
	}
	toward_camera := origin / distance
	inverse := view_inverse_globe_view_projection_matrix(view)
	direction := ray_direction_from_pixel(view, point, &inverse)
	c := -linalg.dot(direction, toward_camera)
	lateral := direction + toward_camera * c
	lateral_length := linalg.length(lateral)
	if lateral_length < 1e-9 {
		return {}, false
	}
	angle := support.atan2(lateral_length, c)
	handover_angle := support.asin(1.0 / distance) * (1.0 - PAN_FALLOFF_BAND)
	if !(angle >= handover_angle) {
		return {}, false
	}
	falloff = {
		toward_camera  = toward_camera,
		distance       = distance,
		lateral        = lateral,
		lateral_length = lateral_length,
		angle          = angle,
		handover_angle = handover_angle,
	}
	return falloff, true
}

// The direction of the point on the sphere `height` meters above sea level that
// a drag towards `point` aims at. Exact while the ray is well inside the
// silhouette, then eased off along a hyperbola that matches it in value and
// slope and saturates short of the far side, so that the drag keeps going once
// the cursor leaves the planet.
@(private = "file")
pan_surface_vector :: proc(view: ^View, point: ^Screen_Coordinate, height: f64) -> [3]f64 {
	falloff, eases := pan_falloff(view, point, height)
	if !eases {
		return vertical_perspective_projection_screen_coordinate_to_surface(view, point, height)
	}
	sin_handover_angle, cos_handover_angle := support.sin_cos(falloff.handover_angle)
	sin_handover := falloff.distance * sin_handover_angle
	target_at_handover := support.asin(support.clamp_nan(sin_handover, -1.0, 1.0)) - falloff.handover_angle
	slope_at_handover :=
		falloff.distance * cos_handover_angle / math.sqrt(support.max_num(1.0 - sin_handover * sin_handover, 1e-12)) -
		1.0
	room := PAN_MAX_ANGLE - target_at_handover
	excess := falloff.angle - falloff.handover_angle
	target := support.clamp_nan(
		target_at_handover + room * (slope_at_handover * excess) / (room + slope_at_handover * excess),
		0.0,
		PAN_MAX_ANGLE,
	)
	sin_target, cos_target := support.sin_cos(target)
	return glam.d_vec3_normalize(
		falloff.toward_camera * cos_target + falloff.lateral * (sin_target / falloff.lateral_length),
	)
}

// The globe camera's position where the sphere `height` meters above sea
// level is the unit sphere: scaled by 1 / (1 + height / R), which at height
// 0 leaves it as it is, to the bit.
@(private = "file")
camera_over_sphere :: proc(view: ^View, height: f64) -> [3]f64 {
	return view_globe_camera_position(view) / (1.0 + height / VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS)
}

// The globe camera's orientation from its center and clockwise bearing.
@(private = "file")
camera_orientation :: proc(view: ^View) -> quaternion256 {
	center := view_center(view, .Unwrapped)
	return orientation_from_lat_lng_bearing(&center, mln_style.rad2deg(view_bearing_rad(view)))
}

// The rotation about `axis` by `angle`, as a drag composes it: the axis is
// in the surface-vector frame and the orientation in the Euler frame, hence
// the swizzle.
@(private = "file")
rotation :: proc(axis: [3]f64, angle: f64) -> quaternion256 {
	l := linalg.length(axis)
	if l == 0.0 {
		return linalg.QUATERNIONF64_IDENTITY
	}
	s, c := support.sin_cos(angle / 2.0)
	return glam.d_quat_from_xyzw(axis.y / l * s, -axis.x / l * s, axis.z / l * s, c)
}

// The orientation after the rotation that brings the surface location
// `from` to where `to` is.
@(private = "file")
turned :: proc(orientation: quaternion256, from, to: [3]f64) -> quaternion256 {
	angle := arc_between(from, to)
	return glam.d_quat_mul_quat(orientation, rotation(linalg.cross(from, to), angle))
}

// The point `t` of the way from one unit vector to another along the great
// circle.
@(private = "file")
slerp_vec3 :: proc(a, b: [3]f64, t: f64) -> [3]f64 {
	angle := arc_between(a, b)
	sin_angle := math.sin(angle)
	if sin_angle < 1e-9 {
		return a
	}
	return a * (math.sin((1.0 - t) * angle) / sin_angle) + b * (math.sin(t * angle) / sin_angle)
}

// The center and bearing of an orientation, the longitude unwrapped around
// `center`. Over a pole the orientation fixes only the longitude and the
// bearing together, and the longitude stays `center`'s.
@(private = "file")
center_and_bearing :: proc(orientation: quaternion256, center: ^mln_style.Lat_Lng) -> Center_And_Bearing {
	o := orientation_to_lat_lng_bearing(orientation)
	// The latitude from the camera's axis by `atan2`, which unlike the
	// `asin` of its height stays exact next to a pole.
	axis := glam.d_quat_mul_vec3(orientation, {1, 0, 0})
	across := support.hypot(axis.x, axis.y)
	latitude := mln_style.rad2deg(support.atan2(axis.z, across))
	longitude := center^.lon
	if !(across < 1e-9) {
		longitude += vertical_perspective_projection_difference_of_angles_degrees(longitude, o.longitude)
	}
	moved := mln_style.lat_lng_saturating(latitude, longitude, .Unwrapped)
	// The bearing is what the orientation turns beyond that center, so the
	// pair makes the orientation even where the longitude alone is unsure.
	rest := glam.d_quat_mul_quat(orientation, glam.d_quat_inverse(orientation_from_lat_lng_bearing(&moved, 0.0)))
	bearing := mln_style.wrap(mln_style.rad2deg(2.0 * support.atan2(rest.z, rest.w)), -180.0, 180.0)
	return {center = moved, bearing = bearing}
}

// `vertical_perspective_projection_zoom_around_point` with the bearing free.
// The exact part is the rotation that brings the zoom location back under
// the anchor; the heuristic part
// moves the center a `factor` of the way along the great circle towards it,
// the orientation carried along. They blend by the horizon factor alone:
// the bearing-held solution also blends by how far the location's
// longitude is from the center's, which it needs near a pole and a
// rotation does not. The planet turns `anchor_weight` of the way to that
// blend, as `vertical_perspective_projection_zoom_around_point` weighs how
// much a zoom out holds the anchor.
@(private = "file")
zoom_turning_the_planet :: proc(
	view: ^View,
	anchor: ^Screen_Coordinate,
	zoom_location: ^mln_style.Lat_Lng,
	height: f64,
	factor: f64,
	interpolation_factor_horizon: f64,
	anchor_weight: f64,
) -> Center_And_Bearing {
	center := view_center(view, .Unwrapped)
	orientation := camera_orientation(view)
	location := surface_vector_taken_apart(zoom_location)
	center_vector := vertical_perspective_projection_surface_vector(&center)
	exact := turned(orientation, location, pan_surface_vector(view, anchor, height))
	heuristic := turned(orientation, slerp_vec3(center_vector, location, factor), center_vector)
	anchored := glam.d_quat_slerp(
		exact,
		heuristic,
		math.pow(interpolation_factor_horizon, INTERPOLATE_TO_HEURISTIC_EXPONENT),
	)
	weighed := glam.d_quat_slerp(orientation, anchored, anchor_weight) if anchor_weight < 1.0 else anchored
	return center_and_bearing(weighed, &center)
}

// The point of the tile, in tile units, that the shaders place its geometry
// relative to: its center, or, to keep the offsets small on an overscaled
// tile, the point nearest the view's center. The anchor snaps to a whole
// tile unit so that subtraction stays exact on the grid.
@(private, require_results)
vertical_perspective_projection_tile_anchor :: proc(view: ^View, tile_id: Unwrapped_Tile_ID) -> [2]f64 {
	EXTENT :: f64(mln_style.EXTENT)
	tile := tile_id.canonical
	tiles := f64(u64(1) << tile.z)
	if view_scale(view) < 2.0 * tiles {
		return {EXTENT * 0.5, EXTENT * 0.5}
	}
	place := view_center_world(view) * tiles - [2]f64{f64(tile.x), f64(tile.y)}
	// Pick the copy of the tile nearest the view across the antimeridian.
	place.x -= support.round_ties_even((place.x - 0.5) / tiles) * tiles
	return {
		support.round(support.clamp_nan(place.x, 0.0, 1.0) * EXTENT),
		support.round(support.clamp_nan(place.y, 0.0, 1.0) * EXTENT),
	}
}

// `projection_projection_data` on the globe.
@(private)
vertical_perspective_projection_projection_data :: proc(
	view: ^View,
	tile_id: Unwrapped_Tile_ID,
	mercator_matrix: ^matrix[4, 4]f64,
) -> Projection_Data {
	anchor := vertical_perspective_projection_tile_anchor(view, tile_id)
	data := PROJECTION_DATA_DEFAULT
	data.anchor_shift = f64(mln_style.EXTENT) * 0.5 - anchor
	data.sphere_anchor = vertical_perspective_projection_tile_coordinates_to_sphere(&anchor, tile_id)
	data.sphere_anchor_angles = vertical_perspective_projection_tile_coordinates_to_angles(&anchor, tile_id)
	data.main_matrix = view_globe_view_projection_matrix(view)
	data.tile_mercator_coords = mercator_tile_coords(tile_id)
	data.clipping_plane = view_globe_clipping_plane(view)
	data.projection_transition = camera_view_projection_transition(view)
	data.fallback_matrix = mercator_matrix^
	data.camera_position = view_globe_camera_position(view)
	return data
}

// `projection_project_tile_point` on the globe.
@(private)
vertical_perspective_projection_project_tile_point :: proc(
	data: ^Projection_Data,
	tile_id: Unwrapped_Tile_ID,
	point: ^[2]f64,
	elevation: f64,
) -> Projected_Tile_Point {
	surface := vertical_perspective_projection_tile_coordinates_to_sphere(point, tile_id)
	height_scale := 1.0 + elevation / VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS
	sphere := surface * height_scale
	pos := glam.d_mat4_mul_vec4(data.main_matrix, extend(sphere, 1.0))
	occluded := planet_hides(data.clipping_plane, data.camera_position, surface, height_scale)
	return {point = pos.xy / pos.w, signed_distance_from_camera = pos.w, occluded = occluded}
}

// `projection_drawn_tile_point` on the globe.
@(private)
vertical_perspective_projection_drawn_tile_point :: proc(
	data: ^Projection_Data,
	tile_id: Unwrapped_Tile_ID,
	point: ^[2]f64,
	elevation: f64,
) -> Projected_Tile_Point {
	globe := vertical_perspective_projection_project_tile_point(data, tile_id, point, elevation)
	t := data.projection_transition
	if t > 0.999 {
		return globe
	}
	// The shaders' `interpolateProjection`: the sphere blended with
	// Mercator, the horizon clipping through the blended depth from a
	// fifth of the hand-over on. Raised geometry keeps its depth and the
	// globe hides it.
	flat := glam.d_mat4_mul_vec4(data.fallback_matrix, {point.x, point.y, elevation, 1.0})
	globe_w := globe.signed_distance_from_camera
	w := mln_style.interpolate(flat.w, globe_w, t)
	globeness := support.clamp_nan((t - 0.2) / 0.8, 0.0, 1.0)
	occluded := globeness > 0.0 && globe.occluded
	if elevation <= 0.0 {
		surface := vertical_perspective_projection_tile_coordinates_to_sphere(point, tile_id)
		distance := point_plane_signed_distance(data.clipping_plane, surface)
		occluded = globeness * (globe_w - distance * abs(globe_w)) > w
	}
	return {
		point = mln_style.interpolate(flat.xy, globe.point * globe_w, t) / w,
		signed_distance_from_camera = w,
		occluded = occluded,
	}
}

// `projection_map_aligned_scale` on the globe.
@(private)
vertical_perspective_projection_map_aligned_scale :: proc(view: ^View) -> f64 {
	return vertical_perspective_projection_planet_scale(view_center(view, .Unwrapped).lat)
}

// `projection_pixel_scale` on the globe.
@(private)
vertical_perspective_projection_pixel_scale :: proc(view: ^View) -> f64 {
	return mln_style.interpolate(
		f64(1.0),
		1.0 / vertical_perspective_projection_planet_scale(view_center(view, .Unwrapped).lat),
		camera_view_projection_transition(view),
	)
}

// `projection_line_scale_at` on the globe. Line shaders blend the local
// thickness and the center pixel scale separately. Symbols blend the ratio
// instead.
@(private)
vertical_perspective_projection_line_scale_at :: proc(view: ^View, point: ^[2]f64, tile: Unwrapped_Tile_ID) -> f64 {
	thickness := 1.0 / vertical_perspective_projection_tile_coordinates_to_angles(point, tile)[3]
	t := camera_view_projection_transition(view)
	blended := mln_style.interpolate(f64(1.0), thickness, t) if t < 0.999 else thickness
	return blended / vertical_perspective_projection_pixel_scale(view)
}

// `projection_map_aligned_scale_at` on the globe.
@(private)
vertical_perspective_projection_map_aligned_scale_at :: proc(
	view: ^View,
	tile_anchor: ^[2]f64,
	tile_id: Unwrapped_Tile_ID,
) -> f64 {
	scale := 1.0 / f64(u64(1) << tile_id.canonical.z)
	mercator_y := tile_anchor.y / f64(mln_style.EXTENT) * scale + f64(tile_id.canonical.y) * scale
	latitude := 2.0 * support.atan(math.exp(PI - (mercator_y * PI * 2.0))) - PI * 0.5
	center_latitude := view_center(view, .Unwrapped).lat
	return mln_style.interpolate(
		f64(1.0),
		vertical_perspective_projection_planet_scale(center_latitude) / math.cos(latitude),
		camera_view_projection_transition(view),
	)
}
