package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// Runtime-defined engine layer types, dynamic paint binders, and dynamic
// buckets.
//
// Static layer types implement `Layer_Type` and `Layout_Type` at compile
// time. A `Dynamic_Layer_Type` implements `Erased_Layer_Type` directly from a
// `mln_style.Dynamic_Style_Layer_Type`, a `Dynamic_Layer_Config`, and a
// `Dynamic_Layer_Handler`, enabling C ABI plugins (and dynamic layers of a
// host's own) to participate in style evaluation, tile worker layout, GPU draw
// submission, terrain draping/standing, and rendered feature queries with full
// wire worker support.

// Dynamic paint binders

// A single runtime-typed data-driven paint property binder.
//
// Free it with `dynamic_property_binder_destroy`.
// derive(Wire)
Dynamic_Property_Binder :: union #no_nil {
	Paint_Property_Binder(f32),
	Paint_Property_Binder(mln_style.Color),
	Paint_Property_Binder([2]f32),
	Paint_Property_Binder(mln_style.Rotation),
	Paint_Property_Binder(bool),
	Enum_Paint_Property_Binder,
}

// Returns memory from `allocator`; free it with
// `dynamic_property_binder_destroy`.
@(require_results)
dynamic_property_binder_clone :: proc(
	self: ^Dynamic_Property_Binder,
	allocator := context.allocator,
) -> Dynamic_Property_Binder {
	switch &b in self {
	case Paint_Property_Binder(f32):
		return paint_property_binder_clone(&b, allocator)
	case Paint_Property_Binder(mln_style.Color):
		return paint_property_binder_clone(&b, allocator)
	case Paint_Property_Binder([2]f32):
		return paint_property_binder_clone(&b, allocator)
	case Paint_Property_Binder(mln_style.Rotation):
		return paint_property_binder_clone(&b, allocator)
	case Paint_Property_Binder(bool):
		return paint_property_binder_clone(&b, allocator)
	case Enum_Paint_Property_Binder:
		return enum_paint_property_binder_clone(&b, allocator)
	}
	return {}
}

dynamic_property_binder_destroy :: proc(self: ^Dynamic_Property_Binder) {
	switch &b in self {
	case Paint_Property_Binder(f32):
		paint_property_binder_destroy(&b)
	case Paint_Property_Binder(mln_style.Color):
		paint_property_binder_destroy(&b)
	case Paint_Property_Binder([2]f32):
		paint_property_binder_destroy(&b)
	case Paint_Property_Binder(mln_style.Rotation):
		paint_property_binder_destroy(&b)
	case Paint_Property_Binder(bool):
		paint_property_binder_destroy(&b)
	case Enum_Paint_Property_Binder:
		enum_paint_property_binder_destroy(&b)
	}
	self^ = {}
}

@(require_results)
dynamic_property_binder_interpolation_factor :: proc(self: ^Dynamic_Property_Binder, zoom: f32) -> f32 {
	switch &b in self {
	case Paint_Property_Binder(f32):
		return paint_property_binder_interpolation_factor(&b, zoom)
	case Paint_Property_Binder(mln_style.Color):
		return paint_property_binder_interpolation_factor(&b, zoom)
	case Paint_Property_Binder([2]f32):
		return paint_property_binder_interpolation_factor(&b, zoom)
	case Paint_Property_Binder(mln_style.Rotation):
		return paint_property_binder_interpolation_factor(&b, zoom)
	case Paint_Property_Binder(bool):
		return paint_property_binder_interpolation_factor(&b, zoom)
	case Enum_Paint_Property_Binder:
		return enum_paint_property_binder_interpolation_factor(&b, zoom)
	}
	return 0.0
}

@(require_results)
dynamic_property_binder_statistics_max_f32 :: proc(self: ^Dynamic_Property_Binder) -> Maybe(f32) {
	b, ok := &self.(Paint_Property_Binder(f32))
	return b.statistics.max if ok else nil
}

// The variant's binder behind its interface. Borrows `self`.
@(private = "file")
dynamic_property_binder_as_base :: proc(self: ^Dynamic_Property_Binder) -> ^Paint_Property_Binder_Base {
	switch &b in self {
	case Paint_Property_Binder(f32):
		return &b.paint_property_binder_base
	case Paint_Property_Binder(mln_style.Color):
		return &b.paint_property_binder_base
	case Paint_Property_Binder([2]f32):
		return &b.paint_property_binder_base
	case Paint_Property_Binder(mln_style.Rotation):
		return &b.paint_property_binder_base
	case Paint_Property_Binder(bool):
		return &b.paint_property_binder_base
	case Enum_Paint_Property_Binder:
		return &b.paint_property_binder_base
	}
	return nil
}

// Per-tile cache of uploaded feature-state paint vertex buffers, keyed by
// `Interleaved_Vertex_Buffer` address so multiple keyed draws on one tile
// share a single GPU upload per bound stream.
//
// The list grows in memory from `context.allocator`. Holds a mutex: it must not
// move once in use. Free it with `paint_vertex_cache_destroy`.
Paint_Vertex_Cache :: struct {
	mutex:    sync.Mutex,
	uploaded: [dynamic]Paint_Vertex_Cache_Uploaded, // guarded by mutex. Owned.
}

// A stream, by its address, and its GPU vertices.
@(private = "file")
Paint_Vertex_Cache_Uploaded :: struct {
	stream:   uintptr,
	vertices: Vertex_Buffer, // Owned.
}

paint_vertex_cache_destroy :: proc(self: ^Paint_Vertex_Cache) {
	for &entry in self.uploaded {
		vertex_buffer_destroy(&entry.vertices)
	}
	delete(self.uploaded)
	self^ = {}
}

// Resolves `buffer`'s GPU vertices: from `geometry` when static, or once per
// tile visit via `upload` when `depends_on_feature_state` is true; not ok
// without any. A new handle: free it with `vertex_buffer_destroy`.
//
// `upload` is called at most once, outside the lock; it borrows `bytes` and
// returns a handle that this takes over.
paint_vertex_cache_resolve :: proc(
	self: ^Paint_Vertex_Cache,
	geometry: ^Bucket_Geometry,
	buffer: ^Interleaved_Vertex_Buffer,
	depends_on_feature_state: bool,
	upload: proc(bytes: []u8, vertex_count: int, stride: u32, data: $D) -> (vertices: Vertex_Buffer, ok: bool),
	data: D,
) -> (
	vertices: Vertex_Buffer,
	ok: bool,
) {
	if !depends_on_feature_state {
		return bucket_vertices(geometry, &buffer.shared_vertex_vector)
	}
	key := uintptr(buffer)
	if sync.mutex_guard(&self.mutex) {
		for &entry in self.uploaded {
			if entry.stream == key {
				return vertex_buffer_clone(&entry.vertices), true
			}
		}
	}
	stride := support.try_int_cast(u32, buffer.stride) or_return
	if stride == 0 {
		return
	}
	bytes := geometry_list_data(&buffer.shared_vertex_vector)
	vertices = upload(bytes, buffer.vertex_count, stride, data) or_return
	if sync.mutex_guard(&self.mutex) {
		append(&self.uploaded, Paint_Vertex_Cache_Uploaded{stream = key, vertices = vertex_buffer_clone(&vertices)})
	}
	return vertices, true
}

// Convenience wrapper for callers that already hold a `^Resources`:
// `paint_vertex_cache_resolve` with the vertices it uploads.
paint_vertex_cache_resolve_with_resources :: proc(
	self: ^Paint_Vertex_Cache,
	res: ^Resources,
	geometry: ^Bucket_Geometry,
	buffer: ^Interleaved_Vertex_Buffer,
	depends_on_feature_state: bool,
) -> (
	vertices: Vertex_Buffer,
	ok: bool,
) {
	return paint_vertex_cache_resolve(
		self,
		geometry,
		buffer,
		depends_on_feature_state,
		proc(data: []u8, _: int, _: u32, res: ^Resources) -> (vertices: Vertex_Buffer, ok: bool) {
			return resources_vertices(res, data), true
		},
		res,
	)
}

// One keyed map paint binder with its own bounded-stride vertex buffer
// (at most 16 bytes/vertex), so adding map keys never inflates the scalar
// paint stride past WebGL's 255-byte limit and unused keys stay unbound.
//
// Free it with `dynamic_map_binder_destroy`, passing the key's allocator.
// derive(Wire)
Dynamic_Map_Binder :: struct {
	slot:   u16,
	key:    string, // Owned.
	buffer: Interleaved_Vertex_Buffer, // Owned.
	binder: Dynamic_Property_Binder, // Owned.
}

// Returns memory from `allocator`; free it with `dynamic_map_binder_destroy`.
@(require_results)
dynamic_map_binder_clone :: proc(self: ^Dynamic_Map_Binder, allocator := context.allocator) -> Dynamic_Map_Binder {
	return {
		slot = self.slot,
		key = strings.clone(self.key, allocator),
		buffer = interleaved_vertex_buffer_clone(&self.buffer, allocator),
		binder = dynamic_property_binder_clone(&self.binder, allocator),
	}
}

// The key came from `allocator`.
dynamic_map_binder_destroy :: proc(self: ^Dynamic_Map_Binder, allocator := context.allocator) {
	delete(self.key, allocator)
	interleaved_vertex_buffer_destroy(&self.buffer)
	dynamic_property_binder_destroy(&self.binder)
	self^ = {}
}

@(require_results)
dynamic_map_binder_depends_on_feature_state :: proc(self: ^Dynamic_Map_Binder) -> bool {
	return paint_property_binder_base_depends_on_feature_state(dynamic_property_binder_as_base(&self.binder))
}

// Dynamic counterpart to `derive(PaintPropertyBinders(..))`, keyed by 0-based
// paint property slot in the layer type's `paint_properties`.
//
// Start from `dynamic_paint_binders_default`, not from the zero value, whose
// vertices have no identity. Free it with `dynamic_paint_binders_destroy`.
// derive(Wire)
Dynamic_Paint_Binders :: struct {
	interleaved_vertex_buffer: Interleaved_Vertex_Buffer, // Owned.
	// `(paint_slot, binder)` pairs for scalar paint properties with shader
	// attributes.
	binders:                   [dynamic]Dynamic_Paint_Binders_Binder, // Owned.
	// Per-key binders for data-driven entries of keyed map paint properties,
	// each backed by its own bounded-stride vertex buffer. Their keys come from
	// the array's allocator.
	map_binders:               [dynamic]Dynamic_Map_Binder, // Owned.
}

// derive(Wire)
Dynamic_Paint_Binders_Binder :: struct {
	slot:   u16,
	binder: Dynamic_Property_Binder, // Owned.
}

// No binders. The vertices and lists grow in memory from `allocator`. Free it
// with `dynamic_paint_binders_destroy`.
@(require_results)
dynamic_paint_binders_default :: proc(allocator := context.allocator) -> Dynamic_Paint_Binders {
	return {
		interleaved_vertex_buffer = interleaved_vertex_buffer_default(allocator),
		binders = make([dynamic]Dynamic_Paint_Binders_Binder, allocator),
		map_binders = make([dynamic]Dynamic_Map_Binder, allocator),
	}
}

// Returns memory from `allocator`; free it with
// `dynamic_paint_binders_destroy`.
@(require_results)
dynamic_paint_binders_clone :: proc(
	self: ^Dynamic_Paint_Binders,
	allocator := context.allocator,
) -> Dynamic_Paint_Binders {
	clone := Dynamic_Paint_Binders {
		interleaved_vertex_buffer = interleaved_vertex_buffer_clone(&self.interleaved_vertex_buffer, allocator),
		binders                   = make([dynamic]Dynamic_Paint_Binders_Binder, 0, len(self.binders), allocator),
		map_binders               = make([dynamic]Dynamic_Map_Binder, 0, len(self.map_binders), allocator),
	}
	for &entry in self.binders {
		append(
			&clone.binders,
			Dynamic_Paint_Binders_Binder {
				slot = entry.slot,
				binder = dynamic_property_binder_clone(&entry.binder, allocator),
			},
		)
	}
	for &entry in self.map_binders {
		append(&clone.map_binders, dynamic_map_binder_clone(&entry, allocator))
	}
	return clone
}

dynamic_paint_binders_destroy :: proc(self: ^Dynamic_Paint_Binders) {
	interleaved_vertex_buffer_destroy(&self.interleaved_vertex_buffer)
	for &entry in self.binders {
		dynamic_property_binder_destroy(&entry.binder)
	}
	delete(self.binders)
	support.destroy_list(&self.map_binders, dynamic_map_binder_destroy, self.map_binders.allocator)
	self^ = {}
}

// Adds to `map_binders` a binder of each entry of `map_` that isn't constant.
// `inner_default` is the default of the map property's entries (nil for none),
// without which an enum's entries get none. The keys are copies from the
// array's allocator, as is what the binders hold.
@(private = "file")
dynamic_paint_binders_push_map_binders :: proc(
	slot: u16,
	map_: ^mln_style.Dynamic_Map_Value(.Possibly_Evaluated),
	inner_default: ^mln_style.Dynamic_Default,
	zoom: f32,
	map_binders: ^[dynamic]Dynamic_Map_Binder,
) {
	push :: proc(map_binders: ^[dynamic]Dynamic_Map_Binder, slot: u16, key: string, binder: Dynamic_Property_Binder) {
		binder := binder
		buffer := interleaved_vertex_buffer_default(map_binders.allocator)
		paint_property_binder_base_set_interleaved(dynamic_property_binder_as_base(&binder), &buffer)
		append(
			map_binders,
			Dynamic_Map_Binder {
				slot = slot,
				key = strings.clone(key, map_binders.allocator),
				buffer = buffer,
				binder = binder,
			},
		)
	}
	// Adds a binder of each entry of `m` that isn't constant.
	push_entries :: proc(
		$T: typeid,
		slot: u16,
		m: ^mln_style.Evaluated_Map(T),
		zoom: f32,
		map_binders: ^[dynamic]Dynamic_Map_Binder,
	) {
		it := mln_style.sorted_map_iter(&m.entries)
		for k, e in mln_style.sorted_map_iter_next(&it) {
			if !mln_style.evaluated_is_constant(e) {
				push(map_binders, slot, k, paint_property_binder_make(T, e, zoom, map_binders.allocator))
			}
		}
	}
	#partial switch &m in map_ {
	case mln_style.Dynamic_Map_Value_Float(.Possibly_Evaluated):
		push_entries(f32, slot, &m.property_map, zoom, map_binders)
	case mln_style.Dynamic_Map_Value_Color(.Possibly_Evaluated):
		push_entries(mln_style.Color, slot, &m.property_map, zoom, map_binders)
	case mln_style.Dynamic_Map_Value_Vec2(.Possibly_Evaluated):
		push_entries([2]f32, slot, &m.property_map, zoom, map_binders)
	case mln_style.Dynamic_Map_Value_Rotation(.Possibly_Evaluated):
		push_entries(mln_style.Rotation, slot, &m.property_map, zoom, map_binders)
	case mln_style.Dynamic_Map_Value_Bool(.Possibly_Evaluated):
		push_entries(bool, slot, &m.property_map, zoom, map_binders)
	case mln_style.Dynamic_Map_Value_Enum(.Possibly_Evaluated):
		if inner_default == nil {
			return
		}
		default, ok := &inner_default.(mln_style.Dynamic_Default_Enum)
		if !ok {
			return
		}
		it := mln_style.sorted_map_iter(&m.property_map.entries)
		for k, e in mln_style.sorted_map_iter_next(&it) {
			if !mln_style.evaluated_is_constant(e) {
				binder := enum_paint_property_binder_make(
					e,
					zoom,
					default.variants[:],
					default.default,
					map_binders.allocator,
				)
				push(map_binders, slot, k, binder)
			}
		}
	}
}

// Creates binders for every paint property on `layer_type` that declares a
// shader attribute (its `attribute` isn't nil). Returns memory from
// `allocator`; free it with `dynamic_paint_binders_destroy`.
@(require_results)
dynamic_paint_binders_make_for_type :: proc(
	layer_type: ^mln_style.Dynamic_Style_Layer_Type,
	paint: ^mln_style.Dynamic_Evaluated_Paint,
	zoom: f32,
	allocator := context.allocator,
) -> Dynamic_Paint_Binders {
	self := dynamic_paint_binders_default(allocator)
	for &prop, slot in layer_type.paint_properties {
		if prop.attribute == nil {
			continue
		}
		value := mln_style.dynamic_evaluated_paint_get(paint, slot)
		if value == nil {
			continue
		}
		binder: Dynamic_Property_Binder
		#partial switch &v in value {
		case mln_style.Dynamic_Value_Map(.Possibly_Evaluated):
			if inner, ok := prop.default.(^mln_style.Dynamic_Default); ok {
				dynamic_paint_binders_push_map_binders(u16(slot), &v.map_value, inner, zoom, &self.map_binders)
			}
			continue
		case mln_style.Dynamic_Value_Float(.Possibly_Evaluated):
			binder = paint_property_binder_make(f32, &v.style_value, zoom, allocator)
		case mln_style.Dynamic_Value_Color(.Possibly_Evaluated):
			binder = paint_property_binder_make(mln_style.Color, &v.style_value, zoom, allocator)
		case mln_style.Dynamic_Value_Vec2(.Possibly_Evaluated):
			binder = paint_property_binder_make([2]f32, &v.style_value, zoom, allocator)
		case mln_style.Dynamic_Value_Rotation(.Possibly_Evaluated):
			binder = paint_property_binder_make(mln_style.Rotation, &v.style_value, zoom, allocator)
		case mln_style.Dynamic_Value_Bool(.Possibly_Evaluated):
			binder = paint_property_binder_make(bool, &v.style_value, zoom, allocator)
		case mln_style.Dynamic_Value_Enum(.Possibly_Evaluated):
			default := (&prop.default.(mln_style.Dynamic_Default_Enum)) or_continue
			binder = enum_paint_property_binder_make(
				&v.style_value,
				zoom,
				default.variants[:],
				default.default,
				allocator,
			)
		case:
			continue
		}
		paint_property_binder_base_set_interleaved(
			dynamic_property_binder_as_base(&binder),
			&self.interleaved_vertex_buffer,
		)
		append(&self.binders, Dynamic_Paint_Binders_Binder{slot = u16(slot), binder = binder})
	}
	return self
}

