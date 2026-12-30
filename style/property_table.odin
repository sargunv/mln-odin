package mln_style

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "mln:support"

// The properties of a layer type, the light or the sky, as one table each,
// and the generic access by style-spec name that the style JSON, the runtime
// and the C API use.
//
// A table lists each property's name, whether it is paint or layout, and how
// its value converts. A property's slot is its index in the table. The type
// that holds the values has procs in the `properties_*` groups, which give its
// sets; a set projects a slot to a type-erased `Style_Value_Field` so reading,
// converting, and comparing a property compiles once per value type rather than
// per `(set, owner, value)` combination.
//
// An owner of properties is a layer type's style data, the light or the sky.
// derive_gen gathers its procs, which are marked `// impl(Properties)`, into
// `properties_table`, `properties_paint` and `properties_layout`; the last
// returns nil for an owner without layout properties. An owner's
// `<owner>_table($T)` joins its sets with `property_table_joined`. A slot that
// holds an owner, and copies a shared one before a change, has procs in
// `owner_slot_get` and `owner_slot_make_unique`.

// One property in a `Property_Table`.
Property_Info :: struct {
	// The style-spec name.
	name:         string, // a constant
	scope:        Property_Scope,
	// Whether the value may be an expression that reads the feature.
	data_driven:  bool,
	// Whether a string constant's `{token}`s become an expression.
	tokens:       bool,
	// Whether a section of a formatted value can override the paint
	// property's value.
	overridable:  bool,
	// Whether the property is `cross-faded-data-driven` in the spec: its
	// values (patterns and dash arrays) are dependencies of the layout, so
	// any change to one lays the layer out again.
	cross_faded:  bool,
	// Whether a legacy function for this property may interpolate between
	// stops.
	interpolated: bool,
	// Whether the value may be an expression that reads `["elevation"]`.
	elevation:    bool,
}

@(require_results)
property_info_data_driven :: proc(self: Property_Info) -> Property_Info {
	self := self
	self.data_driven = true
	return self
}

@(require_results)
property_info_tokens :: proc(self: Property_Info) -> Property_Info {
	self := self
	self.tokens = true
	return self
}

@(require_results)
property_info_overridable :: proc(self: Property_Info) -> Property_Info {
	self := self
	self.overridable = true
	return self
}

@(require_results)
property_info_cross_faded :: proc(self: Property_Info) -> Property_Info {
	self := self
	self.cross_faded = true
	return self
}

@(require_results)
property_info_interpolated :: proc(self: Property_Info) -> Property_Info {
	self := self
	self.interpolated = true
	return self
}

@(require_results)
property_info_elevation :: proc(self: Property_Info) -> Property_Info {
	self := self
	self.elevation = true
	return self
}

// Whether `name` is `"{base}-transition"`.
@(private = "file")
is_transition_of :: proc(name, base: string) -> bool {
	SUFFIX :: "-transition"
	return len(name) == len(base) + len(SUFFIX) && strings.has_prefix(name, base) && strings.has_suffix(name, SUFFIX)
}

// The properties of one property set, with their slots in name order.
Set_Table :: struct {
	properties: []Property_Info, // Borrowed: a constant table.
	by_name:    []u8, // Borrowed: a constant table.
}

SET_TABLE_EMPTY :: Set_Table{}

@(require_results)
set_table_len :: proc(self: ^Set_Table) -> int {
	return len(self.properties)
}

@(require_results)
set_table_is_empty :: proc(self: ^Set_Table) -> bool {
	return len(self.properties) == 0
}

// The property in `slot`.
@(private = "file")
set_table_info :: proc(self: ^Set_Table, slot: int) -> ^Property_Info {
	return &self.properties[slot]
}

@(private = "file")
set_table_find :: proc(self: ^Set_Table, name: string) -> (slot: int, ok: bool) {
	if len(self.by_name) == 0 {
		return
	}
	first, last := self.by_name[0], self.by_name[len(self.by_name) - 1]
	if name < self.properties[first].name || name > self.properties[last].name {
		return
	}
	Key :: struct {
		properties: []Property_Info,
		name:       string,
	}
	index := support.binary_search_by(
		self.by_name,
		Key{self.properties, name},
		proc(slot: u8, key: Key) -> slice.Ordering {
			return support.string_cmp(key.properties[slot].name, key.name)
		},
	) or_return
	return int(self.by_name[index]), true
}

