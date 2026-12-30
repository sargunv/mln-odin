#+test
package mln_facade_tests_integration

// An encoder of vector tiles for the tests.

import "core:strings"
import mln_engine "mln:engine"
import mln_wire "mln:wire"

@(private)
varint :: proc(out: ^[dynamic]u8, value: u64) {
	value := value
	for value >= 0x80 {
		append(out, u8(value) | 0x80)
		value >>= 7
	}
	append(out, u8(value))
}

@(private)
varint_field :: proc(out: ^[dynamic]u8, tag: u64, value: u64) {
	varint(out, tag << 3)
	varint(out, value)
}

@(private)
bytes_field :: proc(out: ^[dynamic]u8, tag: u64, bytes_: []u8) {
	varint(out, (tag << 3) | 2)
	varint(out, u64(len(bytes_)))
	append(out, ..bytes_)
}

@(private, require_results)
zigzag :: proc(value: i32) -> u64 {
	return u64((i64(value) << 1) ~ (i64(value) >> 63))
}

@(private, require_results)
command :: proc(id: u32, count: u32) -> u64 {
	return u64((id & 0x7) | (count << 3))
}

// One MVT tile with a layer "points" of one point feature at the tile's
// center (2048, 2048). Returns memory from `allocator`; free it with
// `mln_engine.response_destroy`.
@(private, require_results)
point_tile :: proc(allocator := context.allocator) -> mln_engine.Response {
	geometry := make([dynamic]u8, context.temp_allocator)
	varint(&geometry, command(1, 1)) // MoveTo(1)
	varint(&geometry, zigzag(2048))
	varint(&geometry, zigzag(2048))

	feature := make([dynamic]u8, context.temp_allocator)
	varint_field(&feature, 1, 1) // id = 1
	varint_field(&feature, 3, 1) // type = POINT
	bytes_field(&feature, 4, geometry[:])

	layer := make([dynamic]u8, context.temp_allocator)
	varint_field(&layer, 15, 2) // version = 2
	bytes_field(&layer, 1, transmute([]u8)string("points"))
	bytes_field(&layer, 2, feature[:])
	varint_field(&layer, 5, 4096) // extent = 4096

	tile := make([dynamic]u8, allocator)
	bytes_field(&tile, 3, layer[:])

	response := mln_engine.response_ok(mln_wire.shared_bytes_create(tile, allocator), allocator)
	response.etag = strings.clone("a", allocator)
	return response
}

// One buffered polygon covering the whole tile in layer "l". Free it with `delete`.
@(private, require_results)
full_tile_with_id :: proc(id: u64) -> [dynamic]u8 {
	// MoveTo(-64, -64); LineTo(+4224, 0), (0, +4224), (-4224, 0); ClosePath
	// (zigzag-encoded deltas).
	return tile_with_features({{id, 3, {9, 127, 127, 26, 8448, 0, 0, 8448, 8447, 0, 15}}})
}

// A feature's id, MVT type and geometry commands.
@(private)
Tile_With_Features_Feature :: struct {
	id:       u64,
	kind:     u64,
	commands: []u64,
}

// Each feature gives its id, MVT type and geometry commands. Free the tile with
// `delete`.
@(private, require_results)
tile_with_features :: proc(features: []Tile_With_Features_Feature) -> [dynamic]u8 {
	layer := make([dynamic]u8)
	defer delete(layer)
	varint_field(&layer, 15, 2) // version
	bytes_field(&layer, 1, {'l'})
	for entry in features {
		geometry := make([dynamic]u8)
		defer delete(geometry)
		for value in entry.commands {
			varint(&geometry, value)
		}
		feature := make([dynamic]u8)
		defer delete(feature)
		varint_field(&feature, 1, entry.id)
		varint_field(&feature, 3, entry.kind)
		bytes_field(&feature, 4, geometry[:])
		bytes_field(&layer, 2, feature[:])
	}
	varint_field(&layer, 5, 4096) // extent
	tile := make([dynamic]u8)
	bytes_field(&tile, 3, layer[:])
	return tile
}