// Resolves vertex bindings and uniform flags for a frame's `evaluated` paint
// values, looking up the static attribute names from `layer_type` without
// carrying strings on the wire. `vertices` (nil for none) are the GPU vertices
// of `interleaved_vertex_buffer`. Returns memory from `allocator`; free it with
// `paint_attributes_destroy`.
@(require_results)
dynamic_paint_binders_paint :: proc(
	self: ^Dynamic_Paint_Binders,
	layer_type: ^mln_style.Dynamic_Style_Layer_Type,
	evaluated: ^mln_style.Dynamic_Evaluated_Paint,
	vertices: ^Vertex_Buffer,
	allocator := context.allocator,
) -> Paint_Attributes {
	Resolve_Env :: struct {
		self:     ^Dynamic_Paint_Binders,
		vertices: ^Vertex_Buffer,
	}
	env := Resolve_Env{self, vertices}
	return dynamic_paint_binders_paint_with_keys(
		self,
		layer_type,
		evaluated,
		nil,
		proc(buffer: ^Interleaved_Vertex_Buffer, _: bool, env: ^Resolve_Env) -> (vertices: Vertex_Buffer, ok: bool) {
			if buffer != &env.self.interleaved_vertex_buffer || env.vertices == nil {
				return
			}
			return vertex_buffer_clone(env.vertices), true
		},
		&env,
		allocator,
	)
}

// The paint slot of a map property, and the entry selected in it.
Dynamic_Paint_Binders_Paint_With_Keys_Key :: struct {
	slot: u32,
	key:  string, // Borrowed: valid until the call returns.
}

// Like `dynamic_paint_binders_paint`, selecting the keyed entry `key` for each
// `(paint_slot, key)` map property and resolving each bound stream's GPU
// vertex buffer lazily through `resolve_vertices`, given the stream and whether
// it depends on feature state.
//
// This takes over the handle that `resolve_vertices` returns. Returns memory
// from `allocator`; free it with `paint_attributes_destroy`.
@(require_results)
dynamic_paint_binders_paint_with_keys :: proc(
	self: ^Dynamic_Paint_Binders,
	layer_type: ^mln_style.Dynamic_Style_Layer_Type,
	evaluated: ^mln_style.Dynamic_Evaluated_Paint,
	keys: []Dynamic_Paint_Binders_Paint_With_Keys_Key,
	resolve_vertices: proc(
		buffer: ^Interleaved_Vertex_Buffer,
		depends_on_feature_state: bool,
		data: ^$D,
	) -> (
		vertices: Vertex_Buffer,
		ok: bool,
	),
	data: ^D,
	allocator := context.allocator,
) -> Paint_Attributes {
	return dynamic_paint_binders_paint_with_keys_rawptr(
		self,
		layer_type,
		evaluated,
		keys,
		Resolve_Vertices(resolve_vertices),
		data,
		allocator,
	)
}

// The `resolve_vertices` of `dynamic_paint_binders_paint_with_keys`.
@(private = "file")
Resolve_Vertices :: proc(
	buffer: ^Interleaved_Vertex_Buffer,
	depends_on_feature_state: bool,
	data: rawptr,
) -> (
	vertices: Vertex_Buffer,
	ok: bool,
)

@(private = "file", require_results)
dynamic_paint_binders_paint_with_keys_rawptr :: proc(
	self: ^Dynamic_Paint_Binders,
	layer_type: ^mln_style.Dynamic_Style_Layer_Type,
	evaluated: ^mln_style.Dynamic_Evaluated_Paint,
	keys: []Dynamic_Paint_Binders_Paint_With_Keys_Key,
	resolve_vertices: Resolve_Vertices,
	data: rawptr,
	allocator := context.allocator,
) -> Paint_Attributes {
	read := make([dynamic]Vertex_Attribute, allocator)
	uniforms: Uniforms
	for &entry in self.binders {
		slot := int(entry.slot)
		prop := mln_style.dynamic_style_layer_type_paint_property(layer_type, slot)
		if prop == nil {
			continue
		}
		attr := prop.attribute.? or_continue
		value := mln_style.dynamic_evaluated_paint_get(evaluated, slot)
		is_constant := value == nil || mln_style.dynamic_evaluated_is_constant(value)
		bind_paint_property(
			dynamic_property_binder_as_base(&entry.binder),
			&self.interleaved_vertex_buffer,
			{attr},
			is_constant,
			&read,
			&uniforms,
		)
	}
	scalar_vertices: Vertex_Buffer
	has_scalar_vertices := false
	if len(read) != 0 {
		scalar_vertices, has_scalar_vertices = resolve_vertices(
			&self.interleaved_vertex_buffer,
			dynamic_paint_binders_scalar_depends_on_feature_state(self),
			data,
		)
	}
	defer vertex_buffer_destroy(&scalar_vertices)
	paint := paint_attributes(
		&self.interleaved_vertex_buffer,
		&scalar_vertices if has_scalar_vertices else nil,
		read,
		uniforms,
		allocator,
	)

	for &prop, slot in layer_type.paint_properties[:] {
		if _, ok := prop.default.(^mln_style.Dynamic_Default); !ok {
			continue
		}
		attr := prop.attribute.? or_continue
		key: Maybe(string)
		for candidate in keys {
			if int(candidate.slot) == slot {
				key = candidate.key
				break
			}
		}
		entry: ^Dynamic_Map_Binder
		is_constant := true
		if k, ok := key.?; ok {
			for &m in self.map_binders {
				if int(m.slot) == slot && m.key == k {
					entry = &m
					break
				}
			}
			value := mln_style.dynamic_evaluated_paint_get(evaluated, slot)
			is_constant = value == nil || mln_style.dynamic_evaluated_map_is_constant(value, k)
		}
		if entry == nil {
			uniforms_insert(&paint.uniforms, attr)
			continue
		}
		key_read := make([dynamic]Vertex_Attribute, allocator)
		bind_paint_property(
			dynamic_property_binder_as_base(&entry.binder),
			&entry.buffer,
			{attr},
			is_constant,
			&key_read,
			&paint.uniforms,
		)
		vertices: Vertex_Buffer
		resolved := false
		if len(key_read) != 0 {
			vertices, resolved = resolve_vertices(
				&entry.buffer,
				dynamic_map_binder_depends_on_feature_state(entry),
				data,
			)
		}
		if !resolved {
			delete(key_read)
			continue
		}
		key_paint := paint_attributes(&entry.buffer, &vertices, key_read, {}, allocator)
		vertex_buffer_destroy(&vertices)
		if binding, ok := key_paint.vertices.?; ok {
			append(&paint.extra_vertices, binding)
			key_paint.vertices = nil
		}
		paint_attributes_destroy(&key_paint)
	}
	return paint
}

// Zoom interpolation factor for the binder at 0-based `paint_slot`; 0 if
// not present or not a composite expression.
@(require_results)
dynamic_paint_binders_interpolation_factor :: proc(self: ^Dynamic_Paint_Binders, paint_slot: u16, zoom: f32) -> f32 {
	for &entry in self.binders {
		if entry.slot == paint_slot {
			return dynamic_property_binder_interpolation_factor(&entry.binder, zoom)
		}
	}
	return 0.0
}

// Zoom interpolation factor for `key` in a keyed map binder at 0-based
// `paint_slot`; 0 if not present or not a composite expression.
@(require_results)
dynamic_paint_binders_map_interpolation_factor :: proc(
	self: ^Dynamic_Paint_Binders,
	paint_slot: u16,
	key: string,
	zoom: f32,
) -> f32 {
	for &m in self.map_binders {
		if m.slot == paint_slot && m.key == key {
			return dynamic_property_binder_interpolation_factor(&m.binder, zoom)
		}
	}
	return 0.0
}

@(private = "file")
dynamic_paint_binders_scalar_depends_on_feature_state :: proc(self: ^Dynamic_Paint_Binders) -> bool {
	for &entry in self.binders {
		if paint_property_binder_base_depends_on_feature_state(dynamic_property_binder_as_base(&entry.binder)) {
			return true
		}
	}
	return false
}

// Maximum observed value of a `Float` paint binder at 0-based `paint_slot`.
@(require_results)
dynamic_paint_binders_statistics_max_f32 :: proc(self: ^Dynamic_Paint_Binders, paint_slot: u16) -> Maybe(f32) {
	for &entry in self.binders {
		if entry.slot == paint_slot {
			return dynamic_property_binder_statistics_max_f32(&entry.binder)
		}
	}
	return nil
}

@(private, rodata)
dynamic_paint_binders_type := Paint_Binders_Type(Dynamic_Paint_Binders, mln_style.Dynamic_Evaluated_Paint) {
	new = dynamic_paint_binders_make,
	vertices = dynamic_paint_binders_vertices,
	populate = dynamic_paint_binders_populate,
	feature_state = dynamic_paint_binders_feature_state,
	depends_on_feature_state = dynamic_paint_binders_depends_on_feature_state,
	visit_vertices = dynamic_paint_binders_visit_vertices,
	clone = dynamic_paint_binders_clone,
	destroy = dynamic_paint_binders_destroy,
	write = dynamic_paint_binders_write,
	read = proc(r: ^mln_wire.Reader) -> (value: Dynamic_Paint_Binders, ok: bool) {
		return dynamic_paint_binders_read(Dynamic_Paint_Binders, r)
	},
}

// The memory is from `context.allocator`.
@(private)
dynamic_paint_binders_make :: proc(paint: ^mln_style.Dynamic_Evaluated_Paint, zoom: f32) -> Dynamic_Paint_Binders {
	allocator := context.allocator
	self := dynamic_paint_binders_default(allocator)
	for &value, slot in paint.values {
		binder: Dynamic_Property_Binder
		#partial switch &v in value {
		case mln_style.Dynamic_Value_Map(.Possibly_Evaluated):
			dynamic_paint_binders_push_map_binders(u16(slot), &v.map_value, nil, zoom, &self.map_binders)
			continue
		case mln_style.Dynamic_Value_Float(.Possibly_Evaluated):
			binder = paint_property_binder_make(f32, &v.style_value, zoom, allocator)
		case mln_style.Dynamic_Value_Color(.Possibly_Evaluated):
			binder = paint_property_binder_make(mln_style.Color, &v.style_value, zoom, allocator)
		case mln_style.Dynamic_Value_Vec2(.Possibly_Evaluated):
			binder = paint_property_binder_make([2]f32, &v.style_value, zoom, allocator)
		case mln_style.Dynamic_Value_Rotation(.Possibly_Evaluated):
			binder = paint_property_binder_make(mln_style.Rotation, &v.style_value, zoom, allocator)
		case mln_style.Dynamic_Value_Bool(.Possibly_Evaluated):
			binder = paint_property_binder_make(bool, &v.style_value, zoom, allocator)
		case:
			continue
		}
		paint_property_binder_base_set_interleaved(
			dynamic_property_binder_as_base(&binder),
			&self.interleaved_vertex_buffer,
		)
		append(&self.binders, Dynamic_Paint_Binders_Binder{slot = u16(slot), binder = binder})
	}
	return self
}

// Borrows `self`.
@(private)
dynamic_paint_binders_vertices :: proc(self: ^Dynamic_Paint_Binders) -> ^Interleaved_Vertex_Buffer {
	return &self.interleaved_vertex_buffer
}

@(private)
dynamic_paint_binders_populate :: proc(self: ^Dynamic_Paint_Binders, cx: ^Populate_Context) {
	grow :: proc(buffer: ^Interleaved_Vertex_Buffer, length: int) {
		if length > buffer.vertex_count {
			added := (length - buffer.vertex_count) * buffer.stride
			data := geometry_list_values(&buffer.shared_vertex_vector)
			if len(data) + added > cap(data) {
				// The features come one at a time: double the capacity rather
				// than add what `resize` would.
				reserve(data, max(len(data) + added, 2 * cap(data)))
			}
			resize(data, len(data) + added)
		}
	}
	grow(&self.interleaved_vertex_buffer, cx.length)
	for &entry in self.binders {
		paint_property_binder_base_populate(
			dynamic_property_binder_as_base(&entry.binder),
			&self.interleaved_vertex_buffer,
			cx,
		)
	}
	self.interleaved_vertex_buffer.vertex_count = max(self.interleaved_vertex_buffer.vertex_count, cx.length)

	for &entry in self.map_binders {
		grow(&entry.buffer, cx.length)
		paint_property_binder_base_populate(dynamic_property_binder_as_base(&entry.binder), &entry.buffer, cx)
		entry.buffer.vertex_count = max(entry.buffer.vertex_count, cx.length)
	}
}

@(private)
dynamic_paint_binders_feature_state :: proc(
	self: ^Dynamic_Paint_Binders,
	states: ^Feature_States,
	layer: ^Tile_Layer,
) {
	if !geometry_list_is_moved(&self.interleaved_vertex_buffer.shared_vertex_vector) {
		for &entry in self.binders {
			paint_property_binder_base_update_vectors(
				dynamic_property_binder_as_base(&entry.binder),
				&self.interleaved_vertex_buffer,
				states,
				layer,
			)
		}
	}
	for &entry in self.map_binders {
		if !geometry_list_is_moved(&entry.buffer.shared_vertex_vector) &&
		   dynamic_map_binder_depends_on_feature_state(&entry) {
			paint_property_binder_base_update_vectors(
				dynamic_property_binder_as_base(&entry.binder),
				&entry.buffer,
				states,
				layer,
			)
		}
	}
}

@(private)
dynamic_paint_binders_depends_on_feature_state :: proc(self: ^Dynamic_Paint_Binders) -> bool {
	if dynamic_paint_binders_scalar_depends_on_feature_state(self) {
		return true
	}
	for &entry in self.map_binders {
		if dynamic_map_binder_depends_on_feature_state(&entry) {
			return true
		}
	}
	return false
}

// `f` is borrowed for the call.
@(private)
dynamic_paint_binders_visit_vertices :: proc(
	self: ^Dynamic_Paint_Binders,
	f: support.Closure(proc(env: rawptr, vertices: ^Interleaved_Vertex_Buffer, depends: bool)),
) {
	scalar_depends := dynamic_paint_binders_scalar_depends_on_feature_state(self)
	f.call(f.env, &self.interleaved_vertex_buffer, scalar_depends)
	for &entry in self.map_binders {
		depends := dynamic_map_binder_depends_on_feature_state(&entry)
		f.call(f.env, &entry.buffer, depends)
	}
}

// Dynamic bucket

// One raw vertex buffer stream produced by a dynamic geometry layout.
//
// Start from `dynamic_vertex_stream_default`, not from the zero value, whose
// bytes have no identity. Free it with `dynamic_vertex_stream_destroy`.
// derive(Wire)
Dynamic_Vertex_Stream :: struct {
	bytes:        Geometry_List(u8), // Owned.
	vertex_count: int,
	stride:       u32,
}

// No vertices. The bytes grow in memory from `allocator`. Free it with
// `dynamic_vertex_stream_destroy`.
@(require_results)
dynamic_vertex_stream_default :: proc(allocator := context.allocator) -> Dynamic_Vertex_Stream {
	return {bytes = geometry_list_default(u8, allocator)}
}

// A copy whose bytes keep their identity. Returns memory from `allocator`; free
// it with `dynamic_vertex_stream_destroy`.
@(require_results)
dynamic_vertex_stream_clone :: proc(
	self: ^Dynamic_Vertex_Stream,
	allocator := context.allocator,
) -> Dynamic_Vertex_Stream {
	return {
		bytes = geometry_list_clone(&self.bytes, allocator),
		vertex_count = self.vertex_count,
		stride = self.stride,
	}
}

dynamic_vertex_stream_destroy :: proc(self: ^Dynamic_Vertex_Stream) {
	geometry_list_destroy(&self.bytes)
	self^ = {}
}

// Takes ownership of `bytes_`. Free the result with
// `dynamic_vertex_stream_destroy`.
@(require_results)
dynamic_vertex_stream_make :: proc(bytes_: [dynamic]u8, vertex_count: int, stride: u32) -> Dynamic_Vertex_Stream {
	return {bytes = geometry_list_make(bytes_), vertex_count = vertex_count, stride = stride}
}

// One declarative collision item emitted by a placing dynamic layer during
// tile geometry layout.
// derive(Wire)
Dynamic_Collision_Item :: struct {
	// Tile-coordinate anchor `[x, y]` in `[0, EXTENT]`.
	anchor:         [2]f32,
	// Optional elevation offset above sea level / terrain in meters.
	elevation:      f32,
	// Base screen-space collision box `[x1, y1, x2, y2]` in logical pixels
	// around the projected anchor (before `box_scale` and perspective/map scaling).
	base_box_px:    [4]f32,
	// Per-item sort key (ascending placement priority; NaN sorts last).
	sort_key:       f32,
	// Items with the same key in one layer and world copy place at most once
	// across tiles; 0 places the item on its own.
	cross_tile_key: u64 `wire:"with=optional_non_zero_u64"`,
	// Index of the source tile feature this item represents (for
	// `renderer_query_rendered_features`).
	feature_index:  u32,
}

// Writes 0 as an absent option, another number as the option's byte and the
// number (`mln_wire.non_zero_write`). The proc pair behind the
// `wire:"with=optional_non_zero_u64"` tag.
@(private)
optional_non_zero_u64_write :: proc(self: ^u64, w: ^mln_wire.Writer) {
	present := self^ != 0
	mln_wire.bool_write(&present, w)
	if present {
		mln_wire.non_zero_write(self, w)
	}
}

// Reads what `optional_non_zero_u64_write` wrote; a zero after the option's byte
// is an error, as `mln_wire.non_zero_read` has it.
@(private)
optional_non_zero_u64_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == u64 {
	switch mln_wire.reader_byte(r) or_return {
	case 0:
		return 0, true
	case 1:
		return mln_wire.non_zero_read(T, r)
	case:
		mln_wire.reader_fail(r, "invalid option")
		return
	}
}

