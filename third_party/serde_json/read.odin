package mln_third_party_serde_json

// Reads JSON into a caller's types, with serde's messages and serde_json's
// positions in the errors.
//
// A type's reader is a proc of the shape of `read_string`: it takes a `Source`
// and the allocator of what it returns, and has freed what it read when it
// returns an error. The reader of a struct walks its fields:
//
//	point_from_json :: proc(source: Source, allocator := context.allocator) -> (point: Point, err: Error) {
//		r := struct_reader_begin(source, "struct Point", {{"x", .Required}, {"label", .Nullable}}) or_return
//		for field, value in struct_reader_next(&r) {
//			switch field {
//			case "x":
//				point.x, r.err = read_f64(value)
//			case "label":
//				point.label, r.err = read_maybe(value, read_string, allocator)
//			}
//		}
//		if err = struct_reader_end(&r); err != nil {
//			point_destroy(&point, allocator)
//			return {}, err
//		}
//		return point, nil
//	}
//
// Errors live in temp memory.

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"

// What a value is read from: JSON text, or a value that was read before its
// type was known, whose errors have no position.
Source :: union #no_nil {
	^Deserializer, // Borrowed: valid for the read.
	Value, // Borrowed: valid for the read.
	Content, // Borrowed: valid for the read.
}

// A value that the reader of a flattened field or a tagged enum put aside. Its
// objects keep every member as written, and it words a few errors in its own way.
Content :: distinct Value

// Reads `text`, which must be one JSON value with only whitespace around it,
// with `read`.
@(require_results)
read_document :: proc(
	text: string,
	read: proc(source: Source, allocator: runtime.Allocator) -> ($T, Error),
	allocator := context.allocator,
) -> (
	value: T,
	err: Error,
) {
	// Nothing here can free a `T`, so whether anything follows the value is found
	// first, from the grammar alone, and such a value is read into temp memory.
	trailing: Error
	{
		probe := deserializer_from_str(text, context.temp_allocator)
		defer deserializer_destroy(&probe)
		if deserializer_ignore_value(&probe) == nil {
			trailing = deserializer_end(&probe)
		}
	}
	d := deserializer_from_str(text, context.temp_allocator)
	defer deserializer_destroy(&d)
	if trailing != nil {
		_, err = read(&d, context.temp_allocator)
		return {}, err if err != nil else trailing
	}
	return read(&d, allocator)
}

// `allocator` is not used: every reader takes one, as `read_maybe` and the like
// call it.
@(require_results)
read_bool :: proc(source: Source, allocator := context.allocator) -> (value: bool, err: Error) {
	EXPECTED :: "a boolean"
	d, streaming := source.(^Deserializer)
	if !streaming {
		held := source_value(source)
		ok: bool
		if value, ok = held.(bool); !ok {
			return false, error_invalid_type(value_unexpected(held), EXPECTED)
		}
		return value, nil
	}
	c, ok := deserializer_parse_whitespace(d)
	if !ok {
		return false, deserializer_peek_error(d, .Eof_While_Parsing_Value)
	}
	switch c {
	case 't':
		deserializer_eat_char(d)
		deserializer_parse_ident(d, "rue") or_return
		return true, nil
	case 'f':
		deserializer_eat_char(d)
		deserializer_parse_ident(d, "alse") or_return
		return false, nil
	}
	return false, deserializer_peek_invalid_type(d, EXPECTED)
}

// Returns memory from `allocator`.
@(require_results)
read_string :: proc(source: Source, allocator := context.allocator) -> (value: string, err: Error) {
	return read_text(source, "a string", allocator)
}

// A string whose errors say that a path was expected. Returns memory from
// `allocator`.
@(require_results)
read_path :: proc(source: Source, allocator := context.allocator) -> (value: string, err: Error) {
	return read_text(source, "path string", allocator)
}

