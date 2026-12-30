#+test
#+private file
package mln_wire

import "core:slice"
import "core:strings"
import "core:testing"
import "core:time"
import "mln:support/testkit"
import geo_types "mln:third_party/geo_types"

// derive(Wire)
@(private = "package")
Named :: struct($T: typeid) {
	a: u32,
	b: Maybe(T),
	c: u8 `wire:"skip"`,
}

// A read starts from `defaulted_default`.
// derive(Wire)
@(private = "package")
Defaulted :: struct {
	a: u32,
	b: u8 `wire:"skip"`,
	c: u8 `wire:"skip,default=defaulted_c"`,
}

@(private = "package")
defaulted_default :: proc() -> Defaulted {
	return {a = 1, b = 2, c = 3}
}

@(private = "package")
defaulted_c :: proc() -> u8 {
	return 9
}

// derive(Wire)
@(private = "package")
Shape :: union #no_nil {
	Shape_Empty,
	Shape_Point,
	Shape_Named,
}

@(private = "package")
Shape_Empty :: struct {}

@(private = "package")
Shape_Point :: struct {
	x: f32,
	y: f32,
}

@(private = "package")
Shape_Named :: struct {
	name:  string, // Owned.
	sides: [dynamic]i32, // Owned.
}

@(private = "package")
shape_destroy :: proc(s: ^Shape) {
	switch &v in s {
	case Shape_Empty:
	case Shape_Point:
	case Shape_Named:
		delete(v.name)
		delete(v.sides)
	}
	s^ = {}
}

@(private = "package")
shape_equal :: proc(a, b: ^Shape) -> bool {
	switch x in a {
	case Shape_Empty:
		_, same := b.(Shape_Empty)
		return same
	case Shape_Point:
		y, same := b.(Shape_Point)
		return same && x.x == y.x && x.y == y.y
	case Shape_Named:
		y, same := b.(Shape_Named)
		return same && x.name == y.name && slice.equal(x.sides[:], y.sides[:])
	}
	return false
}

named_shape_equal :: proc(a, b: ^Named(Shape)) -> bool {
	if a.a != b.a || a.c != b.c {
		return false
	}
	x, x_some := &a.b.?
	y, y_some := &b.b.?
	if x_some != y_some {
		return false
	}
	return !x_some || shape_equal(x, y)
}

named_shape_destroy :: proc(n: ^Named(Shape)) {
	if s, ok := &n.b.?; ok {
		shape_destroy(s)
	}
}

@(test)
tests__values_round_trip :: proc(t: ^testing.T) {
	testkit.begin(t)
	named := Named(Shape) {
		a = 300,
		b = Shape(Shape_Named{name = strings.clone("x"), sides = slice.clone_to_dynamic([]i32{-1, 2, -300})}),
		c = 0,
	}
	defer named_shape_destroy(&named)
	bytes_, err := to_bytes(&named)
	defer delete(bytes_, context.allocator)
	testing.expect(t, err == nil)
	decoded, decode_err := from_slice(Named(Shape), bytes_)
	defer named_shape_destroy(&decoded)
	testing.expect_value(t, decode_err, Error(""))
	testing.expect(t, named_shape_equal(&decoded, &named))
	for &shape in ([]Shape{Shape_Empty{}, Shape_Point{1.0, -2.5}}) {
		encoded, encode_err := to_bytes(&shape)
		testing.expect(t, encode_err == nil)
		read, read_err := from_slice(Shape, encoded)
		testing.expect_value(t, read_err, Error(""))
		testing.expect(t, shape_equal(&read, &shape))
		shape_destroy(&read)
		delete(encoded, context.allocator)
	}
}

@(test)
tests__a_skipped_fields_own_default_replaces_the_structs :: proc(t: ^testing.T) {
	testkit.begin(t)
	written := Defaulted {
		a = 300,
	}
	bytes_, err := to_bytes(&written)
	defer delete(bytes_, context.allocator)
	testing.expect(t, err == nil)
	read, read_err := from_slice(Defaulted, bytes_)
	testing.expect_value(t, read_err, Error(""))
	testing.expect_value(t, read, Defaulted{a = 300, b = 2, c = 9})
}

