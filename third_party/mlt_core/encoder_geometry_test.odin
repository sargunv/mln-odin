#+test
package mln_third_party_mlt_core

// The last part is the golden comparison with the oracle, mlt-core's geometry
// encoder (testdata/encoder03_README.md).
//
// Shared with the other encoder test files: `geometry_test_arena`,
// `tracked_begin` and `tracked_end`, the `wkt_*` builders,
// `geometry_values_equal` and `geometry_values_to_geojson`; everything else is
// private to this file.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"

// A growing arena for one test's allocations, which the caller destroys with
// `virtual.arena_destroy`.
@(private)
geometry_test_arena :: proc(t: ^testing.T, arena: ^virtual.Arena, loc := #caller_location) -> runtime.Allocator {
	if virtual.arena_init_growing(arena) != nil {
		testing.fail_now(t, "arena init failed", loc)
	}
	return virtual.arena_allocator(arena)
}

// A heap that remembers its blocks, for the calls of a test whose own memory is
// an arena, which hides what a call leaves behind.
@(private)
tracked_begin :: proc(track: ^mem.Tracking_Allocator) -> runtime.Allocator {
	mem.tracking_allocator_init(track, support.heap_allocator())
	return mem.tracking_allocator(track)
}

// Checks that every block of `track` was freed, once, and ends it.
@(private)
tracked_end :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator, what: string, loc := #caller_location) {
	testing.expectf(
		t,
		len(track.allocation_map) == 0 && len(track.bad_free_array) == 0,
		"%.200s: %d blocks left, %d bad frees",
		what,
		len(track.allocation_map),
		len(track.bad_free_array),
		loc = loc,
	)
	mem.tracking_allocator_destroy(track)
}

@(private)
wkt_coords :: proc(coords: [][2]i32, allocator := context.allocator) -> [dynamic][2]i32 {
	return slice.clone_to_dynamic(coords, allocator)
}

// `POINT(x y)`.
@(private)
wkt_point :: proc(x, y: i32) -> geo_types.Geometry(i32) {
	return geo_types.Point(i32){[2]i32{x, y}}
}

// `LINESTRING(..)`.
@(private)
wkt_line_string :: proc(coords: [][2]i32, allocator := context.allocator) -> geo_types.Geometry(i32) {
	return geo_types.Line_String(i32){wkt_coords(coords, allocator)}
}

// `Polygon::new` over the rings, exterior first; no rings is `POLYGON EMPTY`.
@(private)
wkt_polygon_of :: proc(rings: [][][2]i32, allocator := context.allocator) -> geo_types.Polygon(i32) {
	exterior := geo_types.Line_String(i32){make([dynamic][2]i32, allocator)}
	interiors := make([dynamic]geo_types.Line_String(i32), allocator)
	for ring, i in rings {
		if i == 0 {
			delete(exterior.coords)
			exterior = geo_types.Line_String(i32){wkt_coords(ring, allocator)}
		} else {
			append(&interiors, geo_types.Line_String(i32){wkt_coords(ring, allocator)})
		}
	}
	return geo_types.polygon_make(exterior, interiors)
}

// `POLYGON(..)`.
@(private)
wkt_polygon :: proc(rings: [][][2]i32, allocator := context.allocator) -> geo_types.Geometry(i32) {
	return wkt_polygon_of(rings, allocator)
}

// `MULTIPOINT(..)`.
@(private)
wkt_multi_point :: proc(coords: [][2]i32, allocator := context.allocator) -> geo_types.Geometry(i32) {
	points := make([dynamic]geo_types.Point(i32), 0, len(coords), allocator)
	for c in coords {
		append(&points, geo_types.Point(i32){c})
	}
	return geo_types.Multi_Point(i32){points}
}

// `MULTILINESTRING(..)`; no lines is `MULTILINESTRING EMPTY`.
@(private)
wkt_multi_line_string :: proc(lines: [][][2]i32, allocator := context.allocator) -> geo_types.Geometry(i32) {
	out := make([dynamic]geo_types.Line_String(i32), 0, len(lines), allocator)
	for line in lines {
		append(&out, geo_types.Line_String(i32){wkt_coords(line, allocator)})
	}
	return geo_types.Multi_Line_String(i32){out}
}

// `MULTIPOLYGON(..)`; no polygons is `MULTIPOLYGON EMPTY`.
@(private)
wkt_multi_polygon :: proc(polygons: [][][][2]i32, allocator := context.allocator) -> geo_types.Geometry(i32) {
	out := make([dynamic]geo_types.Polygon(i32), 0, len(polygons), allocator)
	for rings in polygons {
		append(&out, wkt_polygon_of(rings, allocator))
	}
	return geo_types.Multi_Polygon(i32){out}
}

@(private)
geometry_values_equal :: proc(a, b: ^Geometry_Values) -> bool {
	maybe_equal :: proc(a, b: Maybe([dynamic]$T)) -> bool {
		x, x_ok := a.?
		y, y_ok := b.?
		if x_ok != y_ok {
			return false
		}
		return !x_ok || slice.equal(x[:], y[:])
	}
	return(
		slice.equal(a.vector_types[:], b.vector_types[:]) &&
		maybe_equal(a.geometry_offsets, b.geometry_offsets) &&
		maybe_equal(a.part_offsets, b.part_offsets) &&
		maybe_equal(a.ring_offsets, b.ring_offsets) &&
		maybe_equal(a.index_buffer, b.index_buffer) &&
		maybe_equal(a.triangle_offsets, b.triangle_offsets) &&
		maybe_equal(a.vertices, b.vertices) &&
		a.layout == b.layout \
	)
}

// A `GeoJSON` geometry for the feature at `index`. Polygon and `MultiPolygon`
// rings are closed per `GeoJSON` spec (MLT omits the closing vertex).
//
// Returns memory from `allocator`; free it with `geo_types.geometry_destroy`,
// also on failure.
@(private)
geometry_values_to_geojson :: proc(
	self: ^Geometry_Values,
	index: int,
	allocator := context.allocator,
) -> (
	geometry: geo_types.Geometry(i32),
	err: Mlt_Error,
) {
	geometry = geo_types.Point(i32){}
	err = geometry_values_to_geojson_into(self, index, &geometry, allocator)
	return
}

@(private = "file")
Geojson_Reader :: struct {
	index:  int,
	verts:  []i32,
	stride: int,
}

@(private = "file")
geojson_off :: proc(r: ^Geojson_Reader, s: []u32, idx: int, field: string) -> (int, Mlt_Error) {
	if idx >= 0 && idx < len(s) {
		return int(s[idx]), nil
	}
	return 0, Mlt_Error_Geometry_Out_Of_Bounds{index = r.index, field = field, idx = idx, len = len(s)}
}

@(private = "file")
geojson_off_pair :: proc(r: ^Geojson_Reader, s: []u32, idx: int, field: string) -> (lo, hi: int, err: Mlt_Error) {
	lo = geojson_off(r, s, idx, field) or_return
	hi = geojson_off(r, s, idx + 1, field) or_return
	return
}

@(private = "file")
geojson_vert :: proc(r: ^Geojson_Reader, idx: int) -> ([2]i32, Mlt_Error) {
	w := idx * r.stride
	if idx >= 0 && w + 2 <= len(r.verts) {
		return [2]i32{r.verts[w], r.verts[w + 1]}, nil
	}
	return {}, Mlt_Error_Geometry_Vertex_Out_Of_Bounds{index = r.index, vertex = idx, count = len(r.verts) / r.stride}
}

@(private = "file")
geojson_line :: proc(r: ^Geojson_Reader, coords: ^[dynamic][2]i32, lo, hi: int) -> Mlt_Error {
	clear(coords)
	reserve(coords, max(hi - lo, 0))
	for idx in lo ..< hi {
		append(coords, geojson_vert(r, idx) or_return)
	}
	return nil
}

@(private = "file")
geojson_closed_ring :: proc(r: ^Geojson_Reader, coords: ^[dynamic][2]i32, lo, hi: int) -> Mlt_Error {
	clear(coords)
	if lo >= hi {
		return nil
	}
	first := lo
	reserve(coords, hi - lo + 1)
	for idx in lo ..< hi {
		append(coords, geojson_vert(r, idx) or_return)
	}
	append(coords, geojson_vert(r, first) or_return)
	return nil
}