// The properties of one layer type, the light or the sky, in the style spec's
// order: paint properties, then layout properties.
Property_Table :: struct {
	paint:  Set_Table,
	layout: Set_Table,
}

// Joins a paint table and a layout table into one.
//
// Fails, with why as `err` (a constant), if a property has the wrong scope, a
// paint and a layout property have the same name, or a layout property collides
// with a paint property's `<name>-transition`. derive_gen checks the tables
// that it generates.
@(require_results)
property_table_joined :: proc(paint: ^Set_Table, layout: ^Set_Table) -> (table: Property_Table, err: Maybe(string)) {
	for &info in paint.properties {
		if info.scope != .Paint {
			return {}, "a paint table has a layout property"
		}
	}
	for &info in layout.properties {
		if info.scope != .Layout {
			return {}, "a layout table has a paint property"
		}
	}
	for &paint_info in paint.properties {
		for &layout_info in layout.properties {
			if paint_info.name == layout_info.name {
				return {}, "a paint and a layout property have the same name"
			}
			if is_transition_of(layout_info.name, paint_info.name) {
				return {}, "a layout property collides with a paint property's transition"
			}
		}
	}
	return Property_Table{paint = paint^, layout = layout^}, nil
}

// The property in `slot`.
@(private)
@(require_results)
property_table_info :: proc(self: ^Property_Table, slot: int) -> ^Property_Info {
	paint := set_table_len(&self.paint)
	return set_table_info(&self.paint, slot) if slot < paint else set_table_info(&self.layout, slot - paint)
}

// `property_table_iter`'s iterator.
@(private)
Property_Table_Iter :: struct {
	table: ^Property_Table, // Borrowed: valid while the table lives.
	slot:  int,
}

// Every property, in slot order.
@(private)
@(require_results)
property_table_iter :: proc(self: ^Property_Table) -> Property_Table_Iter {
	return Property_Table_Iter{table = self}
}

// The next property; it borrows the table.
@(private)
property_table_iter_next :: proc(it: ^Property_Table_Iter) -> (info: ^Property_Info, ok: bool) {
	if it.slot >= set_table_len(&it.table.paint) + set_table_len(&it.table.layout) {
		return
	}
	info = property_table_info(it.table, it.slot)
	it.slot += 1
	return info, true
}

// The slot of the property named `name`, restricted to `scope` when given.
@(private)
@(require_results)
property_table_find :: proc(
	self: ^Property_Table,
	name: string,
	scope: Maybe(Property_Scope),
) -> (
	slot: int,
	ok: bool,
) {
	paint := set_table_len(&self.paint)
	if scope != .Layout {
		if slot, ok = set_table_find(&self.paint, name); ok || scope == .Paint {
			return
		}
	}
	slot = set_table_find(&self.layout, name) or_return
	return slot + paint, true
}

// The property that `name` sets: a property, or with `transition` true a
// paint property's `<name>-transition`.
@(private)
@(require_results)
property_table_resolve :: proc(
	self: ^Property_Table,
	name: string,
	scope: Maybe(Property_Scope),
) -> (
	slot: int,
	transition: bool,
	ok: bool,
) {
	if slot, ok = property_table_find(self, name, scope); ok {
		return slot, false, true
	}
	if scope == .Layout || !strings.has_suffix(name, "-transition") {
		return
	}
	slot = set_table_find(&self.paint, strings.trim_suffix(name, "-transition")) or_return
	if set_table_info(&self.paint, slot).scope != .Paint {
		return 0, false, false
	}
	return slot, true, true
}

// Which differences of a property's values count toward tile layout.
Value_Checks :: struct {
	any:         bool,
	data_driven: bool,
	constant:    bool,
}

