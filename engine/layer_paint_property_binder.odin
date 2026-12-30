package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:mem"
import "core:slice"
import "core:strings"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// The binders of a layer's data-driven paint properties, which write each
// feature's values into the vertices its draws read: `Paint_Property_Binder(T)`
// for a constant, source or composite function, and
// `Cross_Faded_Paint_Property_Binder(T)` for the cross-faded (pattern) ones. A
// struct marked `derive(PaintPropertyBinders(..))`, for which tools/derive_gen
// writes the procs, declares a layer type's set of them.
//
// The binders write into the bucket's `Interleaved_Vertex_Buffer`, which is
// passed in, in the vertices' in-memory layout (native-endian floats and
// u16s), so the buffer is the GPU vertex data as it uploads.

// The vertices of a feature, from `start` up to `end`. Its section comes from
// the allocator of the `Feature_Vertex_Ranges` that holds it.
// derive(Wire)
@(private)
Feature_Vertex_Range :: struct {
	// A formatted section's overrides, which also apply when feature state
	// changes.
	section:       ^mln_style.Expression_Value `wire:"with=optional_section"`, // Owned; may be nil.
	feature_index: int,
	start:         int,
	end:           int,
}

// The vertex ranges of each feature, by id, of a binder whose values depend
// on feature state. A layout adds features in tile order, not id order. It
// is written in id order, so that a bucket always encodes to the same bytes.
//
// Its ranges and their ids come from one allocator, which
// `feature_vertex_ranges_destroy` takes.
// derive(Wire)
@(private)
Feature_Vertex_Ranges :: struct {
	canonical: mln_style.Canonical_Tile_ID,
	world:     mln_style.World_Mapping, // Owned.
	ranges:    map[string][dynamic]Feature_Vertex_Range `wire:"with=feature_vertex_ranges_ranges"`, // Owned keys and values.
}

// Returns memory from `allocator`; free it with
// `feature_vertex_ranges_destroy`.
@(private, require_results)
feature_vertex_ranges_clone :: proc(
	self: ^Feature_Vertex_Ranges,
	allocator := context.allocator,
) -> Feature_Vertex_Ranges {
	clone := Feature_Vertex_Ranges {
		canonical = self.canonical,
		world     = mln_style.world_mapping_clone(&self.world),
		ranges    = make(map[string][dynamic]Feature_Vertex_Range, map_slots(len(self.ranges)), allocator),
	}
	for id, positions in self.ranges {
		copied := slice.clone_to_dynamic(positions[:], allocator)
		for &position in copied {
			position.section = optional_section_clone(position.section, allocator)
		}
		clone.ranges[strings.clone(id, allocator)] = copied
	}
	return clone
}

// The ranges and their ids came from `allocator`. Nil is allowed.
@(private)
feature_vertex_ranges_destroy :: proc(self: ^Feature_Vertex_Ranges, allocator := context.allocator) {
	if self == nil {
		return
	}
	mln_style.world_mapping_destroy(&self.world)
	for id, positions in self.ranges {
		delete(id, allocator)
		feature_vertex_positions_destroy(positions, allocator)
	}
	delete(self.ranges)
	self^ = {}
}

// Frees `positions`, and their sections, which came from `allocator`.
@(private = "file")
feature_vertex_positions_destroy :: proc(positions: [dynamic]Feature_Vertex_Range, allocator := context.allocator) {
	for position in positions {
		optional_section_destroy(position.section, allocator)
	}
	delete(positions)
}

// A copy of a range's `section`, in a new box from `allocator`. Nil is allowed.
@(private = "file")
optional_section_clone :: proc(
	self: ^mln_style.Expression_Value,
	allocator := context.allocator,
) -> ^mln_style.Expression_Value {
	return new_clone(mln_style.expression_value_clone(self, allocator), allocator) if self != nil else nil
}

// Destroys a range's `section`, whose value and box came from `allocator`. Nil is
// allowed.
@(private = "file")
optional_section_destroy :: proc(self: ^mln_style.Expression_Value, allocator := context.allocator) {
	if self != nil {
		mln_style.expression_value_destroy(self, allocator)
		free(self, allocator)
	}
}

// Writes a range's `section`: 0 for nil, else 1 and the value. The tag
// `wire:"with=optional_section"` names this proc and the next.
@(private)
optional_section_write :: proc(self: ^^mln_style.Expression_Value, w: ^mln_wire.Writer) {
	if self^ != nil {
		mln_wire.writer_push(w, 1)
		mln_style.expression_value_write(self^, w)
	} else {
		mln_wire.writer_push(w, 0)
	}
}

// Reads what `optional_section_write` wrote, into a box from
// `context.allocator`, or nil.
@(private)
optional_section_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	^mln_style.Expression_Value {
	switch mln_wire.reader_byte(r) or_return {
	case 0:
		return nil, true
	case 1:
		section := mln_style.expression_value_read(mln_style.Expression_Value, r) or_return
		return new_clone(section), true
	case:
		mln_wire.reader_fail(r, "invalid option")
	}
	return nil, false
}

// The section to keep of `section`, or nil for one that overrides nothing.
// Returns memory from `allocator`; free it with `optional_section_destroy`.
@(private = "file")
kept_section :: proc(
	section: ^mln_style.Expression_Value,
	allocator := context.allocator,
) -> ^mln_style.Expression_Value {
	return optional_section_clone(section, allocator) if section_overrides(section) else nil
}

// Whether `section` overrides anything. Nil is allowed.
@(private = "file")
section_overrides :: proc(section: ^mln_style.Expression_Value) -> bool {
	if section == nil {
		return false
	}
	#partial switch options in section {
	case mln_style.Expression_Value_Null:
		return false
	case ^mln_style.Object_Type:
		return mln_style.sorted_map_len(options) != 0
	}
	return true
}

// Records the vertices from `start` to `cx.length` of `cx.feature`, to evaluate
// again when its state changes, with the coordinate system that takes. A binder
// that never reads feature state needs neither.
//
// `map_` is the binder's `feature_map`, nil until this boxes one in memory from
// `allocator` for the first feature.
@(private = "file")
feature_vertex_ranges_record :: proc(
	map_: ^^Feature_Vertex_Ranges,
	cx: ^Populate_Context,
	start: int,
	allocator := context.allocator,
) {
	feature_id := mln_style.geometry_tile_feature_id(cx.feature, context.temp_allocator)
	id, ok := feature_id_to_string(&feature_id, context.temp_allocator)
	if !ok {
		return
	}
	if map_^ == nil {
		map_^ = new_clone(
			Feature_Vertex_Ranges {
				canonical = cx.canonical^,
				world = mln_style.world_mapping_clone(cx.world),
				ranges = make(map[string][dynamic]Feature_Vertex_Range, allocator),
			},
			allocator,
		)
	}
	positions, found := &map_^.ranges[id]
	if !found {
		id = strings.clone(id, allocator)
		map_^.ranges[id] = make([dynamic]Feature_Vertex_Range, allocator)
		positions = &map_^.ranges[id]
	}
	append(
		positions,
		Feature_Vertex_Range {
			section = kept_section(cx.formatted_section, allocator),
			feature_index = cx.index,
			start = start,
			end = cx.length,
		},
	)
}

// Writes the entries of `Feature_Vertex_Ranges.ranges` in id order, as
// `mln_wire.sorted_map_write` does, whose group of procs doesn't list this
// package's.
@(private)
feature_vertex_ranges_ranges_write :: proc(self: ^map[string][dynamic]Feature_Vertex_Range, w: ^mln_wire.Writer) {
	Entry :: struct {
		id:        string,
		positions: [dynamic]Feature_Vertex_Range,
	}
	entries := make([dynamic]Entry, 0, len(self), context.temp_allocator)
	for id, positions in self {
		append(&entries, Entry{id, positions})
	}
	support.sort_unstable_by(entries[:], proc(a, b: Entry) -> bool {return a.id < b.id})
	count := len(entries)
	mln_wire.int_write(&count, w)
	for &entry in entries {
		mln_wire.string_write(&entry.id, w)
		len_ := len(entry.positions)
		mln_wire.int_write(&len_, w)
		for &position in entry.positions {
			feature_vertex_range_write(&position, w)
		}
	}
}

// Reads the ranges of one feature, into memory from `context.allocator`.
@(private = "file")
feature_vertex_positions_read :: proc(r: ^mln_wire.Reader) -> (positions: [dynamic]Feature_Vertex_Range, ok: bool) {
	len_ := mln_wire.reader_length(r) or_return
	ranges := make([dynamic]Feature_Vertex_Range, 0, len_)
	defer if !ok {
		feature_vertex_positions_destroy(ranges)
	}
	for _ in 0 ..< len_ {
		append(&ranges, feature_vertex_range_read(Feature_Vertex_Range, r) or_return)
	}
	return ranges, true
}

// Reads what `feature_vertex_ranges_ranges_write` wrote, into memory from
// `context.allocator`.
@(private)
feature_vertex_ranges_ranges_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	map[string][dynamic]Feature_Vertex_Range {
	len_ := mln_wire.reader_length(r) or_return
	ranges := Feature_Vertex_Ranges {
		ranges = make(T, len_),
	}
	defer if !ok {
		feature_vertex_ranges_destroy(&ranges)
	}
	for _ in 0 ..< len_ {
		id := mln_wire.string_read(string, r) or_return
		positions, positions_ok := feature_vertex_positions_read(r)
		if !positions_ok {
			delete(id)
			return nil, false
		}
		if old, found := &ranges.ranges[id]; found {
			delete(id)
			feature_vertex_positions_destroy(old^)
			old^ = positions
		} else {
			ranges.ranges[id] = positions
		}
	}
	return ranges.ranges, true
}

// Writes a binder's `feature_map`: 0 for nil, else 1 and the ranges. The tag
// `wire:"with=optional_feature_vertex_ranges"` names this proc and the next.
@(private)
optional_feature_vertex_ranges_write :: proc(self: ^^Feature_Vertex_Ranges, w: ^mln_wire.Writer) {
	if self^ != nil {
		mln_wire.writer_push(w, 1)
		feature_vertex_ranges_write(self^, w)
	} else {
		mln_wire.writer_push(w, 0)
	}
}

// Reads what `optional_feature_vertex_ranges_write` wrote, into a box from
// `context.allocator`, or nil.
@(private)
optional_feature_vertex_ranges_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	^Feature_Vertex_Ranges {
	switch mln_wire.reader_byte(r) or_return {
	case 0:
		return nil, true
	case 1:
		ranges := feature_vertex_ranges_read(Feature_Vertex_Ranges, r) or_return
		return new_clone(ranges), true
	case:
		mln_wire.reader_fail(r, "invalid option")
	}
	return nil, false
}

// A copy of a binder's `feature_map`, in a new box from `allocator`. Nil is
// allowed.
@(private = "file")
optional_feature_vertex_ranges_clone :: proc(
	self: ^Feature_Vertex_Ranges,
	allocator := context.allocator,
) -> ^Feature_Vertex_Ranges {
	return new_clone(feature_vertex_ranges_clone(self, allocator), allocator) if self != nil else nil
}

// Destroys a binder's `feature_map`, whose ranges and box came from
// `allocator`.
@(private = "file")
optional_feature_vertex_ranges_destroy :: proc(self: ^Feature_Vertex_Ranges, allocator := context.allocator) {
	feature_vertex_ranges_destroy(self, allocator)
	free(self, allocator)
}

// Interleaved paint values for a `derive(PaintPropertyBinders(..))` struct's
// binders. A layout writes one record per vertex or, for indexed paint, one per
// feature.
//
// Make one with `interleaved_vertex_buffer_default`, since the vector of the
// zero value has no identity, and free it with
// `interleaved_vertex_buffer_destroy`.
// derive(Wire)
Interleaved_Vertex_Buffer :: struct {
	stride:               int,
	vertex_count:         int,
	shared_vertex_vector: Geometry_List(u8), // Owned.
}

// No vertices. The vector grows in memory from `allocator`. Free it with
// `interleaved_vertex_buffer_destroy`.
@(require_results)
interleaved_vertex_buffer_default :: proc(allocator := context.allocator) -> Interleaved_Vertex_Buffer {
	return {shared_vertex_vector = geometry_list_default(u8, allocator)}
}

// A copy whose vector keeps its identity. Returns memory from `allocator`; free
// it with `interleaved_vertex_buffer_destroy`.
@(require_results)
interleaved_vertex_buffer_clone :: proc(
	self: ^Interleaved_Vertex_Buffer,
	allocator := context.allocator,
) -> Interleaved_Vertex_Buffer {
	return {
		stride = self.stride,
		vertex_count = self.vertex_count,
		shared_vertex_vector = geometry_list_clone(&self.shared_vertex_vector, allocator),
	}
}

interleaved_vertex_buffer_destroy :: proc(self: ^Interleaved_Vertex_Buffer) {
	geometry_list_destroy(&self.shared_vertex_vector)
	self^ = {}
}

@(require_results)
interleaved_vertex_buffer_equal :: proc(a, b: ^Interleaved_Vertex_Buffer) -> bool {
	return(
		a.stride == b.stride &&
		a.vertex_count == b.vertex_count &&
		geometry_list_equal(&a.shared_vertex_vector, &b.shared_vertex_vector) \
	)
}

// Writes `value` at `offset` in each of the vertices `indexes`.
interleaved_vertex_buffer_fill :: #force_inline proc(
	self: ^Interleaved_Vertex_Buffer,
	indexes: support.Range(int),
	offset: int,
	value: []u8,
) {
	// Taking the vertices copies a worker's buffer into wasm memory.
	if support.range_is_empty(indexes) {
		return
	}
	stride := self.stride
	data := geometry_list_values(&self.shared_vertex_vector)
	for index in indexes.start ..< indexes.end {
		start := stride * index + offset
		// The binders fill vertices that the buffer already holds.
		assert(start + len(value) <= len(data))
		copy(data[start:][:len(value)], value)
	}
}