@(private = "file")
read_text :: proc(source: Source, expected: string, allocator: runtime.Allocator) -> (value: string, err: Error) {
	if d, streaming := source.(^Deserializer); streaming {
		text := deserializer_str(d, expected) or_return
		return strings.clone(text, allocator), nil
	}
	held := source_value(source)
	text, ok := held.(string)
	if !ok {
		return "", error_invalid_type(value_unexpected(held), expected)
	}
	return strings.clone(text, allocator), nil
}

// A number as it is written: a `u64`, an `i64` or an `f64`. `expected` names
// the type that the caller wants.
@(require_results)
read_number :: proc(source: Source, expected: string) -> (n: Value, err: Error) {
	if d, streaming := source.(^Deserializer); streaming {
		number := deserializer_number(d, expected) or_return
		return number_value(number), nil
	}
	n = source_value(source)
	if !value_is_number(n) {
		return nil, error_invalid_type(value_unexpected(n), expected)
	}
	return n, nil
}

// Any number, rounded. `allocator` is not used, as in `read_bool`.
@(require_results)
read_f64 :: proc(source: Source, allocator := context.allocator) -> (value: f64, err: Error) {
	n := read_number(source, "f64") or_return
	value, _ = value_as_f64(n)
	return value, nil
}

// Any number, rounded once. `allocator` is not used, as in `read_bool`.
@(require_results)
read_f32 :: proc(source: Source, allocator := context.allocator) -> (value: f32, err: Error) {
	n := read_number(source, "f32") or_return
	#partial switch x in n {
	case u64:
		value = f32(x)
	case i64:
		value = f32(x)
	case f64:
		value = f32(x)
	}
	return value, nil
}

// `allocator` is not used, as in `read_bool`.
@(require_results)
read_u8 :: proc(source: Source, allocator := context.allocator) -> (value: u8, err: Error) {
	n := read_unsigned(source, "u8", u64(max(u8))) or_return
	return u8(n), nil
}

// `allocator` is not used, as in `read_bool`.
@(require_results)
read_u32 :: proc(source: Source, allocator := context.allocator) -> (value: u32, err: Error) {
	n := read_unsigned(source, "u32", u64(max(u32))) or_return
	return u32(n), nil
}

// `allocator` is not used, as in `read_bool`.
@(require_results)
read_u64 :: proc(source: Source, allocator := context.allocator) -> (value: u64, err: Error) {
	return read_unsigned(source, "u64", max(u64))
}

// A whole number from 0; one past `int` is as many as there can be.
// `allocator` is not used, as in `read_bool`.
@(require_results)
read_count :: proc(source: Source, allocator := context.allocator) -> (value: int, err: Error) {
	n := read_unsigned(source, "usize", max(u64)) or_return
	return int(min(n, u64(max(int)))), nil
}

// `allocator` is not used, as in `read_bool`.
@(require_results)
read_i64 :: proc(source: Source, allocator := context.allocator) -> (value: i64, err: Error) {
	n := read_number(source, "i64") or_return
	ok: bool
	if value, ok = value_as_i64(n); !ok {
		return 0, error_not_integer(source, n, "i64")
	}
	return value, nil
}

@(private = "file")
read_unsigned :: proc(source: Source, expected: string, most: u64) -> (value: u64, err: Error) {
	n := read_number(source, expected) or_return
	ok: bool
	if value, ok = n.(u64); !ok || value > most {
		return 0, error_not_integer(source, n, expected)
	}
	return value, nil
}

// `n` is not of the integer type `expected`: a float, or out of its range.
@(private = "file")
error_not_integer :: proc(source: Source, n: Value, expected: string) -> Error {
	if _, ok := n.(f64); ok {
		return source_fix_position(source, error_invalid_type(value_unexpected(n), expected))
	}
	return source_fix_position(source, error_invalid_value(value_unexpected(n), expected))
}

