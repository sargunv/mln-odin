#+test
#+private file
package mln_third_party_geo_types

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"

// Replays of testdata/corpus.tsv, which the oracle wrote (testdata/README.md).

// The golden encoding of a scalar: an `f64`'s bit pattern as 16 hex digits,
// an `i16`'s decimal value.
encode_scalar :: proc(v: $T) -> string {
	when T == f64 {
		return fmt.tprintf("%016x", transmute(u64)v)
	} else {
		return fmt.tprintf("%d", v)
	}
}

decode_scalar :: proc($T: typeid, s: string) -> (v: T, ok: bool) {
	when T == f64 {
		bits := strconv.parse_u64_of_base(s, 16) or_return
		return transmute(f64)bits, true
	} else {
		n := strconv.parse_i64_of_base(s, 10) or_return
		return T(n), true
	}
}

encode_coord :: proc(c_: [2]$T) -> string {
	return fmt.tprintf("%s,%s", encode_scalar(c_.x), encode_scalar(c_.y))
}

decode_coord :: proc($T: typeid, s: string) -> (c_: [2]T, ok: bool) {
	comma := strings.index_byte(s, ',')
	if comma < 0 {
		return
	}
	c_.x = decode_scalar(T, s[:comma]) or_return
	c_.y = decode_scalar(T, s[comma + 1:]) or_return
	return c_, true
}

encode_coords :: proc(cs: [][2]$T) -> string {
	if len(cs) == 0 {
		return "-"
	}
	parts := make([]string, len(cs), context.temp_allocator)
	for c, i in cs {
		parts[i] = encode_coord(c)
	}
	return strings.join(parts, ";", context.temp_allocator)
}

// A list of coordinates in a `[dynamic]` from `context.allocator`.
decode_coords :: proc($T: typeid, s: string) -> (cs: [dynamic][2]T, ok: bool) {
	cs = make([dynamic][2]T)
	if s == "-" {
		return cs, true
	}
	for part in strings.split(s, ";", context.temp_allocator) {
		c, c_ok := decode_coord(T, part)
		if !c_ok {
			delete(cs)
			return {}, false
		}
		append(&cs, c)
	}
	return cs, true
}

encode_polygon :: proc(p: ^Polygon($T)) -> string {
	rings := make([dynamic]string, context.temp_allocator)
	append(&rings, encode_coords(p.exterior.coords[:]))
	for &interior in p.interiors {
		append(&rings, encode_coords(interior.coords[:]))
	}
	return strings.join(rings[:], "|", context.temp_allocator)
}

