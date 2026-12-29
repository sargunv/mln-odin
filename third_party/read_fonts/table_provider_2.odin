package mln_third_party_read_fonts

// `table_provider_<table>` reads a table of any provider (table_provider.odin).
// The table borrows the provider's font data. For `Tables`, which keeps the
// tables that it has read, most of the procs return its cached state.

import font_types "mln:third_party/font_types"

table_provider_head :: proc(self: ^$P) -> (value: Head, err: Read_Error) {
	when P == Tables {
		return tables_head(self)
	}
	return table_provider_expect_table(self, Head)
}

table_provider_name :: proc(self: ^$P) -> (value: Name, err: Read_Error) {
	when P == Tables {
		return tables_name(self)
	}
	return table_provider_expect_table(self, Name)
}

// Reads the `hhea` table only. A font may carry its metrics header in
// HHEA instead; `table_provider_selected_hhea` chooses between them.
table_provider_hhea :: proc(self: ^$P) -> (value: Hhea, err: Read_Error) {
	when P == Tables {
		return tables_hhea(self)
	}
	return table_provider_expect_table(self, Hhea)
}

// Reads the `vhea` table only. A font may carry its vertical metrics
// header in VHEA instead; `table_provider_selected_vhea` chooses
// between them.
table_provider_vhea :: proc(self: ^$P) -> (value: Vhea, err: Read_Error) {
	when P == Tables {
		return tables_vhea(self)
	}
	return table_provider_expect_table(self, Vhea)
}

// Reads the uppercase HHEA table.
table_provider_hhea_extended :: proc(self: ^$P) -> (value: Hhea_Extended, err: Read_Error) {
	when P == Tables {
		return tables_hhea_extended(self)
	}
	return table_provider_expect_table(self, Hhea_Extended)
}

// Selects HHEA before hhea, independently of the outline tables.
table_provider_selected_hhea :: proc(self: ^$P) -> (value: Selected_Hhea, err: Read_Error) {
	extended, extended_err := table_provider_hhea_extended(self)
	if extended_err == nil {
		return extended, nil
	}
	if !is_missing_table(extended_err, font_types.Tag{'H', 'H', 'E', 'A'}) {
		return {}, extended_err
	}
	return table_provider_hhea(self)
}

// Reads the uppercase VHEA table.
table_provider_vhea_extended :: proc(self: ^$P) -> (value: Vhea_Extended, err: Read_Error) {
	when P == Tables {
		return tables_vhea_extended(self)
	}
	return table_provider_expect_table(self, Vhea_Extended)
}

// Selects VHEA before vhea, independently of the outline tables.
table_provider_selected_vhea :: proc(self: ^$P) -> (value: Selected_Vhea, err: Read_Error) {
	extended, extended_err := table_provider_vhea_extended(self)
	if extended_err == nil {
		return extended, nil
	}
	if !is_missing_table(extended_err, font_types.Tag{'V', 'H', 'E', 'A'}) {
		return {}, extended_err
	}
	return table_provider_vhea(self)
}

table_provider_hmtx :: proc(self: ^$P) -> (value: Hmtx, err: Read_Error) {
	when P == Tables {
		return tables_hmtx(self)
	}
	//FIXME: should we make the user pass these in?
	hhea := table_provider_hhea(self) or_return
	number_of_h_metrics := hhea_number_of_h_metrics(&hhea)
	data := table_provider_expect_data_for_tag(self, HMTX_TAG) or_return
	return hmtx_read(data, number_of_h_metrics)
}

// Reads HMTX using the long-metric count from HHEA.
table_provider_hmtx_extended :: proc(self: ^$P) -> (value: Hmtx_Extended, err: Read_Error) {
	when P == Tables {
		return tables_hmtx_extended(self)
	}
	data := table_provider_expect_data_for_tag(self, HMTX_EXTENDED_TAG) or_return
	hhea := table_provider_hhea_extended(self) or_return
	count := hhea_extended_number_of_h_metrics(&hhea)
	return hmtx_extended_read(data, count)
}

