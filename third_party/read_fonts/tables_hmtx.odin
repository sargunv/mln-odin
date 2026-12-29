package mln_third_party_read_fonts

// The [hmtx (Horizontal Metrics)](https://docs.microsoft.com/en-us/typography/opentype/spec/hmtx) table

import font_types "mln:third_party/font_types"

// Returns the advance width for the given glyph identifier.
hmtx_advance :: proc(self: ^Hmtx, glyph_id: font_types.Glyph_Id) -> (value: u16, ok: bool) {
	return advance(hmtx_h_metrics(self), glyph_id)
}

// Returns the left side bearing for the given glyph identifier.
hmtx_side_bearing :: proc(self: ^Hmtx, glyph_id: font_types.Glyph_Id) -> (value: i16, ok: bool) {
	return side_bearing(hmtx_h_metrics(self), hmtx_left_side_bearings(self), glyph_id)
}

// Returns the advance width for the given glyph identifier.
hmtx_extended_advance :: proc(self: ^Hmtx_Extended, glyph_id: font_types.Glyph_Id) -> (value: u16, ok: bool) {
	return advance(hmtx_extended_h_metrics(self), glyph_id)
}

// Returns the left side bearing for the given glyph identifier.
hmtx_extended_side_bearing :: proc(self: ^Hmtx_Extended, glyph_id: font_types.Glyph_Id) -> (value: i16, ok: bool) {
	return side_bearing(hmtx_extended_h_metrics(self), hmtx_extended_left_side_bearings(self), glyph_id)
}

// The advance of the glyph's long metric, else of the last one; `ok =
// false` when there are none.
@(private)
advance :: proc(metrics: []Long_Metric, glyph_id: font_types.Glyph_Id) -> (value: u16, ok: bool) {
	if len(metrics) == 0 {
		return
	}
	return long_metric_advance(metrics[min(int(glyph_id), len(metrics) - 1)]), true
}

// The side bearing of the glyph's long metric, else of its bare side
// bearing; `ok = false` when it has neither.
@(private)
side_bearing :: proc(
	metrics: []Long_Metric,
	side_bearings: []font_types.Big_Endian(i16),
	glyph_id: font_types.Glyph_Id,
) -> (
	value: i16,
	ok: bool,
) {
	ix := int(glyph_id)
	if ix < len(metrics) {
		return long_metric_side_bearing(metrics[ix]), true
	}
	bearing_ix := ix - len(metrics)
	if bearing_ix < len(side_bearings) {
		return font_types.big_endian_get(side_bearings[bearing_ix]), true
	}
	return 0, false
}

// Unvaried per-glyph records from HMTX/hmtx or VMTX/vmtx.
//
// Both tables hold the same records, so one type reads either, and which
// direction it describes is fixed when it is read.
//
// Obtain these through `table_provider_h_glyph_metric_records` or
// `table_provider_v_glyph_metric_records`. Uppercase tables are selected
// independently of the outlines, with the original tables used if they are
// absent. Nothing here depends on a location, so every location shares one
// parse.
Glyph_Metric_Records :: struct {
	metrics:  []Long_Metric, // Borrowed: valid until the font data is freed.
	// Bare side bearings after the last long metric.
	bearings: []font_types.Big_Endian(i16), // Borrowed: valid until the font data is freed.
}

// The records of one table, whichever the font would select.
glyph_metric_records_from_hmtx :: proc(table: Hmtx) -> Glyph_Metric_Records {
	table := table
	return {metrics = hmtx_h_metrics(&table), bearings = hmtx_left_side_bearings(&table)}
}

glyph_metric_records_from_hmtx_extended :: proc(table: Hmtx_Extended) -> Glyph_Metric_Records {
	table := table
	return {metrics = hmtx_extended_h_metrics(&table), bearings = hmtx_extended_left_side_bearings(&table)}
}

glyph_metric_records_from_vmtx :: proc(table: Vmtx) -> Glyph_Metric_Records {
	table := table
	return {metrics = vmtx_v_metrics(&table), bearings = vmtx_top_side_bearings(&table)}
}

glyph_metric_records_from_vmtx_extended :: proc(table: Vmtx_Extended) -> Glyph_Metric_Records {
	table := table
	return {metrics = vmtx_extended_v_metrics(&table), bearings = vmtx_extended_top_side_bearings(&table)}
}

// HMTX's records, or hmtx's when the font has no HMTX.
@(private)
glyph_metric_records_read_horizontal :: proc(tables: ^$P) -> (records: Glyph_Metric_Records, err: Read_Error) {
	extended, extended_err := table_provider_hmtx_extended(tables)
	if extended_err == nil {
		return glyph_metric_records_from_hmtx_extended(extended), nil
	}
	if !is_missing_table(extended_err, font_types.Tag{'H', 'M', 'T', 'X'}) {
		return {}, extended_err
	}
	table := table_provider_hmtx(tables) or_return
	return glyph_metric_records_from_hmtx(table), nil
}

// VMTX's records, or vmtx's when the font has no VMTX.
@(private)
glyph_metric_records_read_vertical :: proc(tables: ^$P) -> (records: Glyph_Metric_Records, err: Read_Error) {
	extended, extended_err := table_provider_vmtx_extended(tables)
	if extended_err == nil {
		return glyph_metric_records_from_vmtx_extended(extended), nil
	}
	if !is_missing_table(extended_err, font_types.Tag{'V', 'M', 'T', 'X'}) {
		return {}, extended_err
	}
	table := table_provider_vmtx(tables) or_return
	return glyph_metric_records_from_vmtx(table), nil
}

// Returns the unvaried advance, repeating the last record when needed.
// This does not check the font's glyph count.
glyph_metric_records_advance :: proc(
	self: ^Glyph_Metric_Records,
	glyph: font_types.Glyph_Id,
) -> (
	value: u16,
	ok: bool,
) {
	return advance(self.metrics, glyph)
}

// Returns the unvaried leading side bearing for a glyph.
glyph_metric_records_side_bearing :: proc(
	self: ^Glyph_Metric_Records,
	glyph: font_types.Glyph_Id,
) -> (
	value: i16,
	ok: bool,
) {
	return side_bearing(self.metrics, self.bearings, glyph)
}