// The result of the golden operation `op` on `input`, in the golden encoding;
// `ok` is false when the input does not parse.
run_op :: proc($T: typeid, op, input: string) -> (output: string, ok: bool) {
	fields := strings.split(input, ";", context.temp_allocator)
	switch op {
	case "polygon_make":
		rings := strings.split(input, "|", context.temp_allocator)
		exterior_coords := decode_coords(T, rings[0]) or_return
		interiors := make([dynamic]Line_String(T))
		for ring in rings[1:] {
			coords, coords_ok := decode_coords(T, ring)
			if !coords_ok {
				delete(exterior_coords)
				for &interior in interiors {
					line_string_destroy(&interior)
				}
				delete(interiors)
				return
			}
			append(&interiors, Line_String(T){coords})
		}
		p := polygon_make(Line_String(T){exterior_coords}, interiors)
		defer polygon_destroy(&p)
		return encode_polygon(&p), true
	case "line_string_is_closed":
		ls := Line_String(T){decode_coords(T, input) or_return}
		defer line_string_destroy(&ls)
		return "true" if line_string_is_closed(&ls) else "false", true
	case "line_string_close":
		ls := Line_String(T){decode_coords(T, input) or_return}
		defer line_string_destroy(&ls)
		line_string_close(&ls)
		return encode_coords(ls.coords[:]), true
	case "rect_make", "rect_to_polygon":
		if len(fields) != 2 {
			return
		}
		c1 := decode_coord(T, fields[0]) or_return
		c2 := decode_coord(T, fields[1]) or_return
		r := rect_make(c1, c2)
		if op == "rect_make" {
			return fmt.tprintf("%s;%s", encode_coord(r.min), encode_coord(r.max)), true
		}
		p := rect_to_polygon(r)
		defer polygon_destroy(&p)
		return encode_polygon(&p), true
	case "triangle_make", "triangle_to_polygon", "point_cross_prod":
		if len(fields) != 3 {
			return
		}
		a := decode_coord(T, fields[0]) or_return
		b := decode_coord(T, fields[1]) or_return
		c := decode_coord(T, fields[2]) or_return
		if op == "point_cross_prod" {
			cross := point_cross_prod(Point(T){a}, Point(T){b}, Point(T){c})
			return encode_scalar(cross), true
		}
		tri := triangle_make(a, b, c)
		if op == "triangle_make" {
			v1, v2, v3 := tri.v1, tri.v2, tri.v3
			return fmt.tprintf("%s;%s;%s", encode_coord(v1), encode_coord(v2), encode_coord(v3)), true
		}
		p := triangle_to_polygon(tri)
		defer polygon_destroy(&p)
		return encode_polygon(&p), true
	case "coord_add":
		if len(fields) != 2 {
			return
		}
		a := decode_coord(T, fields[0]) or_return
		b := decode_coord(T, fields[1]) or_return
		return encode_coord(a + b), true
	case "coord_mul", "coord_div":
		if len(fields) != 2 {
			return
		}
		a := decode_coord(T, fields[0]) or_return
		s := decode_scalar(T, fields[1]) or_return
		return encode_coord(a * s if op == "coord_mul" else a / s), true
	}
	return
}

// Runs every golden case of `op`, for both coordinate types, and fails on any
// output that differs from the oracle's (up to ten reported).
check_golden :: proc(t: ^testing.T, op: string) {
	path := testkit.package_file("testdata/corpus.tsv")
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return
	}
	defer delete(data)
	lines := strings.split(string(data), "\n")
	defer delete(lines)
	cases, failures := 0, 0
	for line, i in lines {
		defer runtime.free_all(context.temp_allocator)
		if line == "" || line[0] == '#' {
			continue
		}
		cols := strings.split(line, "\t", context.temp_allocator)
		if !testing.expectf(t, len(cols) == 4, "line %d: %d columns", i + 1, len(cols)) {
			return
		}
		slash := strings.index_byte(cols[0], '/')
		if slash < 0 || cols[0][:slash] != op {
			continue
		}
		cases += 1
		got: string
		ok: bool
		switch cols[0][slash + 1:] {
		case "f64":
			got, ok = run_op(f64, op, cols[2])
		case "i16":
			got, ok = run_op(i16, op, cols[2])
		}
		if !ok {
			testing.expectf(t, false, "line %d: cannot read %s input %s", i + 1, cols[0], cols[2])
			return
		}
		if !testkit.golden_text(got, cols[3]) {
			failures += 1
			if failures <= 10 {
				testing.expectf(
					t,
					false,
					"line %d (%s, source %s): input %s: got %s, want %s",
					i + 1,
					cols[0],
					cols[1],
					cols[2],
					got,
					cols[3],
				)
			}
		}
	}
	testing.expectf(t, failures == 0, "%s: %d of %d cases differ from geo-types", op, failures, cases)
	testing.expectf(t, cases > 0, "%s: no golden cases", op)
}

@(test)
port__geometry__polygon_make_matches_geo_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_golden(t, "polygon_make")
}

@(test)
port__geometry__line_string_is_closed_matches_geo_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_golden(t, "line_string_is_closed")
}

@(test)
port__geometry__line_string_close_matches_geo_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_golden(t, "line_string_close")
}

