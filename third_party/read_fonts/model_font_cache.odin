package mln_third_party_read_fonts

// Tables parsed once for a font and kept.
//
// A parsed table borrows the bytes it came from, so it cannot simply be stored
// beside them. A `Table_Cache` holds the parsed value together with a reference
// to the tables it borrows.
//
// Every table gets its own cell, so reading one never drags in another. That
// matters for `glyf` and `loca`, which outlines and metrics in both directions
// all read, and for `gvar`, which is typically about half a variable font and
// must not be read to answer what another table can.

import "mln:support"

// Returns the design units per em that the font's metrics use.
@(private = "file")
cache_units_per_em :: proc(tables: ^Tables) -> u16 {
	stated: u16
	if head, err := table_provider_head(tables); err == nil {
		stated = head_units_per_em(&head)
	}
	return global_units_per_em(stated)
}

// A parsed table held beside the tables it borrows. Destroy with
// `table_cache_destroy`. Crosses threads.
@(private)
Table_Cache :: struct($Y: typeid) {
	yokeable:         Y, // Borrowed: its slices are valid while `cart` is held.
	cart:             ^Tables, // Strong.
	destroy_yokeable: proc(value: ^Y), // nil when `Y` owns nothing
}

// Returns the parsed table, borrowed for no longer than this.
@(private)
table_cache_get :: #force_inline proc(self: ^Table_Cache($Y)) -> ^Y {
	return &self.yokeable
}

@(private)
table_cache_destroy :: proc(self: ^Table_Cache($Y)) {
	if self.destroy_yokeable != nil {
		self.destroy_yokeable(&self.yokeable)
	}
	support.arc_release(self.cart)
	self^ = {}
}

// The outline tables.
//
// These are read as a pair because neither is usable alone: `loca` gives
// the offset of each glyph in `glyf`.
@(private)
Glyf_Loca :: struct {
	glyf: Glyf,
	loca: Loca,
}

@(private)
glyf_loca_read :: proc(tables: ^Tables) -> (glyf_loca: Glyf_Loca, ok: bool) {
	glyf, loca, err := table_provider_selected_glyf_loca(tables, nil)
	return {glyf, loca}, err == nil
}

// The table of horizontal metric variations.
@(private)
hvar_table_read :: proc(tables: ^Tables) -> (hvar: Hvar, ok: bool) {
	table, err := table_provider_hvar(tables)
	return table, err == nil
}

// The table of vertical metric variations.
@(private)
vvar_table_read :: proc(tables: ^Tables) -> (vvar: Vvar, ok: bool) {
	table, err := table_provider_vvar(tables)
	return table, err == nil
}

// The table that varies `glyf` outlines.
//
// Outlines read it at a location away from the default. Metrics read it
// where `HVAR` or `VVAR` is absent, from the phantom points of each glyph.
@(private)
gvar_table_read :: proc(tables: ^Tables) -> (gvar: Selected_Gvar, ok: bool) {
	table, err := table_provider_selected_gvar(tables)
	return table, err == nil
}

// Charstring outlines from the `CFF2` table.
@(private)
cff2_font_read :: proc(tables: ^Tables) -> (font: Cff_Font, ok: bool) {
	upem := i32(cache_units_per_em(tables))
	cff2, cff2_err := table_provider_cff2(tables)
	if cff2_err != nil {
		return {}, false
	}
	cff_font, err := cff_font_make(cff2_offset_data(&cff2).bytes, 0, upem)
	return cff_font, err == .None
}

// Charstring outlines from the `CFF` table.
//
// This is separate from `cff2_font_read` so that a caller can choose either
// table when a font has both.
@(private)
cff_font_read :: proc(tables: ^Tables) -> (font: Cff_Font, ok: bool) {
	upem := i32(cache_units_per_em(tables))
	cff, cff_err := table_provider_cff(tables)
	if cff_err != nil {
		return {}, false
	}
	cff_font, err := cff_font_make(cff_offset_data(&cff).bytes, 0, upem)
	return cff_font, err == .None
}

// The table of glyph vertical origins.
//
// Used only for vertical text, where it takes precedence over every other
// source of the origin.
@(private)
vorg_table_read :: proc(tables: ^Tables) -> (vorg: Vorg, ok: bool) {
	table, err := table_provider_vorg(tables)
	return table, err == nil
}