// Appends a field of `size` bytes, aligned to `alignment`, to the vertex
// format and returns its offset.
interleaved_vertex_buffer_extend_vertex_format :: proc(
	self: ^Interleaved_Vertex_Buffer,
	size: int,
	alignment: int,
) -> int {
	offset := self.stride & (alignment - 1)
	if offset != 0 {
		offset = alignment - offset
	}

	vertex_offset := self.stride + offset
	self.stride += size + offset

	return vertex_offset
}

// The value types of data-driven paint properties with a single attribute
// (`float` and `Color` in circle, fill and line): the attribute's value of
// a value, and its type. None of them owns memory.
//
// Each type has a proc in these groups:
// - `binder_value_dimensions(T) -> int`: the number of floats
//   `binder_value_attribute_value` uses.
// - `binder_value_base_data_type(T) -> mln_gfx.Attribute_Data_Type`: the
//   attribute's type for a value that doesn't change with the zoom.
// - `binder_value_interpolated_data_type(T) -> mln_gfx.Attribute_Data_Type`: the
//   attribute's type for a value interpolated between two zooms.
// - `binder_value_attribute_value(value) -> [2]f32`: the attribute's floats; only
//   the first `binder_value_dimensions(T)` entries are used.
// - `binder_value_zoom_stop_values(min, max) -> [4]f32`: the attribute values of
//   a property that the shader interpolates between `min` and `max`, its values
//   at the zoom stops: `min`'s, then `max`'s, in the first `2 *
//   binder_value_dimensions(T)` floats.
//
// It has one in style's `value_converter_*` groups and in
// `statistic_value_statistic` too.

// The first floats of `min_`'s attribute value, then those of `max_`'s.
@(private = "file")
default_zoom_stop_values :: proc(min_, max_: $T) -> [4]f32 {
	values: [4]f32
	dimensions := binder_value_dimensions(T)
	from, to := binder_value_attribute_value(min_), binder_value_attribute_value(max_)
	copy(values[:dimensions], from[:dimensions])
	copy(values[dimensions:][:dimensions], to[:dimensions])
	return values
}

// impl(BinderValue)
f32_dimensions :: proc($T: typeid) -> int where T == f32 {
	return 1
}

// impl(BinderValue)
f32_base_data_type :: proc($T: typeid) -> mln_gfx.Attribute_Data_Type where T == f32 {
	return .Float
}

// impl(BinderValue)
f32_interpolated_data_type :: proc($T: typeid) -> mln_gfx.Attribute_Data_Type where T == f32 {
	return .Float2
}

// impl(BinderValue)
f32_attribute_value :: proc(self: f32) -> [2]f32 {
	return {self, 0.0}
}

// impl(BinderValue)
f32_zoom_stop_values :: proc(min_, max_: f32) -> [4]f32 {
	return default_zoom_stop_values(min_, max_)
}

// Packs two values into a `u16`: `a as u16 * 256 + b as u16`, computed as an
// `i32` and truncated.
@(private = "file")
pack_uint8_pair :: proc(a, b: f32) -> u16 {
	return u16(i32(support.saturating_cast(u16, a)) * 256 + i32(support.saturating_cast(u16, b)))
}

// impl(BinderValue)
color_dimensions :: proc($T: typeid) -> int where T == mln_style.Color {
	return 2
}

// impl(BinderValue)
color_base_data_type :: proc($T: typeid) -> mln_gfx.Attribute_Data_Type where T == mln_style.Color {
	return .Float2
}

// impl(BinderValue)
color_interpolated_data_type :: proc($T: typeid) -> mln_gfx.Attribute_Data_Type where T == mln_style.Color {
	return .Float4
}

// Encode a four-component color value into a pair of floats, with 8
// bits for each component: for each float we use the upper 8 bits for
// one component (e.g. (color.r * 255) * 256), and the lower 8 for
// another.
//
// Also note that colors come in as floats 0..1, so we scale by 255.
//
// The values of no color (`mln_style.COLOR_NONE`) are negative, as no color's
// are, for a layer whose shader colors a feature without one another
// way.
// impl(BinderValue)
color_attribute_value :: proc(self: mln_style.Color) -> [2]f32 {
	if self == mln_style.COLOR_NONE {
		return -1.0
	}
	premultiplied := mln_style.color_to_premultiplied(self)
	r, g, b, a := expand_values(premultiplied)
	return {f32(pack_uint8_pair(255.0 * r, 255.0 * g)), f32(pack_uint8_pair(255.0 * b, 255.0 * a))}
}

// impl(BinderValue)
color_zoom_stop_values :: proc(min_, max_: mln_style.Color) -> [4]f32 {
	return default_zoom_stop_values(min_, max_)
}

// impl(BinderValue, dimensions)
array2_f32_dimensions :: proc($T: typeid) -> int where T == [2]f32 {
	return 2
}

// impl(BinderValue, base_data_type)
array2_f32_base_data_type :: proc($T: typeid) -> mln_gfx.Attribute_Data_Type where T == [2]f32 {
	return .Float2
}

// impl(BinderValue, interpolated_data_type)
array2_f32_interpolated_data_type :: proc($T: typeid) -> mln_gfx.Attribute_Data_Type where T == [2]f32 {
	return .Float4
}

// impl(BinderValue, attribute_value)
array2_f32_attribute_value :: proc(self: [2]f32) -> [2]f32 {
	return self
}

// impl(BinderValue, zoom_stop_values)
array2_f32_zoom_stop_values :: proc(min_, max_: [2]f32) -> [4]f32 {
	return default_zoom_stop_values(min_, max_)
}

// impl(BinderValue)
rotation_dimensions :: proc($T: typeid) -> int where T == mln_style.Rotation {
	return 1
}

// impl(BinderValue)
rotation_base_data_type :: proc($T: typeid) -> mln_gfx.Attribute_Data_Type where T == mln_style.Rotation {
	return .Float
}

// impl(BinderValue)
rotation_interpolated_data_type :: proc($T: typeid) -> mln_gfx.Attribute_Data_Type where T == mln_style.Rotation {
	return .Float2
}

// impl(BinderValue)
rotation_attribute_value :: proc(self: mln_style.Rotation) -> [2]f32 {
	return {f32(self.angle), 0.0}
}

// impl(BinderValue)
rotation_zoom_stop_values :: proc(min_, max_: mln_style.Rotation) -> [4]f32 {
	a := f32(min_.angle)
	b := f32(max_.angle)
	diff := b - a
	if diff > 180.0 {
		b -= 360.0
	} else if diff < -180.0 {
		b += 360.0
	}
	return {a, b, 0.0, 0.0}
}

// impl(BinderValue)
bool_dimensions :: proc($T: typeid) -> int where T == bool {
	return 1
}

// impl(BinderValue)
bool_base_data_type :: proc($T: typeid) -> mln_gfx.Attribute_Data_Type where T == bool {
	return .Float
}

// impl(BinderValue)
bool_interpolated_data_type :: proc($T: typeid) -> mln_gfx.Attribute_Data_Type where T == bool {
	return .Float2
}

// impl(BinderValue)
bool_attribute_value :: proc(self: bool) -> [2]f32 {
	return {1.0 if self else 0.0, 0.0}
}

// impl(BinderValue)
bool_zoom_stop_values :: proc(min_, max_: bool) -> [4]f32 {
	return default_zoom_stop_values(min_, max_)
}

// The result of advancing a layer's paint to the current frame, the most work
// last.
Paint_Step :: enum u8 {
	// The rows show the frame.
	Unchanged,
	// The rows have new values.
	Updated,
	// The rows can't show the frame: the features have to be read again.
	Rebuild,
}

// One end of a transition: a value, and each row's of it where it differs by
// feature.
// derive(Wire)
@(private)
Animation_Column :: struct($T: typeid) {
	endpoint: mln_style.Evaluated(T), // Owned.
	// The share of the way from the columns before to this one, eased.
	progress: f32,
	// Before they are packed, so that colors blend. Empty for a constant.
	values:   [dynamic]T, // Owned, each.
}

// What the column owns came from `allocator`.
@(private)
animation_column_destroy :: proc(self: ^Animation_Column($T), allocator := context.allocator) {
	mln_style.evaluated_destroy(&self.endpoint, allocator)
	for &value in self.values {
		mln_style.converted_value_destroy(&value, allocator)
	}
	delete(self.values)
}

// The column's value of the row `row`.
@(private = "file")
animation_column_value :: proc(self: ^Animation_Column($T), row: int) -> (value: T, ok: bool) {
	if mln_style.evaluated_is_constant(&self.endpoint) {
		return mln_style.evaluated_uniform(&self.endpoint), true
	}
	if row >= len(self.values) {
		return
	}
	return self.values[row], true
}

// The data of a `Paint_Property_Binder`.
//
// What a kind owns comes from one allocator, which
// `paint_property_binder_kind_destroy` takes; `T` is a value type that owns
// nothing, or `string` (the enum binder's).
// derive(Wire)
@(private)
Paint_Property_Binder_Kind :: union($T: typeid) #no_nil {
	^Paint_Property_Binder_Kind_Animated(T), // Owned.
	Paint_Property_Binder_Kind_Constant(T),
	Paint_Property_Binder_Kind_Source_Function(T),
	Paint_Property_Binder_Kind_Composite_Function(T),
}

// The values of a transition. Its columns are in order from the oldest to the
// newest: a transition that is interrupted adds one, until the earlier one ends.
// derive(Wire)
@(private)
Paint_Property_Binder_Kind_Animated :: struct($T: typeid) {
	columns:     [dynamic]Animation_Column(T), // Owned, each.
	// The camera's zoom that the columns' values were evaluated at.
	zoom:        f64,
	feature_map: ^Feature_Vertex_Ranges `wire:"with=optional_feature_vertex_ranges"`, // Owned; may be nil.
	vertex_data: Interleaved_Vertex_Data,
}

@(private)
Paint_Property_Binder_Kind_Constant :: struct($T: typeid) {
	constant: T, // Owned.
}

@(private)
Paint_Property_Binder_Kind_Source_Function :: struct($T: typeid) {
	expression:    mln_style.Property_Expression(T), // Owned.
	default_value: T, // Owned.
	feature_map:   ^Feature_Vertex_Ranges `wire:"with=optional_feature_vertex_ranges"`, // Owned; may be nil.
	vertex_data:   Interleaved_Vertex_Data,
}

@(private)
Paint_Property_Binder_Kind_Composite_Function :: struct($T: typeid) {
	expression:    mln_style.Property_Expression(T), // Owned.
	default_value: T, // Owned.
	zoom_range:    mln_style.Range(f32),
	feature_map:   ^Feature_Vertex_Ranges `wire:"with=optional_feature_vertex_ranges"`, // Owned; may be nil.
	vertex_data:   Interleaved_Vertex_Data,
}

// Returns memory from `allocator`; free it with
// `paint_property_binder_kind_destroy`.
@(private, require_results)
paint_property_binder_kind_clone :: proc(
	self: ^Paint_Property_Binder_Kind($T),
	allocator := context.allocator,
) -> Paint_Property_Binder_Kind(T) {
	switch &v in self {
	case ^Paint_Property_Binder_Kind_Animated(T):
		columns := make([dynamic]Animation_Column(T), 0, len(v.columns), allocator)
		for &column in v.columns {
			values := make([dynamic]T, 0, len(column.values), allocator)
			for &value in column.values {
				append(&values, mln_style.converted_value_clone(&value, allocator))
			}
			append(
				&columns,
				Animation_Column(T) {
					endpoint = mln_style.evaluated_clone(&column.endpoint, allocator),
					progress = column.progress,
					values = values,
				},
			)
		}
		return new_clone(
			Paint_Property_Binder_Kind_Animated(T) {
				columns = columns,
				zoom = v.zoom,
				feature_map = optional_feature_vertex_ranges_clone(v.feature_map, allocator),
				vertex_data = v.vertex_data,
			},
			allocator,
		)
	case Paint_Property_Binder_Kind_Constant(T):
		return Paint_Property_Binder_Kind_Constant(T) {
			constant = mln_style.converted_value_clone(&v.constant, allocator),
		}
	case Paint_Property_Binder_Kind_Source_Function(T):
		return Paint_Property_Binder_Kind_Source_Function(T) {
			expression = mln_style.property_expression_clone(&v.expression, allocator),
			default_value = mln_style.converted_value_clone(&v.default_value, allocator),
			feature_map = optional_feature_vertex_ranges_clone(v.feature_map, allocator),
			vertex_data = v.vertex_data,
		}
	case Paint_Property_Binder_Kind_Composite_Function(T):
		return Paint_Property_Binder_Kind_Composite_Function(T) {
			expression = mln_style.property_expression_clone(&v.expression, allocator),
			default_value = mln_style.converted_value_clone(&v.default_value, allocator),
			zoom_range = v.zoom_range,
			feature_map = optional_feature_vertex_ranges_clone(v.feature_map, allocator),
			vertex_data = v.vertex_data,
		}
	}
	return {}
}

// What the animation owns came from `allocator`.
@(private)
paint_property_binder_kind_animated_destroy :: proc(
	self: ^Paint_Property_Binder_Kind_Animated($T),
	allocator := context.allocator,
) {
	for &column in self.columns {
		animation_column_destroy(&column, allocator)
	}
	delete(self.columns)
	optional_feature_vertex_ranges_destroy(self.feature_map, allocator)
	self^ = {}
}

