package mln_engine

import mln_gfx "mln:gfx"
import "mln:support"

// Writes draws' vertex attributes to buffers of the
// backend's `Gpu`.

// How a vertex attribute reads its buffer: as `data_type`, at `offset` in
// each vertex.
@(private)
Attribute_Descriptor :: struct {
	data_type: mln_gfx.Attribute_Data_Type,
	offset:    u32,
}

// A vertex attribute bound to a vertex buffer, with what keeps a buffer
// that other owners share. Bindings are equal (`attribute_binding_equal`)
// where they bind the same buffer the same way.
//
// Free it with `attribute_binding_destroy`.
@(private)
Attribute_Binding :: struct {
	attribute:     Attribute_Descriptor,
	vertex_stride: u32,
	buffer:        mln_gfx.Buffer_Id,
	vertex_offset: u32,
	held:          Maybe(Held), // Owned.
}

@(private)
attribute_binding_destroy :: proc(self: ^Attribute_Binding) {
	if held, ok := &self.held.?; ok {
		held_destroy(held)
	}
	self^ = {}
}

// Whether both bind the same buffer the same way; `held` doesn't count. The
// fields of `attribute` are compared one by one, as `==` of an
// `Attribute_Descriptor` also compares its padding.
@(private, require_results)
attribute_binding_equal :: proc(self, rhs: ^Attribute_Binding) -> bool {
	return(
		self.attribute.data_type == rhs.attribute.data_type &&
		self.attribute.offset == rhs.attribute.offset &&
		self.vertex_stride == rhs.vertex_stride &&
		self.buffer == rhs.buffer &&
		self.vertex_offset == rhs.vertex_offset \
	)
}

// A draw's attribute bindings, indexed by the shader's attribute index:
// none for an attribute its variant doesn't read.
@(private)
Attribute_Binding_Array :: [dynamic]Maybe(Attribute_Binding)

// Where a shader's attributes are in a draw's `Vertex_Attribute_Array`: the
// slot of each, by the shader's attribute index, which it finds by name only
// where the array's layout isn't the one it found them in.
@(private)
Attribute_Slots :: struct {
	// The array's `Vertex_Attribute_Array.layout` when the slots
	// were found.
	layout: Maybe(u64),
	// The slot of each of the shader's attributes that the array has and
	// the variant reads.
	slots:  [mln_gfx.MAX_ATTRIBUTES]Maybe(u8),
	// The first `count` are those of `slots` that are there.
	used:   [mln_gfx.MAX_ATTRIBUTES]u8,
	count:  int,
}

// Finds the slots in `array` of those of `attributes` that `shader`
// reads again, where its layout isn't the one it found them in.
@(private = "file")
attribute_slots_update :: proc(
	self: ^Attribute_Slots,
	shader: ^mln_gfx.Shader_Key,
	attributes: []mln_gfx.Attribute,
	array: ^Vertex_Attribute_Array,
) {
	if layout, ok := self.layout.?; ok && layout == array.layout {
		return
	}
	self.slots, self.count = {}, 0
	for &slot, i in self.slots[:min(len(self.slots), len(attributes))] {
		if !mln_gfx.shader_key_reads(shader, &attributes[i]) {
			continue
		}
		found := vertex_attribute_array_slot_of(array, attributes[i].name) or_continue
		if at, ok := support.try_int_cast(u8, found); ok {
			slot = at
			self.used[self.count] = at
			self.count += 1
		}
	}
	self.layout = array.layout
}

// The slot of the shader's attribute at `index`.
@(private = "file", require_results)
attribute_slots_get :: proc(self: ^Attribute_Slots, index: int) -> (slot: int, ok: bool) {
	if index < 0 || index >= len(self.slots) {
		return
	}
	return int(self.slots[index].? or_return), true
}

// Mutable per-draw attribute arrays updated by `update_attribute_bindings`.
@(private)
Attribute_Binding_State :: struct {
	overrides: ^Vertex_Attribute_Array, // Borrowed: valid until the call it is passed to returns.
	slots:     ^Attribute_Slots, // Borrowed: valid until the call it is passed to returns.
	bindings:  ^Attribute_Binding_Array, // Borrowed: valid until the call it is passed to returns.
}

