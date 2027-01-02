package mln_style

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:math"
import "core:reflect"
import "core:strings"
import "core:sync"
import "mln:support"
import mln_wire "mln:wire"

// Layer types as values.
//
// A layer type is a marker type described by a `Style_Layer_Type_Type` table,
// or a runtime-named `Dynamic_Style_Layer_Type`. Each layer of the type holds a
// `Layer_Style(T)`, shared as an `^Erased_Layer_Style`, and a `Style_Registry`
// holds the types as `^Erased_Style_Layer_Type`s, by name. An erased value gets
// back to its type only through `layer_style_recover` and
// `layer_style_recover_ref`.

// Where a layer type's layers get their data.
// derive(Debug)
Source_Kind :: enum u8 {
	// No source: the layer draws without one.
	None,
	// Vector or GeoJSON tiles, laid out into buckets.
	Geometry,
	Raster,
	Raster_Dem,
	// A source of any type, whose tiles the layer gets without their data:
	// a layer type's kind, never a source type's.
	Any,
}

// What the engine needs to know about a layer type besides its properties.
// The name identifies the type: two registries that agree on a name agree
// on the type.
//
// `name` is a constant for a marker type and the type's own for a dynamic one;
// whoever keeps it clones it.
Layer_Type_Info :: struct {
	// The layer type as style JSON names it.
	name:      string, // Borrowed: valid while the layer type lives.
	source:    Source_Kind,
	// Whether style JSON can create a layer of the type.
	from_json: bool,
}

// A property set is a struct with the procs of the `layout_set_*` or the
// `paint_set_*` groups, which derive_gen writes or gathers by their `impl`
// markers, with a `<set>_clone` and a `<set>_equal`, and with the procs of the
// `wire_write` and `wire_read` groups. In its zero value every property is
// undefined.

// The property set of a layer type that has no properties of a scope.
No_Properties :: struct {}

// Writes nothing.
// impl(Wire)
no_properties_write :: proc(self: ^No_Properties, w: ^mln_wire.Writer) {
}

// Reads nothing.
// impl(Wire)
no_properties_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == No_Properties {
	return {}, true
}

// The table of a set without properties.
@(private, rodata)
no_properties_table := SET_TABLE_EMPTY

// impl(LayoutSet)
no_properties_layout_set_table :: proc($T: typeid) -> ^Set_Table where T == No_Properties {
	return &no_properties_table
}

// The field of the property in `slot` of the table: none.
// impl(LayoutSet)
no_properties_layout_set_field :: proc(self: ^No_Properties, slot: int) -> (field: Style_Value_Field, ok: bool) {
	return {}, false
}

// impl(PaintSet)
no_properties_paint_set_table :: proc($T: typeid) -> ^Set_Table where T == No_Properties {
	return &no_properties_table
}

// The field and transition options of the property in `slot` of the
// table: none.
// impl(PaintSet)
no_properties_paint_set_field :: proc(
	self: ^No_Properties,
	slot: int,
) -> (
	field: Style_Value_Field,
	transition: ^Property_Transition,
	ok: bool,
) {
	return {}, nil, false
}

// The set's values, with nothing to transition from.
// impl(PaintSet)
no_properties_untransitioned :: proc(self: ^No_Properties) -> No_Properties {
	return {}
}

// The procs of a layout set `L`, which `Style_Layer_Type_Type` holds: another
// package can declare a layer type and its sets, which the `layout_set_*`
// groups of this package never list, so generic code over a layer type calls
// its set through the type's table. The zero value is for `No_Properties`.
@(private)
Layout_Set_Type :: struct($L: typeid) {
	// nil: no properties.
	table:                      ^Set_Table,
	field:                      proc(self: ^L, slot: int) -> (field: Style_Value_Field, ok: bool),
	dependencies:               proc(self: ^L) -> Dependencies,
	collect_global_state_refs:  proc(self: ^L, refs: ^Sorted_Set(string)),
	collect_host_function_refs: proc(self: ^L, refs: ^Sorted_Set(string)),
	write:                      proc(self: ^L, w: ^mln_wire.Writer),
	read:                       proc(r: ^mln_wire.Reader) -> (value: L, ok: bool),
}

// The procs of a paint set `P`, as `Layout_Set_Type` has a layout set's, and of
// its later stages: `T`, in transition, and `E`, evaluated for a frame.
@(private)
Paint_Set_Type :: struct($P, $T, $E: typeid) {
	// nil: no properties.
	table:                                ^Set_Table,
	field:                                proc(
		self: ^P,
		slot: int,
	) -> (
		field: Style_Value_Field,
		transition: ^Property_Transition,
		ok: bool,
	),
	untransitioned:                       proc(self: ^P) -> T,
	transitioned:                         proc(self: ^P, parameters: ^Transition_Parameters, prior: T) -> T,
	evaluate_with_previous:               proc(
		transitioning: ^T,
		parameters: ^Property_Evaluation_Parameters,
		previous: ^E,
	) -> E,
	has_transition:                       proc(transitioning: ^T) -> bool,
	dependencies:                         proc(transitioning: ^T) -> Dependencies,
	evaluated_dependencies:               proc(evaluated: ^E) -> Dependencies,
	constants_mask:                       proc(evaluated: ^E) -> u64,
	// Whether each property, and each entry of a keyed one, has the same row
	// layout. nil: whether the constants masks are the same.
	has_same_constants:                   proc(a, b: ^E) -> bool,
	// Whether any value blends the features' values on its way to another.
	has_feature_transition:               proc(evaluated: ^E) -> bool,
	// Whether a tile laid out with `a` matches `b`, evaluated from the same layer
	// style. nil: whether they have the same constants and no feature transition.
	same_for_layout:                      proc(a, b: ^E) -> bool,
	// nil: always, as of a set without properties.
	equal_evaluated:                      proc(a, b: ^E) -> bool,
	collect_evaluated_global_state_refs:  proc(evaluated: ^E, refs: ^Sorted_Set(string)),
	collect_evaluated_host_function_refs: proc(evaluated: ^E, refs: ^Sorted_Set(string)),
	write:                                proc(self: ^P, w: ^mln_wire.Writer),
	read:                                 proc(r: ^mln_wire.Reader) -> (value: P, ok: bool),
	clone_transitioning:                  proc(transitioning: ^T, allocator := context.allocator) -> T,
	destroy_transitioning:                proc(transitioning: ^T, allocator := context.allocator),
	clone_evaluated:                      proc(evaluated: ^E, allocator := context.allocator) -> E,
	destroy_evaluated:                    proc(evaluated: ^E, allocator := context.allocator),
	write_evaluated:                      proc(evaluated: ^E, w: ^mln_wire.Writer),
	read_evaluated:                       proc(r: ^mln_wire.Reader) -> (value: E, ok: bool),
}