// Per-item placement state tracked by engine placement for a `Dynamic_Bucket`
// world copy.
//
// The plugin ABI lends arrays of it, so its layout is fixed.
Dynamic_Placement_State :: struct {
	// Opacity in `[0.0, 1.0]` as of the last placement commit.
	opacity: f32,
	// Whether the item is placed (fading toward `1.0` if true, `0.0` if false).
	placed:  bool,
}
#assert(size_of(Dynamic_Placement_State) == 8)
#assert(align_of(Dynamic_Placement_State) == 4)
#assert(offset_of(Dynamic_Placement_State, opacity) == 0)
#assert(offset_of(Dynamic_Placement_State, placed) == 4)

// Pure-wire bucket produced by a `Dynamic_Layer_Handler`'s `build_bucket`
// implementation on tile workers and uploaded on the render thread.
//
// Make it with `dynamic_bucket_default` and free it with
// `dynamic_bucket_destroy`. `dynamic_bucket_write` and `dynamic_bucket_read`
// are written by hand: they need the binders' table.
Dynamic_Bucket :: struct {
	vertices:         [dynamic]Dynamic_Vertex_Stream, // Owned.
	indexes:          [dynamic]Geometry_List(u16), // Owned.
	binders:          Layer_Binders(Dynamic_Paint_Binders), // Owned.
	ranges:           [dynamic]Draw_Range, // Owned.
	// Opaque plugin-defined per-bucket payload (e.g., ground center points).
	metadata:         [dynamic]u8, // Owned.
	max_elevation:    f32,
	// The files the bucket's features draw with, each once
	// (`dynamic_bucket_add_draw_resource`). Their URLs come from the array's
	// allocator.
	draw_resources:   [dynamic]Draw_Resource_Ref, // Owned.
	// The resources of `draw_resources`, at the same indexes, once the
	// bucket's tile is on the render thread. They don't cross the wire.
	held:             Held_Resources, // Owned.
	// Declarative collision items placed by engine placement when
	// `Dynamic_Layer_Config.participates_in_placement` is `true`.
	collision_items:  [dynamic]Dynamic_Collision_Item, // Owned.
	// Leader style layer ID of the layout group that produced this bucket.
	bucket_leader_id: string, // Owned, from `allocator`.
	allocator:        runtime.Allocator, // the containers' and the leader ID's
}

// An empty bucket, whose containers grow in memory from `allocator`. Free it
// with `dynamic_bucket_destroy`.
@(require_results)
dynamic_bucket_default :: proc(allocator := context.allocator) -> Dynamic_Bucket {
	return {
		vertices = make([dynamic]Dynamic_Vertex_Stream, allocator),
		indexes = make([dynamic]Geometry_List(u16), allocator),
		binders = layer_binders_default(Dynamic_Paint_Binders, dynamic_paint_binders_destroy, allocator),
		ranges = make([dynamic]Draw_Range, allocator),
		metadata = make([dynamic]u8, allocator),
		draw_resources = make([dynamic]Draw_Resource_Ref, allocator),
		collision_items = make([dynamic]Dynamic_Collision_Item, allocator),
		allocator = allocator,
	}
}

// A copy whose geometry keeps its identities and which shares the held
// resources. Returns memory from `allocator`; free it with
// `dynamic_bucket_destroy`.
@(require_results)
dynamic_bucket_clone :: proc(self: ^Dynamic_Bucket, allocator := context.allocator) -> Dynamic_Bucket {
	clone := Dynamic_Bucket {
		vertices         = make([dynamic]Dynamic_Vertex_Stream, 0, len(self.vertices), allocator),
		indexes          = make([dynamic]Geometry_List(u16), 0, len(self.indexes), allocator),
		binders          = layer_binders_clone(&self.binders, dynamic_paint_binders_type.clone, allocator),
		ranges           = slice.clone_to_dynamic(self.ranges[:], allocator),
		metadata         = slice.clone_to_dynamic(self.metadata[:], allocator),
		max_elevation    = self.max_elevation,
		draw_resources   = make([dynamic]Draw_Resource_Ref, 0, len(self.draw_resources), allocator),
		held             = held_resources_clone(&self.held, allocator),
		collision_items  = slice.clone_to_dynamic(self.collision_items[:], allocator),
		bucket_leader_id = strings.clone(self.bucket_leader_id, allocator),
		allocator        = allocator,
	}
	for &stream in self.vertices {
		append(&clone.vertices, dynamic_vertex_stream_clone(&stream, allocator))
	}
	for &indexes in self.indexes {
		append(&clone.indexes, geometry_list_clone(&indexes, allocator))
	}
	for &resource in self.draw_resources {
		append(&clone.draw_resources, draw_resource_ref_clone(&resource, allocator))
	}
	return clone
}

dynamic_bucket_destroy :: proc(self: ^Dynamic_Bucket) {
	support.destroy_list(&self.vertices, dynamic_vertex_stream_destroy)
	for &indexes in self.indexes {
		geometry_list_destroy(&indexes)
	}
	delete(self.indexes)
	layer_binders_destroy(&self.binders)
	delete(self.ranges)
	delete(self.metadata)
	support.destroy_list(&self.draw_resources, draw_resource_ref_destroy, self.draw_resources.allocator)
	held_resources_destroy(&self.held)
	delete(self.collision_items)
	delete(self.bucket_leader_id, self.allocator)
	self^ = {}
}

// Writes every field but `held`, in order.
@(private)
dynamic_bucket_write :: proc(self: ^Dynamic_Bucket, w: ^mln_wire.Writer) {
	mln_wire.write_varint(w, u64(len(self.vertices)))
	for &stream in self.vertices {
		dynamic_vertex_stream_write(&stream, w)
	}
	mln_wire.write_varint(w, u64(len(self.indexes)))
	for &indexes in self.indexes {
		geometry_list_write(&indexes, w)
	}
	layer_binders_write(&self.binders, w, &dynamic_paint_binders_type)
	mln_wire.write_varint(w, u64(len(self.ranges)))
	for &range in self.ranges {
		draw_range_write(&range, w)
	}
	mln_wire.write_varint(w, u64(len(self.metadata)))
	for &byte_ in self.metadata {
		mln_wire.u8_write(&byte_, w)
	}
	mln_wire.f32_write(&self.max_elevation, w)
	mln_wire.write_varint(w, u64(len(self.draw_resources)))
	for &resource in self.draw_resources {
		draw_resource_ref_write(&resource, w)
	}
	mln_wire.write_varint(w, u64(len(self.collision_items)))
	for &item in self.collision_items {
		dynamic_collision_item_write(&item, w)
	}
	mln_wire.string_write(&self.bucket_leader_id, w)
}

// Reads what `dynamic_bucket_write` wrote, into memory from
// `context.allocator`, holding no resources. Free it with
// `dynamic_bucket_destroy`.
@(private)
dynamic_bucket_read :: proc(r: ^mln_wire.Reader) -> (value: Dynamic_Bucket, ok: bool) {
	read: {
		value = dynamic_bucket_default()
		vertices_len := mln_wire.reader_length(r) or_break read
		resize(&value.vertices, vertices_len)
		for &stream in value.vertices {
			stream = dynamic_vertex_stream_read(Dynamic_Vertex_Stream, r) or_break read
		}
		indexes_len := mln_wire.reader_length(r) or_break read
		resize(&value.indexes, indexes_len)
		for &indexes in value.indexes {
			indexes = geometry_list_read(Geometry_List(u16), r) or_break read
		}
		binders := layer_binders_read(r, &dynamic_paint_binders_type) or_break read
		layer_binders_destroy(&value.binders)
		value.binders = binders
		ranges_len := mln_wire.reader_length(r) or_break read
		resize(&value.ranges, ranges_len)
		for &range in value.ranges {
			range = draw_range_read(Draw_Range, r) or_break read
		}
		metadata_len := mln_wire.reader_length(r) or_break read
		resize(&value.metadata, metadata_len)
		for &byte_ in value.metadata {
			byte_ = mln_wire.u8_read(u8, r) or_break read
		}
		value.max_elevation = mln_wire.f32_read(f32, r) or_break read
		resources_len := mln_wire.reader_length(r) or_break read
		resize(&value.draw_resources, resources_len)
		for &resource in value.draw_resources {
			resource = draw_resource_ref_read(Draw_Resource_Ref, r) or_break read
		}
		items_len := mln_wire.reader_length(r) or_break read
		resize(&value.collision_items, items_len)
		for &item in value.collision_items {
			item = dynamic_collision_item_read(Dynamic_Collision_Item, r) or_break read
		}
		value.bucket_leader_id = mln_wire.string_read(string, r) or_break read
		return value, true
	}
	dynamic_bucket_destroy(&value)
	return {}, false
}

// Adds a raw vertex stream and returns its stream index. Takes ownership of
// `bytes_`.
dynamic_bucket_add_vertices :: proc(
	self: ^Dynamic_Bucket,
	bytes_: [dynamic]u8,
	vertex_count: int,
	stride: u32,
) -> int {
	index := len(self.vertices)
	append(&self.vertices, dynamic_vertex_stream_make(bytes_, vertex_count, stride))
	return index
}

// Adds an index stream and returns its stream index. Takes ownership of
// `indexes`.
dynamic_bucket_add_indexes :: proc(self: ^Dynamic_Bucket, indexes: [dynamic]u16) -> int {
	index := len(self.indexes)
	append(&self.indexes, geometry_list_make(indexes))
	return index
}

// Adds `(kind, url, origin)` to the bucket's draw resources,
// unless it has it already, and returns its index there. Copies `url`.
dynamic_bucket_add_draw_resource :: proc(
	self: ^Dynamic_Bucket,
	kind: u32,
	url: string,
	origin: mln_style.Url_Origin,
) -> int {
	for &resource, index in self.draw_resources {
		if resource.kind == kind && resource.url == url && resource.origin == origin {
			return index
		}
	}
	// The URLs come from the array's allocator.
	allocator := self.draw_resources.allocator
	if allocator.procedure == nil {
		allocator = context.allocator
	}
	append(&self.draw_resources, Draw_Resource_Ref{kind = kind, url = strings.clone(url, allocator), origin = origin})
	return len(self.draw_resources) - 1
}

// Whether the bucket has nothing to draw or place: no geometry, plugin
// metadata, draw resources, or collision items.
@(require_results)
dynamic_bucket_is_empty :: proc(self: ^Dynamic_Bucket) -> bool {
	return(
		len(self.vertices) == 0 &&
		len(self.metadata) == 0 &&
		len(self.draw_resources) == 0 &&
		len(self.collision_items) == 0 \
	)
}

@(private, rodata)
dynamic_bucket_type := Bucket_Type(Dynamic_Bucket) {
	upload = dynamic_bucket_upload,
	max_elevation = dynamic_bucket_max_elevation,
	clone = proc(self: ^Dynamic_Bucket) -> Dynamic_Bucket {return dynamic_bucket_clone(self)},
	destroy = dynamic_bucket_destroy,
	write = dynamic_bucket_write,
	read = dynamic_bucket_read,
}

@(private)
dynamic_bucket_upload :: proc(self: ^Dynamic_Bucket, up: ^Upload) {
	for &stream in self.vertices {
		upload_list(up, &stream.bytes)
	}
	for &indexes in self.indexes {
		upload_indexes(up, &indexes)
	}
	upload_binders(up, &self.binders, &dynamic_paint_binders_type)
}

@(private)
dynamic_bucket_max_elevation :: proc(self: ^Dynamic_Bucket) -> f32 {
	return self.max_elevation
}

// Evaluated dynamic layer & values

// Frame-evaluated values of a dynamic layer.
//
// Lives only behind a refcount, which it shares with its
// `Erased_Evaluated_Layer`, `&layer.erased_evaluated_layer`: its maker may
// change it until it shares it, and the last `support.arc_release` destroys it.
// Crosses threads.
Dynamic_Evaluated_Layer :: struct {
	using arc:              support.Arc,
	erased_evaluated_layer: Erased_Evaluated_Layer,
	style:                  ^mln_style.Dynamic_Layer_Style, // Strong.
	paint:                  mln_style.Dynamic_Evaluated_Paint, // Owned.
	render_passes:          Passes,
	layer_type:             ^Dynamic_Layer_Type, // Strong.
}

// Leaves the `arc` header and the interface as they are.
dynamic_evaluated_layer_destroy :: proc(self: ^Dynamic_Evaluated_Layer) {
	support.arc_release(self.style)
	mln_style.dynamic_evaluated_paint_destroy(&self.paint)
	support.arc_release(self.layer_type)
}

// The values of the layer `style` of `layer_type`: its type's defaults, without
// render passes. Takes ownership of one strong reference to each. Returns a new
// block from `allocator` with one strong reference; release it with
// `support.arc_release`.
@(require_results)
dynamic_evaluated_layer_create :: proc(
	style: ^mln_style.Dynamic_Layer_Style,
	layer_type: ^Dynamic_Layer_Type,
	allocator := context.allocator,
) -> ^Dynamic_Evaluated_Layer {
	paint := mln_style.dynamic_style_layer_type_default_evaluated_paint(style.layer_type, allocator)
	return dynamic_evaluated_layer_with_paint(style, paint, {}, layer_type, allocator)
}

// Takes ownership of one strong reference to `style` and `layer_type`, and of
// `paint`. Returns a new block from `allocator` with one strong reference.
@(private = "file")
dynamic_evaluated_layer_with_paint :: proc(
	style: ^mln_style.Dynamic_Layer_Style,
	paint: mln_style.Dynamic_Evaluated_Paint,
	render_passes: Passes,
	layer_type: ^Dynamic_Layer_Type,
	allocator := context.allocator,
) -> ^Dynamic_Evaluated_Layer {
	self := support.arc_create(
		Dynamic_Evaluated_Layer{style = style, paint = paint, render_passes = render_passes, layer_type = layer_type},
		dynamic_evaluated_layer_destroy,
		allocator,
	)
	self.erased_evaluated_layer = {
		owner  = &self.arc,
		vtable = &dynamic_evaluated_layer_vtable,
	}
	return self
}

// The `Dynamic_Evaluated_Layer` whose interface `self` is. Borrowed: valid while
// `self` lives.
@(private = "file")
dynamic_evaluated_layer_self :: proc(self: ^Erased_Evaluated_Layer) -> ^Dynamic_Evaluated_Layer {
	return container_of(self, Dynamic_Evaluated_Layer, "erased_evaluated_layer")
}

// `layer` as a dynamic layer's values, the same allocation, or nil for another
// type's. The result is a new strong reference; release it with
// `support.arc_release`.
@(require_results)
dynamic_evaluated_layer_recover :: proc(layer: ^Erased_Evaluated_Layer) -> ^Dynamic_Evaluated_Layer {
	return support.arc_clone(dynamic_evaluated_layer_recover_ref(layer))
}

// `layer` as a dynamic layer's values, or nil for another type's. Borrowed:
// valid while `layer` lives.
@(require_results)
dynamic_evaluated_layer_recover_ref :: proc(layer: ^Erased_Evaluated_Layer) -> ^Dynamic_Evaluated_Layer {
	if layer == nil || layer.vtable != &dynamic_evaluated_layer_vtable {
		return nil
	}
	return dynamic_evaluated_layer_self(layer)
}

// Writes `DynamicEvaluatedLayer { type: "<name>", id: "<id>", render_passes:
// Passes(<bits>), .. }`.
dynamic_evaluated_layer_debug_format :: proc(b: ^strings.Builder, self: ^Dynamic_Evaluated_Layer) {
	strings.write_string(b, "DynamicEvaluatedLayer { type: ")
	support.write_rust_debug_str(b, mln_style.erased_layer_style_type_name(&self.style.erased_layer_style))
	strings.write_string(b, ", id: ")
	support.write_rust_debug_str(b, self.style.id)
	strings.write_string(b, ", render_passes: Passes(")
	strings.write_uint(b, uint(transmute(u8)self.render_passes))
	strings.write_string(b, "), .. }")
}

// Callers use the `erased_evaluated_layer_*` dispatch procs. Its address tells
// dynamic layers' values apart from others'
// (`dynamic_evaluated_layer_recover_ref`).
@(private = "file", rodata)
dynamic_evaluated_layer_vtable := Erased_Evaluated_Layer_VTable {
	entry                                = dynamic_evaluated_layer_entry,
	style                                = dynamic_evaluated_layer_style,
	shared_style                         = dynamic_evaluated_layer_shared_style,
	constants_mask                       = dynamic_evaluated_layer_constants_mask,
	has_same_constants                   = dynamic_evaluated_layer_has_same_constants,
	same_for_layout                      = dynamic_evaluated_layer_same_for_layout,
	evaluated_dependencies               = dynamic_evaluated_layer_evaluated_dependencies,
	collect_evaluated_global_state_refs  = dynamic_evaluated_layer_collect_evaluated_global_state_refs,
	collect_evaluated_host_function_refs = dynamic_evaluated_layer_collect_evaluated_host_function_refs,
	write                                = dynamic_evaluated_layer_write,
}

@(private = "file")
dynamic_evaluated_layer_entry :: proc(self: ^Erased_Evaluated_Layer) -> ^Erased_Layer_Type {
	return &dynamic_evaluated_layer_self(self).layer_type.erased_layer_type
}

@(private = "file")
dynamic_evaluated_layer_style :: proc(self: ^Erased_Evaluated_Layer) -> ^mln_style.Erased_Layer_Style {
	return &dynamic_evaluated_layer_self(self).style.erased_layer_style
}

@(private = "file")
dynamic_evaluated_layer_shared_style :: proc(self: ^Erased_Evaluated_Layer) -> ^mln_style.Erased_Layer_Style {
	return mln_style.erased_layer_style_retain(&dynamic_evaluated_layer_self(self).style.erased_layer_style)
}

@(private = "file")
dynamic_evaluated_layer_constants_mask :: proc(self: ^Erased_Evaluated_Layer) -> u64 {
	layer := dynamic_evaluated_layer_self(self)
	return mln_style.dynamic_evaluated_paint_constants_mask(&layer.paint, layer.style.layer_type)
}

@(private = "file")
dynamic_evaluated_layer_has_same_constants :: proc(self, other: ^Erased_Evaluated_Layer) -> bool {
	other := dynamic_evaluated_layer_recover_ref(other)
	if other == nil {
		return false
	}
	layer := dynamic_evaluated_layer_self(self)
	return mln_style.dynamic_evaluated_paint_has_same_constants(&layer.paint, layer.style.layer_type, &other.paint)
}