@(private = "file")
geojson_empty_line :: proc(allocator: runtime.Allocator) -> geo_types.Line_String(i32) {
	return geo_types.Line_String(i32){make([dynamic][2]i32, allocator)}
}

@(private = "file")
geojson_empty_polygon :: proc(allocator: runtime.Allocator) -> geo_types.Polygon(i32) {
	return geo_types.polygon_make(geojson_empty_line(allocator), make([dynamic]geo_types.Line_String(i32), allocator))
}

@(private = "file")
geojson_poly_from_rings :: proc(
	r: ^Geojson_Reader,
	poly: ^geo_types.Polygon(i32),
	part_lo, part_hi: int,
	rings: []u32,
	allocator: runtime.Allocator,
) -> Mlt_Error {
	exterior := poly.exterior
	interiors := poly.interiors
	poly^ = {}
	defer poly^ = geo_types.polygon_make(exterior, interiors)
	next := part_lo
	if next < part_hi {
		lo, hi := geojson_off_pair(r, rings, next, "ring_offsets") or_return
		geojson_closed_ring(r, &exterior.coords, lo, hi) or_return
		next += 1
	} else {
		clear(&exterior.coords)
	}
	// One interior for each ring left of the part, reusing those there are.
	n := max(part_hi - next, 0)
	for len(interiors) > n {
		geo_types.line_string_destroy(&interiors[len(interiors) - 1])
		pop(&interiors)
	}
	reserve(&interiors, n)
	for slot in 0 ..< n {
		if slot == len(interiors) {
			append(&interiors, geojson_empty_line(allocator))
		}
		lo, hi := geojson_off_pair(r, rings, next + slot, "ring_offsets") or_return
		geojson_closed_ring(r, &interiors[slot].coords, lo, hi) or_return
	}
	return nil
}

// The `T` that `out` holds, or `empty` when it holds another variant.
@(private = "file")
geojson_take :: proc(out: ^geo_types.Geometry(i32), $T: typeid, empty: T) -> T {
	taken := out^
	out^ = geo_types.Point(i32){}
	if payload, ok := taken.(T); ok {
		return payload
	}
	geo_types.geometry_destroy(&taken)
	return empty
}

// Decodes feature `index` into `out`, reusing its allocations. On error `out`
// holds an unspecified geometry.
@(private)
geometry_values_to_geojson_into :: proc(
	self: ^Geometry_Values,
	index: int,
	out: ^geo_types.Geometry(i32),
	allocator := context.allocator,
) -> Mlt_Error {
	verts: []i32
	if v, ok := self.vertices.?; ok {
		verts = v[:]
	}
	geoms, has_geoms := self.geometry_offsets.?
	parts, has_parts := self.part_offsets.?
	rings, has_rings := self.ring_offsets.?
	r := Geojson_Reader {
		index  = index,
		verts  = verts,
		stride = geometry_values_stride(self),
	}

	if index < 0 || index >= len(self.vector_types) {
		return Mlt_Error_Geometry_Index_Out_Of_Bounds(index)
	}
	geom_type := self.vector_types[index]

	if indices, has_indices := self.index_buffer.?; geometry_values_triangles_only(self) && has_indices {
		tris: []u32
		if offsets, ok := self.triangle_offsets.?; ok {
			tris = offsets[:]
		}
		run_lo, run_hi := geojson_off_pair(&r, tris, index, "triangle_offsets") or_return
		run_lo *= 3
		run_hi *= 3
		if run_lo > run_hi || run_hi > len(indices) {
			return Mlt_Error_Geometry_Out_Of_Bounds {
				index = index,
				field = "index_buffer",
				idx = run_hi,
				len = len(indices),
			}
		}
		corners := indices[run_lo:run_hi]
		polys := geojson_take(out, geo_types.Multi_Polygon(i32), {make([dynamic]geo_types.Polygon(i32), allocator)})
		defer out^ = polys
		n := len(corners) / 3
		for len(polys.polygons) > n {
			geo_types.polygon_destroy(&polys.polygons[len(polys.polygons) - 1])
			pop(&polys.polygons)
		}
		for slot in 0 ..< n {
			if slot == len(polys.polygons) {
				append(&polys.polygons, geojson_empty_polygon(allocator))
			}
			a, a_err := geojson_vert(&r, int(corners[slot * 3]))
			b, b_err := geojson_vert(&r, int(corners[slot * 3 + 1]))
			c, c_err := geojson_vert(&r, int(corners[slot * 3 + 2]))
			a_err or_return
			b_err or_return
			c_err or_return
			poly := &polys.polygons[slot]
			exterior := poly.exterior
			interiors := poly.interiors
			clear(&exterior.coords)
			append(&exterior.coords, a, b, c, a)
			for &ring in interiors {
				geo_types.line_string_destroy(&ring)
			}
			clear(&interiors)
			poly^ = geo_types.polygon_make(exterior, interiors)
		}
		return nil
	}

	switch geom_type {
	case .Point:
		// Resolve through hierarchy: geoms? -> parts? -> rings? -> vertex
		idx := index
		if has_geoms {
			idx = geojson_off(&r, geoms[:], idx, "geometry_offsets") or_return
		}
		if has_parts {
			idx = geojson_off(&r, parts[:], idx, "part_offsets") or_return
		}
		if has_rings {
			idx = geojson_off(&r, rings[:], idx, "ring_offsets") or_return
		}
		c := geojson_vert(&r, idx) or_return
		geo_types.geometry_destroy(out)
		out^ = geo_types.Point(i32){c}
		return nil
	case .Line_String:
		if !has_parts {
			return Mlt_Error_No_Part_Offsets{index, geom_type}
		}
		// Get part index: use geoms[index] if present, else index directly
		part_idx := index
		if has_geoms {
			part_idx = geojson_off(&r, geoms[:], index, "geometry_offsets") or_return
		}
		// With rings: parts[part_idx] gives ring index, use ring_offsets for vertex range
		// Without rings: use part_offsets directly for vertex range
		lo, hi: int
		if has_rings {
			ring := geojson_off(&r, parts[:], part_idx, "part_offsets") or_return
			lo, hi = geojson_off_pair(&r, rings[:], ring, "ring_offsets") or_return
		} else {
			lo, hi = geojson_off_pair(&r, parts[:], part_idx, "part_offsets") or_return
		}
		l := geojson_take(out, geo_types.Line_String(i32), geojson_empty_line(allocator))
		defer out^ = l
		return geojson_line(&r, &l.coords, lo, hi)
	case .Polygon:
		if !has_parts {
			return Mlt_Error_No_Part_Offsets{index, geom_type}
		}
		if !has_rings {
			return Mlt_Error_No_Ring_Offsets{index, geom_type}
		}
		idx := index
		if has_geoms {
			idx = geojson_off(&r, geoms[:], index, "geometry_offsets") or_return
		}
		part_lo, part_hi := geojson_off_pair(&r, parts[:], idx, "part_offsets") or_return
		poly := geojson_take(out, geo_types.Polygon(i32), geojson_empty_polygon(allocator))
		defer out^ = poly
		return geojson_poly_from_rings(&r, &poly, part_lo, part_hi, rings[:], allocator)
	case .Multi_Point:
		if !has_geoms {
			return Mlt_Error_No_Geometry_Offsets{index, geom_type}
		}
		geom_lo, geom_hi := geojson_off_pair(&r, geoms[:], index, "geometry_offsets") or_return
		// Resolve vertex index through parts?->rings? hierarchy
		points := geojson_take(out, geo_types.Multi_Point(i32), {make([dynamic]geo_types.Point(i32), allocator)})
		defer out^ = points
		clear(&points.points)
		reserve(&points.points, max(geom_hi - geom_lo, 0))
		for idx in geom_lo ..< geom_hi {
			v := idx
			switch {
			case has_parts && has_rings:
				part := geojson_off(&r, parts[:], idx, "part_offsets") or_return
				v = geojson_off(&r, rings[:], part, "ring_offsets") or_return
			case has_parts:
				v = geojson_off(&r, parts[:], idx, "part_offsets") or_return
			}
			c := geojson_vert(&r, v) or_return
			append(&points.points, geo_types.Point(i32){c})
		}
		return nil
	case .Multi_Line_String:
		if !has_geoms {
			return Mlt_Error_No_Geometry_Offsets{index, geom_type}
		}
		geom_lo, geom_hi := geojson_off_pair(&r, geoms[:], index, "geometry_offsets") or_return
		// A multi with no sub-geometries never indexes the levels below it,
		// so it does not need them to be present.
		if !has_parts && geom_lo < geom_hi {
			return Mlt_Error_No_Part_Offsets{index, geom_type}
		}
		lines := geojson_take(
			out,
			geo_types.Multi_Line_String(i32),
			{make([dynamic]geo_types.Line_String(i32), allocator)},
		)
		defer out^ = lines
		n := max(geom_hi - geom_lo, 0)
		for len(lines.lines) > n {
			geo_types.line_string_destroy(&lines.lines[len(lines.lines) - 1])
			pop(&lines.lines)
		}
		for slot in 0 ..< n {
			if slot == len(lines.lines) {
				append(&lines.lines, geojson_empty_line(allocator))
			}
			idx := geom_lo + slot
			lo, hi: int
			if has_rings {
				ring := geojson_off(&r, parts[:], idx, "part_offsets") or_return
				lo, hi = geojson_off_pair(&r, rings[:], ring, "ring_offsets") or_return
			} else {
				lo, hi = geojson_off_pair(&r, parts[:], idx, "part_offsets") or_return
			}
			geojson_line(&r, &lines.lines[slot].coords, lo, hi) or_return
		}
		return nil
	case .Multi_Polygon:
		if !has_geoms {
			return Mlt_Error_No_Geometry_Offsets{index, geom_type}
		}
		geom_lo, geom_hi := geojson_off_pair(&r, geoms[:], index, "geometry_offsets") or_return
		// A multi with no sub-geometries never indexes the levels below it,
		// so it does not need them to be present.
		if !has_parts && geom_lo < geom_hi {
			return Mlt_Error_No_Part_Offsets{index, geom_type}
		}
		if !has_rings && geom_lo < geom_hi {
			return Mlt_Error_No_Ring_Offsets{index, geom_type}
		}
		polys := geojson_take(out, geo_types.Multi_Polygon(i32), {make([dynamic]geo_types.Polygon(i32), allocator)})
		defer out^ = polys
		n := max(geom_hi - geom_lo, 0)
		for len(polys.polygons) > n {
			geo_types.polygon_destroy(&polys.polygons[len(polys.polygons) - 1])
			pop(&polys.polygons)
		}
		for slot in 0 ..< n {
			if slot == len(polys.polygons) {
				append(&polys.polygons, geojson_empty_polygon(allocator))
			}
			part_lo, part_hi := geojson_off_pair(&r, parts[:], geom_lo + slot, "part_offsets") or_return
			geojson_poly_from_rings(&r, &polys.polygons[slot], part_lo, part_hi, rings[:], allocator) or_return
		}
		return nil
	case .Mesh:
		return Mlt_Error_Not_Implemented("meshes as GeoJSON")
	}
	return nil
}