// Type-erased access to a single style property field (`Property_Value(T)` or
// `Color_Ramp_Property_Value`), compiled once per value type rather than per
// combination of property set, owner slot and value type.
//
// `as_style_value_field` makes one. Two fields hold the same value type when
// their vtables are the same.
Style_Value_Field :: struct {
	value:  rawptr, // Borrowed: valid while the set holding the field lives unchanged.
	vtable: ^Style_Value_Field_VTable,
}

// The operations of a `Style_Value_Field`, one vtable per value type.
Style_Value_Field_VTable :: struct {
	// Returns memory from `allocator`; free it with `style_property_destroy`.
	style_property:   proc(self: Style_Value_Field, allocator: runtime.Allocator) -> Style_Property,
	// A field of another value type never differs.
	differs:          proc(self: Style_Value_Field, other: Style_Value_Field, checks: Value_Checks) -> bool,
	// Returns a boxed `V` from `allocator`, or the zero `Erased` for no change
	// or a failure, which leaves `error` set.
	parse_if_changed: proc(
		self: Style_Value_Field,
		value: ^Convertible,
		info: ^Property_Info,
		functions: ^Functions,
		error: ^Maybe(Convertible_Error),
		allocator: runtime.Allocator,
	) -> support.Erased,
	// Takes ownership of `value`, a boxed `V` that `parse_if_changed` made.
	apply:            proc(self: Style_Value_Field, value: support.Erased),
}

// Returns memory from `allocator`; free it with `style_property_destroy`.
@(require_results)
style_value_field_style_property :: proc(self: Style_Value_Field, allocator := context.allocator) -> Style_Property {
	return self.vtable.style_property(self, allocator)
}

@(require_results)
style_value_field_differs :: proc(self: Style_Value_Field, other: Style_Value_Field, checks: Value_Checks) -> bool {
	return self.vtable.differs(self, other, checks)
}

// The value `value` converts to for the property `info`, boxed, if it differs
// from the field's; the zero `Erased` if it doesn't or doesn't convert, which
// sets `error`. Returns memory from `allocator`; free it with
// `support.erased_destroy` unless `style_value_field_apply` takes it.
@(require_results)
style_value_field_parse_if_changed :: proc(
	self: Style_Value_Field,
	value: ^Convertible,
	info: ^Property_Info,
	functions: ^Functions,
	error: ^Maybe(Convertible_Error),
	allocator := context.allocator,
) -> support.Erased {
	return self.vtable.parse_if_changed(self, value, info, functions, error, allocator)
}

// Takes ownership of `value`: stores the boxed value in the field when it is
// one of the field's type, else drops it.
style_value_field_apply :: proc(self: Style_Value_Field, value: support.Erased) {
	self.vtable.apply(self, value)
}

// The vtable of value type `V`, whose procs go through the `style_value_*`
// groups.
@(private)
@(require_results)
style_value_field_vtable :: proc($V: typeid) -> ^Style_Value_Field_VTable {
	@(static, rodata)
	vtable := Style_Value_Field_VTable {
		style_property = proc(self: Style_Value_Field, allocator: runtime.Allocator) -> Style_Property {
			return style_value_style_property((^V)(self.value), allocator)
		},
		differs = proc(self: Style_Value_Field, other: Style_Value_Field, checks: Value_Checks) -> bool {
			if other.vtable != self.vtable {
				return false
			}
			value, other_value := (^V)(self.value), (^V)(other.value)
			if (checks.any ||
				   (checks.data_driven &&
						   (style_value_is_data_driven(value) || style_value_is_data_driven(other_value)))) &&
			   !style_value_equal(value, other_value) {
				return true
			}
			return checks.constant && style_value_constant_differs(value, other_value)
		},
		parse_if_changed = proc(
			self: Style_Value_Field,
			value: ^Convertible,
			info: ^Property_Info,
			functions: ^Functions,
			error: ^Maybe(Convertible_Error),
			allocator: runtime.Allocator,
		) -> support.Erased {
			parsed, err := style_value_convert(V, value, info, functions, allocator)
			if e, failed := err.?; failed {
				if old, replaced := &error^.?; replaced {
					convertible_error_destroy(old)
				}
				error^ = e
				return {}
			}
			if style_value_equal((^V)(self.value), &parsed) {
				style_value_destroy(&parsed, allocator)
				return {}
			}
			return support.erased_make(parsed, proc(parsed: ^V) {style_value_destroy(parsed)}, allocator)
		},
		apply = proc(self: Style_Value_Field, value: support.Erased) {
			value := value
			if change, ok := support.erased_get(value, V); ok {
				field := (^V)(self.value)
				style_value_destroy(field)
				field^ = change^
				change^ = {}
			}
			support.erased_destroy(&value)
		},
	}
	return &vtable
}