@(private = "file")
dynamic_evaluated_layer_same_for_layout :: proc(self, other: ^Erased_Evaluated_Layer) -> bool {
	other := dynamic_evaluated_layer_recover_ref(other)
	if other == nil {
		return false
	}
	layer := dynamic_evaluated_layer_self(self)
	return layer.style == other.style && mln_style.dynamic_evaluated_paint_equal(&layer.paint, &other.paint)
}

@(private = "file")
dynamic_evaluated_layer_evaluated_dependencies :: proc(self: ^Erased_Evaluated_Layer) -> mln_style.Dependencies {
	return mln_style.dynamic_evaluated_paint_dependencies(&dynamic_evaluated_layer_self(self).paint)
}

@(private = "file")
dynamic_evaluated_layer_collect_evaluated_global_state_refs :: proc(
	self: ^Erased_Evaluated_Layer,
	refs: ^mln_style.Sorted_Set(string),
) {
	mln_style.dynamic_evaluated_paint_collect_global_state_refs(&dynamic_evaluated_layer_self(self).paint, refs)
}

@(private = "file")
dynamic_evaluated_layer_collect_evaluated_host_function_refs :: proc(
	self: ^Erased_Evaluated_Layer,
	refs: ^mln_style.Sorted_Set(string),
) {
	mln_style.dynamic_evaluated_paint_collect_host_function_refs(&dynamic_evaluated_layer_self(self).paint, refs)
}

// Writes the style through `mln_style.shared_layer_type`, the paint and the
// render passes.
@(private = "file")
dynamic_evaluated_layer_write :: proc(self: ^Erased_Evaluated_Layer, w: ^mln_wire.Writer) {
	layer := dynamic_evaluated_layer_self(self)
	mln_wire.write(&mln_style.shared_layer_type, &layer.style.erased_layer_style, w)
	mln_style.dynamic_evaluated_paint_write(&layer.paint, w)
	passes_write(&layer.render_passes, w)
}

// Dynamic counterpart to `Layer_Values`. Free it with
// `dynamic_layer_values_destroy`.
Dynamic_Layer_Values :: struct {
	style:         ^mln_style.Dynamic_Layer_Style, // Strong.
	transitioning: mln_style.Dynamic_Transitioning_Paint, // Owned.
	evaluated:     ^Dynamic_Evaluated_Layer, // Strong.
}

dynamic_layer_values_destroy :: proc(self: ^Dynamic_Layer_Values) {
	support.arc_release(self.style)
	mln_style.dynamic_transitioning_paint_destroy(&self.transitioning)
	support.arc_release(self.evaluated)
	self^ = {}
}

// What the layer's paint values in transition and its style's members depend on.
@(private = "file")
dynamic_layer_values_dependencies :: proc(self: ^Dynamic_Layer_Values) -> mln_style.Dependencies {
	return(
		mln_style.dynamic_transitioning_paint_dependencies(&self.transitioning) |
		mln_style.members_dependencies(&self.style.base.members) \
	)
}

// The values of the layer `style` of `layer_type`, before any transition, and
// the base of a render layer that holds them. Takes ownership of one strong
// reference to each. Returns memory from `allocator`; free them with
// `render_layer_base_destroy` and `dynamic_layer_values_destroy`.
@(private = "file")
dynamic_layer_values_make :: proc(
	style: ^mln_style.Dynamic_Layer_Style,
	layer_type: ^Dynamic_Layer_Type,
	allocator := context.allocator,
) -> (
	base: Render_Layer_Base,
	values: Dynamic_Layer_Values,
) {
	transitioning := mln_style.dynamic_layer_style_untransitioned_paint(style, allocator)
	evaluated := dynamic_evaluated_layer_create(support.arc_clone(style), layer_type, allocator)
	base = render_layer_base_make(erased_evaluated_layer_retain(&evaluated.erased_evaluated_layer), allocator)
	values = {
		style         = style,
		transitioning = transitioning,
		evaluated     = evaluated,
	}
	base.style_dependencies = dynamic_layer_values_dependencies(&values)
	return base, values
}

// The paint values evaluated for a frame, and no render passes yet. A new block
// from `allocator` with one strong reference, which the caller may still change;
// release it with `support.arc_release`.
@(private = "file")
dynamic_layer_values_evaluate :: proc(
	self: ^Dynamic_Layer_Values,
	parameters: ^mln_style.Property_Evaluation_Parameters,
	allocator := context.allocator,
) -> ^Dynamic_Evaluated_Layer {
	paint := mln_style.dynamic_transitioning_paint_evaluate_with_previous(
		&self.transitioning,
		self.style.layer_type,
		parameters,
		&self.evaluated.paint,
		allocator,
	)
	return dynamic_evaluated_layer_with_paint(
		support.arc_clone(self.style),
		paint,
		{},
		support.arc_clone(self.evaluated.layer_type),
		allocator,
	)
}

// Dynamic layer hooks & contexts

// Configuration of a `Dynamic_Layer_Type`.
//
// Free it with `dynamic_layer_config_destroy`.
Dynamic_Layer_Config :: struct {
	style:                     ^mln_style.Dynamic_Style_Layer_Type, // Owned: a reference of its own.
	tile_order:                Tile_Order,
	terrain:                   On_Terrain,
	volume:                    bool,
	picks_tiles:               bool,
	data_only:                 bool,
	reads_style_images:        bool,
	participates_in_placement: bool,
}

dynamic_layer_config_destroy :: proc(self: ^Dynamic_Layer_Config) {
	support.arc_release(self.style)
	self^ = {}
}

// What a dynamic tile holds for a layer.
//
// Borrowed: valid until the frame ends.
Dynamic_Tile_Data :: union #no_nil {
	Dynamic_Tile_Data_None,
	Dynamic_Tile_Data_Geometry,
	Raster_Tile,
	// A raster-dem tile's elevations.
	^Dem_Contents,
}

Dynamic_Tile_Data_None :: struct {}

Dynamic_Tile_Data_Geometry :: struct {
	bucket:        ^Dynamic_Bucket, // Borrowed: valid until the frame ends.
	bucket_id:     Simple_Identity,
	bucket_index:  int,
	geometry:      ^Bucket_Geometry, // Borrowed: valid until the frame ends.
	layer:         ^Dynamic_Evaluated_Layer, // Borrowed: valid until the frame ends.
	render_passes: Passes,
}

@(require_results)
dynamic_tile_data_is_some :: proc(self: ^Dynamic_Tile_Data) -> bool {
	_, none := self.(Dynamic_Tile_Data_None)
	return !none
}

@(require_results)
dynamic_tile_data_render_passes :: proc(self: ^Dynamic_Tile_Data) -> Passes {
	geometry, ok := &self.(Dynamic_Tile_Data_Geometry)
	return geometry.render_passes if ok else {}
}

// What a layer's value of a tile that holds the data is made from; nil for a
// tile that holds nothing.
@(private)
dynamic_tile_data_made_from :: proc(self: ^Dynamic_Tile_Data, mask: ^Tile_Mask) -> Maybe(Made_From) {
	switch &data in self {
	case Dynamic_Tile_Data_None:
	case Dynamic_Tile_Data_Geometry:
		return Made_From{id = data.bucket_id, generations = {held_resources_revision(&data.bucket.held), 0}}
	case Raster_Tile:
		switch tile in data {
		case ^Raster_Contents:
			return raster_contents_stamp(tile, mask)
		case ^Image_Tile:
			return image_tile_stamp(tile)
		}
	case ^Dem_Contents:
		return dem_contents_stamp(data, mask)
	}
	return nil
}

// A frame tile as a `Dynamic_Layer_Instance` sees it.
//
// Borrowed: valid until the frame ends.
Dynamic_Frame_Tile :: struct {
	tile:              ^Render_Tile, // Borrowed: valid until the frame ends.
	wrap:              i16,
	data:              Dynamic_Tile_Data,
	placement_version: u64,
	placement_states:  []Dynamic_Placement_State, // Borrowed: valid until the frame ends.
}

@(require_results)
dynamic_frame_tile_id :: proc(self: ^Dynamic_Frame_Tile) -> Overscaled_Tile_ID {
	return render_tile_overscaled_tile_id(self.tile)
}

@(require_results)
dynamic_frame_tile_draw_id :: proc(self: ^Dynamic_Frame_Tile) -> Overscaled_Tile_ID {
	id := dynamic_frame_tile_id(self)
	id.wrap = self.wrap
	return id
}

@(require_results)
dynamic_frame_tile_render_passes :: proc(self: ^Dynamic_Frame_Tile) -> Passes {
	return dynamic_tile_data_render_passes(&self.data)
}

@(require_results)
dynamic_frame_tile_has_data_for_pass :: proc(self: ^Dynamic_Frame_Tile, pass: Pass) -> bool {
	return pass in dynamic_tile_data_render_passes(&self.data)
}

@(private, require_results)
dynamic_frame_tile_made_from :: proc(self: ^Dynamic_Frame_Tile) -> Maybe(Made_From) {
	return dynamic_tile_data_made_from(&self.data, &self.tile.mask)
}

// Context passed to a `Dynamic_Layer_Instance`'s `evaluate`. Stack-built; its
// pointers are borrowed: valid until the hook returns.
Dynamic_Evaluate_Cx :: struct {
	values:     ^Dynamic_Layer_Values,
	parameters: ^mln_style.Property_Evaluation_Parameters,
	// The hook may change it: nothing else holds it yet.
	evaluated:  ^Dynamic_Evaluated_Layer,
}

// Context passed to a `Dynamic_Layer_Instance`'s `update`. Stack-built; its
// pointers are borrowed: valid until the hook returns.
Dynamic_Update_Cx :: struct {
	values:           ^Dynamic_Layer_Values,
	parameters:       ^Layer_Update_Parameters,
	// The tiles that the layer picks, if its type picks tiles.
	picked:           ^[dynamic]Overscaled_Tile_ID,
	picks_tiles:      bool,
	elevation_bounds: ^[2]f32,
}

@(require_results)
dynamic_update_cx_source_max_zoom :: proc(self: ^Dynamic_Update_Cx) -> Maybe(u8) {
	source := self.parameters.source
	return render_source_max_zoom(source) if source != nil else nil
}

// Makes `tiles`, sorted and each once, those the layer picked, if its type picks
// tiles.
dynamic_update_cx_pick_tiles :: proc(self: ^Dynamic_Update_Cx, tiles: []Overscaled_Tile_ID) {
	if !self.picks_tiles {
		return
	}
	clear(self.picked)
	append(self.picked, ..tiles)
	slice.sort_by_cmp(self.picked[:], overscaled_tile_id_cmp)
	resize(self.picked, len(slice.unique(self.picked[:])))
}

// Reports conservative `(min_elevation, max_elevation)` bounds in meters
// relative to ground for the geometry this layer will draw in the frame.
dynamic_update_cx_set_elevation_bounds :: proc(self: ^Dynamic_Update_Cx, min_elevation, max_elevation: f32) {
	if support.is_finite(min_elevation) && support.is_finite(max_elevation) {
		self.elevation_bounds^ = {
			support.min_num(min_elevation, max_elevation),
			support.max_num(max_elevation, min_elevation),
		}
	}
}

// Context passed to a `Dynamic_Layer_Instance`'s `tile`. Stack-built; its
// pointers are borrowed: valid until the hook returns.
Dynamic_Tile_Cx :: struct {
	base:            ^Render_Layer_Base,
	values:          ^Dynamic_Layer_Values,
	res:             Resources,
	frame:           ^Layer_Frame,
	// The paint resources held for this layer.
	paint_resources: ^Paint_Resources,
}

// Context passed to a `Dynamic_Layer_Instance`'s `prepare`. Stack-built; its
// pointers and slices are borrowed: valid until the hook returns.
Dynamic_Prepare_Cx :: struct {
	base:                ^Render_Layer_Base,
	values:              ^Dynamic_Layer_Values,
	// The layer's values of its tiles, whose type is the instance's.
	tiles:               ^Tile_Map(support.Erased),
	picked:              []Overscaled_Tile_ID,
	res:                 Resources,
	frame:               ^Layer_Frame,
	images:              ^Image_Store,
	// nil in a drape.
	targets:             ^Shared_Targets,
	// The paint resources held for this layer.
	paint_resources:     ^Paint_Resources,
	// What `prepare` may keep what it looked up of the style's images by.
	style_image_version: u64,
}

// Asks for the sprite plugin's image `name` for as long as the layer's
// `style_image_version` stays, if it is one: what `prepare` does for each style
// image that it looks up.
dynamic_prepare_cx_record_image :: proc(self: ^Dynamic_Prepare_Cx, name: string) {
	if image_store_owns_sprite(self.images, name) {
		image_dependencies_need(&self.base.image_dependencies, name, image_request(.Icon))
	}
}

// The texture of the style's image `name`, a new handle; not ok without the
// image.
dynamic_prepare_cx_style_image_texture :: proc(
	self: ^Dynamic_Prepare_Cx,
	name: string,
) -> (
	texture: Texture,
	ok: bool,
) {
	dynamic_prepare_cx_record_image(self, name)
	return draw_context_style_image_texture(self.res.context_, self.res.gpu, self.images, name)
}

// The texture of the frame's shared target `name`, a new handle; not ok in a
// drape or for a name that the frame has no target of.
dynamic_prepare_cx_read_target :: proc(self: ^Dynamic_Prepare_Cx, name: string) -> (texture: Texture, ok: bool) {
	if self.targets == nil {
		return {}, false
	}
	return shared_targets_read(self.targets, mln_style.erased_layer_style_base(self.base.style).id, name)
}

// Size and channel precision of the resolved destination for main draws.
@(require_results)
dynamic_prepare_cx_destination_info :: proc(
	self: ^Dynamic_Prepare_Cx,
) -> (
	size: mln_gfx.Size,
	kind: mln_gfx.Texture_Channel_Data_Type,
) {
	if target, routed := self.base.route.?; routed && self.targets != nil {
		if info_size, info_kind, ok := shared_targets_info_at(self.targets, target); ok {
			return info_size, info_kind
		}
	}
	return self.frame.renderable_size, .Unsigned_Byte
}

// Resolved pixel dimensions and channel precision of the declared shared
// target `name`, without recording a read dependency.
@(require_results)
dynamic_prepare_cx_target_info :: proc(
	self: ^Dynamic_Prepare_Cx,
	name: string,
) -> (
	size: mln_gfx.Size,
	kind: mln_gfx.Texture_Channel_Data_Type,
	ok: bool,
) {
	if self.targets == nil {
		return
	}
	return shared_targets_info(self.targets, name)
}

// Requests another frame on the next vsync (in continuous mode).
dynamic_prepare_cx_request_repaint :: proc(self: ^Dynamic_Prepare_Cx) {
	self.base.evaluation.repaint = Repaint_Now{}
}

// Requests another frame after `delay` from the current frame's time point
// (in continuous mode; ignored in still modes where
// `cx.frame.time_point` is nil).
dynamic_prepare_cx_request_repaint_after :: proc(self: ^Dynamic_Prepare_Cx, delay: time.Duration) {
	if delay == 0 {
		dynamic_prepare_cx_request_repaint(self)
		return
	}
	now, ok := self.frame.time_point.?
	if !ok {
		return
	}
	// Past the last tick, the repaint is due then, rather than dropped.
	at := Repaint_At{intrinsics.saturating_add(now._nsec, i64(delay))}
	self.base.evaluation.repaint = repaint_merge(self.base.evaluation.repaint, at)
}

// The layer's value of the tile `tile_id` or `any{}`.
// Borrowed: valid until the layer's tiles change.
@(require_results)
dynamic_prepare_cx_tile_state :: proc(self: ^Dynamic_Prepare_Cx, tile_id: Overscaled_Tile_ID) -> any {
	state := tile_map_get(self.tiles, tile_id)
	return support.erased_lend(state^) if state != nil else {}
}

// The layer's value of the tile `tile_id`, to change or replace, or nil.
// Borrowed: valid until the layer's tiles change.
dynamic_prepare_cx_tile_value :: proc(self: ^Dynamic_Prepare_Cx, tile_id: Overscaled_Tile_ID) -> ^support.Erased {
	return tile_map_find(self.tiles, tile_id)
}

// What changed of the bucket that the layer's value of the tile `tile_id` was
// made from, since the last call; nothing for a tile the layer has no entry of.
dynamic_prepare_cx_take_tile_changes :: proc(
	self: ^Dynamic_Prepare_Cx,
	tile_id: Overscaled_Tile_ID,
) -> Bucket_Changes {
	entry, found := tile_map_entry(self.tiles, tile_id)
	return tile_entry_take_changes(&entry) if found else {}
}

// Context passed to a `Dynamic_Layer_Instance`'s `hit_frame`. Stack-built; its
// pointers and slices are borrowed: valid until the query returns.
Dynamic_Frame_Query :: struct {
	values:   ^Dynamic_Layer_Values,
	view:     ^View,
	geometry: []Screen_Coordinate,
	ground:   ^Terrain_Elevation, // May be nil.
}

@(require_results)
dynamic_frame_query_ground :: proc(
	self: ^Dynamic_Frame_Query,
	tile: Unwrapped_Tile_ID,
) -> (
	ground: Tile_Ground,
	ok: bool,
) {
	if self.ground == nil {
		return {}, false
	}
	return {ground = self.ground, tile = tile}, true
}

// Context passed to a `Dynamic_Layer_Handler`'s `build_bucket` on tile workers.
//
// Stack-built; its pointers and slices are borrowed: valid until the bucket is
// built. Free it with `dynamic_build_cx_destroy`.
Dynamic_Build_Cx :: struct {
	layers:             []^Dynamic_Evaluated_Layer,
	parameters:         ^Bucket_Parameters,
	first_load:         bool,
	tile_layers:        ^Tile_Layers,
	selected_features:  []int,
	feature_index:      ^Feature_Index_Builder,
	available_images:   ^mln_style.Sorted_Set(string), // May be nil.
	unavailable_images: ^mln_style.Unavailable_Images, // May be nil.
	image_dependencies: ^Image_Dependencies, // May be nil.
	binders:            Layer_Binders(Dynamic_Paint_Binders), // Owned.
	layer_resources:    ^mln_style.Sorted_Map(Layout_Resource_Key, ^Layout_Resource), // May be nil.
}

