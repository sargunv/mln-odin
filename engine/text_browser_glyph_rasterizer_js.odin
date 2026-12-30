package mln_engine

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"

import mln_style "mln:style"
import "mln:support"

// The browser's `Local_Glyph_Rasterizer`: draws a glyph with an `OffscreenCanvas`,
// which the glyph store turns into a distance field.
//
// A glyph is a 24 px em drawn at 2x into a 60 by 60 bitmap, with a 3 px border, and
// the glyph's top measured per character. The font is each family of the font
// stack's names, then the rasterizer's own CSS font family, which the browser falls
// back from for a character the others lack. The weight and style come from the
// stack's first name (text_font_name.odin).

// 2x bitmap with 1x logical metrics.
@(private = "file")
TEXTURE_SCALE :: 2
@(private = "file")
FONT_SIZE :: 24 * TEXTURE_SCALE // An em (`ONE_EM`).
@(private = "file")
LOGICAL_SIZE :: 30
@(private = "file")
BITMAP_SIZE :: LOGICAL_SIZE * TEXTURE_SCALE
@(private = "file")
RASTER_BUFFER :: int(GLYPH_BORDER_SIZE) * TEXTURE_SCALE
@(private = "file")
TOP_ADJUSTMENT :: 26.5

foreign import mln_web_glyphs "mln_web"

// What web_services.js measured of a glyph that it drew.
@(private = "file")
Canvas_Glyph :: struct {
	// How far the glyph rises above the baseline, in whole texels, or NaN for a
	// character that it didn't draw.
	top:     f64,
	// How far the text advances, in texels.
	advance: f64,
}

@(private = "file", default_calling_convention = "contextless")
foreign mln_web_glyphs {
	// Draws each of `characters` in the CSS font `font`, with the forms for
	// `language`, or the default ones where it is empty: its alpha goes to
	// `bitmaps`, `size` by `size` texels for each, with the glyph's top
	// `buffer` texels below the bitmap's and its origin at the left edge. False
	// where there is no canvas.
	glyphs_draw :: proc(font, language: string, characters: []rune, glyphs: [^]Canvas_Glyph, bitmaps: [^]u8, size, buffer: i32) -> b32 ---
}

// Draws glyphs with the browser's fonts.
@(private)
Browser_Glyph_Rasterizer :: struct {
	using arc:              support.Arc,
	local_glyph_rasterizer: Local_Glyph_Rasterizer,
	// The CSS font family after the stack's own, such as `sans-serif`.
	font_family:            string, // Borrowed: static.
}

@(private = "file", rodata)
browser_glyph_rasterizer_vtable := Local_Glyph_Rasterizer_VTable {
	rasterize_glyph  = browser_glyph_rasterizer_rasterize_glyph,
	rasterize_glyphs = browser_glyph_rasterizer_rasterize_glyphs,
}

// A rasterizer that falls back to `font_family`, a CSS font family list in static
// memory. Returns a strong reference to memory from `allocator`; release it with
// `local_glyph_rasterizer_release`.
@(private, require_results)
browser_glyph_rasterizer_create :: proc(
	font_family: string,
	allocator := context.allocator,
) -> ^Local_Glyph_Rasterizer {
	self := support.arc_create(Browser_Glyph_Rasterizer{font_family = font_family}, allocator)
	self.local_glyph_rasterizer = {
		owner  = &self.arc,
		vtable = &browser_glyph_rasterizer_vtable,
	}
	return &self.local_glyph_rasterizer
}

// CSS's generic font families. A name that is one of these stays a keyword, so
// `serif` asks the browser for its serif font rather than for a font named
// "serif".
@(private = "file", rodata)
generic_families := [13]string {
	"serif",
	"sans-serif",
	"monospace",
	"cursive",
	"fantasy",
	"system-ui",
	"ui-serif",
	"ui-sans-serif",
	"ui-monospace",
	"ui-rounded",
	"math",
	"emoji",
	"fangsong",
}

// `family` as a CSS font family: a generic family's keyword, or else a quoted name.
// Returns static memory or memory from `allocator`.
@(private = "file", require_results)
css_family :: proc(family: string, allocator := context.temp_allocator) -> string {
	for generic in generic_families {
		if support.eq_ignore_ascii_case(family, generic) {
			return generic
		}
	}
	quoted := strings.builder_make(0, len(family) + 2, allocator)
	strings.write_byte(&quoted, '"')
	for i in 0 ..< len(family) {
		if family[i] != '"' && family[i] != '\\' {
			strings.write_byte(&quoted, family[i])
		}
	}
	strings.write_byte(&quoted, '"')
	return strings.to_string(quoted)
}

