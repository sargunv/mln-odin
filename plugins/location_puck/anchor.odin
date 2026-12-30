package mln_plugins_location_puck

// Where a geographic position is in a view: its anchors, one in each world copy
// that what draws around it can reach the view from, and where a point around
// one shows on the screen.

import "core:math"
import "core:math/linalg"
import "core:slice"
import mln_plugin "mln:plugin_sdk"
import "mln:support"

@(private)
EXTENT :: f64(8192.0)
@(private = "file")
TILE_SIZE :: f64(512.0)

// Where a geographic position is in a view, in one world copy: in the tile
// at the view's integer zoom that holds it there.
@(private)
Anchor :: struct {
	// The tile, in the world copy.
	tile:                 mln_plugin.Draw_Tile_Id,
	// The position, in the tile's units from its top left corner.
	point:                [2]f64,
	// The height of the ground under the position, in meters.
	height:               f64,
	// The tile units that a logical pixel spans at the position.
	pixels_to_tile_units: f64,
	// The radians on the unit globe that a logical pixel spans in this tile.
	globe_extrude_scale:  f64,
	// The tile-unit vector that a meter east spans at the position.
	east:                 [2]f64,
	// The tile-unit vector that a meter north spans at the position.
	north:                [2]f64,
	// How far the position is from the camera, in pixels.
	distance:             f64,
}

// The anchors of `at` in `view`, standing on the ground whose height, in
// meters, `height(tile, point, data)` gives. Returns memory from `allocator`;
// free it with `delete`.
@(private, require_results)
anchors :: proc(
	view: ^mln_plugin.View,
	at: mln_plugin.Lat_Lng,
	height: proc(tile: mln_plugin.Draw_Tile_Id, point: [2]f64, data: $D) -> f64,
	data: D,
	allocator := context.allocator,
) -> []Anchor {
	info := mln_plugin.view_info(view)
	zoom := u32(info.integer_zoom)
	tiles := f64(u32(1) << zoom)
	pixels_to_tile_units := EXTENT / (TILE_SIZE * support.exp2(info.zoom - f64(zoom)))

	// A world copy, and the position in it.
	Copy :: struct {
		wrap:   i32,
		px, py: f64,
	}
	copies := make([dynamic]Copy, context.temp_allocator)
	if info.is_globe {
		if near, near_err := mln_plugin.view_lat_lng_near_center(view, at); near_err == nil {
			if wx, wy, err := mln_plugin.view_world_from_lat_lng(view, near); err == nil {
				append(&copies, Copy{support.saturating_cast(i32, support.floor(wx)), wx - support.floor(wx), wy})
			}
		}
	} else if info.world_wraps {
		if px, py, err := mln_plugin.view_world_from_lat_lng(view, mln_plugin.lat_lng_wrapped(at)); err == nil {
			wraps, wraps_err := mln_plugin.view_world_copies(view, context.temp_allocator)
			first_wrap, last_wrap, any_wraps := slice.min_max(wraps)
			if wraps_err == nil && any_wraps {
				for wrap in i32(first_wrap) - 1 ..= i32(last_wrap) + 1 {
					append(&copies, Copy{wrap, px, py})
				}
			}
		}
	} else if wx, wy, err := mln_plugin.view_world_from_lat_lng(view, at); err == nil {
		if support.is_finite(wx) && support.is_finite(wy) {
			append(&copies, Copy{0, wx, wy})
		}
	}

	last := support.saturating_cast(u32, tiles) - 1
	// The east and north of the first copy that shows, which all share.
	cached_frame: Maybe([2][2]f64)
	result := make([dynamic]Anchor, 0, len(copies), allocator)
	for copy_ in copies {
		x, y := copy_.px * tiles, copy_.py * tiles
		cx := min(support.saturating_cast(u32, x), last)
		cy := min(support.saturating_cast(u32, support.max_num(y, 0.0)), last)
		tile_id := mln_plugin.tile_id_unwrapped(copy_.wrap, zoom, cx, cy)
		tile := mln_plugin.Draw_Tile_Id(tile_id)
		point := [2]f64{(x - f64(cx)) * EXTENT, (y - f64(cy)) * EXTENT}
		h := height(tile, point, data)
		drawn := mln_plugin.view_project_tile_point(view, tile, point[0], point[1], h) or_continue
		distance := drawn.signed_distance_from_camera
		if !support.is_finite(distance) || distance <= 0.0 || drawn.occluded {
			continue
		}
		frame, has_frame := cached_frame.?
		if !has_frame {
			frame = ground_axes(view, at, tile_id, point, tiles)
			cached_frame = frame
		}
		append(
			&result,
			Anchor {
				tile = tile,
				point = point,
				height = h,
				pixels_to_tile_units = pixels_to_tile_units *
				mln_plugin.view_map_aligned_scale_at(view, tile_id, point[0], point[1]),
				globe_extrude_scale = f64(mln_plugin.view_globe_extrude_scale(view, tile_id)) if info.is_globe else 0.0,
				east = frame[0],
				north = frame[1],
				distance = distance,
			},
		)
	}
	return result[:]
}

// The tile-unit vectors that a meter east and a meter north span at `point` of
// `tile`, where `at` is, in a view `tiles` tiles wide.
@(private = "file", require_results)
ground_axes :: proc(
	view: ^mln_plugin.View,
	at: mln_plugin.Lat_Lng,
	tile: mln_plugin.Tile_Id,
	point: [2]f64,
	tiles: f64,
) -> [2][2]f64 {
	ground_frame, err := mln_plugin.view_tile_ground_frame(view, tile, point[0], point[1])
	if frame, ok := ground_frame.?; err == nil && ok {
		east := ([2]f64)(frame.east)
		north := ([2]f64)(frame.north)
		footprint := linalg.cross(east, north)
		lengths := support.hypot(east[0], east[1]) * support.hypot(north[0], north[1])
		if abs(footprint) > lengths * 1e-6 {
			return {east, north}
		}
	}
	// Where north is undefined (e.g. exactly at a pole), keep
	// screen-up north and the scalar ground scale so the dot and
	// accuracy circle still draw.
	m_per_world := mln_plugin.view_ground_meters_per_world_unit_at(view, at)
	per_meter := tiles * EXTENT / m_per_world if m_per_world > 0.0 && m_per_world < math.INF_F64 else 0.0
	return {{per_meter, 0.0}, {0.0, -per_meter}}
}

// `point`, in the units of `tile`, `height` meters up, where it draws on
// `view`'s screen, in logical pixels from its top left; `ok` is false where the
// globe hides it or it is behind the camera.
@(private, require_results)
to_screen :: proc(
	view: ^mln_plugin.View,
	tile: mln_plugin.Draw_Tile_Id,
	point: [2]f64,
	height: f64,
) -> (
	screen: mln_plugin.Screen_Point,
	ok: bool,
) {
	at, err := mln_plugin.view_project_tile_point(view, tile, point[0], point[1], height)
	if err != nil || at.occluded || at.signed_distance_from_camera <= 0.0 {
		return {}, false
	}
	info := mln_plugin.view_info(view)
	return {(at.clip_x + 1.0) * f64(info.width) * 0.5, (1.0 - at.clip_y) * f64(info.height) * 0.5}, true
}
