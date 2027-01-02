package mln_engine

import "core:math"
import "core:math/linalg"
import "core:slice"
import mln_style "mln:style"
import "mln:support"
import glam "mln:third_party/glam"

// The parameters of a tile cover, borrowing the view they cover.
Tile_Cover_Parameters :: struct {
	view:                  ^View, // Borrowed: valid while the cover is computed.
	// How many zoom levels a tile's zoom may be from the one its size on
	// screen calls for before the cover picks it another: 0 gives every
	// tile the zoom its size on screen calls for, and infinity gives every
	// tile the nominal zoom.
	zoom_tolerance:        f64,
	// The zoom the source loads at the center of the view, shifted for its
	// tile size and not yet clamped to its zoom range; the tiles' level of
	// detail falls off from it.
	requested_zoom:        Maybe(f64),
	// Whether the source rounds zooms to whole tiles, as raster sources do,
	// instead of flooring them.
	round_zoom:            bool,
	// The highest the source's content may reach above the ground, in
	// meters, such as its largest `symbol-height-offset`. On the globe,
	// tiles under content this high stay while the content is in view.
	max_content_elevation: f64,
	// Whether the content draws past its tiles' edges, as circles, lines
	// and labels do. Mercator's cover then holds the tiles that only touch
	// the view, as their content can reach into it.
	content_overflows:     bool,
}

// Parameters for `view`, with the defaults for the other fields.
@(private)
tile_cover_parameters_make :: proc(view: ^View) -> Tile_Cover_Parameters {
	return {view = view, zoom_tolerance = DEFAULT_ZOOM_TOLERANCE, content_overflows = true}
}

// The zoom level of the tiles, `size` pixels wide, that cover a view at
// `zoom`: the nearest level if `round_zoom`, else the level below.
@(private, require_results)
covering_zoom_level :: proc(zoom: f64, round_zoom: bool, size: u16) -> i32 {
	level := zoom + support.log2(mln_style.TILE_SIZE_D / f64(size))
	return support.saturating_cast(i32, support.round(level) if round_zoom else support.floor(level))
}

// A quadtree node visited during view tile cover traversal.
@(private = "file")
Node :: struct {
	zoom:          u8,
	x:             u32,
	y:             u32,
	wrap:          i16,
	fully_visible: bool,
}

// A cover space has a projection's geometry for the shared quadtree traversal,
// `run_tile_cover`, which calls it through the proc groups
// `cover_space_<proc>`; `$Volume` is its culling volume of a tile:
// - `push_roots` seeds `stack` with the root nodes to traverse.
// - `overlaps_valid`: whether `node` overlaps the projection's valid domain;
//   true by default.
// - `tile_volume` builds the culling volume for `node` given its ground
//   elevation range.
// - `test_visible`: quick frustum (and horizon on the globe) visibility test.
// - `test_visible_precise`: precise visibility test for leaf tiles that are
//   not `fully_visible`.
// - `desired_zoom`: desired unrounded zoom level for `node` according to
//   `tile_zoom`.
// - `leaf_wrap_and_distance`: final `(wrap, sqr_dist_to_center)` for an
//   accepted leaf tile.

// Planar (Mercator and registered flat projections) cover space.
@(private = "file")
Planar_Space :: struct {
	num_tiles:             f64,
	camera:                [3]f64,
	frustum:               Frustum,
	center:                [3]f64,
	min_content:           f64,
	max_content_elevation: f64,
	allowance:             [2]f64,
	edge:                  [3]f64,
	// How far a tile's volume reaches toward the sun's side, for the tiles whose
	// shadows alone fall into the view.
	shadow:                [3]f64,
	wraps:                 bool,
	home:                  f64,
	valid:                 mln_style.World_Box,
}

@(private = "file")
planar_space_make :: proc(
	state: ^Tile_Cover_Parameters,
	z: u8,
	fov_degrees: f64,
	pitch_degrees: f64,
) -> (
	space: Planar_Space,
	distance_z: f64,
	distance_to_center_3d: f64,
	ok: bool,
) {
	view := state.view
	num_tiles := support.powi(f64(2.0), i32(z))
	world_size_ := world_size(view_scale(view))
	// The camera, in units of the world's width; it is above the center,
	// which over terrain is at its altitude.
	camera := view_free_camera_options(view).position.? or_return
	// x and y in tiles of zoom `z`, z in meters, as the boxes are.
	inverse := view_inverse_projection_matrix(view)
	frustum := frustum_from_inv_proj_matrix_metres(&inverse, world_size_, f64(z))

	center_world := view_center_world(view)
	meters_per_world := view_meters_per_pixel(view) * world_size_
	center := [3]f64{center_world.x, center_world.y, view_center_altitude(view) / meters_per_world}
	distance_z = abs(center.z - camera.z)
	distance_to_center_3d = support.hypot(support.hypot(center.x - camera.x, center.y - camera.y), distance_z)

	// A tile reaches from its ground (extended down by any below-ground
	// content) to the content standing on it. Where its ground isn't known,
	// near the horizon it reaches up to the tallest feature a tile might hold,
	// so a building near the camera is kept while its roof is on screen.
	min_content := support.min_num(view_params(view).min_content_elevation, 0.0)
	culling_elevation := elevation_for_tile_culling(
		pitch_degrees,
		fov_degrees,
		view_center_altitude(view),
		state.max_content_elevation,
	)
	allowance := [2]f64 {
		support.min_num(support.min_num(view_center_altitude(view), 0.0) + min_content, culling_elevation),
		support.max_num(state.max_content_elevation, culling_elevation),
	}

	// A tile that touches the view's edge is in it when its content
	// overflows. The frustum's planes land only to within a tiny fraction of
	// a pixel, so a touching tile grows by a sixteenth of one to reach them.
	edge_xy := num_tiles / world_size_ / 16.0 if state.content_overflows else 0.0
	wraps := mln_style.world_mapping_wraps(view_world(view))
	home := support.floor(center_world.x) if wraps else 0.0
	valid := mln_style.world_mapping_valid_world_box(view_world(view))

	space = Planar_Space {
		num_tiles             = num_tiles,
		camera                = camera,
		frustum               = frustum,
		center                = center,
		min_content           = min_content,
		max_content_elevation = state.max_content_elevation,
		allowance             = allowance,
		edge                  = {edge_xy, edge_xy, 0.0},
		wraps                 = wraps,
		home                  = home,
		valid                 = valid,
	}
	return space, distance_z, distance_to_center_3d, true
}