// Returns horizontal metrics records, selecting HMTX before hmtx
// independently of the outline tables. No allocation is required.
table_provider_h_glyph_metric_records :: proc(self: ^$P) -> (value: Glyph_Metric_Records, err: Read_Error) {
	return glyph_metric_records_read_horizontal(self)
}

table_provider_hdmx :: proc(self: ^$P) -> (value: Hdmx, err: Read_Error) {
	when P == Tables {
		return tables_hdmx(self)
	}
	maxp := table_provider_selected_maxp(self) or_return
	num_glyphs := selected_maxp_num_glyphs(&maxp)
	data := table_provider_expect_data_for_tag(self, HDMX_TAG) or_return
	return hdmx_read(data, num_glyphs)
}

table_provider_vmtx :: proc(self: ^$P) -> (value: Vmtx, err: Read_Error) {
	when P == Tables {
		return tables_vmtx(self)
	}
	//FIXME: should we make the user pass these in?
	vhea := table_provider_vhea(self) or_return
	number_of_v_metrics := vhea_number_of_long_ver_metrics(&vhea)
	data := table_provider_expect_data_for_tag(self, VMTX_TAG) or_return
	return vmtx_read(data, number_of_v_metrics)
}

// Reads VMTX using the long-metric count from VHEA.
table_provider_vmtx_extended :: proc(self: ^$P) -> (value: Vmtx_Extended, err: Read_Error) {
	when P == Tables {
		return tables_vmtx_extended(self)
	}
	data := table_provider_expect_data_for_tag(self, VMTX_EXTENDED_TAG) or_return
	vhea := table_provider_vhea_extended(self) or_return
	count := vhea_extended_number_of_long_ver_metrics(&vhea)
	return vmtx_extended_read(data, count)
}

// Returns vertical metrics records, selecting VMTX before vmtx
// independently of the outline tables. No allocation is required.
table_provider_v_glyph_metric_records :: proc(self: ^$P) -> (value: Glyph_Metric_Records, err: Read_Error) {
	return glyph_metric_records_read_vertical(self)
}

table_provider_vorg :: proc(self: ^$P) -> (value: Vorg, err: Read_Error) {
	when P == Tables {
		return tables_vorg(self)
	}
	return table_provider_expect_table(self, Vorg)
}

table_provider_fvar :: proc(self: ^$P) -> (value: Fvar, err: Read_Error) {
	when P == Tables {
		return tables_fvar(self)
	}
	return table_provider_expect_table(self, Fvar)
}

table_provider_avar :: proc(self: ^$P) -> (value: Avar, err: Read_Error) {
	when P == Tables {
		return tables_avar(self)
	}
	return table_provider_expect_table(self, Avar)
}

table_provider_hvar :: proc(self: ^$P) -> (value: Hvar, err: Read_Error) {
	when P == Tables {
		return tables_hvar(self)
	}
	return table_provider_expect_table(self, Hvar)
}

table_provider_vvar :: proc(self: ^$P) -> (value: Vvar, err: Read_Error) {
	when P == Tables {
		return tables_vvar(self)
	}
	return table_provider_expect_table(self, Vvar)
}

table_provider_mvar :: proc(self: ^$P) -> (value: Mvar, err: Read_Error) {
	when P == Tables {
		return tables_mvar(self)
	}
	return table_provider_expect_table(self, Mvar)
}

// Reads the `maxp` table only. A font with more than 65535 glyphs
// carries its glyph count in MAXP; `table_provider_selected_maxp`
// chooses between them.
table_provider_maxp :: proc(self: ^$P) -> (value: Maxp, err: Read_Error) {
	when P == Tables {
		return tables_maxp(self)
	}
	return table_provider_expect_table(self, Maxp)
}

// Reads the uppercase MAXP table with a 24-bit glyph count.
table_provider_maxp_extended :: proc(self: ^$P) -> (value: Maxp_Extended, err: Read_Error) {
	when P == Tables {
		return tables_maxp_extended(self)
	}
	return table_provider_expect_table(self, Maxp_Extended)
}

