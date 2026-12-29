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