// impl(CoverSpace)
@(private)
planar_space_push_roots :: proc(self: ^Planar_Space, stack: ^[dynamic]Node) {
	// In a world that wraps, the cover reaches three copies of the world to
	// both sides of the one the center is in, as far as tile IDs reach.
	push_root :: proc(self: ^Planar_Space, stack: ^[dynamic]Node, offset: i16) {
		wrap := self.home + f64(offset)
		if wrap >= f64(min(i16)) && wrap <= f64(max(i16)) {
			append(stack, Node{zoom = 0, x = 0, y = 0, wrap = support.saturating_cast(i16, wrap)})
		}
	}
	if self.wraps {
		for i in i16(1) ..= 3 {
			push_root(self, stack, -i)
			push_root(self, stack, i)
		}
	}
	push_root(self, stack, 0)
}

// impl(CoverSpace)
@(private)
planar_space_overlaps_valid :: proc(self: ^Planar_Space, node: Node) -> bool {
	return mln_style.world_box_overlaps_tile(self.valid, node.zoom, node.x, node.y)
}

// impl(CoverSpace)
@(private)
planar_space_tile_volume :: proc(
	self: ^Planar_Space,
	node: Node,
	_tile: mln_style.Canonical_Tile_ID,
	range: Maybe([2]f64),
) -> Bounding_Volumes_Aabb {
	elevations := self.allowance
	if known, ok := range.?; ok {
		// The tallest content may stand above sea level even where
		// the ground is lower. Anything below the ground is hidden.
		elevations = {known[0] + self.min_content, support.max_num(known[1], 0.0) + self.max_content_elevation}
	}
	side := self.num_tiles / support.powi(f64(2.0), i32(node.zoom))
	corner := [3]f64{f64(node.wrap) * self.num_tiles + f64(node.x) * side, f64(node.y) * side, elevations[0]}
	return {
		min = corner - self.edge + linalg.min(self.shadow, 0.0),
		max = [3]f64{corner.x + side, corner.y + side, elevations[1]} + self.edge + linalg.max(self.shadow, 0.0),
	}
}

// impl(CoverSpace)
@(private)
planar_space_test_visible :: proc(self: ^Planar_Space, volume: ^Bounding_Volumes_Aabb) -> Intersection_Result {
	return frustum_intersects(&self.frustum, volume)
}

// impl(CoverSpace)
@(private)
planar_space_test_visible_precise :: proc(self: ^Planar_Space, volume: ^Bounding_Volumes_Aabb) -> bool {
	return frustum_intersects_precise(&self.frustum, volume, true) != .Separate
}

// impl(CoverSpace)
@(private)
planar_space_desired_zoom :: proc(
	self: ^Planar_Space,
	node: Node,
	_tile: mln_style.Canonical_Tile_ID,
	tile_zoom: ^Tile_Zoom_Function,
) -> f64 {
	side := self.num_tiles / support.powi(f64(2.0), i32(node.zoom))
	x := f64(node.wrap) * self.num_tiles + f64(node.x) * side
	y := f64(node.y) * side
	// A tile's detail goes by its ground footprint.
	ground := Bounding_Volumes_Aabb {
		min = {x, y, 0.0},
		max = {x + side, y + side, 0.0},
	}
	distance := (bounding_volumes_aabb_distance_xyz(&ground, self.camera * self.num_tiles) / self.num_tiles).xy
	return tile_zoom_function_zoom_for(tile_zoom, linalg.length(distance))
}

// impl(CoverSpace)
@(private)
planar_space_leaf_wrap_and_distance :: proc(
	self: ^Planar_Space,
	node: Node,
	_tile: mln_style.Canonical_Tile_ID,
) -> (
	wrap: i16,
	sqr_dist: f64,
) {
	// Deliberately compares the leaf's own `(x, y)` (at its own zoom)
	// against `center * num_tiles` (at the nominal zoom): changing this
	// mixed-zoom draw order alters semi-transparent terrain skirt blending
	// (such as `static/terrain/skirts-auto`) where the coarser tile must
	// draw before the finer neighbor.
	dx := f64(node.wrap) * self.num_tiles + f64(node.x) + 0.5 - self.center.x * self.num_tiles
	dy := f64(node.y) + 0.5 - self.center.y * self.num_tiles
	return node.wrap, dx * dx + dy * dy
}

// The globe tile cover space. Tiles are tested against the camera frustum in
// unit-sphere space with a convex bounding volume each, and against the horizon
// plane, so the far side of the planet loads nothing.

// A tile's bounding volume in unit-sphere space: a box at zoom 0 and 1,
// a wedge with up to eight corners after.
@(private = "file")
Globe_Convex_Volume :: struct {
	points:      [8][3]f64,
	point_count: int,
	planes:      [6][4]f64,
}

@(private = "file")
globe_convex_volume_add_point :: proc(self: ^Globe_Convex_Volume, point: [3]f64) {
	assert(self.point_count < len(self.points))
	self.points[self.point_count] = point
	self.point_count += 1
}

// Borrowed: valid while `self` is and until a point is added.
@(private = "file")
globe_convex_volume_points :: proc(self: ^Globe_Convex_Volume) -> [][3]f64 {
	return self.points[:self.point_count]
}

@(private = "file")
Globe_Globe_Volume :: struct {
	volume:        Globe_Convex_Volume,
	raised_limits: Maybe(Globe_Globe_Volume_Raised_Limits),
}

// What bounds the visible tiles: a frustum and a horizon plane.
@(private = "file")
Globe_Globe_Volume_Raised_Limits :: struct {
	frustum: Frustum,
	horizon: [4]f64,
}

@(private = "file")
globe_passes :: proc(plane: ^[4]f64, point: ^[3]f64) -> bool {
	return linalg.dot(plane^, [4]f64{point.x, point.y, point.z, 1.0}) >= 0.0
}

// How many of `points` `globe_passes` has on `plane`'s side.
@(private = "file")
globe_count_passing :: proc(plane: ^[4]f64, points: [][3]f64) -> int {
	passed := 0
	for &point in points {
		if globe_passes(plane, &point) {
			passed += 1
		}
	}
	return passed
}

@(private = "file")
globe_intersects_frustum :: proc(volume: ^Globe_Convex_Volume, frustum: ^Frustum) -> Intersection_Result {
	fully_inside := true
	for &plane in &frustum.planes {
		passed := globe_count_passing(&plane, globe_convex_volume_points(volume))
		if passed == 0 {
			return .Separate
		}
		if passed < volume.point_count {
			fully_inside = false
		}
	}
	if fully_inside {
		return .Contains
	}
	for &plane in volume.planes {
		passed := globe_count_passing(&plane, frustum.points[:])
		if passed == 0 {
			return .Separate
		}
	}
	return .Intersects
}