// Selects MAXP before maxp without narrowing its glyph count.
table_provider_selected_maxp :: proc(self: ^$P) -> (value: Selected_Maxp, err: Read_Error) {
	extended, extended_err := table_provider_maxp_extended(self)
	if extended_err == nil {
		return extended, nil
	}
	if !is_missing_table(extended_err, font_types.Tag{'M', 'A', 'X', 'P'}) {
		return {}, extended_err
	}
	return table_provider_maxp(self)
}

table_provider_os2 :: proc(self: ^$P) -> (value: Os2, err: Read_Error) {
	when P == Tables {
		return tables_os2(self)
	}
	return table_provider_expect_table(self, Os2)
}

table_provider_post :: proc(self: ^$P) -> (value: Post, err: Read_Error) {
	when P == Tables {
		return tables_post(self)
	}
	return table_provider_expect_table(self, Post)
}

table_provider_gasp :: proc(self: ^$P) -> (value: Gasp, err: Read_Error) {
	when P == Tables {
		return tables_gasp(self)
	}
	return table_provider_expect_table(self, Gasp)
}

// is_long can be optionally provided, if known, otherwise we look it up in head.
table_provider_loca :: proc(self: ^$P, is_long: Maybe(bool)) -> (value: Loca, err: Read_Error) {
	when P == Tables {
		return tables_loca(self, is_long)
	}
	long, known := is_long.?
	if !known {
		head := table_provider_head(self) or_return
		long = head_index_to_loc_format(&head) == 1
	}
	data := table_provider_expect_data_for_tag(self, LOCA_TAG) or_return
	return loca_read(data, long)
}

// Reads the `glyf` table only. A font may carry its outlines in GLYF and
// LOCA instead; `table_provider_selected_glyf_loca` chooses between the
// pairs.
table_provider_glyf :: proc(self: ^$P) -> (value: Glyf, err: Read_Error) {
	when P == Tables {
		return tables_glyf(self)
	}
	return table_provider_expect_table(self, Glyf)
}

// Reads GLYF using the shared glyph data representation.
table_provider_glyf_extended :: proc(self: ^$P) -> (value: Glyf, err: Read_Error) {
	when P == Tables {
		return tables_glyf_extended(self)
	}
	data := table_provider_expect_data_for_tag(self, font_types.Tag{'G', 'L', 'Y', 'F'}) or_return
	return font_read_read(Glyf, data)
}

// Reads LOCA; its format is shared with loca and specified in head.
table_provider_loca_extended :: proc(self: ^$P, is_long: Maybe(bool)) -> (value: Loca, err: Read_Error) {
	when P == Tables {
		return tables_loca_extended(self, is_long)
	}
	data := table_provider_expect_data_for_tag(self, font_types.Tag{'L', 'O', 'C', 'A'}) or_return
	long, known := is_long.?
	if !known {
		head := table_provider_head(self) or_return
		long = head_index_to_loc_format(&head) == 1
	}
	return loca_read(data, long)
}

// Selects GLYF/LOCA before glyf/loca, independently of metrics.
// A present GLYF requires LOCA; it never uses the original loca offsets.
table_provider_selected_glyf_loca :: proc(
	self: ^$P,
	is_long: Maybe(bool),
) -> (
	glyf: Glyf,
	loca: Loca,
	err: Read_Error,
) {
	extended_glyf, extended_err := table_provider_glyf_extended(self)
	if extended_err == nil {
		loca = table_provider_loca_extended(self, is_long) or_return
		return extended_glyf, loca, nil
	}
	if !is_missing_table(extended_err, font_types.Tag{'G', 'L', 'Y', 'F'}) {
		return {}, {}, extended_err
	}
	original_glyf := table_provider_glyf(self) or_return
	loca = table_provider_loca(self, is_long) or_return
	return original_glyf, loca, nil
}