// Any JSON. Returns memory from `allocator`; free it with `value_destroy`.
@(require_results)
read_value :: proc(source: Source, allocator := context.allocator) -> (value: Value, err: Error) {
	d, streaming := source.(^Deserializer)
	if !streaming {
		return value_clone(source_value(source), allocator), nil
	}
	tree := d.parser.allocator
	d.parser.allocator = allocator
	value, err = deserializer_any_value(d)
	d.parser.allocator = tree
	return value, err
}

// Any JSON, put aside to be read once its type is known. Returns temp memory,
// or what `source` borrows.
@(require_results)
read_content :: proc(source: Source) -> (content: Content, err: Error) {
	d, streaming := source.(^Deserializer)
	if !streaming {
		return Content(source_value(source)), nil
	}
	value: Value
	value, err = content_value(d)
	return Content(value), err
}

// Expects a null; `expected` says what for.
@(require_results)
read_null :: proc(source: Source, expected: string) -> Error {
	d, streaming := source.(^Deserializer)
	if !streaming {
		if value := source_value(source); value != nil {
			return error_invalid_type(value_unexpected(value), expected)
		}
		return nil
	}
	// The error of an array or object is where its first element or member is.
	switch c, _ := deserializer_parse_whitespace(d); c {
	case '[':
		deserializer_begin_seq(d, expected) or_return
		return deserializer_finish_seq(d, error_invalid_type(Unexpected_Seq{}, expected))
	case '{':
		deserializer_begin_map(d, expected) or_return
		return deserializer_finish_map(d, error_invalid_type(Unexpected_Map{}, expected))
	}
	return deserializer_unit(d, expected)
}

// Whether a value follows; a null is read.
@(require_results)
read_option :: proc(source: Source) -> (present: bool, err: Error) {
	if d, streaming := source.(^Deserializer); streaming {
		return deserializer_option(d)
	}
	return source_value(source) != nil, nil
}

// Nil for a null, else what `read` reads.
@(require_results)
read_maybe :: proc(
	source: Source,
	read: proc(source: Source, allocator: runtime.Allocator) -> ($T, Error),
	allocator := context.allocator,
) -> (
	value: Maybe(T),
	err: Error,
) {
	if !(read_option(source) or_return) {
		return nil, nil
	}
	return read(source, allocator) or_return, nil
}

// A value in a block of its own. Returns memory from `allocator`: free the value,
// then the block.
@(require_results)
read_box :: proc(
	source: Source,
	read: proc(source: Source, allocator: runtime.Allocator) -> ($T, Error),
	allocator := context.allocator,
) -> (
	value: ^T,
	err: Error,
) {
	return new_clone(read(source, allocator) or_return, allocator), nil
}

// An array of any length, each element read with `read`. Returns memory from
// `allocator`; an error frees the elements with `destroy`, which is nil when
// they are strings, own nothing or go with their allocator.
@(require_results)
read_list :: proc(
	source: Source,
	read: proc(source: Source, allocator: runtime.Allocator) -> ($T, Error),
	destroy: proc(item: ^T, allocator: runtime.Allocator),
	allocator := context.allocator,
) -> (
	list: [dynamic]T,
	err: Error,
) {
	r := seq_reader_begin(source, "a sequence") or_return
	list = make([dynamic]T, allocator)
	for element in seq_reader_next(&r) {
		item: T
		if item, r.err = read(element, allocator); r.err != nil {
			break
		}
		append(&list, item)
	}
	if err = seq_reader_end(&r); err != nil {
		for &item in list {
			if destroy != nil {
				destroy(&item, allocator)
			} else {
				when T == string {
					delete(item, allocator)
				}
			}
		}
		delete(list)
		return nil, err
	}
	return list, nil
}

// `read_list`, for a list that doesn't grow. Free the slice with `delete`.
@(require_results)
read_slice :: proc(
	source: Source,
	read: proc(source: Source, allocator: runtime.Allocator) -> ($T, Error),
	destroy: proc(item: ^T, allocator: runtime.Allocator),
	allocator := context.allocator,
) -> (
	items: []T,
	err: Error,
) {
	list := read_list(source, read, destroy, allocator) or_return
	return list[:], nil
}