@(test)
port__geometry__rect_make_matches_geo_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_golden(t, "rect_make")
}

@(test)
port__geometry__rect_to_polygon_matches_geo_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_golden(t, "rect_to_polygon")
}

@(test)
port__geometry__triangle_make_matches_geo_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_golden(t, "triangle_make")
}

@(test)
port__geometry__triangle_to_polygon_matches_geo_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_golden(t, "triangle_to_polygon")
}

@(test)
port__geometry__point_cross_prod_matches_geo_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_golden(t, "point_cross_prod")
}

@(test)
port__geometry__coord_add_matches_geo_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_golden(t, "coord_add")
}

@(test)
port__geometry__coord_mul_matches_geo_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_golden(t, "coord_mul")
}

@(test)
port__geometry__coord_div_matches_geo_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_golden(t, "coord_div")
}

// A deep copy of `rings`.
clone_rings :: proc(rings: []Line_String($T)) -> [dynamic]Line_String(T) {
	out := make([dynamic]Line_String(T), 0, len(rings))
	for &ring in rings {
		append(&out, line_string_clone(&ring))
	}
	return out
}

destroy_rings :: proc(rings: ^[dynamic]Line_String($T)) {
	for &ring in rings {
		line_string_destroy(&ring)
	}
	delete(rings^)
	rings^ = nil
}

rings_equal :: proc(a, b: []Line_String($T)) -> bool {
	if len(a) != len(b) {
		return false
	}
	for &ring, i in a {
		if !line_string_equal(&ring, &b[i]) {
			return false
		}
	}
	return true
}

// A polygon with no interiors.
polygon_of :: proc(pairs: [][2]$T) -> Polygon(T) {
	return polygon_make(line_string_from_iter(pairs), make([dynamic]Line_String(T)))
}

@(test)
port__tests__type_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	c := [2]f64{40.02, 116.34}

	p := Point(f64){c}

	c2 := p.coord
	testing.expect_value(t, c, c2)
	testkit.expect_relative_eq(t, c.x, c2.x)
	testkit.expect_relative_eq(t, c.y, c2.y)

	p_f32 := Point(f32){[2]f32{0, 1}}
	testkit.expect_relative_eq(t, p_f32.coord.x, 0)
	testkit.expect_relative_eq(t, p_f32.coord.y, 1)
}

@(test)
port__tests__convert_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := point_make(f32(0), 0)
	p1 := p
	g: Geometry(f32) = p
	p2, ok := g.(Point(f32))
	testing.expect(t, ok)
	testing.expect_value(t, p1, p2)
}

@(test)
port__tests__polygon_new_test :: proc(t: ^testing.T) {
	testkit.begin(t)
	exterior := Line_String(f64){slice.clone_to_dynamic([][2]f64{{0, 0}, {1, 1}, {1, 0}, {0, 0}})}
	defer line_string_destroy(&exterior)
	interiors := make([dynamic]Line_String(f64))
	defer destroy_rings(&interiors)
	append(
		&interiors,
		Line_String(f64){slice.clone_to_dynamic([][2]f64{{0.1, 0.1}, {0.9, 0.9}, {0.9, 0.1}, {0.1, 0.1}})},
	)
	p := polygon_make(line_string_clone(&exterior), clone_rings(interiors[:]))
	defer polygon_destroy(&p)

	testing.expect(t, line_string_equal(&p.exterior, &exterior))
	testing.expect(t, rings_equal(p.interiors[:], interiors[:]))
}