// The edge-cross-edge separating axes that `globe_intersects_frustum` skips,
// matching `frustum_intersects_precise` on Mercator.
@(private = "file")
globe_intersects_frustum_edges :: proc(volume: ^Globe_Convex_Volume, frustum: ^Frustum) -> bool {
	p := &frustum.points
	frustum_edges := [6][3]f64{p[2] - p[3], p[0] - p[3], p[4] - p[0], p[5] - p[1], p[6] - p[2], p[7] - p[3]}
	n_up := volume.planes[0].xyz
	n_north := volume.planes[2].xyz
	n_east := volume.planes[4].xyz
	n_west := volume.planes[5].xyz
	volume_edges := [5][3]f64 {
		linalg.cross(n_up, n_north),
		linalg.cross(n_up, n_east),
		linalg.cross(n_up, n_west),
		linalg.cross(n_north, n_east),
		linalg.cross(n_north, n_west),
	}
	for v_edge in volume_edges {
		for f_edge in frustum_edges {
			axis := linalg.cross(v_edge, f_edge)
			if linalg.length2(axis) <= 1e-24 {
				continue
			}
			v_min, v_max := globe_axis_min_max(axis, globe_convex_volume_points(volume))
			f_min, f_max := globe_axis_min_max(axis, p[:])
			if f_max < v_min || f_min > v_max {
				return false
			}
		}
	}
	return true
}

@(private = "file")
globe_intersects_plane :: proc(volume: ^Globe_Convex_Volume, plane: ^[4]f64) -> Intersection_Result {
	positive := globe_count_passing(plane, globe_convex_volume_points(volume))
	if positive == volume.point_count {
		return .Contains
	}
	if positive == 0 {
		return .Separate
	}
	return .Intersects
}

@(private = "file")
globe_is_tile_visible :: proc(frustum: ^Frustum, volume: ^Globe_Convex_Volume, plane: ^[4]f64) -> Intersection_Result {
	frustum_test := globe_intersects_frustum(volume, frustum)
	if frustum_test == .Separate {
		return frustum_test
	}
	plane_test := globe_intersects_plane(volume, plane)
	if plane_test == .Separate {
		return .Separate
	}
	if frustum_test == .Contains && plane_test == .Contains {
		return .Contains
	}
	return .Intersects
}

@(private = "file")
globe_three_plane_intersection :: proc(p0, p1, p2: [4]f64) -> [3]f64 {
	n0, n1, n2 := p0.xyz, p1.xyz, p2.xyz
	det := linalg.dot(n0, linalg.cross(n1, n2))
	if det == 0.0 {
		return {}
	}
	return (linalg.cross(n1, n2) * -p0.w - linalg.cross(n2, n0) * p1.w - linalg.cross(n0, n1) * p2.w) / det
}

@(private = "file")
globe_aabb_volume :: proc(min_: [3]f64, max_: [3]f64) -> Globe_Convex_Volume {
	volume: Globe_Convex_Volume
	for i in 0 ..< 8 {
		globe_convex_volume_add_point(
			&volume,
			{max_.x if i & 1 != 0 else min_.x, max_.y if i & 2 != 0 else min_.y, max_.z if i & 4 != 0 else min_.z},
		)
	}
	volume.planes = {
		{-1.0, 0.0, 0.0, max_.x},
		{1.0, 0.0, 0.0, -min_.x},
		{0.0, -1.0, 0.0, max_.y},
		{0.0, 1.0, 0.0, -min_.y},
		{0.0, 0.0, -1.0, max_.z},
		{0.0, 0.0, 1.0, -min_.z},
	}
	return volume
}

@(private = "file")
globe_axis_min_max :: proc(axis: [3]f64, points: [][3]f64) -> (min_: f64, max_: f64) {
	min_ = math.INF_F64
	max_ = math.NEG_INF_F64
	for point in points {
		dot := linalg.dot(axis, point)
		min_ = support.min_num(min_, dot)
		max_ = support.max_num(max_, dot)
	}
	return min_, max_
}

@(private = "file")
globe_to_sphere :: proc(x: f64, y: f64, tile: mln_style.Canonical_Tile_ID) -> [3]f64 {
	point := [2]f64{x, y}
	return vertical_perspective_projection_tile_coordinates_to_sphere(&point, Unwrapped_Tile_ID{0, tile})
}