@(test)
tests__truncated_input_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	shape := Shape(Shape_Named{name = strings.clone("abc"), sides = slice.clone_to_dynamic([]i32{1, 2})})
	defer shape_destroy(&shape)
	bytes_, err := to_bytes(&shape)
	defer delete(bytes_, context.allocator)
	testing.expect(t, err == nil)
	for end in 0 ..< len(bytes_) {
		read, read_err := from_slice(Shape, bytes_[:end])
		testing.expect(t, read_err != "")
		shape_destroy(&read)
	}
	read, read_err := from_slice(Shape, []u8{9})
	defer shape_destroy(&read)
	testing.expect_value(t, read_err, Error("unknown variant"))
}

// A sequence's length past the bytes left is an error, so a read never
// loops past the input, even for items whose read takes no bytes.
@(test)
tests__a_length_past_the_bytes_left_is_an_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	w := writer_make()
	write_varint(&w, max(u64))
	huge, err := writer_finish(w)
	defer delete(huge)
	testing.expect(t, err == nil)
	count: Count
	parts := [?]any{count}
	counted, counted_err := from_slice_in([dynamic]Counted, huge[:], parts[:])
	delete(counted)
	testing.expect_value(t, counted_err, Error("length too large"))
	testing.expect_value(t, count.count, 0)
	short, short_err := from_slice([dynamic]u8, []u8{3, 1, 2})
	delete(short)
	testing.expect_value(t, short_err, Error("length too large"))
	exact, exact_err := from_slice([dynamic]u8, []u8{2, 1, 2})
	defer delete(exact)
	testing.expect_value(t, exact_err, Error(""))
	testing.expect(t, slice.equal(exact[:], []u8{1, 2}))
}

Count :: struct {
	count: u32,
}

Name :: struct {
	name: string,
}

// Reads as how many it is in the context's count.
@(private = "package")
Counted :: distinct u32

// impl(Wire)
@(private = "package")
counted_write :: proc(self: ^Counted, w: ^Writer) {}

// impl(Wire)
@(private = "package")
counted_read :: proc($T: typeid, r: ^Reader) -> (value: T, ok: bool) where T == Counted {
	count := context_part(r.context_, Count) or_return
	count.count += 1
	return Counted(count.count), true
}

// Values get the context's parts by type.
@(test)
tests__values_ask_the_context_for_their_parts :: proc(t: ^testing.T) {
	testkit.begin(t)
	count: Count
	name := Name {
		name = "name",
	}
	parts := [?]any{name, count}
	read, err := from_slice_in(Tuple2(Counted, Counted), nil, parts[:])
	testing.expect_value(t, err, Error(""))
	testing.expect_value(t, read.a, 1)
	testing.expect_value(t, read.b, 2)
	testing.expect_value(t, count.count, 2)
	_, alone_err := from_slice(Counted, nil)
	testing.expect(t, alone_err != "")

	name_alone := [?]any{name, {}}
	w := writer_make()
	w.context_ = name_alone[:]
	defer writer_destroy(&w)
	shared_name, has_name := context_part(w.context_, Name)
	testing.expect(t, has_name)
	if has_name {
		testing.expect_value(t, shared_name.name, "name")
	}
	_, has_count := context_part(w.context_, Count)
	testing.expect(t, !has_count)
}

@(test)
port__a_context_gives_its_first_part_of_a_type_where_it_is :: proc(t: ^testing.T) {
	testkit.begin(t)
	first, second: Count
	parts := [?]any{Name{}, first, second}
	part, ok := context_part(parts[:], Count)
	testing.expect(t, ok && part == &first)
	_, in_none := context_part(nil, Count)
	testing.expect(t, !in_none)
}

