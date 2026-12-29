package mln_third_party_read_fonts

// Variation axes and named instances.
//
// `font_axes` returns the variation axes of a `Font`, and
// `font_named_instances` returns its named instances. A `Variation` is a value
// on one axis in user space. `font_instance_builder` creates a font at a
// location.

import "base:runtime"
import "mln:support"
import font_types "mln:third_party/font_types"

// A normalized variation coordinate in 2.14 fixed point in the range
// [-1.0, 1.0].
Normalized_Coord :: font_types.F2_Dot14

// A variation setting for a font instance.
//
// The tag identifies the axis, and the value is the desired value for that axis
// in user space.
Variation :: struct {
	// The tag that identifies the axis.
	tag:   font_types.Tag,
	// The value for the axis in user space.
	value: f32,
}

// A setting for the axis `tag` names. A tag that is not valid is
// `font_types.TAG_DEFAULT`.
variation_from_string :: proc(tag: string, value: f32) -> Variation {
	parsed, err := font_types.tag_from_str(tag)
	if err != nil {
		parsed = font_types.TAG_DEFAULT
	}
	return {tag = parsed, value = value}
}

// A variation axis, such as weight or width, that a user can change in a
// variable font.
//
// See <https://fonts.google.com/knowledge/glossary/axis_in_variable_fonts>
Axis :: struct {
	index:  u32,
	record: Variation_Axis_Record,
}

// Returns the tag that identifies the axis.
axis_tag :: proc(self: ^Axis) -> font_types.Tag {
	return variation_axis_record_axis_tag(self.record)
}

// Returns the index of the axis in the font's list of axes.
axis_index :: proc(self: ^Axis) -> u32 {
	return self.index
}

// Returns the `name` table ID for the axis name.
axis_name :: proc(self: ^Axis) -> font_types.Name_Id {
	return variation_axis_record_axis_name_id(self.record)
}

// Returns `true` if the axis should be hidden in user interfaces.
axis_is_hidden :: proc(self: ^Axis) -> bool {
	HIDDEN_AXIS :: u16(0x1)
	return variation_axis_record_flags(self.record) & HIDDEN_AXIS != 0
}

// Returns the minimum value of the axis, in user space.
axis_min_value :: proc(self: ^Axis) -> f32 {
	return font_types.fixed_to_f32(variation_axis_record_min_value(self.record))
}

// Returns the default value of the axis, in user space.
axis_default_value :: proc(self: ^Axis) -> f32 {
	return font_types.fixed_to_f32(variation_axis_record_default_value(self.record))
}

// Returns the maximum value of the axis, in user space.
axis_max_value :: proc(self: ^Axis) -> f32 {
	return font_types.fixed_to_f32(variation_axis_record_max_value(self.record))
}

// Clamps `value` to the range of the axis, as a font instance does.
//
// A maximum below the minimum is raised to it, as in normalization.
@(private)
axis_clamp :: proc(self: ^Axis, value: f32) -> f32 {
	min_ := axis_min_value(self)
	max_ := support.max_num(axis_max_value(self), min_)
	return support.min_num(support.max_num(value, min_), max_)
}

// A collection of variation axes.
//
// This is empty if the font is not variable.
Axes :: struct {
	records: []Variation_Axis_Record, // Borrowed: valid until the font is destroyed.
}

@(private)
axes_make :: proc(font: ^Font) -> Axes {
	if records, ok := font_type1_axes(font); ok {
		return {records}
	}
	if table, ok := fvar(font); ok {
		if records, err := fvar_axes(&table); err == nil {
			return {records}
		}
	}
	return {}
}

// The number of axes.
axes_len :: proc(self: Axes) -> u32 {
	return u32(len(self.records))
}

// Returns `true` if the font has no axes.
axes_is_empty :: proc(self: Axes) -> bool {
	return len(self.records) == 0
}

// Returns the axis at `index`.
axes_get :: proc(self: Axes, index: u32) -> (axis: Axis, ok: bool) {
	if int(index) >= len(self.records) {
		return {}, false
	}
	return {index = index, record = self.records[index]}, true
}

// Returns the first axis with the given tag.
axes_get_by_tag :: proc(self: Axes, tag: font_types.Tag) -> (axis: Axis, ok: bool) {
	for record, index in self.records {
		if variation_axis_record_axis_tag(record) == tag {
			return {u32(index), record}, true
		}
	}
	return {}, false
}

// The cursor of `axes_filter`. Free with `axes_filter_destroy`.
Axes_Filter_Iter :: struct {
	// One entry per axis, with the value given for it, if any.
	values: [dynamic]Axes_Filter_Iter_Value, // Owned.
	index:  int,
}

@(private)
Axes_Filter_Iter_Value :: struct {
	axis:    Axis,
	setting: Maybe(f32),
}