// A layer type: what its layers hold and how they differ.
//
// Each layer type has one table, which its owner declares and passes as a
// pointer wherever the type is meant, as in
// `style_entry(&fill_style_layer_type)`. Other packages declare layer types
// too.
//
// `T` is the type's marker, a struct that is never instantiated. The types of
// its fields are those of the layers' data:
//
//	Fill :: struct {
//		layout: Fill_Layout_Properties(.Unevaluated),
//		paint:  Fill_Paint_Properties(.Transitionable),
//		transitioning: Fill_Paint_Properties(.Transitioning),
//		evaluated: Fill_Paint_Properties(.Possibly_Evaluated),
//		extra:  struct{}, // Data that is no property.
//	}
//
// The paint set's later stages are fields of the marker too: the `paint_set_*`
// groups, whose results they are, list only this package's sets, and another
// package can declare a layer type.
//
// The `clone_*` and `destroy_*` procs copy and free the layers' data, which
// generic code reaches only through the table, as another package can declare
// the types. A `destroy_*` proc is nil when its type owns nothing; a `clone_*`
// proc is nil when a plain copy clones it.
Style_Layer_Type_Type :: struct($T: typeid) {
	INFO:                            Layer_Type_Info,
	// Whether buckets can rebuild data-driven paint from indexed features.
	REPAINT_ROWS:                    bool,
	// Whether the type's filters may read the camera (`filter_reads_camera`):
	// its layers evaluate that part of the filter where they place each symbol,
	// as the camera moves.
	FILTER_READS_CAMERA:             bool,
	// The paint values that transitions start from, as a section's overrides depend
	// on the layout and must apply to each end before constants fold; `changed` is
	// false when they are `style`'s own. Free a changed one with `destroy_paint`. nil:
	// never changed.
	paint_for_evaluation:            proc(
		style: ^Layer_Style(T),
	) -> (
		paint: intrinsics.type_field_type(T, "paint"),
		changed: bool,
	),
	// nil: adds nothing.
	populate_font_stack:             proc(style: ^Layer_Style(T), out: ^Sorted_Set(Layer_Font_Stack)),
	// Whether a section of a formatted value of `style` overrides the
	// `overridable` paint properties. nil: false.
	has_section_overrides:           proc(style: ^Layer_Style(T)) -> bool,
	// Whether going from `a` to `b` changes a paint property that the type's
	// buckets are laid out with, besides the data-driven values that the
	// property table says they are. nil: false.
	paint_lays_out:                  proc(a, b: ^Layer_Style(T)) -> bool,
	// The global-state keys of the paint properties that the type's buckets are
	// laid out with, as `paint_lays_out` counts them: a change of one of their
	// values lays the layer out again. The result borrows `style`; nil, as the
	// result or as the proc, means none.
	paint_layout_global_state_refs:  proc(style: ^Layer_Style(T)) -> ^Sorted_Set(string),
	// The host-dependent function names of the paint properties that the type's
	// buckets are laid out with, as `paint_lays_out` counts them: invalidating
	// one of them lays the layer out again. The result borrows `style`; nil, as
	// the result or as the proc, means none.
	paint_layout_host_function_refs: proc(style: ^Layer_Style(T)) -> ^Sorted_Set(string),
	// The property that raises the layer's content above the ground, in meters,
	// if the type has one, such as the height of extrusions. Tile covers keep
	// the tiles whose raised content stands in view. The result borrows
	// `style`; nil, as the result or as the proc, means none.
	content_elevation:               proc(style: ^Layer_Style(T)) -> ^Property_Value(f32),
	// The highest elevation of the layer's content, in meters, that the paint
	// values `paint` of a frame give for every feature. nil: 0.
	evaluated_content_elevation:     proc(paint: ^intrinsics.type_field_type(T, "evaluated")) -> f32,
	// The property that names the collision groups the layer is in, if the
	// type has one, such as a symbol layer's
	// `org.maplibre.mlnrs:symbol-collision-groups`. What the layer places
	// collides with that of the layers that share a group with it, itself
	// among them, and with no others'; in no group (`[]`), with nothing.
	//
	// A layer that omits the property is in `"default"`, shared across all
	// sources or per source without the map's cross-source collisions. The
	// result borrows `style`; nil, as the result or as the proc, means none.
	collision_groups:                proc(style: ^Layer_Style(T)) -> ^Property_Value([dynamic]string),
	// How a layer of the type with the paint values `paint` composites onto
	// what is drawn beneath it: its `*-layer-blend`, or `normal` for a type
	// without one. nil: `.Normal`.
	layer_blend:                     proc(paint: ^intrinsics.type_field_type(T, "evaluated")) -> Layer_Blend_Type,
	// A copy of a set of layout properties.
	clone_layout:                    proc(
		layout: ^intrinsics.type_field_type(T, "layout"),
		allocator := context.allocator,
	) -> intrinsics.type_field_type(T, "layout"),
	// Frees what a set of layout properties owns.
	destroy_layout:                  proc(
		layout: ^intrinsics.type_field_type(T, "layout"),
		allocator := context.allocator,
	),
	// A copy of a set of paint properties.
	clone_paint:                     proc(
		paint: ^intrinsics.type_field_type(T, "paint"),
		allocator := context.allocator,
	) -> intrinsics.type_field_type(T, "paint"),
	// Frees what a set of paint properties owns.
	destroy_paint:                   proc(
		paint: ^intrinsics.type_field_type(T, "paint"),
		allocator := context.allocator,
	),
	// A copy of the extra data, from `allocator`.
	clone_extra:                     proc(
		extra: ^intrinsics.type_field_type(T, "extra"),
		allocator := context.allocator,
	) -> intrinsics.type_field_type(T, "extra"),
	// Frees what the extra data owns, which is from `allocator`.
	destroy_extra:                   proc(
		extra: ^intrinsics.type_field_type(T, "extra"),
		allocator := context.allocator,
	),
	// The zero value for `No_Properties`.
	layout_set:                      Layout_Set_Type(intrinsics.type_field_type(T, "layout")),
	// The zero value for `No_Properties`.
	paint_set:                       Paint_Set_Type(
		intrinsics.type_field_type(T, "paint"),
		intrinsics.type_field_type(T, "transitioning"),
		intrinsics.type_field_type(T, "evaluated"),
	),
}

// The members every layer has.
//
// Its strings are owned by the allocator of the style data that holds it (the
// `Layer_Style`'s block allocator: the style's `using base` shares a namespace
// with its `using arc`, so the base stores no allocator of its own); a read
// from the wire allocates them from `context.allocator`, as every read does.
// Free it with `layer_base_destroy` and that allocator.
// derive(Wire)
Layer_Base :: struct {
	// Backs an expression-valued "visibility" layout value; the evaluated
	// result is kept in `visibility` and re-evaluated by the style whenever
	// the global state changes.
	visibility_expression: ^Shared_Expr `wire:"with=optional_expression"`, // Strong. nil: none.
	id:                    string, // Owned.
	source:                string, // Owned.
	source_layer:          string, // Owned.
	filter:                Filter, // Owned.
	min_zoom:              f64,
	max_zoom:              f64,
	visibility:            Visibility_Type,
	// The layer's extension members, which tile workers don't get.
	members:               Members `wire:"skip"`, // Owned.
}

// The members of a layer named `layer_id` of the source `source_id`, with
// no filter, no zoom bounds and visible. Takes ownership of `layer_id` and
// `source_id`, which must come from `allocator`; free the result with
// `layer_base_destroy`.
@(require_results)
layer_base_make :: proc(layer_id, source_id: string, allocator := context.allocator) -> Layer_Base {
	return {
		id = layer_id,
		source = source_id,
		filter = {allocator = allocator},
		min_zoom = math.NEG_INF_F64,
		max_zoom = math.INF_F64,
		visibility = .Visible,
	}
}

// A copy that shares the visibility expression. Returns memory from
// `allocator`; free it with `layer_base_destroy`.
@(require_results)
layer_base_clone :: proc(self: ^Layer_Base, allocator := context.allocator) -> Layer_Base {
	return {
		visibility_expression = support.arc_clone(self.visibility_expression),
		id = strings.clone(self.id, allocator),
		source = strings.clone(self.source, allocator),
		source_layer = strings.clone(self.source_layer, allocator),
		filter = filter_clone(&self.filter, allocator),
		min_zoom = self.min_zoom,
		max_zoom = self.max_zoom,
		visibility = self.visibility,
		members = members_clone(&self.members, allocator),
	}
}

// `allocator` is the one that the strings came from.
layer_base_destroy :: proc(self: ^Layer_Base, allocator := context.allocator) {
	support.arc_release(self.visibility_expression)
	delete(self.id, allocator)
	delete(self.source, allocator)
	delete(self.source_layer, allocator)
	filter_destroy(&self.filter)
	members_destroy(&self.members)
	self^ = {}
}

@(private, require_results)
layer_base_filter_dependencies :: proc(self: ^Layer_Base) -> Dependencies {
	if self.filter.expression == nil {
		return {}
	}
	return self.filter.expression.expr.deps
}