// The decoded result of `to_geojson`: the geometry, or the error's text.
@(private = "file")
Geojson_Result :: struct {
	geometry: geo_types.Geometry(i32),
	err:      string,
	ok:       bool,
}

@(private = "file")
geojson :: proc(values: ^Geometry_Values) -> []Geojson_Result {
	out := make([dynamic]Geojson_Result)
	for i in 0 ..< geometry_values_feature_count(values) {
		g, err := geometry_values_to_geojson(values, i)
		if err != nil {
			b := strings.builder_make()
			mlt_error_format(&b, err)
			append(&out, Geojson_Result{err = strings.to_string(b)})
		} else {
			append(&out, Geojson_Result{geometry = g, ok = true})
		}
	}
	return out[:]
}

@(private = "file")
expect_geojson :: proc(t: ^testing.T, actual: []Geojson_Result, expected: []Geojson_Result, loc := #caller_location) {
	if !testing.expectf(
		t,
		len(actual) == len(expected),
		"%d features, want %d",
		len(actual),
		len(expected),
		loc = loc,
	) {
		return
	}
	for &a, i in actual {
		e := &expected[i]
		if a.ok != e.ok {
			testing.expectf(
				t,
				false,
				"feature %d: got %v / %q, want %v / %q",
				i,
				a.geometry,
				a.err,
				e.geometry,
				e.err,
				loc = loc,
			)
			continue
		}
		if a.ok {
			testing.expectf(
				t,
				geo_types.geometry_equal(&a.geometry, &e.geometry),
				"feature %d: got %v, want %v",
				i,
				a.geometry,
				e.geometry,
				loc = loc,
			)
		} else {
			testing.expectf(t, a.err == e.err, "feature %d: got error %q, want %q", i, a.err, e.err, loc = loc)
		}
	}
}

@(private = "file")
oks :: proc(geoms: []geo_types.Geometry(i32)) -> []Geojson_Result {
	out := make([]Geojson_Result, len(geoms))
	for &g, i in geoms {
		out[i] = Geojson_Result {
			geometry = geo_types.geometry_clone(&g),
			ok       = true,
		}
	}
	return out
}

@(private = "file")
native_encoder :: proc() -> Encoder {
	return encoder_make(encoder_config_from_profile(Profile_Native(.Cellular4_G)))
}

// Encode a clone of `decoded` under the native profile, failing the test on an error.
@(private = "file")
encode_native :: proc(
	t: ^testing.T,
	decoded: ^Geometry_Values,
	what: string,
	loc := #caller_location,
) -> (
	Encoder,
	bool,
) {
	enc := native_encoder()
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	err := geometry_values_write_to(geometry_values_clone(decoded), &enc, &codecs)
	if !testing.expectf(t, err == nil, "%s: %v", what, err, loc = loc) {
		return enc, false
	}
	return enc, true
}

@(private = "file")
automatic_optimization_roundtrip :: proc(t: ^testing.T, geoms: []geo_types.Geometry(i32)) {
	decoded := push_geoms(geoms)
	enc, ok := encode_native(t, &decoded, "optimize failed")
	defer encoder_destroy(&enc)
	if !ok {
		return
	}
	assert_geometry_roundtrip(t, enc.data[:], &decoded)
}

@(test)
port__encoder__geometry__tests__automatic_optimization_roundtrip__case_1_single_point :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	automatic_optimization_roundtrip(t, {wkt_point(10, 20)})
}

@(test)
port__encoder__geometry__tests__automatic_optimization_roundtrip__case_2_linestring :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	automatic_optimization_roundtrip(t, {wkt_line_string({{10, 20}, {30, 40}, {50, 60}})})
}

@(test)
port__encoder__geometry__tests__automatic_optimization_roundtrip__case_3_polygon :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	automatic_optimization_roundtrip(t, {wkt_polygon({{{0, 0}, {100, 0}, {100, 100}, {0, 100}, {0, 0}}})})
}

@(test)
port__encoder__geometry__tests__automatic_optimization_roundtrip__case_4_multi_polygon :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	automatic_optimization_roundtrip(
		t,
		{wkt_multi_polygon({{{{0, 0}, {10, 0}, {10, 10}, {0, 0}}, {{5, 5}, {15, 5}, {15, 15}, {5, 15}}}})},
	)
}

// The sorted stream types of `decoded` encoded under the native profile, as
// text on one line, after checking the round trip.
@(private = "file")
auto_mode_streams :: proc(t: ^testing.T, decoded: ^Geometry_Values, loc := #caller_location) -> string {
	enc, ok := encode_native(t, decoded, "encode failed", loc)
	defer encoder_destroy(&enc)
	if !ok {
		return ""
	}
	stream_types := encoded_stream_types(t, enc.data[:])
	slice.sort_by(stream_types, proc(a, b: Stream_Type) -> bool {return stream_type_cmp(a, b) == .Less})

	assert_geometry_roundtrip(t, enc.data[:], decoded, loc)
	return stream_types_debug(stream_types)
}