// Returns the values in `variations` that apply to these axes.
//
// The rules are the same as those used when building a font instance:
//
// - A variation for an axis the font does not have is dropped.
// - If an axis is given more than once, the last value is used.
// - Each value is clamped to the range of its axis.
//
// The result is in the font's axis order and contains only the axes
// that were given. Read it with `axes_filter_next`; its memory comes from
// `allocator`: free it with `axes_filter_destroy`.
//
//	// For a font with one `wght` axis from 100 to 900:
//	it := axes_filter(font_axes(&font), {
//		variation_from_string("wght", 400),
//		variation_from_string("opsz", 100),
//		variation_from_string("wght", 1200),
//	})
//	defer axes_filter_destroy(&it)
//	// yields only `variation_from_string("wght", 900)`
axes_filter :: proc(self: Axes, variations: []Variation, allocator := context.allocator) -> Axes_Filter_Iter {
	// One entry per axis, with the value given for it, if any.
	values := make([dynamic]Axes_Filter_Iter_Value, 0, len(self.records), allocator)
	it := axes_iter(self)
	for axis in axes_iter_next(&it) {
		append(&values, Axes_Filter_Iter_Value{axis = axis})
	}
	for variation in variations {
		for &entry in values {
			if axis_tag(&entry.axis) == variation.tag {
				entry.setting = axis_clamp(&entry.axis, variation.value)
			}
		}
	}
	return {values = values}
}

// The next value of `axes_filter`.
axes_filter_next :: proc(it: ^Axes_Filter_Iter) -> (variation: Variation, ok: bool) {
	for it.index < len(it.values) {
		entry := &it.values[it.index]
		it.index += 1
		if value, given := entry.setting.?; given {
			return {tag = axis_tag(&entry.axis), value = value}, true
		}
	}
	return {}, false
}

// Frees what `axes_filter` returned.
axes_filter_destroy :: proc(it: ^Axes_Filter_Iter) {
	delete(it.values)
	it^ = {}
}

// The cursor of `axes_iter`.
Axes_Iter :: struct {
	records: []Variation_Axis_Record, // Borrowed: valid until the font is destroyed.
	index:   u32,
}

// Returns an iterator over the axes in font order.
axes_iter :: proc(self: Axes) -> Axes_Iter {
	return {records = self.records}
}

// The next axis of `axes_iter`.
axes_iter_next :: proc(it: ^Axes_Iter) -> (axis: Axis, ok: bool) {
	axis = axes_get({it.records}, it.index) or_return
	it.index += 1
	return axis, true
}

// A named location in a variable font, such as "Bold" or "Condensed
// Light".
//
// It has one user space value per axis. Use
// `instance_builder_named_instance` to create a font at this location.
//
// See <https://fonts.google.com/knowledge/glossary/instance>
Named_Instance :: struct {
	index:           u32,
	axes:            []Variation_Axis_Record, // Borrowed: valid until the font is destroyed.
	coordinates:     []font_types.Big_Endian(font_types.Fixed), // Borrowed: valid until the font is destroyed.
	subfamily_name:  font_types.Name_Id,
	postscript_name: Maybe(font_types.Name_Id),
}

// The cursor of `named_instance_user_coords`.
Named_Instance_User_Coords_Iter :: struct {
	coordinates: []font_types.Big_Endian(font_types.Fixed), // Borrowed: valid until the font is destroyed.
}

// Returns the instance's value on each axis, in font axis order.
named_instance_user_coords :: proc(self: ^Named_Instance) -> Named_Instance_User_Coords_Iter {
	return {coordinates = self.coordinates}
}

// The next value of `named_instance_user_coords`.
named_instance_user_coords_next :: proc(it: ^Named_Instance_User_Coords_Iter) -> (value: f32, ok: bool) {
	if len(it.coordinates) == 0 {
		return 0, false
	}
	coord := it.coordinates[0]
	it.coordinates = it.coordinates[1:]
	return font_types.fixed_to_f32(font_types.big_endian_get(coord)), true
}

// The cursor of `named_instance_variations`.
Named_Instance_Variations_Iter :: struct {
	axes:        []Variation_Axis_Record, // Borrowed: valid until the font is destroyed.
	user_coords: Named_Instance_User_Coords_Iter,
}

// Returns the instance's value on each axis, paired with the axis tag.
named_instance_variations :: proc(self: ^Named_Instance) -> Named_Instance_Variations_Iter {
	return {axes = self.axes, user_coords = named_instance_user_coords(self)}
}

// The next value of `named_instance_variations`.
named_instance_variations_next :: proc(it: ^Named_Instance_Variations_Iter) -> (variation: Variation, ok: bool) {
	if len(it.axes) == 0 {
		return {}, false
	}
	axis := it.axes[0]
	it.axes = it.axes[1:]
	value := named_instance_user_coords_next(&it.user_coords) or_return
	return {tag = variation_axis_record_axis_tag(axis), value = value}, true
}

// A collection of named instances.
//
// This is empty if the font is not variable.
Named_Instances :: struct {
	// The data of the `fvar` table, if the font has one.
	fvar: Maybe(Font_Data), // Borrowed: valid until the font is destroyed.
}