@(private)
layer_base_collect_filter_global_state_refs :: proc(self: ^Layer_Base, refs: ^Sorted_Set(string)) {
	if self.filter.expression != nil {
		collect_global_state_refs(&self.filter.expression.expr, refs)
	}
}

@(private)
layer_base_collect_filter_host_function_refs :: proc(self: ^Layer_Base, refs: ^Sorted_Set(string)) {
	if self.filter.expression != nil {
		collect_host_function_refs(&self.filter.expression.expr, refs)
	}
}

// The style data of a layer of the type `T` (a marker, see
// `Style_Layer_Type_Type`): the members every layer has, and its type's
// properties.
//
// Lives only behind a refcount, as the implementation of its
// `Erased_Layer_Style`: `layer_style_create` and `layer_style_clone` make one
// with one strong reference, and the last `erased_layer_style_release` (or
// `support.arc_release`) destroys it. The strings of `base` come from the
// block's allocator. Crosses threads.
Layer_Style :: struct($T: typeid) {
	using arc:          support.Arc,
	erased_layer_style: Erased_Layer_Style,
	type:               ^Style_Layer_Type_Type(T), // Borrowed: the type's constant table.
	using base:         Layer_Base, // Owned.
	layout:             intrinsics.type_field_type(T, "layout"), // Owned.
	paint:              intrinsics.type_field_type(T, "paint"), // Owned.
	// The type's data that isn't a property, which tile workers don't get.
	extra:              intrinsics.type_field_type(T, "extra"), // Owned.
}

// A copy in a new block from `src`'s block allocator, with one strong
// reference, as `support.arc_make_unique` takes it. Release it with
// `erased_layer_style_release`.
@(require_results)
layer_style_clone :: proc(src: ^Layer_Style($T)) -> ^Layer_Style(T) {
	// The table's clones and the base's strings come from the new block's
	// allocator.
	allocator := src.arc.allocator
	return layer_style_box(
		Layer_Style(T) {
			type = src.type,
			base = layer_base_clone(&src.base, allocator),
			layout = src.type.clone_layout(&src.layout, allocator) if src.type.clone_layout != nil else src.layout,
			paint = src.type.clone_paint(&src.paint, allocator) if src.type.clone_paint != nil else src.paint,
			extra = src.type.clone_extra(&src.extra, allocator) if src.type.clone_extra != nil else src.extra,
		},
		allocator,
	)
}

// A block from `allocator` with one strong reference that holds `value` (whose
// header and interface are overwritten). Takes ownership of `value`, whose
// memory must come from `allocator`.
@(private = "file", require_results)
layer_style_box :: proc(value: Layer_Style($T), allocator: runtime.Allocator) -> ^Layer_Style(T) {
	self := support.arc_create(value, layer_style_destroy, allocator)
	self.erased_layer_style = {
		owner  = &self.arc,
		vtable = layer_style_vtable(T),
	}
	layer_style_init_table(self.type)
	return self
}

// Frees the base, the layout, the paint and the extra data. Leaves the `arc`
// header, the interface and the table pointer alone, so that the Arc's
// `destroy` may call it.
layer_style_destroy :: proc(self: ^Layer_Style($T)) {
	allocator := self.arc.allocator if self.arc.allocator.procedure != nil else context.allocator
	layer_base_destroy(&self.base, allocator)
	if self.type != nil {
		if self.type.destroy_layout != nil {
			self.type.destroy_layout(&self.layout, allocator)
		}
		if self.type.destroy_paint != nil {
			self.type.destroy_paint(&self.paint, allocator)
		}
		if self.type.destroy_extra != nil {
			self.type.destroy_extra(&self.extra, allocator)
		}
	}
	self.layout = {}
	self.paint = {}
	self.extra = {}
}

// Writes `LayerBase { visibility_expression: .., id: "<id>", .. }`, with every
// field.
@(private)
layer_base_debug_format :: proc(b: ^strings.Builder, self: ^Layer_Base) {
	strings.write_string(b, "LayerBase { visibility_expression: ")
	if self.visibility_expression != nil {
		strings.write_string(b, "Some(")
		expr_debug_format(b, &self.visibility_expression.expr)
		strings.write_byte(b, ')')
	} else {
		strings.write_string(b, "None")
	}
	strings.write_string(b, ", id: ")
	support.write_rust_debug_str(b, self.id)
	strings.write_string(b, ", source: ")
	support.write_rust_debug_str(b, self.source)
	strings.write_string(b, ", source_layer: ")
	support.write_rust_debug_str(b, self.source_layer)
	strings.write_string(b, ", filter: ")
	filter_debug_format(b, &self.filter)
	strings.write_string(b, ", min_zoom: ")
	support.write_rust_debug_f64(b, self.min_zoom)
	strings.write_string(b, ", max_zoom: ")
	support.write_rust_debug_f64(b, self.max_zoom)
	strings.write_string(b, ", visibility: ")
	strings.write_string(b, visibility_type_debug_names[self.visibility])
	strings.write_string(b, ", members: ")
	members_debug_format(b, &self.members)
	strings.write_string(b, " }")
}

// Writes `LayerStyle { type: "<name>", base: .., layout: .., paint: .., .. }`.
layer_style_debug_format :: proc(b: ^strings.Builder, self: ^Layer_Style($T)) {
	strings.write_string(b, "LayerStyle { type: ")
	support.write_rust_debug_str(b, self.type.INFO.name)
	strings.write_string(b, ", base: ")
	layer_base_debug_format(b, &self.base)
	strings.write_string(b, ", layout: ")
	property_set_debug_format(b, self.layout)
	strings.write_string(b, ", paint: ")
	property_set_debug_format(b, self.paint)
	strings.write_string(b, ", .. }")
}

// Writes a property set as the style sets it, a layout set at `.Unevaluated` or
// a paint set at `.Transitionable`: `<Set> { <field>: .., .. }`, or the name
// alone of a set without fields. It goes by the set's type information, as the
// set can be another package's.
@(private = "file")
property_set_debug_format :: proc(b: ^strings.Builder, set: any) {
	// `Fill_Paint_Properties(.Transitionable)` is written
	// `FillPaintProperties`.
	if named, ok := type_info_of(set.id).variant.(^reflect.Type_Info_Named); ok {
		name, _, _ := support.split_once(named.name, "(")
		for c_ in name {
			if c_ != '_' {
				strings.write_rune(b, c_)
			}
		}
	}
	fields := reflect.struct_fields_zipped(set.id)
	if len(fields) == 0 {
		return
	}
	strings.write_string(b, " { ")
	for field, i in fields {
		if i > 0 {
			strings.write_string(b, ", ")
		}
		// A field whose name would be an Odin keyword has it in its tag.
		name, renamed := reflect.struct_tag_lookup(field.tag, "debug")
		strings.write_string(b, name if renamed else field.name)
		strings.write_string(b, ": ")
		property_set_field_debug_format(b, any{rawptr(uintptr(set.data) + field.offset), field.type.id})
	}
	strings.write_string(b, " }")
}

