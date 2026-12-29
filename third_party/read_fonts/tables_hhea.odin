package mln_third_party_read_fonts

// The [hhea (Horizontal Header)](https://docs.microsoft.com/en-us/typography/opentype/spec/hhea) table

import font_types "mln:third_party/font_types"

// A horizontal header from HHEA or hhea.
Selected_Hhea :: union #no_nil {
	// The original `hhea` table.
	Hhea,
	// The `HHEA` table (ISO/IEC 14496-22:2026).
	Hhea_Extended,
}

// Number of long metric records.
selected_hhea_number_of_h_metrics :: proc(self: ^Selected_Hhea) -> u32 {
	switch &table in self^ {
	case Hhea:
		return u32(hhea_number_of_h_metrics(&table))
	case Hhea_Extended:
		return hhea_extended_number_of_h_metrics(&table)
	}
	return 0
}

// Returns `version` from the selected table.
selected_hhea_version :: proc(self: ^Selected_Hhea) -> font_types.Major_Minor {
	switch &table in self^ {
	case Hhea:
		return hhea_version(&table)
	case Hhea_Extended:
		return hhea_extended_version(&table)
	}
	return {}
}

// Returns `ascender` from the selected table.
selected_hhea_ascender :: proc(self: ^Selected_Hhea) -> font_types.F_Word {
	switch &table in self^ {
	case Hhea:
		return hhea_ascender(&table)
	case Hhea_Extended:
		return hhea_extended_ascender(&table)
	}
	return {}
}

// Returns `descender` from the selected table.
selected_hhea_descender :: proc(self: ^Selected_Hhea) -> font_types.F_Word {
	switch &table in self^ {
	case Hhea:
		return hhea_descender(&table)
	case Hhea_Extended:
		return hhea_extended_descender(&table)
	}
	return {}
}

// Returns `line_gap` from the selected table.
selected_hhea_line_gap :: proc(self: ^Selected_Hhea) -> font_types.F_Word {
	switch &table in self^ {
	case Hhea:
		return hhea_line_gap(&table)
	case Hhea_Extended:
		return hhea_extended_line_gap(&table)
	}
	return {}
}

// Returns `advance_width_max` from the selected table.
selected_hhea_advance_width_max :: proc(self: ^Selected_Hhea) -> font_types.Uf_Word {
	switch &table in self^ {
	case Hhea:
		return hhea_advance_width_max(&table)
	case Hhea_Extended:
		return hhea_extended_advance_width_max(&table)
	}
	return {}
}

// Returns `min_left_side_bearing` from the selected table.
selected_hhea_min_left_side_bearing :: proc(self: ^Selected_Hhea) -> font_types.F_Word {
	switch &table in self^ {
	case Hhea:
		return hhea_min_left_side_bearing(&table)
	case Hhea_Extended:
		return hhea_extended_min_left_side_bearing(&table)
	}
	return {}
}

// Returns `min_right_side_bearing` from the selected table.
selected_hhea_min_right_side_bearing :: proc(self: ^Selected_Hhea) -> font_types.F_Word {
	switch &table in self^ {
	case Hhea:
		return hhea_min_right_side_bearing(&table)
	case Hhea_Extended:
		return hhea_extended_min_right_side_bearing(&table)
	}
	return {}
}

// Returns `x_max_extent` from the selected table.
selected_hhea_x_max_extent :: proc(self: ^Selected_Hhea) -> font_types.F_Word {
	switch &table in self^ {
	case Hhea:
		return hhea_x_max_extent(&table)
	case Hhea_Extended:
		return hhea_extended_x_max_extent(&table)
	}
	return {}
}

// Returns `caret_slope_rise` from the selected table.
selected_hhea_caret_slope_rise :: proc(self: ^Selected_Hhea) -> i16 {
	switch &table in self^ {
	case Hhea:
		return hhea_caret_slope_rise(&table)
	case Hhea_Extended:
		return hhea_extended_caret_slope_rise(&table)
	}
	return {}
}

// Returns `caret_slope_run` from the selected table.
selected_hhea_caret_slope_run :: proc(self: ^Selected_Hhea) -> i16 {
	switch &table in self^ {
	case Hhea:
		return hhea_caret_slope_run(&table)
	case Hhea_Extended:
		return hhea_extended_caret_slope_run(&table)
	}
	return {}
}

// Returns `caret_offset` from the selected table.
selected_hhea_caret_offset :: proc(self: ^Selected_Hhea) -> i16 {
	switch &table in self^ {
	case Hhea:
		return hhea_caret_offset(&table)
	case Hhea_Extended:
		return hhea_extended_caret_offset(&table)
	}
	return {}
}

// Returns `metric_data_format` from the selected table.
selected_hhea_metric_data_format :: proc(self: ^Selected_Hhea) -> i16 {
	switch &table in self^ {
	case Hhea:
		return hhea_metric_data_format(&table)
	case Hhea_Extended:
		return hhea_extended_metric_data_format(&table)
	}
	return {}
}