@(test)
port__tests__iters :: proc(t: ^testing.T) {
	testkit.begin(t)
	mp := multi_point_from_dynamic([][2]f64{{0, 0}, {1, 2}})
	multi_point_destroy(&mp)
	mp_collected := multi_point_from_dynamic([][2]f64{{0, 0}, {1, 2}})
	multi_point_destroy(&mp_collected)

	l1 := line_string_from_iter([][2]f64{{0, 0}, {1, 2}})
	defer line_string_destroy(&l1)
	testing.expect_value(t, l1.coords[1], [2]f64{1, 2}) // index into linestring
	l_collected := line_string_from_iter([][2]f64{{0, 0}, {1, 2}})
	line_string_destroy(&l_collected)

	// index mutably into a linestring
	l1.coords[0] = [2]f64{1, 1}
	expected := line_string_from_iter([][2]f64{{1, 1}, {1, 2}})
	defer line_string_destroy(&expected)
	testing.expect(t, line_string_equal(&l1, &expected))
}

@(test)
port__tests__test_coordinate_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	p := point_make(u8(0), 0)
	testing.expect_value(t, p.coord.x, u8(0))

	p_i64 := point_make(i64(1_000_000), 0)
	testing.expect_value(t, p_i64.coord.x, i64(1_000_000))
}

@(test)
port__geometry__line_string__test__test_exact_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	// see https://github.com/georust/geo/issues/762
	first := [2]f64{0, 0}
	ls := Line_String(f64){slice.clone_to_dynamic([][2]f64{first, {10, 0}})}
	defer line_string_destroy(&ls)

	// Every coordinate but the last.
	for c in ls.coords[:len(ls.coords) - 1] {
		testing.expect_value(t, first, c)
	}
	points := ls.coords[:]
	for p in points[:len(points) - 1] {
		testing.expect_value(t, Point(f64){first}, Point(f64){p})
	}
}

@(test)
port__geometry__multi_point__test__test_iter :: proc(t: ^testing.T) {
	testkit.begin(t)
	multi := multi_point_from_dynamic([][2]i32{{0, 0}, {10, 10}})
	defer multi_point_destroy(&multi)

	first := true
	for p in multi.points {
		if first {
			testing.expect_value(t, p, point_make(i32(0), 0))
			first = false
		} else {
			testing.expect_value(t, p, point_make(i32(10), 10))
		}
	}

	// Again: the first loop changed nothing.
	first = true
	for p in multi.points {
		if first {
			testing.expect_value(t, p, point_make(i32(0), 0))
			first = false
		} else {
			testing.expect_value(t, p, point_make(i32(10), 10))
		}
	}
}

@(test)
port__geometry__multi_point__test__test_iter_mut :: proc(t: ^testing.T) {
	testkit.begin(t)
	multi := multi_point_from_dynamic([][2]i32{{0, 0}, {10, 10}})
	defer multi_point_destroy(&multi)

	for &point in multi.points {
		point.coord += 1
	}

	for &point in multi.points {
		point.coord += 1
	}

	first := true
	for p in multi.points {
		if first {
			testing.expect_value(t, p, point_make(i32(2), 2))
			first = false
		} else {
			testing.expect_value(t, p, point_make(i32(12), 12))
		}
	}
}

@(test)
port__geometry__multi_line_string__test__test_iter :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := make([dynamic]Line_String(i32))
	append(&lines, line_string_from_iter([][2]i32{{0, 0}, {2, 0}, {1, 2}, {0, 0}}))
	append(&lines, line_string_from_iter([][2]i32{{10, 10}, {12, 10}, {11, 12}, {10, 10}}))
	multi := Multi_Line_String(i32){lines}
	defer multi_line_string_destroy(&multi)
	want_first := line_string_from_iter([][2]i32{{0, 0}, {2, 0}, {1, 2}, {0, 0}})
	defer line_string_destroy(&want_first)
	want_second := line_string_from_iter([][2]i32{{10, 10}, {12, 10}, {11, 12}, {10, 10}})
	defer line_string_destroy(&want_second)

	first := true
	for &p in multi.lines {
		if first {
			testing.expect(t, line_string_equal(&p, &want_first))
			first = false
		} else {
			testing.expect(t, line_string_equal(&p, &want_second))
		}
	}

	// Again: the first loop changed nothing.
	first = true
	for &p in multi.lines {
		if first {
			testing.expect(t, line_string_equal(&p, &want_first))
			first = false
		} else {
			testing.expect(t, line_string_equal(&p, &want_second))
		}
	}
}