// Frees the binders that `dynamic_build_cx_take_binders` didn't take.
dynamic_build_cx_destroy :: proc(self: ^Dynamic_Build_Cx) {
	layer_binders_destroy(&self.binders)
	self^ = {}
}

// The tile's zoom level.
@(require_results)
dynamic_build_cx_zoom :: proc(self: ^Dynamic_Build_Cx) -> f64 {
	return f64(self.parameters.tile_id.overscaled_z)
}

// Evaluation parameters for layout properties: the tile's zoom and the
// style's global state. They hold a new reference to the global state: free them
// with `mln_style.property_evaluation_parameters_destroy`.
@(require_results)
dynamic_build_cx_parameters :: proc(self: ^Dynamic_Build_Cx) -> mln_style.Property_Evaluation_Parameters {
	parameters := mln_style.property_evaluation_parameters_make(dynamic_build_cx_zoom(self))
	parameters.global_state = support.arc_clone(self.parameters.global_state)
	parameters.canonical = self.parameters.tile_id.canonical
	return parameters
}

// The tile's source layer, which borrows the tile's layers; free it with
// `tile_layer_destroy`. The error lives in temp memory.
dynamic_build_cx_source_layer :: proc(self: ^Dynamic_Build_Cx) -> (layer: Tile_Layer, err: mln_style.Error) {
	return source_layer(self.tile_layers, self.layers[0].style.source_layer)
}

// Returns the resolved compact layout resource for `(kind, url)`; nil
// if it was not requested, refused, or failed. Borrowed: valid until the bucket
// is built; a keeper retains it.
@(require_results)
dynamic_build_cx_layer_resource :: proc(
	self: ^Dynamic_Build_Cx,
	kind: u32,
	url: string,
	origin: mln_style.Url_Origin,
) -> ^Layout_Resource {
	if len(self.layers) == 0 || self.layer_resources == nil {
		return nil
	}
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	layer_type := mln_style.erased_layer_style_type_name(&self.layers[0].style.erased_layer_style)
	key := layout_resource_key_make(layer_type, kind, url, origin, context.temp_allocator)
	resource, found := mln_style.sorted_map_get(self.layer_resources, key)
	return resource^ if found else nil
}

// The null value, which nothing writes.
@(private = "file")
no_section: mln_style.Expression_Value = mln_style.Expression_Value_Null{}

// Populates all layers' dynamic paint binders for `feature` (at
// `feature_index`) up to `vertex_count`.
dynamic_build_cx_populate_binders :: proc(
	self: ^Dynamic_Build_Cx,
	feature_index: int,
	feature: ^mln_style.Geometry_Tile_Feature,
	vertex_count: int,
) {
	positions: Image_Positions
	layer_binders_populate(
		&self.binders,
		&dynamic_paint_binders_type,
		Populate_Context {
			feature = feature,
			length = vertex_count,
			index = feature_index,
			pattern_positions = &positions,
			canonical = &self.parameters.tile_id.canonical,
			world = &self.parameters.world,
			formatted_section = &no_section,
		},
		nil,
	)
}

// Records a style-image dependency for this tile, triggering
// `StyleImageMissing` when absent and relayout when added or updated. Copies
// `name`.
dynamic_build_cx_depend_on_image :: proc(self: ^Dynamic_Build_Cx, name: string) {
	if self.image_dependencies != nil {
		image_dependencies_add_icon(self.image_dependencies, name)
	}
}

// Inserts `geometry` for `feature_index` into the tile's feature index.
dynamic_build_cx_index_feature :: proc(
	self: ^Dynamic_Build_Cx,
	feature_index: int,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
) {
	if len(self.layers) != 0 {
		leader := self.layers[0].style
		feature_index_builder_insert(self.feature_index, geometry, feature_index, leader.source_layer, leader.id)
	}
}

// Takes the populated binders to attach to the returned `Dynamic_Bucket`. The
// caller owns them, and the context keeps none.
@(require_results)
dynamic_build_cx_take_binders :: proc(self: ^Dynamic_Build_Cx) -> Layer_Binders(Dynamic_Paint_Binders) {
	binders := self.binders
	self.binders = layer_binders_default(Dynamic_Paint_Binders, dynamic_paint_binders_destroy)
	return binders
}

// Type-level hooks for a `Dynamic_Layer_Type`, called on both the render
// thread (`create_instance`, `tile_fade`, `query_radius`) and tile workers
// (`decode_resource`, `build_bucket`).
//
// An interface whose implementation holds the refcount (`owner`): share it with
// `dynamic_layer_handler_retain` and `dynamic_layer_handler_release`. Crosses
// threads.
Dynamic_Layer_Handler :: struct {
	owner:  ^support.Arc, // the implementation's header
	vtable: ^Dynamic_Layer_Handler_VTable,
}

Dynamic_Layer_Handler_VTable :: struct {
	create_instance: proc(
		self: ^Dynamic_Layer_Handler,
		values: ^Dynamic_Layer_Values,
		allocator: runtime.Allocator,
	) -> ^Dynamic_Layer_Instance,
	// nil: zero.
	tile_fade:       proc(self: ^Dynamic_Layer_Handler, layer: ^Dynamic_Evaluated_Layer) -> time.Duration,
	// nil: fails, as the type decodes no resources.
	decode_resource: proc(
		self: ^Dynamic_Layer_Handler,
		kind: u32,
		url: string,
		bytes_: []u8,
		out: ^Resource_Decode_Builder,
	) -> mln_style.Error,
	// nil: no bucket.
	build_bucket:    proc(
		self: ^Dynamic_Layer_Handler,
		cx: ^Dynamic_Build_Cx,
	) -> (
		bucket: Dynamic_Bucket,
		ok: bool,
		err: mln_style.Error,
	),
	// nil: 0.
	query_radius:    proc(
		self: ^Dynamic_Layer_Handler,
		bucket: ^Dynamic_Bucket,
		layer: ^Dynamic_Evaluated_Layer,
	) -> f32,
}

// Adds a strong reference. Nil is allowed.
dynamic_layer_handler_retain :: proc(self: ^Dynamic_Layer_Handler) -> ^Dynamic_Layer_Handler {
	return support.arc_clone(self)
}

// Releases one strong reference; the last frees the handler. Nil is allowed.
dynamic_layer_handler_release :: proc(self: ^Dynamic_Layer_Handler) {
	if self != nil {
		support.arc_release(self.owner)
	}
}

// The render-thread state of a layer of `values`: a box from `allocator` that
// the caller owns, which its `destroy` slot frees.
dynamic_layer_handler_create_instance :: proc(
	self: ^Dynamic_Layer_Handler,
	values: ^Dynamic_Layer_Values,
	allocator := context.allocator,
) -> ^Dynamic_Layer_Instance {
	return self.vtable.create_instance(self, values, allocator)
}

dynamic_layer_handler_tile_fade :: proc(
	self: ^Dynamic_Layer_Handler,
	layer: ^Dynamic_Evaluated_Layer,
) -> time.Duration {
	return self.vtable.tile_fade(self, layer) if self.vtable.tile_fade != nil else 0
}

// Decodes `bytes_`, the file at `url` (with plugin-defined format tag
// `kind`), into wire-native layout and draw data in `out`. Runs once per
// `(layer_type, kind, url)` on a worker (worker thread natively, Web
// Worker in the browser). The error lives in temp memory.
dynamic_layer_handler_decode_resource :: proc(
	self: ^Dynamic_Layer_Handler,
	kind: u32,
	url: string,
	bytes_: []u8,
	out: ^Resource_Decode_Builder,
) -> (
	err: mln_style.Error,
) {
	if self.vtable.decode_resource == nil {
		return mln_style.error_failed("the layer type decodes no resources")
	}
	return self.vtable.decode_resource(self, kind, url, bytes_, out)
}

// The bucket of the tile that `cx` describes; `ok` is false for one with
// nothing to draw or place. The bucket is the caller's, from
// `context.allocator`; the error lives in temp memory.
dynamic_layer_handler_build_bucket :: proc(
	self: ^Dynamic_Layer_Handler,
	cx: ^Dynamic_Build_Cx,
) -> (
	bucket: Dynamic_Bucket,
	ok: bool,
	err: mln_style.Error,
) {
	if self.vtable.build_bucket == nil {
		return
	}
	return self.vtable.build_bucket(self, cx)
}

dynamic_layer_handler_query_radius :: proc(
	self: ^Dynamic_Layer_Handler,
	bucket: ^Dynamic_Bucket,
	layer: ^Dynamic_Evaluated_Layer,
) -> f32 {
	return self.vtable.query_radius(self, bucket, layer) if self.vtable.query_radius != nil else 0.0
}

// Per-style-layer render-thread state for a `Dynamic_Layer_Type`.
//
// An interface, embedded in the implementation's box, which
// `dynamic_layer_instance_destroy` frees.
Dynamic_Layer_Instance :: struct {
	vtable: ^Dynamic_Layer_Instance_VTable,
}

// A tile's value is an owned `support.Erased`, or an `any` where it is lent for
// the call; either is empty for a tile without one.
Dynamic_Layer_Instance_VTable :: struct {
	// nil: `EVALUATION_TRANSLUCENT`.
	evaluate:        proc(self: ^Dynamic_Layer_Instance, cx: ^Dynamic_Evaluate_Cx) -> Evaluation,
	// nil: no shading of its own.
	surface_shading: proc(
		self: ^Dynamic_Layer_Instance,
		values: ^Dynamic_Layer_Values,
		frame: ^Layer_Frame,
	) -> ^Surface_Shading,
	// nil: does nothing.
	update:          proc(self: ^Dynamic_Layer_Instance, cx: ^Dynamic_Update_Cx, tiles: []Dynamic_Frame_Tile),
	// nil: true.
	keeps:           proc(self: ^Dynamic_Layer_Instance, values: ^Dynamic_Layer_Values, tile_state: any) -> bool,
	// Takes ownership of `previous`. nil: no value.
	tile:            proc(
		self: ^Dynamic_Layer_Instance,
		cx: ^Dynamic_Tile_Cx,
		tile: ^Dynamic_Frame_Tile,
		previous: support.Erased,
	) -> support.Erased,
	// nil: draws nothing.
	prepare:         proc(
		self: ^Dynamic_Layer_Instance,
		cx: ^Dynamic_Prepare_Cx,
		tiles: []Dynamic_Frame_Tile,
		out: ^Draws,
	),
	// nil: draws nothing.
	lend:            proc(self: ^Dynamic_Layer_Instance, at: Lend_At, lent: Lent),
	// nil: `Hit_Miss`.
	hit:             proc(
		self: ^Dynamic_Layer_Instance,
		values: ^Dynamic_Layer_Values,
		region: ^Query_Region,
		feature: ^mln_style.Geometry_Tile_Feature,
		geometry: ^mln_style.Tile_Feature_Geometry_Collection,
		feature_state: ^mln_style.Feature_State,
	) -> Hit,
	// nil: adds nothing.
	hit_frame:       proc(self: ^Dynamic_Layer_Instance, query: ^Dynamic_Frame_Query, hits: ^[dynamic]Tile_Feature),
	// Destroys the implementation and frees its box.
	destroy:         proc(self: ^Dynamic_Layer_Instance),
}

// Destroys the instance and frees its box. Nil is allowed.
dynamic_layer_instance_destroy :: proc(self: ^Dynamic_Layer_Instance) {
	if self != nil {
		self.vtable.destroy(self)
	}
}

dynamic_layer_instance_evaluate :: proc(self: ^Dynamic_Layer_Instance, cx: ^Dynamic_Evaluate_Cx) -> Evaluation {
	return self.vtable.evaluate(self, cx) if self.vtable.evaluate != nil else EVALUATION_TRANSLUCENT
}

// Custom terrain surface shading for the layer's drapes, or nil. Borrowed: valid
// while `self` lives.
dynamic_layer_instance_surface_shading :: proc(
	self: ^Dynamic_Layer_Instance,
	values: ^Dynamic_Layer_Values,
	frame: ^Layer_Frame,
) -> ^Surface_Shading {
	return self.vtable.surface_shading(self, values, frame) if self.vtable.surface_shading != nil else nil
}

dynamic_layer_instance_update :: proc(
	self: ^Dynamic_Layer_Instance,
	cx: ^Dynamic_Update_Cx,
	tiles: []Dynamic_Frame_Tile,
) {
	if self.vtable.update != nil {
		self.vtable.update(self, cx, tiles)
	}
}

// Whether `tile_state`, borrowed, still draws its tile with the layer's `values`
// of the frame.
dynamic_layer_instance_keeps :: proc(
	self: ^Dynamic_Layer_Instance,
	values: ^Dynamic_Layer_Values,
	tile_state: any,
) -> bool {
	return self.vtable.keeps(self, values, tile_state) if self.vtable.keeps != nil else true
}

// The layer's value of `tile`; zero where the tile shows nothing to draw. Takes
// ownership of `previous`, the tile's value before (zero for none), on every
// path; the caller owns the result.
dynamic_layer_instance_tile :: proc(
	self: ^Dynamic_Layer_Instance,
	cx: ^Dynamic_Tile_Cx,
	tile: ^Dynamic_Frame_Tile,
	previous: support.Erased,
) -> support.Erased {
	previous := previous
	if self.vtable.tile == nil {
		support.erased_destroy(&previous)
		return {}
	}
	return self.vtable.tile(self, cx, tile, previous)
}

dynamic_layer_instance_prepare :: proc(
	self: ^Dynamic_Layer_Instance,
	cx: ^Dynamic_Prepare_Cx,
	tiles: []Dynamic_Frame_Tile,
	out: ^Draws,
) {
	if self.vtable.prepare != nil {
		self.vtable.prepare(self, cx, tiles, out)
	}
}

dynamic_layer_instance_lend :: proc(self: ^Dynamic_Layer_Instance, at: Lend_At, lent: Lent) {
	if self.vtable.lend != nil {
		self.vtable.lend(self, at, lent)
	}
}

dynamic_layer_instance_hit :: proc(
	self: ^Dynamic_Layer_Instance,
	values: ^Dynamic_Layer_Values,
	region: ^Query_Region,
	feature: ^mln_style.Geometry_Tile_Feature,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	feature_state: ^mln_style.Feature_State,
) -> Hit {
	if self.vtable.hit == nil {
		return Hit_Miss{}
	}
	return self.vtable.hit(self, values, region, feature, geometry, feature_state)
}

// `hits` owns what is added.
dynamic_layer_instance_hit_frame :: proc(
	self: ^Dynamic_Layer_Instance,
	query: ^Dynamic_Frame_Query,
	hits: ^[dynamic]Tile_Feature,
) {
	if self.vtable.hit_frame != nil {
		self.vtable.hit_frame(self, query, hits)
	}
}

// Dynamic_Layer_Type & layout

// A dynamic engine layer type. Lives only behind its refcount, which its
// interface, `&t.erased_layer_type`, shares. Crosses threads.
Dynamic_Layer_Type :: struct {
	using arc:         support.Arc,
	erased_layer_type: Erased_Layer_Type,
	config:            Dynamic_Layer_Config, // Owned.
	handler:           ^Dynamic_Layer_Handler, // Strong.
}

@(private = "file")
dynamic_layer_type_destroy :: proc(self: ^Dynamic_Layer_Type) {
	dynamic_layer_config_destroy(&self.config)
	dynamic_layer_handler_release(self.handler)
}

// Creates a `Dynamic_Layer_Type` from `config` and `handler`, taking ownership
// of both (one strong reference to the handler). Returns memory from `allocator`
// (one strong reference); release it with `support.arc_release`.
@(require_results)
dynamic_layer_type_create :: proc(
	config: Dynamic_Layer_Config,
	handler: ^Dynamic_Layer_Handler,
	allocator := context.allocator,
) -> ^Dynamic_Layer_Type {
	shared := support.arc_create(
		Dynamic_Layer_Type{config = config, handler = handler},
		dynamic_layer_type_destroy,
		allocator,
	)
	shared.erased_layer_type = {
		owner  = &shared.arc,
		vtable = &dynamic_layer_type_vtable,
	}
	return shared
}

// Stable identity of this layer type allocation, for resource cache keys: its
// address, valid while a reference to the type is held.
@(private)
dynamic_layer_type_identity :: proc(self: ^Dynamic_Layer_Type) -> uintptr {
	return uintptr(self)
}

@(private = "file")
dynamic_layer_type_has_tiles :: proc(self: ^Dynamic_Layer_Type) -> bool {
	return self.config.style.info.source != .None
}

// Records in `dependencies` the files that the layout resource properties
// of `leader`, a group's leader, name for its `selected` features. The keys it
// adds come from the set's allocator; the error lives in temp memory.
@(private = "file")
record_layout_resources :: proc(
	leader: ^Dynamic_Evaluated_Layer,
	tile_layer: ^Tile_Layer,
	selected: []int,
	parameters: ^mln_style.Property_Evaluation_Parameters,
	context_: ^mln_style.Evaluation_Context,
	dependencies: ^mln_style.Sorted_Set(Layout_Resource_Key),
) -> (
	err: mln_style.Error,
) {
	record :: proc(
		dependencies: ^mln_style.Sorted_Set(Layout_Resource_Key),
		type_name: string,
		kind: u32,
		url: string,
		origin: mln_style.Url_Origin,
	) {
		if len(url) != 0 {
			allocator := dependencies.allocator if dependencies.allocator.procedure != nil else context.allocator
			mln_style.sorted_set_insert(
				dependencies,
				layout_resource_key_make(type_name, kind, url, origin, allocator),
			)
		}
	}
	// A resource whose URL depends on the feature.
	Per_Feature :: struct {
		kind:   u32,
		url:    mln_style.Evaluated(string), // Owned.
		origin: mln_style.Url_Origin,
	}

	style := leader.style
	layer_type := style.layer_type
	type_name := layer_type.info.name
	per_feature := make([dynamic]Per_Feature)
	defer {
		for &entry in per_feature {
			mln_style.evaluated_destroy(&entry.url)
		}
		delete(per_feature)
	}
	for &desc, slot in layer_type.layout_properties[:] {
		spec := desc.resource.? or_continue
		if .Layout not_in spec.usage || slot >= len(style.layout) {
			continue
		}
		prop := &style.layout[slot]
		value := (&prop.(mln_style.Dynamic_Value_String(.Unevaluated))) or_continue
		default := desc.default.(string) or_continue
		evaluated := mln_style.evaluated_plain(
			&value.style_value,
			parameters,
			strings.clone(default),
			proc(item: ^string, allocator: runtime.Allocator) {delete(item^, allocator)},
		)
		origin := mln_style.dynamic_property_value_url_origin(prop)
		if url, constant := mln_style.evaluated_constant(&evaluated); constant {
			record(dependencies, type_name, spec.kind, url, origin)
			delete(url)
			mln_style.evaluated_destroy(&evaluated)
			continue
		}
		expression := mln_style.property_value_as_expression(&value.style_value)
		if expression != nil && expression.base.is_feature_constant {
			url := mln_style.evaluated_evaluate(&evaluated, context_)
			record(dependencies, type_name, spec.kind, url, origin)
			delete(url)
			mln_style.evaluated_destroy(&evaluated)
		} else {
			append(&per_feature, Per_Feature{kind = spec.kind, url = evaluated, origin = origin})
		}
	}
	if len(per_feature) == 0 {
		return nil
	}
	for index in selected {
		feature, feature_err := tile_layer_feature(tile_layer, index)
		if feature_err != nil {
			return error_from_tile_error(feature_err)
		}
		defer tile_data_feature_destroy(&feature)
		// Each feature's evaluation gives its temp memory back.
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = dependencies.allocator == context.temp_allocator)
		feature_cx := context_^
		feature_cx.feature = &feature.geometry_tile_feature
		for &entry in per_feature {
			url := mln_style.evaluated_evaluate(&entry.url, &feature_cx)
			record(dependencies, type_name, entry.kind, url, entry.origin)
			delete(url)
		}
	}
	return nil
}

