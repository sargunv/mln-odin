// A stand-in for mln_engine's paint property binders, derive_gen's fixture: the names that
// `derive(PaintPropertyBinders(..))` output calls (derive_gen's API_NAMES), small but working.
package mln_engine

import "core:mem"
import "mln:support"
import mln_style "../style"
import mln_wire "../wire"

Paint_Step :: enum u8 {
	Unchanged,
	Updated,
	Rebuild,
}

// Rust `trait PaintBinders`: a typed table over the binders `B` of the evaluated
// paint values `P` (its associated type `Paint`), which `derive(PaintPropertyBinders(P))`
// writes as `<b>_type`.
Paint_Binders_Type :: struct($B, $P: typeid) {
	new:                      proc(paint: ^P, zoom: f32) -> B `debug:"new"`,
	repaint:                  proc(self: ^B, paint: ^P, tile: ^Repaint_Tile) -> (next: B, ok: bool),
	replace_rows:             proc(self: ^B, next: B),
	vertices:                 proc(self: ^B) -> ^Interleaved_Vertex_Buffer,
	populate:                 proc(self: ^B, cx: ^Populate_Context),
	feature_state:            proc(self: ^B, states: ^Feature_States, layer: ^Tile_Layer),
	depends_on_feature_state: proc(self: ^B) -> bool,
	is_dynamic:               proc(self: ^B) -> bool,
	step:                     proc(self: ^B, paint: ^P) -> Paint_Step,
	// nil: visits `vertices` with `is_dynamic`.
	visit_vertices:           proc(
		self: ^B,
		f: support.Closure(proc(env: rawptr, vertices: ^Interleaved_Vertex_Buffer, dynamic_: bool)),
	),
	// The supertraits: `Clone`, drop and `Wire`.
	clone:                    proc(self: ^B, allocator := context.allocator) -> B,
	destroy:                  proc(self: ^B),
	write:                    proc(self: ^B, w: ^mln_wire.Writer),
	read:                     proc(r: ^mln_wire.Reader) -> (value: B, ok: bool),
}

// Rust `GeometryVec<T>`: a vector that moves to the render thread.
// derive(Wire)
Geometry_List :: struct($T: typeid) {
	data:  [dynamic]T, // Owned.
	moved: bool `wire:"skip"`,
}

geometry_list_values :: proc(v: ^Geometry_List($T)) -> ^[dynamic]T {
	return &v.data
}

geometry_list_is_moved :: proc(v: ^Geometry_List($T)) -> bool {
	return v.moved
}

// Rust `layer::binders::InterleavedVertexBuffer`.
// derive(Wire)
Interleaved_Vertex_Buffer :: struct {
	stride:               int,
	vertex_count:         int,
	shared_vertex_vector: Geometry_List(u8),
}

// Rust `draw::rows::ROW_ALIGNMENT`.
ROW_ALIGNMENT :: 16

interleaved_vertex_buffer_extend_vertex_format :: proc(b: ^Interleaved_Vertex_Buffer, size, alignment: int) -> int {
	offset := mem.align_forward_int(b.stride, alignment)
	b.stride = offset + size
	return offset
}

interleaved_vertex_buffer_clone :: proc(
	b: ^Interleaved_Vertex_Buffer,
	allocator := context.allocator,
) -> Interleaved_Vertex_Buffer {
	out := b^
	out.shared_vertex_vector.data = make([dynamic]u8, len(b.shared_vertex_vector.data), allocator)
	copy(out.shared_vertex_vector.data[:], b.shared_vertex_vector.data[:])
	return out
}

interleaved_vertex_buffer_destroy :: proc(b: ^Interleaved_Vertex_Buffer) {
	delete(b.shared_vertex_vector.data)
}

Populate_Context :: struct {
	length: int,
	index:  int,
}

// Rust `layer::binders::RowFeatures`: the source feature of each row.
// derive(Wire)
Row_Features :: struct {
	indexes: [dynamic]u32, // Owned.
}

row_features_clone :: proc(self: ^Row_Features, allocator := context.allocator) -> Row_Features {
	out := Row_Features {
		indexes = make([dynamic]u32, len(self.indexes), allocator),
	}
	copy(out.indexes[:], self.indexes[:])
	return out
}

row_features_destroy :: proc(self: ^Row_Features) {
	delete(self.indexes)
}

row_features_record :: proc(self: ^Row_Features, cx: ^Populate_Context) {
	append(&self.indexes, u32(cx.index))
}

// Rust `layer::binders::RepaintTile`. A feature from `features` on can't be read.
Repaint_Tile :: struct {
	zoom:     f32,
	features: int,
	states:   ^Feature_States,
	layer:    ^Tile_Layer,
}

row_features_visit :: proc(
	self: ^Row_Features,
	tile: ^Repaint_Tile,
	write: proc(data: ^$D, cx: ^Populate_Context),
	data: ^D,
) -> bool {
	for index, row in self.indexes {
		if int(index) >= tile.features {
			return false
		}
		cx := Populate_Context {
			length = row + 1,
			index  = int(index),
		}
		write(data, &cx)
	}
	return true
}