@(test)
port__geometry__multi_line_string__test__test_iter_mut :: proc(t: ^testing.T) {
	testkit.begin(t)
	lines := make([dynamic]Line_String(i32))
	append(&lines, line_string_from_iter([][2]i32{{0, 0}, {2, 0}, {1, 2}, {0, 0}}))
	append(&lines, line_string_from_iter([][2]i32{{10, 10}, {12, 10}, {11, 12}, {10, 10}}))
	multi := Multi_Line_String(i32){lines}
	defer multi_line_string_destroy(&multi)

	for &line_string in multi.lines {
		for &coord in line_string.coords {
			coord += 1
		}
	}

	for &line_string in multi.lines {
		for &coord in line_string.coords {
			coord += 1
		}
	}

	want_first := line_string_from_iter([][2]i32{{2, 2}, {4, 2}, {3, 4}, {2, 2}})
	defer line_string_destroy(&want_first)
	want_second := line_string_from_iter([][2]i32{{12, 12}, {14, 12}, {13, 14}, {12, 12}})
	defer line_string_destroy(&want_second)
	first := true
	for &p in multi.lines {
		if first {
			testing.expect(t, line_string_equal(&p, &want_first))
			first = false
		} else {
			testing.expect(t, line_string_equal(&p, &want_second))
		}
	}
}

@(test)
port__geometry__multi_polygon__test__test_iter :: proc(t: ^testing.T) {
	testkit.begin(t)
	polygons := make([dynamic]Polygon(i32))
	append(&polygons, polygon_of([][2]i32{{0, 0}, {2, 0}, {1, 2}, {0, 0}}))
	append(&polygons, polygon_of([][2]i32{{10, 10}, {12, 10}, {11, 12}, {10, 10}}))
	multi := Multi_Polygon(i32){polygons}
	defer multi_polygon_destroy(&multi)
	want_first := polygon_of([][2]i32{{0, 0}, {2, 0}, {1, 2}, {0, 0}})
	defer polygon_destroy(&want_first)
	want_second := polygon_of([][2]i32{{10, 10}, {12, 10}, {11, 12}, {10, 10}})
	defer polygon_destroy(&want_second)

	first := true
	for &p in multi.polygons {
		if first {
			testing.expect(t, polygon_equal(&p, &want_first))
			first = false
		} else {
			testing.expect(t, polygon_equal(&p, &want_second))
		}
	}

	// Again: the first loop changed nothing.
	first = true
	for &p in multi.polygons {
		if first {
			testing.expect(t, polygon_equal(&p, &want_first))
			first = false
		} else {
			testing.expect(t, polygon_equal(&p, &want_second))
		}
	}
}

bump_exterior :: proc(exterior: ^Line_String(i32), by: i32) {
	for &coord in exterior.coords {
		coord += by
	}
}

@(test)
port__geometry__multi_polygon__test__test_iter_mut :: proc(t: ^testing.T) {
	testkit.begin(t)
	polygons := make([dynamic]Polygon(i32))
	append(&polygons, polygon_of([][2]i32{{0, 0}, {2, 0}, {1, 2}, {0, 0}}))
	append(&polygons, polygon_of([][2]i32{{10, 10}, {12, 10}, {11, 12}, {10, 10}}))
	multi := Multi_Polygon(i32){polygons}
	defer multi_polygon_destroy(&multi)

	for &poly in multi.polygons {
		polygon_change_exterior(&poly, bump_exterior, 1)
	}

	for &poly in multi.polygons {
		polygon_change_exterior(&poly, bump_exterior, 1)
	}

	want_first := polygon_of([][2]i32{{2, 2}, {4, 2}, {3, 4}, {2, 2}})
	defer polygon_destroy(&want_first)
	want_second := polygon_of([][2]i32{{12, 12}, {14, 12}, {13, 14}, {12, 12}})
	defer polygon_destroy(&want_second)
	first := true
	for &p in multi.polygons {
		if first {
			testing.expect(t, polygon_equal(&p, &want_first))
			first = false
		} else {
			testing.expect(t, polygon_equal(&p, &want_second))
		}
	}
}

