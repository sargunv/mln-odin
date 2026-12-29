package mln_third_party_read_fonts

// The [maxp](https://docs.microsoft.com/en-us/typography/opentype/spec/maxp) table

import font_types "mln:third_party/font_types"

// A maximum profile from MAXP or the original maxp table.
Selected_Maxp :: union #no_nil {
	// The original `maxp` table.
	Maxp,
	// The `MAXP` table (ISO/IEC 14496-22:2026).
	Maxp_Extended,
}

// Returns the glyph count without narrowing it to 16 bits.
selected_maxp_num_glyphs :: proc(self: ^Selected_Maxp) -> u32 {
	switch &table in self^ {
	case Maxp:
		return u32(maxp_num_glyphs(&table))
	case Maxp_Extended:
		return font_types.uint24_to_u32(maxp_extended_num_glyphs(&table))
	}
	return 0
}

// Returns `version` from the selected table.
selected_maxp_version :: proc(self: ^Selected_Maxp) -> font_types.Version16_Dot16 {
	switch &table in self^ {
	case Maxp:
		return maxp_version(&table)
	case Maxp_Extended:
		return maxp_extended_version(&table)
	}
	return {}
}

// Returns `max_points` from the selected table.
selected_maxp_max_points :: proc(self: ^Selected_Maxp) -> (value: u16, ok: bool) {
	switch &table in self^ {
	case Maxp:
		return maxp_max_points(&table)
	case Maxp_Extended:
		return maxp_extended_max_points(&table)
	}
	return {}, false
}

// Returns `max_contours` from the selected table.
selected_maxp_max_contours :: proc(self: ^Selected_Maxp) -> (value: u16, ok: bool) {
	switch &table in self^ {
	case Maxp:
		return maxp_max_contours(&table)
	case Maxp_Extended:
		return maxp_extended_max_contours(&table)
	}
	return {}, false
}

// Returns `max_composite_points` from the selected table.
selected_maxp_max_composite_points :: proc(self: ^Selected_Maxp) -> (value: u16, ok: bool) {
	switch &table in self^ {
	case Maxp:
		return maxp_max_composite_points(&table)
	case Maxp_Extended:
		return maxp_extended_max_composite_points(&table)
	}
	return {}, false
}

// Returns `max_composite_contours` from the selected table.
selected_maxp_max_composite_contours :: proc(self: ^Selected_Maxp) -> (value: u16, ok: bool) {
	switch &table in self^ {
	case Maxp:
		return maxp_max_composite_contours(&table)
	case Maxp_Extended:
		return maxp_extended_max_composite_contours(&table)
	}
	return {}, false
}

// Returns `max_zones` from the selected table.
selected_maxp_max_zones :: proc(self: ^Selected_Maxp) -> (value: u16, ok: bool) {
	switch &table in self^ {
	case Maxp:
		return maxp_max_zones(&table)
	case Maxp_Extended:
		return maxp_extended_max_zones(&table)
	}
	return {}, false
}

// Returns `max_twilight_points` from the selected table.
selected_maxp_max_twilight_points :: proc(self: ^Selected_Maxp) -> (value: u16, ok: bool) {
	switch &table in self^ {
	case Maxp:
		return maxp_max_twilight_points(&table)
	case Maxp_Extended:
		return maxp_extended_max_twilight_points(&table)
	}
	return {}, false
}

// Returns `max_storage` from the selected table.
selected_maxp_max_storage :: proc(self: ^Selected_Maxp) -> (value: u16, ok: bool) {
	switch &table in self^ {
	case Maxp:
		return maxp_max_storage(&table)
	case Maxp_Extended:
		return maxp_extended_max_storage(&table)
	}
	return {}, false
}

// Returns `max_function_defs` from the selected table.
selected_maxp_max_function_defs :: proc(self: ^Selected_Maxp) -> (value: u16, ok: bool) {
	switch &table in self^ {
	case Maxp:
		return maxp_max_function_defs(&table)
	case Maxp_Extended:
		return maxp_extended_max_function_defs(&table)
	}
	return {}, false
}

// Returns `max_instruction_defs` from the selected table.
selected_maxp_max_instruction_defs :: proc(self: ^Selected_Maxp) -> (value: u16, ok: bool) {
	switch &table in self^ {
	case Maxp:
		return maxp_max_instruction_defs(&table)
	case Maxp_Extended:
		return maxp_extended_max_instruction_defs(&table)
	}
	return {}, false
}

// Returns `max_stack_elements` from the selected table.
selected_maxp_max_stack_elements :: proc(self: ^Selected_Maxp) -> (value: u16, ok: bool) {
	switch &table in self^ {
	case Maxp:
		return maxp_max_stack_elements(&table)
	case Maxp_Extended:
		return maxp_extended_max_stack_elements(&table)
	}
	return {}, false
}

// Returns `max_size_of_instructions` from the selected table.
selected_maxp_max_size_of_instructions :: proc(self: ^Selected_Maxp) -> (value: u16, ok: bool) {
	switch &table in self^ {
	case Maxp:
		return maxp_max_size_of_instructions(&table)
	case Maxp_Extended:
		return maxp_extended_max_size_of_instructions(&table)
	}
	return {}, false
}

// Returns `max_component_elements` from the selected table.
selected_maxp_max_component_elements :: proc(self: ^Selected_Maxp) -> (value: u16, ok: bool) {
	switch &table in self^ {
	case Maxp:
		return maxp_max_component_elements(&table)
	case Maxp_Extended:
		return maxp_extended_max_component_elements(&table)
	}
	return {}, false
}

// Returns `max_component_depth` from the selected table.
selected_maxp_max_component_depth :: proc(self: ^Selected_Maxp) -> (value: u16, ok: bool) {
	switch &table in self^ {
	case Maxp:
		return maxp_max_component_depth(&table)
	case Maxp_Extended:
		return maxp_extended_max_component_depth(&table)
	}
	return {}, false
}