// Reads the `gvar` table only. A font may carry its glyph variations in
// GVAR instead; `table_provider_selected_gvar` chooses between
// them.
table_provider_gvar :: proc(self: ^$P) -> (value: Gvar, err: Read_Error) {
	when P == Tables {
		return tables_gvar(self)
	}
	return table_provider_expect_table(self, Gvar)
}

// Reads the `GVAR` table only (ISO/IEC 14496-22:2026).
table_provider_gvar_extended :: proc(self: ^$P) -> (value: Gvar_Extended, err: Read_Error) {
	when P == Tables {
		return tables_gvar_extended(self)
	}
	return table_provider_expect_table(self, Gvar_Extended)
}

// Selects GVAR before the original gvar table.
table_provider_selected_gvar :: proc(self: ^$P) -> (value: Selected_Gvar, err: Read_Error) {
	extended, extended_err := table_provider_gvar_extended(self)
	if extended_err == nil {
		return extended, nil
	}
	if !is_missing_table(extended_err, font_types.Tag{'G', 'V', 'A', 'R'}) {
		return {}, extended_err
	}
	return table_provider_gvar(self)
}

// Returns the array of entries for the control value table which is used
// for TrueType hinting.
table_provider_cvt :: proc(self: ^$P) -> (value: []font_types.Big_Endian(i16), err: Read_Error) {
	when P == Tables {
		return tables_cvt(self)
	}
	table_data := table_provider_expect_data_for_tag(self, font_types.Tag{'c', 'v', 't', ' '}) or_return
	return font_data_read_array(table_data, font_types.Big_Endian(i16), Range(int){0, len(table_data.bytes)})
}

// Returns the font program, which contains the TrueType instructions
// run once per font.
table_provider_fpgm :: proc(self: ^$P) -> (value: []u8, err: Read_Error) {
	when P == Tables {
		return tables_fpgm(self)
	}
	data := table_provider_expect_data_for_tag(self, font_types.Tag{'f', 'p', 'g', 'm'}) or_return
	return data.bytes, nil
}

// Returns the control value program, which contains the TrueType
// instructions run once per size.
table_provider_prep :: proc(self: ^$P) -> (value: []u8, err: Read_Error) {
	when P == Tables {
		return tables_prep(self)
	}
	data := table_provider_expect_data_for_tag(self, font_types.Tag{'p', 'r', 'e', 'p'}) or_return
	return data.bytes, nil
}

table_provider_cvar :: proc(self: ^$P) -> (value: Cvar, err: Read_Error) {
	when P == Tables {
		return tables_cvar(self)
	}
	return table_provider_expect_table(self, Cvar)
}

table_provider_cff :: proc(self: ^$P) -> (value: Cff, err: Read_Error) {
	when P == Tables {
		return tables_cff(self)
	}
	return table_provider_expect_table(self, Cff)
}

table_provider_cff2 :: proc(self: ^$P) -> (value: Cff2, err: Read_Error) {
	when P == Tables {
		return tables_cff2(self)
	}
	return table_provider_expect_table(self, Cff2)
}

table_provider_cmap :: proc(self: ^$P) -> (value: Cmap, err: Read_Error) {
	when P == Tables {
		return tables_cmap(self)
	}
	return table_provider_expect_table(self, Cmap)
}

// Reads the `DMAP` table (ISO/IEC 14496-22:2026).
table_provider_dmap :: proc(self: ^$P) -> (value: Dmap, err: Read_Error) {
	when P == Tables {
		return tables_dmap(self)
	}
	return table_provider_expect_table(self, Dmap)
}

table_provider_gdef :: proc(self: ^$P) -> (value: Gdef, err: Read_Error) {
	when P == Tables {
		return tables_gdef(self)
	}
	return table_provider_expect_table(self, Gdef)
}

table_provider_gpos :: proc(self: ^$P) -> (value: Gpos, err: Read_Error) {
	when P == Tables {
		return tables_gpos(self)
	}
	return table_provider_expect_table(self, Gpos)
}