@(test)
tests__varints_past_64_bits_are_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	max_ := make([dynamic]u8)
	defer delete(max_)
	for _ in 0 ..< 9 {
		append(&max_, 0xff)
	}
	append(&max_, 0x01)
	value, err := from_slice(u64, max_[:])
	testing.expect_value(t, err, Error(""))
	testing.expect_value(t, value, max(u64))
	over := make([dynamic]u8)
	defer delete(over)
	for _ in 0 ..< 9 {
		append(&over, 0x80)
	}
	append(&over, 0x02)
	_, over_err := from_slice(u64, over[:])
	testing.expect(t, over_err != "")
}

// The encoding of some values, byte for byte, which the other side of a message relies on.
@(test)
port__lib__values_encode_to_rust_s_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	named := Named(Shape) {
		a = 300,
		b = Shape(Shape_Named{name = strings.clone("x"), sides = slice.clone_to_dynamic([]i32{-1, 2, -300})}),
		c = 9,
	}
	defer named_shape_destroy(&named)
	expect_encoding(t, &named, {172, 2, 1, 2, 1, 120, 3, 1, 4, 215, 4}, named_shape_destroy)
	point := Shape(Shape_Point{1.0, -2.5})
	expect_encoding(t, &point, {1, 0, 0, 128, 63, 0, 0, 32, 192}, shape_destroy)
	empty := Shape(Shape_Empty{})
	expect_encoding(t, &empty, {0}, shape_destroy)

	short := u16(300)
	expect_encoding(t, &short, {172, 2})
	signed := i16(-300)
	expect_encoding(t, &signed, {215, 4})
	least := min(i64)
	expect_encoding(t, &least, {255, 255, 255, 255, 255, 255, 255, 255, 255, 1})
	size := int(1) << 40
	expect_encoding(t, &size, {128, 128, 128, 128, 128, 32})
	euro := '€'
	expect_encoding(t, &euro, {172, 65})
	text := "hé"
	expect_encoding(t, &text, {3, 104, 195, 169}, proc(s: ^string) {delete(s^)})
	duration := 3 * time.Second + 500 * time.Nanosecond
	expect_encoding(t, &duration, {3, 244, 3})
	vec2 := [2]f32{1, -2}
	expect_encoding(t, &vec2, {0, 0, 128, 63, 0, 0, 0, 192})
	options := Tuple2(Maybe(u8), Maybe(u8)){7, nil}
	expect_encoding(t, &options, {1, 7, 0})
	array := [3]u16{1, 200, 40000}
	expect_encoding(t, &array, {1, 200, 1, 192, 184, 2})

	entries := make(map[string]u32)
	defer delete(entries)
	entries["b"] = 2
	entries["a"] = 1
	expect_encoding(t, &entries, {2, 1, 97, 1, 1, 98, 2}, proc(m: ^map[string]u32) {
		for key in m {
			delete(key)
		}
		delete(m^)
	})

	c :: proc(x, y: f64) -> [2]f64 {
		return {x, y}
	}
	ring := geo_types.Line_String(f64) {
		coords = slice.clone_to_dynamic([][2]f64{c(0, 0), c(4, 0), c(0, 4), c(0, 0)}),
	}
	hole := geo_types.Line_String(f64) {
		coords = slice.clone_to_dynamic([][2]f64{c(1, 1), c(2, 1), c(1, 2), c(1, 1)}),
	}
	interiors := make([dynamic]geo_types.Line_String(f64))
	append(&interiors, hole)
	items := make([dynamic]geo_types.Geometry(f64))
	append(&items, geo_types.Point(f64){c(1, 2)})
	append(&items, geo_types.Line(f64){c(0, 0), c(1, 1)})
	append(&items, geo_types.polygon_make(ring, interiors))
	append(&items, geo_types.rect_make(c(3, 1), c(1, 3)))
	append(&items, geo_types.triangle_make(c(0, 0), c(0, 1), c(1, 0)))
	geometry := geo_types.Geometry(f64)(geo_types.Geometry_Collection(f64){geometries = items})
	defer geo_types.geometry_destroy(&geometry)
	// odinfmt: disable
	expect_encoding(t, &geometry, {
		7, 5, 0, 0, 0, 0, 0, 0, 0, 240, 63, 0, 0, 0, 0, 0, 0, 0, 64, 1, 0, 0, 0, 0,
		0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 240, 63, 0, 0, 0, 0,
		0, 0, 240, 63, 3, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
		0, 0, 0, 0, 16, 64, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
		0, 0, 0, 0, 16, 64, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 4,
		0, 0, 0, 0, 0, 0, 240, 63, 0, 0, 0, 0, 0, 0, 240, 63, 0, 0, 0, 0, 0, 0, 0, 64,
		0, 0, 0, 0, 0, 0, 240, 63, 0, 0, 0, 0, 0, 0, 240, 63, 0, 0, 0, 0, 0, 0, 0, 64,
		0, 0, 0, 0, 0, 0, 240, 63, 0, 0, 0, 0, 0, 0, 240, 63, 8, 0, 0, 0, 0, 0, 0, 240,
		63, 0, 0, 0, 0, 0, 0, 240, 63, 0, 0, 0, 0, 0, 0, 8, 64, 0, 0, 0, 0, 0, 0, 8,
		64, 9, 0, 0, 0, 0, 0, 0, 240, 63, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
		0, 0, 0, 0, 0, 0, 0, 0, 240, 63, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
		0, 0,
	}, proc(g: ^geo_types.Geometry(f64)) {geo_types.geometry_destroy(g)})
	// odinfmt: enable
}