// The field `value`, for the `<set>_field` procs that derive_gen writes, those
// of another package's sets included.
@(require_results)
as_style_value_field :: proc(value: ^$V) -> Style_Value_Field {
	return Style_Value_Field{value = value, vtable = style_value_field_vtable(V)}
}

// A read view of an owner of properties, whichever its type, so that table
// queries compile once rather than once per owner type.
@(private = "file")
Properties :: struct {
	owner:  rawptr, // Borrowed: valid while the owner lives unchanged.
	vtable: ^Properties_VTable,
}

@(private = "file")
Properties_VTable :: struct {
	paint_field:  proc(
		self: Properties,
		slot: int,
	) -> (
		field: Style_Value_Field,
		transition: ^Property_Transition,
		ok: bool,
	),
	layout_field: proc(self: Properties, slot: int) -> (field: Style_Value_Field, ok: bool),
}

@(private = "file")
properties_paint_field :: proc(
	self: Properties,
	slot: int,
) -> (
	field: Style_Value_Field,
	transition: ^Property_Transition,
	ok: bool,
) {
	return self.vtable.paint_field(self, slot)
}

@(private = "file")
properties_layout_field :: proc(self: Properties, slot: int) -> (field: Style_Value_Field, ok: bool) {
	return self.vtable.layout_field(self, slot)
}

// The field in `slot` of each set of an owner.
//
// A layer's style data reaches its sets through its type's table, since they
// can be another package's, which the `paint_set_*` and `layout_set_*` groups
// don't list.

@(private = "file")
owner_paint_field :: proc(
	owner: ^$S,
	slot: int,
) -> (
	field: Style_Value_Field,
	transition: ^Property_Transition,
	ok: bool,
) {
	when intrinsics.type_is_specialization_of(S, Layer_Style) {
		return layer_style_paint_field(owner, slot)
	} else {
		return paint_set_field(properties_paint(owner), slot)
	}
}

@(private = "file")
owner_layout_field :: proc(owner: ^$S, slot: int) -> (field: Style_Value_Field, ok: bool) {
	when intrinsics.type_is_specialization_of(S, Layer_Style) {
		return layer_style_layout_field(owner, slot)
	} else {
		layout := properties_layout(owner)
		if layout == nil {
			return
		}
		return layout_set_field(layout, slot)
	}
}

// The vtable of owner type `S`, whose procs go through the `properties_*` and
// `paint_set_field` / `layout_set_field` groups.
@(private = "file")
properties_vtable :: proc($S: typeid) -> ^Properties_VTable {
	@(static, rodata)
	vtable := Properties_VTable {
		paint_field = proc(
			self: Properties,
			slot: int,
		) -> (
			field: Style_Value_Field,
			transition: ^Property_Transition,
			ok: bool,
		) {
			return owner_paint_field((^S)(self.owner), slot)
		},
		layout_field = proc(self: Properties, slot: int) -> (field: Style_Value_Field, ok: bool) {
			return owner_layout_field((^S)(self.owner), slot)
		},
	}
	return &vtable
}

// Why setting a property failed; nil is success.
//
// Free one with `set_property_error_destroy`.
Set_Property_Error :: union {
	Set_Property_Error_Unknown,
	Set_Property_Error_Invalid,
}

// The table has no property of that name.
Set_Property_Error_Unknown :: struct {}

// The value doesn't convert.
Set_Property_Error_Invalid :: distinct Convertible_Error