// The volume of `tile` from `min_elevation` to `max_elevation`, in
// meters above the sphere's surface.
@(private = "file")
globe_tile_bounding_volume :: proc(
	tile: mln_style.Canonical_Tile_ID,
	min_elevation: f64,
	max_elevation: f64,
) -> Globe_Convex_Volume {
	// Distances from the planet's center in a world where the surface is
	// at 1.
	min_radius := min_elevation / VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS + 1.0
	max_radius := max_elevation / VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS + 1.0
	if tile.z == 0 {
		return globe_aabb_volume(-max_radius, max_radius)
	}
	if tile.z == 1 {
		// X is 1 at lng 90E, Y is 1 at the north pole, Z is 1 at null
		// island.
		return globe_aabb_volume(
			{-max_radius if tile.x == 0 else 0.0, 0.0 if tile.y == 0 else -max_radius, -max_radius},
			{0.0 if tile.x == 0 else max_radius, max_radius if tile.y == 0 else 0.0, max_radius},
		)
	}
	extent := f64(mln_style.EXTENT)
	corners := [4][3]f64 {
		globe_to_sphere(0.0, 0.0, tile),
		globe_to_sphere(extent, 0.0, tile),
		globe_to_sphere(extent, extent, tile),
		globe_to_sphere(0.0, extent, tile),
	}
	// Corners at both radii, a pole if the tile touches one, the center,
	// and the bulging edge midpoint.
	extremes: [11][3]f64
	extreme_count := 0
	for corner in corners {
		extremes[extreme_count] = corner * max_radius
		extreme_count += 1
	}
	if max_radius != min_radius {
		for corner in corners {
			extremes[extreme_count] = corner * min_radius
			extreme_count += 1
		}
	}
	tiles := globe_tiles_per_side(tile)
	last_row := u32(tiles - 1)
	if tile.y == 0 {
		extremes[extreme_count] = {0, 1, 0}
		extreme_count += 1
	}
	if tile.y == last_row {
		extremes[extreme_count] = {0, -1, 0}
		extreme_count += 1
	}

	// The up/down axis is the tile center; north/south is orthogonal to
	// it; the east and west planes follow the tile's meridian edges and
	// are not parallel, so the volume is a wedge rather than a box.
	center := globe_to_sphere(extent / 2.0, extent / 2.0, tile)
	center_east := glam.d_vec3_normalize(linalg.cross([3]f64{0, 1, 0}, center))
	north := glam.d_vec3_normalize(linalg.cross(center, center_east))
	axis_east := glam.d_vec3_normalize(linalg.cross(corners[2], corners[1]))
	axis_west := glam.d_vec3_normalize(linalg.cross(corners[0], corners[3]))

	extremes[extreme_count] = center * max_radius
	extreme_count += 1
	// The edge midpoint that bulges away from the center: the north edge
	// in the south hemisphere, the south edge in the north.
	if u64(tile.y) >= tiles / 2 {
		extremes[extreme_count] = globe_to_sphere(extent / 2.0, 0.0, tile) * max_radius
	} else {
		extremes[extreme_count] = globe_to_sphere(extent / 2.0, extent, tile) * max_radius
	}
	extreme_count += 1
	extreme_span := extremes[:extreme_count]

	up_min, up_max := globe_axis_min_max(center, extreme_span)
	north_min, north_max := globe_axis_min_max(north, extreme_span)
	plane_up := [4]f64{-center.x, -center.y, -center.z, up_max}
	plane_down := [4]f64{center.x, center.y, center.z, -up_min}
	plane_north := [4]f64{-north.x, -north.y, -north.z, north_max}
	plane_south := [4]f64{north.x, north.y, north.z, -north_min}
	plane_east := [4]f64{axis_east.x, axis_east.y, axis_east.z, 0.0}
	plane_west := [4]f64{axis_west.x, axis_west.y, axis_west.z, 0.0}

	volume: Globe_Convex_Volume
	if tile.y == 0 {
		globe_convex_volume_add_point(&volume, globe_three_plane_intersection(plane_west, plane_east, plane_up))
		globe_convex_volume_add_point(&volume, globe_three_plane_intersection(plane_west, plane_east, plane_down))
	} else {
		globe_convex_volume_add_point(&volume, globe_three_plane_intersection(plane_north, plane_east, plane_up))
		globe_convex_volume_add_point(&volume, globe_three_plane_intersection(plane_north, plane_east, plane_down))
		globe_convex_volume_add_point(&volume, globe_three_plane_intersection(plane_north, plane_west, plane_up))
		globe_convex_volume_add_point(&volume, globe_three_plane_intersection(plane_north, plane_west, plane_down))
	}
	if tile.y == last_row {
		globe_convex_volume_add_point(&volume, globe_three_plane_intersection(plane_west, plane_east, plane_up))
		globe_convex_volume_add_point(&volume, globe_three_plane_intersection(plane_west, plane_east, plane_down))
	} else {
		globe_convex_volume_add_point(&volume, globe_three_plane_intersection(plane_south, plane_east, plane_up))
		globe_convex_volume_add_point(&volume, globe_three_plane_intersection(plane_south, plane_east, plane_down))
		globe_convex_volume_add_point(&volume, globe_three_plane_intersection(plane_south, plane_west, plane_up))
		globe_convex_volume_add_point(&volume, globe_three_plane_intersection(plane_south, plane_west, plane_down))
	}
	volume.planes = {plane_up, plane_down, plane_north, plane_south, plane_east, plane_west}
	return volume
}

// How many tiles span the world at `tile`'s zoom.
@(private = "file")
globe_tiles_per_side :: proc(tile: mln_style.Canonical_Tile_ID) -> u64 {
	return u64(1) << (u32(tile.z) & 63) // A source's zoom can be past the bits.
}

// Distances below are in a world of size 1, to the nearer tile edge.
@(private = "file")
globe_distance_to_tile_simple :: proc(point: f64, tile: f64, tile_size: f64) -> f64 {
	delta := point - tile
	return -delta if delta < 0.0 else support.max_num(0.0, delta - tile_size)
}

// The cosine of the latitude closest to the equator inside `tile`, where
// the Mercator tile spans the most arc on the unit sphere. Monotonically
// non-increasing down the quadtree.
@(private = "file")
globe_tile_max_cos_lat :: proc(tile: mln_style.Canonical_Tile_ID) -> f64 {
	scale := 1.0 / f64(globe_tiles_per_side(tile))
	y_north := f64(tile.y) * scale
	y_south := f64(u64(tile.y) + 1) * scale
	y_eq := support.clamp_nan(0.5, y_north, y_south)
	return 1.0 / support.cosh(math.PI * (1.0 - 2.0 * y_eq))
}

// The point on `tile`'s unit-sphere patch nearest to the camera direction
// `camera_dir` (a unit vector from the planet's center toward the camera).
@(private = "file")
globe_nearest_point_on_tile_sphere :: proc(tile: mln_style.Canonical_Tile_ID, camera_dir: [3]f64) -> [3]f64 {
	scale := 1.0 / f64(globe_tiles_per_side(tile))
	cam_lon := support.atan2(camera_dir.x, camera_dir.z)
	lon := cam_lon
	if tile.z != 0 {
		lon_west := f64(tile.x) * scale * 2.0 * math.PI - math.PI
		lon_half := scale * math.PI
		lon_mid := lon_west + lon_half
		delta := support.rem_euclid(cam_lon - lon_mid, 2.0 * math.PI)
		if delta > math.PI {
			delta -= 2.0 * math.PI
		}
		lon = lon_mid + support.clamp_nan(delta, -lon_half, lon_half)
	}

	y_north := f64(tile.y) * scale
	y_south := f64(u64(tile.y) + 1) * scale
	lat_north := support.atan(support.sinh(math.PI * (1.0 - 2.0 * y_north)))
	lat_south := support.atan(support.sinh(math.PI * (1.0 - 2.0 * y_south)))

	cam_sin_lat := support.clamp_nan(camera_dir.y, -1.0, 1.0)
	cam_cos_lat := linalg.length(camera_dir.xz)
	cos_dlon := math.cos(lon - cam_lon)
	lat: f64
	if cos_dlon > 0.0 {
		lat = support.clamp_nan(support.atan2(cam_sin_lat, cam_cos_lat * cos_dlon), lat_south, lat_north)
	} else {
		sin_south, cos_south := support.sin_cos(lat_south)
		sin_north, cos_north := support.sin_cos(lat_north)
		dot_south := sin_south * cam_sin_lat + cos_south * cam_cos_lat * cos_dlon
		dot_north := sin_north * cam_sin_lat + cos_north * cam_cos_lat * cos_dlon
		lat = lat_north if dot_north >= dot_south else lat_south
	}
	sin_lat, cos_lat := support.sin_cos(lat)
	sin_lon, cos_lon := support.sin_cos(lon)
	return {sin_lon * cos_lat, sin_lat, cos_lon * cos_lat}
}

// The wrap that keeps a tile loaded while the view crosses the
// antimeridian.
@(private = "file")
globe_wrap_for :: proc(center_x: f64, tile: mln_style.Canonical_Tile_ID) -> i16 {
	scale := f64(globe_tiles_per_side(tile))
	tile_size := 1.0 / scale
	tile_x := f64(tile.x) / scale
	current := globe_distance_to_tile_simple(center_x, tile_x, tile_size)
	left := globe_distance_to_tile_simple(center_x, tile_x - 1.0, tile_size)
	right := globe_distance_to_tile_simple(center_x, tile_x + 1.0, tile_size)
	smallest := support.min_num(support.min_num(current, left), right)
	if smallest == right {
		return 1
	}
	if smallest == left {
		return -1
	}
	return 0
}