@(private = "file")
stream_types_debug :: proc(types: []Stream_Type) -> string {
	b := strings.builder_make()
	strings.write_string(&b, "[")
	for st, i in types {
		if i > 0 {
			strings.write_string(&b, ", ")
		}
		stream_type_debug_format(&b, st)
	}
	strings.write_string(&b, "]")
	return strings.to_string(b)
}

@(test)
port__encoder__geometry__tests__automatic_optimization_distinct_points_picks_plain_vertices :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	geoms := make([dynamic]geo_types.Geometry(i32))
	for i in i32(0) ..< 10 {
		append(&geoms, wkt_point(i, i))
	}
	decoded := push_geoms(geoms[:])
	testing.expect_value(t, auto_mode_streams(t, &decoded), "[Data(Vertex), Length(VarBinary)]")
}

@(test)
port__encoder__geometry__tests__automatic_optimization_repeated_points_beyond_curve_range_picks_plain_vertices :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	geoms := make([dynamic]geo_types.Geometry(i32))
	for _ in 0 ..< 20 {
		append(&geoms, wkt_point(2_686_984, 0))
	}
	decoded := push_geoms(geoms[:])
	testing.expect_value(t, auto_mode_streams(t, &decoded), "[Data(Vertex), Length(VarBinary)]")
}

@(test)
port__encoder__geometry__tests__automatic_optimization_repeated_points_picks_dict :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	// The Hilbert vs. Morton race resolves deterministically for this input -
	// Hilbert wins, so the encoded streams use `Data(Vertex)` + a vertex
	// offset stream. The snapshot pins that outcome; if the race tie-break
	// or the heuristic ever changes it should fail loudly.
	geoms := make([dynamic]geo_types.Geometry(i32))
	for _ in 0 ..< 20 {
		append(&geoms, wkt_point(5, 5))
	}
	decoded := push_geoms(geoms[:])
	testing.expect_value(t, auto_mode_streams(t, &decoded), "[Data(Vertex), Offset(Vertex), Length(VarBinary)]")
}

@(test)
port__encoder__geometry__tests__automatic_optimization_1500_distinct_points_each_repeated_twice_picks_dict :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	geoms := make([dynamic]geo_types.Geometry(i32))
	for k in i32(0) ..< 3000 {
		append(&geoms, wkt_point(k % 1500, k % 1500))
	}
	decoded := push_geoms(geoms[:])
	testing.expect_value(t, auto_mode_streams(t, &decoded), "[Data(Vertex), Offset(Vertex), Length(VarBinary)]")
}

@(test)
port__encoder__geometry__tests__encoded_output_always_has_meta_stream :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	decoded := push_geoms({wkt_point(1, 1)})
	enc, ok := encode_native(t, &decoded, "encode failed")
	defer encoder_destroy(&enc)
	if !ok {
		return
	}
	p := parser_default()
	rest, raw, err := raw_geometry_from_bytes(enc.data[:], &p)
	raw = assert_empty(t, rest, raw, err)

	testing.expectf(
		t,
		stream_type_cmp(v1_types_stream(&raw).meta.stream_type, Length_Type.Var_Binary) == .Equal,
		"meta (VarBinary) stream must always be present",
	)
}

@(test)
port__encoder__geometry__tests__encoded_polygon_has_topology_streams :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	coords := wkt_coords({{0, 0}, {10, 0}, {10, 10}, {0, 0}})
	decoded := push_geoms(
		{geo_types.polygon_make(geo_types.Line_String(i32){coords}, make([dynamic]geo_types.Line_String(i32)))},
	)
	enc, ok := encode_native(t, &decoded, "encode failed")
	defer encoder_destroy(&enc)
	if !ok {
		return
	}

	stream_types := encoded_stream_types(t, enc.data[:])
	testing.expectf(
		t,
		contains_stream_type(stream_types, Length_Type.Rings) || contains_stream_type(stream_types, Length_Type.Parts),
		"polygon must produce at least a Parts or Rings length stream",
	)
}

@(private = "file")
contains_stream_type :: proc(types: []Stream_Type, want: Stream_Type) -> bool {
	for st in types {
		if stream_type_cmp(st, want) == .Equal {
			return true
		}
	}
	return false
}

// Encode `decoded` with the vertex layout pinned to `strategy`, return the
// (sorted) stream types in the wire output, and assert the bytes round-trip
// back to the same `Geometry_Values`.
@(private = "file")
forced_vertex_strategy_streams :: proc(
	t: ^testing.T,
	decoded: ^Geometry_Values,
	strategy: Vertex_Buffer_Type,
	loc := #caller_location,
) -> string {
	explicit := explicit_encoder_all(INT_ENCODER_VARINT)
	explicit.vertex_buffer_type = strategy
	enc := encoder_explicit(explicit)
	defer encoder_destroy(&enc)
	codecs := codecs_default()
	defer codecs_destroy(&codecs)
	err := geometry_values_write_to(geometry_values_clone(decoded), &enc, &codecs)
	if !testing.expectf(t, err == nil, "encode failed: %v", err, loc = loc) {
		return ""
	}

	stream_types := encoded_stream_types(t, enc.data[:])
	slice.sort_by(stream_types, proc(a, b: Stream_Type) -> bool {return stream_type_cmp(a, b) == .Less})

	assert_geometry_roundtrip(t, enc.data[:], decoded, loc)
	return stream_types_debug(stream_types)
}

// Multipoint with repeated coordinates so dict paths actually dedup.
@(private = "file")
repeated_multipoint :: proc() -> Geometry_Values {
	g: Geometry_Values
	geom := wkt_multi_point({{5, 5}, {10, 10}, {5, 5}, {10, 10}, {0, 0}, {5, 5}})
	geometry_values_push_geom(&g, &geom)
	return g
}

@(test)
port__encoder__geometry__tests__forced_plain_streams :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	decoded := repeated_multipoint()
	streams := forced_vertex_strategy_streams(t, &decoded, .Plain)
	testing.expect_value(t, streams, "[Data(Vertex), Length(VarBinary), Length(Geometries)]")
}

@(test)
port__encoder__geometry__tests__forced_morton_streams :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	decoded := repeated_multipoint()
	streams := forced_vertex_strategy_streams(t, &decoded, .Morton)
	testing.expect_value(t, streams, "[Data(Morton), Offset(Vertex), Length(VarBinary), Length(Geometries)]")
}

@(test)
port__encoder__geometry__tests__forced_hilbert_streams :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	decoded := repeated_multipoint()
	streams := forced_vertex_strategy_streams(t, &decoded, .Hilbert)
	testing.expect_value(t, streams, "[Data(Vertex), Offset(Vertex), Length(VarBinary), Length(Geometries)]")
}

@(private = "file")
a_forced_dictionary_on_a_tessellated_layer_writes_plain_vertices :: proc(t: ^testing.T, strategy: Vertex_Buffer_Type) {
	decoded := push_geoms_tessellated(two_squares())
	testing.expect_value(
		t,
		forced_vertex_strategy_streams(t, &decoded, strategy),
		forced_vertex_strategy_streams(t, &decoded, .Plain),
	)
}

@(test)
port__encoder__geometry__tests__a_forced_dictionary_on_a_tessellated_layer_writes_plain_vertices__strategy_1_VertexBufferType__Morton :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	a_forced_dictionary_on_a_tessellated_layer_writes_plain_vertices(t, .Morton)
}

@(test)
port__encoder__geometry__tests__a_forced_dictionary_on_a_tessellated_layer_writes_plain_vertices__strategy_2_VertexBufferType__Hilbert :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	a_forced_dictionary_on_a_tessellated_layer_writes_plain_vertices(t, .Hilbert)
}

@(test)
port__encoder__geometry__tests__automatic_optimization_tessellated_repeated_squares_picks_plain_vertices :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	geoms := make([dynamic]geo_types.Geometry(i32))
	for _ in 0 ..< 20 {
		append(&geoms, wkt_polygon({{{0, 0}, {10, 0}, {10, 10}, {0, 10}, {0, 0}}}))
	}
	decoded := push_geoms_tessellated(geoms[:])
	testing.expect_value(
		t,
		auto_mode_streams(t, &decoded),
		"[Data(Vertex), Offset(Index), Length(VarBinary), Length(Parts), Length(Rings), Length(Triangles)]",
	)
}

