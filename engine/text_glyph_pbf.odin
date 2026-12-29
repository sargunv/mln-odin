package mln_engine

import "base:runtime"

import mln_style "mln:style"
import "mln:support"
import buffa "mln:third_party/buffa"

// The valid glyphs of a glyph PBF within `glyph_range`. Fails on a
// malformed protobuf (varints, truncated data). Returns memory from
// `allocator`: the caller frees each glyph (`glyph_destroy`) and the list, or
// hands both to `glyph_cache_intern_range`; nothing is left on an error.
parse_glyph_pbf :: proc(
	glyph_range: Glyph_Range,
	data: []u8,
	allocator := context.allocator,
) -> (
	glyphs: [dynamic]Glyph,
	err: buffa.Decode_Error,
) {
	env := Parse_Glyph_Pbf_Env {
		glyph_range = glyph_range,
		allocator   = allocator,
		result      = make([dynamic]Glyph, 0, 256, allocator),
	}
	// glyphs { repeated fontstack stacks = 1; }
	err = for_each_field(data, read_glyphs_field, &env)
	if err != nil {
		support.destroy_list(&env.result, glyph_destroy)
		return nil, err
	}
	return env.result, nil
}

// What the readers of `parse_glyph_pbf` capture.
@(private = "file")
Parse_Glyph_Pbf_Env :: struct {
	glyph_range: Glyph_Range,
	allocator:   runtime.Allocator,
	result:      [dynamic]Glyph, // Owned.
}

// Reads a field of the `glyphs` message.
@(private = "file")
read_glyphs_field :: proc(
	tag: buffa.Tag,
	buf: ^[]u8,
	env: ^Parse_Glyph_Pbf_Env,
) -> (
	handled: bool,
	err: buffa.Decode_Error,
) {
	if tag.field_number != 1 || tag.wire_type != .Length_Delimited {
		return false, nil
	}
	// fontstack { repeated glyph glyphs = 3; }
	stack := buffa.borrow_bytes(buf) or_return
	for_each_field(stack, read_fontstack_field, env) or_return
	return true, nil
}

// Reads a field of a `fontstack` message.
@(private = "file")
read_fontstack_field :: proc(
	tag: buffa.Tag,
	buf: ^[]u8,
	env: ^Parse_Glyph_Pbf_Env,
) -> (
	handled: bool,
	err: buffa.Decode_Error,
) {
	if tag.field_number != 3 || tag.wire_type != .Length_Delimited {
		return false, nil
	}
	data := buffa.borrow_bytes(buf) or_return
	glyph, ok := parse_glyph(env.glyph_range, data, env.allocator) or_return
	if ok {
		append(&env.result, glyph)
	}
	return true, nil
}

// Reads the fields of the message in `data`: `read` reads the value of
// the field `tag` from the buffer, or returns `false` to skip it. `env` is its
// last argument.
@(private = "file", require_results)
for_each_field :: proc(
	data: []u8,
	$read: proc(tag: buffa.Tag, buf: ^[]u8, env: $E) -> (handled: bool, err: buffa.Decode_Error),
	env: E,
) -> buffa.Decode_Error {
	data := data
	for len(data) != 0 {
		tag := buffa.tag_decode(&data) or_return
		if !(read(tag, &data, env) or_return) {
			buffa.skip_field(tag, &data) or_return
		}
	}
	return nil
}

// The fields that `read_glyph_field` read of a `glyph` message.
@(private = "file")
Parse_Glyph_Env :: struct {
	id:          Maybe(u32),
	metrics:     Glyph_Metrics,
	glyph_data:  []u8, // Borrowed: valid while the message is.
	has_width:   bool,
	has_height:  bool,
	has_left:    bool,
	has_top:     bool,
	has_advance: bool,
}

// Reads a field of a `glyph` message.
@(private = "file")
read_glyph_field :: proc(
	tag: buffa.Tag,
	buf: ^[]u8,
	glyph: ^Parse_Glyph_Env,
) -> (
	handled: bool,
	err: buffa.Decode_Error,
) {
	number, wire_type := tag.field_number, tag.wire_type
	switch {
	case number == 1 && wire_type == .Varint:
		glyph.id = buffa.decode_uint32(buf) or_return
	case number == 2 && wire_type == .Length_Delimited:
		// bitmap
		glyph.glyph_data = buffa.borrow_bytes(buf) or_return
	case number == 3 && wire_type == .Varint:
		glyph.metrics.width = buffa.decode_uint32(buf) or_return
		glyph.has_width = true
	case number == 4 && wire_type == .Varint:
		glyph.metrics.height = buffa.decode_uint32(buf) or_return
		glyph.has_height = true
	case number == 5 && wire_type == .Varint:
		glyph.metrics.left = f32(buffa.decode_sint32(buf) or_return)
		glyph.has_left = true
	case number == 6 && wire_type == .Varint:
		glyph.metrics.top = f32(buffa.decode_sint32(buf) or_return)
		glyph.has_top = true
	case number == 7 && wire_type == .Varint:
		glyph.metrics.advance = buffa.decode_uint32(buf) or_return
		glyph.has_advance = true
	case:
		return false, nil
	}
	return true, nil
}

// One `glyph` message: `ok` is false for a glyph to discard. The glyph's
// bitmap comes from `allocator`; the caller frees it with `glyph_destroy`.
@(private = "file")
parse_glyph :: proc(
	glyph_range: Glyph_Range,
	data: []u8,
	allocator := context.allocator,
) -> (
	glyph: Glyph,
	ok: bool,
	err: buffa.Decode_Error,
) {
	fields: Parse_Glyph_Env
	for_each_field(data, read_glyph_field, &fields) or_return

	// Only treat this glyph as a correct glyph if it has all required
	// fields. It also needs to satisfy a few metrics conditions that
	// ensure that the glyph isn't bogus. All other glyphs are
	// malformed. We're also discarding all glyphs that are outside
	// the expected glyph range, including those whose ID is past the BMP.
	id, has_id := fields.id.?
	if !has_id {
		return
	}
	code, in_bmp := support.try_int_cast(u16, id)
	if !in_bmp {
		return
	}
	glyph.id.code = code
	glyph.metrics = fields.metrics
	m := &glyph.metrics
	if !fields.has_width ||
	   !fields.has_height ||
	   !fields.has_left ||
	   !fields.has_top ||
	   !fields.has_advance ||
	   m.width > GLYPH_MAX_DIMENSION ||
	   m.height > GLYPH_MAX_DIMENSION ||
	   m.left < -128.0 ||
	   m.left >= 128.0 ||
	   m.top < -128.0 ||
	   m.top >= 128.0 ||
	   m.advance >= 256 ||
	   code < glyph_range.first ||
	   code > glyph_range.second {
		return {}, false, nil
	}

	// If the area of width/height is non-zero, we need to adjust the
	// expected size with the implicit border size, otherwise we
	// expect there to be no bitmap at all.
	if m.width != 0 && m.height != 0 {
		border := u32(GLYPH_BORDER_SIZE)
		size := mln_style.Size{m.width + 2 * border, m.height + 2 * border}
		bitmap, image_err := mln_style.bitmap_image_from_slice(mln_style.Exclusive, size, fields.glyph_data, allocator)
		if image_err != nil {
			return {}, false, nil
		}
		glyph.bitmap = bitmap
	}

	return glyph, true, nil
}
