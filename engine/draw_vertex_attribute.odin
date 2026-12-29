package mln_engine

import "base:runtime"
import "core:slice"
import "core:sync"

import mln_gfx "mln:gfx"

// The vertex attributes of a draw, by the names of the program's
// attributes they bind to: each reads either values of its own, which the
// draw owns and uploads to a buffer of its own, or vertices of the context's
// store that other draws share.

// Where an attribute reads vertices of the context's store: at `offset`
// in each of `stride` bytes, from the vertex `vertex_offset` on, as
// `data_type`.
//
// Free it with `shared_attribute_destroy`.
@(private)
Shared_Attribute :: struct {
	vertices:      Vertex_Buffer, // Owned.
	data_type:     mln_gfx.Attribute_Data_Type,
	offset:        u32,
	vertex_offset: u32,
	stride:        u32,
}

@(private)
shared_attribute_destroy :: proc(self: ^Shared_Attribute) {
	vertex_buffer_destroy(&self.vertices)
	self^ = {}
}

// The attribute that reads `vertices` at `offset` in each of `stride`
// bytes, from the first vertex on, as `data_type`. Takes ownership of
// `vertices`.
@(private, require_results)
shared_attribute_make :: proc(
	vertices: Vertex_Buffer,
	data_type: mln_gfx.Attribute_Data_Type,
	offset: u32,
	stride: u32,
) -> Shared_Attribute {
	return {vertices = vertices, data_type = data_type, offset = offset, stride = stride}
}

// The attribute, reading from the vertex `vertex_offset` on. Takes ownership of
// `self`, which the result replaces.
@(private, require_results)
shared_attribute_starting_at :: proc(self: Shared_Attribute, vertex_offset: u32) -> Shared_Attribute {
	attribute := self
	attribute.vertex_offset = vertex_offset
	return attribute
}

// Where an attribute's own values are: in their bytes until the first
// upload moves them into a buffer, which the draw owns.
@(private)
Own_Values :: union #no_nil {
	[dynamic]u8, // Owned.
	Buffer, // Owned.
}

@(private)
own_values_destroy :: proc(self: ^Own_Values) {
	switch &values in self {
	case [dynamic]u8:
		delete(values)
	case Buffer:
		buffer_destroy(&values)
	}
	self^ = {}
}

// What a vertex attribute reads. Free it with `attribute_source_destroy`.
@(private)
Attribute_Source :: union #no_nil {
	// Values of its own, of `data_type`, `count` of them.
	Attribute_Source_Own,
	// Vertices of the context's store.
	Shared_Attribute, // Owned.
}

@(private)
Attribute_Source_Own :: struct {
	data_type: mln_gfx.Attribute_Data_Type,
	count:     int,
	values:    Own_Values, // Owned.
}

@(private)
attribute_source_destroy :: proc(self: ^Attribute_Source) {
	switch &source in self {
	case Attribute_Source_Own:
		own_values_destroy(&source.values)
	case Shared_Attribute:
		shared_attribute_destroy(&source)
	}
	self^ = {}
}

// The number of values the attribute reads.
@(private, require_results)
attribute_source_count :: proc(self: ^Attribute_Source) -> int {
	switch &source in self {
	case Attribute_Source_Own:
		return source.count
	case Shared_Attribute:
		return source.vertices.count
	}
	return 0
}

// Whether the next upload writes what the attribute reads: its own
// values before their first upload, or shared vertices that are new
// or updated since theirs.
@(private, require_results)
attribute_source_needs_upload :: proc(self: ^Attribute_Source, context_: ^Draw_Context) -> bool {
	switch &source in self {
	case Attribute_Source_Own:
		_, pending := source.values.([dynamic]u8)
		return pending
	case Shared_Attribute:
		vertices := draw_context_vertices(context_, &source.vertices)
		return vertices != nil && vertices_needs_upload(vertices)
	}
	return false
}