// What the kind owns came from `allocator`.
@(private)
paint_property_binder_kind_destroy :: proc(self: ^Paint_Property_Binder_Kind($T), allocator := context.allocator) {
	switch &v in self {
	case ^Paint_Property_Binder_Kind_Animated(T):
		// nil: the zero value, which owns nothing.
		if v != nil {
			paint_property_binder_kind_animated_destroy(v, allocator)
			free(v, allocator)
		}
	case Paint_Property_Binder_Kind_Constant(T):
		mln_style.converted_value_destroy(&v.constant, allocator)
	case Paint_Property_Binder_Kind_Source_Function(T):
		mln_style.property_expression_destroy(&v.expression, allocator)
		mln_style.converted_value_destroy(&v.default_value, allocator)
		optional_feature_vertex_ranges_destroy(v.feature_map, allocator)
	case Paint_Property_Binder_Kind_Composite_Function(T):
		mln_style.property_expression_destroy(&v.expression, allocator)
		mln_style.converted_value_destroy(&v.default_value, allocator)
		optional_feature_vertex_ranges_destroy(v.feature_map, allocator)
	}
	self^ = {}
}

// Where a binder's values are in the interleaved vertex: not yet placed, or at
// a byte offset.
// derive(Wire)
Interleaved_Vertex_Data :: union #no_nil {
	Interleaved_Vertex_Data_Uninitialized,
	Interleaved_Vertex_Data_Interleaved,
}

Interleaved_Vertex_Data_Uninitialized :: struct {}

Interleaved_Vertex_Data_Interleaved :: struct {
	offset: int,
}

// The byte offset of the values, once they are placed.
@(require_results)
interleaved_vertex_data_offset :: proc(self: Interleaved_Vertex_Data) -> (offset: int, ok: bool) {
	placed := self.(Interleaved_Vertex_Data_Interleaved) or_return
	return placed.offset, true
}

@(private = "file")
paint_property_binder_kind_vertex_offset :: proc(self: ^Paint_Property_Binder_Kind($T)) -> (offset: int, ok: bool) {
	switch &v in self {
	case ^Paint_Property_Binder_Kind_Animated(T):
		return interleaved_vertex_data_offset(v.vertex_data)
	case Paint_Property_Binder_Kind_Constant(T):
	case Paint_Property_Binder_Kind_Source_Function(T):
		return interleaved_vertex_data_offset(v.vertex_data)
	case Paint_Property_Binder_Kind_Composite_Function(T):
		return interleaved_vertex_data_offset(v.vertex_data)
	}
	return
}

// The place of the binder's values in the vertex, to change; nil for a constant.
// Borrowed: valid while the kind doesn't change.
@(private = "file")
paint_property_binder_kind_vertex_data :: proc(self: ^Paint_Property_Binder_Kind($T)) -> ^Interleaved_Vertex_Data {
	switch &v in self {
	case ^Paint_Property_Binder_Kind_Animated(T):
		return &v.vertex_data
	case Paint_Property_Binder_Kind_Constant(T):
	case Paint_Property_Binder_Kind_Source_Function(T):
		return &v.vertex_data
	case Paint_Property_Binder_Kind_Composite_Function(T):
		return &v.vertex_data
	}
	return nil
}

// Whether the kind's expression reads the feature state; an animation's, those
// of a feature it holds.
@(private = "file")
paint_property_binder_kind_depends_on_feature_state :: proc(self: ^Paint_Property_Binder_Kind($T)) -> bool {
	expression: ^mln_style.Property_Expression(T)
	switch &v in self {
	case ^Paint_Property_Binder_Kind_Animated(T):
		return v.feature_map != nil
	case Paint_Property_Binder_Kind_Constant(T):
		return false
	case Paint_Property_Binder_Kind_Source_Function(T):
		expression = &v.expression
	case Paint_Property_Binder_Kind_Composite_Function(T):
		expression = &v.expression
	}
	return mln_style.expr_has(&expression.base.expression.expr, .Feature_State)
}

// The kind of the binder of `value`, a property evaluated for a tile at `zoom`,
// not yet placed. Strings don't blend: a transition's is that of the value it
// goes to. Copies what it keeps, into memory from `allocator`.
@(private = "file")
paint_property_binder_kind_of :: proc(
	value: ^mln_style.Evaluated($T),
	zoom: f32,
	allocator := context.allocator,
) -> Paint_Property_Binder_Kind(T) {
	switch &v in value {
	case T:
		return Paint_Property_Binder_Kind_Constant(T){constant = mln_style.converted_value_clone(&v, allocator)}
	case mln_style.Faded(T):
		return Paint_Property_Binder_Kind_Constant(T){constant = mln_style.converted_value_clone(&v.to, allocator)}
	case mln_style.Evaluated_Per_Feature(T):
		if v.expression.base.is_zoom_constant {
			return Paint_Property_Binder_Kind_Source_Function(T) {
				expression = mln_style.property_expression_clone(&v.expression, allocator),
				default_value = mln_style.converted_value_clone(&v.default, allocator),
				vertex_data = Interleaved_Vertex_Data_Uninitialized{},
			}
		}
		return Paint_Property_Binder_Kind_Composite_Function(T) {
			expression = mln_style.property_expression_clone(&v.expression, allocator),
			default_value = mln_style.converted_value_clone(&v.default, allocator),
			zoom_range = {min = zoom, max = zoom + 1.0},
			vertex_data = Interleaved_Vertex_Data_Uninitialized{},
		}
	case ^mln_style.Evaluated_Transition(T):
		when T == string {
			return paint_property_binder_kind_of(&v.to, zoom, allocator)
		} else {
			return new_clone(animation_make(value, v.zoom, allocator), allocator)
		}
	}
	return {}
}

// The columns of the transition `value`, without a row, at the camera's `zoom`.
// Copies the ends. Returns memory from `allocator`.
@(private = "file")
animation_make :: proc(
	value: ^mln_style.Evaluated($T),
	zoom: f64,
	allocator := context.allocator,
) -> Paint_Property_Binder_Kind_Animated(T) {
	columns := make([dynamic]Animation_Column(T), allocator)
	add :: proc(
		columns: ^[dynamic]Animation_Column(T),
		endpoint: ^mln_style.Evaluated(T),
		progress: f32,
		allocator: runtime.Allocator,
	) {
		append(
			columns,
			Animation_Column(T) {
				endpoint = mln_style.evaluated_clone(endpoint, allocator),
				progress = progress,
				values = make([dynamic]T, allocator),
			},
		)
	}
	current := value
	for {
		transition, ok := current.(^mln_style.Evaluated_Transition(T))
		if !ok {
			break
		}
		add(&columns, &transition.to, transition.progress, allocator)
		current = &transition.from
	}
	add(&columns, current, 0.0, allocator)
	slice.reverse(columns[:])
	return {columns = columns, zoom = zoom, vertex_data = Interleaved_Vertex_Data_Uninitialized{}}
}

// Takes the progress of `value`, the only input that normally changes between
// frames. False: an expression that reads the zoom, or an end that has settled,
// needs the features evaluated again.
@(private = "file")
animation_advance :: proc(self: ^Paint_Property_Binder_Kind_Animated($T), value: ^mln_style.Evaluated(T)) -> bool {
	transition := value.(^mln_style.Evaluated_Transition(T)) or_return
	if transition.zoom != self.zoom && .Zoom in mln_style.evaluated_dependencies(value) {
		return false
	}
	current := value
	#reverse for &column, i in self.columns {
		step, ok := current.(^mln_style.Evaluated_Transition(T))
		if !ok || !mln_style.evaluated_equal(&step.to, &column.endpoint) {
			return i == 0 && mln_style.evaluated_equal(current, &column.endpoint)
		}
		column.progress = step.progress
		current = &step.from
	}
	return false
}

// Evaluates each column's value of the row `row` with `inputs`, at the
// animation's zoom.
@(private = "file")
animation_cache :: proc(
	self: ^Paint_Property_Binder_Kind_Animated($T),
	inputs: mln_style.Evaluation_Context,
	row: int,
) {
	inputs := inputs
	inputs.zoom = self.zoom
	for &column in self.columns {
		if mln_style.evaluated_is_constant(&column.endpoint) {
			continue
		}
		value := mln_style.evaluated_evaluate_endpoint(&column.endpoint, &inputs, context.temp_allocator)
		if row < len(column.values) {
			column.values[row] = value
		} else {
			append(&column.values, value)
		}
	}
}

// The value of the row `row`: the way that each column has come from those
// before it.
@(private = "file")
animation_mix :: proc(self: ^Paint_Property_Binder_Kind_Animated($T), row: int) -> (value: T, ok: bool) {
	if len(self.columns) == 0 {
		return
	}
	value = animation_column_value(&self.columns[0], row) or_return
	for &column in self.columns[1:] {
		to := animation_column_value(&column, row) or_return
		value = mln_style.interpolate(value, to, f64(column.progress))
	}
	return value, true
}

// The factor that interpolates between the two zoom stops; 0 unless the kind is
// a composite function.
@(private = "file")
paint_property_binder_kind_interpolation_factor :: proc(
	self: ^Paint_Property_Binder_Kind($T),
	current_zoom: f32,
) -> f32 {
	composite, ok := &self.(Paint_Property_Binder_Kind_Composite_Function(T))
	if !ok {
		return 0.0
	}
	base := &composite.expression.base
	possibly_rounded_zoom := support.floor(current_zoom) if base.use_integer_zoom else current_zoom

	zoom_range := mln_style.Range(f64) {
		min = f64(composite.zoom_range.min),
		max = f64(composite.zoom_range.max),
	}
	t := mln_style.property_expression_base_interpolation_factor(base, zoom_range, f64(possibly_rounded_zoom))
	return mln_style.fmaxf(0.0, mln_style.fminf(1.0, t))
}

// The inputs that a binder's expression is evaluated with for `cx.feature`, but
// the zoom. Borrows what `cx` borrows.
@(private = "file")
populate_inputs :: proc(cx: ^Populate_Context) -> mln_style.Evaluation_Context {
	return {feature = cx.feature, formatted_section = cx.formatted_section, canonical = cx.canonical, world = cx.world}
}

// The value of `expression` with `inputs` at `zoom`, or a copy of
// `default_value` where there is none. Returns temp memory.
@(private = "file")
evaluate_at :: proc(
	expression: ^mln_style.Property_Expression($T),
	inputs: mln_style.Evaluation_Context,
	zoom: Maybe(f64),
	default_value: ^T,
) -> T {
	inputs := inputs
	inputs.zoom = zoom
	return mln_style.property_expression_evaluate(
		expression,
		&inputs,
		mln_style.converted_value_clone(default_value, context.temp_allocator),
		context.temp_allocator,
	)
}

// Calls `write` for each vertex range of a feature with a state in `states`,
// with what its values are evaluated with, but the zoom. It borrows the
// feature, which lives in temp memory, as what it allocates there does. `write`
// is borrowed for the call.
@(private = "file")
feature_vertex_ranges_visit :: proc(
	self: ^Feature_Vertex_Ranges,
	states: ^Feature_States,
	layer: ^Tile_Layer,
	write: support.Closure(proc(env: rawptr, vertices: support.Range(int), inputs: mln_style.Evaluation_Context)),
) {
	// The features that have both. The two maps differ much in size, and a
	// lookup costs more than a step over a map, so the smaller one is walked.
	Changed :: struct {
		state:     ^mln_style.Feature_State, // Borrowed: valid while `states` is.
		positions: []Feature_Vertex_Range, // Borrowed: valid while `self` is.
	}
	changed := make([dynamic]Changed, 0, min(len(states), len(self.ranges)), context.temp_allocator)
	if len(self.ranges) < len(states) {
		for id, positions in self.ranges {
			if state, found := &states[id]; found {
				append(&changed, Changed{state, positions[:]})
			}
		}
	} else {
		for id, &state in states {
			if positions, found := self.ranges[id]; found {
				append(&changed, Changed{&state, positions[:]})
			}
		}
	}
	for feature_ in changed {
		for pos in feature_.positions {
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
			feature, err := tile_layer_feature(layer, pos.feature_index, context.temp_allocator)
			if err != nil {
				continue
			}
			defer tile_data_feature_destroy(&feature)
			inputs := mln_style.Evaluation_Context {
				feature           = &feature.geometry_tile_feature,
				feature_state     = feature_.state,
				formatted_section = pos.section,
				canonical         = &self.canonical,
				world             = &self.world,
			}
			write.call(write.env, {pos.start, pos.end}, inputs)
		}
	}
}

// Evaluates each changed feature again at the same tile and zoom stops as in
// layout. A source function has only the first value.
//
// `write` gets the vertices of a feature and its values, which it borrows: they
// live in temp memory.
@(private = "file")
paint_property_binder_kind_update :: proc(
	self: ^Paint_Property_Binder_Kind($T),
	states: ^Feature_States,
	layer: ^Tile_Layer,
	write: proc(vertices: support.Range(int), min_: T, max_: Maybe(T), data: $D),
	data: D,
) {
	Env :: struct {
		expression:    ^mln_style.Property_Expression(T),
		default_value: ^T,
		zoom:          Maybe(mln_style.Range(f32)),
		write:         proc(vertices: support.Range(int), min_: T, max_: Maybe(T), data: D),
		data:          D,
	}
	env := Env {
		write = write,
		data  = data,
	}
	map_: ^Feature_Vertex_Ranges
	switch &v in self {
	case ^Paint_Property_Binder_Kind_Animated(T), Paint_Property_Binder_Kind_Constant(T):
		return
	case Paint_Property_Binder_Kind_Source_Function(T):
		env.expression, env.default_value, map_ = &v.expression, &v.default_value, v.feature_map
	case Paint_Property_Binder_Kind_Composite_Function(T):
		env.expression, env.default_value, map_ = &v.expression, &v.default_value, v.feature_map
		env.zoom = v.zoom_range
	}
	if map_ == nil {
		return
	}
	feature_vertex_ranges_visit(map_, states, layer, {
		call = proc(env: rawptr, vertices: support.Range(int), inputs: mln_style.Evaluation_Context) {
			env := (^Env)(env)
			if range, composite := env.zoom.?; composite {
				min_ := evaluate_at(env.expression, inputs, f64(range.min), env.default_value)
				max_ := evaluate_at(env.expression, inputs, f64(range.max), env.default_value)
				env.write(vertices, min_, max_, env.data)
			} else {
				env.write(vertices, evaluate_at(env.expression, inputs, nil, env.default_value), nil, env.data)
			}
		},
		env = &env,
	})
}