@(test)
port__encoder__geometry__tests__manual_encode_works :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	decoded := push_geoms({wkt_point(10, 20)})

	enc, ok := encode_native(t, &decoded, "encode failed")
	defer encoder_destroy(&enc)
	if !ok {
		return
	}
	types := encoded_stream_types(t, enc.data[:])
	testing.expect(t, contains_stream_type(types, Dictionary_Type.Vertex))

	assert_geometry_roundtrip(t, enc.data[:], &decoded)
}

// Round-trip geometry bytes: parse then decode and compare.
@(private = "file")
assert_geometry_roundtrip :: proc(t: ^testing.T, data: []u8, expected: ^Geometry_Values, loc := #caller_location) {
	p := parser_default()
	d := decoder_default()
	defer decoder_destroy(&d)
	rest, raw, err := raw_geometry_from_bytes(data, &p)
	raw = assert_empty(t, rest, raw, err, loc)
	result, decode_err := raw_geometry_decode(raw, &d)
	defer geometry_values_destroy(&result)
	if !testing.expectf(t, decode_err == nil, "decode failed: %v", decode_err, loc = loc) {
		return
	}
	testing.expectf(t, d.budget.bytes_used > 0, "decoder should consume bytes after decode", loc = loc)
	testing.expectf(t, geometry_values_equal(expected, &result), "got %v, want %v", result, expected^, loc = loc)
}

@(private = "file")
push_geoms :: proc(geoms: []geo_types.Geometry(i32)) -> Geometry_Values {
	d: Geometry_Values
	for &g in geoms {
		geometry_values_push_geom(&d, &g)
	}
	return d
}

@(private = "file")
push_geoms_tessellated :: proc(geoms: []geo_types.Geometry(i32)) -> Geometry_Values {
	d := geometry_values_make_tessellated()
	for &g in geoms {
		geometry_values_push_geom(&d, &g)
	}
	return d
}

@(private = "file")
canonical_triangles :: proc(t: ^testing.T, indices: []u32, loc := #caller_location) -> [][3]u32 {
	testing.expect_value(t, len(indices) % 3, 0, loc = loc)
	triangles := make([dynamic][3]u32)
	for i := 0; i + 3 <= len(indices); i += 3 {
		a, b, c := indices[i], indices[i + 1], indices[i + 2]
		rotations := [3][3]u32{{a, b, c}, {b, c, a}, {c, a, b}}
		least := rotations[0]
		for r in rotations[1:] {
			if triangle_less(r, least) {
				least = r
			}
		}
		append(&triangles, least)
	}
	slice.sort_by(triangles[:], triangle_less)
	return triangles[:]
}

@(private = "file")
triangle_less :: proc(a, b: [3]u32) -> bool {
	for i in 0 ..< 3 {
		if a[i] != b[i] {
			return a[i] < b[i]
		}
	}
	return false
}

@(private = "file")
stage :: proc(geoms: []geo_types.Geometry(i32), tessellate: bool) -> Geometry_Values {
	if tessellate {
		return push_geoms_tessellated(geoms)
	}
	return push_geoms(geoms)
}

// Encode as v1, decode, and read every feature back as `GeoJSON`.
@(private = "file")
v1_geojson_roundtrip :: proc(
	t: ^testing.T,
	geoms: []geo_types.Geometry(i32),
	tessellate: bool,
	loc := #caller_location,
) -> (
	out: []geo_types.Geometry(i32),
	ok: bool,
) {
	decoded := stage(geoms, tessellate)
	enc, encoded := encode_native(t, &decoded, "encode failed", loc)
	defer encoder_destroy(&enc)
	if !encoded {
		return nil, false
	}
	p := parser_default()
	rest, raw, err := raw_geometry_from_bytes(enc.data[:], &p)
	raw = assert_empty(t, rest, raw, err, loc)
	d := decoder_default()
	defer decoder_destroy(&d)
	values, decode_err := raw_geometry_decode(raw, &d)
	if !testing.expectf(t, decode_err == nil, "decode failed: %v", decode_err, loc = loc) {
		return nil, false
	}
	results := geojson(&values)
	geometries := make([dynamic]geo_types.Geometry(i32))
	for r in results {
		if !testing.expectf(t, r.ok, "to_geojson failed: %s", r.err, loc = loc) {
			return nil, false
		}
		append(&geometries, r.geometry)
	}
	return geometries[:], true
}

@(private = "file")
empty_multi_polygon :: proc() -> []geo_types.Geometry(i32) {
	return slice.clone([]geo_types.Geometry(i32){wkt_multi_polygon({})})
}

@(private = "file")
empty_multi_polygon_then_linestring :: proc() -> []geo_types.Geometry(i32) {
	return slice.clone([]geo_types.Geometry(i32){wkt_multi_polygon({}), wkt_line_string({{0, 0}, {10, 10}})})
}

@(private = "file")
empty_polygon_then_point :: proc() -> []geo_types.Geometry(i32) {
	return slice.clone([]geo_types.Geometry(i32){wkt_polygon({}), wkt_point(7, 8)})
}

@(private = "file")
empty_multi_line_string_then_linestring :: proc() -> []geo_types.Geometry(i32) {
	return slice.clone([]geo_types.Geometry(i32){wkt_multi_line_string({}), wkt_line_string({{0, 0}, {10, 10}})})
}

@(private = "file")
a_degenerate_geometry_reads_back_as_itself :: proc(t: ^testing.T, geoms: []geo_types.Geometry(i32), tessellate: bool) {
	staged := stage(geoms, tessellate)
	expect_geojson(t, geojson(&staged)[:], oks(geoms))
}

@(test)
port__encoder__geometry__tests__a_degenerate_geometry_reads_back_as_itself__case_1_empty_multi_polygon__tessellate_1_false :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	a_degenerate_geometry_reads_back_as_itself(t, empty_multi_polygon(), false)
}

@(test)
port__encoder__geometry__tests__a_degenerate_geometry_reads_back_as_itself__case_1_empty_multi_polygon__tessellate_2_true :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	a_degenerate_geometry_reads_back_as_itself(t, empty_multi_polygon(), true)
}

@(test)
port__encoder__geometry__tests__a_degenerate_geometry_reads_back_as_itself__case_2_empty_multi_polygon_then_linestring__tessellate_1_false :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	a_degenerate_geometry_reads_back_as_itself(t, empty_multi_polygon_then_linestring(), false)
}

@(test)
port__encoder__geometry__tests__a_degenerate_geometry_reads_back_as_itself__case_2_empty_multi_polygon_then_linestring__tessellate_2_true :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	a_degenerate_geometry_reads_back_as_itself(t, empty_multi_polygon_then_linestring(), true)
}

@(test)
port__encoder__geometry__tests__a_degenerate_geometry_reads_back_as_itself__case_3_empty_polygon_then_point__tessellate_1_false :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	a_degenerate_geometry_reads_back_as_itself(t, empty_polygon_then_point(), false)
}

@(test)
port__encoder__geometry__tests__a_degenerate_geometry_reads_back_as_itself__case_3_empty_polygon_then_point__tessellate_2_true :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	a_degenerate_geometry_reads_back_as_itself(t, empty_polygon_then_point(), true)
}

@(test)
port__encoder__geometry__tests__a_degenerate_geometry_reads_back_as_itself__case_4_empty_multi_line_string_then_linestring__tessellate_1_false :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	a_degenerate_geometry_reads_back_as_itself(t, empty_multi_line_string_then_linestring(), false)
}

@(test)
port__encoder__geometry__tests__a_degenerate_geometry_reads_back_as_itself__case_4_empty_multi_line_string_then_linestring__tessellate_2_true :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	a_degenerate_geometry_reads_back_as_itself(t, empty_multi_line_string_then_linestring(), true)
}

@(private = "file")
a_multi_after_a_single_still_misaligns_the_geometry_offsets :: proc(t: ^testing.T, tessellate: bool) {
	geoms := []geo_types.Geometry(i32){wkt_line_string({{0, 0}, {10, 10}}), wkt_multi_polygon({})}
	staged := stage(geoms, tessellate)
	expect_geojson(
		t,
		geojson(&staged)[:],
		{
			{geometry = wkt_line_string({{0, 0}, {10, 10}}), ok = true},
			{err = "geometry[1]: geometry_offsets[2] out of bounds (len=2)"},
		},
	)
}

