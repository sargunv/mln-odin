package mln_engine

// Camera bounds fitting and visible-bounds queries for flat and globe views.

import "core:math"
import "core:math/linalg"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// How far past a line across the view, in pixels, a sample may draw.
// Rounding puts a sample that lies on the line a hair to either side of it,
// as it does the center itself where the focal point is on the frame's
// edge.
@(private = "file")
EDGE_SLACK :: f64(1e-7)

// The share of the scale that brings a sample to the planet's horizon that
// a fit stops short of it, so that rounding leaves the sample on the side
// the view draws.
@(private = "file")
HORIZON_MARGIN :: f64(1e-9)

// The bounds of the area `transform` shows; when `unwrapped` is true, corners
// are unwrapped toward the center so bounds can cross the antimeridian.
@(private)
lat_lng_bounds_for_transform :: proc(
	transform: ^Transform,
	unwrapped: bool,
) -> (
	bounds: mln_style.Lat_Lng_Bounds,
	err: mln_style.Error,
) {
	if view_is_globe(&transform.state.view) {
		return globe_bounds(transform)
	}
	return planar_bounds(transform, unwrapped)
}

// The camera that fits `bounds` in `transform`'s view as
// `camera_for_lat_lngs` fits locations: on the flat map, its samples in
// the world square, grown by how far its edges curve between them; on the
// globe, its corners and the middles of its edges, between which its edges
// bulge, around its center.
@(private)
camera_for_lat_lng_bounds :: proc(
	bounds: ^mln_style.Lat_Lng_Bounds,
	transform: ^Transform,
	margin: ^Edge_Insets,
	center: Maybe(mln_style.Lat_Lng),
	max_zoom: f64,
) -> (
	camera: Camera_Options,
	err: mln_style.Error,
) {
	view := &transform.state.view
	if view_is_globe(view) {
		west, east := bounds.sw.lon, bounds.ne.lon
		north, south := bounds.ne.lat, bounds.sw.lat
		middle := mln_style.lat_lng_bounds_center(bounds)
		middle_latitude := middle.lat
		middle_longitude := middle.lon
		samples := [8]mln_style.Lat_Lng {
			mln_style.lat_lng_make(north, west) or_return,
			mln_style.lat_lng_make(north, east) or_return,
			mln_style.lat_lng_make(south, west) or_return,
			mln_style.lat_lng_make(south, east) or_return,
			mln_style.lat_lng_make(middle_latitude, east) or_return,
			mln_style.lat_lng_make(middle_latitude, west) or_return,
			mln_style.lat_lng_make(north, middle_longitude) or_return,
			mln_style.lat_lng_make(south, middle_longitude) or_return,
		}
		return camera_for_lat_lngs_on_globe(samples[:], center.? or_else middle, transform, margin, max_zoom)
	}
	samples := mln_style.world_mapping_lng_lat_box_samples(view_world(view), bounds)
	defer mln_style.box_samples_destroy(&samples)
	return camera_for_world_points(samples.points[:], samples.bulge, transform, margin, center, max_zoom)
}

// The camera at `transform`'s focus, bearing and pitch that draws `center`
// at the focal point and `lat_lngs` inside the visible area less `margin`,
// at the highest zoom that keeps them there and on the ground the view
// draws, no higher than `max_zoom`, within the transform's limits. A
// location that no zoom shows there gets the lowest.
//
// Without `center`, the camera's center is the one that puts the
// locations' middle at the focal point: on the flat map
// `center_of_picture`'s, which draws the middle of the box around them
// there, and on the globe `middle_on_globe`'s, their middle on the
// ground, or the view's center where they have none.
//
// Fails where the visible area less `margin` is empty or the focal point is
// outside it.
@(private)
camera_for_lat_lngs :: proc(
	lat_lngs: []mln_style.Lat_Lng,
	transform: ^Transform,
	margin: ^Edge_Insets,
	center: Maybe(mln_style.Lat_Lng),
	max_zoom: f64,
) -> (
	camera: Camera_Options,
	err: mln_style.Error,
) {
	if len(lat_lngs) == 0 {
		return Camera_Options{}, nil
	}
	view := &transform.state.view
	if view_is_globe(view) {
		around, given := center.?
		if !given {
			places := make([dynamic][3]f64, 0, len(lat_lngs))
			defer delete(places)
			for &lat_lng in lat_lngs {
				append(&places, vertical_perspective_projection_surface_vector(&lat_lng))
			}
			middle, _, found := middle_on_globe(places[:], view_bearing_rad(view))
			around = middle if found else view_center(view, .Unwrapped)
		}
		return camera_for_lat_lngs_on_globe(lat_lngs, around, transform, margin, max_zoom)
	}
	world := view_world(view)
	points := make([dynamic][2]f64, 0, len(lat_lngs))
	defer delete(points)
	for &lat_lng in lat_lngs {
		append(&points, mln_style.world_mapping_world_from_lat_lng(world, &lat_lng))
	}
	return camera_for_world_points(points[:], 0.0, transform, margin, center, max_zoom)
}

// The camera that fits `points` of the flat map's world square, at sea
// level, each grown by `bulge` world units on every side, as
// `camera_for_lat_lngs` fits locations.
@(private = "file")
camera_for_world_points :: proc(
	points: [][2]f64,
	bulge: f64,
	transform: ^Transform,
	margin: ^Edge_Insets,
	center: Maybe(mln_style.Lat_Lng),
	max_zoom: f64,
) -> (
	camera: Camera_Options,
	err: mln_style.Error,
) {
	pixels :: proc(view: ^View, points: [][2]f64) -> [dynamic][4]f64 {
		samples := make([dynamic][4]f64, 0, len(points))
		for &point in points {
			append(&samples, view_world_to_homogeneous_pixel(view, &point, 0.0))
		}
		return samples
	}
	draw :: proc(view: ^View, points: [][2]f64, bulge: f64) -> Drawn {
		place, height := view_center_world(view), view_center_altitude(view)
		center := view_world_to_homogeneous_pixel(view, &place, height)
		across :: proc(view: ^View, place: [2]f64, dx, dy, height: f64, center: [4]f64) -> [4]f64 {
			moved := place + {dx, dy}
			return view_world_to_homogeneous_pixel(view, &moved, height) - center
		}
		drawn := Drawn {
			center  = center,
			samples = pixels(view, points),
			bulge   = {
				across(view, place, bulge, 0.0, height, center),
				across(view, place, 0.0, bulge, height, center),
			},
			reach   = math.INF_F64,
		}
		// The view draws sea level as far up the map as its horizon, a line
		// across it.
		up := view_up_the_map(view) * [2]f64{1.0, -1.0}
		focal := view_focal_point(view)
		horizon := linalg.dot(up, focal) + view_sea_level_reach(view)
		drawn.reach = drawn_scale_inside(&drawn, {side_of_line(-up, -horizon)})
		return drawn
	}
	// Looking straight down, a camera draws the map to scale, so the middle
	// of the box around the samples there is the place in the middle of
	// them. From zoom 0 above sea level, every sample is in front of it.
	middle :: proc(transform: ^Transform, points: [][2]f64) -> (lat_lng: mln_style.Lat_Lng, err: mln_style.Error) {
		view := &transform.state.view
		params := view_params_clone(view_params(view))
		params.pose.pitch = 0.0
		params.pose.center_altitude = 0.0
		params.pose.scale = 1.0
		overhead := view_make(params)
		defer view_destroy(&overhead)
		samples := pixels(&overhead, points)
		defer delete(samples)
		min_, max_: [2]f64 = math.INF_F64, math.NEG_INF_F64
		for sample in samples {
			pixel := sample.xy / sample.w
			min_, max_ = glam.d_vec2_min(min_, pixel), glam.d_vec2_max(max_, pixel)
		}
		middle := (min_ + max_) * 0.5
		return view_screen_coordinate_to_lat_lng_at(&overhead, &middle, 0.0, .Unwrapped)
	}
	around, given := center.?
	if !given {
		ground_middle := middle(transform, points) or_return
		around = center_of_picture(points, transform, margin, ground_middle, max_zoom) or_else ground_middle
	}
	afar := from_afar(transform, around)
	defer view_destroy(&afar)
	drawn := draw(&afar, points, bulge)
	defer drawn_destroy(&drawn)
	return fit(transform, margin, around, max_zoom, &drawn)
}

