package mln_third_party_harfrust

// Applies the font's GSUB lookups that `plan` chose.
@(private)
gsub_substitute :: proc(plan: ^Shape_Plan, font: ^Shaper_Font, buffer: ^Buffer) {
	table, ok := ot_data_gsub(shaper_font_layout(font).ot)
	apply_layout_table(plan, font, buffer, &table if ok else nil)
}
