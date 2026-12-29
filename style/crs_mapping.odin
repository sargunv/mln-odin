package mln_style

// How geographic coordinates map to and from the world square of a
// registered projection.

import "base:runtime"
import "core:c/libc"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:strings"
import "mln:support"

// How far `forward` may take an inverse from the position it came from, as
// a fraction of the zoom 0 extent, for the inverse to count as that
// position's answer: loose enough for a converter that is only nearly
// invertible, tight enough to refuse an answer from the other side of the
// world.
@(private = "file")
ROUND_TRIP_TOLERANCE :: f64(1e-3)

// How many times the line to the center of the valid world box is halved in
// the search for the last position with an answer: enough to place it within
// a billionth of the line.
@(private = "file")
EDGE_SEARCH_STEPS :: 30

// How many parts a lng/lat box is cut into along each axis when it is
// sampled.
@(private = "file")
BOX_SAMPLE_STEPS :: 16

// How many samples a side of a lng/lat box has, its corners included.
@(private = "file")
BOX_SAMPLE_SIDE :: BOX_SAMPLE_STEPS + 1

// Positions for one call of a converter, in temp memory.
@(private = "file")
Crs_Points :: [dynamic]Crs_Point
@(private = "file")
Coords :: [dynamic]Crs_Lat_Lng
@(private = "file")
Copies :: [dynamic]f64

// A rectangle in the world square, its sides along the axes.
World_Box :: struct {
	min: [2]f64,
	max: [2]f64,
}

// The full `[0, 1] × [0, 1]` world square.
WORLD_BOX_FULL :: World_Box {
	min = {0.0, 0.0},
	max = {1.0, 1.0},
}

// The center point of this box.
@(require_results)
world_box_center :: proc(self: World_Box) -> [2]f64 {
	return {support.midpoint(self.min.x, self.max.x), support.midpoint(self.min.y, self.max.y)}
}

// Whether canonical tile `(zoom, x, y)` overlaps the interior of this box
// (tiles that only touch an edge do not count). Overflow-free up to
// `zoom == 32`.
@(require_results)
world_box_overlaps_tile :: proc(self: World_Box, zoom: u8, x, y: u32) -> bool {
	tiles := support.powi(f64(2.0), i32(zoom))
	min_x := f64(x) / tiles
	max_x := (f64(x) + 1.0) / tiles
	min_y := f64(y) / tiles
	max_y := (f64(y) + 1.0) / tiles
	return max_x > self.min.x && min_x < self.max.x && max_y > self.min.y && min_y < self.max.y
}

// A lng/lat box as places in the world square
// (`world_mapping_lng_lat_box_samples`). Free it with `box_samples_destroy`.
Box_Samples :: struct {
	// The box's samples, row by row from its north-west corner. Owned.
	points: [dynamic][2]f64,
	// How far, in world units, the box's edges stray from the lines
	// between neighboring samples.
	bulge:  f64,
}

// The coordinates of the samples of `bounds`: the grid, row by row from the
// north-west, then the halfway points along its edges: north, south, west and
// east for each step. Returns memory from `allocator`.
@(private, require_results)
box_sample_coords :: proc(bounds: ^Lat_Lng_Bounds, allocator := context.allocator) -> Coords {
	longitude_at :: proc(bounds: ^Lat_Lng_Bounds, step: int) -> f64 {
		if step == BOX_SAMPLE_STEPS {
			return bounds.ne.lon
		}
		west, east := bounds.sw.lon, bounds.ne.lon
		return west + (east - west) * f64(step) / f64(BOX_SAMPLE_STEPS)
	}
	latitude_at :: proc(bounds: ^Lat_Lng_Bounds, step: int) -> f64 {
		if step == BOX_SAMPLE_STEPS {
			return bounds.sw.lat
		}
		north, south := bounds.ne.lat, bounds.sw.lat
		return north + (south - north) * f64(step) / f64(BOX_SAMPLE_STEPS)
	}
	coords := make(Coords, 0, BOX_SAMPLE_SIDE * BOX_SAMPLE_SIDE + 4 * BOX_SAMPLE_STEPS, allocator)
	for row in 0 ..< BOX_SAMPLE_SIDE {
		for column in 0 ..< BOX_SAMPLE_SIDE {
			append(&coords, Crs_Lat_Lng{latitude_at(bounds, row), longitude_at(bounds, column)})
		}
	}
	for step_ in 0 ..< BOX_SAMPLE_STEPS {
		longitude_halfway := support.midpoint(longitude_at(bounds, step_), longitude_at(bounds, step_ + 1))
		latitude_halfway := support.midpoint(latitude_at(bounds, step_), latitude_at(bounds, step_ + 1))
		append(
			&coords,
			Crs_Lat_Lng{bounds.ne.lat, longitude_halfway},
			Crs_Lat_Lng{bounds.sw.lat, longitude_halfway},
			Crs_Lat_Lng{latitude_halfway, bounds.sw.lon},
			Crs_Lat_Lng{latitude_halfway, bounds.ne.lon},
		)
	}
	return coords
}