// The binder of a data-driven paint property of a single attribute: its
// constant, or each feature's value, or each feature's values at the two
// zooms its expression interpolates between, in the bucket's interleaved
// vertices, with their statistics.
//
// `T` is one of the types of `binder_value_attribute_value`. The binder is used
// through its `paint_property_binder_base`. Free it with
// `paint_property_binder_destroy`.
// derive(Wire)
Paint_Property_Binder :: struct($T: typeid) {
	paint_property_binder_base: Paint_Property_Binder_Base `wire:"skip"`, // set by `paint_property_binder_default`
	kind:                       Paint_Property_Binder_Kind(T), // Owned.
	statistics:                 Paint_Property_Statistics(T),
	allocator:                  runtime.Allocator, // the kind's
}

// A binder of the zero constant, which the generated
// `paint_property_binder_read` starts from: it sets the interface, which isn't
// written.
@(require_results)
paint_property_binder_default :: proc($T: typeid, allocator := context.allocator) -> Paint_Property_Binder(T) {
	return {
		paint_property_binder_base = {paint_property_binder_vtable(T)},
		kind = Paint_Property_Binder_Kind_Constant(T){},
		allocator = allocator,
	}
}

// Returns memory from `allocator`; free it with
// `paint_property_binder_destroy`.
@(require_results)
paint_property_binder_clone :: proc(
	self: ^Paint_Property_Binder($T),
	allocator := context.allocator,
) -> Paint_Property_Binder(T) {
	return {
		paint_property_binder_base = self.paint_property_binder_base,
		kind = paint_property_binder_kind_clone(&self.kind, allocator),
		statistics = self.statistics,
		allocator = allocator,
	}
}

paint_property_binder_destroy :: proc(self: ^Paint_Property_Binder($T)) {
	paint_property_binder_kind_destroy(&self.kind, self.allocator)
	self^ = {}
}

// The binder of `value`, a property evaluated for a tile at `zoom`. Copies what
// it keeps. Returns memory from `allocator`; free it with
// `paint_property_binder_destroy`.
@(require_results)
paint_property_binder_make :: proc(
	$T: typeid,
	value: ^mln_style.Evaluated(T),
	zoom: f32,
	allocator := context.allocator,
) -> Paint_Property_Binder(T) {
	return {
		paint_property_binder_base = {paint_property_binder_vtable(T)},
		kind = paint_property_binder_kind_of(value, zoom, allocator),
		allocator = allocator,
	}
}

// Places a property in a feature row: the values that change with the feature
// alone, or at two zoom stops. A row that is `source_only`, as no property of it
// changes with the zoom too, omits the unused second zoom stop of every field. A
// constant takes no place.
paint_property_binder_set_row_field :: proc(
	self: ^Paint_Property_Binder($T),
	buffer: ^Interleaved_Vertex_Buffer,
	source_only: bool,
) {
	stops: int
	vertex_data: ^Interleaved_Vertex_Data
	switch &v in self.kind {
	case Paint_Property_Binder_Kind_Constant(T):
		return
	case ^Paint_Property_Binder_Kind_Animated(T):
		stops, vertex_data = 1 if source_only else 2, &v.vertex_data
	case Paint_Property_Binder_Kind_Source_Function(T):
		stops, vertex_data = 1 if source_only else 2, &v.vertex_data
	case Paint_Property_Binder_Kind_Composite_Function(T):
		stops, vertex_data = 2, &v.vertex_data
	}
	size := stops * binder_value_dimensions(T) * size_of(f32)
	new_vertex_offset := interleaved_vertex_buffer_extend_vertex_format(buffer, size, align_of(f32))
	if _, uninitialized := vertex_data.(Interleaved_Vertex_Data_Uninitialized); uninitialized {
		vertex_data^ = Interleaved_Vertex_Data_Interleaved {
			offset = new_vertex_offset,
		}
	}
}

// Reserves both stops even for uniform fields so a shader can read a whole row
// at fixed offsets without per-draw layout information.
paint_property_binder_set_fixed_row_field :: proc(
	self: ^Paint_Property_Binder($T),
	buffer: ^Interleaved_Vertex_Buffer,
) {
	if _, constant := self.kind.(Paint_Property_Binder_Kind_Constant(T)); constant {
		interleaved_vertex_buffer_extend_vertex_format(
			buffer,
			2 * binder_value_dimensions(T) * size_of(f32),
			align_of(f32),
		)
	} else {
		paint_property_binder_set_row_field(self, buffer, false)
	}
}

@(private)
paint_property_binder_vertex_count :: proc(
	self: ^Paint_Property_Binder($T),
	buffer: ^Interleaved_Vertex_Buffer,
) -> int {
	_, placed := paint_property_binder_kind_vertex_offset(&self.kind)
	return buffer.vertex_count if placed else 0
}

// Whether the binder interpolates values at two zoom stops.
@(require_results)
paint_property_binder_is_interpolated :: proc(self: ^Paint_Property_Binder($T)) -> bool {
	_, composite := self.kind.(Paint_Property_Binder_Kind_Composite_Function(T))
	return composite
}

// The largest value the binder holds for its features: its constant,
// or the largest it evaluated for them at either zoom stop. nil for
// value types without statistics, and before any feature is added.
@(require_results)
paint_property_binder_max :: proc(self: ^Paint_Property_Binder($T)) -> Maybe(f32) {
	switch &v in self.kind {
	case Paint_Property_Binder_Kind_Constant(T):
		if value, tracked := statistic_value_statistic(v.constant); tracked {
			return value
		}
	case ^Paint_Property_Binder_Kind_Animated(T),
	     Paint_Property_Binder_Kind_Source_Function(T),
	     Paint_Property_Binder_Kind_Composite_Function(T):
		return self.statistics.max
	}
	return nil
}

// The smallest value the binder evaluated for its data-driven features at
// either zoom stop; nil for constant binders (whose live value comes
// from the layer's evaluation), value types without statistics, and
// before any feature is added.
@(require_results)
paint_property_binder_data_min :: proc(self: ^Paint_Property_Binder($T)) -> Maybe(f32) {
	_, constant := self.kind.(Paint_Property_Binder_Kind_Constant(T))
	return nil if constant else self.statistics.min
}

// The factor that interpolates between the vertex's two zoom stops; 0
// unless the binder is a composite function.
paint_property_binder_interpolation_factor :: proc(self: ^Paint_Property_Binder($T), current_zoom: f32) -> f32 {
	return paint_property_binder_kind_interpolation_factor(&self.kind, current_zoom)
}

// Writes `value`, the only one of the vertices `vertices`, at `offset` in each,
// and adds it to the statistics.
@(private = "file")
paint_property_binder_write_row :: proc(
	self: ^Paint_Property_Binder($T),
	buffer: ^Interleaved_Vertex_Buffer,
	vertices: support.Range(int),
	offset: int,
	value: T,
) {
	paint_property_statistics_add(&self.statistics, value)
	attribute := binder_value_attribute_value(value)
	// The base attribute only.
	values := attribute[:binder_value_dimensions(T)]
	interleaved_vertex_buffer_fill(buffer, vertices, offset, slice.to_bytes(values))
}

// Where the property's attribute reads its values in the vertices of `buffer`:
// its format and offset; not ok without values.
@(private)
paint_property_binder_apply_paint_property :: proc(
	self: ^Paint_Property_Binder($T),
	buffer: ^Interleaved_Vertex_Buffer,
) -> (
	format: mln_gfx.Attribute_Data_Type,
	offset: u32,
	ok: bool,
) {
	vertex_offset, placed := paint_property_binder_kind_vertex_offset(&self.kind)
	if !placed {
		// Without an interleaved buffer there are no vertices to read.
		assert(paint_property_binder_vertex_count(self, buffer) == 0)
		return
	}
	if paint_property_binder_is_interpolated(self) {
		return binder_value_interpolated_data_type(T), u32(vertex_offset), true
	}
	return binder_value_base_data_type(T), u32(vertex_offset), true
}

// Paint binder for a data-driven dynamic `Enum` property, mapping evaluated
// string variant labels to 0-based `f32` indices (`Float`, or `Float2` when
// zoom-dependent).
//
// Free it with `enum_paint_property_binder_destroy`.
// derive(Wire)
Enum_Paint_Property_Binder :: struct {
	paint_property_binder_base: Paint_Property_Binder_Base `wire:"skip"`, // set by `enum_paint_property_binder_default`
	kind:                       Paint_Property_Binder_Kind(string), // Owned.
	variants:                   []string, // Owned, each.
	default_index:              u32,
	allocator:                  runtime.Allocator, // the kind's and the variants'
}

// A binder of the empty label without variants, which the generated
// `enum_paint_property_binder_read` starts from: it sets the interface, which
// isn't written.
@(require_results)
enum_paint_property_binder_default :: proc(allocator := context.allocator) -> Enum_Paint_Property_Binder {
	return {
		paint_property_binder_base = {&enum_paint_property_binder_vtable},
		kind = Paint_Property_Binder_Kind_Constant(string){},
		allocator = allocator,
	}
}

// Returns memory from `allocator`; free it with
// `enum_paint_property_binder_destroy`.
@(require_results)
enum_paint_property_binder_clone :: proc(
	self: ^Enum_Paint_Property_Binder,
	allocator := context.allocator,
) -> Enum_Paint_Property_Binder {
	return {
		paint_property_binder_base = self.paint_property_binder_base,
		kind = paint_property_binder_kind_clone(&self.kind, allocator),
		variants = variants_clone(self.variants, allocator),
		default_index = self.default_index,
		allocator = allocator,
	}
}

enum_paint_property_binder_destroy :: proc(self: ^Enum_Paint_Property_Binder) {
	paint_property_binder_kind_destroy(&self.kind, self.allocator)
	for variant in self.variants {
		delete(variant, self.allocator)
	}
	delete(self.variants, self.allocator)
	self^ = {}
}

// Creates an enum binder for `value` at tile `zoom`. Copies what it keeps, the
// `variants` too. Returns memory from `allocator`; free it with
// `enum_paint_property_binder_destroy`.
@(require_results)
enum_paint_property_binder_make :: proc(
	value: ^mln_style.Evaluated(string),
	zoom: f32,
	variants: []string,
	default_index: u32,
	allocator := context.allocator,
) -> Enum_Paint_Property_Binder {
	return {
		paint_property_binder_base = {&enum_paint_property_binder_vtable},
		kind = paint_property_binder_kind_of(value, zoom, allocator),
		variants = variants_clone(variants, allocator),
		default_index = default_index,
		allocator = allocator,
	}
}

// A copy of `variants`. Returns memory from `allocator`.
@(private = "file")
variants_clone :: proc(variants: []string, allocator := context.allocator) -> []string {
	clone := make([]string, len(variants), allocator)
	for variant, i in variants {
		clone[i] = strings.clone(variant, allocator)
	}
	return clone
}

@(private = "file")
enum_paint_property_binder_resolve :: proc(self: ^Enum_Paint_Property_Binder, label: string) -> f32 {
	index, found := slice.linear_search(self.variants, label)
	return f32(index) if found else f32(self.default_index)
}

// Zoom interpolation factor; 0 unless this is a composite expression.
@(require_results)
enum_paint_property_binder_interpolation_factor :: proc(self: ^Enum_Paint_Property_Binder, current_zoom: f32) -> f32 {
	return paint_property_binder_kind_interpolation_factor(&self.kind, current_zoom)
}

@(private = "file", rodata)
enum_paint_property_binder_vtable := Paint_Property_Binder_Base_VTable {
	set_interleaved          = enum_paint_property_binder_set_interleaved,
	populate                 = enum_paint_property_binder_populate,
	update_vectors           = enum_paint_property_binder_update_vectors,
	depends_on_feature_state = enum_paint_property_binder_depends_on_feature_state,
	binder_vertex_count      = enum_paint_property_binder_binder_vertex_count,
	attribute                = enum_paint_property_binder_attribute,
}

@(private = "file")
enum_paint_property_binder_set_interleaved :: proc(
	base: ^Paint_Property_Binder_Base,
	buffer: ^Interleaved_Vertex_Buffer,
) {
	self := container_of(base, Enum_Paint_Property_Binder, "paint_property_binder_base")
	size: int
	vertex_data: ^Interleaved_Vertex_Data
	switch &v in self.kind {
	case ^Paint_Property_Binder_Kind_Animated(string), Paint_Property_Binder_Kind_Constant(string):
		return
	case Paint_Property_Binder_Kind_Source_Function(string):
		size, vertex_data = size_of(f32), &v.vertex_data
	case Paint_Property_Binder_Kind_Composite_Function(string):
		size, vertex_data = 2 * size_of(f32), &v.vertex_data
	}
	new_vertex_offset := interleaved_vertex_buffer_extend_vertex_format(buffer, size, align_of(f32))
	if _, uninitialized := vertex_data.(Interleaved_Vertex_Data_Uninitialized); uninitialized {
		vertex_data^ = Interleaved_Vertex_Data_Interleaved {
			offset = new_vertex_offset,
		}
	}
}