// Both the horizon plane and the far plane assume ground at sea level. A
// point raised to radius `r` (in planet radii) stays in view up to
// `acos(1/r)` past the sea-level horizon and `sqrt(r^2 - 1)` farther away,
// so for a tile whose ground and content reach `elevation` meters both
// move back by as much.
@(private = "file")
globe_culling_limits :: proc(
	frustum: ^Frustum,
	horizon: [4]f64,
	normal_length: f64,
	camera: [3]f64,
	elevation: f64,
) -> (
	culling_frustum: Frustum,
	culling_horizon: [4]f64,
) {
	if elevation <= 0.0 || normal_length <= 0.0 {
		return frustum^, horizon
	}
	shell_radius := 1.0 + elevation / VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS
	horizon_cos := support.clamp_nan(-horizon.w / normal_length, -1.0, 1.0)
	shell_cos := math.cos(support.acos(horizon_cos) + support.acos(1.0 / shell_radius))
	culling_horizon = {horizon.x, horizon.y, horizon.z, -shell_cos * normal_length}
	return frustum_with_far_plane_pushed(frustum, math.sqrt(shell_radius * shell_radius - 1.0), camera),
		culling_horizon
}

@(private = "file")
Globe_Globe_Space :: struct {
	frustum:               Frustum,
	horizon:               [4]f64,
	normal_length:         f64,
	flat_limits:           Globe_Globe_Volume_Raised_Limits,
	camera:                [3]f64,
	camera_dir:            [3]f64,
	center_unit:           [3]f64,
	center_radius:         f64,
	equator_shift:         f64,
	latitude_weight:       f64,
	uses_wraps:            bool,
	center_world:          f64,
	first_copy_center_x:   f64,
	min_cos_incidence:     f64,
	min_content:           f64,
	max_content_elevation: f64,
	allowance:             [2]f64,
}

@(private = "file")
globe_globe_space_make :: proc(
	state: ^Tile_Cover_Parameters,
	fov_degrees: f64,
	pitch_degrees: f64,
	has_terrain: bool,
) -> (
	space: Globe_Globe_Space,
	distance_z: f64,
	distance_to_center_3d: f64,
	ok: bool,
) {
	LOCAL_SPAN :: f64(1.0) / f64(256.0)
	WIDE_SPAN :: f64(1.0) / f64(64.0)

	view := state.view
	projection := view_projection_data(view, unwrapped_tile_id_make(0, 0, 0))
	inverse := glam.d_mat4_try_inverse(projection.main_matrix) or_return
	// The globe matrix has no Mercator y flip, which reverses the winding
	// the plane normals come from. The far plane stops at the horizon, so
	// the frustum's corners bound the visible cap and not the space behind
	// the planet.
	horizon := projection.clipping_plane
	frustum := frustum_from_inv_proj_matrix(&inverse, 1.0, 0.0, true, horizon)
	normal_length := linalg.length(horizon.xyz)
	camera := view_globe_camera_position(view)
	camera_length := linalg.length(camera)
	if !support.is_finite(camera_length) || camera_length <= 0.0 {
		return {}, 0.0, 0.0, false
	}
	camera_dir := camera / camera_length
	flat_limits: Globe_Globe_Volume_Raised_Limits
	flat_limits.frustum, flat_limits.horizon = globe_culling_limits(
		&frustum,
		horizon,
		normal_length,
		camera,
		state.max_content_elevation,
	)

	center_lat_lng := view_center(view, .Unwrapped)
	equator_shift := view_projection_zoom_delta_for_latitudes(&view_params(view).projection, center_lat_lng.lat, 0.0)
	// At the center's scale, what fraction of the planet's circumference
	// fits along the viewport's longer side? This stays fixed during a
	// pan. Use one latitude scale for local views and blend into each
	// tile's own scale over two doublings of the span.
	size := view_size(view)
	span := f64(max(size.width, size.height)) / (2.0 * math.PI * view_globe_radius(view))
	latitude_weight := support.clamp_nan((span - LOCAL_SPAN) / (WIDE_SPAN - LOCAL_SPAN), 0.0, 1.0)
	center_unit := vertical_perspective_projection_surface_vector(&center_lat_lng)
	// Over terrain, the center at its altitude, where the camera stands
	// it on the ground. Without terrain the ground is at sea level, as
	// Mercator's cover measures it.
	center_altitude := view_center_altitude(view) if has_terrain else 0.0
	center_radius := 1.0 + center_altitude / VERTICAL_PERSPECTIVE_PROJECTION_GLOBE_RADIUS_METERS
	center_to_camera := camera - center_unit * center_radius
	distance_to_center_3d = linalg.length(center_to_camera)
	center_cos_pitch :=
		support.clamp_nan(linalg.dot(center_unit, center_to_camera) / distance_to_center_3d, 0.0, 1.0) if distance_to_center_3d > 0.0 else 1.0
	distance_z = distance_to_center_3d * center_cos_pitch

	// Wraps follow the center only while blending into Mercator, whose
	// flat projection places tiles by wrap; on the full globe every tile
	// stays at wrap 0.
	uses_wraps := camera_view_projection_transition(view) < 1.0
	center_world_x := mln_style.world_mapping_world_from_lat_lng(view_world(view), &center_lat_lng).x
	center_world := support.floor(center_world_x)
	first_copy_center_x := center_world_x - center_world

	min_cos_incidence := math.cos(mln_style.deg2rad(MAX_MERCATOR_HORIZON_ANGLE_DEGREES))
	culling_elevation := elevation_for_tile_culling(
		pitch_degrees,
		fov_degrees,
		center_altitude,
		state.max_content_elevation,
	)
	min_content := view_params(view).min_content_elevation
	allowance := [2]f64 {
		support.min_num(support.min_num(center_altitude, 0.0) + min_content, culling_elevation),
		support.max_num(state.max_content_elevation, culling_elevation),
	}

	space = Globe_Globe_Space {
		frustum               = frustum,
		horizon               = horizon,
		normal_length         = normal_length,
		flat_limits           = flat_limits,
		camera                = camera,
		camera_dir            = camera_dir,
		center_unit           = center_unit,
		center_radius         = center_radius,
		equator_shift         = equator_shift,
		latitude_weight       = latitude_weight,
		uses_wraps            = uses_wraps,
		center_world          = center_world,
		first_copy_center_x   = first_copy_center_x,
		min_cos_incidence     = min_cos_incidence,
		min_content           = min_content,
		max_content_elevation = state.max_content_elevation,
		allowance             = allowance,
	}
	return space, distance_z, distance_to_center_3d, true
}