// Writes the property set's field `field`: a value of any type that a property
// can have, as the style sets it.
@(private = "file")
property_set_field_debug_format :: proc(b: ^strings.Builder, field: any) {
	// Writes `field` if its values evaluate to `T`.
	of :: proc(b: ^strings.Builder, field: any, $T: typeid) -> bool {
		switch &v in field {
		case Property_Value(T):
			property_value_debug_format(b, &v)
			return true
		case Transitionable_Value(Property_Value(T)):
			transitionable_value_debug_format(b, &v)
			return true
		case Transitionable_Map(T):
			transitionable_map_debug_format(b, &v)
			return true
		}
		return false
	}
	if reflect.size_of_typeid(field.id) == 0 {
		// A value that the style doesn't set (`Derived`).
		strings.write_string(b, "()")
		return
	}
	if ramp, ok := &field.(Transitionable_Value(Color_Ramp_Property_Value)); ok {
		transitionable_value_debug_format(b, ramp)
		return
	}
	written :=
		of(b, field, bool) ||
		of(b, field, f32) ||
		of(b, field, f64) ||
		of(b, field, string) ||
		of(b, field, [2]f32) ||
		of(b, field, [4]f32) ||
		of(b, field, [dynamic]f32) ||
		of(b, field, [dynamic]string) ||
		of(b, field, Color) ||
		of(b, field, Color_Array) ||
		of(b, field, Number_Array) ||
		of(b, field, Padding) ||
		of(b, field, Rotation) ||
		of(b, field, Lat_Lng) ||
		of(b, field, Formatted) ||
		of(b, field, Expression_Image) ||
		of(b, field, Variable_Anchor_Offset_Collection) ||
		of(b, field, [dynamic]Text_Variable_Anchor_Type) ||
		of(b, field, [dynamic]Text_Writing_Mode_Type) ||
		of(b, field, Line_Cap_Type) ||
		of(b, field, Line_Join_Type) ||
		of(b, field, Layer_Blend_Type) ||
		of(b, field, Resampling_Type) ||
		of(b, field, Heatmap_Geometry_Mode_Type) ||
		of(b, field, Hillshade_Method_Type) ||
		of(b, field, Fill_Extrusion_Roof_Shape_Type) ||
		of(b, field, Fill_Extrusion_Roof_Orientation_Type) ||
		of(b, field, Translate_Anchor_Type) ||
		of(b, field, Symbol_Placement_Type) ||
		of(b, field, Symbol_Height_Anchor_Type) ||
		of(b, field, Symbol_Z_Order_Type) ||
		of(b, field, Alignment_Type) ||
		of(b, field, Text_Rotation_Alignment_Type) ||
		of(b, field, Text_Justify_Type) ||
		of(b, field, Symbol_Anchor_Type) ||
		of(b, field, Text_Transform_Type) ||
		of(b, field, Icon_Text_Fit_Type) ||
		of(b, field, Icon_Overlap_Type)
	if !written {
		// No layer type's set has a field of another type.
		fmt.sbprint(b, field)
	}
}

// A layer of the type `type` named `layer_id` of the source `source_id`,
// with every property undefined. Takes ownership of `layer_id` and
// `source_id`, which must come from `allocator`. Returns a new block from
// `allocator` with one strong reference; release it with
// `erased_layer_style_release`.
@(require_results)
layer_style_create :: proc(
	type: ^Style_Layer_Type_Type($T),
	layer_id, source_id: string,
	allocator := context.allocator,
) -> ^Layer_Style(T) {
	return layer_style_box(
		Layer_Style(T){type = type, base = layer_base_make(layer_id, source_id, allocator)},
		allocator,
	)
}

// `style` as a `T` layer's, or nil for another type's. The result is a new
// strong reference to `style`'s block (release it with
// `erased_layer_style_release`).
@(require_results)
layer_style_recover :: proc($T: typeid, style: ^Erased_Layer_Style) -> ^Layer_Style(T) {
	self := layer_style_recover_ref(T, style)
	if self != nil {
		erased_layer_style_retain(style)
	}
	return self
}

// `style` as a `T` layer's, or nil for another type's. Borrowed: valid while
// `style` lives.
@(require_results)
layer_style_recover_ref :: proc($T: typeid, style: ^Erased_Layer_Style) -> ^Layer_Style(T) {
	if style == nil || style.vtable != layer_style_vtable(T) {
		return nil
	}
	return layer_style_self(T, style)
}

// The joined tables of the type's layout and paint sets, joined on first use
// for this package's layer types, and as the first style data of the type is
// made (`layer_style_box`) for another package's, whose sets' tables only its
// type table names.
// impl(Properties)
layer_style_table :: proc($S: typeid/Layer_Style($T)) -> ^Property_Table {
	when T ==
		Background || T == Circle || T == Color_Relief || T == Fill || T == Fill_Extrusion || T == Heatmap || T == Hillshade || T == Line || T == Raster || T == Symbol {
		return layer_style_join_table(
			T,
			paint_set_table(intrinsics.type_field_type(T, "paint")),
			layout_set_table(intrinsics.type_field_type(T, "layout")),
		)
	} else {
		return layer_style_join_table(T, nil, nil)
	}
}

// The property table of `Layer_Style(T)`, joined of `paint` and `layout` by the
// first call that has them.
@(private = "file")
layer_style_join_table :: proc($T: typeid, paint, layout: ^Set_Table) -> ^Property_Table {
	Storage :: struct {
		once:  sync.Once,
		table: Property_Table,
	}
	@(static) storage: Storage
	Sets :: struct {
		storage:       ^Storage,
		paint, layout: ^Set_Table,
	}
	sets := Sets{&storage, paint, layout}
	if paint != nil && layout != nil {
		sync.once_do(
			&storage.once,
			proc(data: rawptr) {
				sets := (^Sets)(data)
				table, err := property_table_joined(sets.paint, sets.layout)
				// The sets' tables are constants, so only a mistake in the code
				// makes the join fail.
				assert(err == nil)
				sets.storage.table = table
			},
			&sets,
		)
	}
	return &storage.table
}

// Joins the property table of the layer type `type` from its sets' tables, if
// it isn't yet.
@(private = "file")
layer_style_init_table :: proc(type: ^Style_Layer_Type_Type($T)) {
	layer_style_join_table(
		T,
		type.paint_set.table if type.paint_set.table != nil else &no_properties_table,
		type.layout_set.table if type.layout_set.table != nil else &no_properties_table,
	)
}

// The paint property in `slot`, which property_table.odin reads by this proc:
// the `paint_set_*` groups never list another package's sets.
@(private)
layer_style_paint_field :: proc(
	self: ^Layer_Style($T),
	slot: int,
) -> (
	field: Style_Value_Field,
	transition: ^Property_Transition,
	ok: bool,
) {
	if self.type.paint_set.field == nil {
		return {}, nil, false
	}
	return self.type.paint_set.field(&self.paint, slot)
}

// The layout property in `slot`, as `layer_style_paint_field` gives a paint
// property.
@(private)
layer_style_layout_field :: proc(self: ^Layer_Style($T), slot: int) -> (field: Style_Value_Field, ok: bool) {
	if self.type.layout_set.field == nil {
		return {}, false
	}
	return self.type.layout_set.field(&self.layout, slot)
}

// Writes the base, the layout and the paint; the extra data stays behind. It is
// the `write` of its `Erased_Layer_Style`, which tile workers read back with
// their type's `erased_style_layer_type_read_style`. Not in the `wire_*`
// groups, as its reader needs the type's table.
@(private)
layer_style_write :: proc(self: ^Layer_Style($T), w: ^mln_wire.Writer) {
	wire_write(&self.base, w)
	if self.type.layout_set.write != nil {
		self.type.layout_set.write(&self.layout, w)
	}
	if self.type.paint_set.write != nil {
		self.type.paint_set.write(&self.paint, w)
	}
}

// Reads what `layer_style_write` wrote of a layer of the type `type`, from
// `context.allocator`; the extra data is zero. `layer_style_box` sets the
// value's `arc` and interface; until then free it with `layer_style_destroy`.
@(private)
layer_style_read :: proc(type: ^Style_Layer_Type_Type($T), r: ^mln_wire.Reader) -> (value: Layer_Style(T), ok: bool) {
	value.type = type
	read: {
		value.base = wire_read(Layer_Base, r) or_break read
		if type.layout_set.read != nil {
			value.layout = type.layout_set.read(r) or_break read
		}
		if type.paint_set.read != nil {
			value.paint = type.paint_set.read(r) or_break read
		}
		return value, true
	}
	layer_style_destroy(&value)
	return {}, false
}

// A layer's style data, whichever its type.
//
// An interface whose implementation holds the refcount (`owner`), shared with
// `erased_layer_style_retain` and `erased_layer_style_release`. `vtable` tells
// the implementation's type (`layer_style_recover`). Crosses threads.
Erased_Layer_Style :: struct {
	owner:  ^support.Arc, // the implementation's header
	vtable: ^Erased_Layer_Style_VTable,
}

