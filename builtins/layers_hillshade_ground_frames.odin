package mln_builtins

import "core:c/libc"
import mln_style "mln:style"
import "mln:support"

// Per-tile ground coordinate frames for transforming prepared hillshade slopes
// into east/north ground derivatives across map projections.

// The ground's frame at a tile's corners and its vertical scale curvature,
// turning and scaling a hillshade's prepared slopes into the ground's.
@(private)
Hillshade_Ground_Frame :: struct {
	// `[north x, north y, log2_east_stretch, log2_north_stretch]` at the
	// tile's top left, top right, bottom left and bottom right corners.
	corners:     [4][4]f32,
	// Mid-row curvature of `log2(stretch)` along east and north
	// (`center - corner_avg`), weighted by `4 * row_t * (1 - row_t)` in the
	// shader so low-zoom tiles (including `0/0/0`, whose corners share the
	// same high-latitude stretch while the equator lies at `row_t = 0.5`)
	// preserve interior scale variation.
	scale_curve: [2]f32,
}

// North up the square and unit ground stretch (`log2(1) = 0`) at every corner
// of a tile, as `hillshade_ground_frames` gives on an unstretched planar
// ground.
@(private)
HILLSHADE_SQUARE_AXES :: Hillshade_Ground_Frame {
	corners     = {{0.0, -1.0, 0.0, 0.0}, {0.0, -1.0, 0.0, 0.0}, {0.0, -1.0, 0.0, 0.0}, {0.0, -1.0, 0.0, 0.0}},
	scale_curve = {0.0, 0.0},
}

// The ground's frames at the corners of a tile, which turn and scale a
// hillshade's prepared slopes into the ground's, facing east and south:
// `hillshade_ground_frames`.
@(private)
Hillshade_Ground_Frames :: struct {
	// For a light anchored to the map, whose azimuths count from north.
	map_:     Hillshade_Ground_Frame `debug:"map"`,
	// For a light anchored to the viewport, whose azimuths count from up the
	// tile and turn with the bearing: north up the square, and the log2
	// stretch from prepared world-extent meters to ground meters along x and y.
	viewport: Hillshade_Ground_Frame,
}

// The ground's frames at each corner of `tile` and its vertical scale
// curvature, in the units a hillshade's slopes are prepared in: each corner
// holds `[north x, north y, log2_east_stretch, log2_north_stretch]`, where
// `(north x, north y)` is a unit vector in the world square with y down and
// `log2_stretch = log2(world_extent_meters / ground_meters_per_world_unit)`
// along east and north, at top left, top right, bottom left and bottom right.
// The shader blends the direction and log-stretch apart across the tile, adds
// `scale_curve * 4 * row_t * (1 - row_t)` to the log-stretch, and scales the
// projected slopes by `exp2(log_stretch)`.
//
// Interpolating `log2(stretch)` quadratically with the tile center stays
// strictly positive everywhere, matches the tile's corners and center exactly
// (including `0/0/0` on Web Mercator, whose corners are at ±85.051° and whose
// center is on the equator), and reduces low-zoom error on curved projections.
// A corner whose ground the projection has no frame for, and for the map's
// frames a corner on a pole, takes the tile's center's, and a tile with none
// the square's axes.
@(private, require_results)
hillshade_ground_frames :: proc(
	tile: mln_style.Canonical_Tile_ID,
	world: ^mln_style.World_Mapping,
) -> Hillshade_Ground_Frames {
	tiles := support.powi(f64(2.0), i32(tile.z))
	places := [5][2]f64{{0.0, 0.0}, {1.0, 0.0}, {0.0, 1.0}, {1.0, 1.0}, {0.5, 0.5}}
	corner := [2]f64{f64(tile.x), f64(tile.y)}
	for &place in places {
		place = (corner + place) / tiles
	}
	frames: Local_Frames
	for &frame in frames {
		frame = mln_style.Local_Ground_Frame_Unavailable{}
	}
	mln_style.world_mapping_local_ground_frames(world, places[:], frames[:])
	extent := mln_style.world_mapping_world_extent_meters(world)
	return {map_ = build(map_at, &frames, extent), viewport = build(viewport_at, &frames, extent)}
}

// The ground at a tile's top left, top right, bottom left and bottom right
// corners, then at its center.
@(private = "file")
Local_Frames :: [5]mln_style.Local_Ground_Frame

@(private = "file", require_results)
finite_frame :: proc(nx, ny, east_stretch, north_stretch: f64) -> (frame: [4]f32, ok: bool) {
	if !(east_stretch > 0.0 &&
		   support.is_finite(east_stretch) &&
		   north_stretch > 0.0 &&
		   support.is_finite(north_stretch)) {
		return {}, false
	}
	frame = {f32(nx), f32(ny), f32(libc.log2(east_stretch)), f32(libc.log2(north_stretch))}
	if !support.is_finite(frame) {
		return {}, false
	}
	return frame, true
}

@(private = "file", require_results)
map_at :: proc(frames: ^Local_Frames, extent: f64, i: int) -> (axes: [4]f32, ok: bool) {
	frame := mln_style.local_ground_frame_oriented_frame(frames[i]) or_return
	north := libc.hypot(frame.north.x, frame.north.y)
	return finite_frame(
		frame.north.x / north,
		frame.north.y / north,
		libc.hypot(frame.east.x, frame.east.y) * extent,
		north * extent,
	)
}

// A frame maps a meter east and north to world units; its inverse maps a
// step along x and y to meters on the ground.
@(private = "file", require_results)
viewport_at :: proc(frames: ^Local_Frames, extent: f64, i: int) -> (axes: [4]f32, ok: bool) {
	frame := mln_style.local_ground_frame_metric_frame(frames[i]) or_return
	ex, ey := frame.east.x, frame.east.y
	nx, ny := frame.north.x, frame.north.y
	area := abs(ex * ny - nx * ey) * extent
	return finite_frame(0.0, -1.0, area / libc.hypot(ey, ny), area / libc.hypot(ex, nx))
}

// The frame of the tile whose corners and center `at` gives.
@(private = "file", require_results)
build :: proc(
	at: proc(frames: ^Local_Frames, extent: f64, i: int) -> (axes: [4]f32, ok: bool),
	frames: ^Local_Frames,
	extent: f64,
) -> Hillshade_Ground_Frame {
	center, has_center := at(frames, extent, 4)
	square := HILLSHADE_SQUARE_AXES
	fallback := center if has_center else square.corners[0]
	corners: [4][4]f32
	for &corner, i in corners {
		corner = at(frames, extent, i) or_else fallback
	}
	scale_curve: [2]f32
	if has_center {
		avg_east := 0.25 * (corners[0][2] + corners[1][2] + corners[2][2] + corners[3][2])
		avg_north := 0.25 * (corners[0][3] + corners[1][3] + corners[2][3] + corners[3][3])
		scale_curve = {center[2] - avg_east, center[3] - avg_north}
	}
	return {corners = corners, scale_curve = scale_curve}
}