@(private = "file")
enum_paint_property_binder_populate :: proc(
	base: ^Paint_Property_Binder_Base,
	buffer: ^Interleaved_Vertex_Buffer,
	cx: ^Populate_Context,
) {
	self := container_of(base, Enum_Paint_Property_Binder, "paint_property_binder_base")
	vertex_offset, placed := paint_property_binder_kind_vertex_offset(&self.kind)
	if !placed {
		return
	}
	// The evaluated labels live in temp memory.
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = self.allocator == context.temp_allocator)
	vertices := support.Range(int){enum_paint_property_binder_binder_vertex_count(base, buffer), cx.length}
	inputs := populate_inputs(cx)
	expression: ^mln_style.Property_Expression(string)
	feature_map: ^^Feature_Vertex_Ranges
	switch &v in self.kind {
	case ^Paint_Property_Binder_Kind_Animated(string), Paint_Property_Binder_Kind_Constant(string):
		return
	case Paint_Property_Binder_Kind_Source_Function(string):
		evaluated := evaluate_at(&v.expression, inputs, nil, &v.default_value)
		values := [1]f32{enum_paint_property_binder_resolve(self, evaluated)}
		interleaved_vertex_buffer_fill(buffer, vertices, vertex_offset, slice.to_bytes(values[:]))
		expression, feature_map = &v.expression, &v.feature_map
	case Paint_Property_Binder_Kind_Composite_Function(string):
		min_ := evaluate_at(&v.expression, inputs, f64(v.zoom_range.min), &v.default_value)
		max_ := evaluate_at(&v.expression, inputs, f64(v.zoom_range.max), &v.default_value)
		values := [2]f32 {
			enum_paint_property_binder_resolve(self, min_),
			enum_paint_property_binder_resolve(self, max_),
		}
		interleaved_vertex_buffer_fill(buffer, vertices, vertex_offset, slice.to_bytes(values[:]))
		expression, feature_map = &v.expression, &v.feature_map
	}
	if mln_style.expr_has(&expression.base.expression.expr, .Feature_State) {
		feature_vertex_ranges_record(feature_map, cx, vertices.start, self.allocator)
	}
}

@(private = "file")
enum_paint_property_binder_update_vectors :: proc(
	base: ^Paint_Property_Binder_Base,
	buffer: ^Interleaved_Vertex_Buffer,
	states: ^Feature_States,
	layer: ^Tile_Layer,
) {
	self := container_of(base, Enum_Paint_Property_Binder, "paint_property_binder_base")
	offset, placed := paint_property_binder_kind_vertex_offset(&self.kind)
	if !placed {
		return
	}
	Write_Env :: struct {
		self:   ^Enum_Paint_Property_Binder,
		buffer: ^Interleaved_Vertex_Buffer,
		offset: int,
	}
	env := Write_Env{self, buffer, offset}
	paint_property_binder_kind_update(
		&self.kind,
		states,
		layer,
		proc(vertices: support.Range(int), min_: string, max_: Maybe(string), env: ^Write_Env) {
			values: [2]f32
			count := 1
			values[0] = enum_paint_property_binder_resolve(env.self, min_)
			if label, ok := max_.?; ok {
				values[1] = enum_paint_property_binder_resolve(env.self, label)
				count = 2
			}
			interleaved_vertex_buffer_fill(env.buffer, vertices, env.offset, slice.to_bytes(values[:count]))
		},
		&env,
	)
}

@(private = "file")
enum_paint_property_binder_depends_on_feature_state :: proc(base: ^Paint_Property_Binder_Base) -> bool {
	self := container_of(base, Enum_Paint_Property_Binder, "paint_property_binder_base")
	return paint_property_binder_kind_depends_on_feature_state(&self.kind)
}

@(private = "file")
enum_paint_property_binder_binder_vertex_count :: proc(
	base: ^Paint_Property_Binder_Base,
	buffer: ^Interleaved_Vertex_Buffer,
) -> int {
	self := container_of(base, Enum_Paint_Property_Binder, "paint_property_binder_base")
	_, placed := paint_property_binder_kind_vertex_offset(&self.kind)
	return buffer.vertex_count if placed else 0
}

@(private = "file")
enum_paint_property_binder_attribute :: proc(
	base: ^Paint_Property_Binder_Base,
	buffer: ^Interleaved_Vertex_Buffer,
	_index: int,
) -> (
	format: mln_gfx.Attribute_Data_Type,
	offset: u32,
	ok: bool,
) {
	self := container_of(base, Enum_Paint_Property_Binder, "paint_property_binder_base")
	vertex_offset, placed := paint_property_binder_kind_vertex_offset(&self.kind)
	if !placed {
		assert(enum_paint_property_binder_binder_vertex_count(base, buffer) == 0)
		return
	}
	_, composite := self.kind.(Paint_Property_Binder_Kind_Composite_Function(string))
	return .Float2 if composite else .Float, u32(vertex_offset), true
}

// The data of a cross-faded `Cross_Faded_Paint_Property_Binder`.
//
// What a kind owns comes from one allocator, which
// `cross_faded_paint_property_binder_kind_destroy` takes.
// derive(Wire)
@(private)
Cross_Faded_Paint_Property_Binder_Kind :: union($T: typeid) #no_nil {
	Cross_Faded_Paint_Property_Binder_Kind_Constant(T),
	Cross_Faded_Paint_Property_Binder_Kind_Composite(T),
}

@(private)
Cross_Faded_Paint_Property_Binder_Kind_Constant :: struct($T: typeid) {
	constant: mln_style.Faded(T), // Owned.
}

@(private)
Cross_Faded_Paint_Property_Binder_Kind_Composite :: struct($T: typeid) {
	expression:      mln_style.Property_Expression(T), // Owned.
	default_value:   T, // Owned.
	zoom_range:      mln_style.Range(f32),
	vertex_data:     Interleaved_Vertex_Data,
	// The number of vertices that `populate` has written. It lags the buffer's
	// count when a feature's patterns are missing, so the next feature's
	// pattern also covers those vertices.
	populated_count: int `wire:"skip"`,
}

// Returns memory from `allocator`; free it with
// `cross_faded_paint_property_binder_kind_destroy`.
@(private, require_results)
cross_faded_paint_property_binder_kind_clone :: proc(
	self: ^Cross_Faded_Paint_Property_Binder_Kind($T),
	allocator := context.allocator,
) -> Cross_Faded_Paint_Property_Binder_Kind(T) {
	switch &v in self {
	case Cross_Faded_Paint_Property_Binder_Kind_Constant(T):
		return Cross_Faded_Paint_Property_Binder_Kind_Constant(T) {
			constant = mln_style.faded_clone(&v.constant, allocator),
		}
	case Cross_Faded_Paint_Property_Binder_Kind_Composite(T):
		return Cross_Faded_Paint_Property_Binder_Kind_Composite(T) {
			expression = mln_style.property_expression_clone(&v.expression, allocator),
			default_value = mln_style.converted_value_clone(&v.default_value, allocator),
			zoom_range = v.zoom_range,
			vertex_data = v.vertex_data,
			populated_count = v.populated_count,
		}
	}
	return {}
}

// What the kind owns came from `allocator`.
@(private)
cross_faded_paint_property_binder_kind_destroy :: proc(
	self: ^Cross_Faded_Paint_Property_Binder_Kind($T),
	allocator := context.allocator,
) {
	switch &v in self {
	case Cross_Faded_Paint_Property_Binder_Kind_Constant(T):
		mln_style.faded_destroy(&v.constant, allocator)
	case Cross_Faded_Paint_Property_Binder_Kind_Composite(T):
		mln_style.property_expression_destroy(&v.expression, allocator)
		mln_style.converted_value_destroy(&v.default_value, allocator)
	}
	self^ = {}
}

@(private = "file")
cross_faded_paint_property_binder_kind_vertex_offset :: proc(
	self: ^Cross_Faded_Paint_Property_Binder_Kind($T),
) -> (
	offset: int,
	ok: bool,
) {
	switch &v in self {
	case Cross_Faded_Paint_Property_Binder_Kind_Constant(T):
	case Cross_Faded_Paint_Property_Binder_Kind_Composite(T):
		return interleaved_vertex_data_offset(v.vertex_data)
	}
	return
}

// The binder of a `*-pattern` property. Both cross-fade endpoints read the same
// atlas rectangle and pixel ratio. Vertex attributes store the rectangle in four
// `u16`s. A feature row uses four floats so a texture fetch preserves every
// coordinate exactly.
//
// `T` is `mln_style.Expression_Image`. Free it with
// `cross_faded_paint_property_binder_destroy`.
// derive(Wire)
Cross_Faded_Paint_Property_Binder :: struct($T: typeid) {
	paint_property_binder_base: Paint_Property_Binder_Base `wire:"skip"`, // set by `cross_faded_paint_property_binder_default`
	kind:                       Cross_Faded_Paint_Property_Binder_Kind(T), // Owned.
	rows:                       bool, // whether `buffer` holds feature rows
	allocator:                  runtime.Allocator, // the kind's
}

// A binder of no image, which the generated
// `cross_faded_paint_property_binder_read` starts from: it sets the interface,
// which isn't written.
@(require_results)
cross_faded_paint_property_binder_default :: proc(
	$T: typeid,
	allocator := context.allocator,
) -> Cross_Faded_Paint_Property_Binder(T) where T ==
	mln_style.Expression_Image {
	return {paint_property_binder_base = {&cross_faded_paint_property_binder_vtable}, allocator = allocator}
}

// Returns memory from `allocator`; free it with
// `cross_faded_paint_property_binder_destroy`.
@(require_results)
cross_faded_paint_property_binder_clone :: proc(
	self: ^Cross_Faded_Paint_Property_Binder($T),
	allocator := context.allocator,
) -> Cross_Faded_Paint_Property_Binder(T) {
	return {
		paint_property_binder_base = self.paint_property_binder_base,
		kind = cross_faded_paint_property_binder_kind_clone(&self.kind, allocator),
		rows = self.rows,
		allocator = allocator,
	}
}

cross_faded_paint_property_binder_destroy :: proc(self: ^Cross_Faded_Paint_Property_Binder($T)) {
	cross_faded_paint_property_binder_kind_destroy(&self.kind, self.allocator)
	self^ = {}
}

// The size of a pattern vertex: the image's four `u16`s, then its pixel
// ratio.
@(private = "file")
PATTERN_VERTEX_SIZE :: PATTERN_PIXEL_RATIO_OFFSET + size_of(f32)

// Where a pattern vertex holds its image's pixel ratio.
@(private = "file")
PATTERN_PIXEL_RATIO_OFFSET :: 4 * size_of(u16)

// A pattern vertex of `tlbr`, an image's place in its atlas, and its
// `pixel_ratio`.
@(private = "file")
pattern_vertex :: proc(tlbr: [4]u16, pixel_ratio: f32) -> [PATTERN_VERTEX_SIZE]u8 {
	tlbr, pixel_ratio := tlbr, pixel_ratio
	vertex: [PATTERN_VERTEX_SIZE]u8
	copy(vertex[:PATTERN_PIXEL_RATIO_OFFSET], slice.to_bytes(tlbr[:]))
	copy(vertex[PATTERN_PIXEL_RATIO_OFFSET:], mem.ptr_to_bytes(&pixel_ratio))
	return vertex
}

// The binder of `value`, a pattern property evaluated for a tile at
// `zoom`. Copies what it keeps. Returns memory from `allocator`; free it with
// `cross_faded_paint_property_binder_destroy`.
@(require_results)
cross_faded_paint_property_binder_make :: proc(
	$T: typeid,
	value: ^mln_style.Evaluated(T),
	zoom: f32,
	allocator := context.allocator,
) -> Cross_Faded_Paint_Property_Binder(T) where T ==
	mln_style.Expression_Image {
	kind: Cross_Faded_Paint_Property_Binder_Kind(T)
	switch &v in value {
	case T:
		kind = Cross_Faded_Paint_Property_Binder_Kind_Constant(T) {
			constant = {
				from = mln_style.converted_value_clone(&v, allocator),
				to = mln_style.converted_value_clone(&v, allocator),
			},
		}
	case mln_style.Faded(T):
		kind = Cross_Faded_Paint_Property_Binder_Kind_Constant(T) {
			constant = mln_style.faded_clone(&v, allocator),
		}
	case mln_style.Evaluated_Per_Feature(T):
		kind = Cross_Faded_Paint_Property_Binder_Kind_Composite(T) {
			expression = mln_style.property_expression_clone(&v.expression, allocator),
			default_value = mln_style.converted_value_clone(&v.default, allocator),
			zoom_range = {min = zoom, max = zoom + 1.0},
			vertex_data = Interleaved_Vertex_Data_Uninitialized{},
		}
	case ^mln_style.Evaluated_Transition(T):
		// Patterns have no value between two.
		return cross_faded_paint_property_binder_make(T, &v.to, zoom, allocator)
	}
	return {
		paint_property_binder_base = {&cross_faded_paint_property_binder_vtable},
		kind = kind,
		allocator = allocator,
	}
}

// Whether the image expression depends on zoom.
@(require_results)
cross_faded_paint_property_binder_is_interpolated :: proc(self: ^Cross_Faded_Paint_Property_Binder($T)) -> bool {
	composite, ok := &self.kind.(Cross_Faded_Paint_Property_Binder_Kind_Composite(T))
	return ok && !composite.expression.base.is_zoom_constant
}