// The layout of a group of a dynamic layer type's layers. A box behind its
// `Erased_Layout`.
@(private = "file")
Dynamic_Layout :: struct {
	erased_layout:     Erased_Layout,
	layer_type:        ^Dynamic_Layer_Type, // Strong.
	layers:            [dynamic]^Dynamic_Evaluated_Layer, // Owned; each Strong.
	selected_features: [dynamic]int, // Owned.
	allocator:         runtime.Allocator, // the box's
}

// Doesn't free the box, which the vtable's `destroy` does.
@(private = "file")
dynamic_layout_destroy :: proc(self: ^Dynamic_Layout) {
	support.arc_release(self.layer_type)
	for layer in self.layers {
		support.arc_release(layer)
	}
	delete(self.layers)
	delete(self.selected_features)
	self^ = {}
}

// The binders of each of `layers`, the first of each id, of their paint values
// at `zoom`. Copies the ids. Returns memory from `allocator`; free it with
// `layer_binders_destroy`.
@(private = "file")
new_layer_binders :: proc(
	layers: []^Dynamic_Evaluated_Layer,
	zoom: f32,
	allocator := context.allocator,
) -> Layer_Binders(Dynamic_Paint_Binders) {
	binders := layer_binders_default(Dynamic_Paint_Binders, dynamic_paint_binders_destroy, allocator)
	reserve(&binders.layers, len(layers))
	for layer in layers {
		if layer_binders_get(&binders, layer.style.id) == nil {
			append(
				&binders.layers,
				Layer_Binders_Layer(Dynamic_Paint_Binders) {
					id = strings.clone(layer.style.id, allocator),
					binders = dynamic_paint_binders_make_for_type(
						layer.style.layer_type,
						&layer.paint,
						zoom,
						allocator,
					),
				},
			)
		}
	}
	return binders
}

@(private = "file", rodata)
dynamic_layout_vtable := Erased_Layout_VTable {
	needs_resources = dynamic_layout_needs_resources,
	build = dynamic_layout_build,
	destroy = proc(self: ^Erased_Layout) {
		layout := container_of(self, Dynamic_Layout, "erased_layout")
		allocator := layout.allocator
		dynamic_layout_destroy(layout)
		free(layout, allocator)
	},
}

@(private = "file")
dynamic_layout_needs_resources :: proc(self: ^Erased_Layout) -> bool {
	layout := container_of(self, Dynamic_Layout, "erased_layout")
	return mln_style.dynamic_style_layer_type_lays_out_resources(layout.layer_type.config.style)
}

// Takes ownership of `self`, whose box it frees on every path. A handler that
// fails to build the tile's bucket logs an error, and the tile goes without.
@(private = "file")
dynamic_layout_build :: proc(
	self: ^Erased_Layout,
	resolved: ^Resolved,
	tile_layers: ^Tile_Layers,
	built: ^Built,
	parameters: ^Bucket_Parameters,
	available_images: ^mln_style.Sorted_Set(string),
	first_load: bool,
) -> (
	err: mln_style.Error,
) {
	context.allocator = container_of(self, Dynamic_Layout, "erased_layout").allocator // the handler's
	layout := container_of(self, Dynamic_Layout, "erased_layout")
	defer dynamic_layout_vtable.destroy(self)
	layers := layout.layers[:]
	zoom := f32(parameters.tile_id.overscaled_z)
	reads_style_images := layout.layer_type.config.reads_style_images
	cx := Dynamic_Build_Cx {
		layers             = layers,
		parameters         = parameters,
		first_load         = first_load,
		tile_layers        = tile_layers,
		selected_features  = layout.selected_features[:],
		feature_index      = &built.feature_index,
		available_images   = available_images if reads_style_images else nil,
		unavailable_images = &built.unavailable_images if reads_style_images else nil,
		image_dependencies = &built.image_dependencies if reads_style_images else nil,
		binders            = new_layer_binders(layers, zoom),
		layer_resources    = &resolved.layer_resources if resolved != nil else nil,
	}
	defer dynamic_build_cx_destroy(&cx)
	bucket, ok, build_err := dynamic_layer_handler_build_bucket(layout.layer_type.handler, &cx)
	if build_err != nil {
		tile_id := strings.builder_make(context.temp_allocator)
		overscaled_tile_id_format(&tile_id, parameters.tile_id)
		support.log_event(
			.Error,
			LOG_TARGET_PARSE_TILE,
			"plugin layer tile geometry build failed",
			{"layer_type", support.Str(layout.layer_type.config.style.info.name)},
			{"tile_id", strings.to_string(tile_id)},
			{"error", build_err.message},
		)
		return nil
	}
	if !ok {
		return nil
	}
	if len(layers) != 0 {
		delete(bucket.bucket_leader_id, bucket.allocator)
		if bucket.allocator.procedure == nil {
			bucket.allocator = context.allocator
		}
		bucket.bucket_leader_id = strings.clone(layers[0].style.id, bucket.allocator)
	}
	// Both borrowed: `layout_buckets_add` copies the ids and retains the values.
	by_id := mln_style.sorted_map_make(string, ^Dynamic_Evaluated_Layer, nil, nil, allocator = context.temp_allocator)
	for layer in layers {
		if !mln_style.sorted_map_contains_key(&by_id, layer.style.id) {
			mln_style.sorted_map_insert(&by_id, layer.style.id, layer)
		}
	}
	added := make([dynamic]Layout_Buckets_Add_Layer, 0, mln_style.sorted_map_len(&by_id), context.temp_allocator)
	it := mln_style.sorted_map_iter(&by_id)
	for id, layer in mln_style.sorted_map_iter_next(&it) {
		append(&added, Layout_Buckets_Add_Layer{id = id, layer = &layer^.erased_evaluated_layer})
	}
	layout_buckets_add(&built.buckets, erase(bucket, &dynamic_bucket_type), added[:])
	return nil
}

// What the layer at `index` of `contents`' layout holds, if it is a layer of
// `layer_type`.
@(private = "file")
find_laid_dynamic :: proc(
	contents: ^Geometry_Contents,
	index: int,
	layer_type: ^Dynamic_Layer_Type,
) -> (
	data: Dynamic_Tile_Data,
	ok: bool,
) {
	laid := layout_buckets_laid(&contents.result.layer_render_data, index) or_return
	bucket := erased_bucket_downcast_ref(Dynamic_Bucket, laid.bucket)
	if bucket == nil {
		return
	}
	layer := dynamic_evaluated_layer_recover_ref(laid.layer)
	if layer == nil || layer.layer_type != layer_type {
		return
	}
	return Dynamic_Tile_Data_Geometry {
			bucket = bucket,
			bucket_id = erased_bucket_id(laid.bucket),
			bucket_index = laid.bucket_index,
			geometry = &contents.bucket_geometry,
			layer = layer,
			render_passes = layer.render_passes,
		},
		true
}

// The image that `content` shows a layer of a raster type, if it is one.
@(private = "file")
raster_tile_data :: proc(content: Tile_Content) -> (data: Dynamic_Tile_Data, ok: bool) {
	switch shown in content {
	case ^Contents:
		raster := (&shown.(Raster_Contents)) or_return
		return Raster_Tile(raster), true
	case ^Image_Tile:
		return Raster_Tile(shown), true
	}
	return
}

// The DEM that `content` shows a layer of a raster-dem type, if it is one.
@(private = "file")
dem_tile_data :: proc(content: Tile_Content) -> (data: Dynamic_Tile_Data, ok: bool) {
	contents := content.(^Contents) or_return
	dem := (&contents.(Dem_Contents)) or_return
	return dem, true
}

// What `content` holds for the layer `layer_id` of `layer_type`, if anything,
// and where it is in it.
@(private = "file")
find_dynamic_tile_data :: proc(
	content: Tile_Content,
	layer_id: string,
	layer_type: ^Dynamic_Layer_Type,
) -> (
	data: Dynamic_Tile_Data,
	place: View_Place,
	ok: bool,
) {
	switch layer_type.config.style.info.source {
	case .None, .Any:
	case .Geometry:
		contents := content.(^Contents) or_return
		geometry := contents_geometry(contents)
		if geometry == nil {
			return
		}
		index := geometry.result.layer_render_data.layers[layer_id] or_return
		data = find_laid_dynamic(geometry, index, layer_type) or_return
		return data, index, true
	case .Raster:
		data = raster_tile_data(content) or_return
		return data, View_Place_Own{}, true
	case .Raster_Dem:
		data = dem_tile_data(content) or_return
		return data, View_Place_Own{}, true
	}
	return
}

// What `content` holds at `place`, where `find_dynamic_tile_data` found what it
// holds for a layer of `layer_type` in the same content.
@(private = "file")
dynamic_tile_data_at :: proc(
	content: Tile_Content,
	place: View_Place,
	layer_type: ^Dynamic_Layer_Type,
) -> (
	data: Dynamic_Tile_Data,
	ok: bool,
) {
	index, laid := place.(int)
	#partial switch layer_type.config.style.info.source {
	case .Geometry:
		if laid {
			contents := content.(^Contents) or_return
			geometry := contents_geometry(contents)
			if geometry == nil {
				return
			}
			return find_laid_dynamic(geometry, index, layer_type)
		}
	case .Raster:
		if !laid {
			return raster_tile_data(content)
		}
	case .Raster_Dem:
		if !laid {
			return dem_tile_data(content)
		}
	}
	return
}

// Callers use the `erased_layer_type_*` dispatch procs.
@(private = "file", rodata)
dynamic_layer_type_vtable := Erased_Layer_Type_VTable {
	style               = dynamic_layer_type_style,
	fades_tiles         = dynamic_layer_type_fades_tiles,
	places              = dynamic_layer_type_places,
	tile_fade           = dynamic_layer_type_tile_fade,
	create_render_layer = dynamic_layer_type_create_render_layer,
	needs_resources     = dynamic_layer_type_needs_resources,
	create_layout       = dynamic_layer_type_create_layout,
	query_radius        = dynamic_layer_type_query_radius,
	read_evaluated      = dynamic_layer_type_read_evaluated,
	read_bucket         = dynamic_layer_type_read_bucket,
	dynamic_            = dynamic_layer_type_dynamic,
}

// A strong reference to the style half's own interface: nothing comes from
// `allocator`.
@(private = "file")
dynamic_layer_type_style :: proc(
	self: ^Erased_Layer_Type,
	allocator: runtime.Allocator,
) -> ^mln_style.Erased_Style_Layer_Type {
	style_type := dynamic_layer_type_dynamic(self).config.style
	return mln_style.erased_style_layer_type_retain(&style_type.erased_style_layer_type)
}

@(private = "file")
dynamic_layer_type_fades_tiles :: proc(self: ^Erased_Layer_Type) -> bool {
	return dynamic_layer_type_dynamic(self).config.participates_in_placement
}

@(private = "file")
dynamic_layer_type_places :: proc(self: ^Erased_Layer_Type) -> bool {
	return dynamic_layer_type_dynamic(self).config.participates_in_placement
}

@(private = "file")
dynamic_layer_type_tile_fade :: proc(self: ^Erased_Layer_Type, layer: ^Erased_Evaluated_Layer) -> time.Duration {
	layer_type := dynamic_layer_type_dynamic(self)
	evaluated := dynamic_evaluated_layer_recover_ref(layer)
	if evaluated == nil || evaluated.style.layer_type != layer_type.config.style {
		return 0
	}
	return dynamic_layer_handler_tile_fade(layer_type.handler, evaluated)
}

@(private = "file")
dynamic_layer_type_create_render_layer :: proc(
	self: ^Erased_Layer_Type,
	style: ^mln_style.Erased_Layer_Style,
	allocator: runtime.Allocator,
) -> ^Render_Layer {
	layer_type := dynamic_layer_type_dynamic(self)
	recovered := mln_style.dynamic_layer_style_recover(style)
	if recovered == nil {
		return nil
	}
	if recovered.layer_type != layer_type.config.style {
		support.arc_release(recovered)
		return nil
	}
	return dynamic_hosted_create(recovered, support.arc_clone(layer_type), allocator)
}

@(private = "file")
dynamic_layer_type_needs_resources :: proc(self: ^Erased_Layer_Type, group: []^Erased_Evaluated_Layer) -> bool {
	style_type := dynamic_layer_type_dynamic(self).config.style
	return mln_style.dynamic_style_layer_type_lays_out_resources(style_type)
}

@(private = "file")
dynamic_layer_type_create_layout :: proc(
	self: ^Erased_Layer_Type,
	group: []^Erased_Evaluated_Layer,
	parameters: Layout_Parameters,
	allocator: runtime.Allocator,
) -> (
	layout: ^Erased_Layout,
	err: mln_style.Error,
) {
	context.allocator = allocator
	layer_type := dynamic_layer_type_dynamic(self)
	style_type := layer_type.config.style
	if style_type.info.source != .Geometry || layer_type.config.data_only {
		return nil, nil
	}
	made := Dynamic_Layout {
		erased_layout = {vtable = &dynamic_layout_vtable},
		layer_type = support.arc_clone(layer_type),
		layers = make([dynamic]^Dynamic_Evaluated_Layer, 0, len(group)),
		selected_features = make([dynamic]int),
		allocator = allocator,
	}
	// Nothing left once the box takes it.
	defer dynamic_layout_destroy(&made)
	for layer in group {
		recovered := dynamic_evaluated_layer_recover_ref(layer)
		if recovered == nil || recovered.layer_type != layer_type {
			return nil, mln_style.error_failedf(
				"a %s layer in a group of %s layers",
				mln_style.erased_layer_style_type_name(erased_evaluated_layer_style(layer)),
				style_type.info.name,
			)
		}
		append(&made.layers, support.arc_clone(recovered))
	}
	if len(made.layers) == 0 {
		return nil, nil
	}
	leader := made.layers[0]
	tile_layer := source_layer(parameters.tile_layers, leader.style.source_layer) or_return
	defer tile_layer_destroy(&tile_layer)
	bp := parameters.bucket_parameters
	zoom := f64(bp.tile_id.overscaled_z)
	filter_context := mln_style.Evaluation_Context {
		zoom         = zoom,
		canonical    = &bp.tile_id.canonical,
		world        = &bp.world,
		global_state = &bp.global_state.global_state_map if bp.global_state != nil else nil,
	}
	Passes_Env :: struct {
		filter:   ^mln_style.Filter,
		context_: ^mln_style.Evaluation_Context,
	}
	env := Passes_Env{&leader.style.filter, &filter_context}
	passes :: proc(feature: ^mln_style.Geometry_Tile_Feature, env: ^Passes_Env) -> bool {
		feature_context := env.context_^
		feature_context.feature = feature
		return mln_style.filter_evaluate(env.filter, &feature_context)
	}
	mask, selects := filter_groups_select(
		parameters.filter_groups,
		leader.style.source_layer,
		&tile_layer,
		env.filter,
		&filter_context,
		passes,
		&env,
	)
	if selects {
		defer selected_destroy(&mask)
		candidates := selected_candidates(&mask, tile_layer_len(&tile_layer))
		for i in selected_iter_next(&candidates) {
			if !tile_layer_is_dropped(&tile_layer, i) {
				append(&made.selected_features, i)
			}
		}
	} else {
		for i in 0 ..< tile_layer_len(&tile_layer) {
			if tile_layer_is_dropped(&tile_layer, i) {
				continue
			}
			feature, feature_err := tile_layer_feature(&tile_layer, i)
			if feature_err != nil {
				return nil, error_from_tile_error(feature_err)
			}
			defer tile_data_feature_destroy(&feature)
			// Each feature's evaluation gives its temp memory back.
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = allocator == context.temp_allocator)
			if passes(&feature.geometry_tile_feature, &env) {
				append(&made.selected_features, i)
			}
		}
	}
	if mln_style.dynamic_style_layer_type_lays_out_resources(style_type) {
		eval_params := mln_style.property_evaluation_parameters_make(zoom)
		defer mln_style.property_evaluation_parameters_destroy(&eval_params)
		eval_params.global_state = support.arc_clone(bp.global_state)
		eval_params.canonical = bp.tile_id.canonical
		record_layout_resources(
			leader,
			&tile_layer,
			made.selected_features[:],
			&eval_params,
			&filter_context,
			parameters.layer_resource_dependencies,
		) or_return
	}
	boxed := new_clone(made)
	made = {}
	return &boxed.erased_layout, nil
}

