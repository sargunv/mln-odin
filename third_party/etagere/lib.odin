// Package etagere packs many rectangles into a larger one, a texture atlas, on
// shelves. It follows the etagere crate 0.3.0 (MIT or Apache-2.0), with the
// types it takes from the euclid crate 0.22.14.
//
// `Atlas_Allocator` tracks each rectangle, so they can be freed one by one.
// Shelf packing isn't the most efficient packing strategy, but its simplicity
// makes deallocation reasonably fast.
//
//     atlas, _ := etagere.atlas_allocator_make({1000, 1000})
//     defer etagere.atlas_allocator_destroy(&atlas)
//
//     a, _ := etagere.atlas_allocator_allocate(&atlas, {100, 100})
//     b, _ := etagere.atlas_allocator_allocate(&atlas, {900, 200})
//
//     etagere.atlas_allocator_deallocate(&atlas, a.id)
package mln_third_party_etagere

Size :: Size2_D
Rectangle :: Box2_D

Allocator_Options :: struct {
	// Item sizes are rounded up to a multiple of this. Default: {1, 1}.
	alignment:        Size,
	// Use vertical instead of horizontal shelves. Default: false.
	vertical_shelves: bool,
	// Split the surface into this many columns if possible, which allows more
	// (smaller) shelves. Default: 1.
	num_columns:      i32,
}

DEFAULT_OPTIONS :: Allocator_Options {
	vertical_shelves = false,
	alignment        = {1, 1},
	num_columns      = 1,
}

// An allocated rectangle and the id that frees it.
Allocation :: struct {
	id:        Alloc_Id,
	rectangle: Rectangle,
}

Alloc_Id :: distinct u32

@(private)
alloc_id_make :: proc(index: u16, gen: u16) -> Alloc_Id {
	return Alloc_Id(u32(index) | (u32(gen) << 16))
}

@(private)
alloc_id_generation :: proc(self: Alloc_Id) -> u16 {
	return u16(self >> 16)
}