// Places the pattern in a feature row: a whole texel for the rectangle followed
// by one scalar for its pixel ratio. A constant takes no place.
cross_faded_paint_property_binder_set_row_field :: proc(
	self: ^Cross_Faded_Paint_Property_Binder($T),
	buffer: ^Interleaved_Vertex_Buffer,
	source_only: bool,
) {
	composite, ok := &self.kind.(Cross_Faded_Paint_Property_Binder_Kind_Composite(T))
	if !ok {
		return
	}
	self.rows = true
	size := ROW_ALIGNMENT + (1 if source_only else 2) * size_of(f32)
	composite.vertex_data = Interleaved_Vertex_Data_Interleaved {
		offset = interleaved_vertex_buffer_extend_vertex_format(buffer, size, ROW_ALIGNMENT),
	}
}

// Adds the binder's vertex data to the vertex format; only the composite
// binder has any.
@(private = "file")
cross_faded_paint_property_binder_set_interleaved :: proc(
	base: ^Paint_Property_Binder_Base,
	buffer: ^Interleaved_Vertex_Buffer,
) {
	self := container_of(
		base,
		Cross_Faded_Paint_Property_Binder(mln_style.Expression_Image),
		"paint_property_binder_base",
	)
	composite, ok := &self.kind.(Cross_Faded_Paint_Property_Binder_Kind_Composite(mln_style.Expression_Image))
	if !ok {
		return
	}
	new_vertex_offset := interleaved_vertex_buffer_extend_vertex_format(buffer, PATTERN_VERTEX_SIZE, align_of(f32))
	if _, uninitialized := composite.vertex_data.(Interleaved_Vertex_Data_Uninitialized); uninitialized {
		composite.vertex_data = Interleaved_Vertex_Data_Interleaved {
			offset = new_vertex_offset,
		}
	}
}

@(private = "file")
cross_faded_paint_property_binder_binder_vertex_count :: proc(
	base: ^Paint_Property_Binder_Base,
	buffer: ^Interleaved_Vertex_Buffer,
) -> int {
	self := container_of(
		base,
		Cross_Faded_Paint_Property_Binder(mln_style.Expression_Image),
		"paint_property_binder_base",
	)
	_, placed := cross_faded_paint_property_binder_kind_vertex_offset(&self.kind)
	return buffer.vertex_count if placed else 0
}

// A pattern's place is known to the layout alone, which resolves its images.
@(private = "file")
cross_faded_paint_property_binder_repopulates :: proc(base: ^Paint_Property_Binder_Base) -> bool {
	self := container_of(
		base,
		Cross_Faded_Paint_Property_Binder(mln_style.Expression_Image),
		"paint_property_binder_base",
	)
	_, constant := self.kind.(Cross_Faded_Paint_Property_Binder_Kind_Constant(mln_style.Expression_Image))
	return constant
}

// Writes the pattern of `cx.feature` into `buffer` for the vertices up to
// `cx.length`; `cx.pattern_dependencies` is nil for a feature without one.
@(private = "file")
cross_faded_paint_property_binder_populate :: proc(
	base: ^Paint_Property_Binder_Base,
	buffer: ^Interleaved_Vertex_Buffer,
	cx: ^Populate_Context,
) {
	self := container_of(
		base,
		Cross_Faded_Paint_Property_Binder(mln_style.Expression_Image),
		"paint_property_binder_base",
	)
	composite, ok := &self.kind.(Cross_Faded_Paint_Property_Binder_Kind_Composite(mln_style.Expression_Image))
	if !ok {
		return
	}
	interleaved, placed := composite.vertex_data.(Interleaved_Vertex_Data_Interleaved)
	if !placed {
		return
	}
	// The default empty pattern has no entry in the atlas.
	rect: [4]u16
	ratio: f32 = 1.0
	if dependencies := cx.pattern_dependencies; dependencies != nil && dependencies.mid != "" {
		// Only the middle pattern reaches the GPU, but a feature needs all
		// three.
		positions := cx.pattern_positions
		image_mid, has_mid := &positions[dependencies.mid]
		if !has_mid || dependencies.min not_in positions || dependencies.max not_in positions {
			return
		}
		rect, ratio = image_position_tlbr(image_mid), image_mid.pixel_ratio
	}
	vertices := support.Range(int){composite.populated_count, cx.length}
	if self.rows {
		row := [5]f32{f32(rect[0]), f32(rect[1]), f32(rect[2]), f32(rect[3]), ratio}
		interleaved_vertex_buffer_fill(buffer, vertices, interleaved.offset, slice.to_bytes(row[:]))
	} else {
		vertex := pattern_vertex(rect, ratio)
		interleaved_vertex_buffer_fill(buffer, vertices, interleaved.offset, vertex[:])
	}
	composite.populated_count = max(composite.populated_count, cx.length)
}

// The zoom interpolation factors, always (0, 0) for pattern binders.
@(require_results)
cross_faded_paint_property_binder_interpolation_factor :: proc(
	self: ^Cross_Faded_Paint_Property_Binder(mln_style.Expression_Image),
	_current_zoom: f32,
) -> (
	from: f32,
	to: f32,
) {
	return 0.0, 0.0
}

// Where the property's attribute `index` reads the pattern values in the
// paint values' vertices: the from (0) and to (1) attributes read the same place
// in the atlas, and the third its pixel ratio. Not ok without values.
@(private = "file")
cross_faded_paint_property_binder_attribute :: proc(
	base: ^Paint_Property_Binder_Base,
	_buffer: ^Interleaved_Vertex_Buffer,
	index: int,
) -> (
	format: mln_gfx.Attribute_Data_Type,
	offset: u32,
	ok: bool,
) {
	self := container_of(
		base,
		Cross_Faded_Paint_Property_Binder(mln_style.Expression_Image),
		"paint_property_binder_base",
	)
	vertex_offset := cross_faded_paint_property_binder_kind_vertex_offset(&self.kind) or_return
	switch index {
	case 0, 1:
		return .Float4 if self.rows else .U_Short4, u32(vertex_offset), true
	case:
		if self.rows {
			return .Float, u32(vertex_offset + ROW_ALIGNMENT), true
		}
		return .Float, u32(vertex_offset + PATTERN_PIXEL_RATIO_OFFSET), true
	}
}

// Inputs for populating paint property binders for a single feature's vertices.
// Stack-built; never stored.
Populate_Context :: struct {
	feature:              ^mln_style.Geometry_Tile_Feature, // Borrowed: valid until the call it is passed to returns.
	length:               int,
	index:                int,
	pattern_positions:    ^Image_Positions, // Borrowed: valid until the call it is passed to returns.
	pattern_dependencies: ^Pattern_Dependency, // Borrowed: valid until the call it is passed to returns. May be nil.
	canonical:            ^mln_style.Canonical_Tile_ID, // Borrowed: valid until the call it is passed to returns.
	world:                ^mln_style.World_Mapping, // Borrowed: valid until the call it is passed to returns.
	formatted_section:    ^mln_style.Expression_Value, // Borrowed: valid until the call it is passed to returns.
}

// Where a tile's binders write their values again. Stack-built; never stored.
Repaint_Tile :: struct {
	// The tile's zoom.
	zoom:      f32,
	canonical: ^mln_style.Canonical_Tile_ID, // Borrowed: valid until the call it is passed to returns.
	world:     ^mln_style.World_Mapping, // Borrowed: valid until the call it is passed to returns.
	// The layer of the tile's data that has the features.
	layer:     ^Tile_Layer, // Borrowed: valid until the call it is passed to returns.
	// The states of the layer's features; nil for none.
	states:    ^Feature_States, // Borrowed: valid until the call it is passed to returns.
}

// The source feature of each indexed row, including formatted text overrides.
//
// Free it with `row_features_destroy`.
// derive(Wire)
Row_Features :: struct {
	indexes:  [dynamic]u32, // Owned.
	sections: [dynamic]Row_Section, // Owned, each from the array's allocator.
}

// The overrides of the formatted section that the row `row` is of.
// derive(Wire)
Row_Section :: struct {
	row:   u32,
	value: mln_style.Expression_Value, // Owned.
}

// The features of no row, whose lists grow in memory from `allocator`.
@(require_results)
row_features_default :: proc(allocator := context.allocator) -> Row_Features {
	return {indexes = make([dynamic]u32, allocator), sections = make([dynamic]Row_Section, allocator)}
}

// Returns memory from `allocator`; free it with `row_features_destroy`.
@(require_results)
row_features_clone :: proc(self: ^Row_Features, allocator := context.allocator) -> Row_Features {
	clone := Row_Features {
		indexes  = slice.clone_to_dynamic(self.indexes[:], allocator),
		sections = make([dynamic]Row_Section, 0, len(self.sections), allocator),
	}
	for &section in self.sections {
		append(&clone.sections, Row_Section{section.row, mln_style.expression_value_clone(&section.value, allocator)})
	}
	return clone
}

row_features_destroy :: proc(self: ^Row_Features) {
	delete(self.indexes)
	for &section in self.sections {
		mln_style.expression_value_destroy(&section.value, self.sections.allocator)
	}
	delete(self.sections)
	self^ = {}
}

// Records `cx`'s feature and section as those of the next row.
row_features_record :: proc(self: ^Row_Features, cx: ^Populate_Context) {
	if section_overrides(cx.formatted_section) {
		append(
			&self.sections,
			Row_Section {
				u32(len(self.indexes)),
				mln_style.expression_value_clone(cx.formatted_section, self.sections.allocator),
			},
		)
	}
	append(&self.indexes, u32(cx.index))
}

// Calls `write` for the feature of each row in order, read again from `tile`'s
// data, with the row as `Populate_Context.length` and no pattern. False: a
// feature can't be read, and `write` wasn't called for its row or later ones.
@(require_results)
row_features_visit :: proc(
	self: ^Row_Features,
	tile: ^Repaint_Tile,
	write: proc(data: ^$D, cx: ^Populate_Context),
	data: ^D,
) -> bool {
	positions: Image_Positions
	section := 0
	for index, row in self.indexes {
		cx := Populate_Context {
			length            = row + 1,
			index             = int(index),
			pattern_positions = &positions,
			canonical         = tile.canonical,
			world             = tile.world,
		}
		if section < len(self.sections) && int(self.sections[section].row) == row {
			cx.formatted_section = &self.sections[section].value
			section += 1
		}
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		feature, err := tile_layer_feature(tile.layer, int(index), context.temp_allocator)
		if err != nil {
			return false
		}
		defer tile_data_feature_destroy(&feature)
		cx.feature = &feature.geometry_tile_feature
		write(data, &cx)
	}
	return true
}

// What a layer's set of binders and `bind_paint_property` do
// with either binder enum.
//
// An interface, which a binder embeds as its field
// `paint_property_binder_base`, the name that derive_gen's code reads, and
// finds itself from with `container_of`. Another package's binder embeds it and
// sets its own vtable.
Paint_Property_Binder_Base :: struct {
	vtable: ^Paint_Property_Binder_Base_VTable,
}

Paint_Property_Binder_Base_VTable :: struct {
	set_interleaved:          proc(self: ^Paint_Property_Binder_Base, buffer: ^Interleaved_Vertex_Buffer),
	// nil: true.
	repopulates:              proc(self: ^Paint_Property_Binder_Base) -> bool,
	populate:                 proc(
		self: ^Paint_Property_Binder_Base,
		buffer: ^Interleaved_Vertex_Buffer,
		cx: ^Populate_Context,
	),
	// nil: does nothing.
	update_vectors:           proc(
		self: ^Paint_Property_Binder_Base,
		buffer: ^Interleaved_Vertex_Buffer,
		states: ^Feature_States,
		layer: ^Tile_Layer,
	),
	// nil: false.
	depends_on_feature_state: proc(self: ^Paint_Property_Binder_Base) -> bool,
	// nil: whether the values depend on feature state.
	is_dynamic:               proc(self: ^Paint_Property_Binder_Base) -> bool,
	// nil: `.Unchanged`.
	step:                     proc(
		self: ^Paint_Property_Binder_Base,
		value: any,
		buffer: ^Interleaved_Vertex_Buffer,
	) -> Paint_Step,
	binder_vertex_count:      proc(self: ^Paint_Property_Binder_Base, buffer: ^Interleaved_Vertex_Buffer) -> int,
	attribute:                proc(
		self: ^Paint_Property_Binder_Base,
		buffer: ^Interleaved_Vertex_Buffer,
		index: int,
	) -> (
		format: mln_gfx.Attribute_Data_Type,
		offset: u32,
		ok: bool,
	),
}

// Places the binder's values in `buffer`'s interleaved vertex.
paint_property_binder_base_set_interleaved :: proc(
	self: ^Paint_Property_Binder_Base,
	buffer: ^Interleaved_Vertex_Buffer,
) {
	self.vtable.set_interleaved(self, buffer)
}

// Whether the binder needs only the source feature to populate a row.
@(require_results)
paint_property_binder_base_repopulates :: proc(self: ^Paint_Property_Binder_Base) -> bool {
	return self.vtable.repopulates == nil || self.vtable.repopulates(self)
}

// Writes the values of `cx.feature`, the feature at `cx.index`, into
// `buffer` for the vertices up to `cx.length`.
paint_property_binder_base_populate :: proc(
	self: ^Paint_Property_Binder_Base,
	buffer: ^Interleaved_Vertex_Buffer,
	cx: ^Populate_Context,
) {
	self.vtable.populate(self, buffer, cx)
}

