package mln_third_party_skrifa

// TrueType hinting for a `Scaler_Font`.
//
// read_fonts loads the outline, and this package's interpreter hints it through
// the loader's `Hinter` hook.
//
// The procs that configure the hinter and draw are in `scaler_truetype_2.odin`.

import "base:runtime"
import "mln:support"
import read_fonts "mln:third_party/read_fonts"

// The interpreter, configured for one font at one size.
//
// Make one with `true_type_hinter_default`; destroy it with
// `true_type_hinter_destroy`.
True_Type_Hinter :: struct {
	instance:        Hint_Instance,
	// The tables the interpreter reads, parsed once per font. They borrow the
	// tables `tables_cart` holds; meaningless while `tables_cart` is nil.
	tables:          Hint_Tables, // Borrowed: valid while `tables_cart` is held.
	// The font's tables that `tables` borrows, nil before the first
	// configuration.
	tables_cart:     ^read_fonts.Tables, // Strong.
	scale:           Maybe(read_fonts.Outline_Scale26_Dot6),
	// The interpreter's size, rounded for a font that requests whole pixel
	// sizes.
	ppem:            f32,
	pedantic:        bool,
	// The byte range of the widths in the `hdmx` record for the size.
	hdmx_widths:     Maybe(support.Range(int)),
	scratch_lengths: Scratch_Lengths,
	allocator:       runtime.Allocator,
}

// The working memory a glyph program needs beyond the outline.
@(private)
Scratch_Lengths :: struct {
	stack:    int,
	cvt:      int,
	storage:  int,
	twilight: int,
}

// Returns a hinter that is not configured. Returns memory from `allocator`;
// free with `true_type_hinter_destroy`.
@(private)
true_type_hinter_default :: proc(allocator := context.allocator) -> ^True_Type_Hinter {
	hinter := new(True_Type_Hinter, allocator)
	hinter^ = True_Type_Hinter {
		instance  = hint_instance_default(allocator),
		allocator = allocator,
	}
	return hinter
}

// Destroys what the hinter holds, then frees the hinter.
@(private)
true_type_hinter_destroy :: proc(self: ^True_Type_Hinter) {
	hint_instance_destroy(&self.instance)
	support.arc_release(self.tables_cart)
	free(self, self.allocator)
}