// The center of the camera at `transform`'s focus, bearing and pitch that
// draws the middle of the box around `points` of the flat map's world
// square, at sea level, at the focal point, at the highest zoom that keeps
// the box inside the visible area less `margin` and the points in front of
// the near plane and under the horizon, no higher than `max_zoom` or the
// transform's highest. Nil where `middle`, the area's middle on the
// ground, is that center: looking straight down, where the camera draws
// the map to scale, and where the focal point has no room beside it in the
// frame, the horizon is at or below the focal point, or the center has no
// location.
//
// `fit` finds the zoom around this center: a little lower where the
// area strays from its samples, and higher where the transform's lowest
// zoom stops it, and the middle of the box is then off the focal point. So
// it is, a little, under a center above sea level, which draws as many
// pixels up as the scale at its latitude makes its altitude: the cameras
// here take `middle`'s.
//
// The cameras that draw the area with its middle at the focal point are
// one for each depth (`picture_middle`), and the nearest of them that
// the frame allows is at a depth that the area's outermost samples give
// (`picture_depth`). Where that one is past the highest zoom or puts a
// point behind the near plane or over the horizon, the fit is the camera
// farther back that just isn't, between a depth that is too near and one
// that isn't.
@(private = "file")
center_of_picture :: proc(
	points: [][2]f64,
	transform: ^Transform,
	margin: ^Edge_Insets,
	middle: mln_style.Lat_Lng,
	max_zoom: f64,
) -> (
	center: mln_style.Lat_Lng,
	ok: bool,
) {
	state := &transform.state
	base := &state.view
	if view_pitch(base) == 0.0 {
		return {}, false
	}
	focal := view_focal_point(base)
	visible_area := view_visible_area(base)
	inset := screen_rect_inset(&visible_area, margin)
	room := screen_rect_centered_on(&inset, focal) or_return
	reach := view_sea_level_reach(base)
	if !support.is_finite(reach) || reach <= 0.0 {
		return {}, false
	}
	view := from_afar(transform, middle)
	defer view_destroy(&view)
	place, height := view_center_world(&view), view_center_altitude(&view)
	center_pixel := view_world_to_homogeneous_pixel(&view, &place, height)
	near_ratio := 2.0 * view_near_z(base) / center_pixel.w
	if !support.is_finite(near_ratio) || near_ratio >= 1.0 {
		return {}, false
	}
	about :: proc(focal: Screen_Coordinate, pixel: [4]f64) -> [3]f64 {
		return {pixel.x - focal.x * pixel.w, pixel.y - focal.y * pixel.w, pixel.w}
	}
	picture := Picture {
		samples = make([dynamic][3]f64, 0, len(points)),
	}
	defer picture_destroy(&picture)
	for &point in points {
		append(&picture.samples, about(focal, view_world_to_homogeneous_pixel(&view, &point, 0.0) - center_pixel))
	}
	// What moving the center the width of the world square along each of
	// its axes takes from every sample.
	across: [2][3]f64
	for step, axis in ([2][2]f64{{1, 0}, {0, 1}}) {
		stepped := place + step
		across[axis] = about(focal, view_world_to_homogeneous_pixel(&view, &stepped, height) - center_pixel)
	}
	moved := glam.d_mat2_inverse(glam.d_mat2_from_cols(across[0].xy, across[1].xy))
	if !glam.d_mat2_is_finite(moved) {
		return {}, false
	}
	// The view draws a sample while it is no farther up the map from the
	// focal point than sea level reaches: the camera's `reach * depth +
	// up . place` is at least what the sample that needs the most does.
	up := view_up_the_map(base) * [2]f64{1.0, -1.0}
	horizon := math.NEG_INF_F64
	for sample in picture.samples {
		horizon = support.max_num(horizon, linalg.dot(up, sample.xy) - reach * sample.z)
	}
	// Every sample must stay at least twice the near plane in front of the
	// camera: `sample.z + depth >= near_ratio * center`.
	nearest := math.INF_F64
	for sample in picture.samples {
		nearest = support.min_num(nearest, sample.z)
	}
	// A camera's center is as deep at every zoom, in pixels at that zoom.
	domain := transform_state_domain(state)
	closest :=
		center_pixel.w / support.exp2(axis_domain_clamp_resting(camera_domain_zoom(&domain, 0.0, false), max_zoom))
	Limits :: struct {
		picture:    ^Picture,
		moved:      matrix[2, 2]f64,
		across:     [2][3]f64,
		closest:    f64,
		up:         [2]f64,
		horizon:    f64,
		reach:      f64,
		nearest:    f64,
		near_ratio: f64,
	}
	limits := Limits {
		picture    = &picture,
		moved      = moved,
		across     = across,
		closest    = closest,
		up         = up,
		horizon    = horizon,
		reach      = reach,
		nearest    = nearest,
		near_ratio = near_ratio,
	}
	// How far the camera at a depth moves the center, and how much nearer
	// the highest zoom, the horizon and the near plane would let it stand.
	camera :: proc(limits: ^Limits, depth: f64) -> (offset: [2]f64, spare: f64) {
		place := [2]f64{picture_middle(limits.picture, 0, depth), picture_middle(limits.picture, 1, depth)}
		offset = glam.d_mat2_mul_vec2(limits.moved, place)
		center := depth + limits.across[0].z * offset.x + limits.across[1].z * offset.y
		spare = support.min_num(
			center - limits.closest,
			depth + (linalg.dot(limits.up, place) - limits.horizon) / limits.reach,
		)
		spare = support.min_num(
			spare,
			(depth + limits.nearest - limits.near_ratio * center) / (1.0 - limits.near_ratio),
		)
		return offset, spare
	}

	depth := support.max_num(
		picture_depth(&picture, 0, 0.5 * screen_rect_width(&room)),
		picture_depth(&picture, 1, 0.5 * screen_rect_height(&room)),
	)
	offset, spare := camera(&limits, depth)
	if spare < 0.0 {
		// A camera far enough back is within every limit, as it draws the
		// area small at the focal point.
		near, back := [2]f64{depth, spare}, -spare
		far: [2]f64
		for {
			next := depth + back
			if !support.is_finite(next) {
				return {}, false
			}
			at, next_spare := camera(&limits, next)
			too_near := next_spare < 0.0
			if !too_near {
				offset = at
				far = {next, next_spare}
				break
			}
			back *= 2.0
		}
		// Regula falsi keeps the camera that just meets the limits between
		// the two depths, and steps to where the line through what they
		// spare crosses zero. The Illinois rule halves what an end spares
		// when it stays for a second step, so that neither end stays for
		// good and the steps close in faster than halving does.
		last: Maybe(bool)
		for {
			between := near[0] + (far[0] - near[0]) * (-near[1] / (far[1] - near[1]))
			if !(near[0] < between && between < far[0]) {
				break
			}
			at, between_spare := camera(&limits, between)
			too_near := between_spare < 0.0
			end, other: ^[2]f64
			if too_near {
				end, other = &near, &far
			} else {
				offset = at
				end, other = &far, &near
			}
			end^ = {between, between_spare}
			previous, stepped := last.?
			last = too_near
			if stepped && previous == too_near {
				other[1] *= 0.5
			}
		}
	}
	target := place + offset
	lat_lng, err := mln_style.world_mapping_lat_lng_from_world(view_world(&view), &target)
	return lat_lng, err == nil
}