@(private)
named_instances_make :: proc(font: ^Font) -> Named_Instances {
	table, ok := fvar(font)
	if !ok {
		return {}
	}
	return {fvar = fvar_offset_data(&table)}
}

// The number of named instances.
named_instances_len :: proc(self: ^Named_Instances) -> u32 {
	table, ok := named_instances_fvar(self)
	if !ok {
		return 0
	}
	return u32(fvar_instance_count(&table))
}

// Returns `true` if the font has no named instances.
named_instances_is_empty :: proc(self: ^Named_Instances) -> bool {
	return named_instances_len(self) == 0
}

// Returns the named instance at `index`.
named_instances_get :: proc(self: ^Named_Instances, index: u32) -> (instance: Named_Instance, ok: bool) {
	table := named_instances_fvar(self) or_return
	records, records_err := fvar_instances(&table)
	if records_err != nil {
		return {}, false
	}
	record, record_err := computed_array_get(&records, int(index))
	if record_err != nil {
		return {}, false
	}
	axes, axes_err := fvar_axes(&table)
	if axes_err != nil {
		return {}, false
	}
	return {
			index = index,
			axes = axes,
			coordinates = record.coordinates,
			subfamily_name = record.subfamily_name_id,
			postscript_name = record.post_script_name_id,
		},
		true
}

// Reads the `fvar` table from its data.
@(private = "file")
named_instances_fvar :: proc(self: ^Named_Instances) -> (fvar_: Fvar, ok: bool) {
	data := self.fvar.? or_return
	table, err := font_read_read(Fvar, data)
	return table, err == nil
}

// The cursor of `named_instances_iter`.
Named_Instances_Iter :: struct {
	instances: Named_Instances,
	index:     u32,
	len:       u32,
}

// Returns an iterator over the named instances in font order. An instance
// that can't be read is skipped.
named_instances_iter :: proc(self: ^Named_Instances) -> Named_Instances_Iter {
	return {instances = self^, len = named_instances_len(self)}
}

// The next instance of `named_instances_iter`.
named_instances_iter_next :: proc(it: ^Named_Instances_Iter) -> (instance: Named_Instance, ok: bool) {
	for it.index < it.len {
		index := it.index
		it.index += 1
		if found, readable := named_instances_get(&it.instances, index); readable {
			return found, true
		}
	}
	return {}, false
}

// Returns the `fvar` table of an SFNT font.
//
// Fonts of other kinds have no `fvar` table.
@(private = "file")
fvar :: proc(font: ^Font) -> (table: Fvar, ok: bool) {
	read, err := table_provider_fvar(font_tables(font))
	return read, err == nil
}

// The name ID of the first axis of a Type 1 multiple master font, whose name is
// in the font's dictionary.
@(private)
TYPE1_AXIS_NAMES :: u16(256)

// Returns axis records for the axes of a Type 1 multiple master font.
//
// The values are design coordinates. An axis named `Weight`, `Width`,
// `OpticalSize`, `Slant` or `Italic` takes the registered tag, as in
// FreeType, and any other the tag `MMA` followed by its index. The axes
// take name IDs from 256, which the font's names resolve to the axis names
// in its dictionary.
//
// Returns memory from `allocator`; free with `delete`.
@(private)
type1_axis_records :: proc(mm: ^Multiple_Master, allocator: runtime.Allocator) -> []Variation_Axis_Record {
	default: [4]font_types.Fixed
	multiple_master_default_blend(mm, default[:])
	axes := mm.axes[:]
	records := make([]Variation_Axis_Record, len(axes), allocator)
	for &axis, index in axes {
		// Design coordinates beyond what a `Fixed` holds saturate.
		design :: proc(value: i32) -> font_types.Big_Endian(font_types.Fixed) {
			return font_types.big_endian_from(font_types.fixed_from_i32(clamp(value, -32768, 32767)))
		}
		records[index] = Variation_Axis_Record {
			axis_tag      = font_types.big_endian_from(type1_axis_tag(axis.name.? or_else "", index)),
			min_value     = design(master_axis_min_design(&axis)),
			// A multiple master font has at most four axes.
			default_value = design(master_axis_blend_to_design(&axis, default[index])),
			max_value     = design(master_axis_max_design(&axis)),
			flags         = font_types.big_endian_from(u16(0)),
			axis_name_id  = font_types.big_endian_from(font_types.Name_Id(TYPE1_AXIS_NAMES + u16(index))),
		}
	}
	return records
}

@(private = "file")
type1_axis_tag :: proc(name: string, index: int) -> font_types.Tag {
	switch name {
	case "Weight":
		return {'w', 'g', 'h', 't'}
	case "Width":
		return {'w', 'd', 't', 'h'}
	case "OpticalSize":
		return {'o', 'p', 's', 'z'}
	case "Slant":
		return {'s', 'l', 'n', 't'}
	case "Italic":
		return {'i', 't', 'a', 'l'}
	}
	return {'M', 'M', 'A', '0' + u8(index)}
}