Erased_Layer_Style_VTable :: struct {
	base:                              proc(self: ^Erased_Layer_Style) -> ^Layer_Base,
	info:                              proc(self: ^Erased_Layer_Style) -> Layer_Type_Info,
	type_name:                         proc(self: ^Erased_Layer_Style) -> string,
	layout_difference:                 proc(self, other: ^Erased_Layer_Style) -> bool,
	// nil: false.
	repaints_rows:                     proc(self: ^Erased_Layer_Style) -> bool,
	// nil: `layout_difference`.
	relayout_difference:               proc(self, other: ^Erased_Layer_Style) -> bool,
	layout_dependencies:               proc(self: ^Erased_Layer_Style) -> Dependencies,
	collect_layout_global_state_refs:  proc(self: ^Erased_Layer_Style, refs: ^Sorted_Set(string)),
	// nil: adds nothing.
	collect_layout_host_function_refs: proc(self: ^Erased_Layer_Style, refs: ^Sorted_Set(string)),
	populate_font_stack:               proc(self: ^Erased_Layer_Style, out: ^Sorted_Set(Layer_Font_Stack)),
	// nil: adds nothing.
	populate_resource_urls:            proc(self: ^Erased_Layer_Style, out: ^Sorted_Set(string)),
	content_elevation:                 proc(self: ^Erased_Layer_Style) -> ^Property_Value(f32),
	// nil: none.
	collision_groups:                  proc(self: ^Erased_Layer_Style) -> ^Property_Value([dynamic]string),
	// nil: false.
	reports_bucket_elevation:          proc(self: ^Erased_Layer_Style) -> bool,
	layer_type:                        proc(
		self: ^Erased_Layer_Style,
		allocator: runtime.Allocator,
	) -> ^Erased_Style_Layer_Type,
	property:                          proc(
		self: ^Erased_Layer_Style,
		name: string,
		allocator: runtime.Allocator,
	) -> Style_Property,
	serialize_properties:              proc(self: ^Erased_Layer_Style, out: ^Value_Object),
	copy_without_paint:                proc(
		self: ^Erased_Layer_Style,
		id: string,
		allocator: runtime.Allocator,
	) -> ^Erased_Layer_Style,
	write:                             proc(self: ^Erased_Layer_Style, w: ^mln_wire.Writer),
}

// Another strong reference to `self`. Nil is allowed.
erased_layer_style_retain :: proc(self: ^Erased_Layer_Style) -> ^Erased_Layer_Style {
	return support.arc_clone(self)
}

// Releases one strong reference; the last destroys the style data. Nil is
// allowed.
erased_layer_style_release :: proc(self: ^Erased_Layer_Style) {
	if self != nil {
		support.arc_release(self.owner)
	}
}

// The members every layer has. Borrowed: valid while `self` lives.
@(require_results)
erased_layer_style_base :: proc(self: ^Erased_Layer_Style) -> ^Layer_Base {
	return self.vtable.base(self)
}

@(require_results)
erased_layer_style_info :: proc(self: ^Erased_Layer_Style) -> Layer_Type_Info {
	return self.vtable.info(self)
}

// The layer type's style JSON name. Borrowed: valid while `self` lives.
@(require_results)
erased_layer_style_type_name :: proc(self: ^Erased_Layer_Style) -> string {
	return self.vtable.type_name(self)
}

// Whether going from `self` to `other` changes what the layer's tiles lay
// out. True when `other` is another type's.
@(require_results)
erased_layer_style_layout_difference :: proc(self, other: ^Erased_Layer_Style) -> bool {
	return self.vtable.layout_difference(self, other)
}

// Whether a tile can update paint without rebuilding its geometry.
@(require_results)
erased_layer_style_repaints_rows :: proc(self: ^Erased_Layer_Style) -> bool {
	return self.vtable.repaints_rows != nil && self.vtable.repaints_rows(self)
}

// Whether going from `self` to `other` lays the layer's tiles out again:
// `erased_layer_style_layout_difference`, but for data-driven values that the
// tiles' buckets write anew without a layout.
@(require_results)
erased_layer_style_relayout_difference :: proc(self, other: ^Erased_Layer_Style) -> bool {
	if self.vtable.relayout_difference == nil {
		return self.vtable.layout_difference(self, other)
	}
	return self.vtable.relayout_difference(self, other)
}

// The dependencies of what affects tile layout: the filter and the layout
// properties.
@(require_results)
erased_layer_style_layout_dependencies :: proc(self: ^Erased_Layer_Style) -> Dependencies {
	return self.vtable.layout_dependencies(self)
}

// Adds the global-state keys read by what affects tile layout, as
// `erased_layer_style_layout_dependencies` counts it, to `refs`.
erased_layer_style_collect_layout_global_state_refs :: proc(self: ^Erased_Layer_Style, refs: ^Sorted_Set(string)) {
	self.vtable.collect_layout_global_state_refs(self, refs)
}

// Adds the host-dependent expression function names called by what affects
// tile layout, as `erased_layer_style_layout_dependencies` counts it, to
// `refs`.
erased_layer_style_collect_layout_host_function_refs :: proc(self: ^Erased_Layer_Style, refs: ^Sorted_Set(string)) {
	if self.vtable.collect_layout_host_function_refs != nil {
		self.vtable.collect_layout_host_function_refs(self, refs)
	}
}

// Adds the layer's font stacks to `out`, as copies from `out`'s allocator.
erased_layer_style_populate_font_stack :: proc(self: ^Erased_Layer_Style, out: ^Sorted_Set(Layer_Font_Stack)) {
	self.vtable.populate_font_stack(self, out)
}

// Adds the URLs of the files that the layer's resource properties name to
// `out`, those the style alone names: its constants and the literal outputs
// of its expressions. An offline pack downloads them; the URLs that come
// from tile data can't be known before the tiles are. Copies from `out`'s
// allocator.
erased_layer_style_populate_resource_urls :: proc(self: ^Erased_Layer_Style, out: ^Sorted_Set(string)) {
	if self.vtable.populate_resource_urls != nil {
		self.vtable.populate_resource_urls(self, out)
	}
}

// The layer's content elevation property, or nil. Borrowed: valid while `self`
// lives.
@(require_results)
erased_layer_style_content_elevation :: proc(self: ^Erased_Layer_Style) -> ^Property_Value(f32) {
	return self.vtable.content_elevation(self)
}

// The `collision_groups` of the layer's type table, or nil. Borrowed: valid
// while `self` lives.
@(require_results)
erased_layer_style_collision_groups :: proc(self: ^Erased_Layer_Style) -> ^Property_Value([dynamic]string) {
	if self.vtable.collision_groups == nil {
		return nil
	}
	return self.vtable.collision_groups(self)
}

// Whether tile buckets built for this layer report content elevation
// (`bucket_max_elevation`) even without a built-in elevation property.
@(require_results)
erased_layer_style_reports_bucket_elevation :: proc(self: ^Erased_Layer_Style) -> bool {
	if self.vtable.reports_bucket_elevation == nil {
		return false
	}
	return self.vtable.reports_bucket_elevation(self)
}

// The layer's type: a new strong reference from `allocator` (release it with
// `erased_style_layer_type_release`).
@(require_results)
erased_layer_style_layer_type :: proc(
	self: ^Erased_Layer_Style,
	allocator := context.allocator,
) -> ^Erased_Style_Layer_Type {
	return self.vtable.layer_type(self, allocator)
}

// The property `name` (or a paint property's `<name>-transition`),
// undefined for a name the type lacks. Returns memory from `allocator`;
// free it with `style_property_destroy`.
@(require_results)
erased_layer_style_property :: proc(
	self: ^Erased_Layer_Style,
	name: string,
	allocator := context.allocator,
) -> Style_Property {
	return self.vtable.property(self, name, allocator)
}

