package mln_third_party_harfrust

// The font queries of `Shaper_Font`, its batches' cursors and the building
// of the font-wide layout data. The types are in shaper_font.odin.

import "base:intrinsics"
import "core:sync"
import "mln:support"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

// Returns a new shaping font with independent horizontal and vertical scales applied.
@(private)
shaper_font_with_scale_separate :: proc(self: Shaper_Font, x_scale: i32, y_scale: i32) -> Shaper_Font {
	self := self
	shaper_font_set_scale_separate(&self, x_scale, y_scale)
	return self
}

// Maps a character using the font's own charmap.
@(private)
shaper_font_nominal_glyph :: proc(self: ^Shaper_Font, codepoint: u32) -> (glyph: font_types.Glyph_Id, ok: bool) {
	cache := self.cmap_cache
	if cache != nil {
		if gid, cached := cache_get(cache, codepoint); cached {
			return font_types.Glyph_Id(gid), true
		}
	}
	glyph = shaper_font_map_unicode(self, codepoint) or_return
	if cache != nil {
		cache_set(cache, codepoint, u32(glyph))
	}
	return glyph, true
}

// Maps a batch of codepoints using the font's own charmap.
@(private)
shaper_font_nominal_glyphs :: proc(self: ^Shaper_Font, glyphs: Nominal_Glyphs) -> int {
	done := 0
	it := Nominal_Glyphs_Iter {
		infos = glyphs.infos,
	}
	for codepoint, glyph in nominal_glyphs_iter_next(&it) {
		glyph^ = shaper_font_nominal_glyph(self, codepoint) or_break
		done += 1
	}
	return done
}

// Maps a variation sequence using the font's own charmap.
@(private)
shaper_font_variation_glyph :: proc(
	self: ^Shaper_Font,
	codepoint: u32,
	selector: u32,
) -> (
	glyph: font_types.Glyph_Id,
	ok: bool,
) {
	if !read_fonts.charmap_has_unicode_variants(self.charmap) {
		return {}, false
	}
	if page := shaper_font_symbol_font_page(self); page != 0xB200 && page != 0xB300 {
		return read_fonts.charmap_map_unicode_variant(self.charmap, codepoint, selector)
	}
	// A default UVS uses the same legacy Arabic remapping as a nominal
	// lookup. Keep the raw DMAP and cmap subtables in precedence order so
	// we can distinguish a default entry from an absent sequence.
	sync.once_do(&self.legacy_uvs_once, proc(data: rawptr) {
			self := (^Shaper_Font)(data)
			tables := read_fonts.font_tables(self.font)
			if dmap, err := read_fonts.tables_dmap(tables); err == nil {
				table := read_fonts.dmap_as_cmap(&dmap)
				if _, subtable, found := read_fonts.cmap_uvs_subtable(&table); found {
					self.legacy_uvs[0] = subtable
				}
			}
			if table, err := read_fonts.tables_cmap(tables); err == nil {
				if _, subtable, found := read_fonts.cmap_uvs_subtable(&table); found {
					self.legacy_uvs[1] = subtable
				}
			}
		}, self)
	for &entry in self.legacy_uvs {
		subtable := (&entry.?) or_continue
		variant := read_fonts.uvs_subtable_map_variant(subtable, codepoint, selector) or_continue
		switch mapped in variant {
		case read_fonts.Map_Variant_Use_Default:
			return shaper_font_nominal_glyph(self, codepoint)
		case font_types.Glyph_Id:
			return mapped, mapped != font_types.GLYPH_ID_NOTDEF
		}
	}
	return {}, false
}

// Returns the scaled horizontal advance from the font's own tables.
@(private)
shaper_font_glyph_h_advance :: proc(self: ^Shaper_Font, glyph: font_types.Glyph_Id) -> i32 {
	metrics := shaper_font_glyph_metrics(self)
	return scale_clamp_x_advance(&self.scale, read_fonts.scaled_glyph_metrics_h_advance(&metrics, glyph))
}

// Writes scaled horizontal advances from the font's own tables.
@(private)
shaper_font_glyph_h_advances :: proc(self: ^Shaper_Font, advances: Advances) {
	metrics := shaper_font_glyph_metrics(self)
	read_fonts.scaled_glyph_metrics_h_advance_batched(
		&metrics,
		proc(advance: i32, scale: ^Scale) -> i32 {return scale_clamp_x_advance(scale, advance)},
		Advances_Iter{infos = advances.infos, positions = advances.positions},
		advances_iter_next,
		&self.scale,
	)
}