// The CSS font of the glyphs of `font_stack`. Returns memory from `allocator`.
@(private = "file", require_results)
css_font :: proc(font_stack: ^Font_Stack, font_family: string, allocator := context.temp_allocator) -> string {
	first := font_name_parse(font_stack[0] if len(font_stack) > 0 else "")
	families := make([dynamic]string, 0, len(font_stack) + 1, allocator)
	for name in font_stack {
		family := css_family(font_name_parse(name).family, allocator)
		if !slice.contains(families[:], family) {
			append(&families, family)
		}
	}
	append(&families, font_family)
	return fmt.aprintf(
		"%s %d %dpx %s",
		"italic" if first.italic else "normal",
		first.weight,
		FONT_SIZE,
		strings.join(families[:], ", ", allocator),
		allocator = allocator,
	)
}

// `Local_Glyph_Rasterizer_VTable.rasterize_glyph`.
@(private = "file", require_results)
browser_glyph_rasterizer_rasterize_glyph :: proc(
	rasterizer: ^Local_Glyph_Rasterizer,
	font_stack: ^Font_Stack,
	glyph_id: Glyph_ID,
	language: Maybe(string),
	allocator := context.allocator,
) -> Maybe(Glyph) {
	ids := [1]Glyph_ID{glyph_id}
	glyphs := browser_glyph_rasterizer_rasterize_glyphs(rasterizer, font_stack, ids[:], language, allocator)
	defer delete(glyphs, allocator)
	return glyphs[0]
}

// `Local_Glyph_Rasterizer_VTable.rasterize_glyphs`.
@(private = "file", require_results)
browser_glyph_rasterizer_rasterize_glyphs :: proc(
	rasterizer: ^Local_Glyph_Rasterizer,
	font_stack: ^Font_Stack,
	glyph_ids: []Glyph_ID,
	language: Maybe(string),
	allocator := context.allocator,
) -> []Maybe(Glyph) {
	self := container_of(rasterizer, Browser_Glyph_Rasterizer, "local_glyph_rasterizer")
	glyphs := make([]Maybe(Glyph), len(glyph_ids), allocator)
	// Those that name a character, and where each is in `glyph_ids`.
	characters := make([dynamic]rune, 0, len(glyph_ids), context.temp_allocator)
	places := make([dynamic]int, 0, len(glyph_ids), context.temp_allocator)
	for id, place in glyph_ids {
		if character, ok := support.rune_from_u32(u32(id.code)); ok {
			append(&characters, character)
			append(&places, place)
		}
	}
	if len(characters) == 0 {
		return glyphs
	}

	BITMAP_BYTES :: BITMAP_SIZE * BITMAP_SIZE
	drawn := make([]Canvas_Glyph, len(characters), context.temp_allocator)
	bitmaps := make([]u8, len(characters) * BITMAP_BYTES, allocator)
	defer delete(bitmaps, allocator)
	font := css_font(font_stack, self.font_family)
	if !glyphs_draw(
		font,
		language.? or_else "",
		characters[:],
		raw_data(drawn),
		raw_data(bitmaps),
		BITMAP_SIZE,
		i32(RASTER_BUFFER),
	) {
		return glyphs
	}
	for glyph, i in drawn {
		if math.is_nan(glyph.top) {
			continue
		}
		alpha, err := mln_style.bitmap_image_from_slice(
			mln_style.Exclusive,
			{BITMAP_SIZE, BITMAP_SIZE},
			bitmaps[i * BITMAP_BYTES:][:BITMAP_BYTES],
			allocator,
		)
		if err != nil {
			continue
		}
		glyphs[places[i]] = Glyph {
			id = glyph_ids[places[i]],
			bitmap = alpha,
			metrics = {
				width = LOGICAL_SIZE,
				height = LOGICAL_SIZE,
				left = f32(GLYPH_BORDER_SIZE) + 0.5,
				top = f32(glyph.top / TEXTURE_SCALE - TOP_ADJUSTMENT),
				advance = support.saturating_cast(u32, support.round(glyph.advance / TEXTURE_SCALE)),
				texture_scale = {TEXTURE_SCALE, TEXTURE_SCALE},
			},
		}
	}
	return glyphs
}