@(private = "file")
dynamic_layer_type_query_radius :: proc(
	self: ^Erased_Layer_Type,
	contents: ^Geometry_Contents,
	layer: ^Erased_Evaluated_Layer,
) -> f32 {
	layer_type := dynamic_layer_type_dynamic(self)
	evaluated := dynamic_evaluated_layer_recover_ref(layer)
	if evaluated == nil || evaluated.layer_type != layer_type {
		return 0.0
	}
	index, found := contents.result.layer_render_data.layers[evaluated.style.id]
	if !found {
		return 0.0
	}
	data, _ := find_laid_dynamic(contents, index, layer_type)
	geometry, laid := &data.(Dynamic_Tile_Data_Geometry)
	if !laid {
		return 0.0
	}
	return dynamic_layer_handler_query_radius(layer_type.handler, geometry.bucket, evaluated)
}

@(private = "file")
dynamic_layer_type_read_evaluated :: proc(
	self: ^Erased_Layer_Type,
	r: ^mln_wire.Reader,
) -> (
	layer: ^Erased_Evaluated_Layer,
	ok: bool,
) {
	layer_type := dynamic_layer_type_dynamic(self)
	style_type := layer_type.config.style
	erased := mln_wire.read(&mln_style.shared_layer_type, r) or_return
	paint: mln_style.Dynamic_Evaluated_Paint
	read: {
		// The reference that `erased` holds, which the values take.
		style := mln_style.dynamic_layer_style_recover_ref(erased)
		if style == nil {
			mln_wire.reader_fail(r, "evaluated values of a non-dynamic layer")
			break read
		}
		if style.layer_type != style_type {
			mln_wire.reader_fail(r, "evaluated values of another dynamic layer type")
			break read
		}
		paint = mln_style.dynamic_evaluated_paint_read(mln_style.Dynamic_Evaluated_Paint, r) or_break read
		if len(paint.values) != len(style_type.paint_properties[:]) {
			mln_wire.reader_fail(r, "dynamic evaluated paint count mismatch")
			break read
		}
		render_passes := passes_read(Passes, r) or_break read
		evaluated := dynamic_evaluated_layer_with_paint(style, paint, render_passes, support.arc_clone(layer_type))
		return &evaluated.erased_evaluated_layer, true
	}
	mln_style.dynamic_evaluated_paint_destroy(&paint)
	mln_style.erased_layer_style_release(erased)
	return nil, false
}

@(private = "file")
dynamic_layer_type_read_bucket :: proc(
	self: ^Erased_Layer_Type,
	r: ^mln_wire.Reader,
) -> (
	bucket: ^Erased_Bucket,
	ok: bool,
) {
	style_type := dynamic_layer_type_dynamic(self).config.style
	if style_type.info.source != .Geometry {
		mln_wire.reader_fail(r, "a bucket of a dynamic layer type without geometry")
		return nil, false
	}
	return erase(dynamic_bucket_read(r) or_return, &dynamic_bucket_type), true
}

@(private = "file")
dynamic_layer_type_dynamic :: proc(self: ^Erased_Layer_Type) -> ^Dynamic_Layer_Type {
	return container_of(self, Dynamic_Layer_Type, "erased_layer_type")
}

// Dynamic_Hosted (Render_Layer implementation)

// The draws a dynamic layer makes in a frame: the map's, which read the frame's
// shared targets, or a drape's, into the drape's draws of the layer. Borrowed:
// valid until the layer's draws are made.
@(private = "file")
Dynamic_Draws_For :: union #no_nil {
	// The map's draws.
	^Shared_Targets,
	Dynamic_Draws_For_Drape,
}

@(private = "file")
Dynamic_Draws_For_Drape :: struct {
	draws:   ^Draws,
	tile_id: ^Overscaled_Tile_ID,
}

// Engine-side host of a `Dynamic_Layer_Instance`, implementing `Render_Layer`.
//
// `dynamic_hosted_create` boxes one as the `^Render_Layer` it embeds; one made by
// value is freed with `dynamic_hosted_destroy` and must not move while its
// interface is in use.
@(private)
Dynamic_Hosted :: struct {
	render_layer:    Render_Layer,
	layer_type:      ^Dynamic_Layer_Type, // Strong.
	base:            Render_Layer_Base, // Owned.
	values:          Dynamic_Layer_Values, // Owned.
	// Each value is of the instance's own type.
	tiles:           Tile_Map(support.Erased), // Owned.
	picked:          [dynamic]Overscaled_Tile_ID, // Owned.
	draws:           Draws, // Owned.
	instance:        ^Dynamic_Layer_Instance, // Owned.
	paint_resources: Paint_Resources, // Owned.
	// The revision of `paint_resources` that the tiles' values were made
	// with.
	paint_revision:  [2]u64,
	// The last update's `Layer_Update_Parameters.retain_offscreen`, and the
	// `removals` of `layer_update_parameters_prune_offscreen`.
	retains:         bool,
	removals:        u64,
	// The version at which `base.image_dependencies` were collected, nil for none.
	// They are kept while it stays, so that an instance may keep that an image is
	// missing, and a cached drape may skip `prepare`, without an end to the
	// image's fetch.
	images_version:  Maybe(u64),
	// Added to the image store's version: it grows when the layer's style or paint
	// drops `base.image_dependencies`, so that the instance looks up its images
	// again.
	images_epoch:    u64,
	// What the layer's containers and its box come from.
	allocator:       runtime.Allocator,
}

// The render layer of the layer `style` of `layer_type`, before its values
// transition. Takes ownership of one strong reference to each. Returns memory
// from `allocator`; free it with `dynamic_hosted_destroy`.
@(private = "file")
dynamic_hosted_make :: proc(
	style: ^mln_style.Dynamic_Layer_Style,
	layer_type: ^Dynamic_Layer_Type,
	allocator := context.allocator,
) -> Dynamic_Hosted {
	context.allocator = allocator // the handler's
	base, values := dynamic_layer_values_make(style, support.arc_clone(layer_type))
	instance := dynamic_layer_handler_create_instance(layer_type.handler, &values)
	return {
		render_layer = {vtable = &dynamic_hosted_vtable},
		layer_type = layer_type,
		base = base,
		values = values,
		tiles = tile_map_default(support.Erased, support.erased_destroy),
		picked = make([dynamic]Overscaled_Tile_ID),
		draws = draws_default(),
		instance = instance,
		allocator = allocator,
	}
}

// Doesn't free the box of `dynamic_hosted_create`, which `render_layer_destroy`
// does.
@(private)
dynamic_hosted_destroy :: proc(self: ^Dynamic_Hosted) {
	support.arc_release(self.layer_type)
	render_layer_base_destroy(&self.base)
	dynamic_layer_values_destroy(&self.values)
	tile_map_destroy(&self.tiles, self.allocator)
	delete(self.picked)
	draws_destroy(&self.draws)
	support.destroy_with(self.instance, dynamic_layer_instance_destroy, self.allocator)
	paint_resources_destroy(&self.paint_resources)
	self^ = {}
}

// `dynamic_hosted_make`, boxed as a `Render_Layer` from `allocator`; free it with
// `render_layer_destroy`.
@(private = "file")
dynamic_hosted_create :: proc(
	style: ^mln_style.Dynamic_Layer_Style,
	layer_type: ^Dynamic_Layer_Type,
	allocator := context.allocator,
) -> ^Render_Layer {
	self := new_clone(dynamic_hosted_make(style, layer_type, allocator), allocator)
	return &self.render_layer
}

@(private = "file")
dynamic_hosted_use_projection_variant :: proc(self: ^Dynamic_Hosted, variant: mln_gfx.Projection_Variant) {
	if variant != self.base.projection_variant {
		self.base.projection_variant = variant
		dynamic_hosted_retire_draws(self)
	}
}

// Forgets the images that the layer asked for, for it to ask again.
@(private = "file")
dynamic_hosted_reset_images :: proc(self: ^Dynamic_Hosted) {
	if len(self.base.image_dependencies) != 0 {
		image_dependencies_clear(&self.base.image_dependencies)
		self.images_version = nil
		self.images_epoch += 1
	}
}

@(private = "file")
dynamic_hosted_retire_draws :: proc(self: ^Dynamic_Hosted) {
	tile_map_retire(&self.tiles)
	draws_clear(&self.draws)
}

@(private = "file")
dynamic_hosted_ready_tiles :: proc(
	self: ^Dynamic_Hosted,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	frame: ^Layer_Frame,
	tiles: []Dynamic_Frame_Tile,
) {
	// The value of a tile that the instance doesn't keep, which the engine
	// retires.
	drops :: proc(self: ^Dynamic_Hosted, value: ^Maybe(support.Erased)) -> bool {
		held, ok := value.?
		return ok && !dynamic_layer_instance_keeps(self.instance, &self.values, support.erased_lend(held))
	}
	// A tile's value may hold what the layer made of its layer-level
	// resources, which the tile makes again once they change.
	if revision := paint_resources_revision(&self.paint_resources); revision != self.paint_revision {
		self.paint_revision = revision
		tile_map_retire(&self.tiles)
	}
	if !dynamic_layer_type_has_tiles(self.layer_type) {
		it := tile_map_entries(&self.tiles)
		for _, listed in tile_map_entries_next(&it) {
			entry := listed
			if drops(self, entry.value) {
				tile_entry_retire(&entry)
			}
		}
		return
	}
	for &tile in tiles {
		entry := tile_map_entry(&self.tiles, dynamic_frame_tile_id(&tile)) or_continue
		tile_entry_show(&entry, dynamic_frame_tile_made_from(&tile))
		if drops(self, entry.value) {
			tile_entry_retire(&entry)
		}
		if entry.value^ == nil && dynamic_tile_data_is_some(&tile.data) {
			tile_entry_take_changes(&entry)
			previous := tile_entry_take_previous(&entry)
			cx := Dynamic_Tile_Cx {
				base = &self.base,
				values = &self.values,
				res = {gpu = gpu, context_ = context_},
				frame = frame,
				paint_resources = &self.paint_resources,
			}
			made := dynamic_layer_instance_tile(self.instance, &cx, &tile, previous.? or_else {})
			if made.ptr != nil {
				entry.value^ = made
			}
		}
	}
}

@(private = "file")
dynamic_hosted_draw :: proc(
	self: ^Dynamic_Hosted,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	tiles: []Dynamic_Frame_Tile,
	occluders: []Unwrapped_Tile_ID,
	into: Dynamic_Draws_For,
	images: ^Image_Store,
) {
	targets, is_map := into.(^Shared_Targets)
	drape, _ := into.(Dynamic_Draws_For_Drape)
	draws := &self.draws if is_map else drape.draws
	if self.values.evaluated.render_passes == {} {
		draws_begin(draws)
		return
	}
	frame := paint_parameters_frame(parameters)
	defer layer_frame_destroy(&frame)
	dynamic_hosted_ready_tiles(self, gpu, parameters.context_, &frame, tiles)
	images_version := images.images_version + self.images_epoch
	if self.images_version != images_version {
		image_dependencies_clear(&self.base.image_dependencies)
		self.images_version = images_version
	}
	picked := self.picked[:] if is_map else slice.from_ptr(drape.tile_id, 1)
	draws_begin(draws)
	cx := Dynamic_Prepare_Cx {
		base = &self.base,
		values = &self.values,
		tiles = &self.tiles,
		picked = picked,
		res = {gpu = gpu, context_ = parameters.context_},
		frame = &frame,
		images = images,
		targets = targets,
		paint_resources = &self.paint_resources,
		style_image_version = images_version,
	}
	dynamic_layer_instance_prepare(self.instance, &cx, tiles, draws)
	draw_tiles := make([dynamic]Unwrapped_Tile_ID, 0, len(tiles), context.temp_allocator)
	for &tile in tiles {
		if !tile.tile.shadow_only {
			append(&draw_tiles, overscaled_tile_id_to_unwrapped(dynamic_frame_tile_draw_id(&tile)))
		}
	}
	finish_layer_draws(draws, gpu, parameters, draw_tiles[:], occluders)
}

@(private = "file")
dynamic_hosted_lend_commands :: proc(
	instance: ^Dynamic_Layer_Instance,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	at: Lend_At,
) {
	Lend_Env :: struct {
		instance: ^Dynamic_Layer_Instance,
		at:       Lend_At,
	}
	env := Lend_Env{instance, at}
	lend_layer_commands(gpu, parameters, at, proc(lent: Lent, env: ^Lend_Env) {
			dynamic_layer_instance_lend(env.instance, env.at, lent)
		}, &env)
}

// Callers use the `render_layer_*` dispatch procs. A slot that is nil takes the
// dispatch proc's default.
@(private = "file", rodata)
dynamic_hosted_vtable := Render_Layer_VTable {
	base = dynamic_hosted_base,
	tile_order = dynamic_hosted_tile_order,
	renders_source = dynamic_hosted_renders_source,
	restyle = dynamic_hosted_restyle,
	transition = dynamic_hosted_transition,
	evaluate = dynamic_hosted_evaluate,
	has_transition = dynamic_hosted_has_transition,
	has_crossfade = dynamic_hosted_has_crossfade,
	update = dynamic_hosted_update,
	update_draws = dynamic_hosted_update_draws,
	terrain = dynamic_hosted_terrain,
	geometry = dynamic_hosted_geometry,
	routes = dynamic_hosted_routes,
	set_route = dynamic_hosted_set_route,
	is_routed = dynamic_hosted_is_routed,
	lends_in_pass = dynamic_hosted_lends_in_pass,
	surface_shading = dynamic_hosted_surface_shading,
	found = dynamic_hosted_found,
	update_drape_draws = dynamic_hosted_update_drape_draws,
	mark_changed = dynamic_hosted_mark_changed,
	handle_wrap_jump = dynamic_hosted_handle_wrap_jump,
	update_paint_resources = dynamic_hosted_update_paint_resources,
	paint_resources_revision = dynamic_hosted_paint_resources_revision,
	set_renderable = dynamic_hosted_set_renderable,
	remove_all_draws = dynamic_hosted_remove_all_draws,
	remove_frame_draws = dynamic_hosted_remove_frame_draws,
	clear_offscreen = dynamic_hosted_clear_offscreen,
	main_group = dynamic_hosted_main_group,
	frame_draws = dynamic_hosted_frame_draws,
	draw_groups = dynamic_hosted_draw_groups,
	shadow_group = dynamic_hosted_shadow_group,
	upload = dynamic_hosted_upload,
	render_shadows = dynamic_hosted_render_shadows,
	render = dynamic_hosted_render,
	before_passes = dynamic_hosted_before_passes,
	hit = dynamic_hosted_hit,
	hit_frame = dynamic_hosted_hit_frame,
	destroy = proc(self: ^Render_Layer) {
		hosted := container_of(self, Dynamic_Hosted, "render_layer")
		allocator := hosted.allocator
		dynamic_hosted_destroy(hosted)
		free(hosted, allocator)
	},
}

// The `Dynamic_Hosted` whose interface `self` is. Borrowed: valid while `self`
// lives.
@(private = "file")
dynamic_hosted_self :: proc(self: ^Render_Layer) -> ^Dynamic_Hosted {
	return container_of(self, Dynamic_Hosted, "render_layer")
}

// The placement participant of the layer's type among `placements`, or nil.
// Borrowed: valid while `placements` lives.
@(private = "file")
dynamic_hosted_placement :: proc(self: ^Dynamic_Hosted, placements: ^Placements) -> ^Dynamic_Placement {
	style_type := self.layer_type.config.style
	participant := placements_get_by_layer_type(placements, style_type.info.name)
	placement, _ := &participant.(Dynamic_Placement)
	return placement
}

// What `item`, a tile of `source_tiles` that the layer's update found, holds for
// the layer; `Dynamic_Tile_Data_None` for nothing.
@(private = "file")
dynamic_hosted_found_data :: proc(
	self: ^Dynamic_Hosted,
	source_tiles: Frame_Source_Tiles,
	item: ^Found_Tile,
) -> Dynamic_Tile_Data {
	content, has_content := frame_source_tiles_content(source_tiles, item.tile).?
	place, has_place := item.view.?
	if !has_content || !has_place {
		return Dynamic_Tile_Data_None{}
	}
	data, _ := dynamic_tile_data_at(content, place, self.layer_type)
	return data
}

// The placement of the items of `data`'s bucket in the world copy `wrap`, by
// the type's participant `placement` (nil for none); not ok for data without a
// bucket or that the participant keeps no state of.
@(private = "file")
placement_state :: proc(
	data: ^Dynamic_Tile_Data,
	placement: ^Dynamic_Placement,
	wrap: i16,
) -> (
	version: u64,
	states: []Dynamic_Placement_State,
	ok: bool,
) {
	geometry := (&data.(Dynamic_Tile_Data_Geometry)) or_return
	if placement == nil {
		return
	}
	return dynamic_placement_bucket_state(placement, geometry.bucket_id, wrap)
}

@(private = "file")
dynamic_hosted_base :: proc(self: ^Render_Layer) -> ^Render_Layer_Base {
	return &dynamic_hosted_self(self).base
}

@(private = "file")
dynamic_hosted_tile_order :: proc(self: ^Render_Layer) -> Tile_Order {
	return dynamic_hosted_self(self).layer_type.config.tile_order
}

@(private = "file")
dynamic_hosted_renders_source :: proc(self: ^Render_Layer) -> bool {
	return !dynamic_hosted_self(self).layer_type.config.data_only
}

@(private = "file")
dynamic_hosted_restyle :: proc(
	self: ^Render_Layer,
	parameters: ^mln_style.Transition_Parameters,
	style: ^mln_style.Erased_Layer_Style,
) {
	hosted := dynamic_hosted_self(self)
	dynamic_hosted_retire_draws(hosted)
	dynamic_hosted_reset_images(hosted)
	if recovered := mln_style.dynamic_layer_style_recover(style); recovered != nil {
		if recovered.layer_type == hosted.layer_type.config.style {
			support.arc_release(hosted.values.style)
			hosted.values.style = recovered
			previous := hosted.base.style
			hosted.base.style = mln_style.erased_layer_style_retain(style)
			mln_style.erased_layer_style_release(previous)
		} else {
			support.arc_release(recovered)
		}
	}
	dynamic_hosted_transition(self, parameters)
}

