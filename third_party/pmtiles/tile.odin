package mln_third_party_pmtiles

import fast_hilbert "mln:third_party/fast_hilbert"

// The pre-computed sizes of the tile pyramid for each zoom level.
// The size at zoom level `z` (array index) is equal to the number of tiles before that zoom level.
//
// ```
// size_at_level: u64 = 0
// for z in 0 ..< len(PYRAMID_SIZE_BY_ZOOM) {
// 	assert(PYRAMID_SIZE_BY_ZOOM[z] == size_at_level)
// 	// add number of tiles at this zoom level
// 	size_at_level += u64(1) << (2 * uint(z))
// }
// ```
PYRAMID_SIZE_BY_ZOOM :: [32]u64 {
	0, //  0
	1, //  1
	5, //  2
	21, //  3
	85, //  4
	341, //  5
	1365, //  6
	5461, //  7
	21845, //  8
	87381, //  9
	349525, // 10
	1398101, // 11
	5592405, // 12
	22369621, // 13
	89478485, // 14
	357913941, // 15
	1431655765, // 16
	5726623061, // 17
	22906492245, // 18
	91625968981, // 19
	366503875925, // 20
	1466015503701, // 21
	5864062014805, // 22
	23456248059221, // 23
	93824992236885, // 24
	375299968947541, // 25
	1501199875790165, // 26
	6004799503160661, // 27
	24019198012642645, // 28
	96076792050570581, // 29
	384307168202282325, // 30
	1537228672809129301, // 31
}

// Maximum valid Tile Zoom level in the `PMTiles` format.
//
// ```
// assert(MAX_ZOOM == 31)
// ```
MAX_ZOOM :: u8(len(PYRAMID_SIZE_BY_ZOOM) - 1)

// Maximum valid Tile ID in the `PMTiles` format.
//
// ```
// assert(MAX_TILE_ID == 6148914691236517204)
// ```
MAX_TILE_ID :: PYRAMID_SIZE_BY_ZOOM[len(PYRAMID_SIZE_BY_ZOOM) - 1] + (u64(1) << (2 * uint(MAX_ZOOM))) - 1

// Represents a tile coordinate in the `PMTiles` format. Make one with
// `tile_coord_make`, which checks it.
Tile_Coord :: struct {
	z: u8,
	x: u32,
	y: u32,
}

// Represents a unique identifier for a tile in the `PMTiles` format.
Tile_Id :: distinct u64

// Create a new coordinate with the given zoom level and tile coordinates, or
// return an error if the values are invalid for the zoom level.
//
// ```
// coord, _ := tile_coord_make(18, 235085, 122323)
// assert(coord.z == 18)
// assert(coord.x == 235085)
// assert(coord.y == 122323)
// _, err := tile_coord_make(32, 1, 3) // Invalid zoom level
// _, is_invalid := err.(Pmt_Error_Invalid_Coordinate)
// assert(is_invalid)
// ```
tile_coord_make :: proc(z: u8, x, y: u32) -> (coord: Tile_Coord, err: Pmt_Error) {
	if z > MAX_ZOOM || x >= (u32(1) << z) || y >= (u32(1) << z) {
		return {}, Pmt_Error_Invalid_Coordinate{z, x, y}
	}
	return {z, x, y}, nil
}

// Create a new `Tile_Id` from the u64 value, or return an error if it is
// greater than `MAX_TILE_ID`.
//
// ```
// id, _ := tile_id_make(0)
// assert(u64(id) == 0)
// _, err := tile_id_make(6148914691236517204)
// assert(err == nil)
// _, err = tile_id_make(6148914691236517205)
// assert(err != nil)
// ```
tile_id_make :: proc(id: u64) -> (tile_id: Tile_Id, err: Pmt_Error) {
	if id <= MAX_TILE_ID {
		return Tile_Id(id), nil
	}
	return 0, Pmt_Error_Invalid_Tile_Id(id)
}

// The coordinate of a valid tile id.
@(require_results)
tile_coord_from_tile_id :: proc(id: Tile_Id) -> Tile_Coord {
	id := u64(id)
	z: u8
	size: u64
	pyramid := PYRAMID_SIZE_BY_ZOOM
	for val, idx in pyramid {
		if id < val {
			// If we never break, it means the id is for the last zoom level.
			// The ID has been verified to be <= MAX_TILE_ID, so this is safe.
			break
		}
		z = u8(idx)
		size = val
	}

	if z == 0 {
		return {}
	}
	// Extract the Hilbert curve index and convert it to tile coordinates
	x, y := fast_hilbert.h2xy(id - size, z)
	return {z, x, y}
}

// The id of a coordinate that `tile_coord_make` accepted (a zoom past
// `MAX_ZOOM` is out of bounds).
@(require_results)
tile_id_from_tile_coord :: proc(coord: Tile_Coord) -> Tile_Id {
	if coord.z == 0 {
		// `fast_hilbert.xy2h` takes no level 0
		return 0
	}
	pyramid := PYRAMID_SIZE_BY_ZOOM
	return Tile_Id(pyramid[coord.z] + fast_hilbert.xy2h(coord.x, coord.y, coord.z))
}