// impl(CoverSpace)
@(private)
globe_globe_space_push_roots :: proc(self: ^Globe_Globe_Space, stack: ^[dynamic]Node) {
	append(stack, Node{zoom = 0, x = 0, y = 0, wrap = 0})
}

// impl(CoverSpace)
@(private)
globe_globe_space_overlaps_valid :: proc(self: ^Globe_Globe_Space, node: Node) -> bool {
	return true
}

// impl(CoverSpace)
@(private)
globe_globe_space_tile_volume :: proc(
	self: ^Globe_Globe_Space,
	_node: Node,
	tile: mln_style.Canonical_Tile_ID,
	range: Maybe([2]f64),
) -> Globe_Globe_Volume {
	// A volume reaches up to the content on its highest ground, and
	// to the allowance, and so to sea level, at least: the horizon
	// plane is the sea-level sphere's, which ground wholly below sea
	// level under a camera near the surface can lie behind.
	elevations := self.allowance
	known, ok := range.?
	if ok {
		elevations = {
			known[0] + self.min_content,
			support.max_num(known[1] + self.max_content_elevation, self.allowance[1]),
		}
	}
	volume := globe_tile_bounding_volume(tile, elevations[0], elevations[1])
	raised_limits: Maybe(Globe_Globe_Volume_Raised_Limits)
	if ok {
		limits: Globe_Globe_Volume_Raised_Limits
		limits.frustum, limits.horizon = globe_culling_limits(
			&self.frustum,
			self.horizon,
			self.normal_length,
			self.camera,
			support.max_num(known[1], 0.0) + self.max_content_elevation,
		)
		raised_limits = limits
	}
	return {volume = volume, raised_limits = raised_limits}
}

// impl(CoverSpace)
@(private)
globe_globe_space_test_visible :: proc(self: ^Globe_Globe_Space, volume: ^Globe_Globe_Volume) -> Intersection_Result {
	// The content stands on the ground, as high as that reaches.
	limits := &volume.raised_limits.? or_else &self.flat_limits
	return globe_is_tile_visible(&limits.frustum, &volume.volume, &limits.horizon)
}

// impl(CoverSpace)
@(private)
globe_globe_space_test_visible_precise :: proc(self: ^Globe_Globe_Space, volume: ^Globe_Globe_Volume) -> bool {
	limits := &volume.raised_limits.? or_else &self.flat_limits
	return globe_intersects_frustum_edges(&volume.volume, &limits.frustum)
}

// impl(CoverSpace)
@(private)
globe_globe_space_desired_zoom :: proc(
	self: ^Globe_Globe_Space,
	_node: Node,
	tile: mln_style.Canonical_Tile_ID,
	tile_zoom: ^Tile_Zoom_Function,
) -> f64 {
	nearest := globe_nearest_point_on_tile_sphere(tile, self.camera_dir)
	to_camera := self.camera - nearest * self.center_radius
	dist_3d := linalg.length(to_camera)
	cos_incidence :=
		support.clamp_nan(linalg.dot(nearest, to_camera) / dist_3d, self.min_cos_incidence, 1.0) if dist_3d > 0.0 else 1.0
	latitude_offset := f64(0.0)
	if self.latitude_weight != 0.0 {
		// Undoing the camera's latitude shift can leave an exact
		// zoom boundary a few ulps below the split on some frames.
		ZOOM_EPSILON :: f64(1e-12)
		latitude_offset =
			(support.log2(globe_tile_max_cos_lat(tile)) + self.equator_shift + ZOOM_EPSILON) * self.latitude_weight
	}
	return tile_zoom_function_zoom_for_sphere(tile_zoom, dist_3d, cos_incidence, latitude_offset)
}

// impl(CoverSpace)
@(private)
globe_globe_space_leaf_wrap_and_distance :: proc(
	self: ^Globe_Globe_Space,
	_node: Node,
	tile: mln_style.Canonical_Tile_ID,
) -> (
	wrap: i16,
	sqr_dist: f64,
) {
	if self.uses_wraps {
		wrap = support.saturating_cast(i16, f64(globe_wrap_for(self.first_copy_center_x, tile)) + self.center_world)
	}
	// Nearest the view's center on the sphere first: `1 - dot`
	// equals half the squared chord distance and stays exact across
	// a row around a pole, where `center_unit` is `(0, ±1, 0)`.
	extent := f64(mln_style.EXTENT)
	tile_center := globe_to_sphere(extent / 2.0, extent / 2.0, tile)
	return wrap, 1.0 - linalg.dot(tile_center, self.center_unit)
}

// Every tile of zoom `z`, the ones behind the planet too, under the ids the
// globe's `tile_store_tile_cover` gives the visible ones: the same wraps, and
// the same overscaled zoom for `zoom_range` and `overscaled_z`. Returns memory
// from `allocator`.
@(private)
globe_level_cover :: proc(
	state: ^Tile_Cover_Parameters,
	z: u8,
	zoom_range: mln_style.Range(u8),
	overscaled_z: Maybe(u8),
	allocator := context.allocator,
) -> [dynamic]Overscaled_Tile_ID {
	uses_wraps := camera_view_projection_transition(state.view) < 1.0
	center_lat_lng := view_center(state.view, .Unwrapped)
	center := mln_style.world_mapping_world_from_lat_lng(view_world(state.view), &center_lat_lng)
	center_world := support.floor(center.x)
	first_copy_center_x := center.x - center_world
	overscaled_zoom := max(overscaled_z.? or_else z, zoom_range.max) if z == zoom_range.max else z
	tiles_per_side := u32(1) << (u32(z) & 31) // A source's zoom can be past the bits.
	result := make([dynamic]Overscaled_Tile_ID, 0, int(tiles_per_side * tiles_per_side), allocator)
	for y in 0 ..< tiles_per_side {
		for x in 0 ..< tiles_per_side {
			canonical := mln_style.Canonical_Tile_ID {
				z = z,
				x = x,
				y = y,
			}
			wrap := i16(0)
			if uses_wraps {
				wrap = support.saturating_cast(i16, f64(globe_wrap_for(first_copy_center_x, canonical)) + center_world)
			}
			append(&result, overscaled_tile_id_make(overscaled_zoom, wrap, canonical))
		}
	}
	return result
}

// A tile of a cover and its squared distance to the center.
@(private = "file")
Run_Tile_Cover_Tile :: struct {
	id:       Overscaled_Tile_ID,
	sqr_dist: f64,
}

