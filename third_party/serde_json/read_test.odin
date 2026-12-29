#+test
#+private file
package mln_third_party_serde_json

import "base:runtime"
import "core:slice"
import "core:testing"

import "mln:support/testkit"

Point :: struct {
	x:     f64,
	label: Maybe(string), // Owned.
	tags:  [dynamic]string, // Owned, as each string is.
}

point_destroy :: proc(self: ^Point, allocator := context.allocator) {
	if label, ok := self.label.?; ok {
		delete(label, allocator)
	}
	tags_destroy(&self.tags, allocator)
	self^ = {}
}

tags_destroy :: proc(tags: ^[dynamic]string, allocator: runtime.Allocator) {
	for tag in tags {
		delete(tag, allocator)
	}
	delete(tags^)
}

point_read :: proc(source: Source, allocator: runtime.Allocator, deny_unknown: bool) -> (point: Point, err: Error) {
	fields := []Field{{"x", .Required}, {"label", .Nullable}, {"tags", .Optional}}
	r := struct_reader_begin(source, "struct Point", fields, deny_unknown = deny_unknown) or_return
	for field, value in struct_reader_next(&r) {
		switch field {
		case "x":
			point.x, r.err = read_f64(value)
		case "label":
			point.label, r.err = read_maybe(value, read_string, allocator)
		case "tags":
			point.tags, r.err = read_list(value, read_string, nil, allocator)
		}
	}
	if err = struct_reader_end(&r); err != nil {
		point_destroy(&point, allocator)
		return {}, err
	}
	return point, nil
}

point_from_json :: proc(source: Source, allocator := context.allocator) -> (point: Point, err: Error) {
	return point_read(source, allocator, false)
}

strict_point_from_json :: proc(source: Source, allocator := context.allocator) -> (point: Point, err: Error) {
	return point_read(source, allocator, true)
}

// The error of reading `text` with `read`, or the empty text.
document_error :: proc(
	text: string,
	read: proc(source: Source, allocator: runtime.Allocator) -> (Point, Error),
) -> string {
	point, err := read_document(text, read)
	defer point_destroy(&point)
	return "" if err == nil else error_text(err)
}

// What reads the text again once it is a value, or a value that was put aside.
value_errors :: proc(
	t: ^testing.T,
	text: string,
	read: proc(source: Source, allocator: runtime.Allocator) -> ($T, Error),
) -> (
	of_value, of_content: string,
) {
	value, parse_err := from_str(text, context.temp_allocator)
	testing.expect(t, parse_err == nil, text)
	_, value_err := read(value, context.temp_allocator)
	_, content_err := read(Content(value), context.temp_allocator)
	return "" if value_err == nil else error_text(value_err), "" if content_err == nil else error_text(content_err)
}

@(test)
port__read__a_struct_reads_from_an_object_and_an_array :: proc(t: ^testing.T) {
	testkit.begin(t)
	for text in ([]string{`{"tags": ["a", "b"], "z": [{}], "label": "p", "x": 2}`, `[2, "p", ["a", "b"]]`}) {
		point, err := read_document(text, point_from_json)
		defer point_destroy(&point)
		testing.expect(t, err == nil, text)
		testing.expect_value(t, point.x, 2)
		testing.expect_value(t, point.label.? or_else "", "p")
		testing.expect_value(t, len(point.tags), 2)
	}
}

@(test)
port__read__a_field_left_out_is_an_error_by_its_kind :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, document_error(`{"x": 2}`, point_from_json), "")
	testing.expect_value(t, document_error(`[2, null]`, point_from_json), "")
	testing.expect_value(t, document_error(`{}`, point_from_json), "missing field `x` at line 1 column 2")
	testing.expect_value(
		t,
		document_error(`[2]`, point_from_json),
		"invalid length 1, expected struct Point with 3 elements at line 1 column 3",
	)
}

@(test)
port__read__a_bad_document_frees_what_it_read_and_says_where :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(
		t,
		document_error(`{"label": "p", "tags": ["a", 3], "x": 2}`, point_from_json),
		"invalid type: integer `3`, expected a string at line 1 column 30",
	)
	testing.expect_value(
		t,
		document_error(`{"label": "p", "label": "q"}`, point_from_json),
		"duplicate field `label` at line 1 column 22",
	)
	testing.expect_value(
		t,
		document_error(`{"x": 2, "label": "p"} 1`, point_from_json),
		"trailing characters at line 1 column 24",
	)
	testing.expect_value(
		t,
		document_error(`{"x": 2, "y": 3}`, strict_point_from_json),
		"unknown field `y`, expected one of `x`, `label`, `tags` at line 1 column 12",
	)
}

// serde and serde_json word the same mistake differently in a value.
@(test)
port__read__a_value_put_aside_has_its_own_errors :: proc(t: ^testing.T) {
	testkit.begin(t)
	of_value, of_content := value_errors(t, `[1, 2, 3]`, read_vector2f64)
	testing.expect_value(t, of_value, "invalid length 3, expected fewer elements in array")
	testing.expect_value(t, of_content, "invalid length 3, expected 2 elements in sequence")

	unit :: proc(source: Source, allocator: runtime.Allocator) -> (index: int, err: Error) {
		return read_unit_variant(source, {"a", "b"})
	}
	of_value, of_content = value_errors(t, `{"b": {}}`, unit)
	testing.expect_value(t, of_value, "invalid type: map, expected unit")
	testing.expect_value(t, of_content, "")
}

@(test)
port__read__a_boxed_value_is_from_the_reader_s_allocator :: proc(t: ^testing.T) {
	testkit.begin(t)
	boxed_from_json :: proc(source: Source, allocator := context.allocator) -> (point: ^Point, err: Error) {
		return read_box(source, point_from_json, allocator)
	}
	point, err := read_document(`{"x": 2, "label": "p"}`, boxed_from_json)
	testing.expect(t, err == nil)
	if testing.expect(t, point != nil) {
		testing.expect_value(t, point.label.? or_else "", "p")
		point_destroy(point)
		free(point)
	}
	bad, bad_err := read_document(`{"label": "p"}`, boxed_from_json)
	testing.expect(t, bad == nil && bad_err != nil)
}

@(test)
port__read__a_slice_has_the_items_of_its_array :: proc(t: ^testing.T) {
	testkit.begin(t)
	strings_from_json :: proc(source: Source, allocator := context.allocator) -> (items: []string, err: Error) {
		return read_slice(source, read_string, nil, allocator)
	}
	items, err := read_document(`["a", "b"]`, strings_from_json)
	testing.expect(t, err == nil)
	testing.expect(t, slice.equal(items, []string{"a", "b"}))
	for item in items {
		delete(item)
	}
	delete(items)
	bad, bad_err := read_document(`["a", 1]`, strings_from_json)
	testing.expect(t, bad == nil && bad_err != nil)
}