// Rewrites the vertex data that depends on feature state. The default,
// for the constant and cross-faded binders, does nothing.
paint_property_binder_base_update_vectors :: proc(
	self: ^Paint_Property_Binder_Base,
	buffer: ^Interleaved_Vertex_Buffer,
	states: ^Feature_States,
	layer: ^Tile_Layer,
) {
	if self.vtable.update_vectors != nil {
		self.vtable.update_vectors(self, buffer, states, layer)
	}
}

// True if a feature state change rewrites this binder's vertex data.
paint_property_binder_base_depends_on_feature_state :: proc(self: ^Paint_Property_Binder_Base) -> bool {
	if self.vtable.depends_on_feature_state != nil {
		return self.vtable.depends_on_feature_state(self)
	}
	return false
}

// Whether time or feature state can change the binder's values in place.
@(require_results)
paint_property_binder_base_is_dynamic :: proc(self: ^Paint_Property_Binder_Base) -> bool {
	if self.vtable.is_dynamic != nil {
		return self.vtable.is_dynamic(self)
	}
	return paint_property_binder_base_depends_on_feature_state(self)
}

// Advances a transition of the binder's values to `value`, the property's
// `mln_style.Evaluated` of the binder's type for the frame, in the rows that
// `buffer` holds. Patterns and dash arrays have no values between two: their
// binders have nothing to advance.
paint_property_binder_base_step :: proc(
	self: ^Paint_Property_Binder_Base,
	value: any,
	buffer: ^Interleaved_Vertex_Buffer,
) -> Paint_Step {
	return self.vtable.step(self, value, buffer) if self.vtable.step != nil else .Unchanged
}

// The number of vertices whose values `buffer` holds for the binder.
paint_property_binder_base_binder_vertex_count :: proc(
	self: ^Paint_Property_Binder_Base,
	buffer: ^Interleaved_Vertex_Buffer,
) -> int {
	return self.vtable.binder_vertex_count(self, buffer)
}

// How the binder's attribute `index`, in the order of the attribute
// names that its field's `attributes` tag gives it, reads its values in a vertex
// of `buffer`: its format and offset; not ok for a constant.
paint_property_binder_base_attribute :: proc(
	self: ^Paint_Property_Binder_Base,
	buffer: ^Interleaved_Vertex_Buffer,
	index: int,
) -> (
	format: mln_gfx.Attribute_Data_Type,
	offset: u32,
	ok: bool,
) {
	return self.vtable.attribute(self, buffer, index)
}

// The `Paint_Property_Binder_Base` vtable of `Paint_Property_Binder(T)`.
@(private = "file")
paint_property_binder_vtable :: proc($T: typeid) -> ^Paint_Property_Binder_Base_VTable {
	@(static, rodata)
	vtable := Paint_Property_Binder_Base_VTable {
		// Adds the binder's zoom-interpolated vertex to the vertex format. The
		// constant binder has no vertex data and does nothing.
		//
		// A source function writes only its first `binder_value_dimensions(T)` floats
		// and its attribute reads only those, but it keeps room for both zoom stops:
		// the shaders that pull paint values from the vertices by offset (fill
		// outlines, fill-extrusion walls) read `2 * binder_value_dimensions(T)` floats
		// of every property and mix them by the property's interpolation factor,
		// which is 0 for a source function, so the unused floats must be there
		// and finite.
		set_interleaved = proc(base: ^Paint_Property_Binder_Base, buffer: ^Interleaved_Vertex_Buffer) {
			self := container_of(base, Paint_Property_Binder(T), "paint_property_binder_base")
			vertex_data := paint_property_binder_kind_vertex_data(&self.kind)
			if vertex_data == nil {
				return
			}
			new_vertex_offset := interleaved_vertex_buffer_extend_vertex_format(
				buffer,
				2 * binder_value_dimensions(T) * size_of(f32),
				align_of(f32),
			)
			if _, uninitialized := vertex_data.(Interleaved_Vertex_Data_Uninitialized); uninitialized {
				vertex_data^ = Interleaved_Vertex_Data_Interleaved {
					offset = new_vertex_offset,
				}
			}
		},
		// Writes the values of `cx.feature`, the feature at `cx.index`, into
		// `buffer` for the vertices up to `cx.length`.
		populate = proc(base: ^Paint_Property_Binder_Base, buffer: ^Interleaved_Vertex_Buffer, cx: ^Populate_Context) {
			self := container_of(base, Paint_Property_Binder(T), "paint_property_binder_base")
			vertex_offset, placed := paint_property_binder_kind_vertex_offset(&self.kind)
			if !placed {
				return
			}
			// The evaluated values live in temp memory.
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD(ignore = self.allocator == context.temp_allocator)
			vertices := support.Range(int){paint_property_binder_vertex_count(self, buffer), cx.length}
			inputs := populate_inputs(cx)
			expression: ^mln_style.Property_Expression(T)
			feature_map: ^^Feature_Vertex_Ranges
			switch &v in self.kind {
			case Paint_Property_Binder_Kind_Constant(T):
				return
			case ^Paint_Property_Binder_Kind_Animated(T):
				animation_cache(v, inputs, vertices.start)
				if value, ok := animation_mix(v, vertices.start); ok {
					paint_property_binder_write_row(self, buffer, vertices, vertex_offset, value)
				}
				for &column in v.columns {
					if .Feature_State in mln_style.evaluated_dependencies(&column.endpoint) {
						feature_vertex_ranges_record(&v.feature_map, cx, vertices.start, self.allocator)
						break
					}
				}
				return
			case Paint_Property_Binder_Kind_Source_Function(T):
				evaluated := evaluate_at(&v.expression, inputs, nil, &v.default_value)
				paint_property_binder_write_row(self, buffer, vertices, vertex_offset, evaluated)
				expression, feature_map = &v.expression, &v.feature_map
			case Paint_Property_Binder_Kind_Composite_Function(T):
				min_ := evaluate_at(&v.expression, inputs, f64(v.zoom_range.min), &v.default_value)
				max_ := evaluate_at(&v.expression, inputs, f64(v.zoom_range.max), &v.default_value)
				paint_property_statistics_add(&self.statistics, min_)
				paint_property_statistics_add(&self.statistics, max_)
				value := binder_value_zoom_stop_values(min_, max_)
				values := value[:2 * binder_value_dimensions(T)]
				interleaved_vertex_buffer_fill(buffer, vertices, vertex_offset, slice.to_bytes(values))
				expression, feature_map = &v.expression, &v.feature_map
			}
			if mln_style.expr_has(&expression.base.expression.expr, .Feature_State) {
				feature_vertex_ranges_record(feature_map, cx, vertices.start, self.allocator)
			}
		},
		update_vectors = proc(
			base: ^Paint_Property_Binder_Base,
			buffer: ^Interleaved_Vertex_Buffer,
			states: ^Feature_States,
			layer: ^Tile_Layer,
		) {
			self := container_of(base, Paint_Property_Binder(T), "paint_property_binder_base")
			offset, placed := paint_property_binder_kind_vertex_offset(&self.kind)
			if !placed {
				return
			}
			Write_Env :: struct {
				self:   ^Paint_Property_Binder(T),
				buffer: ^Interleaved_Vertex_Buffer,
				offset: int,
			}
			env := Write_Env{self, buffer, offset}
			if animation, animated := self.kind.(^Paint_Property_Binder_Kind_Animated(T)); animated {
				if animation.feature_map == nil {
					return
				}
				feature_vertex_ranges_visit(animation.feature_map, states, layer, {
					call = proc(env: rawptr, vertices: support.Range(int), inputs: mln_style.Evaluation_Context) {
						env := (^Write_Env)(env)
						animation, ok := env.self.kind.(^Paint_Property_Binder_Kind_Animated(T))
						if !ok {
							return
						}
						animation_cache(animation, inputs, vertices.start)
						if value, shown := animation_mix(animation, vertices.start); shown {
							paint_property_binder_write_row(env.self, env.buffer, vertices, env.offset, value)
						}
					},
					env = &env,
				})
				return
			}
			paint_property_binder_kind_update(
				&self.kind,
				states,
				layer,
				proc(vertices: support.Range(int), min_: T, max_: Maybe(T), env: ^Write_Env) {
					if stop, ok := max_.?; ok {
						paint_property_statistics_add(&env.self.statistics, min_)
						paint_property_statistics_add(&env.self.statistics, stop)
						value := binder_value_zoom_stop_values(min_, stop)
						values := value[:2 * binder_value_dimensions(T)]
						interleaved_vertex_buffer_fill(env.buffer, vertices, env.offset, slice.to_bytes(values))
					} else {
						paint_property_binder_write_row(env.self, env.buffer, vertices, env.offset, min_)
					}
				},
				&env,
			)
		},
		depends_on_feature_state = proc(base: ^Paint_Property_Binder_Base) -> bool {
			self := container_of(base, Paint_Property_Binder(T), "paint_property_binder_base")
			return paint_property_binder_kind_depends_on_feature_state(&self.kind)
		},
		is_dynamic = proc(base: ^Paint_Property_Binder_Base) -> bool {
			self := container_of(base, Paint_Property_Binder(T), "paint_property_binder_base")
			_, animated := self.kind.(^Paint_Property_Binder_Kind_Animated(T))
			return animated || paint_property_binder_kind_depends_on_feature_state(&self.kind)
		},
		step = proc(base: ^Paint_Property_Binder_Base, value: any, buffer: ^Interleaved_Vertex_Buffer) -> Paint_Step {
			self := container_of(base, Paint_Property_Binder(T), "paint_property_binder_base")
			assert(value.id == mln_style.Evaluated(T))
			value := (^mln_style.Evaluated(T))(value.data)
			animation, animated := self.kind.(^Paint_Property_Binder_Kind_Animated(T))
			if !animated {
				_, transition := value.(^mln_style.Evaluated_Transition(T))
				return .Rebuild if transition else .Unchanged
			}
			offset, placed := interleaved_vertex_data_offset(animation.vertex_data)
			if !placed || !animation_advance(animation, value) {
				return .Rebuild
			}
			self.statistics = {}
			for row in 0 ..< buffer.vertex_count {
				if mixed, ok := animation_mix(animation, row); ok {
					paint_property_binder_write_row(self, buffer, {row, row + 1}, offset, mixed)
				}
			}
			return .Updated
		},
		binder_vertex_count = proc(base: ^Paint_Property_Binder_Base, buffer: ^Interleaved_Vertex_Buffer) -> int {
			self := container_of(base, Paint_Property_Binder(T), "paint_property_binder_base")
			return paint_property_binder_vertex_count(self, buffer)
		},
		attribute = proc(
			base: ^Paint_Property_Binder_Base,
			buffer: ^Interleaved_Vertex_Buffer,
			_index: int,
		) -> (
			format: mln_gfx.Attribute_Data_Type,
			offset: u32,
			ok: bool,
		) {
			self := container_of(base, Paint_Property_Binder(T), "paint_property_binder_base")
			return paint_property_binder_apply_paint_property(self, buffer)
		},
	}
	return &vtable
}

// The procs for feature state, which the binder never reads, are nil.
@(private = "file", rodata)
cross_faded_paint_property_binder_vtable := Paint_Property_Binder_Base_VTable {
	set_interleaved     = cross_faded_paint_property_binder_set_interleaved,
	repopulates         = cross_faded_paint_property_binder_repopulates,
	populate            = cross_faded_paint_property_binder_populate,
	binder_vertex_count = cross_faded_paint_property_binder_binder_vertex_count,
	attribute           = cross_faded_paint_property_binder_attribute,
}

// How a program reads a layer's data-driven paint values
// (`Paint_Binders_Type`): the vertices of the values it reads as attributes, and
// the properties it reads from uniforms instead, which pick its variant
// (`resources_shader_key`).
//
// Free it with `paint_attributes_destroy`.
Paint_Attributes :: struct {
	// The values' vertices, which a mesh reads beside its own
	// (`Mesh_Desc.vertices`, or `instances` for a draw of instances); nil where
	// it reads none.
	vertices:       Maybe(Vertex_Binding), // Owned.
	// Additional bounded-stride vertex bindings for keyed map paint properties
	// selected by a draw.
	extra_vertices: [dynamic]Vertex_Binding, // Owned, each.
	uniforms:       Uniforms,
}

// Bindings of the same buffers. Returns memory from `allocator`; free it with
// `paint_attributes_destroy`.
@(require_results)
paint_attributes_clone :: proc(self: ^Paint_Attributes, allocator := context.allocator) -> Paint_Attributes {
	clone := Paint_Attributes {
		extra_vertices = make([dynamic]Vertex_Binding, 0, len(self.extra_vertices), allocator),
		uniforms       = self.uniforms,
	}
	if binding, ok := &self.vertices.?; ok {
		clone.vertices = vertex_binding_clone(binding, allocator)
	}
	for &binding in self.extra_vertices {
		append(&clone.extra_vertices, vertex_binding_clone(&binding, allocator))
	}
	return clone
}

paint_attributes_destroy :: proc(self: ^Paint_Attributes) {
	if binding, ok := &self.vertices.?; ok {
		vertex_binding_destroy(binding)
	}
	support.destroy_list(&self.extra_vertices, vertex_binding_destroy)
	self^ = {}
}

// The underlying paint vertex buffer, if any attribute reads from it, else nil.
// Borrowed: valid while `self` is.
@(require_results)
paint_attributes_buffer :: proc(self: ^Paint_Attributes) -> ^Vertex_Buffer {
	binding, ok := &self.vertices.?
	return &binding.buffer if ok else nil
}

