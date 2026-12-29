package mln_style

import "core:strings"
import "mln:support"

// A style's sources in the order they were added, found by id. Ids are
// unique. A change to a source replaces its value, so two lists whose
// sources are the same by `source_ptr_eq` hold the same sources.
//
// A style has few sources, so a lookup is a scan.
//
// The zero value is an empty list, whose array takes `context.allocator` at its
// first `source_list_set`. Free a list with `source_list_destroy`. A style
// version's is shared by refcount; `arc` is zero when it is held by value.
Source_List :: struct {
	using arc: support.Arc,
	sources:   [dynamic]Source, // Owned, with the sources.
}

// A new array from `allocator` of clones that share each source's id and data.
// Free it with `source_list_destroy`.
@(require_results)
source_list_clone :: proc(self: ^Source_List, allocator := context.allocator) -> Source_List {
	sources := make([dynamic]Source, 0, len(self.sources), allocator)
	for &source in self.sources {
		append(&sources, source_clone(&source))
	}
	return Source_List{sources = sources}
}

// Frees the sources and the array. Leaves the zero value but for `arc`.
source_list_destroy :: proc(self: ^Source_List) {
	support.destroy_list(&self.sources, source_destroy)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

@(require_results)
source_list_len :: proc(self: ^Source_List) -> int {
	return len(self.sources)
}

@(require_results)
source_list_is_empty :: proc(self: ^Source_List) -> bool {
	return len(self.sources) == 0
}

// The index of the source `id`, if the list has it.
@(private = "file")
source_list_position :: proc(self: ^Source_List, id: string) -> (index: int, ok: bool) {
	for &source, i in self.sources {
		if source_id(&source) == id {
			return i, true
		}
	}
	return 0, false
}

// The source `id`, or nil. Borrowed: valid until the list changes.
@(require_results)
source_list_get :: proc(self: ^Source_List, id: string) -> ^Source {
	index, ok := source_list_position(self, id)
	return &self.sources[index] if ok else nil
}

// `source_list_iter`'s cursor over the sources, in the order they were added.
// Borrows the list, which must not change while it is used.
Source_List_Iter :: struct {
	list:  ^Source_List, // Borrowed: valid until the iteration ends.
	index: int,
}

// The sources, in the order they were added.
@(require_results)
source_list_iter :: proc(self: ^Source_List) -> Source_List_Iter {
	return Source_List_Iter{list = self}
}

// The next source. Borrowed: valid until the list changes.
source_list_iter_next :: proc(it: ^Source_List_Iter) -> (source: ^Source, ok: bool) {
	if it.index >= len(it.list.sources) {
		return nil, false
	}
	source = &it.list.sources[it.index]
	it.index += 1
	return source, true
}

// Replaces the source with `source`'s id in place, or adds it last. Takes
// ownership of `source`; destroys the source it replaces.
@(private)
source_list_set :: proc(self: ^Source_List, source: Source) {
	source := source
	if index, ok := source_list_position(self, source_id(&source)); ok {
		source_destroy(&self.sources[index])
		self.sources[index] = source
	} else {
		append(&self.sources, source)
	}
}

// Removes the source `id`, keeping the others in order. The caller owns the
// source it returns (free it with `source_destroy`).
@(private)
source_list_remove :: proc(self: ^Source_List, id: string) -> (source: Source, ok: bool) {
	index := source_list_position(self, id) or_return
	source = self.sources[index]
	ordered_remove(&self.sources, index)
	return source, true
}

// Writes the ids, as a list (`["a", "b"]`).
source_list_debug_format :: proc(b: ^strings.Builder, self: ^Source_List) {
	strings.write_byte(b, '[')
	for &source, i in self.sources {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		support.write_rust_debug_str(b, source_id(&source))
	}
	strings.write_byte(b, ']')
}
