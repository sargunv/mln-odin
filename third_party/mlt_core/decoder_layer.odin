package mln_third_party_mlt_core

import "core:strings"

import "mln:support"

// The layer's name whatever its tag, or `ok = false` for a tag this build does not
// know. A value, unlike a layer, cannot silently lose a version's columns.
//
// Borrowed: valid until the tile bytes are freed.
@(require_results)
layer_name :: proc(self: ^Layer) -> (name: string, ok: bool) {
	switch &l in self {
	case Layer01:
		return l.name, true
	case Layer02:
		return l.layer.name, true
	case Unknown:
		return "", false
	}
	return "", false
}

// Parse a single tuple that consists of `size (varint)`, `tag (varint)`, and `value (bytes)`.
// Reserves memory for decoded data against the parser's budget.
//
// The layer borrows `input`. Returns memory from `allocator`; free it with
// `layer_destroy`.
@(private)
layer_from_bytes :: proc(
	input: []u8,
	parser_: ^Parser,
	allocator := context.allocator,
) -> (
	rest: []u8,
	layer: Layer,
	err: Mlt_Error,
) {
	size: u32
	rest, size = parse_varint(u32, input) or_return

	// tag is a varint, but we know fewer than 127 tags for now, so we can read
	// a faster u8 and fail if it is bigger than 127.
	tag: u8
	rest, tag = parse_u8(rest) or_return
	// 1 byte must be parsed for the tag, so if size is 0, it's invalid
	if size == 0 {
		return nil, {}, Mlt_Error_Zero_Layer_Size{}
	}
	size -= 1
	value: []u8
	rest, value = take(rest, size) or_return

	when FEATURE_UNSTABLE_V2 {
		if tag == 2 {
			return rest, layer02_from_bytes(value, parser_, allocator) or_return, nil
		}
	}
	switch tag {
	case 1:
		layer = layer01_from_bytes(value, parser_, allocator) or_return
	case:
		layer = Unknown {
			tag   = tag,
			value = value,
		}
	}

	return rest, layer, nil
}

// Decode all columns and return a fully-decoded `Parsed_Layer`.
//
// Takes ownership of `self`, which it frees on failure. For partial /
// incremental decoding, switch on the `Layer01` variant and call the
// individual procs on it. Returns memory from `allocator`; free it with
// `parsed_layer_destroy`.
layer_decode_all :: proc(
	self: Layer,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	parsed: Parsed_Layer,
	err: Mlt_Error,
) {
	switch v in self {
	case Layer01:
		return layer01_decode_all(v, dec, allocator) or_return, nil
	case Layer02:
		return Parsed_Layer02{layer01_decode_all(v.layer, dec, allocator) or_return}, nil
	case Unknown:
		return v, nil
	}
	return {}, nil
}

// Decode all columns and transition to `Parsed_Layer01`.
//
// Takes ownership of `self` (a lazy `Layer01`), which it frees on failure, and
// returns a `Parsed_Layer01` where every column field holds its parsed value
// directly, enabling infallible readonly access. Returns memory from
// `allocator`; free it with `parsed_layer01_destroy`.
layer01_decode_all :: proc(
	self: Layer01,
	dec: ^Decoder,
	allocator := context.allocator,
) -> (
	parsed: Parsed_Layer01,
	err: Mlt_Error,
) {
	self := self
	// On failure, frees the columns decoded so far and the raw ones that are
	// left.
	id: Maybe(Parsed_Id)
	geometry_done := false
	geometry: Geometry_Values
	properties := make([dynamic]Parsed_Property, 0, len(self.properties), allocator)
	next_property := 0
	defer if err != nil {
		if parsed_id, ok := &id.?; ok {
			parsed_id_destroy(parsed_id)
		}
		if geometry_done {
			geometry_values_destroy(&geometry)
		} else {
			lazy_parsed_destroy(&self.geometry, raw_geometry_destroy, geometry_values_destroy)
		}
		support.destroy_list(&properties, parsed_property_destroy)
		for &property in self.properties[next_property:] {
			lazy_parsed_destroy(&property, raw_property_destroy, parsed_property_destroy)
		}
		delete(self.properties)
	}

	if raw_id, ok := self.id.?; ok {
		// `decode` takes ownership of the raw id, also on failure.
		self.id = nil
		id = lazy_parsed_into_parsed(raw_id, dec, allocator) or_return
	}
	// `decode` takes ownership of the raw geometry, also on failure.
	raw_geometry := self.geometry
	self.geometry = Lazy_Parsed_Parsing_Failed{}
	geometry = lazy_parsed_into_parsed(raw_geometry, dec, allocator) or_return
	geometry_done = true
	for next_property < len(self.properties) {
		property := self.properties[next_property]
		next_property += 1
		append(&properties, lazy_parsed_into_parsed(property, dec, allocator) or_return)
	}
	parsed = Parsed_Layer01 {
		name       = self.name,
		extent     = self.extent,
		id         = id,
		geometry   = geometry,
		properties = properties,
		bytes      = self.bytes,
	}
	parsed_layer01_check_column_lengths(&parsed) or_return
	delete(self.properties)
	return parsed, nil
}

// Reject an id or property column that does not hold exactly one entry per feature.
@(private = "file")
parsed_layer01_check_column_lengths :: proc(self: ^Parsed_Layer01) -> Mlt_Error {
	features := geometry_values_feature_count(&self.geometry)
	if id, ok := &self.id.?; ok {
		if count := present_values_feature_count(&id^); count != features {
			return Mlt_Error_Column_Length_Mismatch{"id", count, features}
		}
	}
	for &column in self.properties {
		name: string
		count: int
		switch &v in column {
		case Parsed_Scalar(bool):
			name, count = v.name, present_values_feature_count(&v.presence)
		case Parsed_Scalar(i8):
			name, count = v.name, present_values_feature_count(&v.presence)
		case Parsed_Scalar(u8):
			name, count = v.name, present_values_feature_count(&v.presence)
		case Parsed_Scalar(i32):
			name, count = v.name, present_values_feature_count(&v.presence)
		case Parsed_Scalar(u32):
			name, count = v.name, present_values_feature_count(&v.presence)
		case Parsed_Scalar(i64):
			name, count = v.name, present_values_feature_count(&v.presence)
		case Parsed_Scalar(u64):
			name, count = v.name, present_values_feature_count(&v.presence)
		case Parsed_Scalar(f32):
			name, count = v.name, present_values_feature_count(&v.presence)
		case Parsed_Scalar(f64):
			name, count = v.name, present_values_feature_count(&v.presence)
		case Parsed_Strings:
			name, count = v.name, parsed_strings_feature_count(&v)
		case Parsed_Shared_Dict:
			for &item in v.items {
				if item_count := parsed_shared_dict_item_feature_count(&item); item_count != features {
					name = strings.concatenate({v.prefix, item.suffix}, context.temp_allocator)
					return Mlt_Error_Column_Length_Mismatch{name, item_count, features}
				}
			}
			continue
		}
		if count != features {
			return Mlt_Error_Column_Length_Mismatch{name, count, features}
		}
	}
	return nil
}