// How an area draws for every camera that looks the way one view does,
// which a fit's choice of center and zoom moves without turning.
//
// Such a camera is a place in the view: how far across and down the screen
// and how deep it stands from the view's camera. It draws a sample `(x -
// across) / (z + depth)` pixels right of the focal point and `(y - down) /
// (z + depth)` below it, so a sample is within `half` pixels of the focal
// point along an axis while `half * (z + depth)` is at least its distance
// from the camera along that axis: each side of a box around the focal
// point bounds the camera's place linearly.
//
// Free it with `picture_destroy`.
@(private = "file")
Picture :: struct {
	// What each sample's homogeneous pixel adds to the center's: `x` and `y`
	// from the focal point, as `x - focal.x * w`, and `z` its depth `w`.
	samples: [dynamic][3]f64, // Owned.
}

@(private = "file")
picture_destroy :: proc(self: ^Picture) {
	delete(self.samples)
	self^ = {}
}

// What the sides of a box `half` pixels either side of the focal point
// along `axis` ask of a camera for the area to draw inside them, and
// how fast that grows with `half`: the side before the focal point the
// least `half * depth - place` and the side past it the least `half *
// depth + place`, of a camera at `place` along the axis.
//
// Each is convex in `half`: the most of what the samples ask, each a
// line in `half`.
@(private = "file")
picture_sides :: proc(self: ^Picture, axis: int, half: f64) -> [2][2]f64 {
	sides := [2][2]f64{{math.NEG_INF_F64, 0.0}, {math.NEG_INF_F64, 0.0}}
	for &sample in self.samples {
		along, deep := sample[axis], half * sample.z
		if -along - deep > sides[0][0] {
			sides[0] = {-along - deep, -sample.z}
		}
		if along - deep > sides[1][0] {
			sides[1] = {along - deep, -sample.z}
		}
	}
	return sides
}

// The depth of the nearest camera that draws the area within `half`
// pixels either side of the focal point along `axis`: the one that
// meets what both sides ask with nothing to spare.
@(private = "file")
picture_depth :: proc(self: ^Picture, axis: int, half: f64) -> f64 {
	sides := picture_sides(self, axis, half)
	before, past := sides[0], sides[1]
	return (before[0] + past[0]) / (2.0 * half)
}

// The place along `axis` of the camera at `depth` that draws the middle
// of the area at the focal point: the one for which the smallest box
// around the focal point that holds the area touches it on both sides.
//
// That box is the smallest whose sides ask no more than `2 * half *
// depth` between them. The steps climb to it along tangents, which
// never rise above a convex function, so no step passes it. The
// function is straight between the half-sizes where another sample
// becomes the outermost, so a step either ends the climb or leaves one
// of those pieces for good.
@(private = "file")
picture_middle :: proc(self: ^Picture, axis: int, depth: f64) -> f64 {
	half := 0.0
	for {
		sides := picture_sides(self, axis, half)
		before, past := sides[0], sides[1]
		short := before[0] + past[0] - 2.0 * half * depth
		next := half - short / (before[1] + past[1] - 2.0 * depth)
		if !(half < next && next < math.INF_F64) {
			return (past[0] - before[0]) / 2.0
		}
		half = next
	}
}

// The camera that fits `lat_lngs` on the globe around `center` as
// `camera_for_lat_lngs` fits them.
@(private = "file")
camera_for_lat_lngs_on_globe :: proc(
	lat_lngs: []mln_style.Lat_Lng,
	center: mln_style.Lat_Lng,
	transform: ^Transform,
	margin: ^Edge_Insets,
	max_zoom: f64,
) -> (
	camera: Camera_Options,
	err: mln_style.Error,
) {
	draw :: proc(view: ^View, lat_lngs: []mln_style.Lat_Lng) -> Drawn {
		homogeneous_pixel :: proc(view: ^View, lat_lng: ^mln_style.Lat_Lng, height: f64) -> [4]f64 {
			_, clip := vertical_perspective_projection_lat_lng_to_screen_coordinate(view, lat_lng, height)
			size := view_size(view)
			return {
				support.midpoint(clip.w, clip.x) * f64(size.width),
				support.midpoint(clip.w, -clip.y) * f64(size.height),
				clip.z,
				clip.w,
			}
		}
		// In unit-sphere space, scaling the map about its center by `s` keeps
		// the camera's offset from the center and scales a sample's. The
		// sample faces the camera while the camera is above its horizon:
		// while `(camera - center - s * (sample - center)) . sample` is
		// positive.
		camera := view_globe_camera_position(view)
		view_center_ := view_center(view, .Unwrapped)
		center :=
			vertical_perspective_projection_surface_vector(&view_center_) *
			(1.0 + view_center_altitude(view) / VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS)
		reach := math.INF_F64
		for &sample in lat_lngs {
			up := vertical_perspective_projection_surface_vector(&sample)
			room, approach := linalg.dot(camera - center, up), linalg.dot(up - center, up)
			limit := room * (1.0 - HORIZON_MARGIN) / approach if approach > 0.0 else math.INF_F64
			reach = support.min_num(reach, limit)
		}
		drawn := Drawn {
			center  = homogeneous_pixel(view, &view_center_, view_center_altitude(view)),
			samples = make([dynamic][4]f64, 0, len(lat_lngs)),
			bulge   = {{}, {}},
			reach   = reach,
		}
		for &sample in lat_lngs {
			append(&drawn.samples, homogeneous_pixel(view, &sample, 0.0))
		}
		return drawn
	}
	afar := from_afar(transform, center)
	defer view_destroy(&afar)
	drawn := draw(&afar, lat_lngs)
	defer drawn_destroy(&drawn)
	return fit(transform, margin, center, max_zoom, &drawn)
}

