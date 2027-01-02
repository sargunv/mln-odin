package mln_style

import "core:slice"
import "core:strings"
import "mln:support"

// The font faces of a style's `font-faces`, as the style describes them.
// A map's text engine turns them into faces it can draw with.

// The CPAL entry that `key` names, which has one decimal spelling. The reserved
// foreground, 0xFFFF, uses `text-color`. The error's message is in temp memory.
@(private)
palette_index :: proc(key: string) -> (index: u16, err: Maybe(Convertible_Error)) {
	total: u32
	valid := len(key) > 0 && (key == "0" || key[0] != '0')
	for i in 0 ..< len(key) {
		c := key[i]
		if c < '0' || c > '9' {
			valid = false
			break
		}
		total = total * 10 + u32(c - '0')
		if total >= u32(max(u16)) {
			valid = false
			break
		}
	}
	if !valid {
		return 0, convertible_error_makef(
			"invalid CPAL index '%s' (expected 0 through 65534, foreground uses text-color)",
			key,
		)
	}
	return u16(total), nil
}

// The first and last code points of a range that a font face draws.
// derive(Wire)
Font_Face_Range :: struct {
	start: u32, // the first code point
	end:   u32, // the last code point
}

// A finite value on an OpenType variation axis, such as `wght` or `FILL`. Make
// one with `font_variation_make`.
Font_Variation :: struct {
	tag:   [4]u8,
	value: f32,
}

// The axis `tag` at `value`; not ok when `value` isn't finite or `tag` isn't
// printable ASCII.
@(require_results)
font_variation_make :: proc(tag: [4]u8, value: f32) -> (variation: Font_Variation, ok: bool) {
	if !support.is_finite(value) || !valid_font_tag(tag) {
		return
	}
	return {tag = tag, value = value}, true
}

// The value of an OpenType feature, such as `tnum` or `zero`: 0 turns it off.
Font_Feature :: struct {
	tag:   [4]u8,
	value: u32,
}

// Whether `tag` is printable ASCII, as OpenType's tags are.
@(private, require_results)
valid_font_tag :: proc(tag: [4]u8) -> bool {
	for b in tag {
		if b < ' ' || b > '~' {
			return false
		}
	}
	return true
}

// Which OpenType `CPAL` palette a font face draws color glyphs with. The zero
// value is palette 0. Compare with `==`.
Font_Palette :: struct {
	kind:  Font_Palette_Kind,
	// The palette's index from 0, for `.Index`, and 0 otherwise.
	index: u16,
}

Font_Palette_Kind :: enum u8 {
	// The palette at `Font_Palette.index`.
	Index,
	// The first palette marked usable on light backgrounds, else palette 0.
	Light,
	// The first palette marked usable on dark backgrounds, else palette 0.
	Dark,
}

// A color that replaces the one at `index` of a font's palette:
// unpremultiplied sRGB `[r, g, b, a]`.
Palette_Override :: struct {
	index: u16,
	color: [4]u8,
}

// A color for the entry `index` of a font's palette.
Palette_Color :: struct {
	index: u16,
	color: Color,
}

// The overrides of `colors`, sorted by index, with the last color of each
// index. The foreground's index, `max(u16)`, belongs to the style's text color
// and is left out. Returns memory from `allocator`; free it with `delete`.
@(require_results)
palette_overrides :: proc(colors: []Palette_Color, allocator := context.allocator) -> [dynamic]Palette_Override {
	overrides := make([dynamic]Palette_Override, 0, len(colors), allocator)
	for entry in colors {
		if entry.index == max(u16) {
			continue
		}
		color := color_to_srgba8(entry.color)
		at, found := slice.binary_search_by(
			overrides[:],
			entry.index,
			proc(override: Palette_Override, index: u16) -> slice.Ordering {
				return slice.cmp(override.index, index)
			},
		)
		if found {
			overrides[at].color = color
		} else {
			inject_at(&overrides, at, Palette_Override{index = entry.index, color = color})
		}
	}
	return overrides
}

// The color clipped to sRGB, as unpremultiplied 8-bit `[r, g, b, a]`.
@(private = "file", require_results)
color_to_srgba8 :: proc(color: Color) -> (out: [4]u8) {
	for channel, i in color_to_srgb(color) {
		out[i] = support.saturating_cast(u8, channel * 255.0 + 0.5)
	}
	return out
}