// Returns the scaled vertical advance from the font's own tables.
@(private)
shaper_font_glyph_v_advance :: proc(self: ^Shaper_Font, glyph: font_types.Glyph_Id) -> i32 {
	// Without vertical metrics every glyph advances by a horizontal line.
	vmtx, err := read_fonts.tables_vmtx(read_fonts.font_tables(self.font))
	if err != nil || len(read_fonts.vmtx_v_metrics(&vmtx)) == 0 {
		line_metrics := read_fonts.metrics_scaled(read_fonts.font_metrics(self.font), self.scale, &scale_type)
		if line, ok := read_fonts.scaled_metrics_h_line(&line_metrics); ok {
			return intrinsics.saturating_sub(line.descender, line.ascender)
		}
	}
	metrics := shaper_font_glyph_metrics(self)
	advance := scale_clamp_y_advance(&self.scale, read_fonts.scaled_glyph_metrics_v_advance(&metrics, glyph))
	return intrinsics.saturating_sub(i32(0), advance)
}

// Returns the scaled vertical origin from the font's own tables.
@(private)
shaper_font_glyph_v_origin :: proc(self: ^Shaper_Font, glyph: font_types.Glyph_Id) -> (x: i32, y: i32) {
	metrics := shaper_font_glyph_metrics(self)
	y = read_fonts.scaled_glyph_metrics_v_origin_y(&metrics, glyph)
	return shaper_font_glyph_h_advance(self, glyph) / 2, y
}

// Returns the scaled glyph extents from the font's own tables.
@(private)
shaper_font_glyph_extents :: proc(
	self: ^Shaper_Font,
	glyph: font_types.Glyph_Id,
) -> (
	extents: Glyph_Extents,
	ok: bool,
) {
	metrics := shaper_font_glyph_metrics(self)
	scaled := read_fonts.scaled_glyph_metrics_extents(&metrics, glyph).? or_return
	extents = {
		x_bearing = scaled.x_bearing,
		y_bearing = scaled.y_bearing,
		width     = scaled.width,
		height    = intrinsics.saturating_sub(i32(0), scaled.height),
	}
	return extents, true
}

// The next codepoint and the slot its glyph is written to, which borrows
// from the batch.
@(private)
nominal_glyphs_iter_next :: proc(
	self: ^Nominal_Glyphs_Iter,
) -> (
	codepoint: u32,
	glyph: ^font_types.Glyph_Id,
	ok: bool,
) {
	#assert(size_of(font_types.Glyph_Id) == size_of(u32))
	if self.index >= len(self.infos) {
		return 0, nil, false
	}
	info := &self.infos[self.index]
	self.index += 1
	return info.glyph_id, (^font_types.Glyph_Id)(&info.vars[GLYPH_INFO_NORMALIZER_GLYPH_INDEX_VAR.var_index - 1]), true
}

// The batch of the buffer's glyphs, which borrows from it. It is empty if
// the buffer's positions or glyphs are fewer than its length.
@(private)
advances_make :: proc(buffer: ^Buffer) -> Advances {
	if buffer.len > len(buffer.info) || buffer.len > len(buffer.pos) {
		// The batch has one length for both arrays, so a short one empties it.
		return {}
	}
	return {infos = buffer.info[:buffer.len], positions = buffer.pos[:buffer.len]}
}

// The next glyph and the slot its advance is written to, which borrows from
// the batch.
@(private)
advances_iter_next :: proc(self: ^Advances_Iter) -> (glyph: font_types.Glyph_Id, advance: ^i32, ok: bool) {
	if self.index >= len(self.infos) || self.index >= len(self.positions) {
		return {}, nil, false
	}
	info, pos := &self.infos[self.index], &self.positions[self.index]
	self.index += 1
	return glyph_info_as_glyph(info), &pos.x_advance, true
}

// Builds the layout data every shaper of `font` shares. Free it with
// `layout_cache_destroy`.
@(private)
layout_cache_make :: proc(font: ^read_fonts.Font, allocator := context.allocator) -> Layout_Cache {
	tables := read_fonts.font_tables(font)
	host := read_fonts._table_cache_host(font)
	ot := ot_cache_make(support.arc_clone(host), allocator)
	aat := aat_cache_make(host, &ot, allocator)
	_, has_trak := read_fonts.tables_trak_data(tables)
	_, has_stat := read_fonts.tables_stat_data(tables)
	return {ot = ot, aat = aat, cmap = cache_make(21, 19, 256, u32), apply_trak = has_trak && has_stat}
}