// Frees an invalid value's message.
set_property_error_destroy :: proc(self: ^Set_Property_Error) {
	if invalid, ok := &self.(Set_Property_Error_Invalid); ok {
		convertible_error_destroy((^Convertible_Error)(invalid))
	}
	self^ = nil
}

// The property `name` (or a paint property's `<name>-transition`) of `owner`,
// undefined for a name the table lacks. Returns memory from `allocator`;
// free it with `style_property_destroy`.
@(private)
@(require_results)
property :: proc(owner: ^$S, name: string, allocator := context.allocator) -> Style_Property {
	return property_in(properties_table(S), Properties{owner = owner, vtable = properties_vtable(S)}, name, allocator)
}

@(private = "file")
property_in :: proc(
	table: ^Property_Table,
	owner: Properties,
	name: string,
	allocator := context.allocator,
) -> Style_Property {
	slot, transition, found := property_table_resolve(table, name, nil)
	if !found {
		return {}
	}
	return style_property_in(table, owner, slot, transition, allocator)
}

@(private = "file")
style_property_in :: proc(
	table: ^Property_Table,
	owner: Properties,
	slot: int,
	transition: bool,
	allocator := context.allocator,
) -> Style_Property {
	paint := set_table_len(&table.paint)
	if slot < paint {
		value, options, ok := properties_paint_field(owner, slot)
		if !ok {
			return {}
		}
		if transition {
			return make_transition_style_property(options, allocator)
		}
		return style_value_field_style_property(value, allocator)
	}
	value, ok := properties_layout_field(owner, slot - paint)
	if !ok {
		return {}
	}
	return style_value_field_style_property(value, allocator)
}

// An owner that isn't shared, changed in place.
@(private)
In_Place :: struct($S: typeid) {
	owner: ^S, // Borrowed: valid while the owner lives.
}

// impl(OwnerSlot)
@(private)
in_place_get :: proc(self: ^In_Place($S)) -> ^S {
	return self.owner
}

// impl(OwnerSlot)
@(private)
in_place_make_unique :: proc(self: ^In_Place($S)) -> ^S {
	return self.owner
}

// A copy-on-write slot over an owner of properties, whichever its type.
@(private = "file")
Properties_Slot :: struct {
	slot:   rawptr, // Borrowed: valid while the slot lives.
	vtable: ^Properties_Slot_VTable,
}

@(private = "file")
Properties_Slot_VTable :: struct {
	paint_field:      proc(
		self: Properties_Slot,
		slot: int,
	) -> (
		field: Style_Value_Field,
		transition: ^Property_Transition,
		ok: bool,
	),
	paint_field_mut:  proc(
		self: Properties_Slot,
		slot: int,
	) -> (
		field: Style_Value_Field,
		transition: ^Property_Transition,
		ok: bool,
	),
	layout_field:     proc(self: Properties_Slot, slot: int) -> (field: Style_Value_Field, ok: bool),
	layout_field_mut: proc(self: Properties_Slot, slot: int) -> (field: Style_Value_Field, ok: bool),
}

// The owner slot `O` of an owner `S`, which is a parameter because the slot's
// procs name it.
@(private = "file")
Slot :: struct($S, $O: typeid) {
	owner_slot: ^O, // Borrowed: valid while the slot is used.
}