// A plane through what a view draws and the side of it that is inside:
// the homogeneous pixels where `normal . pixel` is at least `offset`.
@(private = "file")
Side :: struct {
	normal: [4]f64,
	offset: f64,
}

// The side of a line across the view that `normal` points to: the
// pixels where `normal . pixel` is at least `offset`, less
// `EDGE_SLACK`.
@(private = "file")
side_of_line :: proc(normal: [2]f64, offset: f64) -> Side {
	return Side{normal = {normal.x, normal.y, 0.0, EDGE_SLACK - offset}, offset = 0.0}
}

// Where an area that a camera fits draws in a view, in homogeneous pixels.
//
// Free it with `drawn_destroy`.
@(private = "file")
Drawn :: struct {
	// The center's.
	center:  [4]f64,
	// The samples of the area.
	samples: [dynamic][4]f64, // Owned.
	// How far the area may stray from each sample in any direction in the
	// world, as what two perpendicular displacements of that length add to a
	// homogeneous pixel.
	bulge:   [2][4]f64,
	// The most the map may scale about its center before a sample passes
	// the horizon, where the view stops drawing the ground: 0 or less where
	// one is past it at every scale.
	reach:   f64,
}

@(private = "file")
drawn_destroy :: proc(self: ^Drawn) {
	delete(self.samples)
	self^ = {}
}

// The most the map may scale about its center before the area leaves
// the inside of one of `sides`: infinity where none limits it. Scaling
// the map about its center moves a place's homogeneous pixel along the
// line from the center's through its own, so each side limits the scale
// linearly.
@(private = "file")
drawn_scale_inside :: proc(self: ^Drawn, sides: []Side) -> f64 {
	scale := math.INF_F64
	for side in sides {
		room := linalg.dot(side.normal, self.center) - side.offset
		// The farthest toward the side that the area strays from a sample.
		stray := support.hypot(linalg.dot(side.normal, self.bulge[0]), linalg.dot(side.normal, self.bulge[1]))
		for sample in self.samples {
			// At scale `s` a place is `room - s * approach` inside.
			approach := stray - linalg.dot(side.normal, sample - self.center)
			if approach > 0.0 {
				scale = support.min_num(scale, room / approach)
			}
		}
	}
	return scale
}

// The camera at `transform`'s focus, bearing and pitch that draws `center`
// at the focal point and the samples of `drawn`, what the view of `from_afar`
// draws, inside its visible area less `margin`, as `camera_for_lat_lngs` fits
// locations.
@(private = "file")
fit :: proc(
	transform: ^Transform,
	margin: ^Edge_Insets,
	center: mln_style.Lat_Lng,
	max_zoom: f64,
	drawn: ^Drawn,
) -> (
	camera: Camera_Options,
	err: mln_style.Error,
) {
	state := &transform.state
	base := &state.view
	visible_area := view_visible_area(base)
	frame := screen_rect_inset(&visible_area, margin)
	if !screen_rect_contains(&frame, view_focal_point(base)) {
		return {}, mln_style.error_invalid_argument("camera fit margin must leave room for the focal point in the visible area")
	}
	// The sides of the frame keep a sample in front of the camera, not in
	// front of its near plane. A view's matrix gives a place twice its near
	// plane away a clip depth above 0, where every backend draws it.
	near := vertical_perspective_projection_near_z(base) if view_is_globe(base) else view_near_z(base)
	sides := [5]Side {
		side_of_line({1, 0}, frame.left),
		side_of_line({-1, 0}, -frame.right),
		side_of_line({0, 1}, frame.top),
		side_of_line({0, -1}, -frame.bottom),
		{normal = {0, 0, 0, 1}, offset = 2.0 * near},
	}
	zoom: f64
	if glam.d_vec4_is_finite(drawn.center) && drawn.center.w > 0.0 {
		scale := support.max_num(support.min_num(drawn_scale_inside(drawn, sides[:]), drawn.reach), 0.0)
		// A fit on the globe uses the public zoom floor even where the globe
		// could pan to a higher latitude at a lower Mercator zoom. The flat
		// map's floor is the same at every latitude.
		domain := transform_state_domain(state)
		zoom = axis_domain_clamp_resting(
			camera_domain_zoom(&domain, 0.0, false),
			support.min_num(support.log2(scale), max_zoom),
		)
	} else {
		support.log_event(
			.Error,
			LOG_TARGET_GENERAL,
			"Unable to calculate a zoom level that fits the area; keeping the zoom",
		)
		zoom = view_zoom(base)
	}
	return Camera_Options{center = center, zoom = zoom}, nil
}

// `transform`'s view with `center` at zoom 0. A fit solves the same from
// any zoom, and from zoom 0 rounding moves the pixels least. Returns memory
// from `allocator`; free it with `view_destroy`.
@(private = "file", require_results)
from_afar :: proc(transform: ^Transform, center: mln_style.Lat_Lng, allocator := context.allocator) -> View {
	state := &transform.state
	pose := transform_state_pose_at(state, center, Mercator_Zoom(0.0))
	params := view_params_clone(view_params(&state.view), allocator)
	params.pose = pose
	return view_make(params, allocator)
}