// An array of `N` elements that own nothing. `expected` names it in errors,
// such as "an array of length 2".
@(require_results)
read_array :: proc(
	source: Source,
	expected: string,
	$N: int,
	read: proc(source: Source, allocator: runtime.Allocator) -> ($T, Error),
	allocator := context.allocator,
) -> (
	array: [N]T,
	err: Error,
) {
	r := seq_reader_begin(source, expected) or_return
	for &value, i in array {
		element, ok := seq_reader_next(&r)
		if !ok {
			if r.err == nil {
				r.err = error_invalid_length(i, expected)
			}
			break
		}
		value, r.err = read(element, allocator)
	}
	if err = seq_reader_end(&r); err != nil {
		return {}, err
	}
	return array, nil
}

// `allocator` is not used, as in `read_bool`.
@(require_results)
read_vector2f64 :: proc(source: Source, allocator := context.allocator) -> (value: [2]f64, err: Error) {
	return read_array(source, "an array of length 2", 2, read_f64)
}

// An enum whose values are called `names` in JSON.
@(require_results)
read_enum :: proc(source: Source, names: ^[$E]string) -> (value: E, err: Error) {
	index := read_unit_variant(source, slice.enumerated_array(names)) or_return
	return E(index), nil
}

// The index in `variants` of an enum's variant that has no payload: its name,
// or an object of its name and a null.
@(require_results)
read_unit_variant :: proc(source: Source, variants: []string) -> (index: int, err: Error) {
	r := variant_reader_begin(source, variants) or_return
	variant_reader_unit(&r)
	variant_reader_end(&r) or_return
	return r.index, nil
}

// The elements of an array. Between `seq_reader_begin` and `seq_reader_end`,
// each `seq_reader_next` gives the next element, which the caller reads whole,
// putting its error in `err`; an `err` ends the elements.
Seq_Reader :: struct {
	source: Source,
	first:  bool, // no element read yet
	count:  int, // elements given
	err:    Error,
}

// `expected` says in errors what the array is read for.
@(require_results)
seq_reader_begin :: proc(source: Source, expected: string) -> (r: Seq_Reader, err: Error) {
	if d, streaming := source.(^Deserializer); streaming {
		deserializer_begin_seq(d, expected) or_return
	} else if value := source_value(source); !value_is_array(value) {
		return {}, error_invalid_type(value_unexpected(value), expected)
	}
	return Seq_Reader{source = source, first = true}, nil
}

@(require_results)
seq_reader_next :: proc(r: ^Seq_Reader) -> (element: Source, ok: bool) {
	if r.err != nil {
		return
	}
	if d, streaming := r.source.(^Deserializer); streaming {
		more: bool
		more, r.err = deserializer_seq_has_next_element(d, &r.first)
		if r.err != nil || !more {
			return
		}
		element = d
	} else {
		value := value_get_index(source_value(r.source), r.count) or_return
		element = source_child(r.source, value)
	}
	r.count += 1
	return element, true
}

// The error of the whole read: `r.err`, else the one of elements left over.
@(require_results)
seq_reader_end :: proc(r: ^Seq_Reader) -> Error {
	if d, streaming := r.source.(^Deserializer); streaming {
		return deserializer_finish_seq(d, r.err)
	}
	if r.err != nil {
		return r.err
	}
	array, _ := source_value(r.source).(Array)
	if len(array) == r.count {
		return nil
	}
	if _, ok := r.source.(Content); ok {
		return error_invalid_length(len(array), fmt.tprintf("%s in sequence", elements(r.count)))
	}
	return error_invalid_length(len(array), "fewer elements in array")
}

// The members of an object. Between `map_reader_begin` and `map_reader_end`,
// each `map_reader_next` gives the next key, in temp memory or borrowed from the
// source, and its value, which the caller reads whole, putting its error in
// `err`; an `err` ends the members. A key can come more than once.
Map_Reader :: struct {
	source: Source,
	first:  bool, // no member read yet
	count:  int, // members given
	err:    Error,
}

