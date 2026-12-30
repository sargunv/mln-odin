package mln_third_party_mlt_core

// Parser for the nested columns of v2 layers: trees of structs, lists and maps over leaf
// columns. The trees are checked and budgeted, not kept.

import "core:strings"

// Bytes reserved per nested node, whose streams may hold no value at all.
@(private = "file")
NODE_COST :: 64

// How deep a nested column may go, counting its root as the first level.
@(private)
MAX_NESTED_DEPTH :: 8

// Where a node is, for error messages.
@(private = "file")
Node_Path :: struct {
	parent: ^Node_Path, // Borrowed: nil for the root.
	name:   string, // Borrowed: valid until the tile bytes are freed. Empty for a node without a name.
}

// The names from the root to `self`, joined with dots.
//
// Returns memory from `context.temp_allocator`.
@(private = "file")
node_path_text :: proc(self: ^Node_Path) -> string {
	names: [MAX_NESTED_DEPTH + 1]string
	count := 0
	for node := self; node != nil && count < len(names); node = node.parent {
		if node.name != "" || node.parent == nil {
			count += 1
			names[len(names) - count] = node.name
		}
	}
	return strings.join(names[len(names) - count:], ".", context.temp_allocator)
}

// Parse a nested column's body: the tree whose root its type byte named.
//
// `value_count` is the column's value count, which is what the root is handed.
// Borrowed: `rest` is a view of `input`.
@(private)
parse_nested :: proc(
	input: []u8,
	name: string,
	root: Data_Type02,
	value_count: u32,
	parser_: ^Parser,
) -> (
	rest: []u8,
	err: Mlt_Error,
) {
	parser_reserve(parser_, NODE_COST) or_return
	// A lengths stream's sum is only known once it is decoded, so nothing implies
	// a count at or below the first list or map on the path from the root.
	count: Count02 = value_count
	if root != .Struct {
		count = nil
	}
	path := Node_Path {
		name = name,
	}
	return parse_interior(input, &path, root, count, 1, parser_)
}

// Parse one node below the root: its type byte, its name when `named` says it has one, its
// presence stream, then its body. A struct field has a name; a list element or a map value
// has none.
@(private = "file")
parse_node :: proc(
	input: []u8,
	parent: ^Node_Path,
	named: bool,
	parent_count: Count02,
	depth: int,
	parser_: ^Parser,
) -> (
	rest: []u8,
	name: string,
	err: Mlt_Error,
) {
	if depth > MAX_NESTED_DEPTH {
		return nil, "", Mlt_Error_Nested_Too_Deep(depth)
	}
	parser_reserve(parser_, NODE_COST) or_return
	type_byte: u8
	rest, type_byte = parse_u8(input) or_return
	type := node_type02_parse(type_byte) or_return
	if named {
		rest, name = parse_string(rest) or_return
	}
	path := Node_Path {
		parent = parent,
		name   = name,
	}

	// A list or a map ends the implied counts, its own streams included.
	count := parent_count
	if type.data == .List || type.data == .Map {
		count = nil
	}
	if type.has_presence {
		require_explicit_count(rest, &path, count) or_return
		stream: Raw_Stream
		rest, stream = parse_stream02(rest, STREAM_CTX02_NESTED_PRESENCE, count, parser_) or_return
		// A node's data streams run over the values it marks present, its presence
		// stream over every value its parent handed it.
		if count != nil {
			coding := Presence_Coding.Bitmap
			logical, _ := stream.meta.encoding.logical.(Bool_Logical)
			if _, rle := logical.(Bool_Logical_Self_Delimited_Byte_Rle); rle {
				coding = .Byte_Rle
			}
			count = presence_coding_popcount(stream.data, stream.meta.num_values, coding) or_return
		}
	}

	if data_type02_is_interior(type.data) {
		rest = parse_interior(rest, &path, type.data, count, depth, parser_) or_return
		return rest, name, nil
	}
	require_explicit_count(rest, &path, count) or_return
	rest, _ = parse_column_values(rest, type.data, name, Raw_Presence_All_Present{}, count, parser_) or_return
	return rest, name, nil
}

// Parse the body of an interior node, whose own presence is read. `count` is what its own
// streams are counted against.
@(private = "file")
parse_interior :: proc(
	input: []u8,
	path: ^Node_Path,
	kind: Data_Type02,
	count: Count02,
	depth: int,
	parser_: ^Parser,
) -> (
	rest: []u8,
	err: Mlt_Error,
) {
	rest = input
	#partial switch kind {
	case .Struct:
		field_count: u32
		rest, field_count = parse_varint(u32, rest) or_return
		if field_count == 0 {
			return nil, Mlt_Error_Empty_Struct_Node{}
		}
		// Each field requires at least 1 byte (node type).
		if len(rest) < int(field_count) {
			return nil, Mlt_Error_Buffer_Underflow{field_count, len(rest)}
		}
		parser_reserve(parser_, u32(min(u64(field_count) * NODE_COST, u64(max(u32))))) or_return
		names: map[string]struct{}
		names.allocator = context.temp_allocator
		for _ in 0 ..< field_count {
			name: string
			rest, name = parse_node(rest, path, true, count, depth + 1, parser_) or_return
			if name in names {
				return nil, Mlt_Error_Duplicate_Field_Name(name)
			}
			names[name] = {}
		}
	case .List, .Map:
		require_explicit_count(rest, path, count) or_return
		rest, _ = parse_stream02(rest, stream_ctx02_ints(Length_Type.Nested), count, parser_) or_return
		if kind == .Map {
			require_explicit_count(rest, path, nil) or_return
			rest, _ = parse_strings02(rest, "", Raw_Presence_All_Present{}, nil, parser_) or_return
		}
		rest, _ = parse_node(rest, path, false, nil, depth + 1, parser_) or_return
	}
	return rest, nil
}

// Reject a stream whose header carries no count where nothing in its context implies one.
@(private = "file")
require_explicit_count :: proc(input: []u8, path: ^Node_Path, count: Count02) -> Mlt_Error {
	if count != nil {
		return nil
	}
	_, enc_byte := parse_u8(input) or_return
	if enc_byte & HAS_EXPLICIT_COUNT == 0 {
		return Mlt_Error_Nested_Implicit_Count{name = node_path_text(path), byte = enc_byte}
	}
	return nil
}
