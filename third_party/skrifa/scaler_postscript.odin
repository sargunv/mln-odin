package mln_third_party_skrifa

// PostScript hinting for a `Scaler_Font`.
//
// read_fonts runs the charstrings, and this package's PostScript hinter hints
// them before the font matrix is applied.
//
// The procs that configure the hinter and draw are in
// `scaler_postscript_2.odin`.

import read_fonts "mln:third_party/read_fonts"

// The number of subfonts whose hinting state is kept for a size. A
// subfont past them is read again for each glyph that needs it, so a font
// with thousands of subfonts costs no more to configure than one with eight.
@(private)
CACHED_SUBFONTS :: u16(8)

// The PostScript hinter, configured for one font at one size.
//
// Make one with `post_script_hinter_default`; destroy it with
// `post_script_hinter_destroy`.
@(private)
Post_Script_Hinter :: struct {
	// The first `CACHED_SUBFONTS` subfonts. nil marks one that cannot
	// be read, which fails only its own glyphs.
	subfonts: [dynamic]Maybe(Hinted_Subfont), // Owned.
	ppem:     f32,
}

// A subfont and its hinting state at the size.
@(private)
Hinted_Subfont :: struct {
	subfont:    read_fonts.Subfont,
	transform:  read_fonts.Ps_Transform,
	hint_state: Hint_State,
}

// Returns a hinter that is not configured, without subfonts. Returns memory
// from `allocator`; free with `post_script_hinter_destroy`.
@(private)
post_script_hinter_default :: proc(allocator := context.allocator) -> Post_Script_Hinter {
	return {subfonts = make([dynamic]Maybe(Hinted_Subfont), allocator)}
}

// Frees the subfonts.
@(private)
post_script_hinter_destroy :: proc(self: ^Post_Script_Hinter) {
	delete(self.subfonts)
	self^ = {}
}