// The vtable of `Slot(S, O)`.
@(private = "file")
slot_vtable :: proc($S, $O: typeid) -> ^Properties_Slot_VTable {
	@(static, rodata)
	vtable := Properties_Slot_VTable {
		paint_field = proc(
			self: Properties_Slot,
			slot: int,
		) -> (
			field: Style_Value_Field,
			transition: ^Property_Transition,
			ok: bool,
		) {
			owner := owner_slot_get((^Slot(S, O))(self.slot).owner_slot)
			if owner == nil {
				return
			}
			return owner_paint_field(owner, slot)
		},
		paint_field_mut = proc(
			self: Properties_Slot,
			slot: int,
		) -> (
			field: Style_Value_Field,
			transition: ^Property_Transition,
			ok: bool,
		) {
			owner := owner_slot_make_unique((^Slot(S, O))(self.slot).owner_slot)
			if owner == nil {
				return
			}
			return owner_paint_field(owner, slot)
		},
		layout_field = proc(self: Properties_Slot, slot: int) -> (field: Style_Value_Field, ok: bool) {
			owner := owner_slot_get((^Slot(S, O))(self.slot).owner_slot)
			if owner == nil {
				return
			}
			return owner_layout_field(owner, slot)
		},
		layout_field_mut = proc(self: Properties_Slot, slot: int) -> (field: Style_Value_Field, ok: bool) {
			owner := owner_slot_make_unique((^Slot(S, O))(self.slot).owner_slot)
			if owner == nil {
				return
			}
			return owner_layout_field(owner, slot)
		},
	}
	return &vtable
}

// Sets the property `name` (or a paint property's `<name>-transition`) of
// the owner `S` in `owner` from a style JSON value, whose expressions parse
// against `functions`. The owner is copied only if the value changes it and
// it is shared. A new value comes from `allocator`; an error's message
// lives in temp memory.
@(private)
set_property :: proc(
	$S: typeid,
	owner: ^$O,
	name: string,
	scope: Maybe(Property_Scope),
	value: ^Convertible,
	functions: ^Functions,
	allocator := context.allocator,
) -> Set_Property_Error {
	slot := Slot(S, O){owner}
	return set_property_in(
		properties_table(S),
		Properties_Slot{slot = &slot, vtable = slot_vtable(S, O)},
		name,
		scope,
		value,
		functions,
		allocator,
	)
}

@(private = "file")
set_property_in :: proc(
	table: ^Property_Table,
	owner: Properties_Slot,
	name: string,
	scope: Maybe(Property_Scope),
	value: ^Convertible,
	functions: ^Functions,
	allocator := context.allocator,
) -> Set_Property_Error {
	// The values a set holds come from the allocator its owner's procs run
	// with, which the drop of a replaced value reads.
	context.allocator = allocator
	slot, transition, found := property_table_resolve(table, name, scope)
	if !found {
		return Set_Property_Error_Unknown{}
	}
	info := property_table_info(table, slot)
	paint := set_table_len(&table.paint)
	error: Maybe(Convertible_Error)
	if slot < paint {
		current, current_options, ok := owner.vtable.paint_field(owner, slot)
		if !ok {
			return nil
		}
		if transition {
			conversion_error: Convertible_Error
			options, converted := property_transition_convert(Property_Transition, value, &conversion_error)
			if !converted {
				return Set_Property_Error_Invalid(convertible_error_into_temp(conversion_error))
			}
			convertible_error_destroy(&conversion_error)
			if current_options^ != options {
				if _, target_options, writable := owner.vtable.paint_field_mut(owner, slot); writable {
					target_options^ = options
				}
			}
		} else if change := style_value_field_parse_if_changed(current, value, info, functions, &error);
		   change.ptr != nil {
			if target, _, writable := owner.vtable.paint_field_mut(owner, slot); writable {
				style_value_field_apply(target, change)
			} else {
				support.erased_destroy(&change)
			}
		}
	} else {
		layout_slot := slot - paint
		current, ok := owner.vtable.layout_field(owner, layout_slot)
		if !ok {
			return nil
		}
		if change := style_value_field_parse_if_changed(current, value, info, functions, &error); change.ptr != nil {
			if target, writable := owner.vtable.layout_field_mut(owner, layout_slot); writable {
				style_value_field_apply(target, change)
			} else {
				support.erased_destroy(&change)
			}
		}
	}
	if e, failed := error.?; failed {
		return Set_Property_Error_Invalid(convertible_error_into_temp(e))
	}
	return nil
}

// Whether going from `a` to `b` changes a property that tiles are laid out
// with: a layout property, a cross-faded paint property, a data-driven
// paint property while either value differs by feature, or, with
// `section_overrides`, an overridable paint property's constant.
@(private)
@(require_results)
layout_properties_differ :: proc(a, b: ^$S, section_overrides: bool) -> bool {
	vtable := properties_vtable(S)
	return layout_properties_differ_in(
		properties_table(S),
		Properties{owner = a, vtable = vtable},
		Properties{owner = b, vtable = vtable},
		section_overrides,
		include_paint = true,
	)
}