// The attribute's binding, of the buffer it reads, which this uploads
// to `gpu` where `attribute_source_needs_upload` says; `ok` is false
// where there are no values. The caller owns the binding.
@(private)
attribute_source_binding :: proc(
	self: ^Attribute_Source,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
) -> (
	bound: Attribute_Binding,
	ok: bool,
	err: mln_gfx.Gpu_Error,
) {
	switch &source in self {
	case Attribute_Source_Own:
		buffer: mln_gfx.Buffer_Id
		switch &values in source.values {
		case Buffer:
			buffer = values.id
		case [dynamic]u8:
			made := resources_device_buffer(&context_.device, gpu, .Vertex, values[:]) or_return
			buffer = made.id
			own_values_destroy(&source.values)
			source.values = made
		}
		bound = {
			attribute = {data_type = source.data_type, offset = 0},
			vertex_stride = u32(mln_gfx.attribute_data_type_stride(source.data_type)),
			buffer = buffer,
		}
	case Shared_Attribute:
		buffer, uploaded := draw_context_upload_vertices(context_, gpu, &source.vertices) or_return
		if !uploaded {
			return {}, false, nil
		}
		// Not an assert that the binding starts before the vertices' end: the
		// stride and first vertex of a host's plugin's binding reach here
		// unchecked (`convert_vertex_binding`).
		bound = {
			attribute = {data_type = source.data_type, offset = source.offset},
			vertex_stride = source.stride,
			buffer = buffer,
			vertex_offset = source.vertex_offset,
			held = vertex_buffer_held(&source.vertices),
		}
	}
	return bound, true, nil
}

// The program properties a draw reads from their uniforms instead, by name. The
// zero value has no names.
Uniforms :: struct {
	names: [mln_gfx.MAX_ATTRIBUTES]string, // Borrowed: static.
	len:   int,
}

// Adds `name`: a draw of a program with a property of the name reads it
// from its uniform, and declares and binds no attribute of it. `name` is
// static.
uniforms_insert :: proc(self: ^Uniforms, name: string) {
	if uniforms_contains(self, name) {
		return
	}
	// Not an assert: a host's layer type may have more data-driven paint
	// properties than a program has attributes.
	if self.len < len(self.names) {
		self.names[self.len] = name
		self.len += 1
	}
}

@(require_results)
uniforms_contains :: proc(self: ^Uniforms, name: string) -> bool {
	return slice.contains(self.names[:self.len], name)
}

// The uniforms of `names`, each static.
@(require_results)
uniforms_from_iter :: proc(names: []string) -> Uniforms {
	uniforms: Uniforms
	for name in names {
		uniforms_insert(&uniforms, name)
	}
	return uniforms
}

// Vertex attributes by the names of the program's attributes they bind to, each
// in a slot of the array, which `vertex_attribute_array_slot_of` finds. Make it
// with `vertex_attribute_array_make`; free it with
// `vertex_attribute_array_destroy`.
@(private)
Vertex_Attribute_Array :: struct {
	attrs:     [mln_gfx.MAX_ATTRIBUTES]^Vertex_Attribute_Array_Attr, // Owned; nil for an empty slot.
	// Which names its slots hold (`Vertex_Attribute_Array.layout`).
	layout:    u64,
	allocator: runtime.Allocator, // the attributes' boxes'
}

// An attribute's name and what it reads.
@(private)
Vertex_Attribute_Array_Attr :: struct {
	name:   string, // Borrowed: static.
	source: Attribute_Source, // Owned.
}

@(private)
vertex_attribute_array_destroy :: proc(self: ^Vertex_Attribute_Array) {
	for attr in self.attrs {
		if attr != nil {
			attribute_source_destroy(&attr.source)
			free(attr, self.allocator)
		}
	}
	self^ = {}
}

// A layout of no other array: 0 is every empty array's.
@(private = "file", require_results)
new_layout :: proc() -> u64 {
	@(static) next: u64 = 1 // atomic
	return sync.atomic_add_explicit(&next, 1, .Relaxed)
}

// An array without attributes, whose attributes are kept in memory from
// `allocator`. Free it with `vertex_attribute_array_destroy`.
@(private, require_results)
vertex_attribute_array_make :: proc(allocator := context.allocator) -> Vertex_Attribute_Array {
	return {allocator = allocator}
}

// The fewest values any of the attributes reads, `max(int)` without
// attributes.
@(private, require_results)
vertex_attribute_array_min_count :: proc(self: ^Vertex_Attribute_Array) -> int {
	fewest := max(int)
	it := vertex_attribute_array_iter(self)
	for _, source in vertex_attribute_array_iter_next(&it) {
		fewest = min(fewest, attribute_source_count(source))
	}
	return fewest
}

// The slot of the attribute `name`.
@(private, require_results)
vertex_attribute_array_slot_of :: proc(self: ^Vertex_Attribute_Array, name: string) -> (index: int, ok: bool) {
	for attr, slot in self.attrs {
		if attr != nil && attr.name == name {
			return slot, true
		}
	}
	return
}

