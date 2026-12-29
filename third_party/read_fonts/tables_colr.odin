package mln_third_party_read_fonts

// The [COLR](https://docs.microsoft.com/en-us/typography/opentype/spec/colr) table

import "base:intrinsics"
import "core:slice"
import "mln:support"
import font_types "mln:third_party/font_types"

// Unique paint identifier used for detecting cycles in the paint graph.
Colr_Paint_Id :: int

// Returns the COLRv0 base glyph for the given glyph identifier.
//
// The return value is a range of layer indices that can be passed to
// `colr_v0_layer` to retrieve the layer glyph identifiers and palette color
// indices.
colr_v0_base_glyph :: proc(self: ^Colr, glyph_id: font_types.Glyph_Id) -> (range: Range(int), ok: bool) {
	records, err, has_records := colr_base_glyph_records(self)
	if !has_records || err != nil {
		return {}, false
	}
	glyph_id16, try_err := font_types.glyph_id16_try_from_glyph_id(glyph_id)
	if try_err != nil {
		return {}, false
	}
	ix := support.binary_search_by(
		records,
		glyph_id16,
		proc(rec: Base_Glyph, glyph_id: font_types.Glyph_Id16) -> slice.Ordering {
			return cmp_u16(u16(base_glyph_glyph_id(rec)), u16(glyph_id))
		},
	) or_return
	record := records[ix]
	start := int(base_glyph_first_layer_index(record))
	end, overflow := intrinsics.overflow_add(start, int(base_glyph_num_layers(record)))
	if overflow {
		return {}, false
	}
	return {start, end}, true
}

// Returns the COLRv0 layer at the given index: the glyph identifier of the
// associated outline and the palette color index.
colr_v0_layer :: proc(self: ^Colr, index: int) -> (glyph_id: font_types.Glyph_Id16, palette_index: u16, ok: bool) {
	layers, err, has_layers := colr_layer_records(self)
	if !has_layers || err != nil {
		return {}, 0, false
	}
	if index < 0 || index >= len(layers) {
		return {}, 0, false
	}
	layer := layers[index]
	return layer_glyph_id(layer), layer_palette_index(layer), true
}

// Returns the COLRv1 base glyph for the given glyph identifier.
//
// `id` is a unique identifier for the paint that may be used to detect
// recursion in the paint graph.
colr_v1_base_glyph :: proc(self: ^Colr, glyph_id: font_types.Glyph_Id) -> (paint: Paint, id: Colr_Paint_Id, ok: bool) {
	glyph_id16, try_err := font_types.glyph_id16_try_from_glyph_id(glyph_id)
	if try_err != nil {
		return {}, 0, false
	}
	list, err, has_list := colr_base_glyph_list(self)
	if !has_list || err != nil {
		return {}, 0, false
	}
	records := base_glyph_list_base_glyph_paint_records(&list)
	ix := support.binary_search_by(
		records,
		glyph_id16,
		proc(rec: Base_Glyph_Paint, glyph_id: font_types.Glyph_Id16) -> slice.Ordering {
			return cmp_u16(u16(base_glyph_paint_glyph_id(rec)), u16(glyph_id))
		},
	) or_return
	record := records[ix]
	offset_data := base_glyph_list_offset_data(&list)
	// Use the address of the paint as an identifier for the recursion
	// blacklist.
	id = int(u32(base_glyph_paint_paint_offset(record))) + int(uintptr(raw_data(offset_data.bytes)))
	paint, err = base_glyph_paint_paint(record, offset_data)
	if err != nil {
		return {}, 0, false
	}
	return paint, id, true
}

// Returns the COLRv1 layer at the given index.
//
// `id` is a unique identifier for the paint that may be used to detect
// recursion in the paint graph.
colr_v1_layer :: proc(self: ^Colr, index: int) -> (paint: Paint, id: Colr_Paint_Id, ok: bool) {
	list, err, has_list := colr_layer_list(self)
	if !has_list || err != nil {
		return {}, 0, false
	}
	offsets := layer_list_paint_offsets(&list)
	if index < 0 || index >= len(offsets) {
		return {}, 0, false
	}
	offset := font_types.big_endian_get(offsets[index])
	offset_data := layer_list_offset_data(&list)
	// Use the address of the paint as an identifier for the recursion
	// blacklist.
	id = int(u32(offset)) + int(uintptr(raw_data(offset_data.bytes)))
	paint, err = offset_resolve(offset, Paint, offset_data)
	if err != nil {
		return {}, 0, false
	}
	return paint, id, true
}

// Returns the COLRv1 clip box for the given glyph identifier.
colr_v1_clip_box :: proc(self: ^Colr, glyph_id: font_types.Glyph_Id) -> (clip_box: Clip_Box, ok: bool) {
	glyph_id16, try_err := font_types.glyph_id16_try_from_glyph_id(glyph_id)
	if try_err != nil {
		return {}, false
	}
	list, err, has_list := colr_clip_list(self)
	if !has_list || err != nil {
		return {}, false
	}
	clips := clip_list_clips(&list)
	ix := support.binary_search_by(
		clips,
		glyph_id16,
		proc(clip: Clip, glyph_id: font_types.Glyph_Id16) -> slice.Ordering {
			if glyph_id < clip_start_glyph_id(clip) {
				return .Greater
			}
			if glyph_id > clip_end_glyph_id(clip) {
				return .Less
			}
			return .Equal
		},
	) or_return
	clip_box, err = clip_clip_box(clips[ix], clip_list_offset_data(&list))
	if err != nil {
		return {}, false
	}
	return clip_box, true
}