// Reads the variable composites, with their coverage and variation
// store resolved.
//
// Returns `ok = false` if the font has no `VARC` table.
@(private)
outlines_read :: proc(tables: ^Tables) -> (outlines: Outlines, ok: bool) {
	varc, varc_err := table_provider_varc(tables)
	if varc_err != nil {
		return {}, false
	}
	upem := cache_units_per_em(tables)
	// A static VARC font may omit fvar and use the axes retained in gvar
	// or the CFF2 variation store for component-internal coordinates.
	axis_count := 0
	if fvar, err := table_provider_fvar(tables); err == nil {
		axis_count = int(fvar_axis_count(&fvar))
	}
	if gvar, err := table_provider_gvar(tables); err == nil {
		axis_count = max(axis_count, int(gvar_axis_count(&gvar)))
	}
	if gvar, err := table_provider_gvar_extended(tables); err == nil {
		axis_count = max(axis_count, int(gvar_extended_axis_count(&gvar)))
	}
	if cff2, cff2_err := table_provider_cff2(tables); cff2_err == nil {
		if cff, cff_err := cff_font_make(cff2_offset_data(&cff2).bytes, 0, nil); cff_err == .None {
			if var_store := cff_font_var_store(&cff); var_store != nil {
				if regions, regions_err := item_variation_store_variation_region_list(var_store); regions_err == nil {
					axis_count = max(axis_count, int(variation_region_list_axis_count(&regions)))
				}
			}
		}
	}
	result, err := outlines_make(varc, upem, axis_count)
	return result, err == nil
}

// The `COLR` table and the variation tables its paints use.
@(private)
Colr_Tables :: struct {
	colr:      Colr,
	index_map: Maybe(Delta_Set_Index_Map),
	var_store: Maybe(Item_Variation_Store),
}

// Reads the tables, or returns `ok = false` if the font has no `COLR` table.
@(private)
colr_tables_read :: proc(tables: ^Tables) -> (colr_tables: Colr_Tables, ok: bool) {
	colr, err := table_provider_colr(tables)
	if err != nil {
		return {}, false
	}
	return colr_tables_make(colr), true
}

@(private)
colr_tables_make :: proc(colr: Colr) -> Colr_Tables {
	colr := colr
	self := Colr_Tables {
		colr = colr,
	}
	if index_map, index_map_err, ok := colr_var_index_map(&colr); ok && index_map_err == nil {
		self.index_map = index_map
	}
	if var_store, var_store_err, ok := colr_item_variation_store(&colr); ok && var_store_err == nil {
		self.var_store = var_store
	}
	return self
}

// Color palettes in `CPAL`.
@(private)
cpal_table_read :: proc(tables: ^Tables) -> (cpal: Cpal, ok: bool) {
	table, err := table_provider_cpal(tables)
	return table, err == nil
}

// PNG bitmaps in `sbix`.
@(private)
sbix_table_read :: proc(tables: ^Tables) -> (sbix: Sbix, ok: bool) {
	table, err := table_provider_sbix(tables)
	return table, err == nil
}

// Color bitmaps in `CBDT`, with the `CBLC` that locates them.
@(private)
Cbdt_Tables :: struct {
	cblc: Cblc,
	cbdt: Cbdt,
}

@(private)
cbdt_tables_read :: proc(tables: ^Tables) -> (cbdt_tables: Cbdt_Tables, ok: bool) {
	cblc, cblc_err := table_provider_cblc(tables)
	cbdt, cbdt_err := table_provider_cbdt(tables)
	return {cblc, cbdt}, cblc_err == nil && cbdt_err == nil
}

// Monochrome and grayscale bitmaps in `EBDT`, with the `EBLC` that locates
// them.
@(private)
Ebdt_Tables :: struct {
	eblc: Eblc,
	ebdt: Ebdt,
}

@(private)
ebdt_tables_read :: proc(tables: ^Tables) -> (ebdt_tables: Ebdt_Tables, ok: bool) {
	eblc, eblc_err := table_provider_eblc(tables)
	ebdt, ebdt_err := table_provider_ebdt(tables)
	return {eblc, ebdt}, eblc_err == nil && ebdt_err == nil
}