@(test)
port__geometry__rect__test__rect :: proc(t: ^testing.T) {
	testkit.begin(t)
	rect := rect_make([2]i32{10, 10}, [2]i32{20, 20})
	testing.expect_value(t, rect.min, [2]i32{10, 10})
	testing.expect_value(t, rect.max, [2]i32{20, 20})

	rect = rect_make([2]i32{20, 20}, [2]i32{10, 10})
	testing.expect_value(t, rect.min, [2]i32{10, 10})
	testing.expect_value(t, rect.max, [2]i32{20, 20})

	rect = rect_make([2]i32{10, 20}, [2]i32{20, 10})
	testing.expect_value(t, rect.min, [2]i32{10, 10})
	testing.expect_value(t, rect.max, [2]i32{20, 20})
}

// A coordinate to set in a ring, and its index there.
Set_Coord :: struct {
	index: int,
	value: [2]f64,
}

set_exterior_coord :: proc(exterior: ^Line_String(f64), set: ^Set_Coord) {
	exterior.coords[set.index] = set.value
}

set_first_interior_coord :: proc(interiors: []Line_String(f64), set: ^Set_Coord) {
	interiors[0].coords[set.index] = set.value
}

unit_square_interior :: proc() -> [dynamic]Line_String(f64) {
	interiors := make([dynamic]Line_String(f64))
	append(&interiors, line_string_from_iter([][2]f64{{0.1, 0.1}, {0.9, 0.9}, {0.9, 0.1}, {0.1, 0.1}}))
	return interiors
}

@(test)
port__geometry__polygon_exterior_mut_keeps_the_exterior_closed :: proc(t: ^testing.T) {
	testkit.begin(t)
	polygon := polygon_of([][2]f64{{0, 0}, {1, 1}, {1, 0}, {0, 0}})
	defer polygon_destroy(&polygon)

	inner := Set_Coord{1, {1, 2}}
	polygon_change_exterior(&polygon, set_exterior_coord, &inner)
	want := line_string_from_iter([][2]f64{{0, 0}, {1, 2}, {1, 0}, {0, 0}})
	defer line_string_destroy(&want)
	testing.expect(t, line_string_equal(&polygon.exterior, &want))

	// If the first and last coordinates of the exterior no longer match, the
	// exterior is closed again.
	start := Set_Coord{0, {0, 1}}
	polygon_change_exterior(&polygon, set_exterior_coord, &start)
	reclosed := line_string_from_iter([][2]f64{{0, 1}, {1, 2}, {1, 0}, {0, 0}, {0, 1}})
	defer line_string_destroy(&reclosed)
	testing.expect(t, line_string_equal(&polygon.exterior, &reclosed))
}

@(test)
port__geometry__polygon_interiors_mut_keeps_each_interior_closed :: proc(t: ^testing.T) {
	testkit.begin(t)
	polygon := polygon_make(line_string_from_iter([][2]f64{{0, 0}, {1, 1}, {1, 0}, {0, 0}}), unit_square_interior())
	defer polygon_destroy(&polygon)

	inner := Set_Coord{1, {0.8, 0.8}}
	polygon_change_interiors(&polygon, set_first_interior_coord, &inner)
	want := line_string_from_iter([][2]f64{{0.1, 0.1}, {0.8, 0.8}, {0.9, 0.1}, {0.1, 0.1}})
	defer line_string_destroy(&want)
	testing.expect(t, rings_equal(polygon.interiors[:], []Line_String(f64){want}))

	start := Set_Coord{0, {0.1, 0.2}}
	polygon_change_interiors(&polygon, set_first_interior_coord, &start)
	reclosed := line_string_from_iter([][2]f64{{0.1, 0.2}, {0.8, 0.8}, {0.9, 0.1}, {0.1, 0.1}, {0.1, 0.2}})
	defer line_string_destroy(&reclosed)
	testing.expect(t, rings_equal(polygon.interiors[:], []Line_String(f64){reclosed}))
}