// Writes the defined properties into a layer's style JSON `out`, under
// "paint" and "layout", from `out`'s allocator. A key already there stays.
erased_layer_style_serialize_properties :: proc(self: ^Erased_Layer_Style, out: ^Value_Object) {
	self.vtable.serialize_properties(self, out)
}

// A copy named `id`, without the paint properties: a new block from
// `allocator` with one strong reference (release it with
// `erased_layer_style_release`).
@(require_results)
erased_layer_style_copy_without_paint :: proc(
	self: ^Erased_Layer_Style,
	id: string,
	allocator := context.allocator,
) -> ^Erased_Layer_Style {
	return self.vtable.copy_without_paint(self, id, allocator)
}

// Writes the value for its type's `erased_style_layer_type_read_style`.
erased_layer_style_write :: proc(self: ^Erased_Layer_Style, w: ^mln_wire.Writer) {
	self.vtable.write(self, w)
}

// The `Layer_Style(T)` whose interface `style` is.
@(private = "file", require_results)
layer_style_self :: proc($T: typeid, style: ^Erased_Layer_Style) -> ^Layer_Style(T) {
	return container_of(style, Layer_Style(T), "erased_layer_style")
}

// Adds copies of `others`, from `refs`'s allocator.
@(private = "file")
extend_cloned :: proc(refs, others: ^Sorted_Set(string)) {
	allocator := refs.allocator if refs.allocator.procedure != nil else context.allocator
	for other in sorted_set_iter(others) {
		sorted_set_insert(refs, strings.clone(other, allocator))
	}
}

// A set for the names that a property set's derived `collect_*_refs` adds:
// it adds the names its expressions own, not copies, so the set drops none
// and `extend_cloned` copies them out of it. In temp memory.
@(private = "file", require_results)
borrowed_refs :: proc() -> Sorted_Set(string) {
	return sorted_set_make(string, nil, allocator = context.temp_allocator)
}

// The vtable of `Layer_Style(T)`: one constant per `T`, whose address tells an
// erased style's type (`layer_style_recover_ref`).
@(private = "file")
layer_style_vtable :: proc($T: typeid) -> ^Erased_Layer_Style_VTable {
	@(static, rodata)
	vtable := Erased_Layer_Style_VTable {
		base = proc(s: ^Erased_Layer_Style) -> ^Layer_Base {
			return &layer_style_self(T, s).base
		},
		info = proc(s: ^Erased_Layer_Style) -> Layer_Type_Info {
			return layer_style_self(T, s).type.INFO
		},
		type_name = proc(s: ^Erased_Layer_Style) -> string {
			return layer_style_self(T, s).type.INFO.name
		},
		layout_difference = proc(s: ^Erased_Layer_Style, other: ^Erased_Layer_Style) -> bool {
			return layer_style_layout_difference(layer_style_self(T, s), other)
		},
		repaints_rows = proc(s: ^Erased_Layer_Style) -> bool {
			return layer_style_self(T, s).type.REPAINT_ROWS
		},
		relayout_difference = proc(s: ^Erased_Layer_Style, other: ^Erased_Layer_Style) -> bool {
			return layer_style_relayout_difference(layer_style_self(T, s), other)
		},
		layout_dependencies = proc(s: ^Erased_Layer_Style) -> Dependencies {
			return layer_style_layout_dependencies(layer_style_self(T, s))
		},
		collect_layout_global_state_refs = proc(s: ^Erased_Layer_Style, refs: ^Sorted_Set(string)) {
			layer_style_collect_layout_global_state_refs(layer_style_self(T, s), refs)
		},
		collect_layout_host_function_refs = proc(s: ^Erased_Layer_Style, refs: ^Sorted_Set(string)) {
			layer_style_collect_layout_host_function_refs(layer_style_self(T, s), refs)
		},
		populate_font_stack = proc(s: ^Erased_Layer_Style, out: ^Sorted_Set(Layer_Font_Stack)) {
			layer_style_populate_font_stack(layer_style_self(T, s), out)
		},
		content_elevation = proc(s: ^Erased_Layer_Style) -> ^Property_Value(f32) {
			return layer_style_content_elevation(layer_style_self(T, s))
		},
		collision_groups = proc(s: ^Erased_Layer_Style) -> ^Property_Value([dynamic]string) {
			return layer_style_collision_groups(layer_style_self(T, s))
		},
		layer_type = proc(s: ^Erased_Layer_Style, allocator: runtime.Allocator) -> ^Erased_Style_Layer_Type {
			return style_entry(layer_style_self(T, s).type, allocator)
		},
		property = proc(s: ^Erased_Layer_Style, name: string, allocator: runtime.Allocator) -> Style_Property {
			return property(layer_style_self(T, s), name, allocator)
		},
		serialize_properties = proc(s: ^Erased_Layer_Style, out: ^Value_Object) {
			serialize_properties(layer_style_self(T, s), out)
		},
		copy_without_paint = proc(
			s: ^Erased_Layer_Style,
			id: string,
			allocator: runtime.Allocator,
		) -> ^Erased_Layer_Style {
			return layer_style_copy_without_paint(layer_style_self(T, s), id, allocator)
		},
		write = proc(s: ^Erased_Layer_Style, w: ^mln_wire.Writer) {
			layer_style_write(layer_style_self(T, s), w)
		},
	}
	return &vtable
}

@(private = "file")
layer_style_layout_difference :: proc(self: ^Layer_Style($T), other: ^Erased_Layer_Style) -> bool {
	other := layer_style_recover_ref(T, other)
	return other == nil || layout_difference(self, other, layout_properties_differ)
}

@(private = "file")
layer_style_relayout_difference :: proc(self: ^Layer_Style($T), other: ^Erased_Layer_Style) -> bool {
	if !self.type.REPAINT_ROWS {
		return layer_style_layout_difference(self, other)
	}
	other := layer_style_recover_ref(T, other)
	return other == nil || layout_difference(self, other, relayout_properties_differ)
}

@(private = "file")
layer_style_layout_dependencies :: proc(self: ^Layer_Style($T)) -> Dependencies {
	dependencies := layer_base_filter_dependencies(&self.base)
	if self.type.layout_set.dependencies != nil {
		dependencies |= self.type.layout_set.dependencies(&self.layout)
	}
	if self.type.paint_layout_global_state_refs != nil && self.type.paint_layout_global_state_refs(self) != nil {
		dependencies |= {.Global_State}
	}
	if self.type.paint_layout_host_function_refs != nil && self.type.paint_layout_host_function_refs(self) != nil {
		dependencies |= {.Host}
	}
	return dependencies
}

@(private = "file")
layer_style_collect_layout_global_state_refs :: proc(self: ^Layer_Style($T), refs: ^Sorted_Set(string)) {
	if self.type.layout_set.collect_global_state_refs != nil {
		layout := borrowed_refs()
		self.type.layout_set.collect_global_state_refs(&self.layout, &layout)
		extend_cloned(refs, &layout)
	}
	layer_base_collect_filter_global_state_refs(&self.base, refs)
	if self.type.paint_layout_global_state_refs != nil {
		if paint := self.type.paint_layout_global_state_refs(self); paint != nil {
			extend_cloned(refs, paint)
		}
	}
}

@(private = "file")
layer_style_collect_layout_host_function_refs :: proc(self: ^Layer_Style($T), refs: ^Sorted_Set(string)) {
	if self.type.layout_set.collect_host_function_refs != nil {
		layout := borrowed_refs()
		self.type.layout_set.collect_host_function_refs(&self.layout, &layout)
		extend_cloned(refs, &layout)
	}
	layer_base_collect_filter_host_function_refs(&self.base, refs)
	if self.type.paint_layout_host_function_refs != nil {
		if paint := self.type.paint_layout_host_function_refs(self); paint != nil {
			extend_cloned(refs, paint)
		}
	}
}

@(private = "file")
layer_style_populate_font_stack :: proc(self: ^Layer_Style($T), out: ^Sorted_Set(Layer_Font_Stack)) {
	if self.type.populate_font_stack != nil {
		self.type.populate_font_stack(self, out)
	}
}

