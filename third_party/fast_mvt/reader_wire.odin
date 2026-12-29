package mln_third_party_fast_mvt

import "mln:support"
import buffa "mln:third_party/buffa"

// Reads tiles with buffa's wire primitives, for both the eager and the lazy
// reader.
//
// Strings and the packed `tags` and `geometry` fields are borrowed from the
// tile bytes rather than decoded into arrays of each feature's own. The packed
// fields are checked when read, so iterating them later can not fail.

// A whole tile, read in one pass into a few arrays shared by all its layers.
//
// Free it with `tile_data_destroy`. Every string and slice it holds or returns
// borrows `data`.
@(private)
Tile_Data :: struct {
	data:     []u8, // Borrowed: valid until the tile's bytes are freed.
	layers:   [dynamic]Layer_Data, // Owned.
	// The features of every layer, in order.
	features: [dynamic]Feature_Data, // Owned.
	// The keys of every layer, in order.
	keys:     [dynamic]string, // Owned; each key borrows `data`.
	// The values of every layer, in order.
	values:   [dynamic]Mvt_Value_Ref, // Owned; each string borrows `data`.
	// Packed fields written in several records, joined here as they can not be borrowed whole.
	joined:   [dynamic]u8, // Owned.
}

@(private)
Layer_Data :: struct {
	name:     string, // Borrowed: valid until the tile's bytes are freed.
	version:  u32,
	extent:   Maybe(u32),
	features: support.Range(u32),
	keys:     support.Range(u32),
	values:   support.Range(u32),
}

@(private)
Feature_Data :: struct {
	id:        Maybe(u64),
	geom_type: Maybe(Geom_Type),
	tags:      Packed,
	geometry:  Packed,
}

@(private)
feature_data_has_tags :: proc(f: ^Feature_Data) -> bool {
	return f.tags.count > 0
}

// Where a packed field's checked varints are: in the tile, or in
// `Tile_Data.joined`.
@(private = "file")
Packed :: struct {
	start:  u32,
	len:    u32,
	count:  u32,
	joined: bool,
}

// What the memory budget is charged for each record. The numbers decide which
// tiles are too large, so they are fixed rather than the records' `size_of`.
@(private)
COUNTED_SIZE_OF_LAYER_DATA :: 56
@(private)
COUNTED_SIZE_OF_FEATURE_DATA :: 56
@(private = "file")
COUNTED_SIZE_OF_STRING :: 16
@(private = "file")
COUNTED_SIZE_OF_VALUE_REF :: 24

// Reads the tile `data`, checking every layer, feature, key and value.
//
// Returns memory from `allocator`; free it with `tile_data_destroy`.
@(private)
tile_data_decode :: proc(data: []u8, allocator := context.allocator) -> (tile: Tile_Data, err: buffa.Decode_Error) {
	_ = to_u32(len(data)) or_return
	decoded := Tile_Data {
		data     = data,
		layers   = make([dynamic]Layer_Data, allocator),
		features = make([dynamic]Feature_Data, allocator),
		keys     = make([dynamic]string, allocator),
		values   = make([dynamic]Mvt_Value_Ref, allocator),
		joined   = make([dynamic]u8, allocator),
	}
	defer if err != nil {
		tile_data_destroy(&decoded)
	}
	budget := Budget(buffa.DEFAULT_ELEMENT_MEMORY_LIMIT)
	cur := data
	for len(cur) != 0 {
		tag := buffa.tag_decode(&cur) or_return
		if tag.field_number != 3 {
			buffa.skip_field(tag, &cur) or_return
			continue
		}
		buffa.check_wire_type(tag, .Length_Delimited) or_return
		layer := read_bytes(&cur) or_return
		budget_charge(&budget, COUNTED_SIZE_OF_LAYER_DATA) or_return
		tile_data_add_layer(&decoded, layer, &budget) or_return
	}
	return decoded, nil
}

// Frees the tile's arrays.
@(private)
tile_data_destroy :: proc(tile: ^Tile_Data) {
	delete(tile.layers)
	delete(tile.features)
	delete(tile.keys)
	delete(tile.values)
	delete(tile.joined)
	tile^ = {}
}