// Makes `state.bindings` the vertex bindings of a draw, indexed by shader
// attribute index: one for each of the program's `attributes` that the
// variant `shader` reads, read from the draw's attribute of its name in
// `state.overrides` where it has one, which `state.slots` finds. An attribute
// the draw doesn't have, or has no data for, binds a buffer of its default's
// value for `vertex_count` vertices. Returns whether a binding changed; after
// an error, some may have.
@(private)
update_attribute_bindings :: proc(
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	shader: ^mln_gfx.Shader_Key,
	attributes: []mln_gfx.Attribute,
	vertex_count: int,
	state: Attribute_Binding_State,
) -> (
	changed: bool,
	err: mln_gfx.Gpu_Error,
) {
	overrides, slots, bindings := state.overrides, state.slots, state.bindings
	reserve(bindings, max(len(bindings), len(attributes)))
	attribute_slots_update(slots, shader, attributes, overrides)
	for &attribute, index in attributes {
		bound: Maybe(Attribute_Binding)
		if mln_gfx.shader_key_reads(shader, &attribute) {
			source: ^Attribute_Source
			if slot, ok := attribute_slots_get(slots, index); ok {
				source = vertex_attribute_array_at(overrides, slot)
			}
			bound = binding(gpu, context_, attribute.format, source, vertex_count) or_return
		}
		if index >= len(bindings) {
			append(bindings, bound)
			changed = true
			continue
		}
		before, had := &bindings[index].?
		after, has := &bound.?
		if had == has && (!has || attribute_binding_equal(before, after)) {
			if has {
				attribute_binding_destroy(after)
			}
			continue
		}
		if had {
			attribute_binding_destroy(before)
		}
		bindings[index] = bound
		changed = true
	}
	return changed, nil
}

// The binding of an attribute of format `default` to `attribute`, the
// draw's attribute of its name if it has one (nil for none), or else to a
// buffer of `default`'s value for `vertex_count` vertices. The caller owns the
// binding.
@(private = "file")
binding :: proc(
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	default: mln_gfx.Attribute_Data_Type,
	attribute: ^Attribute_Source,
	vertex_count: int,
) -> (
	bound: Attribute_Binding,
	err: mln_gfx.Gpu_Error,
) {
	if attribute != nil {
		ok: bool
		bound, ok = attribute_source_binding(attribute, gpu, context_) or_return
		if ok {
			return bound, nil
		}
	}
	buffer := draw_context_default_vertex_buffer(context_, gpu, default, vertex_count) or_return
	bound = {
		attribute = {data_type = default, offset = 0},
		vertex_stride = u32(mln_gfx.attribute_data_type_stride(default)),
		buffer = buffer.id,
		held = Held(buffer),
	}
	return bound, nil
}

// Whether the next upload writes what one of `overrides`' attributes that
// the shader reads, at `slots`, reads
// (`attribute_source_needs_upload`), as of the last
// `update_attribute_bindings`.
@(private, require_results)
needs_upload :: proc(context_: ^Draw_Context, overrides: ^Vertex_Attribute_Array, slots: ^Attribute_Slots) -> bool {
	for at in slots.used[:slots.count] {
		attribute := vertex_attribute_array_at(overrides, int(at))
		if attribute != nil && attribute_source_needs_upload(attribute, context_) {
			return true
		}
	}
	return false
}

// Whether one of `overrides`' attributes that the shader reads, at `slots`, reads
// dynamic vertices, as of the last `update_attribute_bindings`.
@(private, require_results)
reads_dynamic_vertices :: proc(
	context_: ^Draw_Context,
	overrides: ^Vertex_Attribute_Array,
	slots: ^Attribute_Slots,
) -> bool {
	for at in slots.used[:slots.count] {
		attribute := vertex_attribute_array_at(overrides, int(at))
		if attribute == nil {
			continue
		}
		shared := (&attribute.(Shared_Attribute)) or_continue
		vertices := draw_context_vertices(context_, &shared.vertices)
		if vertices != nil && vertices_is_dynamic(vertices) {
			return true
		}
	}
	return false
}