// `expected` says in errors what the object is read for.
@(require_results)
map_reader_begin :: proc(source: Source, expected: string) -> (r: Map_Reader, err: Error) {
	if d, streaming := source.(^Deserializer); streaming {
		deserializer_begin_map(d, expected) or_return
	} else if value := source_value(source); !value_is_object(value) {
		return {}, error_invalid_type(value_unexpected(value), expected)
	}
	return Map_Reader{source = source, first = true}, nil
}

@(require_results)
map_reader_next :: proc(r: ^Map_Reader) -> (key: string, value: Source, ok: bool) {
	if r.err != nil {
		return
	}
	if key, ok, r.err = map_reader_next_key(r); !ok {
		return
	}
	value, r.err = map_reader_next_value(r)
	return key, value, r.err == nil
}

// The error of the whole read.
@(require_results)
map_reader_end :: proc(r: ^Map_Reader) -> Error {
	if d, streaming := r.source.(^Deserializer); streaming {
		return deserializer_finish_map(d, r.err)
	}
	return r.err
}

@(private = "file")
map_reader_next_key :: proc(r: ^Map_Reader) -> (key: string, ok: bool, err: Error) {
	if d, streaming := r.source.(^Deserializer); streaming {
		if more := deserializer_map_has_next_key(d, &r.first) or_return; !more {
			return
		}
		key = deserializer_map_key(d) or_return
	} else {
		object, _ := source_value(r.source).(Object)
		if r.count == len(object) {
			return
		}
		key = object[r.count].key
	}
	r.count += 1
	return key, true, nil
}

// The value of the key that `map_reader_next_key` gave last.
@(private = "file")
map_reader_next_value :: proc(r: ^Map_Reader) -> (value: Source, err: Error) {
	if d, streaming := r.source.(^Deserializer); streaming {
		deserializer_parse_object_colon(d) or_return
		return d, nil
	}
	object, _ := source_value(r.source).(Object)
	return source_child(r.source, object[r.count - 1].value), nil
}

// A field of a struct, as its reader sees it.
Field :: struct {
	name: string, // in JSON
	kind: Field_Kind,
}

// What it means that a field is left out.
Field_Kind :: enum {
	// An error.
	Required,
	// Nil in an object; an error in an array, whose elements have no names.
	Nullable,
	// The field's default.
	Optional,
}

// The fields of a struct, or of an enum variant that is one, from an object's
// members or from an array's elements in the order of the fields. Between
// `struct_reader_begin` and `struct_reader_end`, each `struct_reader_next` gives
// a field that is present, whose value the caller reads whole, putting its error
// in `err`; an `err` ends the fields. A field that is never given keeps its
// default.
Struct_Reader :: struct {
	expecting:    string, // "struct <name>" or "struct variant <enum>::<name>"
	fields:       []Field, // Borrowed: valid until the read ends.
	// Where the members that no field has go, as written: into temp memory. Nil:
	// they are skipped.
	rest:         ^Object, // Borrowed: valid until the read ends.
	deny_unknown: bool,
	seen:         bit_set[0 ..< 64],
	seq:          Maybe(Seq_Reader), // of an array
	members:      Map_Reader, // of an object
	err:          Error,
}

// With `rest`, only an object is a struct, and with `deny_unknown` a member that
// no field has is an error.
@(require_results)
struct_reader_begin :: proc(
	source: Source,
	expecting: string,
	fields: []Field,
	rest: ^Object = nil,
	deny_unknown := false,
) -> (
	r: Struct_Reader,
	err: Error,
) {
	r = Struct_Reader {
		expecting    = expecting,
		fields       = fields,
		rest         = rest,
		deny_unknown = deny_unknown,
	}
	if source_is_array(source) && rest == nil {
		r.seq = seq_reader_begin(source, expecting) or_return
	} else {
		r.members = map_reader_begin(source, expecting) or_return
	}
	return r, nil
}