@(private = "file")
tile_data_add_layer :: proc(tile: ^Tile_Data, buf: []u8, budget: ^Budget) -> buffa.Decode_Error {
	Env :: struct {
		tile:   ^Tile_Data,
		budget: ^Budget,
	}

	add_item :: proc(item: Layer_Item, env: ^Env) -> buffa.Decode_Error {
		switch v in item {
		case []u8:
			budget_charge(env.budget, COUNTED_SIZE_OF_FEATURE_DATA) or_return
			tile_data_add_feature(env.tile, v) or_return
		case string:
			budget_charge(env.budget, COUNTED_SIZE_OF_STRING) or_return
			append(&env.tile.keys, v)
		case Mvt_Value_Ref:
			budget_charge(env.budget, COUNTED_SIZE_OF_VALUE_REF) or_return
			append(&env.tile.values, v)
		}
		return nil
	}

	features, keys, values := len(tile.features), len(tile.keys), len(tile.values)
	env := Env{tile, budget}
	header := read_layer(buf, add_item, &env) or_return
	features_range := range(features, len(tile.features)) or_return
	keys_range := range(keys, len(tile.keys)) or_return
	values_range := range(values, len(tile.values)) or_return
	append(
		&tile.layers,
		Layer_Data {
			name = header.name,
			version = header.version,
			extent = header.extent,
			features = features_range,
			keys = keys_range,
			values = values_range,
		},
	)
	return nil
}

// Reads a feature. Kept out of line, so that the far more frequent keys and values are added
// without a call.
@(private = "file")
tile_data_add_feature :: proc(tile: ^Tile_Data, buf: []u8) -> buffa.Decode_Error {
	feature := read_feature(buf, &tile.joined) or_return
	append(
		&tile.features,
		Feature_Data {
			id = feature.id,
			geom_type = feature.geom_type,
			tags = tile_data_place(tile, feature.tags) or_return,
			geometry = tile_data_place(tile, feature.geometry) or_return,
		},
	)
	return nil
}

// Where `field`'s varints are: in the tile if borrowed from it, or else in `Tile_Data.joined`.
@(private = "file")
tile_data_place :: proc(tile: ^Tile_Data, field: Packed_Field) -> (packed: Packed, err: buffa.Decode_Error) {
	start, length: int
	switch b in field.bytes {
	case []u8:
		if len(b) == 0 {
			return {}, nil
		}
		// The bytes are part of the tile, so their address is past its start.
		start = int(uintptr(raw_data(b)) - uintptr(raw_data(tile.data)))
		length = len(b)
	case Packed_Bytes_Joined:
		start, length = b.start, b.end - b.start
		packed.joined = true
	}
	packed.start = to_u32(start) or_return
	packed.len = to_u32(length) or_return
	packed.count = field.count
	return packed, nil
}

// The features of `layer`, which must be one of the tile's.
@(private)
tile_data_features :: proc(tile: ^Tile_Data, layer: ^Layer_Data) -> []Feature_Data {
	return tile.features[layer.features.start:layer.features.end]
}

// The keys of `layer`, which must be one of the tile's.
@(private)
tile_data_keys :: proc(tile: ^Tile_Data, layer: ^Layer_Data) -> []string {
	return tile.keys[layer.keys.start:layer.keys.end]
}

// The values of `layer`, which must be one of the tile's.
@(private)
tile_data_values :: proc(tile: ^Tile_Data, layer: ^Layer_Data) -> []Mvt_Value_Ref {
	return tile.values[layer.values.start:layer.values.end]
}

// The tags of `feature`, which must be one of the tile's.
@(private)
tile_data_tags :: proc(tile: ^Tile_Data, feature: ^Feature_Data) -> Packed_U32 {
	return tile_data_packed(tile, feature.tags)
}

// The geometry commands of `feature`, which must be one of the tile's.
@(private)
tile_data_geometry :: proc(tile: ^Tile_Data, feature: ^Feature_Data) -> Packed_U32 {
	return tile_data_packed(tile, feature.geometry)
}

@(private = "file")
tile_data_packed :: proc(tile: ^Tile_Data, packed: Packed) -> Packed_U32 {
	source := tile.joined[:] if packed.joined else tile.data
	start := int(packed.start)
	return {bytes = source[start:start + int(packed.len)], remaining = int(packed.count)}
}