// The bounds of the locations at the corners of `transform`'s view and the
// middles of its edges, in a registered projection, where north needn't be
// up, the view's north-west corner needn't be the area's, and a parallel
// can curve past an edge's ends. A pole inside the view where the
// projection's meridians meet widens them to the pole and every longitude.
// In a world that wraps, longitudes stay continuous around the wrapped center
// when `unwrapped` is true; otherwise they stay in `[-180, 180]`, widening to
// `[-180, 180]` when the view crosses the antimeridian so visible locations
// near the seam stay inside the bounds. Fails as
// `map_lat_lng_bounds_for_camera` does.
@(private = "file")
planar_bounds :: proc(
	transform: ^Transform,
	unwrapped: bool,
) -> (
	bounds: mln_style.Lat_Lng_Bounds,
	err: mln_style.Error,
) {
	view := &transform.state.view
	size := view_size(view)
	width, height := f64(size.width), f64(size.height)
	wraps := mln_style.world_mapping_wraps(view_world(view))
	shift := 0.0
	if wraps {
		center := transform_screen_coordinate_to_lat_lng(
			transform,
			&Screen_Coordinate{width / 2.0, height / 2.0},
			.Unwrapped,
		) or_return
		shift = support.div_euclid(center.lon + 180.0, 360.0) * 360.0
	}
	at :: proc(transform: ^Transform, shift, x, y: f64) -> (location: mln_style.Lat_Lng, err: mln_style.Error) {
		lat_lng := transform_screen_coordinate_to_lat_lng(transform, &Screen_Coordinate{x, y}, .Unwrapped) or_return
		return mln_style.lat_lng_with_mode(lat_lng.lat, lat_lng.lon - shift, .Unwrapped)
	}
	bounds = mln_style.lat_lng_bounds_hull(
		at(transform, shift, 0.0, 0.0) or_return,
		at(transform, shift, width, height) or_return,
	)
	for point in ([6][2]f64{{width, 0.0}, {0.0, height}, {width / 2.0, 0.0}, {width, height / 2.0}, {width / 2.0, height}, {0.0, height / 2.0}}) {
		mln_style.lat_lng_bounds_extend(&bounds, at(transform, shift, point.x, point.y) or_return)
	}

	world := view_world(view)
	for latitude in ([2]f64{90.0, -90.0}) {
		// Where the meridians meet, the pole is one place whatever the
		// longitude; where they don't, as on a cylindrical projection, it is
		// an edge that the samples already follow. A pole that the
		// projection has no place for is NaN, and is neither.
		prime := mln_style.lat_lng_make(latitude, 0.0) or_return
		pole := mln_style.world_mapping_world_from_lat_lng(world, &prime)
		another := mln_style.lat_lng_make(latitude, 90.0) or_return
		on_another_meridian := mln_style.world_mapping_world_from_lat_lng(world, &another)
		meridians_meet := support.hypot(pole.x - on_another_meridian.x, pole.y - on_another_meridian.y) < 1e-9
		if meridians_meet &&
		   mln_style.world_mapping_has_lat_lng(world, &pole) &&
		   view_world_point_on_screen(view, &pole) {
			mln_style.lat_lng_bounds_extend(&bounds, mln_style.lat_lng_make(latitude, -180.0) or_return)
			mln_style.lat_lng_bounds_extend(&bounds, mln_style.lat_lng_make(latitude, 180.0) or_return)
		}
	}
	if wraps && !unwrapped && (bounds.sw.lon < -180.0 || bounds.ne.lon > 180.0) {
		bounds = mln_style.lat_lng_bounds_hull(
			mln_style.lat_lng_make(bounds.sw.lat, -180.0) or_return,
			mln_style.lat_lng_make(bounds.ne.lat, 180.0) or_return,
		)
	}
	return bounds, nil
}

// The bounds the globe shows: the farthest of eight edge points on each side
// of the center, where points off the planet fall on its horizon, widened to
// every longitude when a pole is on screen. Fails as
// `map_lat_lng_bounds_for_camera` does.
@(private = "file")
globe_bounds :: proc(transform: ^Transform) -> (bounds: mln_style.Lat_Lng_Bounds, err: mln_style.Error) {
	view := &transform.state.view
	size := view_size(view)
	width, height := f64(size.width), f64(size.height)
	center := view_center(&transform.state.view, .Wrapped)
	center_longitude := center.lon
	center_latitude := center.lat
	west := 0.0
	east := 0.0
	south := 0.0
	north := 0.0
	points := [8]Screen_Coordinate {
		{0.0, 0.0},
		{width / 2.0, 0.0},
		{width, 0.0},
		{width, height / 2.0},
		{width, height},
		{width / 2.0, height},
		{0.0, height},
		{0.0, height / 2.0},
	}
	for &point in points {
		lat_lng := transform_screen_coordinate_to_lat_lng(transform, &point, .Wrapped) or_return
		longitude := vertical_perspective_projection_difference_of_angles_degrees(center_longitude, lat_lng.lon)
		latitude := vertical_perspective_projection_difference_of_angles_degrees(center_latitude, lat_lng.lat)
		west = support.min_num(west, longitude)
		east = support.max_num(east, longitude)
		south = support.min_num(south, latitude)
		north = support.max_num(north, latitude)
	}
	west += center_longitude
	east += center_longitude
	south += center_latitude
	north += center_latitude

	on_screen :: proc(transform: ^Transform, width, height: f64, pole: ^mln_style.Lat_Lng) -> bool {
		// In front of the camera and inside its depth range.
		view := &transform.state.view
		_, clip := vertical_perspective_projection_lat_lng_to_screen_coordinate(view, pole, 0.0)
		if clip[3] <= 0.0 || abs(clip[2] / clip[3]) >= 1.0 {
			return false
		}
		point := transform_lat_lng_to_screen_coordinate(transform, pole)
		return(
			!view_is_location_occluded(view, pole) &&
			point.x > 0.0 &&
			point.x < width &&
			point.y > 0.0 &&
			point.y < height \
		)
	}
	north_pole := mln_style.lat_lng_make(90.0, 0.0) or_return
	if on_screen(transform, width, height, &north_pole) {
		north = 90.0
		west = -180.0
		east = 180.0
	}
	south_pole := mln_style.lat_lng_make(-90.0, 0.0) or_return
	if on_screen(transform, width, height, &south_pole) {
		south = -90.0
		west = -180.0
		east = 180.0
	}
	bounds = mln_style.lat_lng_bounds_hull(
		mln_style.lat_lng_make(south, west) or_return,
		mln_style.lat_lng_make(north, east) or_return,
	)
	return bounds, nil
}

// Maximum forward ground reach (in multiples of `camera_to_center_distance`)
// included when clipping a tilted box-zoom rectangle against the horizon.
// Unclipped everywhere at 0°–60° pitch; prevents extreme 75°–85° horizon boxes
// from stretching tens of thousands of ground pixels.
@(private = "file")
BOX_MAX_GROUND_REACH :: f64(4.0)

