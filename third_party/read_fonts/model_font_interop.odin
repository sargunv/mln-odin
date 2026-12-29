package mln_third_party_read_fonts

// Font model interop for Skrifa and HarfRust.
//
// This should not be used directly.

import "mln:support"

// Hidden: internal interop point for HarfRust.
//
// Calling this directly will make your `Font` **UNUSABLE** with
// HarfRust.
//
// Returns the font's shaping data, which `f` makes (an owned erased value,
// which the font then owns) the first time anything asks. The result
// borrows it: it is valid while the font is.
_get_or_init_shaping_data :: proc(font: ^Font, f: proc(data: $D) -> support.Erased, data: D) -> support.Erased {
	made := once_get_or_init(&font_shared(font).shaping_data, f, data)
	return support.Erased{ptr = made.ptr, type = made.type}
}

// Hidden: internal interop point for Skrifa.
//
// Returns data that Skrifa derives from the font at its location. Every
// clone of an instance shares the data. The slot for the default location
// belongs to the font, so all default instances share it. A font without
// variations is always at its default location, so it has one slot. Data
// that is the same at every location belongs in the default location's
// slot, which any instance can reach through `font_default_instance`.
//
// Calling this directly will make your `Font` **UNUSABLE** with Skrifa.
//
// `f` makes the data (an owned erased value, which the slot then owns) the
// first time the slot is asked. The result borrows it: it is valid while the
// instance is.
_get_or_init_scaling_data :: proc(font: ^Font, f: proc(data: $D) -> support.Erased, data: D) -> support.Erased {
	made := once_get_or_init(font_scaling_data(font), f, data)
	return support.Erased{ptr = made.ptr, type = made.type}
}

// Hidden: internal interop point for HarfRust.
//
// Returns the shared tables of an SFNT font, for use as the owner of
// cached data that borrows from them. Returns nil for other fonts.
//
// The result is a new strong reference: release it with
// `support.arc_release`.
_table_cache_host :: proc(font: ^Font) -> ^Tables {
	return support.arc_clone(shared_font_tables_arc(font_shared(font)))
}