// A layer's fields other than its features, keys and values.
@(private)
Layer_Header :: struct {
	name:    string, // Borrowed: valid until the tile's bytes are freed.
	version: u32,
	extent:  Maybe(u32),
}

// A layer's feature, key or value, as `read_layer` reads it.
@(private)
Layer_Item :: union #no_nil {
	// A feature message's bytes, read with `read_feature`.
	[]u8,
	// A key.
	string,
	Mvt_Value_Ref,
}

// Reads a layer message, giving each of its features, keys and values to
// `item` in order.
//
// Every slice and string given to `item` or returned borrows `buf`.
@(private)
read_layer :: proc(
	buf: []u8,
	$item: proc(item: Layer_Item, data: $D) -> buffa.Decode_Error,
	data: D,
) -> (
	header: Layer_Header,
	err: buffa.Decode_Error,
) {
	cur := buf
	for len(cur) != 0 {
		tag := buffa.tag_decode(&cur) or_return
		switch tag.field_number {
		case 15:
			buffa.check_wire_type(tag, .Varint) or_return
			header.version = buffa.decode_uint32(&cur) or_return
		case 1:
			buffa.check_wire_type(tag, .Length_Delimited) or_return
			header.name = buffa.borrow_str(&cur) or_return
		case 5:
			buffa.check_wire_type(tag, .Varint) or_return
			header.extent = buffa.decode_uint32(&cur) or_return
		case 2:
			buffa.check_wire_type(tag, .Length_Delimited) or_return
			feature := read_bytes(&cur) or_return
			item(feature, data) or_return
		case 3:
			buffa.check_wire_type(tag, .Length_Delimited) or_return
			key := buffa.borrow_str(&cur) or_return
			item(key, data) or_return
		case 4:
			buffa.check_wire_type(tag, .Length_Delimited) or_return
			payload := read_bytes(&cur) or_return
			value := read_value(payload) or_return
			item(Mvt_Value_Ref(value), data) or_return
		case:
			buffa.skip_field_depth(tag, &cur, buffa.RECURSION_LIMIT - 1) or_return
		}
	}
	return header, nil
}

// A feature message's fields.
@(private)
Feature_Fields :: struct {
	id:        Maybe(u64),
	// The last geometry type in the message that the enum knows.
	geom_type: Maybe(Geom_Type),
	tags:      Packed_Field,
	geometry:  Packed_Field,
}

// Reads a feature message, checking its packed fields. Those written in several records are joined
// at the end of `joined`.
@(private)
read_feature :: proc(buf: []u8, joined: ^[dynamic]u8) -> (feature: Feature_Fields, err: buffa.Decode_Error) {
	cur := buf
	for len(cur) != 0 {
		tag := buffa.tag_decode(&cur) or_return
		switch tag.field_number {
		case 1:
			buffa.check_wire_type(tag, .Varint) or_return
			feature.id = buffa.decode_uint64(&cur) or_return
		case 3:
			buffa.check_wire_type(tag, .Varint) or_return
			value := buffa.decode_int32(&cur) or_return
			if geom_type, ok := geom_type_from_i32(value); ok {
				feature.geom_type = geom_type
			}
		case 2:
			packed_field_read(&feature.tags, tag, &cur, joined) or_return
		case 4:
			packed_field_read(&feature.geometry, tag, &cur, joined) or_return
		case:
			buffa.skip_field_depth(tag, &cur, buffa.RECURSION_LIMIT - 2) or_return
		}
	}
	return feature, nil
}

