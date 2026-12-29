package mln_third_party_read_fonts

// The [VVAR (Vertical Metrics Variation)](https://docs.microsoft.com/en-us/typography/opentype/spec/vvar) table
//
// The generated part is generated_vvar.odin.

import font_types "mln:third_party/font_types"

// Computes the scalar for each variation region at `coords`, in table
// order, and returns how many were written.
//
// See `item_variation_store_compute_scalars` for what `out` receives.
vvar_compute_scalars :: proc(self: ^Vvar, coords: []font_types.F2_Dot14, out: []font_types.Fixed) -> int {
	store, err := vvar_item_variation_store(self)
	if err != nil {
		return 0
	}
	return item_variation_store_compute_scalars(&store, coords, out)
}

// Returns the change a location makes to the advance height of a glyph.
//
// The value carries every bit the item variation store computed. It is
// a caller that decides how to round it into a whole design unit, and
// implementations differ on that.
//
// `ok` is false where the table says nothing readable about the glyph.
vvar_advance_delta :: proc(
	self: ^Vvar,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
) -> (
	delta: font_types.F48_Dot16,
	ok: bool,
) {
	return vvar_advance_delta_with_scalars(self, glyph_id, coords, nil)
}

// Returns the change a location makes to the advance height of a glyph, reusing
// `scalars`.
//
// `scalars` holds one entry per variation region, from
// `vvar_compute_scalars`.
vvar_advance_delta_with_scalars :: proc(
	self: ^Vvar,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	scalars: []font_types.Fixed,
) -> (
	delta: font_types.F48_Dot16,
	ok: bool,
) {
	return advance_delta_with_scalars(
		delta_set_index_map_ok(vvar_advance_height_mapping(self)),
		item_variation_store_ok(vvar_item_variation_store(self)),
		glyph_id,
		coords,
		scalars,
	)
}

// Returns the change a location makes to the top side bearing of a glyph.
//
// The value carries every bit the item variation store computed. It is
// a caller that decides how to round it into a whole design unit, and
// implementations differ on that.
//
// `ok` is false where the table says nothing readable about the glyph.
vvar_tsb_delta :: proc(
	self: ^Vvar,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
) -> (
	delta: font_types.F48_Dot16,
	ok: bool,
) {
	return vvar_tsb_delta_with_scalars(self, glyph_id, coords, nil)
}

// Returns the change a location makes to the top side bearing of a glyph, reusing
// `scalars`.
//
// `scalars` holds one entry per variation region, from
// `vvar_compute_scalars`.
vvar_tsb_delta_with_scalars :: proc(
	self: ^Vvar,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	scalars: []font_types.Fixed,
) -> (
	delta: font_types.F48_Dot16,
	ok: bool,
) {
	return item_delta_with_scalars(
		delta_set_index_map_ok(vvar_tsb_mapping(self)),
		item_variation_store_ok(vvar_item_variation_store(self)),
		glyph_id,
		coords,
		scalars,
	)
}

// Returns the change a location makes to the bottom side bearing of a glyph.
//
// The value carries every bit the item variation store computed. It is
// a caller that decides how to round it into a whole design unit, and
// implementations differ on that.
//
// `ok` is false where the table says nothing readable about the glyph.
vvar_bsb_delta :: proc(
	self: ^Vvar,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
) -> (
	delta: font_types.F48_Dot16,
	ok: bool,
) {
	return vvar_bsb_delta_with_scalars(self, glyph_id, coords, nil)
}

// Returns the change a location makes to the bottom side bearing of a glyph, reusing
// `scalars`.
//
// `scalars` holds one entry per variation region, from
// `vvar_compute_scalars`.
vvar_bsb_delta_with_scalars :: proc(
	self: ^Vvar,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	scalars: []font_types.Fixed,
) -> (
	delta: font_types.F48_Dot16,
	ok: bool,
) {
	return item_delta_with_scalars(
		delta_set_index_map_ok(vvar_bsb_mapping(self)),
		item_variation_store_ok(vvar_item_variation_store(self)),
		glyph_id,
		coords,
		scalars,
	)
}

// Returns the change a location makes to the y coordinate of the vertical origin of a glyph.
//
// The value carries every bit the item variation store computed. It is
// a caller that decides how to round it into a whole design unit, and
// implementations differ on that.
//
// `ok` is false where the table says nothing readable about the glyph.
vvar_v_origin_y_delta :: proc(
	self: ^Vvar,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
) -> (
	delta: font_types.F48_Dot16,
	ok: bool,
) {
	return vvar_v_origin_y_delta_with_scalars(self, glyph_id, coords, nil)
}

// Returns the change a location makes to the y coordinate of the vertical origin of a glyph, reusing
// `scalars`.
//
// `scalars` holds one entry per variation region, from
// `vvar_compute_scalars`.
vvar_v_origin_y_delta_with_scalars :: proc(
	self: ^Vvar,
	glyph_id: font_types.Glyph_Id,
	coords: []font_types.F2_Dot14,
	scalars: []font_types.Fixed,
) -> (
	delta: font_types.F48_Dot16,
	ok: bool,
) {
	return item_delta_with_scalars(
		delta_set_index_map_ok(vvar_v_org_mapping(self)),
		item_variation_store_ok(vvar_item_variation_store(self)),
		glyph_id,
		coords,
		scalars,
	)
}