// Returns cached layout data, or nil if the read_fonts interop slot
// contains an unexpected type. Borrowed: valid until the font is freed.
@(private)
layout_cache :: proc(font: ^read_fonts.Font) -> ^Layout_Cache {
	data := read_fonts._get_or_init_shaping_data(
		font,
		proc(font: ^read_fonts.Font) -> support.Erased {
			// The font keeps the data past this call, so it comes from the
			// allocator of the font's tables, not the caller's. Only an SFNT font
			// has tables.
			allocator := support.process_allocator()
			if host := read_fonts._table_cache_host(font); host != nil {
				allocator = host.arc.allocator
				support.arc_release(host)
			}
			return support.erased_make(layout_cache_make(font, allocator), layout_cache_destroy, allocator)
		},
		font,
	)
	cache, _ := support.erased_get(data, Layout_Cache)
	return cache
}

// The font's layout data as shaping reads it. Borrowed: valid until the shaper
// font is moved or freed.
@(private)
shaper_font_layout :: proc(self: ^Shaper_Font) -> Layout_Data {
	return {ot = &self.ot, aat = &self.aat, units_per_em = self.units_per_em, apply_trak = self.apply_trak}
}

@(private)
shaper_font_has_glyph :: proc(self: ^Shaper_Font, codepoint: u32) -> bool {
	_, ok := shaper_font_nominal_glyph(self, codepoint)
	return ok
}

@(private = "file")
shaper_font_symbol_font_page :: proc(self: ^Shaper_Font) -> u16 {
	sync.once_do(&self.symbol_font_page_once, proc(data: rawptr) {
			self := (^Shaper_Font)(data)
			if read_fonts.charmap_unicode_is_symbol(self.charmap) {
				os2, err := read_fonts.tables_os2(read_fonts.font_tables(self.font))
				self.symbol_font_page = legacy_symbol_font_page(&os2 if err == nil else nil)
			}
		}, self)
	return self.symbol_font_page
}

@(private = "file")
shaper_font_glyph_metrics :: proc(self: ^Shaper_Font) -> read_fonts.Scaled_Glyph_Metrics(Scale, i32) {
	sync.once_do(&self.glyph_metrics_once, proc(data: rawptr) {
			self := (^Shaper_Font)(data)
			self.glyph_metrics = read_fonts.font_glyph_metrics(self.font)
		}, self)
	return read_fonts.glyph_metrics_scaled(self.glyph_metrics, self.scale, &scale_type)
}

@(private = "file")
shaper_font_map_unicode :: proc(self: ^Shaper_Font, codepoint: u32) -> (glyph: font_types.Glyph_Id, ok: bool) {
	if glyph, ok = read_fonts.charmap_map_unicode(self.charmap, codepoint); ok {
		return glyph, true
	}
	mapped: u32
	switch shaper_font_symbol_font_page(self) {
	case 0xB200:
		mapped = arabic_pua_map(codepoint, true)
	case 0xB300:
		mapped = arabic_pua_map(codepoint, false)
	}
	if mapped == 0 {
		return {}, false
	}
	return read_fonts.charmap_map_unicode(self.charmap, mapped)
}

// The high byte of `fsSelection` of a version 0 OS/2 table (nil for none),
// which names the encoding of a legacy symbol font.
@(private = "file")
legacy_symbol_font_page :: proc(os2: ^read_fonts.Os2) -> u16 {
	if os2 == nil || read_fonts.os2_version(os2) != 0 {
		return 0
	}
	page, _ := read_fonts.font_data_read_at(
		read_fonts.os2_offset_data(os2),
		u16,
		read_fonts.os2_fs_selection_byte_range(os2).start,
	)
	return page & 0xFF00
}

// The private use codepoint a legacy Arabic font maps in place of
// `codepoint`; 0 for none.
@(private = "file")
arabic_pua_map :: proc(codepoint: u32, simplified: bool) -> u32 {
	return u32(arabic_pua_simp_map(int(codepoint)) if simplified else arabic_pua_trad_map(int(codepoint)))
}