@(test)
port__geometry__polygon_into_inner_returns_the_closed_rings :: proc(t: ^testing.T) {
	testkit.begin(t)
	interiors := make([dynamic]Line_String(f64))
	append(&interiors, line_string_from_iter([][2]f64{{0.1, 0.1}, {0.9, 0.9}, {0.9, 0.1}}))
	polygon := polygon_make(line_string_from_iter([][2]f64{{0, 0}, {1, 1}, {1, 0}}), interiors)

	exterior, inner := polygon_into_inner(polygon)
	defer line_string_destroy(&exterior)
	defer destroy_rings(&inner)
	want_exterior := line_string_from_iter([][2]f64{{0, 0}, {1, 1}, {1, 0}, {0, 0}})
	defer line_string_destroy(&want_exterior)
	want_interior := line_string_from_iter([][2]f64{{0.1, 0.1}, {0.9, 0.9}, {0.9, 0.1}, {0.1, 0.1}})
	defer line_string_destroy(&want_interior)
	testing.expect(t, line_string_equal(&exterior, &want_exterior))
	testing.expect(t, rings_equal(inner[:], []Line_String(f64){want_interior}))
}

@(test)
port__geometry__line_string_into_points_reads_each_coordinate_as_a_point :: proc(t: ^testing.T) {
	testkit.begin(t)
	ls := line_string_from_iter([][2]f64{{0, 0}, {10, 0}, {5, -0.0}})
	points := line_string_into_points(ls)
	defer delete(points)
	testing.expect_value(t, len(points), 3)
	testing.expect_value(t, points[0], point_make(0.0, 0))
	testing.expect_value(t, points[1], point_make(10.0, 0))
	testing.expect_value(t, transmute(u64)points[2].coord.y, transmute(u64)f64(-0.0))
}

@(test)
port__geometry__accessors_read_what_the_constructors_store :: proc(t: ^testing.T) {
	testkit.begin(t)
	line := Line(f64){[2]f64{0, 0}, [2]f64{1, 2}}
	testing.expect_value(t, line.start, [2]f64{0, 0})
	testing.expect_value(t, line.end, [2]f64{1, 2})
	testing.expect_value(t, line_start_point(&line), point_make(0.0, 0))
	testing.expect_value(t, line_end_point(&line), point_make(1.0, 2))

	testing.expect_value(t, point_make(i16(3), -4).coord, [2]i16{3, -4})
	testing.expect_value(t, Point(i16){[2]i16{3, -4}}, point_make(i16(3), -4))

	// `triangle_unchecked_winding` keeps a clockwise order that `triangle_make`
	// reverses.
	a, b, c := [2]f64{0, 0}, [2]f64{10, 20}, [2]f64{20, -10}
	cw := triangle_unchecked_winding(a, b, c)
	testing.expect_value(t, triangle_to_array(&cw), [3][2]f64{a, b, c})
	ccw := triangle_make(a, b, c)
	testing.expect_value(t, triangle_to_array(&ccw), [3][2]f64{c, b, a})

	r := rect_make([2]f64{10, 20}, [2]f64{30, 10})
	testing.expect_value(t, r.min, [2]f64{10, 10})
	testing.expect_value(t, r.max, [2]f64{30, 20})
}