// Shared quadtree traversal for planar and globe view covers. `Volume` is the
// culling volume of the cover space `S`; nil `ranges` are flat ground. Returns
// memory from `allocator`.
@(private = "file")
run_tile_cover :: proc(
	space: ^$S,
	$Volume: typeid,
	state: ^Tile_Cover_Parameters,
	zoom_range: mln_style.Range(u8),
	overscaled_z: Maybe(u8),
	ranges: ^Elevation_Ranges,
	tile_zoom: ^Tile_Zoom_Function,
	allocator := context.allocator,
) -> []Overscaled_Tile_ID {
	max_zoom := zoom_range.max
	min_zoom := zoom_range.min
	// A tile at the source's finest zoom holds the same data whatever zoom it
	// is laid out for, so it keeps the map's overscaled zoom when requested.
	overscaled_zoom := max(overscaled_z.? or_else max_zoom, max_zoom)

	stack := make([dynamic]Node, 0, 128, context.temp_allocator)
	found := make([dynamic]Run_Tile_Cover_Tile, 0, 64, context.temp_allocator)
	cover_space_push_roots(space, &stack)

	for len(stack) > 0 {
		node := pop(&stack)
		if !cover_space_overlaps_valid(space, node) {
			continue
		}
		// Not `canonical_tile_id_make`, whose asserts a source's zoom past 32
		// under a level camera would reach.
		tile := mln_style.Canonical_Tile_ID {
			z = node.zoom,
			x = node.x,
			y = node.y,
		}
		volume: Volume
		partly_visible := false
		if !node.fully_visible {
			range: Maybe([2]f64)
			if ranges != nil {
				if low, high, known := elevation_ranges_culling_range(ranges, tile); known {
					range = [2]f64{low, high}
				}
			}
			volume = cover_space_tile_volume(space, node, tile, range)
			switch cover_space_test_visible(space, &volume) {
			case .Separate:
				continue
			case .Contains:
				node.fully_visible = true
			case .Intersects:
				partly_visible = true
			}
		}

		desired_zoom := cover_space_desired_zoom(space, node, tile, tile_zoom)
		desired_z := support.round(desired_zoom) if state.round_zoom else support.floor(desired_zoom)
		target_zoom := support.saturating_cast(u8, support.clamp_nan(desired_z, 0.0, f64(max_zoom)))

		if node.zoom < target_zoom {
			for i in u32(0) ..< 4 {
				append(
					&stack,
					Node {
						zoom = node.zoom + 1,
						x = (node.x << 1) + (i % 2),
						y = (node.y << 1) + (i >> 1),
						wrap = node.wrap,
						fully_visible = node.fully_visible,
					},
				)
			}
			continue
		}
		// Too coarse for the source, which has no tile to show there.
		if node.zoom < min_zoom {
			continue
		}
		// The precise test culls the few boxes/wedges the quick one lets through.
		if partly_visible && !cover_space_test_visible_precise(space, &volume) {
			continue
		}
		wrap, sqr_dist := cover_space_leaf_wrap_and_distance(space, node, tile)
		tile_overscaled_z := overscaled_zoom if node.zoom == max_zoom else node.zoom
		append(&found, Run_Tile_Cover_Tile{overscaled_tile_id_make(tile_overscaled_z, wrap, tile), sqr_dist})
	}

	sort_by_distance(found[:], proc(tile: ^Run_Tile_Cover_Tile) -> f64 {return tile.sqr_dist})
	result := make([dynamic]Overscaled_Tile_ID, 0, len(found), allocator)
	for tile in found {
		append(&result, tile.id)
	}
	return result[:]
}

// Nil `ranges` are flat ground. Returns memory from `allocator`.
@(private = "file")
view_tile_cover :: proc(
	state: ^Tile_Cover_Parameters,
	z: u8,
	zoom_range: mln_style.Range(u8),
	overscaled_z: Maybe(u8),
	ranges: ^Elevation_Ranges,
	allocator := context.allocator,
) -> []Overscaled_Tile_ID {
	if zoom_range.min > zoom_range.max {
		return nil
	}
	view := state.view
	transform_zoom := view_zoom(view)
	requested_center_zoom := state.requested_zoom.? or_else transform_zoom + (f64(z) - support.floor(transform_zoom))
	fov_degrees := math.to_degrees(view_fov(view))
	pitch, _ := view_upright_pitch_and_roll(view)
	pitch_degrees := math.to_degrees(pitch)
	// When `max_zoom == 0`, every tile clamps to zoom 0 regardless of LOD, so
	// skip the quadrature in `tile_zoom_function_make`.
	tolerance := math.INF_F64 if zoom_range.max == 0 else state.zoom_tolerance

	if view_is_globe(view) {
		space, distance_z, distance_to_center_3d, ok := globe_globe_space_make(
			state,
			fov_degrees,
			pitch_degrees,
			ranges != nil,
		)
		if !ok {
			return nil
		}
		tile_zoom := tile_zoom_function_make(
			fov_degrees,
			tolerance,
			requested_center_zoom,
			distance_z,
			distance_to_center_3d,
		)
		return run_tile_cover(
			&space,
			Globe_Globe_Volume,
			state,
			zoom_range,
			overscaled_z,
			ranges,
			&tile_zoom,
			allocator,
		)
	}
	space, distance_z, distance_to_center_3d, ok := planar_space_make(state, z, fov_degrees, pitch_degrees)
	if !ok {
		return nil
	}
	tile_zoom := tile_zoom_function_make(
		fov_degrees,
		tolerance,
		requested_center_zoom,
		distance_z,
		distance_to_center_3d,
	)
	return run_tile_cover(
		&space,
		Bounding_Volumes_Aabb,
		state,
		zoom_range,
		overscaled_z,
		ranges,
		&tile_zoom,
		allocator,
	)
}