// The attribute in `slot`, or nil. Borrowed: valid until the slot changes.
@(private, require_results)
vertex_attribute_array_at :: proc(self: ^Vertex_Attribute_Array, slot: int) -> ^Attribute_Source {
	if slot < 0 || slot >= len(self.attrs) || self.attrs[slot] == nil {
		return nil
	}
	return &self.attrs[slot].source
}

// Makes the attribute `name` read `bytes_`, its own values of
// `data_type`. Takes ownership of `bytes_`; `name` is static.
@(private)
vertex_attribute_array_set_own :: proc(
	self: ^Vertex_Attribute_Array,
	name: string,
	data_type: mln_gfx.Attribute_Data_Type,
	bytes_: [dynamic]u8,
) {
	stride := mln_gfx.attribute_data_type_stride(data_type)
	count_ := len(bytes_) / stride if stride != 0 else 0
	vertex_attribute_array_set(
		self,
		name,
		Attribute_Source_Own{data_type = data_type, count = count_, values = bytes_},
	)
}

// Makes `attribute` the one of `name`, in its slot or the first empty
// one, and returns the slot. Takes ownership of `attribute`, also where the
// array has no slot for it.
@(private)
vertex_attribute_array_set :: proc(
	self: ^Vertex_Attribute_Array,
	name: string,
	attribute: Attribute_Source,
) -> (
	index: int,
	ok: bool,
) {
	if slot, found := vertex_attribute_array_slot_of(self, name); found {
		held := self.attrs[slot]
		attribute_source_destroy(&held.source)
		held.source = attribute
		return slot, true
	}
	for attr, slot in self.attrs {
		if attr == nil {
			self.attrs[slot] = new_clone(Vertex_Attribute_Array_Attr{name, attribute}, self.allocator)
			self.layout = new_layout()
			return slot, true
		}
	}
	// Not an assert: a host's layer type may have more data-driven paint
	// properties than a program has attributes.
	attribute := attribute
	attribute_source_destroy(&attribute)
	return
}

// An attribute that `vertex_attribute_array_replace` sets, with its name.
@(private)
Vertex_Attribute_Array_Replace_Attribute :: struct {
	name:      string, // Borrowed: static.
	attribute: Shared_Attribute, // Owned.
}

// Makes `attributes` the array's, in place of what it had: those of
// the names it has stay in their slots, and the others go. Takes ownership of
// what the items own, not of the slice.
@(private)
vertex_attribute_array_replace :: proc(
	self: ^Vertex_Attribute_Array,
	attributes: []Vertex_Attribute_Array_Replace_Attribute,
) {
	kept: [mln_gfx.MAX_ATTRIBUTES]bool
	for attribute in attributes {
		if slot, ok := vertex_attribute_array_set(self, attribute.name, attribute.attribute); ok {
			kept[slot] = true
		}
	}
	for &attr, slot in self.attrs {
		if !kept[slot] && attr != nil {
			attribute_source_destroy(&attr.source)
			free(attr, self.allocator)
			attr = nil
			self.layout = new_layout()
		}
	}
}

// Whether an attribute has values of its own, in a buffer the draw
// owns.
@(private, require_results)
vertex_attribute_array_has_own :: proc(self: ^Vertex_Attribute_Array) -> bool {
	it := vertex_attribute_array_iter(self)
	for _, source in vertex_attribute_array_iter_next(&it) {
		if _, own := source.(Attribute_Source_Own); own {
			return true
		}
	}
	return false
}

// Iterates over the attributes, with their names, in slot order.
@(private)
Vertex_Attribute_Array_Iter :: struct {
	array: ^Vertex_Attribute_Array, // Borrowed: valid until the iteration ends.
	slot:  int,
}

// The attributes, with their names.
@(private, require_results)
vertex_attribute_array_iter :: proc(self: ^Vertex_Attribute_Array) -> Vertex_Attribute_Array_Iter {
	return {array = self}
}

// The next attribute. Borrowed: valid until its slot changes.
@(private)
vertex_attribute_array_iter_next :: proc(
	it: ^Vertex_Attribute_Array_Iter,
) -> (
	name: string,
	source: ^Attribute_Source,
	ok: bool,
) {
	for it.slot < len(it.array.attrs) {
		attr := it.array.attrs[it.slot]
		it.slot += 1
		if attr != nil {
			return attr.name, &attr.source, true
		}
	}
	return "", nil, false
}