Feature_States :: struct {}
Tile_Layer :: struct {}
Resources :: struct {}
Bucket_Geometry :: struct {}

// Rust `draw::VertexBuffer`: here a copy of the vertices.
Vertex_Buffer :: struct {
	bytes: []u8, // Owned.
}

vertex_buffer_destroy :: proc(v: ^Vertex_Buffer) {
	delete(v.bytes)
}

// Rust `draw::Uniforms`: the attributes a program reads from uniforms.
Uniforms :: struct {
	names: [dynamic]string, // Owned (the slice; the names are constants).
}

uniforms_insert :: proc(u: ^Uniforms, name: string) {
	append(&u.names, name)
}

Vertex_Attribute :: struct {
	name:   string,
	offset: int,
}

Paint_Attributes :: struct {
	read:     [dynamic]Vertex_Attribute, // Owned.
	uniforms: Uniforms, // Owned.
	vertices: int, // bytes bound; 0 for none
}

paint_attributes_destroy :: proc(p: ^Paint_Attributes) {
	delete(p.read)
	delete(p.uniforms.names)
}

// Rust `&dyn PaintPropertyBinderBase`.
Paint_Property_Binder_Base :: struct {
	vtable: ^Paint_Property_Binder_Base_VTable,
}

Paint_Property_Binder_Base_VTable :: struct {
	set_interleaved:          proc(b: ^Paint_Property_Binder_Base, buffer: ^Interleaved_Vertex_Buffer),
	populate:                 proc(b: ^Paint_Property_Binder_Base, buffer: ^Interleaved_Vertex_Buffer, cx: ^Populate_Context),
	repopulates:              proc(b: ^Paint_Property_Binder_Base) -> bool,
	binder_vertex_count:      proc(b: ^Paint_Property_Binder_Base, buffer: ^Interleaved_Vertex_Buffer) -> int,
	depends_on_feature_state: proc(b: ^Paint_Property_Binder_Base) -> bool,
	step:                     proc(b: ^Paint_Property_Binder_Base, value: any) -> Paint_Step,
}

paint_property_binder_base_set_interleaved :: proc(b: ^Paint_Property_Binder_Base, buffer: ^Interleaved_Vertex_Buffer) {
	b.vtable.set_interleaved(b, buffer)
}

paint_property_binder_base_populate :: proc(b: ^Paint_Property_Binder_Base, buffer: ^Interleaved_Vertex_Buffer, cx: ^Populate_Context) {
	b.vtable.populate(b, buffer, cx)
}

paint_property_binder_base_repopulates :: proc(b: ^Paint_Property_Binder_Base) -> bool {
	return b.vtable.repopulates(b)
}

paint_property_binder_base_binder_vertex_count :: proc(b: ^Paint_Property_Binder_Base, buffer: ^Interleaved_Vertex_Buffer) -> int {
	return b.vtable.binder_vertex_count(b, buffer)
}

// Nothing here depends on feature state.
paint_property_binder_base_update_vectors :: proc(b: ^Paint_Property_Binder_Base, buffer: ^Interleaved_Vertex_Buffer, states: ^Feature_States, layer: ^Tile_Layer) {
}

paint_property_binder_base_depends_on_feature_state :: proc(b: ^Paint_Property_Binder_Base) -> bool {
	return b.vtable.depends_on_feature_state(b)
}

paint_property_binder_base_is_dynamic :: proc(b: ^Paint_Property_Binder_Base) -> bool {
	return b.vtable.depends_on_feature_state(b)
}

paint_property_binder_base_step :: proc(b: ^Paint_Property_Binder_Base, value: any, buffer: ^Interleaved_Vertex_Buffer) -> Paint_Step {
	return b.vtable.step(b, value)
}

// Rust `PaintPropertyBinder<T>`: a constant, or each vertex's value at `offset` in the
// interleaved vertex.
Paint_Property_Binder :: struct($T: typeid) {
	paint_property_binder_base: Paint_Property_Binder_Base,
	is_constant:                bool,
	value:                      T,
	offset:                     int,
}

paint_property_binder_make :: proc($T: typeid, value: ^mln_style.Evaluated(T), zoom: f32) -> Paint_Property_Binder(T) {
	return {paint_property_binder_base = {binder_vtable(T)}, is_constant = mln_style.evaluated_is_constant(value), value = value.constant}
}

paint_property_binder_is_interpolated :: proc(self: ^Paint_Property_Binder($T)) -> bool {
	return !self.is_constant && T == f32
}

paint_property_binder_set_row_field :: proc(self: ^Paint_Property_Binder($T), buffer: ^Interleaved_Vertex_Buffer, source_only: bool) {
	if !self.is_constant {
		stops := 1 if source_only else 2
		self.offset = interleaved_vertex_buffer_extend_vertex_format(buffer, stops * size_of(T), align_of(T))
	}
}

paint_property_binder_set_fixed_row_field :: proc(self: ^Paint_Property_Binder($T), buffer: ^Interleaved_Vertex_Buffer) {
	self.offset = interleaved_vertex_buffer_extend_vertex_format(buffer, 2 * size_of(T), align_of(T))
}

