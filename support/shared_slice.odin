package mln_support

// Used only in generic bodies, which a library check without tests does not
// type-check; `@(require)` keeps it from reading as unused there.
@(require) import "base:runtime"

// A reference-counted, immutable array, in one block with its header. `==`
// compares identity; compare `shared_slice_items` for the elements. Retain it
// with `arc_clone`, release it with `arc_release`: the last release destroys
// the elements in order with `destroy_item`, with `context.allocator` set to
// the block's allocator, so what an element owns comes from there, and frees
// the block. Crosses threads.
Shared_Slice :: struct($T: typeid) {
	using arc:    Arc,
	items:        []T, // Owned: in the same block as the header.
	destroy_item: proc(item: ^T), // nil when `T` owns nothing
}

// Copies `items` into a new block with one strong reference. Takes ownership of
// what the elements own; `destroy_item`, nil when `T` owns nothing, destroys
// one. Returns memory from `allocator`; release it with `arc_release`.
@(require_results)
shared_slice_create :: proc(
	items: []$T,
	destroy_item: proc(item: ^T) = nil,
	allocator := context.allocator,
) -> ^Shared_Slice(T) {
	// The elements start at the first offset past the header that `T`'s
	// alignment allows.
	offset := runtime.align_forward_int(size_of(Shared_Slice(T)), align_of(T))
	block, _ := runtime.mem_alloc_non_zeroed(
		offset + len(items) * size_of(T),
		max(align_of(Shared_Slice(T)), align_of(T)),
		allocator,
	)
	p := (^Shared_Slice(T))(raw_data(block))
	stored := ([^]T)(raw_data(block[offset:]))[:len(items)]
	copy(stored, items)
	p^ = {
		arc = {strong = 1, weak = 1, destroy = shared_slice_arc_destroy(T), allocator = allocator},
		items = stored,
		destroy_item = destroy_item,
	}
	return p
}

// `shared_slice_create` over the elements of `v`, whose buffer it frees. Takes
// ownership of `v`.
@(require_results)
shared_slice_from_dynamic :: proc(
	v: [dynamic]$T,
	destroy_item: proc(item: ^T) = nil,
	allocator := context.allocator,
) -> ^Shared_Slice(T) {
	p := shared_slice_create(v[:], destroy_item, allocator)
	delete(v)
	return p
}

// The elements, borrowed from `p` while a reference is held; none for nil.
@(require_results)
shared_slice_items :: proc "contextless" (p: ^Shared_Slice($T)) -> []T {
	return p.items if p != nil else nil
}

// The `Arc.destroy` of a `Shared_Slice(T)`.
@(private = "file")
shared_slice_arc_destroy :: proc($T: typeid) -> proc(h: ^Arc) {
	return proc(h: ^Arc) {
			p := (^Shared_Slice(T))(h)
			if p.destroy_item == nil {
				return
			}
			for &item in p.items {
				destroy_with(&item, p.destroy_item, p.allocator)
			}
		}
}