table_provider_gsub :: proc(self: ^$P) -> (value: Gsub, err: Read_Error) {
	when P == Tables {
		return tables_gsub(self)
	}
	return table_provider_expect_table(self, Gsub)
}

table_provider_feat :: proc(self: ^$P) -> (value: Feat, err: Read_Error) {
	when P == Tables {
		return tables_feat(self)
	}
	return table_provider_expect_table(self, Feat)
}

table_provider_ltag :: proc(self: ^$P) -> (value: Ltag, err: Read_Error) {
	when P == Tables {
		return tables_ltag(self)
	}
	return table_provider_expect_table(self, Ltag)
}

table_provider_ankr :: proc(self: ^$P) -> (value: Ankr, err: Read_Error) {
	when P == Tables {
		return tables_ankr(self)
	}
	return table_provider_expect_table(self, Ankr)
}

table_provider_trak :: proc(self: ^$P) -> (value: Trak, err: Read_Error) {
	when P == Tables {
		return tables_trak(self)
	}
	return table_provider_expect_table(self, Trak)
}

table_provider_morx :: proc(self: ^$P) -> (value: Morx, err: Read_Error) {
	when P == Tables {
		return tables_morx(self)
	}
	return table_provider_expect_table(self, Morx)
}

table_provider_mort :: proc(self: ^$P) -> (value: Mort, err: Read_Error) {
	when P == Tables {
		return tables_mort(self)
	}
	return table_provider_expect_table(self, Mort)
}

table_provider_kerx :: proc(self: ^$P) -> (value: Kerx, err: Read_Error) {
	when P == Tables {
		return tables_kerx(self)
	}
	return table_provider_expect_table(self, Kerx)
}

table_provider_kern :: proc(self: ^$P) -> (value: Kern, err: Read_Error) {
	when P == Tables {
		return tables_kern(self)
	}
	return table_provider_expect_table(self, Kern)
}

table_provider_colr :: proc(self: ^$P) -> (value: Colr, err: Read_Error) {
	when P == Tables {
		return tables_colr(self)
	}
	return table_provider_expect_table(self, Colr)
}

table_provider_cpal :: proc(self: ^$P) -> (value: Cpal, err: Read_Error) {
	when P == Tables {
		return tables_cpal(self)
	}
	return table_provider_expect_table(self, Cpal)
}

table_provider_cblc :: proc(self: ^$P) -> (value: Cblc, err: Read_Error) {
	when P == Tables {
		return tables_cblc(self)
	}
	return table_provider_expect_table(self, Cblc)
}

table_provider_cbdt :: proc(self: ^$P) -> (value: Cbdt, err: Read_Error) {
	when P == Tables {
		return tables_cbdt(self)
	}
	return table_provider_expect_table(self, Cbdt)
}

table_provider_eblc :: proc(self: ^$P) -> (value: Eblc, err: Read_Error) {
	when P == Tables {
		return tables_eblc(self)
	}
	return table_provider_expect_table(self, Eblc)
}

table_provider_ebdt :: proc(self: ^$P) -> (value: Ebdt, err: Read_Error) {
	when P == Tables {
		return tables_ebdt(self)
	}
	return table_provider_expect_table(self, Ebdt)
}

table_provider_sbix :: proc(self: ^$P) -> (value: Sbix, err: Read_Error) {
	when P == Tables {
		return tables_sbix(self)
	}
	// should we make the user pass this in?
	maxp := table_provider_selected_maxp(self) or_return
	num_glyphs := selected_maxp_num_glyphs(&maxp)
	data := table_provider_expect_data_for_tag(self, SBIX_TAG) or_return
	return sbix_read(data, num_glyphs)
}

table_provider_varc :: proc(self: ^$P) -> (value: Varc, err: Read_Error) {
	when P == Tables {
		return tables_varc(self)
	}
	return table_provider_expect_table(self, Varc)
}