@(private = "file")
dynamic_hosted_transition :: proc(self: ^Render_Layer, parameters: ^mln_style.Transition_Parameters) {
	hosted := dynamic_hosted_self(self)
	prior := hosted.values.transitioning
	hosted.values.transitioning = {}
	hosted.values.transitioning = mln_style.dynamic_layer_style_transitioned_paint(
		hosted.values.style,
		parameters,
		prior,
	)
	hosted.base.style_dependencies = dynamic_layer_values_dependencies(&hosted.values)
}

@(private = "file")
dynamic_hosted_evaluate :: proc(self: ^Render_Layer, parameters: ^mln_style.Property_Evaluation_Parameters) {
	hosted := dynamic_hosted_self(self)
	evaluated := dynamic_layer_values_evaluate(&hosted.values, parameters)
	cx := Dynamic_Evaluate_Cx {
		values     = &hosted.values,
		parameters = parameters,
		evaluated  = evaluated,
	}
	evaluation := dynamic_layer_instance_evaluate(hosted.instance, &cx)
	if len(hosted.base.image_dependencies) != 0 &&
	   !mln_style.dynamic_evaluated_paint_equal(&evaluated.paint, &hosted.values.evaluated.paint) {
		dynamic_hosted_reset_images(hosted)
	}
	hosted.base.passes = evaluation_passes(evaluation)
	hosted.base.evaluation = evaluation
	layer_values_set_evaluated(&hosted.values, &hosted.base, evaluated)
}

@(private = "file")
dynamic_hosted_has_transition :: proc(self: ^Render_Layer) -> bool {
	return mln_style.dynamic_transitioning_paint_has_transition(&dynamic_hosted_self(self).values.transitioning)
}

@(private = "file")
dynamic_hosted_has_crossfade :: proc(self: ^Render_Layer) -> bool {
	return false
}

@(private = "file")
dynamic_hosted_update :: proc(self: ^Render_Layer, parameters: ^Layer_Update_Parameters) {
	hosted := dynamic_hosted_self(self)
	layer_type, base := hosted.layer_type, &hosted.base
	base.elevation_bounds = {0.0, 0.0}
	cx := Dynamic_Update_Cx {
		values           = &hosted.values,
		parameters       = parameters,
		picked           = &hosted.picked,
		picks_tiles      = layer_type.config.picks_tiles,
		elevation_bounds = &base.elevation_bounds,
	}
	hosted.retains = parameters.retain_offscreen
	if !dynamic_layer_type_has_tiles(layer_type) {
		if !hosted.retains {
			tile_map_clear_offscreen(&hosted.tiles)
		}
		dynamic_layer_instance_update(hosted.instance, &cx, nil)
		return
	}
	start := len(parameters.found)
	placement := dynamic_hosted_placement(hosted, parameters.placements)
	frame_tiles := make([dynamic]Dynamic_Frame_Tile, context.temp_allocator)
	tile_order, casters := layer_type.config.tile_order, base.evaluation.casts_shadow
	if source_tiles, order, ok := layer_update_parameters_tiles(parameters, tile_order, casters); ok {
		layer_id := mln_style.erased_layer_style_base(base.style).id
		reserve(&frame_tiles, len(order))
		for index in order {
			tile := frame_source_tiles_tile(source_tiles, index)
			if tile == nil {
				continue
			}
			data: Dynamic_Tile_Data
			view: Maybe(View_Place)
			if content, has_content := frame_source_tiles_content(source_tiles, index).?; has_content {
				if found_data, place, found := find_dynamic_tile_data(content, layer_id, layer_type); found {
					data, view = found_data, place
				}
			}
			placement_version, placement_states, _ := placement_state(&data, placement, tile.id.wrap)
			base.passes |= dynamic_tile_data_render_passes(&data)
			append(
				&frame_tiles,
				Dynamic_Frame_Tile {
					tile = tile,
					wrap = tile.id.wrap,
					data = data,
					placement_version = placement_version,
					placement_states = placement_states,
				},
			)
			append(parameters.found, Found_Tile{tile = index, view = view})
		}
	}
	render_layer_base_set_found(base, {start, len(parameters.found)})
	dynamic_layer_instance_update(hosted.instance, &cx, frame_tiles[:])
	ids := make([dynamic]Overscaled_Tile_ID, 0, len(frame_tiles), context.temp_allocator)
	for &tile in frame_tiles {
		append(&ids, dynamic_frame_tile_id(&tile))
	}
	tile_map_set_tiles(&hosted.tiles, ids[:], hosted.retains)
	layer_update_parameters_prune_offscreen(parameters, &hosted.tiles, &hosted.removals)
}

@(private = "file")
dynamic_hosted_update_draws :: proc(
	self: ^Render_Layer,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	source: Maybe(Frame_Source_Tiles),
	targets: ^Shared_Targets,
	stores: Frame_Stores,
) {
	hosted := dynamic_hosted_self(self)
	config := &hosted.layer_type.config
	stands := on_terrain_stands(config.terrain) && parameters.ground != nil
	dynamic_hosted_use_projection_variant(
		hosted,
		mln_gfx.projection_variant_make(view_is_globe(&parameters.transform_params.view), stands),
	)
	if !dynamic_layer_type_has_tiles(hosted.layer_type) {
		if config.picks_tiles {
			tile_map_set_tiles(&hosted.tiles, hosted.picked[:], hosted.retains)
		}
		if config.picks_tiles && tile_map_is_empty(&hosted.tiles) {
			dynamic_hosted_remove_frame_draws(self)
		} else {
			dynamic_hosted_draw(hosted, gpu, parameters, nil, nil, targets, stores.images)
		}
		return
	}
	found_range := hosted.base.found
	placement := dynamic_hosted_placement(hosted, stores.placements)
	source_tiles, ok := source.?
	found := frame_source_tiles_found(source_tiles, found_range) if ok else nil
	if len(found) == 0 {
		dynamic_hosted_remove_frame_draws(self)
		return
	}
	tiles := make([dynamic]Dynamic_Frame_Tile, 0, len(found), context.temp_allocator)
	for &item in found {
		render_tile := frame_source_tiles_tile(source_tiles, item.tile)
		if render_tile == nil {
			continue
		}
		data := dynamic_hosted_found_data(hosted, source_tiles, &item)
		placement_version, placement_states, _ := placement_state(&data, placement, render_tile.id.wrap)
		append(
			&tiles,
			Dynamic_Frame_Tile {
				tile = render_tile,
				wrap = render_tile.id.wrap,
				data = data,
				placement_version = placement_version,
				placement_states = placement_states,
			},
		)
	}
	dynamic_hosted_draw(hosted, gpu, parameters, tiles[:], source_tiles.occluders, targets, stores.images)
}

@(private = "file")
dynamic_hosted_terrain :: proc(self: ^Render_Layer) -> On_Terrain {
	return dynamic_hosted_self(self).layer_type.config.terrain
}

@(private = "file")
dynamic_hosted_geometry :: proc(self: ^Render_Layer) -> Scene_Geometry {
	return .Volume if dynamic_hosted_self(self).layer_type.config.volume else .Planar
}

@(private = "file")
dynamic_hosted_routes :: proc(self: ^Render_Layer) -> bool {
	return !dynamic_hosted_self(self).layer_type.config.volume
}

@(private = "file")
dynamic_hosted_set_route :: proc(self: ^Render_Layer, route: Maybe(int)) {
	dynamic_hosted_self(self).base.route = route
}

@(private = "file")
dynamic_hosted_is_routed :: proc(self: ^Render_Layer) -> bool {
	return dynamic_hosted_self(self).base.route != nil
}

@(private = "file")
dynamic_hosted_lends_in_pass :: proc(self: ^Render_Layer) -> bool {
	hosted := dynamic_hosted_self(self)
	return hosted.base.is_renderable && hosted.draws.lends[.Pass]
}

@(private = "file")
dynamic_hosted_surface_shading :: proc(self: ^Render_Layer, frame: ^Layer_Frame) -> ^Surface_Shading {
	hosted := dynamic_hosted_self(self)
	return dynamic_layer_instance_surface_shading(hosted.instance, &hosted.values, frame)
}

@(private = "file")
dynamic_hosted_found :: proc(self: ^Render_Layer) -> Maybe(support.Range(int)) {
	hosted := dynamic_hosted_self(self)
	if !dynamic_layer_type_has_tiles(hosted.layer_type) {
		return nil
	}
	return hosted.base.found
}

@(private = "file")
dynamic_hosted_update_drape_draws :: proc(
	self: ^Render_Layer,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	source: Maybe(Frame_Source_Tiles),
	drape: Drape_Tile,
	draws: ^Draws,
) {
	hosted := dynamic_hosted_self(self)
	drape := drape
	config := &hosted.layer_type.config
	assert(on_terrain_drapes(config.terrain), "a dynamic layer that doesn't drape in a drape")
	if !on_terrain_drapes(config.terrain) {
		return
	}
	into := Dynamic_Draws_For_Drape {
		draws   = draws,
		tile_id = &drape.tile,
	}
	dynamic_hosted_use_projection_variant(hosted, .Mercator)
	if !dynamic_layer_type_has_tiles(hosted.layer_type) {
		if config.picks_tiles {
			tile_map_set_tiles(&hosted.tiles, drape.tiles)
		}
		dynamic_hosted_draw(hosted, gpu, parameters, nil, nil, into, drape.stores.images)
		return
	}
	placement := dynamic_hosted_placement(hosted, drape.stores.placements)
	tiles := make([dynamic]Dynamic_Frame_Tile, context.temp_allocator)
	occluders := make([dynamic]Unwrapped_Tile_ID, context.temp_allocator)
	if source_tiles, ok := source.?; ok {
		drape_id := overscaled_tile_id_to_unwrapped(drape.tile)
		found := frame_source_tiles_found(source_tiles, hosted.base.found)
		overlaps_ := frame_source_tiles_overlaps(source_tiles, found, drape_id, drape.globe)
		for item, render_tile, wrap in frame_source_tiles_overlaps_next(&overlaps_) {
			data := dynamic_hosted_found_data(hosted, source_tiles, item)
			placement_version, placement_states, placed := placement_state(&data, placement, wrap)
			if !placed {
				placement_version, placement_states, _ = placement_state(&data, placement, render_tile.id.wrap)
			}
			append(
				&tiles,
				Dynamic_Frame_Tile {
					tile = render_tile,
					wrap = wrap,
					data = data,
					placement_version = placement_version,
					placement_states = placement_states,
				},
			)
		}
		it := frame_source_tiles_overlapping_occluders(source_tiles, drape_id, drape.globe)
		for occluder in frame_source_tiles_overlapping_occluders_next(&it) {
			append(&occluders, occluder)
		}
	}
	if len(tiles) == 0 {
		draws_clear(draws)
	} else {
		dynamic_hosted_draw(hosted, gpu, parameters, tiles[:], occluders[:], into, drape.stores.images)
	}
}

@(private = "file")
dynamic_hosted_mark_changed :: proc(self: ^Render_Layer, changed: ^Changed_Buckets) {
	tile_map_mark_changed(&dynamic_hosted_self(self).tiles, changed)
}

@(private = "file")
dynamic_hosted_handle_wrap_jump :: proc(self: ^Render_Layer, wrap_delta: i16) {
	tile_map_shift_wraps(&dynamic_hosted_self(self).tiles, wrap_delta)
}

@(private = "file")
dynamic_hosted_update_paint_resources :: proc(
	self: ^Render_Layer,
	drawn, retry_failed: bool,
	hold: support.Closure(
		proc(env: rawptr, layer_type: ^Dynamic_Layer_Type, resources: []Draw_Resource_Ref) -> Held_Resources,
	),
) -> bool {
	hosted := dynamic_hosted_self(self)
	if !drawn {
		paint_resources_clear(&hosted.paint_resources)
		return true
	}
	style_type := hosted.layer_type.config.style
	wanted := make([dynamic]Paint_Resources_Update_Paint_Wanted)
	for &desc, slot in style_type.paint_properties[:] {
		spec := desc.resource.? or_continue
		value := mln_style.dynamic_evaluated_paint_get(&hosted.values.evaluated.paint, slot)
		if value == nil {
			continue
		}
		url := mln_style.dynamic_evaluated_uniform_str(value) or_continue
		if len(url) == 0 {
			continue
		}
		slot_ := support.try_int_cast(u32, slot) or_continue
		append(
			&wanted,
			Paint_Resources_Update_Paint_Wanted {
				slot = slot_,
				ref = {kind = spec.kind, url = strings.clone(url), origin = .Style},
			},
		)
	}
	Hold_Env :: struct {
		layer_type: ^Dynamic_Layer_Type,
		hold:       support.Closure(
			proc(env: rawptr, layer_type: ^Dynamic_Layer_Type, resources: []Draw_Resource_Ref) -> Held_Resources,
		),
	}
	env := Hold_Env{hosted.layer_type, hold}
	paint_resources_update_paint(
		&hosted.paint_resources,
		wanted,
		retry_failed,
		proc(refs: []Draw_Resource_Ref, env: ^Hold_Env) -> Held_Resources {
			return env.hold.call(env.hold.env, env.layer_type, refs)
		},
		&env,
	)
	return paint_resources_paint_settled(&hosted.paint_resources)
}

@(private = "file")
dynamic_hosted_paint_resources_revision :: proc(self: ^Render_Layer) -> [2]u64 {
	return paint_resources_revision(&dynamic_hosted_self(self).paint_resources)
}

@(private = "file")
dynamic_hosted_set_renderable :: proc(self: ^Render_Layer, renderable: bool) {
	hosted := dynamic_hosted_self(self)
	hosted.base.is_renderable = renderable
	if !renderable {
		tile_map_clear_tiles(&hosted.tiles)
		draws_clear(&hosted.draws)
	}
}

@(private = "file")
dynamic_hosted_remove_all_draws :: proc(self: ^Render_Layer) {
	hosted := dynamic_hosted_self(self)
	tile_map_clear(&hosted.tiles)
	draws_clear(&hosted.draws)
}

@(private = "file")
dynamic_hosted_remove_frame_draws :: proc(self: ^Render_Layer) {
	draws_clear(&dynamic_hosted_self(self).draws)
}

@(private = "file")
dynamic_hosted_clear_offscreen :: proc(self: ^Render_Layer) {
	hosted := dynamic_hosted_self(self)
	tile_map_clear_offscreen(&hosted.tiles)
	draws_sweep_bindings(&hosted.draws)
}

@(private = "file")
dynamic_hosted_main_group :: proc(self: ^Render_Layer) -> ^Group {
	return &dynamic_hosted_self(self).draws.main
}

@(private = "file")
dynamic_hosted_frame_draws :: proc(self: ^Render_Layer) -> ^Draws {
	hosted := dynamic_hosted_self(self)
	return &hosted.draws if hosted.base.is_renderable else nil
}

@(private = "file")
dynamic_hosted_draw_groups :: proc(self: ^Render_Layer) -> []Group {
	hosted := dynamic_hosted_self(self)
	return draws_groups(&hosted.draws) if hosted.base.is_renderable else nil
}

@(private = "file")
dynamic_hosted_shadow_group :: proc(self: ^Render_Layer) -> ^Group {
	hosted := dynamic_hosted_self(self)
	return draws_shadow_group(&hosted.draws) if hosted.base.is_renderable else nil
}

@(private = "file")
dynamic_hosted_upload :: proc(
	self: ^Render_Layer,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	clip_depth: Maybe(Clip_Layer_Depth),
) {
	hosted := dynamic_hosted_self(self)
	if hosted.base.is_renderable {
		draws_upload(&hosted.draws, gpu, context_, clip_depth)
	}
}

@(private = "file")
dynamic_hosted_render_shadows :: proc(
	self: ^Render_Layer,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	cascade: Shadow_Cascade,
) {
	hosted := dynamic_hosted_self(self)
	if hosted.base.is_renderable {
		draws_render_shadows(&hosted.draws, gpu, parameters, cascade)
	}
}

@(private = "file")
dynamic_hosted_render :: proc(
	self: ^Render_Layer,
	gpu: ^mln_gfx.Gpu,
	parameters: ^Paint_Parameters,
	order: Draw_Order,
	routed: bool,
) {
	hosted := dynamic_hosted_self(self)
	base, draws := &hosted.base, &hosted.draws
	if !base.is_renderable {
		return
	}
	if (base.route != nil) != routed {
		draws_skip(draws, parameters, order)
		return
	}
	if draws_render_main(draws, gpu, parameters) {
		if draws.lends[.Pass] && parameters.pass_state.pass == .Translucent {
			dynamic_hosted_lend_commands(hosted.instance, gpu, parameters, .Pass)
		}
		draw_order_step(order, parameters)
	}
}

@(private = "file")
dynamic_hosted_before_passes :: proc(self: ^Render_Layer, gpu: ^mln_gfx.Gpu, parameters: ^Paint_Parameters) {
	hosted := dynamic_hosted_self(self)
	if !hosted.base.is_renderable {
		return
	}
	draws_render_targets(&hosted.draws, gpu, parameters)
	if hosted.draws.lends[.Before_Passes] {
		dynamic_hosted_lend_commands(hosted.instance, gpu, parameters, .Before_Passes)
	}
}

@(private = "file")
dynamic_hosted_hit :: proc(
	self: ^Render_Layer,
	region: ^Query_Region,
	feature: ^mln_style.Geometry_Tile_Feature,
	geometry: ^mln_style.Tile_Feature_Geometry_Collection,
	feature_state: ^mln_style.Feature_State,
) -> Hit {
	hosted := dynamic_hosted_self(self)
	return dynamic_layer_instance_hit(hosted.instance, &hosted.values, region, feature, geometry, feature_state)
}

@(private = "file")
dynamic_hosted_hit_frame :: proc(
	self: ^Render_Layer,
	view: ^View,
	geometry: []Screen_Coordinate,
	ground: ^Terrain_Elevation,
	hits: ^[dynamic]Tile_Feature,
) {
	context.allocator = dynamic_hosted_self(self).allocator // the instance's
	hosted := dynamic_hosted_self(self)
	if !hosted.base.is_renderable {
		return
	}
	_, flat := hosted.layer_type.config.terrain.(On_Terrain_Flat)
	query := Dynamic_Frame_Query {
		values   = &hosted.values,
		view     = view,
		geometry = geometry,
		ground   = nil if flat else ground,
	}
	dynamic_layer_instance_hit_frame(hosted.instance, &query, hits)
}