// Whether properties other than ordinary per-feature paint require a new layout.
@(private)
@(require_results)
relayout_properties_differ :: proc(a, b: ^$S, section_overrides: bool) -> bool {
	vtable := properties_vtable(S)
	return layout_properties_differ_in(
		properties_table(S),
		Properties{owner = a, vtable = vtable},
		Properties{owner = b, vtable = vtable},
		section_overrides,
		include_paint = false,
	)
}

@(private = "file")
layout_properties_differ_in :: proc(
	table: ^Property_Table,
	a: Properties,
	b: Properties,
	section_overrides: bool,
	include_paint: bool,
) -> bool {
	paint := set_table_len(&table.paint)
	it := property_table_iter(table)
	for info in property_table_iter_next(&it) {
		slot := it.slot - 1
		checks := Value_Checks {
			any         = info.scope == .Layout || info.cross_faded,
			data_driven = info.data_driven && include_paint,
			constant    = section_overrides && info.overridable,
		}
		if !(checks.any || checks.data_driven || checks.constant) {
			continue
		}
		if slot < paint {
			a_field, _, a_ok := properties_paint_field(a, slot)
			b_field, _, b_ok := properties_paint_field(b, slot)
			if a_ok && b_ok && style_value_field_differs(a_field, b_field, checks) {
				return true
			}
		} else {
			layout_slot := slot - paint
			a_field, a_ok := properties_layout_field(a, layout_slot)
			b_field, b_ok := properties_layout_field(b, layout_slot)
			if a_ok && b_ok && style_value_field_differs(a_field, b_field, checks) {
				return true
			}
		}
	}
	return false
}

// A defined property.
@(private)
Defined_Properties_Result :: struct {
	name:     string, // Owned.
	scope:    Property_Scope,
	property: Style_Property, // Owned.
}

// The name of the transition of the paint property `info`. Returns memory
// from `allocator`; free it with `delete`.
@(private = "file")
transition_name :: proc(info: ^Property_Info, allocator: runtime.Allocator) -> string {
	return fmt.aprintf("%s-transition", info.name, allocator = allocator)
}

// Each defined property of `owner` and paint property transition, in table
// order, with its name and scope. Returns memory from `allocator`; free each
// name with `delete` and each property with `style_property_destroy`.
@(private)
@(require_results)
defined_properties :: proc(owner: ^$S, allocator := context.allocator) -> []Defined_Properties_Result {
	return defined_properties_in(
		properties_table(S),
		Properties{owner = owner, vtable = properties_vtable(S)},
		allocator,
	)
}

// `defined_properties` over the `table` of an owner, compiled once rather
// than for each owner.
@(private = "file")
defined_properties_in :: proc(
	table: ^Property_Table,
	owner: Properties,
	allocator := context.allocator,
) -> []Defined_Properties_Result {
	Pass :: struct {
		scope:      Property_Scope,
		transition: bool,
	}
	defined := make([dynamic]Defined_Properties_Result, allocator)
	// The paint properties, their transitions, then the layout properties.
	for pass in ([?]Pass{{.Paint, false}, {.Paint, true}, {.Layout, false}}) {
		it := property_table_iter(table)
		for info in property_table_iter_next(&it) {
			if info.scope != pass.scope {
				continue
			}
			property := style_property_in(table, owner, it.slot - 1, pass.transition, allocator)
			if property.kind == .Undefined {
				style_property_destroy(&property)
				continue
			}
			name := transition_name(info, allocator) if pass.transition else strings.clone(info.name, allocator)
			append(&defined, Defined_Properties_Result{name = name, scope = info.scope, property = property})
		}
	}
	return defined[:]
}

// The allocator of what `out` owns: `context.allocator` for a zero map, whose
// arrays grow from there.
@(private = "file")
value_object_allocator :: proc(out: ^Value_Object) -> runtime.Allocator {
	return out.allocator if out.allocator.procedure != nil else context.allocator
}