// The samples whose `box_sample_coords` are at the places `world` in the world
// square. Returns memory from `allocator`; free it with
// `box_samples_destroy`.
@(private, require_results)
box_samples_make :: proc(world: [][2]f64, allocator := context.allocator) -> Box_Samples {
	grid, halfway := slice.split_at(world, BOX_SAMPLE_SIDE * BOX_SAMPLE_SIDE)
	at :: proc(grid: [][2]f64, row, column: int) -> [2]f64 {
		return grid[row * BOX_SAMPLE_SIDE + column]
	}

	bulge := f64(0.0)
	for step_ in 0 ..< BOX_SAMPLE_STEPS {
		north, south, west, east :=
			halfway[4 * step_], halfway[4 * step_ + 1], halfway[4 * step_ + 2], halfway[4 * step_ + 3]
		// Each edge's start, end and middle.
		edges := [4][3][2]f64 {
			{at(grid, 0, step_), at(grid, 0, step_ + 1), north},
			{at(grid, BOX_SAMPLE_STEPS, step_), at(grid, BOX_SAMPLE_STEPS, step_ + 1), south},
			{at(grid, step_, 0), at(grid, step_ + 1, 0), west},
			{at(grid, step_, BOX_SAMPLE_STEPS), at(grid, step_ + 1, BOX_SAMPLE_STEPS), east},
		}
		for edge in edges {
			start, end, middle := edge[0], edge[1], edge[2]
			chord := end - start
			to_middle := middle - start
			chord_length := libc.hypot(chord[0], chord[1])
			distance :=
				abs(linalg.cross(chord, to_middle)) / chord_length if chord_length > 0.0 else libc.hypot(to_middle[0], to_middle[1])
			bulge = support.max_num(bulge, distance)
		}
	}
	return {points = slice.clone_to_dynamic(grid, allocator), bulge = bulge}
}

// The rectangle around the samples, grown by their bulge.
@(require_results)
box_samples_world_box :: proc(self: ^Box_Samples) -> World_Box {
	min_ := [2]f64{math.INF_F64, math.INF_F64}
	max_ := [2]f64{math.NEG_INF_F64, math.NEG_INF_F64}
	for point in self.points {
		min_ = {support.min_num(min_.x, point.x), support.min_num(min_.y, point.y)}
		max_ = {support.max_num(max_.x, point.x), support.max_num(max_.y, point.y)}
	}
	return {min = min_ - self.bulge, max = max_ + self.bulge}
}

// Returns memory from `allocator`; free it with `box_samples_destroy`.
@(require_results)
box_samples_clone :: proc(self: ^Box_Samples, allocator := context.allocator) -> Box_Samples {
	return {points = slice.clone_to_dynamic(self.points[:], allocator), bulge = self.bulge}
}

@(require_results)
box_samples_equal :: proc(a, b: ^Box_Samples) -> bool {
	return slice.equal(a.points[:], b.points[:]) && a.bulge == b.bulge
}

// Frees `points`.
box_samples_destroy :: proc(self: ^Box_Samples) {
	delete(self.points)
	self^ = {}
}

// How geographic coordinates map to and from the world square of a registered
// projection, where tile 0/0/0 spans 0 to 1 on both axes: world x and y are
// the CRS's coordinates from its tile matrix set's origin, over the extent at
// zoom 0, with y growing down.
//
// A place without an answer of its own falls back to the nearest place
// inside `valid_world_box`, then the edge of the answers on the line to its
// center, then the converter's own finite answer.
//
// Refcounted: a `World_Mapping` holds a `^Crs_Mapping`. Crosses threads.
@(private)
Crs_Mapping :: struct {
	using arc:       support.Arc,
	crs:             ^Crs, // Strong.
	valid_world_box: World_Box,
}