@(private = "file")
binder_vtable :: proc($T: typeid) -> ^Paint_Property_Binder_Base_VTable {
	@(static, rodata)
	vtable := Paint_Property_Binder_Base_VTable {
		set_interleaved = proc(b: ^Paint_Property_Binder_Base, buffer: ^Interleaved_Vertex_Buffer) {
			binder := container_of(b, Paint_Property_Binder(T), "paint_property_binder_base")
			if !binder.is_constant {
				binder.offset = buffer.stride
				buffer.stride += size_of(T)
			}
		},
		populate = proc(b: ^Paint_Property_Binder_Base, buffer: ^Interleaved_Vertex_Buffer, cx: ^Populate_Context) {
			binder := container_of(b, Paint_Property_Binder(T), "paint_property_binder_base")
			if binder.is_constant {
				return
			}
			value := binder.value
			bytes := mem.any_to_bytes(value)
			for vertex in buffer.vertex_count ..< cx.length {
				start := vertex * buffer.stride + binder.offset
				copy(buffer.shared_vertex_vector.data[start:start + size_of(T)], bytes)
			}
		},
		repopulates = proc(b: ^Paint_Property_Binder_Base) -> bool {
			return true
		},
		binder_vertex_count = proc(b: ^Paint_Property_Binder_Base, buffer: ^Interleaved_Vertex_Buffer) -> int {
			binder := container_of(b, Paint_Property_Binder(T), "paint_property_binder_base")
			return binder.is_constant ? 0 : buffer.vertex_count
		},
		depends_on_feature_state = proc(b: ^Paint_Property_Binder_Base) -> bool {
			return false
		},
		// Takes a new constant, and asks for new rows for anything else.
		step = proc(b: ^Paint_Property_Binder_Base, value: any) -> Paint_Step {
			binder := container_of(b, Paint_Property_Binder(T), "paint_property_binder_base")
			assert(value.id == mln_style.Evaluated(T))
			value := (^mln_style.Evaluated(T))(value.data)
			if !binder.is_constant || !mln_style.evaluated_is_constant(value) {
				return .Rebuild
			}
			if binder.value == value.constant {
				return .Unchanged
			}
			binder.value = value.constant
			return .Updated
		},
	}
	return &vtable
}

paint_property_binder_clone :: proc(b: ^Paint_Property_Binder($T), allocator := context.allocator) -> Paint_Property_Binder(T) {
	return b^
}

paint_property_binder_destroy :: proc(b: ^Paint_Property_Binder($T)) {
}

// impl(Wire)
paint_property_binder_write :: proc(self: ^Paint_Property_Binder($T), w: ^mln_wire.Writer) {
	mln_wire.bool_write(&self.is_constant, w)
	wire_write(&self.value, w)
	mln_wire.int_write(&self.offset, w)
}

// impl(Wire)
paint_property_binder_read :: proc($B: typeid/Paint_Property_Binder($T), r: ^mln_wire.Reader) -> (value: B, ok: bool) {
	value.paint_property_binder_base = {binder_vtable(T)}
	value.is_constant = mln_wire.bool_read(bool, r) or_return
	value.value = wire_read(T, r) or_return
	value.offset = mln_wire.int_read(int, r) or_return
	return value, true
}

// Rust `bind_paint_property`: the binder's values as a vertex attribute, or its attributes
// as uniforms when it has no values per vertex.
bind_paint_property :: proc(
	binder: ^Paint_Property_Binder_Base,
	buffer: ^Interleaved_Vertex_Buffer,
	attributes: []string,
	is_constant: bool,
	read: ^[dynamic]Vertex_Attribute,
	uniforms: ^Uniforms,
) {
	if is_constant || binder.vtable.binder_vertex_count(binder, buffer) == 0 {
		for attribute in attributes {
			uniforms_insert(uniforms, attribute)
		}
		return
	}
	for attribute in attributes {
		append(read, Vertex_Attribute{name = attribute})
	}
}

paint_attributes :: proc(buffer: ^Interleaved_Vertex_Buffer, vertices: ^Vertex_Buffer, read: [dynamic]Vertex_Attribute, uniforms: Uniforms) -> Paint_Attributes {
	bound := 0
	if vertices != nil && len(read) > 0 {
		bound = len(vertices.bytes)
	}
	return {read = read, uniforms = uniforms, vertices = bound}
}

// Rust `layer::paint_vertices`: a copy of the paint vertices.
paint_vertices :: proc(res: ^Resources, geometry: ^Bucket_Geometry, buffer: ^Interleaved_Vertex_Buffer, dynamic_: bool) -> (paint: Vertex_Buffer, ok: bool) {
	if len(buffer.shared_vertex_vector.data) == 0 {
		return
	}
	bytes := make([]u8, len(buffer.shared_vertex_vector.data))
	copy(bytes, buffer.shared_vertex_vector.data[:])
	return Vertex_Buffer{bytes}, true
}
