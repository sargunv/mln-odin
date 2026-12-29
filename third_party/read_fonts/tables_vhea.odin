package mln_third_party_read_fonts

// The [vhea (Vertical Header)](https://docs.microsoft.com/en-us/typography/opentype/spec/vhea) table

import font_types "mln:third_party/font_types"

// A vertical header from VHEA or vhea.
Selected_Vhea :: union #no_nil {
	// The original `vhea` table.
	Vhea,
	// The `VHEA` table (ISO/IEC 14496-22:2026).
	Vhea_Extended,
}

// Number of long metric records.
selected_vhea_number_of_long_ver_metrics :: proc(self: ^Selected_Vhea) -> u32 {
	switch &table in self^ {
	case Vhea:
		return u32(vhea_number_of_long_ver_metrics(&table))
	case Vhea_Extended:
		return vhea_extended_number_of_long_ver_metrics(&table)
	}
	return 0
}

// Maximum advance height.
//
// VHEA states this as a signed value, which is read as unsigned like
// that of vhea, HHEA and hhea.
selected_vhea_advance_height_max :: proc(self: ^Selected_Vhea) -> font_types.Uf_Word {
	switch &table in self^ {
	case Vhea:
		return vhea_advance_height_max(&table)
	case Vhea_Extended:
		return font_types.Uf_Word(u16(i16(vhea_extended_advance_height_max(&table))))
	}
	return 0
}

// Returns `version` from the selected table.
selected_vhea_version :: proc(self: ^Selected_Vhea) -> font_types.Version16_Dot16 {
	switch &table in self^ {
	case Vhea:
		return vhea_version(&table)
	case Vhea_Extended:
		return vhea_extended_version(&table)
	}
	return {}
}

// Returns `ascender` from the selected table.
selected_vhea_ascender :: proc(self: ^Selected_Vhea) -> font_types.F_Word {
	switch &table in self^ {
	case Vhea:
		return vhea_ascender(&table)
	case Vhea_Extended:
		return vhea_extended_ascender(&table)
	}
	return {}
}

// Returns `descender` from the selected table.
selected_vhea_descender :: proc(self: ^Selected_Vhea) -> font_types.F_Word {
	switch &table in self^ {
	case Vhea:
		return vhea_descender(&table)
	case Vhea_Extended:
		return vhea_extended_descender(&table)
	}
	return {}
}

// Returns `line_gap` from the selected table.
selected_vhea_line_gap :: proc(self: ^Selected_Vhea) -> font_types.F_Word {
	switch &table in self^ {
	case Vhea:
		return vhea_line_gap(&table)
	case Vhea_Extended:
		return vhea_extended_line_gap(&table)
	}
	return {}
}

// Returns `min_top_side_bearing` from the selected table.
selected_vhea_min_top_side_bearing :: proc(self: ^Selected_Vhea) -> font_types.F_Word {
	switch &table in self^ {
	case Vhea:
		return vhea_min_top_side_bearing(&table)
	case Vhea_Extended:
		return vhea_extended_min_top_side_bearing(&table)
	}
	return {}
}

// Returns `min_bottom_side_bearing` from the selected table.
selected_vhea_min_bottom_side_bearing :: proc(self: ^Selected_Vhea) -> font_types.F_Word {
	switch &table in self^ {
	case Vhea:
		return vhea_min_bottom_side_bearing(&table)
	case Vhea_Extended:
		return vhea_extended_min_bottom_side_bearing(&table)
	}
	return {}
}

// Returns `y_max_extent` from the selected table.
selected_vhea_y_max_extent :: proc(self: ^Selected_Vhea) -> font_types.F_Word {
	switch &table in self^ {
	case Vhea:
		return vhea_y_max_extent(&table)
	case Vhea_Extended:
		return vhea_extended_y_max_extent(&table)
	}
	return {}
}

// Returns `caret_slope_rise` from the selected table.
selected_vhea_caret_slope_rise :: proc(self: ^Selected_Vhea) -> i16 {
	switch &table in self^ {
	case Vhea:
		return vhea_caret_slope_rise(&table)
	case Vhea_Extended:
		return vhea_extended_caret_slope_rise(&table)
	}
	return {}
}

// Returns `caret_slope_run` from the selected table.
selected_vhea_caret_slope_run :: proc(self: ^Selected_Vhea) -> i16 {
	switch &table in self^ {
	case Vhea:
		return vhea_caret_slope_run(&table)
	case Vhea_Extended:
		return vhea_extended_caret_slope_run(&table)
	}
	return {}
}

// Returns `caret_offset` from the selected table.
selected_vhea_caret_offset :: proc(self: ^Selected_Vhea) -> i16 {
	switch &table in self^ {
	case Vhea:
		return vhea_caret_offset(&table)
	case Vhea_Extended:
		return vhea_extended_caret_offset(&table)
	}
	return {}
}

// Returns `metric_data_format` from the selected table.
selected_vhea_metric_data_format :: proc(self: ^Selected_Vhea) -> i16 {
	switch &table in self^ {
	case Vhea:
		return vhea_metric_data_format(&table)
	case Vhea_Extended:
		return vhea_extended_metric_data_format(&table)
	}
	return {}
}