// The value a `Value` message holds, as the first of its fields set in the
// order they are declared. A message with no known field set is
// `Mvt_Value_Ref_Null`.
@(private = "file")
read_value :: proc(buf: []u8) -> (value: Mvt_Value_Ref, err: buffa.Decode_Error) {
	string_: Maybe(string)
	float: Maybe(f32)
	double: Maybe(f64)
	int_: Maybe(i64)
	uint_: Maybe(u64)
	sint: Maybe(i64)
	bool_: Maybe(bool)
	cur := buf
	for len(cur) != 0 {
		tag := buffa.tag_decode(&cur) or_return
		switch tag.field_number {
		case 1:
			buffa.check_wire_type(tag, .Length_Delimited) or_return
			string_ = buffa.borrow_str(&cur) or_return
		case 2:
			buffa.check_wire_type(tag, .Fixed32) or_return
			float = buffa.decode_float(&cur) or_return
		case 3:
			buffa.check_wire_type(tag, .Fixed64) or_return
			double = buffa.decode_double(&cur) or_return
		case 4:
			buffa.check_wire_type(tag, .Varint) or_return
			int_ = buffa.decode_int64(&cur) or_return
		case 5:
			buffa.check_wire_type(tag, .Varint) or_return
			uint_ = buffa.decode_uint64(&cur) or_return
		case 6:
			buffa.check_wire_type(tag, .Varint) or_return
			sint = buffa.decode_sint64(&cur) or_return
		case 7:
			buffa.check_wire_type(tag, .Varint) or_return
			bool_ = buffa.decode_bool(&cur) or_return
		case:
			buffa.skip_field_depth(tag, &cur, buffa.RECURSION_LIMIT - 2) or_return
		}
	}
	if v, ok := string_.?; ok {
		return v, nil
	}
	if v, ok := float.?; ok {
		return v, nil
	}
	if v, ok := double.?; ok {
		return v, nil
	}
	if v, ok := int_.?; ok {
		return Mvt_Value_Ref_Int(v), nil
	}
	if v, ok := uint_.?; ok {
		return v, nil
	}
	if v, ok := sint.?; ok {
		return Mvt_Value_Ref_S_Int(v), nil
	}
	if v, ok := bool_.?; ok {
		return v, nil
	}
	return Mvt_Value_Ref_Null{}, nil
}

// A packed `uint32` field of a feature: its checked varints, and how many there are.
@(private)
Packed_Field :: struct {
	bytes: Packed_Bytes,
	count: u32,
}

// Where a packed field's varints are. A field is usually one packed record,
// borrowed as is; anything else is joined into one run of varints in a buffer
// of the reader's.
@(private)
Packed_Bytes :: union #no_nil {
	// Borrowed: valid until the tile's bytes are freed.
	[]u8,
	Packed_Bytes_Joined,
}

// A range of the reader's buffer.
@(private)
Packed_Bytes_Joined :: struct {
	start: int,
	end:   int,
}

// Reads a record of the field from `cur`, packed or not, joining it to the earlier ones at
// the end of `joined`.
@(private = "file")
packed_field_read :: proc(
	f: ^Packed_Field,
	tag: buffa.Tag,
	cur: ^[]u8,
	joined: ^[dynamic]u8,
) -> (
	err: buffa.Decode_Error,
) {
	before := cur^
	bytes: []u8
	#partial switch tag.wire_type {
	case .Length_Delimited:
		bytes = read_bytes(cur) or_return
		f.count += check_varints(bytes) or_return
	// A single element, not packed.
	case .Varint:
		_ = buffa.decode_uint32(cur) or_return
		f.count += 1
		bytes = before[:len(before) - len(cur^)]
	case:
		return buffa.wire_type_mismatch(tag, .Length_Delimited)
	}
	// An empty record leaves the field as it is.
	if len(bytes) == 0 {
		return nil
	}
	switch &b in f.bytes {
	case []u8:
		if len(b) == 0 {
			f.bytes = bytes
			return nil
		}
		earlier := b
		start := len(joined)
		append(joined, ..earlier)
		append(joined, ..bytes)
		f.bytes = Packed_Bytes_Joined {
			start = start,
			end   = len(joined),
		}
	case Packed_Bytes_Joined:
		// The other field's records may have been joined since, after these.
		if b.end != len(joined) {
			moved := len(joined)
			// Grow first, then copy, as the source moves when the buffer grows.
			resize(joined, moved + (b.end - b.start))
			copy(joined[moved:], joined[b.start:b.end])
			b.start = moved
		}
		append(joined, ..bytes)
		b.end = len(joined)
	}
	return nil
}

@(private)
packed_field_is_empty :: proc(f: Packed_Field) -> bool {
	return f.count == 0
}

// The values, from the tile or from `joined`, the buffer given when they were read.
@(private)
packed_field_iter :: proc(f: Packed_Field, joined: []u8) -> Packed_U32 {
	switch b in f.bytes {
	case []u8:
		return {bytes = b, remaining = int(f.count)}
	case Packed_Bytes_Joined:
		return {bytes = joined[b.start:b.end], remaining = int(f.count)}
	}
	return {}
}