@(test)
port__encoder__geometry__tests__a_multi_after_a_single_still_misaligns_the_geometry_offsets__tessellate_1_false :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	a_multi_after_a_single_still_misaligns_the_geometry_offsets(t, false)
}

@(test)
port__encoder__geometry__tests__a_multi_after_a_single_still_misaligns_the_geometry_offsets__tessellate_2_true :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	a_multi_after_a_single_still_misaligns_the_geometry_offsets(t, true)
}

@(private = "file")
a_degenerate_geometry_survives_a_v1_roundtrip :: proc(
	t: ^testing.T,
	geoms: []geo_types.Geometry(i32),
	tessellate: bool,
) {
	out, ok := v1_geojson_roundtrip(t, geoms, tessellate)
	if !ok {
		return
	}
	results := make([]Geojson_Result, len(out))
	for g, i in out {
		results[i] = {
			geometry = g,
			ok       = true,
		}
	}
	expect_geojson(t, results, oks(geoms))
}

@(test)
port__encoder__geometry__tests__a_degenerate_geometry_survives_a_v1_roundtrip__case_1_empty_multi_polygon__tessellate_1_false :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	a_degenerate_geometry_survives_a_v1_roundtrip(t, empty_multi_polygon(), false)
}

@(test)
port__encoder__geometry__tests__a_degenerate_geometry_survives_a_v1_roundtrip__case_1_empty_multi_polygon__tessellate_2_true :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	a_degenerate_geometry_survives_a_v1_roundtrip(t, empty_multi_polygon(), true)
}

@(test)
port__encoder__geometry__tests__a_degenerate_geometry_survives_a_v1_roundtrip__case_2_empty_multi_polygon_then_linestring__tessellate_1_false :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	a_degenerate_geometry_survives_a_v1_roundtrip(t, empty_multi_polygon_then_linestring(), false)
}

@(test)
port__encoder__geometry__tests__a_degenerate_geometry_survives_a_v1_roundtrip__case_2_empty_multi_polygon_then_linestring__tessellate_2_true :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	a_degenerate_geometry_survives_a_v1_roundtrip(t, empty_multi_polygon_then_linestring(), true)
}

@(test)
port__encoder__geometry__tests__a_degenerate_geometry_survives_a_v1_roundtrip__case_3_empty_polygon_then_point__tessellate_1_false :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	a_degenerate_geometry_survives_a_v1_roundtrip(t, empty_polygon_then_point(), false)
}

@(test)
port__encoder__geometry__tests__a_degenerate_geometry_survives_a_v1_roundtrip__case_3_empty_polygon_then_point__tessellate_2_true :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	a_degenerate_geometry_survives_a_v1_roundtrip(t, empty_polygon_then_point(), true)
}

@(test)
port__encoder__geometry__tests__a_degenerate_geometry_survives_a_v1_roundtrip__case_4_empty_multi_line_string_then_linestring__tessellate_1_false :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	a_degenerate_geometry_survives_a_v1_roundtrip(t, empty_multi_line_string_then_linestring(), false)
}

@(test)
port__encoder__geometry__tests__a_degenerate_geometry_survives_a_v1_roundtrip__case_4_empty_multi_line_string_then_linestring__tessellate_2_true :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	a_degenerate_geometry_survives_a_v1_roundtrip(t, empty_multi_line_string_then_linestring(), true)
}

@(private = "file")
two_squares :: proc() -> []geo_types.Geometry(i32) {
	return slice.clone(
		[]geo_types.Geometry(i32) {
			wkt_polygon({{{0, 0}, {10, 0}, {10, 10}, {0, 10}, {0, 0}}}),
			wkt_polygon({{{20, 20}, {30, 20}, {30, 30}, {20, 30}, {20, 20}}}),
		},
	)
}

@(private = "file")
squares_after_a_point_and_a_line :: proc() -> []geo_types.Geometry(i32) {
	return slice.clone(
		[]geo_types.Geometry(i32) {
			wkt_point(1, 2),
			wkt_line_string({{0, 0}, {5, 5}, {9, 0}}),
			wkt_polygon({{{0, 0}, {10, 0}, {10, 10}, {0, 10}, {0, 0}}}),
			wkt_multi_polygon(
				{
					{{{20, 20}, {30, 20}, {30, 30}, {20, 30}, {20, 20}}},
					{{{40, 40}, {50, 40}, {50, 50}, {40, 50}, {40, 40}}},
				},
			),
		},
	)
}

@(test)
port__encoder__geometry__tests__a_feature_that_is_not_a_polygon_has_an_empty_triangle_run :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	staged := push_geoms_tessellated(squares_after_a_point_and_a_line())
	offsets, has_offsets := staged.triangle_offsets.?
	testing.expectf(t, has_offsets && slice.equal(offsets[:], []u32{0, 0, 0, 2, 6}), "%v", offsets)
}

@(test)
port__encoder__geometry__tests__triangle_indices_count_from_the_layer_first_vertex :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	staged := push_geoms_tessellated(two_squares())
	offsets, has_offsets := staged.triangle_offsets.?
	testing.expect(t, has_offsets && slice.equal(offsets[:], []u32{0, 2, 4}))
	index_buffer, has_indices := staged.index_buffer.?
	if !testing.expect(t, has_indices) || !testing.expect_value(t, len(index_buffer), 12) {
		return
	}
	testing.expect(
		t,
		slice.equal(canonical_triangles(t, index_buffer[:6]), canonical_triangles(t, {2, 3, 0, 0, 1, 2})),
	)
	testing.expect(
		t,
		slice.equal(canonical_triangles(t, index_buffer[6:]), canonical_triangles(t, {6, 7, 4, 4, 5, 6})),
	)
}

@(private = "file")
triangle_indices_survive_a_v1_roundtrip :: proc(t: ^testing.T, geoms: []geo_types.Geometry(i32)) {
	staged := push_geoms_tessellated(geoms)
	enc, ok := encode_native(t, &staged, "encode failed")
	defer encoder_destroy(&enc)
	if !ok {
		return
	}
	p := parser_default()
	rest, raw, err := raw_geometry_from_bytes(enc.data[:], &p)
	raw = assert_empty(t, rest, raw, err)
	d := decoder_default()
	defer decoder_destroy(&d)
	out, decode_err := raw_geometry_decode(raw, &d)
	if !testing.expectf(t, decode_err == nil, "decode failed: %v", decode_err) {
		return
	}
	maybe_equal :: proc(a, b: Maybe([dynamic]u32)) -> bool {
		x, x_ok := a.?
		y, y_ok := b.?
		return x_ok == y_ok && (!x_ok || slice.equal(x[:], y[:]))
	}
	testing.expectf(
		t,
		maybe_equal(out.triangle_offsets, staged.triangle_offsets) &&
		maybe_equal(out.index_buffer, staged.index_buffer),
		"got (%v, %v), want (%v, %v)",
		out.triangle_offsets,
		out.index_buffer,
		staged.triangle_offsets,
		staged.index_buffer,
	)
}

@(test)
port__encoder__geometry__tests__triangle_indices_survive_a_v1_roundtrip__case_1_two_squares :: proc(t: ^testing.T) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	triangle_indices_survive_a_v1_roundtrip(t, two_squares())
}

@(test)
port__encoder__geometry__tests__triangle_indices_survive_a_v1_roundtrip__case_2_squares_after_a_point_and_a_line :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	arena: virtual.Arena
	context.allocator = geometry_test_arena(t, &arena)
	defer virtual.arena_destroy(&arena)
	triangle_indices_survive_a_v1_roundtrip(t, squares_after_a_point_and_a_line())
}

// The types stream of a v1 section, which always spells its types out.
@(private = "file")
v1_types_stream :: proc(raw: ^Raw_Geometry) -> ^Raw_Stream {
	return &raw.types.(Raw_Stream)
}