// Computes the target `(center, zoom)` that fits the screen-space box from
// `a` to `b` (logical pixels, y down) into the visible area of `view`, its
// middle at the focal point, at its current bearing, pitch, and roll, over
// `ground` when terrain is drawn, else nil.
//
// `ok` is false for degenerate boxes (< 1 px), boxes that cover no visible
// ground (such as a box drawn entirely in the sky above the horizon or off
// the globe), and a focal point with no room around it in the visible area.
@(private, require_results)
camera_for_box :: proc(
	view: ^View,
	ground: ^Elevation,
	a, b: Screen_Coordinate,
) -> (
	center: mln_style.Lat_Lng,
	zoom: f64,
	ok: bool,
) {
	size := view_size(view)
	if mln_style.size_is_empty(size) || !support.is_finite(a) || !support.is_finite(b) {
		return {}, 0.0, false
	}
	x0, x1 := support.min_num(a.x, b.x), support.max_num(a.x, b.x)
	y0, y1 := support.min_num(a.y, b.y), support.max_num(a.y, b.y)
	if x1 - x0 < 1.0 || y1 - y0 < 1.0 {
		return {}, 0.0, false
	}

	// The box's middle goes at the focal point, so the visible area's edge
	// nearer it limits each axis.
	visible_area := view_visible_area(view)
	room := screen_rect_centered_on(&visible_area, view_focal_point(view)) or_return
	half := [2]f64{0.5 * screen_rect_width(&room), 0.5 * screen_rect_height(&room)}

	if view_is_globe(view) {
		return camera_for_box_globe(view, ground, {x0, x1, y0, y1}, half)
	}

	frame := flat_camera_frame_from_view(view)
	sin_p, cos_p, sin_psi, cos_psi, d := frame.sin_p, frame.cos_p, frame.sin_psi, frame.cos_psi, frame.d
	if camera_projection_is_oblique(view_params(view).camera_projection) || abs(sin_p) < 1e-9 {
		mid := Screen_Coordinate{support.midpoint(x0, x1), support.midpoint(y0, y1)}
		if !view_has_lat_lng_at(view, &mid, view_center_altitude(view)) {
			return {}, 0.0, false
		}
		under_mid, err := lat_lng_for_pixel(view, ground, &mid, .Unwrapped)
		if err != nil {
			return {}, 0.0, false
		}
		zoom_delta := support.log2(support.min_num(2.0 * half[0] / (x1 - x0), 2.0 * half[1] / (y1 - y0)))
		if !support.is_finite(zoom_delta) {
			return {}, 0.0, false
		}
		return under_mid, view_zoom(view) + zoom_delta, true
	}

	// Clip the box polygon in unrolled screen space against the visible ground
	// below the horizon (and within `BOX_MAX_GROUND_REACH * d`).
	v_far := d * support.tan(max_mercator_horizon_angle() - abs(view_pitch(view))) * 0.95
	v_reach := d * (BOX_MAX_GROUND_REACH * cos_p) / (BOX_MAX_GROUND_REACH * sin_p + 1.0)
	v_limit := support.min_num(v_far, v_reach)

	screen_corners := [4]Screen_Coordinate{{x0, y0}, {x1, y0}, {x1, y1}, {x0, y1}}
	unrolled_corners: [4][2]f64
	for &corner, i in screen_corners {
		u, v := flat_camera_frame_to_unrolled(&frame, &corner)
		unrolled_corners[i] = {u, v}
	}
	clipped := clip_polygon_v_le(unrolled_corners[:], v_limit)
	defer delete(clipped, context.allocator)

	ground_points := make([dynamic]mln_style.Lat_Lng, 0, 5)
	defer delete(ground_points)
	if len(clipped) >= 3 {
		u_min, u_max := math.INF_F64, math.NEG_INF_F64
		v_min, v_max := math.INF_F64, math.NEG_INF_F64
		for point in clipped {
			u_min = support.min_num(u_min, point[0])
			u_max = support.max_num(u_max, point[0])
			v_min = support.min_num(v_min, point[1])
			v_max = support.max_num(v_max, point[1])
		}
		if u_max - u_min < 1.0 && v_max - v_min < 1.0 {
			return {}, 0.0, false
		}
		center_alt := view_center_altitude(view)
		for point in clipped {
			pt := flat_camera_frame_to_screen(&frame, point[0], point[1])
			if ground != nil {
				if hit, met := view_ground_at_pixel(view, &pt, ground); met {
					append(&ground_points, ground_hit_location(&hit, view_world(view), .Unwrapped))
					continue
				}
			}
			if view_has_lat_lng_at(view, &pt, center_alt) {
				ll, err := view_screen_coordinate_to_lat_lng_at(view, &pt, center_alt, .Unwrapped)
				if err == nil {
					append(&ground_points, ll)
				}
			}
		}
	} else if ground != nil {
		// A box above the sea-level horizon may still cover a tall mountain peak.
		samples := [5]Screen_Coordinate {
			screen_corners[0],
			screen_corners[1],
			screen_corners[2],
			screen_corners[3],
			{support.midpoint(x0, x1), support.midpoint(y0, y1)},
		}
		for &pt in samples {
			if hit, met := view_ground_at_pixel(view, &pt, ground); met {
				append(&ground_points, ground_hit_location(&hit, view_world(view), .Unwrapped))
			}
		}
	}

	if len(ground_points) < 2 {
		return {}, 0.0, false
	}

	// Project ground vertices into the camera's unrolled ground-pixel basis
	// (`gx` right along horizon, `gy` forward along the camera sight line).
	scale := view_scale(view)
	world := view_world(view)
	view_center_ := view_center(view, .Unwrapped)
	center_world := mln_style.world_mapping_project(world, &view_center_, scale)
	sin_b, cos_b := support.sin_cos(view_upright_bearing_rad(view))
	gx_min, gx_max := math.INF_F64, math.NEG_INF_F64
	gy_min, gy_max := math.INF_F64, math.NEG_INF_F64
	ground_xy := make([dynamic][2]f64, 0, len(ground_points))
	defer delete(ground_xy)
	for &ll in ground_points {
		p := mln_style.world_mapping_project(world, &ll, scale)
		w := p - center_world
		gx := w.x * cos_b + w.y * sin_b
		gy := w.x * sin_b - w.y * cos_b
		append(&ground_xy, [2]f64{gx, gy})
		gx_min = support.min_num(gx_min, gx)
		gx_max = support.max_num(gx_max, gx)
		gy_min = support.min_num(gy_min, gy)
		gy_max = support.max_num(gy_max, gy)
	}

	gx_mid := support.midpoint(gx_min, gx_max)
	gy_mid := support.midpoint(gy_min, gy_max)
	if !(gx_max > gx_min || gy_max > gy_min) {
		return {}, 0.0, false
	}

	wx_mid := gx_mid * cos_b + gy_mid * sin_b
	wy_mid := gx_mid * sin_b - gy_mid * cos_b
	target_world := [2]f64{center_world.x + wx_mid, center_world.y + wy_mid}
	target_center, err := mln_style.world_mapping_unproject(world, &target_world, scale, .Unwrapped)
	if err != nil {
		return {}, 0.0, false
	}

	relative := make([dynamic][3]f64, 0, len(ground_xy))
	defer delete(relative)
	for point in ground_xy {
		append(&relative, [3]f64{point[0] - gx_mid, point[1] - gy_mid, 0.0})
	}
	fit_scale := perspective_box_scale(relative[:], half[0], half[1], d, sin_p, cos_p, sin_psi, cos_psi) or_return
	return target_center, view_zoom(view) + support.log2(fit_scale), true
}