@(require_results)
struct_reader_next :: proc(r: ^Struct_Reader) -> (field: string, value: Source, ok: bool) {
	if r.err != nil {
		return
	}
	if seq, is_seq := &r.seq.?; is_seq {
		if seq.count == len(r.fields) {
			return
		}
		if value, ok = seq_reader_next(seq); ok {
			return r.fields[seq.count - 1].name, value, true
		}
		if r.err = seq.err; r.err != nil {
			return
		}
		for f, i in r.fields[seq.count:] {
			if f.kind != .Optional {
				expected := fmt.tprintf("%s with %s", r.expecting, elements(len(r.fields)))
				r.err = error_invalid_length(seq.count + i, expected)
				break
			}
		}
		return
	}
	for {
		key: string
		if key, ok, r.err = map_reader_next_key(&r.members); !ok {
			break
		}
		index := -1
		for f, i in r.fields {
			if f.name == key {
				index = i
				break
			}
		}
		if index < 0 && r.deny_unknown {
			names := make([dynamic]string, 0, len(r.fields), context.temp_allocator)
			for f in r.fields {
				append(&names, f.name)
			}
			r.err = error_unknown_field(key, names[:])
			return "", {}, false
		}
		if index >= 0 && index in r.seen {
			r.err = error_duplicate_field(key)
			return "", {}, false
		}
		if value, r.err = map_reader_next_value(&r.members); r.err != nil {
			return "", {}, false
		}
		if index >= 0 {
			r.seen += {index}
			return r.fields[index].name, value, true
		}
		if r.rest != nil {
			content: Content
			content, r.err = read_content(value)
			append(r.rest, Member{key, Value(content)})
		} else if d, streaming := value.(^Deserializer); streaming {
			r.err = deserializer_ignore_value(d)
		}
		if r.err != nil {
			return "", {}, false
		}
	}
	if r.err == nil {
		for f, i in r.fields {
			if f.kind == .Required && i not_in r.seen {
				r.err = error_missing_field(f.name)
				break
			}
		}
	}
	return "", {}, false
}

// The error of the whole read; when it is not nil, the caller frees the fields
// it read.
@(require_results)
struct_reader_end :: proc(r: ^Struct_Reader) -> Error {
	if seq, is_seq := &r.seq.?; is_seq {
		seq.err = r.err
		return seq_reader_end(seq)
	}
	r.members.err = r.err
	return map_reader_end(&r.members)
}

// The variant of an enum: its name, or an object of its name and its payload.
// After `variant_reader_begin`, the caller calls `variant_reader_unit`, or
// `variant_reader_value` and reads the payload whole, putting its error in
// `err`, then `variant_reader_end`.
Variant_Reader :: struct {
	source: Source,
	index:  int, // in the variants
	value:  Maybe(Source), // nil: only the name
	err:    Error,
}

@(require_results)
variant_reader_begin :: proc(source: Source, variants: []string) -> (r: Variant_Reader, err: Error) {
	r.source = source
	d, streaming := source.(^Deserializer)
	if !streaming {
		held := source_value(source)
		#partial switch value in held {
		case Object:
			if len(value) != 1 {
				return r, error_invalid_value(Unexpected_Map{}, "map with a single key")
			}
			r.index = variant_index(value[0].key, variants) or_return
			r.value = source_child(source, value[0].value)
			return r, nil
		case string:
			r.index, err = variant_index(value, variants)
			return r, err
		}
		return r, error_invalid_type(value_unexpected(held), "string or map")
	}
	c, ok := deserializer_parse_whitespace(d)
	if !ok {
		return r, deserializer_peek_error(d, .Eof_While_Parsing_Value)
	}
	switch c {
	case '{':
		deserializer_enter_recursion(d) or_return
		deserializer_eat_char(d)
		next, more := deserializer_parse_whitespace(d)
		switch {
		case !more:
			return r, deserializer_peek_error(d, .Eof_While_Parsing_Object)
		case next == '}':
			return r, deserializer_peek_error(d, .Expected_Some_Value)
		case next != '"':
			return r, deserializer_peek_error(d, .Key_Must_Be_A_String)
		}
		name := deserializer_map_key(d) or_return
		r.index, err = variant_index(name, variants)
		deserializer_fix_position(d, err) or_return
		deserializer_parse_object_colon(d) or_return
		r.value = source
		return r, nil
	case '"':
		name := deserializer_str(d, "variant identifier") or_return
		r.index, err = variant_index(name, variants)
		return r, deserializer_fix_position(d, err)
	}
	return r, deserializer_peek_error(d, .Expected_Some_Value)
}