// The mapping of `crs`. Takes ownership of one strong reference to `crs`;
// free the result with `crs_mapping_destroy`.
@(private, require_results)
crs_mapping_make :: proc(crs: ^Crs) -> Crs_Mapping {
	return {
		crs = crs,
		valid_world_box = tile_matrix_set_world_box_from_crs_bounds(&crs.tile_matrix_set, crs.valid_bounds),
	}
}

// Writes `CrsMapping { crs: .., valid_world_box: .. }`.
@(private)
crs_mapping_debug_format :: proc(b: ^strings.Builder, self: ^Crs_Mapping) {
	strings.write_string(b, "CrsMapping { crs: ")
	crs_debug_format(b, self.crs)
	strings.write_string(b, ", valid_world_box: WorldBox { min: ")
	write_point :: proc(b: ^strings.Builder, point: [2]f64) {
		strings.write_string(b, "Point { x: ")
		support.write_rust_debug_f64(b, point.x)
		strings.write_string(b, ", y: ")
		support.write_rust_debug_f64(b, point.y)
		strings.write_string(b, " }")
	}
	write_point(b, self.valid_world_box.min)
	strings.write_string(b, ", max: ")
	write_point(b, self.valid_world_box.max)
	strings.write_string(b, " } }")
}

// Releases `crs`.
@(private)
crs_mapping_destroy :: proc(self: ^Crs_Mapping) {
	support.arc_release(self.crs)
}

// Each geographic coordinate in `coords` to its place in the world
// square, into `world`, which is as long: NaN where the projection has
// none.
@(private)
crs_mapping_world_from_lat_lngs :: proc(self: ^Crs_Mapping, coords: []Crs_Lat_Lng, world: [][2]f64) {
	if len(coords) == 0 {
		return
	}
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	points := make(Crs_Points, len(coords), context.temp_allocator)
	slice.fill(points[:], CRS_POINT_INVALID)
	origin, extent := self.crs.tile_matrix_set.origin, self.crs.tile_matrix_set.extent_at_zoom0
	if self.crs.wraps {
		wrapped := make(Coords, 0, len(coords), context.temp_allocator)
		copies := make(Copies, 0, len(coords), context.temp_allocator)
		for coord in coords {
			if crs_lat_lng_is_finite(coord) && (coord.longitude < -180.0 || coord.longitude > 180.0) {
				copy_ := support.div_euclid(coord.longitude + 180.0, 360.0)
				append(&wrapped, Crs_Lat_Lng{coord.latitude, coord.longitude - copy_ * 360.0})
				append(&copies, copy_)
			} else {
				append(&wrapped, coord)
				append(&copies, 0.0)
			}
		}
		crs_converter_forward(self.crs.converter, wrapped[:], points[:])
		for i in 0 ..< min(len(world), len(points)) {
			point := points[i]
			world[i] = {(point.x - origin.x) / extent + copies[i], (origin.y - point.y) / extent}
		}
	} else {
		crs_converter_forward(self.crs.converter, coords, points[:])
		for i in 0 ..< min(len(world), len(points)) {
			point := points[i]
			world[i] = {(point.x - origin.x) / extent, (origin.y - point.y) / extent}
		}
	}
}

// Each place in the world square of `world` to geographic coordinates in
// `coords`, which is as long, with latitude clamped to `[-90, 90]`. A
// place that has no answer of its own takes the nearest one inside
// `valid_world_box`, or else the last one with an answer on the line to
// its center, or else the converter's own finite answer there; NaN where
// there is none of these.
@(private)
crs_mapping_lat_lngs_from_world :: proc(self: ^Crs_Mapping, world: [][2]f64, coords: []Crs_Lat_Lng) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	crs_mapping_own_answers(self, world, coords)
	rest := make([dynamic]int, context.temp_allocator)
	inside := make([dynamic][2]f64, context.temp_allocator)
	min_, max_ := self.valid_world_box.min, self.valid_world_box.max
	for index in 0 ..< min(len(world), len(coords)) {
		point := world[index]
		if !crs_lat_lng_is_finite(coords[index]) {
			append(&rest, index)
			x := point[0] if self.crs.wraps else support.clamp_nan(point[0], min_.x, max_.x)
			y := support.clamp_nan(point[1], min_.y, max_.y)
			append(&inside, [2]f64{x, y})
		}
	}
	fall_back(&rest, &inside, coords, self, crs_mapping_own_answers)
	fall_back(&rest, &inside, coords, self, crs_mapping_answers_toward_center)
	fall_back(&rest, &inside, coords, self, crs_mapping_raw_inverses)
	for &coord in coords {
		coord.latitude = support.clamp_nan(coord.latitude, -90.0, 90.0)
	}
}