// The tiles that cover the view and those on the sun's side of it whose
// shadows reach in, nearest the center first; `displacement` is where a shadow
// falls per meter of height. Adds to `extra` the ones that only the sun sees,
// sorted. Each tile keeps the camera's level of detail. Nil `ranges` are flat
// ground. Returns memory from `allocator`.
@(private)
shadow_tile_cover :: proc(
	state: ^Tile_Cover_Parameters,
	z: u8,
	zoom_range: mln_style.Range(u8),
	overscaled_z: Maybe(u8),
	ranges: ^Elevation_Ranges,
	displacement: [2]f64,
	extra: ^[dynamic]Unwrapped_Tile_ID,
	allocator := context.allocator,
) -> []Overscaled_Tile_ID {
	if zoom_range.min > zoom_range.max {
		return nil
	}
	view := state.view
	fov_degrees := math.to_degrees(view_fov(view))
	pitch, _ := view_upright_pitch_and_roll(view)
	space, distance_z, distance_to_center_3d, ok := planar_space_make(state, z, fov_degrees, math.to_degrees(pitch))
	if !ok {
		return nil
	}
	transform_zoom := view_zoom(view)
	tile_zoom := tile_zoom_function_make(
		fov_degrees,
		state.zoom_tolerance,
		state.requested_zoom.? or_else transform_zoom + (f64(z) - support.floor(transform_zoom)),
		distance_z,
		distance_to_center_3d,
	)
	// The limit bounds what tall content and a low sun load. The heights seen so
	// far are only a lower bound while tiles on the sun's side are still to
	// load, so the floor holds after low buildings did.
	size := view_size(view)
	limit := 0.5 * f64(max(size.width, size.height))
	height := support.max_num(state.max_content_elevation, 64.0)
	reach := glam.d_vec2_clamp_length_max(displacement * (height / view_meters_per_pixel(view)), limit)
	reach *= space.num_tiles / world_size(view_scale(view))
	space.shadow = {reach.x, reach.y, 0.0}
	tiles := run_tile_cover(
		&space,
		Bounding_Volumes_Aabb,
		state,
		zoom_range,
		overscaled_z,
		ranges,
		&tile_zoom,
		allocator,
	)
	space.shadow = {}
	for id in tiles {
		tile := id.canonical
		node := Node {
			zoom = tile.z,
			x    = tile.x,
			y    = tile.y,
			wrap = id.wrap,
		}
		range: Maybe([2]f64)
		if ranges != nil {
			if low, high, known := elevation_ranges_culling_range(ranges, tile); known {
				range = [2]f64{low, high}
			}
		}
		volume := cover_space_tile_volume(&space, node, tile, range)
		if cover_space_test_visible(&space, &volume) == .Separate ||
		   !cover_space_test_visible_precise(&space, &volume) {
			append(extra, overscaled_tile_id_to_unwrapped(id))
		}
	}
	support.sort_unstable_by_cmp(extra[:], unwrapped_tile_id_cmp)
	return tiles
}

// The world copy offsets (`Unwrapped_Tile_ID.wrap`) of the root tile `0/0/0`
// visible in `view`, nearest the center first.
//
// On the full globe and in non-wrapping worlds there is at most one copy
// (`[0]`); on a globe blending into Mercator it follows the center's world
// copy. Returns empty when the view is invalid or shows none of the valid
// world square. Returns memory from `allocator`.
@(require_results)
visible_world_copies :: proc(view: ^View, allocator := context.allocator) -> [dynamic]i16 {
	if !view_is_valid(view) || view_inverse_projection_matrix(view) == {} {
		return make([dynamic]i16, allocator)
	}
	state := tile_cover_parameters_make(view)
	state.content_overflows = false
	fov_degrees := math.to_degrees(view_fov(view))
	pitch, _ := view_upright_pitch_and_roll(view)
	pitch_degrees := math.to_degrees(pitch)
	if view_is_globe(view) {
		space, _, _, ok := globe_globe_space_make(&state, fov_degrees, pitch_degrees, false)
		if !ok {
			return make([dynamic]i16, allocator)
		}
		return root_wraps(&space, allocator)
	}
	space, _, _, ok := planar_space_make(&state, 0, fov_degrees, pitch_degrees)
	if !ok {
		return make([dynamic]i16, allocator)
	}
	return root_wraps(&space, allocator)
}

// A world copy's wrap and its squared distance to the center.
@(private = "file")
Root_Wraps_Copy :: struct {
	wrap:     i16,
	sqr_dist: f64,
}

// Returns memory from `allocator`.
@(private = "file")
root_wraps :: proc(space: ^$S, allocator := context.allocator) -> [dynamic]i16 {
	stack := make([dynamic]Node, 0, 128, context.temp_allocator)
	found := make([dynamic]Root_Wraps_Copy, 0, 7, context.temp_allocator)
	cover_space_push_roots(space, &stack)
	for len(stack) > 0 {
		node := pop(&stack)
		if !cover_space_overlaps_valid(space, node) {
			continue
		}
		tile := mln_style.canonical_tile_id_make(node.zoom, node.x, node.y)
		volume := cover_space_tile_volume(space, node, tile, nil)
		switch cover_space_test_visible(space, &volume) {
		case .Separate:
			continue
		case .Intersects:
			if !cover_space_test_visible_precise(space, &volume) {
				continue
			}
		case .Contains:
		}
		wrap, sqr_dist := cover_space_leaf_wrap_and_distance(space, node, tile)
		append(&found, Root_Wraps_Copy{wrap, sqr_dist})
	}
	sort_by_distance(found[:], proc(item: ^Root_Wraps_Copy) -> f64 {return item.sqr_dist})
	result := make([dynamic]i16, 0, len(found), allocator)
	for item in found {
		append(&result, item.wrap)
	}
	return result
}

// The tiles that cover the view of `state`, nearest its center first: on
// the globe, the globe's cover.
//
// `z` is the cover's nominal zoom, the zoom of a tile at the view's
// center, at most `zoom_range.max`. A tile's own zoom, within `zoom_range`,
// is finer or coarser than that where its size on screen calls for a zoom
// more than the tolerance away (`Tile_Cover_Parameters.zoom_tolerance`). A
// tile at the range's maximum takes the overscaled zoom `overscaled_z`, the
// nominal zoom before the clamp, for a source that cuts overscaled tiles;
// nil keeps every tile at its own zoom.
//
// Returns memory from `allocator`.
@(require_results)
tile_store_tile_cover :: proc(
	state: ^Tile_Cover_Parameters,
	z: u8,
	zoom_range: mln_style.Range(u8),
	overscaled_z: Maybe(u8),
	allocator := context.allocator,
) -> []Overscaled_Tile_ID {
	return view_tile_cover(state, z, zoom_range, overscaled_z, nil, allocator)
}

// The cover of a view over terrain, and of every source while terrain
// draws: `tile_store_tile_cover`, with each tile culled by the elevation range
// of its ground in `ranges` and the content standing on it. Returns memory from
// `allocator`.
@(private)
terrain_tile_cover :: proc(
	state: ^Tile_Cover_Parameters,
	z: u8,
	zoom_range: mln_style.Range(u8),
	overscaled_z: Maybe(u8),
	ranges: ^Elevation_Ranges,
	allocator := context.allocator,
) -> []Overscaled_Tile_ID {
	return view_tile_cover(state, z, zoom_range, overscaled_z, ranges, allocator)
}

// Sorts `tiles` nearest first by `sqr_dist`. The sort is stable: equally
// distant tiles keep the order they were found in.
@(private)
sort_by_distance :: proc(tiles: []$T, $sqr_dist: proc(tile: ^T) -> f64) {
	mln_style.sort_by(tiles, proc(a, b: ^T) -> slice.Ordering {
		return support.total_cmp(sqr_dist(a), sqr_dist(b))
	})
}