// A font file that draws a `text-font` name's characters in `ranges`, from
// a style's `font-faces` or an app's fallback faces. A fallback face has no
// name: every font stack uses it after the faces that name one of its fonts.
//
// Its strings and lists come from one allocator, which `font_face_destroy`
// takes.
Font_Face :: struct {
	// The `text-font` name it draws, or "" for a fallback.
	name:              string, // Owned.
	url:               string, // Owned.
	// The code points it draws.
	ranges:            [dynamic]Font_Face_Range, // Owned.
	// OpenType features for the whole face, sorted by tag.
	features:          [dynamic]Font_Feature, // Owned.
	// Explicit variation coordinates, sorted by axis tag.
	variations:        [dynamic]Font_Variation, // Owned.
	// The palette its color glyphs draw with.
	palette:           Font_Palette,
	// The colors that replace the palette's, as `palette_overrides` sorts them.
	palette_overrides: [dynamic]Palette_Override, // Owned.
}

// Returns memory from `allocator`; free it with `font_face_destroy`.
@(require_results)
font_face_clone :: proc(face: ^Font_Face, allocator := context.allocator) -> Font_Face {
	return Font_Face {
		name = strings.clone(face.name, allocator),
		url = strings.clone(face.url, allocator),
		ranges = slice.clone_to_dynamic(face.ranges[:], allocator),
		features = slice.clone_to_dynamic(face.features[:], allocator),
		variations = slice.clone_to_dynamic(face.variations[:], allocator),
		palette = face.palette,
		palette_overrides = slice.clone_to_dynamic(face.palette_overrides[:], allocator),
	}
}

// Frees the strings and the lists, which came from `allocator`.
font_face_destroy :: proc(face: ^Font_Face, allocator := context.allocator) {
	delete(face.name, allocator)
	delete(face.url, allocator)
	delete(face.ranges)
	delete(face.features)
	delete(face.variations)
	delete(face.palette_overrides)
	face^ = {}
}

@(require_results)
font_face_equal :: proc(a, b: ^Font_Face) -> bool {
	return(
		a.name == b.name &&
		a.url == b.url &&
		slice.equal(a.ranges[:], b.ranges[:]) &&
		slice.equal(a.features[:], b.features[:]) &&
		slice.equal(a.variations[:], b.variations[:]) &&
		a.palette == b.palette &&
		slice.equal(a.palette_overrides[:], b.palette_overrides[:]) \
	)
}

Font_Faces :: [dynamic]Font_Face

// Faces that several owners share. The last `support.arc_release` destroys
// them.
Shared_Font_Faces :: struct {
	using arc:  support.Arc,
	font_faces: Font_Faces, // Owned.
}

// The characters that fonts draw, which `is-supported-script` accepts in
// addition to the scripts that need no complex shaping.
//
// It carries the implementing value's address, since a list of faces has no
// field to embed an interface in. Build one with `font_face_font_coverage` or
// `dynamic_font_coverage`, or, for another package's type, with a vtable of
// that package's own.
Font_Coverage :: struct {
	vtable: ^Font_Coverage_VTable,
	data:   rawptr, // Borrowed: the implementing value, valid while the interface is used.
}

Font_Coverage_VTable :: struct {
	// Whether a font draws `c`.
	covers: proc(fc: ^Font_Coverage, c: rune) -> bool,
}

// Whether a font draws `c`.
@(require_results)
font_coverage_covers :: proc(fc: ^Font_Coverage, c_: rune) -> bool {
	return fc.vtable.covers(fc, c_)
}

// `fc.data` is a `^Font_Face`.
@(private = "file")
font_face_covers :: proc(fc: ^Font_Coverage, c_: rune) -> bool {
	face := (^Font_Face)(fc.data)
	return ranges_cover(face.ranges[:], c_)
}

// A list of faces covers what any of its faces does.
//
// `fc.data` is a `^Font_Faces`. Another package's list of faces brings its own
// vtable.
@(private = "file")
dynamic_covers :: proc(fc: ^Font_Coverage, c_: rune) -> bool {
	faces := (^Font_Faces)(fc.data)
	for face in faces {
		if ranges_cover(face.ranges[:], c_) {
			return true
		}
	}
	return false
}

@(private = "file", rodata)
font_face_font_coverage_vtable := Font_Coverage_VTable {
	covers = font_face_covers,
}

@(private = "file", rodata)
dynamic_font_coverage_vtable := Font_Coverage_VTable {
	covers = dynamic_covers,
}

// Borrows `face`.
@(private)
@(require_results)
font_face_font_coverage :: proc(face: ^Font_Face) -> Font_Coverage {
	return Font_Coverage{vtable = &font_face_font_coverage_vtable, data = face}
}

// Borrows `faces`.
@(private)
@(require_results)
dynamic_font_coverage :: proc(faces: ^Font_Faces) -> Font_Coverage {
	return Font_Coverage{vtable = &dynamic_font_coverage_vtable, data = faces}
}

// Whether one of `ranges` holds `c`.
@(require_results)
ranges_cover :: proc(ranges: []Font_Face_Range, c_: rune) -> bool {
	c := u32(c_)
	for range in ranges {
		if range.start <= c && c <= range.end {
			return true
		}
	}
	return false
}
