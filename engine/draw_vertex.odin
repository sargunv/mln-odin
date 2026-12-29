package mln_engine

import "core:slice"

import mln_gfx "mln:gfx"

// How a mesh reads its vertices: each of its `Vertex_Binding`s reads one
// `Vertex_Buffer` as the attributes of a layout, which a vertex type
// declares or a layer makes, as the paint attributes are.
//
// The attributes of a vertex type `V` say, for each field, the program
// attribute it binds to and the format the program reads it as. They are a
// `rodata` array of `Vertex_Attribute` built with `offset_of`, and code that
// takes a vertex type takes them beside `V` (`vertex_binding_of`).

// An attribute of a vertex layout: the program attribute `name`, read as
// `format` at `offset` bytes into each vertex.
Vertex_Attribute :: struct {
	name:   string, // Borrowed: static.
	format: mln_gfx.Attribute_Data_Type,
	offset: u32,
}

// The attributes of a `Vertex_Binding`: a static slice, or a list of its own.
Vertex_Binding_Attributes :: union #no_nil {
	[]Vertex_Attribute, // Borrowed: static.
	[dynamic]Vertex_Attribute, // Owned.
}

// A vertex buffer a mesh reads, and how: its vertices of `stride` bytes,
// from the vertex `first_vertex` on, as `attributes`. Clones read the same
// buffer, which meshes share.
//
// Free it with `vertex_binding_destroy`.
Vertex_Binding :: struct {
	buffer:       Vertex_Buffer, // Owned.
	stride:       u32,
	first_vertex: u32,
	// Read them with `vertex_binding_attributes`.
	attributes:   Vertex_Binding_Attributes,
}

// Another handle of the buffer, read the same way. A copy of owned attributes
// is memory from `allocator`; free the result with `vertex_binding_destroy`.
@(require_results)
vertex_binding_clone :: proc(self: ^Vertex_Binding, allocator := context.allocator) -> Vertex_Binding {
	clone := self^
	clone.buffer = vertex_buffer_clone(&self.buffer)
	switch attributes in self.attributes {
	case []Vertex_Attribute:
	case [dynamic]Vertex_Attribute:
		clone.attributes = slice.clone_to_dynamic(attributes[:], allocator)
	}
	return clone
}

vertex_binding_destroy :: proc(self: ^Vertex_Binding) {
	vertex_buffer_destroy(&self.buffer)
	switch attributes in self.attributes {
	case []Vertex_Attribute:
	case [dynamic]Vertex_Attribute:
		delete(attributes)
	}
	self^ = {}
}

// `buffer`, of `stride`-byte vertices, read as `attributes`: a static slice, or
// a `[dynamic]Vertex_Attribute`, which this takes ownership of. The binding
// holds a handle of its own to `buffer`.
@(require_results)
vertex_binding_make :: proc(
	buffer: ^Vertex_Buffer,
	stride: u32,
	attributes: Vertex_Binding_Attributes,
) -> Vertex_Binding {
	return {buffer = vertex_buffer_clone(buffer), stride = stride, attributes = attributes}
}

// `buffer`, of vertices of the type `V`, read as its `attributes`, a static
// slice.
@(require_results)
vertex_binding_of :: proc($V: typeid, buffer: ^Vertex_Buffer, attributes: []Vertex_Attribute) -> Vertex_Binding {
	return vertex_binding_make(buffer, u32(size_of(V)), attributes)
}

// The binding, read from the vertex `first_vertex` on. Takes ownership of
// `self`, which the result replaces.
@(require_results)
vertex_binding_starting_at :: proc(self: Vertex_Binding, first_vertex: u32) -> Vertex_Binding {
	binding_ := self
	binding_.first_vertex = first_vertex
	return binding_
}

// The binding, read from `buffer`, in its layout. Takes ownership of `self`,
// which the result replaces; the result holds a handle of its own to `buffer`.
@(require_results)
vertex_binding_with_buffer :: proc(self: Vertex_Binding, buffer: ^Vertex_Buffer) -> Vertex_Binding {
	binding_ := self
	binding_.buffer = vertex_buffer_clone(buffer)
	replaced := self.buffer
	vertex_buffer_destroy(&replaced)
	return binding_
}

// The attributes. Borrowed: valid while the binding is.
@(require_results)
vertex_binding_attributes :: proc(self: ^Vertex_Binding) -> []Vertex_Attribute {
	switch attributes in self.attributes {
	case []Vertex_Attribute:
		return attributes
	case [dynamic]Vertex_Attribute:
		return attributes[:]
	}
	return nil
}

// The attribute named `name`, or nil if the binding doesn't have it.
// Borrowed: valid while the binding is.
@(require_results)
vertex_binding_attribute :: proc(self: ^Vertex_Binding, name: string) -> ^Vertex_Attribute {
	for &attribute in vertex_binding_attributes(self) {
		if attribute.name == name {
			return &attribute
		}
	}
	return nil
}

// `attribute`, one of the binding's, as an attribute array holds it. The caller
// owns the result.
@(private = "file", require_results)
vertex_binding_shared :: proc(self: ^Vertex_Binding, attribute: Vertex_Attribute) -> Shared_Attribute {
	shared := shared_attribute_make(vertex_buffer_clone(&self.buffer), attribute.format, attribute.offset, self.stride)
	return shared_attribute_starting_at(shared, self.first_vertex)
}

// Binds the attributes in `attrs`, in place of those of their names.
@(private)
vertex_binding_bind :: proc(self: ^Vertex_Binding, attrs: ^Vertex_Attribute_Array) {
	for attribute in vertex_binding_attributes(self) {
		vertex_attribute_array_set(attrs, attribute.name, vertex_binding_shared(self, attribute))
	}
}

// Makes the attributes of `bindings` those of `attrs`, in place of what it
// had.
@(private)
replace_attributes :: proc(attrs: ^Vertex_Attribute_Array, bindings: []^Vertex_Binding) {
	attributes := make([dynamic]Vertex_Attribute_Array_Replace_Attribute, context.temp_allocator)
	for binding_ in bindings {
		for attribute in vertex_binding_attributes(binding_) {
			append(
				&attributes,
				Vertex_Attribute_Array_Replace_Attribute{attribute.name, vertex_binding_shared(binding_, attribute)},
			)
		}
	}
	vertex_attribute_array_replace(attrs, attributes[:])
}

// The attributes of `bindings`. Returns memory from `allocator`; free with
// `vertex_attribute_array_destroy`.
@(private, require_results)
attributes_of :: proc(bindings: []Vertex_Binding, allocator := context.allocator) -> Vertex_Attribute_Array {
	attrs := vertex_attribute_array_make(allocator)
	for &binding_ in bindings {
		vertex_binding_bind(&binding_, &attrs)
	}
	return attrs
}