// A read that fails partway, wherever the message is cut, frees what it had
// read (the runner fails on a leak), and so does one that repeats a key.
@(test)
port__lib__a_failed_read_frees_what_it_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	texts := make([dynamic]string)
	defer delete(texts)
	append(&texts, "one", "two", "three")
	expect_cut_reads_fail(t, &texts)
	expect_cut_reads_fail(t, &[]string{"one", "two"})
	expect_cut_reads_fail(t, &[2]string{"one", "two"})
	nested := make([dynamic][dynamic]u64)
	defer delete(nested)
	numbers := make([dynamic]u64)
	defer delete(numbers)
	append(&numbers, 1, 2, 300)
	append(&nested, numbers, numbers)
	expect_cut_reads_fail(t, &nested)
	expect_cut_reads_fail(t, &Tuple1([2]string){{"one", "two"}})
	expect_cut_reads_fail(t, &Tuple2(Maybe(string), u8){"one", 1})
	expect_cut_reads_fail(t, &Tuple2(Tuple1(string), u8){{"one"}, 1})
	expect_cut_reads_fail(t, &Tuple2(Tuple2(string, string), u8){{"one", "two"}, 1})
	expect_cut_reads_fail(t, &Tuple3(string, []string, u8){"one", {"two"}, 1})
	expect_cut_reads_fail(t, &Tuple2(Tuple3(string, string, string), u8){{"one", "two", "three"}, 1})
	expect_cut_reads_fail(t, &Tuple4(string, string, string, string){"one", "two", "three", "four"})
	expect_cut_reads_fail(t, &Tuple2(Tuple4(string, string, string, string), u8){{"one", "two", "three", "four"}, 1})

	lines := make(map[string][dynamic]string)
	defer delete(lines)
	lines["a"] = texts
	lines["b"] = texts
	expect_cut_reads_fail(t, &lines)
	expect_cut_reads_fail(t, &Tuple2(map[string][dynamic]string, u8){lines, 1})
	names := make(map[string]struct{})
	defer delete(names)
	names["a"] = {}
	names["b"] = {}
	expect_cut_reads_fail(t, &names)

	coords := slice.clone_to_dynamic([][2]f64{{0, 0}, {4, 0}, {0, 4}, {0, 0}})
	defer delete(coords)
	line := geo_types.Line_String(f64){coords}
	expect_cut_reads_fail(t, &[]geo_types.Line_String(f64){line, line})
	polygon := geo_types.Polygon(f64) {
		exterior  = line,
		interiors = make([dynamic]geo_types.Line_String(f64), context.temp_allocator),
	}
	append(&polygon.interiors, line)
	expect_cut_reads_fail(t, &[]geo_types.Polygon(f64){polygon, polygon})
	expect_cut_reads_fail(t, &[]geo_types.Geometry(f64){line, polygon, line})

	// A repeated key keeps the map's; the value read last replaces the other.
	repeated := []u8{2, 1, 'a', 1, 1, 'x', 1, 'a', 1, 1, 'y'}
	r := Reader {
		bytes = repeated,
	}
	m, m_ok := map_read(map[string][dynamic]string, &r)
	testing.expect(t, m_ok && len(m) == 1 && slice.equal(m["a"][:], []string{"y"}))
	read_destroy(&m)
	r = {
		bytes = repeated,
	}
	m, m_ok = sorted_map_read(map[string][dynamic]string, &r)
	testing.expect(t, m_ok && len(m) == 1 && slice.equal(m["a"][:], []string{"y"}))
	read_destroy(&m)
	repeated_names := []u8{2, 1, 'a', 1, 'a'}
	r = {
		bytes = repeated_names,
	}
	set, set_ok := map_read(map[string]struct{}, &r)
	testing.expect(t, set_ok && len(set) == 1)
	read_destroy(&set)
	r = {
		bytes = repeated_names,
	}
	set, set_ok = set_read(map[string]struct{}, &r)
	testing.expect(t, set_ok && len(set) == 1)
	read_destroy(&set)
	for end in 0 ..< len(repeated) {
		r = {
			bytes = repeated[:end],
		}
		_, m_ok = sorted_map_read(map[string][dynamic]string, &r)
		testing.expectf(t, !m_ok, "%v bytes", end)
	}
	for end in 0 ..< len(repeated_names) {
		r = {
			bytes = repeated_names[:end],
		}
		_, set_ok = set_read(map[string]struct{}, &r)
		testing.expectf(t, !set_ok, "%v bytes", end)
		r = {
			bytes = repeated_names[:end],
		}
		_, set_ok = map_read(map[string]struct{}, &r)
		testing.expectf(t, !set_ok, "%v bytes", end)
	}
}

