package mln_engine

@(require) import "base:runtime" // feature: font-face-shaper
@(require) import "core:strings" // feature: system-fonts
@(require) import "core:sync" // feature: font-face-shaper

@(require) import mln_style "mln:style" // feature: font-face-shaper
@(require) import "mln:support" // feature: font-face-shaper
@(require) import font_types "mln:third_party/font_types" // feature: font-face-shaper
@(require) import read_fonts "mln:third_party/read_fonts" // feature: font-face-shaper
@(require) import skrifa "mln:third_party/skrifa" // feature: font-face-shaper

// A font face that the map shapes text with and draws glyphs from.

when FEATURE_FONT_FACE_SHAPER {
	// The size glyphs are drawn and shaped at, in pixels per em.
	@(private)
	SDF_FONT_SIZE :: i32(24)

	when FEATURE_SYSTEM_FONTS && ODIN_OS == .Darwin {
		// The outlines from CoreText, nil where a face reads its own.
		@(private = "file")
		Face_Core_Text_Outlines :: Maybe(Outlines)
	} else {
		@(private = "file")
		Face_Core_Text_Outlines :: struct {}
	}

	// The glyph loader that a face and its clones share. Crosses threads.
	@(private = "file")
	Face_Scaler :: struct {
		using arc:          support.Arc,
		once:               sync.Once,
		// Made by `once`; the zero value until then.
		scaler:             skrifa.Scaler_Font, // Owned.
		// What `scaler` is from.
		contents_allocator: runtime.Allocator,
	}

	@(private = "file")
	face_scaler_destroy :: proc(self: ^Face_Scaler) {
		skrifa.scaler_font_destroy(&self.scaler)
	}

	// A font to shape with and draw from. Copy one with `face_clone`; free it
	// with `face_destroy`. Crosses threads.
	@(private)
	Face :: struct {
		// The font at its weight (`REGULAR_WEIGHT`, unless
		// made at another weight), or nil when the data
		// holds no font this can read or the font maps no characters.
		font:               Maybe(read_fonts.Font), // Owned.
		// The outline loader at `SDF_FONT_SIZE`, made on first use.
		scaler:             ^Face_Scaler, // Strong.
		has_bitmap_strikes: bool,
		// The colors that `COLR` glyphs draw with, straight sRGB RGBA; none
		// for a font without a `CPAL` table.
		resolved_palette:   ^support.Shared_Slice([4]u8), // Strong; may be nil.
		// The outlines from CoreText, at the face's weight, of a system font
		// whose outlines are in a format the map doesn't read. feature:
		// system-fonts, on Apple's platforms
		core_text_outlines: Face_Core_Text_Outlines, // Owned.
	}

	// Opens a face on `font_data`: an SFNT font or collection, or a WOFF or
	// WOFF2 file. Its character map is a Unicode, symbol or Mac Roman
	// `cmap` subtable; a font with none of those, such as a bare CFF font,
	// isn't valid.
	//
	// The face reads `font_data` instead of copying it, unless it is a WOFF
	// or WOFF2 file: then it reads the font decoded from it, and isn't valid
	// when that fails. A variable font is at the OpenType `weight` within
	// its `wght` axis, and italic (`ital` or `slnt`) when `italic` is set.
	// Its outlines come from CoreText where `font_data` says so.
	//
	// Takes ownership of `font_data`. Returns memory from `allocator`, which the
	// face and its clones also allocate from later; free it with `face_destroy`.
	@(private, require_results)
	face_make :: proc(font_data: Font_Data, weight: f32, italic: bool, allocator := context.allocator) -> Face {
		return face_with_palette(font_data, weight, italic, {}, nil, allocator)
	}

	// The colors of the palette that `palette` selects of `font`, or of its first
	// for one that it hasn't, with `overrides` in place of theirs; none for a
	// font without palettes. A strong reference from `allocator`; release it with
	// `support.arc_release`.
	@(private = "file", require_results)
	resolve_palette :: proc(
		font: ^read_fonts.Font,
		palette: mln_style.Font_Palette,
		overrides: []mln_style.Palette_Override,
		allocator: runtime.Allocator,
	) -> ^support.Shared_Slice([4]u8) {
		palettes := read_fonts.font_palettes(font)
		selected: read_fonts.Palette
		found := false
		switch palette.kind {
		case .Index:
			selected, found = read_fonts.palettes_get(palettes, u32(palette.index))
		case .Light, .Dark:
			usable: read_fonts.Palette_Type_Flag =
				.Usable_With_Light_Background if palette.kind == .Light else .Usable_With_Dark_Background
			index := u32(0)
			for candidate in read_fonts.palettes_iter_next(palettes, &index) {
				if type, typed := read_fonts.palette_palette_type(candidate); typed && usable in type {
					selected, found = candidate, true
					break
				}
			}
		}
		if !found {
			selected = read_fonts.palettes_get(palettes, 0) or_else {}
		}
		if len(selected.colors) == 0 {
			return nil
		}
		colors := make([][4]u8, len(selected.colors), allocator)
		defer delete(colors, allocator)
		for color, i in selected.colors {
			colors[i] = {color.red, color.green, color.blue, color.alpha}
		}
		for override in overrides {
			if int(override.index) < len(colors) {
				colors[override.index] = override.color
			}
		}
		return support.shared_slice_create(colors, nil, allocator)
	}

	// `face_make`, whose color glyphs draw with `palette` of the font, with
	// `overrides` in place of its colors.
	@(private, require_results)
	face_with_palette :: proc(
		font_data: Font_Data,
		weight: f32,
		italic: bool,
		palette: mln_style.Font_Palette,
		overrides: []mln_style.Palette_Override,
		allocator := context.allocator,
	) -> Face {
		// `data` stays zero when the file doesn't decode.
		data, err := to_sfnt(font_data, allocator)
		defer font_data_destroy(&data)
		font: Maybe(read_fonts.Font)
		if err == .None {
			source := read_fonts.Blob(font_data_shared(&data))
			if opened, ok := read_fonts.font_make(source, data.face_index, allocator); ok {
				if read_fonts.charmap_has_unicode(read_fonts.font_charmap(&opened)) {
					font = opened
				} else {
					read_fonts.font_destroy(&opened)
				}
			}
		}
		face := Face {
			scaler = support.arc_create(Face_Scaler{contents_allocator = allocator}, face_scaler_destroy, allocator),
		}
		if opened, ok := &font.?; ok {
			when FEATURE_SYSTEM_FONTS && ODIN_OS == .Darwin {
				if outlines := font_data_core_text_outlines(&data); outlines != nil {
					face.core_text_outlines = outlines_make(outlines, on_axis(opened, weight))
				}
			}
			styled := with_variations(opened^, weight, italic, data.variations[:], allocator)
			strikes := read_fonts.font_bitmap_strikes(&styled)
			face.has_bitmap_strikes = read_fonts.bitmap_strikes_source(&strikes) != nil
			face.resolved_palette = resolve_palette(&styled, palette, overrides, allocator)
			face.font = styled
		}
		return face
	}

	// Shares the font, the glyph loader and the CoreText font. Free the copy
	// with `face_destroy`.
	@(private, require_results)
	face_clone :: proc(self: ^Face) -> Face {
		face := Face {
			scaler             = support.arc_clone(self.scaler),
			has_bitmap_strikes = self.has_bitmap_strikes,
			resolved_palette   = support.arc_clone(self.resolved_palette),
		}
		if font, ok := &self.font.?; ok {
			face.font = read_fonts.font_clone(font)
		}
		when FEATURE_SYSTEM_FONTS && ODIN_OS == .Darwin {
			if outlines, ok := &self.core_text_outlines.?; ok {
				face.core_text_outlines = outlines_clone(outlines)
			}
		}
		return face
	}

	// Releases what the face holds.
	@(private)
	face_destroy :: proc(self: ^Face) {
		if font, ok := &self.font.?; ok {
			read_fonts.font_destroy(font)
		}
		support.arc_release(self.scaler)
		support.arc_release(self.resolved_palette)
		when FEATURE_SYSTEM_FONTS && ODIN_OS == .Darwin {
			if outlines, ok := &self.core_text_outlines.?; ok {
				outlines_destroy(outlines)
			}
		}
		self^ = {}
	}

	@(private, require_results)
	face_is_valid :: proc(self: ^Face) -> bool {
		return self.font != nil
	}

	// The font at the face's weight, nil when not valid. Borrowed: valid while
	// `self` lives and doesn't move.
	@(private, require_results)
	face_font :: proc(self: ^Face) -> ^read_fonts.Font {
		font, _ := &self.font.?
		return font
	}

	// The outline loader of a valid face, without hinting: a field that all sizes
	// and rotations share needs the outline as designed, whatever a screen's pixel
	// grid. nil when not valid. Borrowed: valid while `self`, or a clone of it, lives.
	@(private, require_results)
	face_scaler :: proc(self: ^Face) -> ^skrifa.Scaler_Font {
		Env :: struct {
			font:   ^read_fonts.Font,
			scaler: ^Face_Scaler,
		}
		font := face_font(self)
		if font == nil {
			return nil
		}
		env := Env{font, self.scaler}
		sync.once_do(&self.scaler.once, proc(data: rawptr) {
				env := (^Env)(data)
				env.scaler.scaler = skrifa.scaler_font_unhinted(
					read_fonts.font_clone(env.font),
					f32(SDF_FONT_SIZE),
					env.scaler.contents_allocator,
				)
			}, &env)
		return &self.scaler.scaler
	}

	// The colors that `COLR` glyphs draw with, straight sRGB RGBA. Borrowed:
	// valid while `self`, or a clone of it, lives.
	@(private, require_results)
	face_resolved_palette :: proc(self: ^Face) -> [][4]u8 {
		return support.shared_slice_items(self.resolved_palette)
	}

	// Whether the glyph at `index` draws from the font's `COLR`, `sbix` or `CBDT`
	// table.
	@(private, require_results)
	face_is_color_glyph :: proc(self: ^Face, index: u16) -> bool {
		font := face_font(self)
		if font == nil {
			return false
		}
		id := font_types.Glyph_Id(u32(index))
		if len(face_resolved_palette(self)) != 0 {
			if _, found := read_fonts.color_glyphs_get(read_fonts.font_color_glyphs(font), id); found {
				return true
			}
		}
		if !self.has_bitmap_strikes {
			return false
		}
		_, found := select_color_bitmap(font, id, nil)
		return found
	}

	// The index of the glyph the font maps `c_` to, if the map can draw it:
	// a glyph other than `.notdef`, whose index fits a glyph ID and whose
	// colors or outline the map reads, or CoreText draws.
	@(private, require_results)
	face_glyph_of :: proc(self: ^Face, c_: rune) -> (id: u16, ok: bool) {
		font := face_font(self)
		if font == nil {
			return
		}
		glyph := read_fonts.charmap_map_unicode(read_fonts.font_charmap(font), u32(c_)) or_return
		index := support.try_int_cast(u16, u32(glyph)) or_return
		if index == 0 {
			return
		}
		if face_is_color_glyph(self, index) {
			return index, true
		}
		when FEATURE_SYSTEM_FONTS && ODIN_OS == .Darwin {
			if outlines := face_core_text_outlines(self); outlines != nil {
				outlines_has_glyph(outlines, index) or_return
				return index, true
			}
		}
		scaler := face_scaler(self)
		if scaler == nil {
			return
		}
		_ = skrifa.scaler_font_outline(scaler, font_types.Glyph_Id(u32(index))) or_return
		return index, true
	}

	when FEATURE_SYSTEM_FONTS && ODIN_OS == .Darwin {
		// The outlines from CoreText, if the face's outlines come from there;
		// nil for none. Borrowed: valid while `self` lives.
		@(private, require_results)
		face_core_text_outlines :: proc(self: ^Face) -> ^Outlines {
			outlines, _ := &self.core_text_outlines.?
			return outlines
		}
	}
}