// Collect all stream types present in the encoded geometry bytes (meta + items),
// each once.
@(private = "file")
encoded_stream_types :: proc(t: ^testing.T, data: []u8, loc := #caller_location) -> []Stream_Type {
	p := parser_default()
	rest, raw, err := raw_geometry_from_bytes(data, &p)
	raw = assert_empty(t, rest, raw, err, loc)
	defer raw_geometry_destroy(&raw)
	out := make([dynamic]Stream_Type)
	add :: proc(out: ^[dynamic]Stream_Type, st: Stream_Type) {
		if !contains_stream_type(out[:], st) {
			append(out, st)
		}
	}
	add(&out, v1_types_stream(&raw).meta.stream_type)
	for s in raw.items {
		add(&out, s.meta.stream_type)
	}
	return out[:]
}

// The golden comparison against mlt-core: `case <name> <geometries>`, then
// `push`, `write` and `wound` lines, or (encoder03_stager.txt) `stage` lines,
// for those geometries (testdata/encoder03_README.md).

// Runs `run` over every golden line after a `case` line whose op is in `ops`,
// with that case's geometries, comparing its result exactly; each case runs
// with an arena as the context allocator. Returns how many lines ran.
@(private = "file")
encoder03_golden_run :: proc(
	t: ^testing.T,
	ops: []string,
	run: proc(t: ^testing.T, geoms: []geo_types.Geometry(i32), op: string, args: string, expected: string) -> string,
	file := "testdata/encoder03.txt",
) -> int {
	path := testkit.package_file(file)
	data, read_err := os.read_entire_file(path, context.allocator)
	if !testing.expectf(t, read_err == nil, "could not read %s: %v", path, read_err) {
		return 0
	}
	defer delete(data)

	arena: virtual.Arena
	if !testing.expect(t, virtual.arena_init_growing(&arena) == nil) {
		return 0
	}
	defer virtual.arena_destroy(&arena)

	text := string(data)
	lines := 0
	case_name := ""
	geoms: []geo_types.Geometry(i32)
	for line in strings.split_lines_iterator(&text) {
		if line == "" || line[0] == '#' {
			continue
		}
		if strings.has_prefix(line, "case ") {
			virtual.arena_free_all(&arena)
			context.allocator = virtual.arena_allocator(&arena)
			name, _, spec := strings.partition(line[len("case "):], " ")
			case_name = name
			geoms = encoder03_parse_geoms(spec)
			continue
		}
		call, _, expected := strings.partition(line, " => ")
		op, _, args := strings.partition(call, " ")
		if !slice.contains(ops, op) {
			continue
		}
		lines += 1
		context.allocator = virtual.arena_allocator(&arena)
		got := run(t, geoms, op, args, expected)
		if got != expected {
			testing.expectf(t, false, "%s: %s\n  got      %.300s\n  expected %.300s", case_name, call, got, expected)
		}
	}
	return lines
}

@(private = "file")
Encoder03_Tokens :: struct {
	fields: []string,
	pos:    int,
}

@(private = "file")
encoder03_next_int :: proc(tk: ^Encoder03_Tokens) -> i64 {
	v, _ := strconv.parse_i64(tk.fields[tk.pos])
	tk.pos += 1
	return v
}

@(private = "file")
encoder03_parse_coord :: proc(tk: ^Encoder03_Tokens) -> [2]i32 {
	x := i32(encoder03_next_int(tk))
	y := i32(encoder03_next_int(tk))
	return {x, y}
}

@(private = "file")
encoder03_parse_coords :: proc(tk: ^Encoder03_Tokens) -> [dynamic][2]i32 {
	n := int(encoder03_next_int(tk))
	out := make([dynamic][2]i32, 0, n)
	for _ in 0 ..< n {
		append(&out, encoder03_parse_coord(tk))
	}
	return out
}

// A polygon as the golden writes it, its rings as stored (not closed again).
@(private = "file")
encoder03_parse_polygon :: proc(tk: ^Encoder03_Tokens) -> geo_types.Polygon(i32) {
	rings := int(encoder03_next_int(tk))
	p := geo_types.Polygon(i32) {
		interiors = make([dynamic]geo_types.Line_String(i32)),
	}
	for i in 0 ..< rings {
		ring := geo_types.Line_String(i32){encoder03_parse_coords(tk)}
		if i == 0 {
			p.exterior = ring
		} else {
			append(&p.interiors, ring)
		}
	}
	if rings == 0 {
		p.exterior = geo_types.Line_String(i32){make([dynamic][2]i32)}
	}
	return p
}

@(private = "file")
encoder03_parse_geom :: proc(tk: ^Encoder03_Tokens) -> geo_types.Geometry(i32) {
	tag := tk.fields[tk.pos]
	tk.pos += 1
	switch tag {
	case "pt":
		return geo_types.Point(i32){encoder03_parse_coord(tk)}
	case "ln":
		start := encoder03_parse_coord(tk)
		end := encoder03_parse_coord(tk)
		return geo_types.Line(i32){start = start, end = end}
	case "ls":
		return geo_types.Line_String(i32){encoder03_parse_coords(tk)}
	case "pg":
		return encoder03_parse_polygon(tk)
	case "mpt":
		coords := encoder03_parse_coords(tk)
		points := make([dynamic]geo_types.Point(i32), 0, len(coords))
		for c in coords {
			append(&points, geo_types.Point(i32){c})
		}
		return geo_types.Multi_Point(i32){points}
	case "mls":
		n := int(encoder03_next_int(tk))
		lines := make([dynamic]geo_types.Line_String(i32), 0, n)
		for _ in 0 ..< n {
			append(&lines, geo_types.Line_String(i32){encoder03_parse_coords(tk)})
		}
		return geo_types.Multi_Line_String(i32){lines}
	case "mpg":
		n := int(encoder03_next_int(tk))
		polygons := make([dynamic]geo_types.Polygon(i32), 0, n)
		for _ in 0 ..< n {
			append(&polygons, encoder03_parse_polygon(tk))
		}
		return geo_types.Multi_Polygon(i32){polygons}
	case "gc":
		n := int(encoder03_next_int(tk))
		members := make([dynamic]geo_types.Geometry(i32), 0, n)
		for _ in 0 ..< n {
			append(&members, encoder03_parse_geom(tk))
		}
		return geo_types.Geometry_Collection(i32){members}
	case "rc":
		lo := encoder03_parse_coord(tk)
		hi := encoder03_parse_coord(tk)
		return geo_types.Rect(i32){min = lo, max = hi}
	case "tr":
		a := encoder03_parse_coord(tk)
		b := encoder03_parse_coord(tk)
		c := encoder03_parse_coord(tk)
		return geo_types.Triangle(i32){a, b, c}
	}
	panic("unknown geometry tag in testdata/encoder03.txt")
}

// `<count> <geometry>..`, in the context allocator.
@(private = "file")
encoder03_parse_geoms :: proc(spec: string) -> []geo_types.Geometry(i32) {
	tk := Encoder03_Tokens {
		fields = strings.fields(spec),
	}
	n := int(encoder03_next_int(&tk))
	out := make([]geo_types.Geometry(i32), n)
	for i in 0 ..< n {
		out[i] = encoder03_parse_geom(&tk)
	}
	return out
}

@(private = "file")
encoder03_coords_text :: proc(b: ^strings.Builder, coords: [][2]i32) {
	fmt.sbprintf(b, " %d", len(coords))
	for c in coords {
		fmt.sbprintf(b, " %d %d", c.x, c.y)
	}
}

@(private = "file")
encoder03_polygon_text :: proc(b: ^strings.Builder, p: ^geo_types.Polygon(i32)) {
	fmt.sbprintf(b, " %d", 1 + len(p.interiors))
	encoder03_coords_text(b, p.exterior.coords[:])
	for ring in p.interiors {
		encoder03_coords_text(b, ring.coords[:])
	}
}