// Checks that each prefix of `value`'s bytes is an error.
expect_cut_reads_fail :: proc(t: ^testing.T, value: ^$T, loc := #caller_location) {
	encoded, err := to_bytes(value)
	defer delete(encoded, context.allocator)
	testing.expect(t, err == nil, loc = loc)
	for end in 0 ..< len(encoded) {
		read, read_err := from_slice(T, encoded[:end])
		testing.expectf(t, read_err != "", "%v bytes", end, loc = loc)
		read_destroy(&read)
	}
	read, read_err := from_slice(T, encoded)
	testing.expect_value(t, read_err, Error(""), loc = loc)
	read_destroy(&read)
}

// A signed byte is one byte, its two's complement, and a unit is none.
@(test)
port__lib__a_signed_byte_and_a_unit_read_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	least, minus_two := min(i8), i8(-2)
	expect_encoding(t, &least, {0x80})
	expect_encoding(t, &minus_two, {0xfe})
	unit: struct{}
	expect_encoding(t, &unit, {})
}

// Checks that `value` encodes to `want`, and that `want` reads back as a value
// that encodes to `want` again; `destroy` frees what a read value owns.
expect_encoding :: proc(
	t: ^testing.T,
	value: ^$T,
	want: []u8,
	destroy: proc(value: ^T) = nil,
	loc := #caller_location,
) {
	got, err := to_bytes(value)
	defer delete(got, context.allocator)
	testing.expect(t, err == nil, loc = loc)
	testing.expectf(t, slice.equal(got, want), "got %v, want %v", got, want, loc = loc)
	back, read_err := from_slice(T, want)
	defer if destroy != nil {
		destroy(&back)
	}
	testing.expect_value(t, read_err, Error(""), loc = loc)
	again, again_err := to_bytes(&back)
	defer delete(again, context.allocator)
	testing.expect(t, again_err == nil, loc = loc)
	testing.expectf(t, slice.equal(again, want), "read back as %v", again, loc = loc)
}