// Whether the place `world` in the world square has a location of its
// own, rather than the nearest one that `crs_mapping_lat_lngs_from_world`
// falls back on.
@(private, require_results)
crs_mapping_has_lat_lng :: proc(self: ^Crs_Mapping, world: [2]f64) -> bool {
	coord := [1]Crs_Lat_Lng{CRS_LAT_LNG_INVALID}
	crs_mapping_own_answers(self, {world}, coord[:])
	return crs_lat_lng_is_finite(coord[0]) && abs(coord[0].latitude) <= 90.0
}

// The CRS position of a place in the world square (for `local_x`, `y`).
@(private = "file")
crs_mapping_crs_position :: proc(self: ^Crs_Mapping, world: [2]f64) -> Crs_Point {
	origin, extent := self.crs.tile_matrix_set.origin, self.crs.tile_matrix_set.extent_at_zoom0
	return {origin.x + world[0] * extent, origin.y - world[1] * extent}
}

// Splits a world x coordinate into `(world_copy, local_x)` when the
// projection wraps; otherwise `(0.0, x)`.
@(private = "file")
crs_mapping_split_copy :: proc(self: ^Crs_Mapping, x: f64) -> (copy: f64, local_x: f64) {
	if self.crs.wraps && support.is_finite(x) && !(x >= 0.0 && x <= 1.0) {
		world_copy := support.floor(x)
		return world_copy, x - world_copy
	}
	return 0.0, x
}

// The converter's inverse of each CRS position, `CRS_LAT_LNG_INVALID` where it
// isn't finite.
@(private = "file")
crs_mapping_finite_inverses :: proc(self: ^Crs_Mapping, positions: []Crs_Point, coords: []Crs_Lat_Lng) {
	crs_converter_inverse(self.crs.converter, positions, coords)
	for &coord in coords {
		if !crs_lat_lng_is_finite(coord) {
			coord = CRS_LAT_LNG_INVALID
		}
	}
}

// Raw finite inverses of world points (shifted by their world copy when the CRS
// wraps), without round-trip verification.
@(private = "file")
crs_mapping_raw_inverses :: proc(self: ^Crs_Mapping, world: [][2]f64, coords: []Crs_Lat_Lng) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	positions := make(Crs_Points, 0, len(world), context.temp_allocator)
	copies := make(Copies, 0, len(world), context.temp_allocator)
	for point in world {
		copy_, local_x := crs_mapping_split_copy(self, point[0])
		append(&positions, crs_mapping_crs_position(self, {local_x, point[1]}))
		append(&copies, copy_)
	}
	crs_mapping_finite_inverses(self, positions[:], coords)
	if self.crs.wraps {
		for i in 0 ..< min(len(coords), len(copies)) {
			if crs_lat_lng_is_finite(coords[i]) {
				coords[i].longitude += copies[i] * 360.0
			}
		}
	}
}

