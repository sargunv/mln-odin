package mln_engine

import "core:c/libc"
import mln_style "mln:style"
import "mln:support"

@(private)
Tile_Coordinate_Point :: [2]f64

// Has floating point x/y coordinates. Used for computing the tiles that
// need to be visible in the viewport.
Tile_Coordinate :: struct {
	p: Tile_Coordinate_Point,
	z: f64,
}

@(require_results)
tile_coordinate_from_lat_lng :: proc(
	zoom: f64,
	lat_lng: ^mln_style.Lat_Lng,
	world: ^mln_style.World_Mapping,
) -> Tile_Coordinate {
	scale := libc.exp2(zoom)
	p := mln_style.world_mapping_world_from_lat_lng(world, lat_lng)
	return Tile_Coordinate{p = p * scale, z = zoom}
}

@(private, require_results)
tile_coordinate_zoom_to :: proc(self: ^Tile_Coordinate, zoom: f64) -> Tile_Coordinate {
	scale_diff := libc.exp2(zoom - self.z)
	return Tile_Coordinate{p = self.p * scale_diff, z = zoom}
}

@(require_results)
tile_coordinate_to_geometry_coordinate :: proc(tile_id: Unwrapped_Tile_ID, point: ^Tile_Coordinate_Point) -> [2]i16 {
	scale := libc.exp2(f64(tile_id.canonical.z))
	coordinate := Tile_Coordinate {
		p = point^,
		z = 0.0,
	}
	zoomed := tile_coordinate_zoom_to(&coordinate, f64(tile_id.canonical.z))
	// Truncates toward zero and saturates to the `i16` range.
	return {
		support.saturating_cast(
			i16,
			(zoomed.p.x - f64(tile_id.canonical.x) - f64(tile_id.wrap) * scale) * f64(mln_style.EXTENT),
		),
		support.saturating_cast(i16, (zoomed.p.y - f64(tile_id.canonical.y)) * f64(mln_style.EXTENT)),
	}
}