// Iterates every vertex binding of some paint attributes: `for binding in
// paint_attributes_bindings_next(&it)`.
Paint_Attributes_Bindings_Iter :: struct {
	attributes: ^Paint_Attributes, // Borrowed: valid until the iteration ends.
	index:      int,
}

// Every vertex binding carried by these paint attributes. Borrows `self`.
@(require_results)
paint_attributes_bindings :: proc(self: ^Paint_Attributes) -> Paint_Attributes_Bindings_Iter {
	return {attributes = self}
}

// The next binding: `vertices`, then each of `extra_vertices`. Borrowed: valid
// while the attributes are.
paint_attributes_bindings_next :: proc(it: ^Paint_Attributes_Bindings_Iter) -> (binding: ^Vertex_Binding, ok: bool) {
	attributes := it.attributes
	if it.index == 0 {
		it.index = 1
		if vertices, has_vertices := &attributes.vertices.?; has_vertices {
			return vertices, true
		}
	}
	if it.index - 1 >= len(attributes.extra_vertices) {
		return nil, false
	}
	binding = &attributes.extra_vertices[it.index - 1]
	it.index += 1
	return binding, true
}

// Adds `binder`'s values in `buffer`, the interleaved vertex of the paint
// values, as the attributes `attributes` to `read`, or records the
// properties of those names in `uniforms` where the property is constant
// or has no values. The names are static.
bind_paint_property :: proc(
	binder: ^Paint_Property_Binder_Base,
	buffer: ^Interleaved_Vertex_Buffer,
	attributes: []string,
	is_constant: bool,
	read: ^[dynamic]Vertex_Attribute,
	uniforms: ^Uniforms,
) {
	if is_constant || paint_property_binder_base_binder_vertex_count(binder, buffer) == 0 {
		for attribute in attributes {
			uniforms_insert(uniforms, attribute)
		}
		return
	}
	for name, index in attributes {
		format, offset := paint_property_binder_base_attribute(binder, buffer, index) or_continue
		append(read, Vertex_Attribute{name = name, format = format, offset = offset})
	}
}

// The attributes `read` of `vertices`, the vertices of `buffer` or nil, and
// `uniforms`: what a layer's set of binders binds. Takes ownership of `read`;
// the result holds a handle of its own to `vertices`. Free it with
// `paint_attributes_destroy`; its `extra_vertices` grow in memory from
// `allocator`.
@(require_results)
paint_attributes :: proc(
	buffer: ^Interleaved_Vertex_Buffer,
	vertices: ^Vertex_Buffer,
	read: [dynamic]Vertex_Attribute,
	uniforms: Uniforms,
	allocator := context.allocator,
) -> Paint_Attributes {
	attributes := Paint_Attributes {
		extra_vertices = make([dynamic]Vertex_Binding, allocator),
		uniforms       = uniforms,
	}
	if vertices != nil && len(read) != 0 {
		// `vertices` were made of `buffer`, which counts them.
		assert(vertices.count / max(buffer.stride, 1) == buffer.vertex_count)
		attributes.vertices = vertex_binding_make(vertices, u32(buffer.stride), read)
	} else {
		delete(read)
	}
	return attributes
}

// A layer type's binders of its data-driven paint properties, one per
// property, sharing one `Interleaved_Vertex_Buffer`: what
// `derive(PaintPropertyBinders(..))` declares.
//
// Each layer type has one, `<binders>_type`, which lives as long as the
// process: `B` is the binders' struct and `P` the evaluated paint values whose
// data-driven properties the binders write. Generic code takes it as a
// parameter `binders_type`.
Paint_Binders_Type :: struct($B, $P: typeid) {
	// The binders of `paint` in a tile at `zoom`, whose memory is from
	// `context.allocator`.
	new:                      proc(paint: ^P, zoom: f32) -> B `debug:"new"`,
	// Binders of `paint`'s values, with rows of the same features read again from
	// `tile`'s data; not ok where layout owns what the values need. Their memory is
	// from `context.allocator`. nil: never ok.
	repaint:                  proc(self: ^B, paint: ^P, tile: ^Repaint_Tile) -> (next: B, ok: bool),
	// Takes ownership of `next`, which `repaint` made, and keeps the features of
	// the geometry's rows. nil where `repaint` is.
	replace_rows:             proc(self: ^B, next: B),
	// The interleaved values in the order the layout populated them. Borrowed:
	// valid while the binders live.
	vertices:                 proc(self: ^B) -> ^Interleaved_Vertex_Buffer,
	// Writes the values of `cx.feature`, the feature at `cx.index` of the tile
	// `cx.canonical` of the world square of `cx.world`, in its text's formatted
	// section `cx.formatted_section`, with the images of its patterns
	// `cx.pattern_dependencies` among `cx.pattern_positions`, into the vertices
	// up to `cx.length`.
	populate:                 proc(self: ^B, cx: ^Populate_Context),
	// Rewrites the values that read feature state for `states`, the states
	// of the features of `layer`.
	feature_state:            proc(self: ^B, states: ^Feature_States, layer: ^Tile_Layer),
	// Whether a feature state change rewrites any of the binder's values.
	depends_on_feature_state: proc(self: ^B) -> bool,
	// Whether the bucket must keep the values for later edits. nil: whether they
	// depend on feature state (`paint_binders_type_is_dynamic`).
	is_dynamic:               proc(self: ^B) -> bool,
	// Advances all active transitions to `paint`'s values without changing the
	// row layout. nil: `.Unchanged`.
	step:                     proc(self: ^B, paint: ^P) -> Paint_Step,
	// Visits every paint vertex buffer owned by these binders, paired with
	// whether that stream can change in place. `f` is borrowed for the call. nil:
	// visits `vertices` with `is_dynamic`.
	visit_vertices:           proc(
		self: ^B,
		f: support.Closure(proc(env: rawptr, vertices: ^Interleaved_Vertex_Buffer, dynamic_: bool)),
	),
	// A copy of the binders.
	clone:                    proc(self: ^B, allocator := context.allocator) -> B,
	// Destroys the binders.
	destroy:                  proc(self: ^B),
	// The binders' wire format. `read` makes them from `context.allocator`.
	write:                    proc(self: ^B, w: ^mln_wire.Writer),
	read:                     proc(r: ^mln_wire.Reader) -> (value: B, ok: bool),
}

// Whether the bucket of `binders` must keep their values for later edits.
@(private, require_results)
paint_binders_type_is_dynamic :: proc(self: ^Paint_Binders_Type($B, $P), binders: ^B) -> bool {
	return self.is_dynamic(binders) if self.is_dynamic != nil else self.depends_on_feature_state(binders)
}

// A set of binders `P` for each layer of a layout's group, which their
// bucket holds.
//
// The procs that need more of `P` than its destroy take its table, a
// `^Paint_Binders_Type(P, V)`. Free it with `layer_binders_destroy`.
Layer_Binders :: struct($P: typeid) {
	// Each layer's id and binders, in the group's order. The ids are from the
	// array's allocator.
	layers:    [dynamic]Layer_Binders_Layer(P), // Owned.
	// Drops a layer's binders; nil when `P` owns nothing.
	destroy_p: proc(binders: ^P),
}

// A layer's id and its binders.
Layer_Binders_Layer :: struct($P: typeid) {
	id:      string, // Owned.
	binders: P, // Owned.
}

// A copy whose binders are `clone_p` of `self`'s: the `clone` of their
// `Paint_Binders_Type`, or nil where a plain copy will do. Returns memory from
// `allocator`; free it with `layer_binders_destroy`.
@(require_results)
layer_binders_clone :: proc(
	self: ^Layer_Binders($P),
	clone_p: proc(binders: ^P, allocator := context.allocator) -> P,
	allocator := context.allocator,
) -> Layer_Binders(P) {
	clone := layer_binders_default(P, self.destroy_p, allocator)
	reserve(&clone.layers, len(self.layers))
	for &layer in self.layers {
		append(
			&clone.layers,
			Layer_Binders_Layer(P) {
				strings.clone(layer.id, allocator),
				clone_p(&layer.binders, allocator) if clone_p != nil else layer.binders,
			},
		)
	}
	return clone
}

layer_binders_destroy :: proc(self: ^Layer_Binders($P)) {
	for &layer in self.layers {
		delete(layer.id, self.layers.allocator)
		if self.destroy_p != nil {
			self.destroy_p(&layer.binders)
		}
	}
	delete(self.layers)
	self^ = {}
}

// Writes the number of layers, then each one's id and binders. It is written by
// hand: a generated proc would reach `P`'s procs through this package's
// `wire_write` group, which doesn't list the binders of the packages that
// import it.
layer_binders_write :: proc(self: ^Layer_Binders($P), w: ^mln_wire.Writer, binders_type: ^Paint_Binders_Type(P, $V)) {
	len_ := len(self.layers)
	mln_wire.int_write(&len_, w)
	for &layer in self.layers {
		mln_wire.string_write(&layer.id, w)
		binders_type.write(&layer.binders, w)
	}
}

// Reads what `layer_binders_write` wrote, into memory from `context.allocator`.
// Free it with `layer_binders_destroy`.
layer_binders_read :: proc(
	r: ^mln_wire.Reader,
	binders_type: ^Paint_Binders_Type($P, $V),
) -> (
	value: Layer_Binders(P),
	ok: bool,
) {
	len_ := mln_wire.reader_length(r) or_return
	read := layer_binders_default(P, binders_type.destroy)
	defer if !ok {
		layer_binders_destroy(&read)
	}
	reserve(&read.layers, len_)
	for _ in 0 ..< len_ {
		id := mln_wire.string_read(string, r) or_return
		binders, binders_ok := binders_type.read(r)
		if !binders_ok {
			delete(id)
			return {}, false
		}
		append(&read.layers, Layer_Binders_Layer(P){id, binders})
	}
	return read, true
}

// The binders of no layer. `destroy_p` drops the binders added to it (nil when `P`
// owns nothing). Free it with `layer_binders_destroy`; its list grows in memory
// from `allocator`.
@(require_results)
layer_binders_default :: proc(
	$P: typeid,
	destroy_p: proc(binders: ^P),
	allocator := context.allocator,
) -> Layer_Binders(P) {
	return {layers = make([dynamic]Layer_Binders_Layer(P), allocator), destroy_p = destroy_p}
}

// The binders of the layer `id`, if it is one of the group's, else nil.
// Borrowed: valid while `self` holds them.
@(require_results)
layer_binders_get :: proc(self: ^Layer_Binders($P), id: string) -> ^P {
	for &layer in self.layers {
		if layer.id == id {
			return &layer.binders
		}
	}
	return nil
}

// The binders of each of `layers`, the first of each id, of their paint values
// at `zoom`. The paint values `V` of `binders_type` are those of the layers'
// style half `S`; its `destroy` is the result's `destroy_p`. Copies the ids.
// Returns memory from `allocator`; free it with `layer_binders_destroy`.
@(require_results)
layer_binders_make :: proc(
	binders_type: ^Paint_Binders_Type($P, $V),
	layers: []^Evaluated_Layer($S),
	zoom: f32,
	allocator := context.allocator,
) -> Layer_Binders(P) where V ==
	intrinsics.type_field_type(Evaluated_Layer(S), "paint") {
	context.allocator = allocator // the table's `new`'s
	binders := layer_binders_default(P, binders_type.destroy, allocator)
	reserve(&binders.layers, len(layers))
	for layer in layers {
		if layer_binders_get(&binders, layer.style.id) == nil {
			append(
				&binders.layers,
				Layer_Binders_Layer(P){strings.clone(layer.style.id), binders_type.new(&layer.paint, zoom)},
			)
		}
	}
	return binders
}

// Writes `cx.feature`'s values into each layer's binders, with each layer's of
// `patterns`, which may be nil, among `cx.pattern_positions`, as
// `Paint_Binders_Type.populate` does.
layer_binders_populate :: proc(
	self: ^Layer_Binders($P),
	binders_type: ^Paint_Binders_Type(P, $V),
	cx: Populate_Context,
	patterns: ^Pattern_Layer_Map,
) {
	layer_cx := cx
	for &layer in self.layers {
		layer_cx.pattern_dependencies = nil
		if patterns != nil {
			if dependency, ok := &patterns[layer.id]; ok {
				layer_cx.pattern_dependencies = dependency
			}
		}
		binders_type.populate(&layer.binders, &layer_cx)
	}
}

// The images of a feature's pattern at the zooms its cross-fade reads: a
// pattern property's dependency, which its binder takes the positions of.
//
// Free it with `pattern_dependency_destroy`, passing the strings' allocator.
Pattern_Dependency :: struct {
	min: string `debug:"min"`, // Owned.
	mid: string, // Owned.
	max: string `debug:"max"`, // Owned.
}

// Returns memory from `allocator`; free it with `pattern_dependency_destroy`.
@(require_results)
pattern_dependency_clone :: proc(self: ^Pattern_Dependency, allocator := context.allocator) -> Pattern_Dependency {
	return {
		min = strings.clone(self.min, allocator),
		mid = strings.clone(self.mid, allocator),
		max = strings.clone(self.max, allocator),
	}
}

// Frees the three ids, which came from `allocator`.
pattern_dependency_destroy :: proc(self: ^Pattern_Dependency, allocator := context.allocator) {
	delete(self.min, allocator)
	delete(self.mid, allocator)
	delete(self.max, allocator)
	self^ = {}
}

@(require_results)
pattern_dependency_equal :: proc(a, b: ^Pattern_Dependency) -> bool {
	return a.min == b.min && a.mid == b.mid && a.max == b.max
}

// Each layer's `Pattern_Dependency` of a feature, by layer id. Owned keys and
// values, from the map's allocator.
Pattern_Layer_Map :: map[string]Pattern_Dependency