// Expects no payload, or a null.
variant_reader_unit :: proc(r: ^Variant_Reader) {
	EXPECTED :: "unit"
	source, ok := r.value.?
	if !ok {
		return
	}
	if d, streaming := source.(^Deserializer); streaming {
		r.err = deserializer_unit(d, EXPECTED)
		return
	}
	value := source_value(source)
	if _, is_content := source.(Content); is_content {
		// An empty object passes too.
		if object, is_object := value.(Object); is_object && len(object) == 0 {
			return
		}
	}
	if value != nil {
		r.err = error_invalid_type(value_unexpected(value), EXPECTED)
	}
}

// The payload; without one, which is an error, `ok` is false. `expected` says
// what the variant is, such as "struct variant".
@(require_results)
variant_reader_value :: proc(r: ^Variant_Reader, expected: string) -> (value: Source, ok: bool) {
	value, ok = r.value.?
	if !ok {
		r.err = error_invalid_type(Unexpected_Unit_Variant{}, expected)
	}
	return
}

// The error of the whole read; when it is not nil, the caller frees the payload
// it read.
@(require_results)
variant_reader_end :: proc(r: ^Variant_Reader) -> Error {
	d, streaming := r.source.(^Deserializer)
	if !streaming || r.value == nil {
		return r.err
	}
	deserializer_leave_recursion(d)
	if r.err != nil {
		return r.err
	}
	c, more := deserializer_parse_whitespace(d)
	switch {
	case !more:
		return deserializer_error(d, .Eof_While_Parsing_Object)
	case c != '}':
		return deserializer_error(d, .Expected_Some_Value)
	}
	deserializer_eat_char(d)
	return nil
}

@(private = "file")
variant_index :: proc(name: string, variants: []string) -> (index: int, err: Error) {
	found: bool
	if index, found = slice.linear_search(variants, name); !found {
		return 0, error_unknown_variant(name, variants)
	}
	return index, nil
}

// The variant of an enum that has its tag among its members: an object with the
// member `tag`, or an array whose first element is the tag. `index` is the
// variant's in `variants`, and `content` the other members or elements.
@(require_results)
read_tagged :: proc(
	source: Source,
	tag: string,
	expecting: string,
	variants: []string,
) -> (
	index: int,
	content: Content,
	err: Error,
) {
	if source_is_array(source) {
		r := seq_reader_begin(source, expecting) or_return
		rest := make(Array, context.temp_allocator)
		if first, ok := seq_reader_next(&r); ok {
			index, r.err = read_tag(first, variants)
			for element in seq_reader_next(&r) {
				value: Content
				value, r.err = read_content(element)
				append(&rest, Value(value))
			}
		} else if r.err == nil {
			r.err = error_missing_field(tag)
		}
		seq_reader_end(&r) or_return
		return index, Content(rest), nil
	}
	r := map_reader_begin(source, expecting) or_return
	rest := make(Object, context.temp_allocator)
	has_tag := false
	for {
		key: string
		ok: bool
		if key, ok, r.err = map_reader_next_key(&r); !ok {
			break
		}
		if key == tag && has_tag {
			r.err = error_duplicate_field(tag)
			break
		}
		value: Source
		if value, r.err = map_reader_next_value(&r); r.err != nil {
			break
		}
		if key == tag {
			index, r.err = read_tag(value, variants)
			has_tag = true
		} else {
			member: Content
			member, r.err = read_content(value)
			append(&rest, Member{key, Value(member)})
		}
		if r.err != nil {
			break
		}
	}
	if r.err == nil && !has_tag {
		r.err = error_missing_field(tag)
	}
	map_reader_end(&r) or_return
	return index, Content(rest), nil
}