@(test)
port__geometry__geometry_trees_clone_compare_and_destroy :: proc(t: ^testing.T) {
	testkit.begin(t)
	points := make([dynamic]Point(f64))
	append(&points, point_make(1.0, 2))
	lines := make([dynamic]Line_String(f64))
	append(&lines, line_string_from_iter([][2]f64{{0, 0}, {1, 1}}))
	polygons := make([dynamic]Polygon(f64))
	append(&polygons, polygon_of([][2]f64{{0, 0}, {1, 0}, {1, 1}}))
	inner := geometry_collection_make(f64)
	append(&inner.geometries, Geometry(f64)(line_string_from_iter([][2]f64{{5, 5}, {6, 6}})))
	r := rect_make([2]f64{0, 0}, [2]f64{2, 2})
	members := []Geometry(f64) {
		point_make(0.0, 0),
		Line(f64){[2]f64{0, 0}, [2]f64{1, 1}},
		line_string_from_iter([][2]f64{{0, 0}, {3, 4}}),
		rect_to_polygon(r),
		Multi_Point(f64){points},
		Multi_Line_String(f64){lines},
		Multi_Polygon(f64){polygons},
		inner,
		r,
		triangle_make([2]f64{0, 0}, [2]f64{1, 0}, [2]f64{0, 1}),
	}
	tree: Geometry(f64) = geometry_collection_from_iter(members)
	defer geometry_destroy(&tree)
	gc := &tree.(Geometry_Collection(f64))
	testing.expect_value(t, len(geometry_collection_iter(gc)), 10)

	cloned := geometry_clone(&tree)
	defer geometry_destroy(&cloned)
	testing.expect(t, geometry_equal(&tree, &cloned))
	for &g, i in geometry_collection_iter(gc) {
		other := &cloned.(Geometry_Collection(f64)).geometries[i]
		testing.expectf(t, geometry_equal(&g, other), "member %d differs from its clone", i)
	}

	// A change deep in the clone leaves the original as it was.
	nested := &cloned.(Geometry_Collection(f64)).geometries[7].(Geometry_Collection(f64))
	nested_line := &nested.geometries[0].(Line_String(f64))
	nested_line.coords[0].x = 9
	testing.expect(t, !geometry_equal(&tree, &cloned))
	original_line := &gc.geometries[7].(Geometry_Collection(f64)).geometries[0].(Line_String(f64))
	testing.expect_value(t, original_line.coords[0].x, 5)

	// Different variants never compare equal.
	point: Geometry(f64) = point_make(0.0, 0)
	empty: Geometry(f64) = Multi_Point(f64){}
	testing.expect(t, !geometry_equal(&point, &empty))
	geometry_destroy(&empty)
	testing.expect(t, geometry_equal(&point, &empty))
}

@(test)
port__geometry__equal_procs_keep_float_semantics :: proc(t: ^testing.T) {
	testkit.begin(t)
	nan := transmute(f64)u64(0x7ff8_0000_0000_0000)
	neg_zero := transmute(f64)u64(0x8000_0000_0000_0000)
	coords := [][2]f64{{0, nan}, {neg_zero, 1}, {0, 1}}
	// A NaN ordinate makes a coordinate unequal to itself; -0 equals 0.
	testing.expect(t, coords[0] != coords[0])
	testing.expect(t, coords[1] == coords[2])
	testing.expect(t, !point_equal(Point(f64){coords[0]}, Point(f64){coords[0]}))
	line := Line(f64){coords[0], coords[1]}
	testing.expect(t, !line_equal(&line, &line))
	r := Rect(f64) {
		min = coords[1],
		max = coords[2],
	}
	testing.expect(t, rect_equal(r, Rect(f64){min = coords[2], max = coords[1]}))
	tri := triangle_unchecked_winding(coords[0], coords[1], coords[2])
	testing.expect(t, !triangle_equal(&tri, &tri))
	ls := line_string_from_iter(coords)
	defer line_string_destroy(&ls)
	testing.expect(t, !line_string_equal(&ls, &ls))
	g: Geometry(f64) = r
	testing.expect(t, geometry_equal(&g, &g))
}