@(private = "file")
layer_style_content_elevation :: proc(self: ^Layer_Style($T)) -> ^Property_Value(f32) {
	if self.type.content_elevation == nil {
		return nil
	}
	return self.type.content_elevation(self)
}

@(private = "file")
layer_style_collision_groups :: proc(self: ^Layer_Style($T)) -> ^Property_Value([dynamic]string) {
	if self.type.collision_groups == nil {
		return nil
	}
	return self.type.collision_groups(self)
}

@(private = "file")
layer_style_copy_without_paint :: proc(
	self: ^Layer_Style($T),
	id: string,
	allocator: runtime.Allocator,
) -> ^Erased_Layer_Style {
	copy_ := Layer_Style(T) {
		type   = self.type,
		base   = layer_base_clone(&self.base, allocator),
		layout = self.type.clone_layout(&self.layout, allocator) if self.type.clone_layout != nil else self.layout,
		extra  = self.type.clone_extra(&self.extra, allocator) if self.type.clone_extra != nil else self.extra,
	}
	delete(copy_.base.id, allocator)
	copy_.base.id = strings.clone(id, allocator)
	return &layer_style_box(copy_, allocator).erased_layer_style
}

// `differ` compares the properties, with whether a section of `a` overrides the
// overridable ones.
@(private = "file")
layout_difference :: proc(
	a, b: ^Layer_Style($T),
	$differ: proc(a, b: ^Layer_Style(T), section_overrides: bool) -> bool,
) -> bool {
	if a.type.INFO.source != .Geometry {
		return false
	}
	return(
		a.base.source != b.base.source ||
		a.base.source_layer != b.base.source_layer ||
		!filter_equal(&a.base.filter, &b.base.filter) ||
		a.base.visibility != b.base.visibility ||
		differ(a, b, a.type.has_section_overrides != nil && a.type.has_section_overrides(a)) ||
		a.type.paint_lays_out != nil && a.type.paint_lays_out(a, b) \
	)
}

// A layer type, whichever it is.
//
// An interface whose implementation holds the refcount (`owner`; nil for a
// constant entry), shared with `erased_style_layer_type_retain` and
// `erased_style_layer_type_release`. Crosses threads.
Erased_Style_Layer_Type :: struct {
	owner:  ^support.Arc, // the implementation's header; nil for a constant entry
	vtable: ^Erased_Style_Layer_Type_VTable,
}

Erased_Style_Layer_Type_VTable :: struct {
	info:                proc(self: ^Erased_Style_Layer_Type) -> Layer_Type_Info,
	name:                proc(self: ^Erased_Style_Layer_Type) -> string,
	// nil: false.
	filter_reads_camera: proc(self: ^Erased_Style_Layer_Type) -> bool,
	create:              proc(
		self: ^Erased_Style_Layer_Type,
		id, source: string,
		allocator: runtime.Allocator,
	) -> ^Erased_Layer_Style,
	set_property:        proc(
		self: ^Erased_Style_Layer_Type,
		style: ^^Erased_Layer_Style,
		name: string,
		scope: Maybe(Property_Scope),
		value: ^Convertible,
		functions: ^Functions,
	) -> Set_Property_Error,
	make_base_unique:    proc(self: ^Erased_Style_Layer_Type, style: ^^Erased_Layer_Style) -> ^Layer_Base,
	read_style:          proc(
		self: ^Erased_Style_Layer_Type,
		r: ^mln_wire.Reader,
	) -> (
		style: ^Erased_Layer_Style,
		ok: bool,
	),
}

// Another strong reference to `self` (a constant entry has no refcount). Nil is
// allowed.
erased_style_layer_type_retain :: proc(self: ^Erased_Style_Layer_Type) -> ^Erased_Style_Layer_Type {
	return support.arc_clone(self)
}

// Releases one strong reference; the last frees the type. Nil is allowed.
erased_style_layer_type_release :: proc(self: ^Erased_Style_Layer_Type) {
	if self != nil {
		support.arc_release(self.owner)
	}
}

@(require_results)
erased_style_layer_type_info :: proc(self: ^Erased_Style_Layer_Type) -> Layer_Type_Info {
	return self.vtable.info(self)
}

// The layer type's style JSON name. Borrowed: valid while `self` lives.
@(require_results)
erased_style_layer_type_name :: proc(self: ^Erased_Style_Layer_Type) -> string {
	return self.vtable.name(self)
}

// The type table's `FILTER_READS_CAMERA`.
@(require_results)
erased_style_layer_type_filter_reads_camera :: proc(self: ^Erased_Style_Layer_Type) -> bool {
	if self.vtable.filter_reads_camera == nil {
		return false
	}
	return self.vtable.filter_reads_camera(self)
}

// The style data of a layer of the type named `id` of the source `source`,
// with every property undefined. Copies `id` and `source`. Returns a new
// block from `allocator` with one strong reference; release it with
// `erased_layer_style_release`.
@(require_results)
erased_style_layer_type_create :: proc(
	self: ^Erased_Style_Layer_Type,
	id, source: string,
	allocator := context.allocator,
) -> ^Erased_Layer_Style {
	return self.vtable.create(self, id, source, allocator)
}

// Sets the property `name` (or a paint property's `<name>-transition`) of
// `style^`, which must be of the type, from a style JSON value whose
// expressions parse against `functions`. When `scope` is not nil, only
// properties of that scope match. `style^` is copied (a new block from its
// own allocator, replacing the reference) only when the value changes it and
// it is shared. The type's slot runs with `context.allocator` set to that
// allocator, which the new value comes from.
//
// Errors: `Set_Property_Error_Unknown` when the type has no such property in
// `scope`; `Set_Property_Error_Invalid` when the value doesn't convert.
erased_style_layer_type_set_property :: proc(
	self: ^Erased_Style_Layer_Type,
	style: ^^Erased_Layer_Style,
	name: string,
	scope: Maybe(Property_Scope),
	value: ^Convertible,
	functions: ^Functions,
) -> Set_Property_Error {
	context.allocator = style^.owner.allocator
	return self.vtable.set_property(self, style, name, scope, value, functions)
}

// The members every layer has of `style^`, to change, copying it first
// (replacing the reference) if it is shared; nil when `style^` isn't of the
// type. What they hold comes from the allocator of `style^`'s block. Borrowed:
// valid while `style^` lives and isn't shared.
@(require_results)
erased_style_layer_type_make_base_unique :: proc(
	self: ^Erased_Style_Layer_Type,
	style: ^^Erased_Layer_Style,
) -> ^Layer_Base {
	return self.vtable.make_base_unique(self, style)
}

// Reads the value that `erased_layer_style_write` wrote for a layer of the
// type: a strong reference to a new block from `context.allocator`.
erased_style_layer_type_read_style :: proc(
	self: ^Erased_Style_Layer_Type,
	r: ^mln_wire.Reader,
) -> (
	style: ^Erased_Layer_Style,
	ok: bool,
) {
	return self.vtable.read_style(self, r)
}

// The `Erased_Style_Layer_Type` of the layer type `T`, which `style_entry`
// returns. Lives behind a refcount (`style_entry`) or as `T`'s constant
// entry (`layer_type_entry_instance`, no refcount). Crosses threads.
Layer_Type_Entry :: struct($T: typeid) {
	using arc:               support.Arc,
	erased_style_layer_type: Erased_Style_Layer_Type,
	type:                    ^Style_Layer_Type_Type(T), // Borrowed: the type's constant table.
}

// The constant entry of the layer type `type`, one per `T`. It has no refcount:
// its interface's `owner` is nil.
@(require_results)
layer_type_entry_instance :: proc(type: ^Style_Layer_Type_Type($T)) -> ^Layer_Type_Entry(T) {
	Init :: struct {
		entry: ^Layer_Type_Entry(T),
		type:  ^Style_Layer_Type_Type(T),
	}
	@(static) once: sync.Once
	@(static) entry: Layer_Type_Entry(T)
	init := Init{&entry, type}
	sync.once_do(&once, proc(data: rawptr) {
			init := (^Init)(data)
			init.entry.erased_style_layer_type = {
				vtable = layer_type_entry_vtable(T),
			}
			init.entry.type = init.type
		}, &init)
	return &entry
}