// The value of a tag: the name of one of `variants` or, in a value that was put
// aside, its index.
@(require_results)
read_tag :: proc(source: Source, variants: []string) -> (index: int, err: Error) {
	EXPECTED :: "variant identifier"
	if d, streaming := source.(^Deserializer); streaming {
		name := deserializer_str(d, EXPECTED) or_return
		index, err = variant_index(name, variants)
		return index, deserializer_fix_position(d, err)
	}
	held := source_value(source)
	#partial switch value in held {
	case string:
		return variant_index(value, variants)
	case u64:
		if value >= u64(len(variants)) {
			expected := fmt.tprintf("variant index 0 <= i < %d", len(variants))
			return 0, error_invalid_value(value, expected)
		}
		return int(value), nil
	}
	return 0, error_invalid_type(value_unexpected(held), EXPECTED)
}

// `err` at where the reader stands, unless it has a position already or
// `source` knows none. Nil stays nil.
@(require_results)
source_fix_position :: proc(source: Source, err: Error) -> Error {
	if d, streaming := source.(^Deserializer); streaming {
		return deserializer_fix_position(d, err)
	}
	return err
}

// Whether the next value is an array. It reads nothing but whitespace.
@(require_results)
source_is_array :: proc(source: Source) -> bool {
	if d, streaming := source.(^Deserializer); streaming {
		c, ok := deserializer_parse_whitespace(d)
		return ok && c == '['
	}
	return value_is_array(source_value(source))
}

// What a source that is no text holds.
@(private = "file")
source_value :: proc(source: Source) -> Value {
	#partial switch value in source {
	case Value:
		return value
	case Content:
		return Value(value)
	}
	return nil
}

// A part of what `parent` holds, as a source of the same kind.
@(private = "file")
source_child :: proc(parent: Source, value: Value) -> Source {
	if _, ok := parent.(Content); ok {
		return Content(value)
	}
	return value
}

@(private = "file")
elements :: proc(count: int) -> string {
	return fmt.tprintf("%d element%s", count, "" if count == 1 else "s")
}

// The next value in temp memory; its objects keep every member as written.
@(private = "file")
content_value :: proc(d: ^Deserializer) -> (value: Value, err: Error) {
	switch c, _ := deserializer_parse_whitespace(d); c {
	case '[':
		deserializer_begin_seq(d, "") or_return
		array: Array
		array, err = content_elements(d)
		deserializer_finish_seq(d, err) or_return
		return array, nil
	case '{':
		deserializer_begin_map(d, "") or_return
		object: Object
		object, err = content_members(d)
		deserializer_finish_map(d, err) or_return
		return object, nil
	}
	return read_value(d, context.temp_allocator)
}

@(private = "file")
content_elements :: proc(d: ^Deserializer) -> (array: Array, err: Error) {
	array = make(Array, context.temp_allocator)
	first := true
	for deserializer_seq_has_next_element(d, &first) or_return {
		append(&array, content_value(d) or_return)
	}
	return array, nil
}

@(private = "file")
content_members :: proc(d: ^Deserializer) -> (object: Object, err: Error) {
	object = make(Object, context.temp_allocator)
	first := true
	for deserializer_map_has_next_key(d, &first) or_return {
		key := deserializer_map_key(d) or_return
		deserializer_parse_object_colon(d) or_return
		append(&object, Member{key, content_value(d) or_return})
	}
	return object, nil
}
