package mln_third_party_read_fonts

// The [HVAR (Horizontal Metrics Variation)](https://docs.microsoft.com/en-us/typography/opentype/spec/hvar) table
//
// The generated part is generated_hvar.odin.

import font_types "mln:third_party/font_types"

// Computes the scalar for each variation region at `coords`, in table
// order, and returns how many were written.
//
// See `item_variation_store_compute_scalars` for what `out` receives.
hvar_compute_scalars :: proc(self: ^Hvar, coords: []font_types.F2_Dot14, out: []font_types.Fixed) -> int {
	store, err := hvar_item_variation_store(self)
	if err != nil {
		return 0
	}
	return item_variation_store_compute_scalars(&store, coords, out)
}

// Returns the change a location makes to the advance width of a glyph.
//
// The value carries every bit the item variation store computed. It is
// a caller that decides how to round it into a whole design unit, and
// implementations differ on that.
//
// `ok` is false where the table says nothing readable about the glyph.
hvar_advance_delta :: proc(
	self: ^Hvar,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
) -> (
	delta: font_types.F48_Dot16,
	ok: bool,
) {
	return hvar_advance_delta_with_scalars(self, glyph_id, coords, nil)
}

// Returns the change a location makes to the advance width of a glyph, reusing
// `scalars`.
//
// `scalars` holds one entry per variation region, from
// `hvar_compute_scalars`.
hvar_advance_delta_with_scalars :: proc(
	self: ^Hvar,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	scalars: []font_types.Fixed,
) -> (
	delta: font_types.F48_Dot16,
	ok: bool,
) {
	return advance_delta_with_scalars(
		delta_set_index_map_ok(hvar_advance_width_mapping(self)),
		item_variation_store_ok(hvar_item_variation_store(self)),
		glyph_id,
		coords,
		scalars,
	)
}

// Returns the change a location makes to the left side bearing of a glyph.
//
// The value carries every bit the item variation store computed. It is
// a caller that decides how to round it into a whole design unit, and
// implementations differ on that.
//
// `ok` is false where the table says nothing readable about the glyph.
hvar_lsb_delta :: proc(
	self: ^Hvar,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
) -> (
	delta: font_types.F48_Dot16,
	ok: bool,
) {
	return hvar_lsb_delta_with_scalars(self, glyph_id, coords, nil)
}

// Returns the change a location makes to the left side bearing of a glyph, reusing
// `scalars`.
//
// `scalars` holds one entry per variation region, from
// `hvar_compute_scalars`.
hvar_lsb_delta_with_scalars :: proc(
	self: ^Hvar,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	scalars: []font_types.Fixed,
) -> (
	delta: font_types.F48_Dot16,
	ok: bool,
) {
	return item_delta_with_scalars(
		delta_set_index_map_ok(hvar_lsb_mapping(self)),
		item_variation_store_ok(hvar_item_variation_store(self)),
		glyph_id,
		coords,
		scalars,
	)
}

// Returns the change a location makes to the right side bearing of a glyph.
//
// The value carries every bit the item variation store computed. It is
// a caller that decides how to round it into a whole design unit, and
// implementations differ on that.
//
// `ok` is false where the table says nothing readable about the glyph.
hvar_rsb_delta :: proc(
	self: ^Hvar,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
) -> (
	delta: font_types.F48_Dot16,
	ok: bool,
) {
	return hvar_rsb_delta_with_scalars(self, glyph_id, coords, nil)
}

// Returns the change a location makes to the right side bearing of a glyph, reusing
// `scalars`.
//
// `scalars` holds one entry per variation region, from
// `hvar_compute_scalars`.
hvar_rsb_delta_with_scalars :: proc(
	self: ^Hvar,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	scalars: []font_types.Fixed,
) -> (
	delta: font_types.F48_Dot16,
	ok: bool,
) {
	return item_delta_with_scalars(
		delta_set_index_map_ok(hvar_rsb_mapping(self)),
		item_variation_store_ok(hvar_item_variation_store(self)),
		glyph_id,
		coords,
		scalars,
	)
}

// The map that a nullable offset's accessor read, or nil where there is none
// that can be read.
@(private)
delta_set_index_map_ok :: #force_inline proc(
	value: Delta_Set_Index_Map,
	err: Read_Error,
	ok: bool,
) -> Maybe(Delta_Set_Index_Map) {
	if !ok || err != nil {
		return nil
	}
	return value
}

// The store that an accessor read, or nil where it can't be read.
@(private)
item_variation_store_ok :: #force_inline proc(
	value: Item_Variation_Store,
	err: Read_Error,
) -> Maybe(Item_Variation_Store) {
	if err != nil {
		return nil
	}
	return value
}