// Checks that `payload` is a run of varints as `uint32` decoding accepts them, and counts them.
@(private)
check_varints :: proc(payload: []u8) -> (count: u32, err: buffa.Decode_Error) {
	if len(payload) == 0 {
		return 0, nil
	}
	// An unterminated last varint: decoding each one finds the error, at the
	// latest when no bytes are left.
	if payload[len(payload) - 1] >= 0x80 {
		cur := payload
		for {
			_ = buffa.decode_uint32(&cur) or_return
		}
	}
	// A varint is at most 10 bytes: 9 continuation bytes, then one holding only the 64th bit. Any
	// run of 9 continuation bytes covers one of every 9 bytes, so only those few are looked at.
	idx := 8
	for idx < len(payload) {
		if payload[idx] < 0x80 {
			idx += 9
			continue
		}
		start := 0
		for pos := idx - 1; pos >= 0; pos -= 1 {
			if payload[pos] < 0x80 {
				start = pos + 1
				break
			}
		}
		// The last byte ends a varint, so there is an end.
		end := idx
		for end < len(payload) && payload[end] >= 0x80 {
			end += 1
		}
		if end - start >= 10 || (end - start == 9 && payload[end] > 1) {
			return 0, buffa.Decode_Error_Varint_Too_Long{}
		}
		idx = end + 9
	}
	return to_u32(buffa.count_varints(payload))
}

// Borrows a length-delimited field, with a fast path for the usual one-byte length.
@(private)
read_bytes :: proc(cur: ^[]u8) -> (bytes_: []u8, err: buffa.Decode_Error) {
	if len(cur^) > 0 {
		length := int(cur^[0])
		rest := cur^[1:]
		if length < 0x80 && length <= len(rest) {
			bytes_ = rest[:length]
			cur^ = rest[length:]
			return bytes_, nil
		}
	}
	return buffa.borrow_bytes(cur)
}

// The varints of a checked packed field, decoded as `uint32` values: a cursor
// over a feature's tags or geometry commands.
//
// Read it with `packed_u32_next`; `remaining` is how many values are left.
Packed_U32 :: struct {
	bytes:     []u8, // Borrowed: valid until the tile's bytes, or the feature, are freed.
	remaining: int,
}

// The next value; `ok = false` at the end.
packed_u32_next :: #force_inline proc(it: ^Packed_U32) -> (value: u32, ok: bool) {
	if len(it.bytes) == 0 {
		return 0, false
	}
	first := it.bytes[0]
	rest := it.bytes[1:]
	it.remaining -= 1
	if first < 0x80 {
		it.bytes = rest
		return u32(first), true
	}
	// A `uint32` keeps the low 32 bits of a longer varint.
	value = u32(first & 0x7f)
	shift := u32(7)
	for len(rest) > 0 {
		byte_ := rest[0]
		rest = rest[1:]
		if shift < 32 {
			value |= u32(byte_ & 0x7f) << shift
		}
		if byte_ < 0x80 {
			break
		}
		shift += 7
	}
	it.bytes = rest
	return value, true
}

// What is left of the memory the decoded tile may take.
@(private = "file")
Budget :: distinct int

@(private = "file")
budget_charge :: proc(budget: ^Budget, bytes_: int) -> buffa.Decode_Error {
	if bytes_ > int(budget^) {
		return buffa.Decode_Error_Element_Memory_Limit_Exceeded{}
	}
	budget^ -= Budget(bytes_)
	return nil
}

// A size or position within the tile, as tiles are limited to what a `u32` can address.
@(private = "file")
to_u32 :: proc(value: int) -> (v: u32, err: buffa.Decode_Error) {
	if value < 0 || u64(value) > u64(max(u32)) {
		return 0, buffa.Decode_Error_Message_Too_Large{}
	}
	return u32(value), nil
}

@(private = "file")
range :: proc(start, end: int) -> (r: support.Range(u32), err: buffa.Decode_Error) {
	r.start = to_u32(start) or_return
	r.end = to_u32(end) or_return
	return r, nil
}