// Each place's own answer: the converter's inverse, where `forward` takes it
// back to the place's position within the tolerance; `CRS_LAT_LNG_INVALID`
// elsewhere.
@(private)
crs_mapping_own_answers :: proc(self: ^Crs_Mapping, world: [][2]f64, coords: []Crs_Lat_Lng) {
	if len(world) == 0 {
		return
	}
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	positions := make(Crs_Points, 0, len(world), context.temp_allocator)
	copies := make(Copies, 0, len(world), context.temp_allocator)
	for point in world {
		copy_, local_x := crs_mapping_split_copy(self, point[0])
		append(&positions, crs_mapping_crs_position(self, {local_x, point[1]}))
		append(&copies, copy_)
	}
	crs_mapping_finite_inverses(self, positions[:], coords)
	first: Crs_Lat_Lng
	found := false
	for coord in coords {
		if crs_lat_lng_is_finite(coord) {
			first, found = coord, true
			break
		}
	}
	if !found {
		return
	}
	// A position without an answer sends the first answer in its place,
	// so the converter sees only answers, and its own position becomes
	// `CRS_POINT_INVALID`, so that the comparison fails.
	for i in 0 ..< min(len(coords), len(positions)) {
		if !crs_lat_lng_is_finite(coords[i]) {
			coords[i] = first
			positions[i] = CRS_POINT_INVALID
		}
	}
	back := make(Crs_Points, len(world), context.temp_allocator)
	slice.fill(back[:], CRS_POINT_INVALID)
	crs_converter_forward(self.crs.converter, coords, back[:])
	tolerance := ROUND_TRIP_TOLERANCE * self.crs.tile_matrix_set.extent_at_zoom0
	for i in 0 ..< min(len(coords), len(back)) {
		distance := libc.hypot(back[i].x - positions[i].x, back[i].y - positions[i].y)
		if math.is_nan(distance) || distance > tolerance {
			coords[i] = CRS_LAT_LNG_INVALID
		} else if self.crs.wraps {
			coords[i].longitude += copies[i] * 360.0
		}
	}
}

// Each place's answer at the edge of the answers on the line from it to
// the center of `valid_world_box`, found by halving the line: it assumes
// the answers form one stretch from the center outwards. `CRS_LAT_LNG_INVALID`
// where the center has no answer either.
@(private = "file")
crs_mapping_answers_toward_center :: proc(self: ^Crs_Mapping, world: [][2]f64, coords: []Crs_Lat_Lng) {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	along_at :: proc(self: ^Crs_Mapping, center, point: [2]f64, fraction: f64) -> [2]f64 {
		cx, cy := center[0], center[1]
		copy_, local_x := crs_mapping_split_copy(self, point[0])
		return {copy_ + cx + (local_x - cx) * fraction, cy + (point[1] - cy) * fraction}
	}
	center := world_box_center(self.valid_world_box)
	answered := make([]f64, len(world), context.temp_allocator)
	unanswered := make([]f64, len(world), context.temp_allocator)
	slice.fill(unanswered, 1.0)
	along := make([][2]f64, len(world), context.temp_allocator)
	for _ in 0 ..< EDGE_SEARCH_STEPS {
		for &place, i in along {
			place = along_at(self, center, world[i], support.midpoint(answered[i], unanswered[i]))
		}
		crs_mapping_own_answers(self, along, coords)
		for i in 0 ..< min(len(coords), len(along)) {
			fraction := support.midpoint(answered[i], unanswered[i])
			if crs_lat_lng_is_finite(coords[i]) {
				answered[i] = fraction
			} else {
				unanswered[i] = fraction
			}
		}
	}
	for &place, i in along {
		place = along_at(self, center, world[i], answered[i])
	}
	crs_mapping_own_answers(self, along, coords)
}

// Answers the positions of `coords` that `rest` names, by index, with
// `answer` of their places `inside` the valid world box, in one batch, and
// leaves in `rest` and `inside` those still without an answer. `rest` and
// `inside` are replaced by arrays on their own allocators.
@(private = "file")
fall_back :: proc(
	rest: ^[dynamic]int,
	inside: ^[dynamic][2]f64,
	coords: []Crs_Lat_Lng,
	mapping: ^Crs_Mapping,
	$answer: proc(mapping: ^Crs_Mapping, inside: [][2]f64, found: []Crs_Lat_Lng),
) {
	if len(rest) == 0 {
		return
	}
	found := make([]Crs_Lat_Lng, len(rest), context.temp_allocator)
	slice.fill(found, CRS_LAT_LNG_INVALID)
	answer(mapping, inside[:], found)
	still := make([dynamic]int, rest.allocator)
	still_inside := make([dynamic][2]f64, inside.allocator)
	for index, i in rest {
		if crs_lat_lng_is_finite(found[i]) {
			coords[index] = found[i]
		} else {
			append(&still, index)
			append(&still_inside, inside[i])
		}
	}
	delete(rest^)
	delete(inside^)
	rest^, inside^ = still, still_inside
}