// The `Layer_Type_Entry(T)` whose interface `type` is.
@(private = "file", require_results)
layer_type_entry_self :: proc($T: typeid, type: ^Erased_Style_Layer_Type) -> ^Layer_Type_Entry(T) {
	return container_of(type, Layer_Type_Entry(T), "erased_style_layer_type")
}

// The vtable of `Layer_Type_Entry(T)`, one constant per `T`.
@(private = "file")
layer_type_entry_vtable :: proc($T: typeid) -> ^Erased_Style_Layer_Type_VTable {
	@(static, rodata)
	vtable := Erased_Style_Layer_Type_VTable {
		info = proc(s: ^Erased_Style_Layer_Type) -> Layer_Type_Info {
			return layer_type_entry_self(T, s).type.INFO
		},
		name = proc(s: ^Erased_Style_Layer_Type) -> string {
			return layer_type_entry_self(T, s).type.INFO.name
		},
		filter_reads_camera = proc(s: ^Erased_Style_Layer_Type) -> bool {
			return layer_type_entry_self(T, s).type.FILTER_READS_CAMERA
		},
		create = proc(
			s: ^Erased_Style_Layer_Type,
			id, source: string,
			allocator: runtime.Allocator,
		) -> ^Erased_Layer_Style {
			return layer_type_entry_create(layer_type_entry_self(T, s), id, source, allocator)
		},
		set_property = proc(
			s: ^Erased_Style_Layer_Type,
			style: ^^Erased_Layer_Style,
			name: string,
			scope: Maybe(Property_Scope),
			value: ^Convertible,
			functions: ^Functions,
		) -> Set_Property_Error {
			return layer_type_entry_set_property(layer_type_entry_self(T, s), style, name, scope, value, functions)
		},
		make_base_unique = proc(s: ^Erased_Style_Layer_Type, style: ^^Erased_Layer_Style) -> ^Layer_Base {
			return layer_type_entry_make_base_unique(layer_type_entry_self(T, s), style)
		},
		read_style = proc(s: ^Erased_Style_Layer_Type, r: ^mln_wire.Reader) -> (style: ^Erased_Layer_Style, ok: bool) {
			return layer_type_entry_read_style(layer_type_entry_self(T, s), r)
		},
	}
	return &vtable
}

@(private = "file")
layer_type_entry_create :: proc(
	self: ^Layer_Type_Entry($T),
	id, source: string,
	allocator: runtime.Allocator,
) -> ^Erased_Layer_Style {
	style := layer_style_create(self.type, strings.clone(id, allocator), strings.clone(source, allocator), allocator)
	return &style.erased_layer_style
}

@(private = "file")
layer_type_entry_set_property :: proc(
	self: ^Layer_Type_Entry($T),
	style: ^^Erased_Layer_Style,
	name: string,
	scope: Maybe(Property_Scope),
	value: ^Convertible,
	functions: ^Functions,
) -> Set_Property_Error {
	slot := Erased_Slot(T){style}
	if erased_slot_get(&slot) == nil {
		return Set_Property_Error_Unknown{}
	}
	// The new value is the style data's, so it comes from its block's allocator.
	return set_property(Layer_Style(T), &slot, name, scope, value, functions, style^.owner.allocator)
}

@(private = "file")
layer_type_entry_make_base_unique :: proc(self: ^Layer_Type_Entry($T), style: ^^Erased_Layer_Style) -> ^Layer_Base {
	slot := Erased_Slot(T){style}
	style_ := erased_slot_make_unique(&slot)
	return &style_.base if style_ != nil else nil
}

@(private = "file")
layer_type_entry_read_style :: proc(
	self: ^Layer_Type_Entry($T),
	r: ^mln_wire.Reader,
) -> (
	style: ^Erased_Layer_Style,
	ok: bool,
) {
	value := layer_style_read(self.type, r) or_return
	return &layer_style_box(value, context.allocator).erased_layer_style, true
}

// Sets the layout property `name`, the roof shape of a `fill-extrusion` layer,
// in a style with experimental features, where it accepts additional values.
// `known` is false for another type's style or another scope's property; else
// `err` says why the value doesn't convert (nil for success; its message is in
// temp memory).
@(private)
set_experimental_roof_shape :: proc(
	style: ^^Erased_Layer_Style,
	name: string,
	scope: Maybe(Property_Scope),
	value: ^Convertible,
	functions: ^Functions,
) -> (
	err: Maybe(Convertible_Error),
	known: bool,
) {
	// The new value is the style data's, so it comes from its block's allocator.
	allocator := style^.owner.allocator
	context.allocator = allocator
	slot := Erased_Slot(Fill_Extrusion){style}
	current := erased_slot_get(&slot)
	if current == nil {
		return
	}
	table := properties_table(Layer_Style(Fill_Extrusion))
	property := property_table_find(table, name, scope) or_return
	shape, parse_err := property_value_parse(
		Property_Value(Fill_Extrusion_Roof_Shape_Type),
		value,
		property_table_info(table, property),
		functions,
		true,
	)
	if parse_err != nil {
		return parse_err, true
	}
	if property_value_equal(&shape, &current.layout.fill_extrusion_roof_shape) {
		property_value_destroy(&shape)
		return nil, true
	}
	target := &erased_slot_make_unique(&slot).layout.fill_extrusion_roof_shape
	property_value_destroy(target)
	target^ = shape
	return nil, true
}

// An erased style that is a `Layer_Style(T)`, as the slot that property changes
// copy and change it in (what the property table's `set_property` takes).
@(private)
Erased_Slot :: struct($T: typeid) {
	// The layer's reference, which `erased_slot_make_unique` replaces with a
	// copy when it is shared. Borrowed: valid for the call.
	style: ^^Erased_Layer_Style,
}

// The style, or nil when it is another type's. Borrowed: valid while the slot's
// reference lives.
// impl(OwnerSlot)
@(private)
erased_slot_get :: proc(self: ^Erased_Slot($T)) -> ^Layer_Style(T) {
	return layer_style_recover_ref(T, self.style^)
}

// The style, to change: copied first (a new block from the old one's allocator,
// replacing the slot's reference) when it is shared. nil when it is another
// type's.
// impl(OwnerSlot)
@(private)
erased_slot_make_unique :: proc(self: ^Erased_Slot($T)) -> ^Layer_Style(T) {
	style := erased_slot_get(self)
	if style == nil {
		return nil
	}
	unique := support.arc_make_unique(&style, layer_style_clone)
	self.style^ = &unique.erased_layer_style
	return unique
}

// The layer type `type` as an `^Erased_Style_Layer_Type`: a new strong
// reference from `allocator` (release it with
// `erased_style_layer_type_release`).
@(require_results)
style_entry :: proc(type: ^Style_Layer_Type_Type($T), allocator := context.allocator) -> ^Erased_Style_Layer_Type {
	entry := support.arc_create(Layer_Type_Entry(T){type = type}, allocator)
	entry.erased_style_layer_type = {
		owner  = &entry.arc,
		vtable = layer_type_entry_vtable(T),
	}
	return &entry.erased_style_layer_type
}

// Writes `LayerStyle { id: "<id>", type: "<name>", .. }`.
//
// The vtable has no slot for `layer_style_debug_format`, which would keep the
// text of every property set in the binary.
erased_layer_style_debug_format :: proc(b: ^strings.Builder, self: ^Erased_Layer_Style) {
	strings.write_string(b, "LayerStyle { id: ")
	support.write_rust_debug_str(b, erased_layer_style_base(self).id)
	strings.write_string(b, ", type: ")
	support.write_rust_debug_str(b, erased_layer_style_type_name(self))
	strings.write_string(b, ", .. }")
}
