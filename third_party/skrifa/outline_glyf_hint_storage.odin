package mln_third_party_skrifa

// Storage area.

import read_fonts "mln:third_party/read_fonts"

// Backing store for the storage area.
//
// This is just a wrapper for `Overlay_Slice` that converts out of bounds
// accesses to appropriate errors.
@(private)
Storage :: distinct Overlay_Slice

@(private)
storage_get :: proc(self: ^Storage, index: int) -> (value: i32, err: read_fonts.Hint_Error_Kind) {
	if stored, ok := overlay_slice_get((^Overlay_Slice)(self), index); ok {
		return stored, nil
	}
	return 0, read_fonts.Hint_Error_Kind_Invalid_Storage_Index(index)
}

@(private)
storage_set :: proc(self: ^Storage, index: int, value: i32) -> read_fonts.Hint_Error_Kind {
	if !overlay_slice_set((^Overlay_Slice)(self), index, value) {
		return read_fonts.Hint_Error_Kind_Invalid_Storage_Index(index)
	}
	return nil
}
