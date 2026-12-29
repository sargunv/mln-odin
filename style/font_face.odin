package mln_style

import "core:slice"
import "core:strings"
import "mln:support"

// The font faces of a style's `font-faces`, as the style describes them.
// A map's text engine turns them into faces it can draw with.

// The first and last code points of a range that a font face draws.
// derive(Wire)
Font_Face_Range :: struct {
	start: u32, // the first code point
	end:   u32, // the last code point
}

// A font file that draws a `text-font` name's characters in `ranges`, from
// a style's `font-faces` or an app's fallback faces. A fallback face has no
// name: every font stack uses it after the faces that name one of its fonts.
//
// Its strings and ranges come from one allocator, which `font_face_destroy`
// takes.
Font_Face :: struct {
	// The `text-font` name it draws, or "" for a fallback.
	name:   string, // Owned.
	url:    string, // Owned.
	// The code points it draws.
	ranges: [dynamic]Font_Face_Range, // Owned.
}

// Returns memory from `allocator`; free it with `font_face_destroy`.
@(require_results)
font_face_clone :: proc(face: ^Font_Face, allocator := context.allocator) -> Font_Face {
	return Font_Face {
		name = strings.clone(face.name, allocator),
		url = strings.clone(face.url, allocator),
		ranges = slice.clone_to_dynamic(face.ranges[:], allocator),
	}
}

// Frees the strings and the ranges, which came from `allocator`.
font_face_destroy :: proc(face: ^Font_Face, allocator := context.allocator) {
	delete(face.name, allocator)
	delete(face.url, allocator)
	delete(face.ranges)
	face^ = {}
}

@(require_results)
font_face_equal :: proc(a, b: ^Font_Face) -> bool {
	return a.name == b.name && a.url == b.url && slice.equal(a.ranges[:], b.ranges[:])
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