// Clips a convex polygon in `(u, v)` coordinates against `v <= v_max`.
// Returns memory from `allocator`.
@(private = "file")
clip_polygon_v_le :: proc(polygon: [][2]f64, v_max: f64, allocator := context.allocator) -> [][2]f64 {
	out := make([dynamic][2]f64, 0, len(polygon) + 1, allocator)
	for a, i in polygon {
		b := polygon[(i + 1) % len(polygon)]
		a_in := a[1] <= v_max
		b_in := b[1] <= v_max
		if a_in {
			append(&out, a)
		}
		if a_in != b_in {
			t := (v_max - a[1]) / (b[1] - a[1])
			append(&out, [2]f64{a[0] + (b[0] - a[0]) * t, v_max})
		}
	}
	return out[:]
}

// Scale factor `s = 2^delta_zoom` that fits every 3D point `(gx, gy, gz)`
// (relative to the target center in the unrolled camera ground basis, with
// `gz = 0` on a flat plane and `gz <= 0` for spherical depth on a globe)
// inside `|sx| <= half_w, |sy| <= half_h` of the focal point at focal
// length `d`, pitch `(sin_p, cos_p)`, and roll `(sin_psi, cos_psi)`.
@(private = "file")
perspective_box_scale :: proc(
	points: [][3]f64,
	half_w, half_h: f64,
	d: f64,
	sin_p, cos_p: f64,
	sin_psi, cos_psi: f64,
) -> (
	scale: f64,
	ok: bool,
) {
	s := math.INF_F64
	for point in points {
		gx, gy, gz := point[0], point[1], point[2]
		// Screen offset `(sx, sy)` from the focal point is
		// `(ax * s / (d + b * s), ay * s / (d + b * s))`, so each viewport
		// edge constraint is linear in `s`.
		y_pitched := gy * cos_p + gz * sin_p
		ax := d * (gx * cos_psi - y_pitched * sin_psi)
		ay := d * (gx * sin_psi + y_pitched * cos_psi)
		b := gy * sin_p - gz * cos_p
		denom_x := abs(ax) - half_w * b
		if denom_x > 0.0 {
			s = support.min_num(s, d * half_w / denom_x)
		}
		denom_y := abs(ay) - half_h * b
		if denom_y > 0.0 {
			s = support.min_num(s, d * half_h / denom_y)
		}
	}
	if !(support.is_finite(s) && s > 0.0) {
		return 0, false
	}
	return s, true
}