@(private = "file")
encoder03_geom_text :: proc(b: ^strings.Builder, g: ^geo_types.Geometry(i32)) {
	switch &v in g {
	case geo_types.Point(i32):
		fmt.sbprintf(b, " pt %d %d", v.coord.x, v.coord.y)
	case geo_types.Line(i32):
		fmt.sbprintf(b, " ln %d %d %d %d", v.start.x, v.start.y, v.end.x, v.end.y)
	case geo_types.Line_String(i32):
		strings.write_string(b, " ls")
		encoder03_coords_text(b, v.coords[:])
	case geo_types.Polygon(i32):
		strings.write_string(b, " pg")
		encoder03_polygon_text(b, &v)
	case geo_types.Multi_Point(i32):
		fmt.sbprintf(b, " mpt %d", len(v.points))
		for p in v.points {
			fmt.sbprintf(b, " %d %d", p.coord.x, p.coord.y)
		}
	case geo_types.Multi_Line_String(i32):
		fmt.sbprintf(b, " mls %d", len(v.lines))
		for ls in v.lines {
			encoder03_coords_text(b, ls.coords[:])
		}
	case geo_types.Multi_Polygon(i32):
		fmt.sbprintf(b, " mpg %d", len(v.polygons))
		for &p in v.polygons {
			encoder03_polygon_text(b, &p)
		}
	case geo_types.Geometry_Collection(i32):
		fmt.sbprintf(b, " gc %d", len(v.geometries))
		for &member in v.geometries {
			encoder03_geom_text(b, &member)
		}
	case geo_types.Rect(i32):
		fmt.sbprintf(b, " rc %d %d %d %d", v.min.x, v.min.y, v.max.x, v.max.y)
	case geo_types.Triangle(i32):
		fmt.sbprintf(b, " tr %d %d %d %d %d %d", v.v1.x, v.v1.y, v.v2.x, v.v2.y, v.v3.x, v.v3.y)
	}
}

// Comma-separated decimals, `.` for none, `-` for nil.
@(private = "file")
encoder03_opt_list :: proc(b: ^strings.Builder, values: Maybe([dynamic]$T)) {
	v, ok := values.?
	if !ok {
		strings.write_string(b, "-")
		return
	}
	if len(v) == 0 {
		strings.write_string(b, ".")
		return
	}
	for x, i in v {
		if i > 0 {
			strings.write_byte(b, ',')
		}
		fmt.sbprint(b, x)
	}
}

@(private = "file")
encoder03_values_text :: proc(v: ^Geometry_Values) -> string {
	b := strings.builder_make()
	types := make([dynamic]u8, 0, len(v.vector_types))
	for ty in v.vector_types {
		append(&types, u8(ty))
	}
	encoder03_opt_list(&b, Maybe([dynamic]u8)(types))
	strings.write_byte(&b, ' ')
	encoder03_opt_list(&b, v.geometry_offsets)
	strings.write_byte(&b, ' ')
	encoder03_opt_list(&b, v.part_offsets)
	strings.write_byte(&b, ' ')
	encoder03_opt_list(&b, v.ring_offsets)
	strings.write_byte(&b, ' ')
	encoder03_opt_list(&b, v.index_buffer)
	strings.write_byte(&b, ' ')
	encoder03_opt_list(&b, v.triangle_offsets)
	strings.write_byte(&b, ' ')
	encoder03_opt_list(&b, v.vertices)
	strings.write_string(&b, " plain" if v.layout == .Plain else " tessellated")
	return strings.to_string(b)
}

// The geometries pushed into a `plain` or `tessellated` `Geometry_Values`.
@(private = "file")
encoder03_pushed :: proc(geoms: []geo_types.Geometry(i32), tag: string) -> Geometry_Values {
	values := geometry_values_make_tessellated() if tag == "tessellated" else Geometry_Values{}
	for &g in geoms {
		geometry_values_push_geom(&values, &g)
	}
	return values
}

@(test)
port__encoder__geometry__staging_and_winding_match_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := encoder03_golden_run(
		t,
		{"push", "wound"},
		proc(t: ^testing.T, geoms: []geo_types.Geometry(i32), op: string, args: string, expected: string) -> string {
			switch op {
			case "push":
				track: mem.Tracking_Allocator
				arena := context.allocator
				context.allocator = tracked_begin(&track)
				values := encoder03_pushed(geoms, args)
				context.allocator = arena
				text := encoder03_values_text(&values)
				geometry_values_destroy(&values)
				tracked_end(t, &track, expected)
				return text
			case "wound":
				b := strings.builder_make()
				fmt.sbprintf(&b, "%d", len(geoms))
				track: mem.Tracking_Allocator
				tracked := tracked_begin(&track)
				for &g in geoms {
					w := wound_geometry(&g, tracked)
					encoder03_geom_text(&b, &w)
					geo_types.geometry_destroy(&w)
				}
				tracked_end(t, &track, expected)
				return strings.to_string(b)
			}
			return "?"
		},
	)
	testing.expect_value(t, lines, 546)
}

@(test)
port__encoder__geometry__write_to_matches_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := encoder03_golden_run(
		t,
		{"write"},
		proc(t: ^testing.T, geoms: []geo_types.Geometry(i32), op: string, args: string, expected: string) -> string {
			tag, _, config := strings.partition(args, " ")
			arena := context.allocator
			track: mem.Tracking_Allocator
			context.allocator = tracked_begin(&track)
			defer tracked_end(t, &track, args)
			values := encoder03_pushed(geoms, tag)
			enc: Encoder
			switch config {
			case "native":
				enc = encoder_make(encoder_config_from_profile(Profile_Native(.Cellular4_G)))
			case "offline":
				enc = encoder_make(encoder_config_from_profile(Profile_Native(.Offline)))
			case:
				explicit := explicit_encoder_all(INT_ENCODER_VARINT)
				switch config {
				case "plain":
					explicit.vertex_buffer_type = .Plain
				case "morton":
					explicit.vertex_buffer_type = .Morton
				case "hilbert":
					explicit.vertex_buffer_type = .Hilbert
				case "forced":
					support.closure_destroy(&explicit.force_stream)
					explicit.force_stream = {
						call = proc(env: rawptr, ctx: ^Stream_Ctx) -> bool {return true},
					}
				}
				enc = encoder_explicit(explicit)
			}
			defer encoder_destroy(&enc)
			codecs := codecs_default()
			defer codecs_destroy(&codecs)
			err := geometry_values_write_to(values, &enc, &codecs)
			context.allocator = arena
			return encoder03_result_text(err, &enc)
		},
	)
	testing.expect_value(t, lines, 2184)
}

// The stager's vertex-sorting and tracking modes, with the vertex moves it
// reports for each feature: its order, or `-` when every vertex kept its place.
@(test)
port__encoder__geometry__vertex_sorting_and_tracking_match_mlt_core :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := encoder03_golden_run(
		t,
		{"stage"},
		proc(t: ^testing.T, geoms: []geo_types.Geometry(i32), op: string, args: string, expected: string) -> string {
			track: mem.Tracking_Allocator
			tracked := tracked_begin(&track)
			defer tracked_end(t, &track, args)
			values: Geometry_Values
			defer geometry_values_destroy(&values)
			stager := geometry_stager_make(&values, tracked)
			stager = geometry_stager_vertex_sorted(stager, args == "sort" || args == "sort-track")
			stager = geometry_stager_tracked(stager, args == "track" || args == "sort-track")
			defer geometry_stager_destroy(&stager)
			moves := strings.builder_make()
			for &g, i in geoms {
				if i > 0 {
					strings.write_byte(&moves, ';')
				}
				geometry_stager_geom(&stager, &g)
				feature_moves := geometry_stager_finish_feature(&stager)
				defer vertex_moves_destroy(&feature_moves)
				switch m in feature_moves {
				case Vertex_Moves_Kept:
					encoder03_opt_list(&moves, Maybe([dynamic]int)(nil))
				case [dynamic]int:
					encoder03_opt_list(&moves, Maybe([dynamic]int)(m))
				}
			}
			if len(geoms) == 0 {
				strings.write_byte(&moves, '~')
			}
			return strings.concatenate({encoder03_values_text(&values), " ", strings.to_string(moves)})
		},
		"testdata/encoder03_stager.txt",
	)
	testing.expect_value(t, lines, 666)
}

@(private = "file")
encoder03_result_text :: proc(err: Mlt_Error, enc: ^Encoder) -> string {
	if err != nil {
		return encoder02_golden_error(err)
	}
	return encoder02_golden_bytes(enc.data[:])
}