when FEATURE_SYSTEM_FONTS {
	// A font file, opened to find which characters the map can draw from it.
	//
	// Free one with `font_file_destroy`. Crosses threads.
	@(private)
	Font_File :: struct {
		face: Face, // Owned.
	}

	// The font in `data`, as a font face reads it; `ok` is false when
	// it isn't a font the map can draw.
	//
	// Takes ownership of `data`. Returns memory from `allocator`; free it with
	// `font_file_destroy`.
	@(private, require_results)
	font_file_make :: proc(data: Font_Data, allocator := context.allocator) -> (file: Font_File, ok: bool) {
		// Which characters a font draws doesn't depend on its weight or style.
		face := face_make(data, REGULAR_WEIGHT, false, allocator)
		if !face_is_valid(&face) {
			face_destroy(&face)
			return
		}
		return {face = face}, true
	}

	// Releases the face.
	@(private)
	font_file_destroy :: proc(self: ^Font_File) {
		face_destroy(&self.face)
	}

	// Whether the map can draw `c_` from the font: the font maps it to a
	// glyph whose outline the map reads, or CoreText draws. A font whose
	// outlines are in a format neither reads has none.
	@(private, require_results)
	font_file_has_char :: proc(self: ^Font_File, c_: rune) -> bool {
		_, ok := face_glyph_of(&self.face, c_)
		return ok
	}

}