// Globe path of `camera_for_box`: samples the box against the planet surface
// (including the planet disk when contained inside the box, plus limb
// intersections for edges straddling the horizon) and fits the resulting
// surface patch into `half` of the focal point on each axis. `box` is
// `{x0, x1, y0, y1}`.
@(private = "file")
camera_for_box_globe :: proc(
	view: ^View,
	ground: ^Elevation,
	box: [4]f64,
	half: [2]f64,
) -> (
	center: mln_style.Lat_Lng,
	zoom: f64,
	ok: bool,
) {
	x0, x1, y0, y1 := box[0], box[1], box[2], box[3]
	height := view_center_altitude(view)
	Sight :: struct {
		view:   ^View,
		ground: ^Elevation,
		height: f64,
	}
	sight := Sight{view, ground, height}
	sample_globe :: proc(sight: ^Sight, pt: Screen_Coordinate) -> (hit: [3]f64, ok: bool) {
		pt := pt
		if sight.ground != nil {
			if hit, met := view_ground_at_pixel(sight.view, &pt, sight.ground); met {
				ll := ground_hit_location(&hit, view_world(sight.view), .Unwrapped)
				return vertical_perspective_projection_surface_vector(&ll), true
			}
		}
		if !vertical_perspective_projection_screen_coordinate_hits_globe(sight.view, &pt, sight.height) {
			return {}, false
		}
		ll := vertical_perspective_projection_screen_coordinate_to_lat_lng(
			sight.view,
			&pt,
			sight.height,
			.Unwrapped,
		) or_return
		return vertical_perspective_projection_surface_vector(&ll), true
	}

	bisect_limb :: proc(sight: ^Sight, in_pt, out_pt: Screen_Coordinate, last_hit: [3]f64) -> [3]f64 {
		in_pt, out_pt, last_hit := in_pt, out_pt, last_hit
		for _ in 0 ..< 10 {
			mid := Screen_Coordinate{support.midpoint(in_pt.x, out_pt.x), support.midpoint(in_pt.y, out_pt.y)}
			if v, hits := sample_globe(sight, mid); hits {
				in_pt = mid
				last_hit = v
			} else {
				out_pt = mid
			}
		}
		return last_hit
	}

	corners := [4]Screen_Coordinate{{x0, y0}, {x1, y0}, {x1, y1}, {x0, y1}}
	mids := [5]Screen_Coordinate {
		{support.midpoint(x0, x1), y0},
		{x1, support.midpoint(y0, y1)},
		{support.midpoint(x0, x1), y1},
		{x0, support.midpoint(y0, y1)},
		{support.midpoint(x0, x1), support.midpoint(y0, y1)},
	}

	corner_hits: [4][3]f64
	corner_on_globe: [4]bool
	for corner, i in corners {
		corner_hits[i], corner_on_globe[i] = sample_globe(&sight, corner)
	}
	vectors := make([dynamic][3]f64)
	defer delete(vectors)
	for hit, i in corner_hits {
		if corner_on_globe[i] {
			append(&vectors, hit)
		}
	}
	for mid in mids {
		if v, hits := sample_globe(&sight, mid); hits {
			append(&vectors, v)
		}
	}
	// For edges straddling the globe limb, bisect to find the limb crossing.
	for i in 0 ..< 4 {
		j := (i + 1) % 4
		if corner_on_globe[i] && !corner_on_globe[j] {
			append(&vectors, bisect_limb(&sight, corners[i], corners[j], corner_hits[i]))
		} else if !corner_on_globe[i] && corner_on_globe[j] {
			append(&vectors, bisect_limb(&sight, corners[j], corners[i], corner_hits[j]))
		}
	}
	// When any corner misses the globe (straddling or enclosing the planet
	// disk at low zoom), probe the point in the box closest to the sub-camera
	// disk center and cast to the four box edges.
	if corner_on_globe != true {
		sub_cam := view_globe_camera_position(view)
		sub_ll: mln_style.Lat_Lng
		has_sub_ll := false
		if linalg.length2(sub_cam) > 1e-12 {
			sub_ll, has_sub_ll = vertical_perspective_projection_surface_vector_to_lat_lng(
				glam.d_vec3_normalize(sub_cam),
			)
		}
		if has_sub_ll {
			sub_screen, _ := vertical_perspective_projection_lat_lng_to_screen_coordinate(view, &sub_ll, height)
			closest := Screen_Coordinate {
				support.clamp_nan(sub_screen.x, x0, x1),
				support.clamp_nan(sub_screen.y, y0, y1),
			}
			if hit, hits := sample_globe(&sight, closest); hits {
				append(&vectors, hit)
				for edge_pt in ([4]Screen_Coordinate{{x0, closest.y}, {x1, closest.y}, {closest.x, y0}, {closest.x, y1}}) {
					if v, edge_hits := sample_globe(&sight, edge_pt); edge_hits {
						append(&vectors, v)
					} else {
						limb := bisect_limb(&sight, closest, edge_pt, hit)
						append(&vectors, limb)
						// Keep the midpoint so the sphere's bulge between
						// center and limb constrains the target zoom.
						mid := hit + limb
						if linalg.length2(mid) > 1e-12 {
							append(&vectors, glam.d_vec3_normalize(mid))
						}
					}
				}
			}
		}
	}

	if len(vectors) < 2 {
		return {}, 0.0, false
	}

	size := view_size(view)
	d := 0.5 * f64(size.height) / support.tan(view_perspective_fov(view) / 2.0)
	view_center_ := view_center(view, .Unwrapped)
	view_center_vec := vertical_perspective_projection_surface_vector(&view_center_)
	radius_px := view_globe_radius(view)
	max_arc := support.min_num(BOX_MAX_GROUND_REACH * d / radius_px, f64(math.PI) / 2.0)

	// Pull horizon-grazing points at high zoom inside `BOX_MAX_GROUND_REACH * d`.
	for &v in vectors {
		angle := support.atan2(linalg.length(linalg.cross(view_center_vec, v)), linalg.dot(view_center_vec, v))
		if angle > max_arc && angle > 1e-9 {
			t := max_arc / angle
			sin_a := math.sin(angle)
			v = glam.d_vec3_normalize(
				view_center_vec * (math.sin((1.0 - t) * angle) / sin_a) + v * (math.sin(t * angle) / sin_a),
			)
		}
	}

	target_center, span := middle_on_globe(vectors[:], view_bearing_rad(view)) or_return
	if !(span.x > 0.0 || span.y > 0.0) {
		return {}, 0.0, false
	}
	sin_b, cos_b := support.sin_cos(view_bearing_rad(view))

	// Express the 3D sphere vectors in the target center's local frame (matching
	// `vertical_perspective_projection_globe_view_projection_matrix`). For unit
	// vectors, `v · up - 1 = -0.5 * |v - up|²`, exact at all zoom levels.
	target_right, target_forward, target_up := globe_camera_basis(&target_center, -sin_b, cos_b)
	radius_scale := radius_px * (1.0 + height / VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS)
	relative := make([dynamic][3]f64, 0, len(vectors))
	defer delete(relative)
	for v in vectors {
		delta := v - target_up
		append(
			&relative,
			[3]f64 {
				linalg.dot(delta, target_right) * radius_scale,
				linalg.dot(delta, target_forward) * radius_scale,
				-0.5 * linalg.length2(delta) * radius_scale,
			},
		)
	}

	sin_p, cos_p := support.sin_cos(view_pitch(view))
	sin_psi, cos_psi := support.sin_cos(view_roll(view) - view_north_orientation_angle(view))
	fit_scale := perspective_box_scale(relative[:], half[0], half[1], d, sin_p, cos_p, sin_psi, cos_psi) or_return
	target_zoom := view_projection_zoom_for_apparent(
		&view_params(view).projection,
		view_apparent_zoom(view) + Apparent_Zoom(support.log2(fit_scale)),
		target_center.lat,
	)
	return view_lat_lng_near_center(view, &target_center), f64(target_zoom), true
}

// The place in the middle of `places` on the unit sphere, and the size in
// radians of the box around them that it is the middle of: on the map that
// draws each place at its distance and direction from their mean, the box
// with its sides along and across `bearing`. `ok` is false where the places
// have no mean, as two opposite ones.
@(private = "file")
middle_on_globe :: proc(places: [][3]f64, bearing: f64) -> (middle: mln_style.Lat_Lng, size: [2]f64, ok: bool) {
	sum := [3]f64{}
	for v in places {
		sum += v
	}
	if linalg.length2(sum) < 1e-12 {
		return {}, {}, false
	}
	mean := vertical_perspective_projection_surface_vector_to_lat_lng(glam.d_vec3_normalize(sum)) or_return
	sin_b, cos_b := support.sin_cos(bearing)
	right, forward, up := globe_camera_basis(&mean, -sin_b, cos_b)
	// `atan2` on the tangent projection, so that spans of most of the planet
	// don't fold past 90 degrees and tiny ones stay exact.
	min_, max_: [2]f64 = math.INF_F64, math.NEG_INF_F64
	for place in places {
		delta := place - up
		across := [2]f64{linalg.dot(delta, right), linalg.dot(delta, forward)}
		sin := linalg.length(across)
		point := across * (support.atan2(sin, linalg.dot(up, place)) / sin) if sin > 0.0 else across
		min_, max_ = glam.d_vec2_min(min_, point), glam.d_vec2_max(max_, point)
	}
	center := (min_ + max_) * 0.5
	angle := linalg.length(center)
	place := up
	if angle > 0.0 {
		toward := (right * center.x + forward * center.y) / angle
		sin_angle, cos_angle := support.sin_cos(angle)
		place = glam.d_vec3_normalize(up * cos_angle + toward * sin_angle)
	}
	middle = vertical_perspective_projection_surface_vector_to_lat_lng(place) or_return
	return middle, max_ - min_, true
}

// Camera-aligned `(right, forward, up)` orthonormal basis on the unit sphere
// at `center`, matching `vertical_perspective_projection_globe_view_projection_matrix`.
@(private = "file")
globe_camera_basis :: proc(center: ^mln_style.Lat_Lng, sin_a, cos_a: f64) -> (right, forward, up: [3]f64) {
	lat := mln_style.deg2rad(center^.lat)
	lng := mln_style.deg2rad(center^.lon)
	sin_lat, cos_lat := support.sin_cos(lat)
	sin_lng, cos_lng := support.sin_cos(lng)
	east := [3]f64{cos_lng, 0.0, -sin_lng}
	north := [3]f64{-sin_lng * sin_lat, cos_lat, -cos_lng * sin_lat}
	up = vertical_perspective_projection_surface_vector(center)
	return east * cos_a + north * sin_a, north * cos_a - east * sin_a, up
}