// Writes the defined properties of `owner` into a layer's style JSON `out`,
// under "paint" and "layout". A key already there stays. What it adds comes
// from `out`'s allocator.
@(private)
serialize_properties :: proc(owner: ^$S, out: ^Value_Object) {
	serialize_properties_in(properties_table(S), Properties{owner = owner, vtable = properties_vtable(S)}, out)
}

@(private = "file")
serialize_properties_in :: proc(table: ^Property_Table, owner: Properties, out: ^Value_Object) {
	insert_properties(defined_properties_in(table, owner, value_object_allocator(out)), out)
}

// Takes ownership of `defined`, whose names and values come from `out`'s
// allocator: each moves into `out` or is destroyed.
@(private)
insert_properties :: proc(defined: []Defined_Properties_Result, out: ^Value_Object) {
	allocator := value_object_allocator(out)
	defer delete(defined, allocator)
	for &item in defined {
		key := "paint" if item.scope == .Paint else "layout"
		existing: ^Value_Object
		if value, found := sorted_map_get(out, key); found {
			existing, _ = value.(^Value_Object)
		}
		if existing != nil {
			switch entry in sorted_map_entry(existing, item.name) {
			case Occupied_Entry(string, Feature_Value):
				style_property_destroy(&item.property)
			case Vacant_Entry(string, Feature_Value):
				vacant_entry_insert(entry, item.property.value)
			}
		} else {
			inner := value_object_make(allocator)
			sorted_map_insert(&inner, item.name, item.property.value)
			if old, replaced := sorted_map_insert(
				out,
				strings.clone(key, allocator),
				feature_value_from_object(inner, allocator),
			); replaced {
				feature_value_destroy(&old, allocator)
			}
		}
	}
}

// `names`'s iterator.
@(private)
Names_Iter :: distinct Names_In_Iter

// The names `S` accepts: each property, followed by its `-transition` for a
// paint property. Each name comes from `allocator`; the caller frees it.
@(private)
@(require_results)
names :: proc($S: typeid, allocator := context.allocator) -> Names_Iter {
	return Names_Iter(names_in(properties_table(S), allocator))
}

// The next name, from the iterator's allocator.
@(private)
names_next :: proc(it: ^Names_Iter) -> (name: string, ok: bool) {
	return names_in_next((^Names_In_Iter)(it))
}

// `names_in`'s iterator: the table's properties in slot order, each followed by
// its transition when it is a paint property.
@(private)
Names_In_Iter :: struct {
	properties:    Property_Table_Iter,
	// The paint property whose `-transition` comes next; nil when none.
	transition_of: ^Property_Info, // Borrowed: valid while the table lives.
	allocator:     runtime.Allocator,
}

@(private = "file")
@(require_results)
names_in :: proc(table: ^Property_Table, allocator := context.allocator) -> Names_In_Iter {
	return Names_In_Iter{properties = property_table_iter(table), allocator = allocator}
}

// The next name, from the iterator's allocator.
@(private)
names_in_next :: proc(it: ^Names_In_Iter) -> (name: string, ok: bool) {
	if info := it.transition_of; info != nil {
		it.transition_of = nil
		return transition_name(info, it.allocator), true
	}
	info := property_table_iter_next(&it.properties) or_return
	if info.scope == .Paint {
		it.transition_of = info
	}
	return strings.clone(info.name, it.allocator), true
}

// What a `Style_Property` holds.
Kind :: enum u8 {
	Undefined,
	Constant,
	Expression,
	Transition,
}

// A style property's value as JSON.
//
// The zero value is undefined. Free one with `style_property_destroy`.
Style_Property :: struct {
	value:     Feature_Value, // Owned.
	kind:      Kind,
	allocator: runtime.Allocator, // `value`'s
}

style_property_destroy :: proc(self: ^Style_Property) {
	// The zero value has no allocator and owns nothing.
	if self.allocator.procedure != nil {
		feature_value_destroy(&self.value, self.allocator)
	}
	self^ = {}
}
