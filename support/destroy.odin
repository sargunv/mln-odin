package mln_support

import "base:runtime"

// Destroys `item` through a proc that takes no allocator, with
// `context.allocator` as `allocator`, which made what `item` owns.
destroy_with :: proc(item: ^$T, destroy: proc(item: ^T), allocator: runtime.Allocator) {
	context.allocator = allocator
	destroy(item)
}

// Destroys the items of `list` in order; the list itself stays. A `destroy` that takes an allocator gets `allocator`.
destroy_all :: proc {
	destroy_all_plain,
	destroy_all_allocator,
}

destroy_all_plain :: proc(list: []$T, $destroy: proc(self: ^T)) {
	for &item in list {
		destroy(&item)
	}
}

destroy_all_allocator :: proc(
	list: []$T,
	$destroy: proc(self: ^T, allocator: runtime.Allocator),
	allocator := context.allocator,
) {
	for &item in list {
		destroy(&item, allocator)
	}
}

// Destroys the items of `list` as `destroy_all` does, frees the list and leaves it zero.
destroy_list :: proc {
	destroy_list_plain,
	destroy_list_allocator,
}

destroy_list_plain :: proc(list: ^[dynamic]$T, $destroy: proc(self: ^T)) {
	destroy_all_plain(list[:], destroy)
	delete(list^)
	list^ = {}
}

// `allocator` is the items'; the list remembers its own.
destroy_list_allocator :: proc(
	list: ^[dynamic]$T,
	$destroy: proc(self: ^T, allocator: runtime.Allocator),
	allocator := context.allocator,
) {
	destroy_all_allocator(list[:], destroy, allocator)
	delete(list^)
	list^ = {}
}
