package mln_third_party_read_fonts

import "base:intrinsics"
import font_types "mln:third_party/font_types"

fvar_min_byte_range :: proc(self: ^Fvar) -> Range(int) {
	return {0, fvar_instance_size_byte_range(self).end}
}

fvar_min_table_bytes :: proc(self: ^Fvar) -> []u8 {
	data, _ := font_data_slice(fvar_offset_data(self), fvar_min_byte_range(self))
	return data.bytes
}

FVAR_TAG :: font_types.Tag{'f', 'v', 'a', 'r'}

// impl(TopLevelTable)
fvar_tag :: proc($T: typeid) -> font_types.Tag where T == Fvar {
	return FVAR_TAG
}

// impl(FontRead)
fvar_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Fvar {
	table_data := table_data_read(Fvar_Fixed_Header, data, FVAR_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Fvar_Fixed_Header :: struct {
	version:                     font_types.Big_Endian(font_types.Major_Minor),
	axis_instance_arrays_offset: font_types.Big_Endian(font_types.Offset16),
	_reserved:                   font_types.Big_Endian(u16),
	axis_count:                  font_types.Big_Endian(u16),
	axis_size:                   font_types.Big_Endian(u16),
	instance_count:              font_types.Big_Endian(u16),
	instance_size:               font_types.Big_Endian(u16),
}

#assert(size_of(Fvar_Fixed_Header) <= FVAR_MIN_SIZE)
#assert(align_of(Fvar_Fixed_Header) == 1)

// The [fvar (Font Variations)](https://docs.microsoft.com/en-us/typography/opentype/spec/fvar) table
Fvar :: struct {
	data: font_types.Table_Data(Fvar_Fixed_Header),
}

FVAR_MIN_SIZE ::
	size_of(font_types.Major_Minor) +
	size_of(font_types.Offset16) +
	size_of(u16) +
	size_of(u16) +
	size_of(u16) +
	size_of(u16) +
	size_of(u16)

// The table's data, from whose start its offsets count.
fvar_offset_data :: #force_inline proc(self: ^Fvar) -> Font_Data {
	return {self.data.data}
}

// Major version number of the font variations table — set to 1.
// Minor version number of the font variations table — set to 0.
fvar_version :: proc(self: ^Fvar) -> font_types.Major_Minor {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Offset in bytes from the beginning of the table to the start of the VariationAxisRecord array. The
// InstanceRecord array directly follows.
fvar_axis_instance_arrays_offset :: proc(self: ^Fvar) -> font_types.Offset16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).axis_instance_arrays_offset)
}

// Attempt to resolve `axis_instance_arrays_offset`.
fvar_axis_instance_arrays :: proc(self: ^Fvar) -> (value: Axis_Instance_Arrays, err: Read_Error) {
	data := fvar_offset_data(self)
	return offset_resolve_with_args(
		fvar_axis_instance_arrays_offset(self),
		Axis_Instance_Arrays,
		data,
		Axis_Instance_Arrays_Args{fvar_axis_count(self), fvar_instance_count(self), fvar_instance_size(self)},
	)
}

// The number of variation axes in the font (the number of records in the axes array).
fvar_axis_count :: proc(self: ^Fvar) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).axis_count)
}

// The size in bytes of each VariationAxisRecord — set to 20 (0x0014) for this version.
fvar_axis_size :: proc(self: ^Fvar) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).axis_size)
}

// The number of named instances defined in the font (the number of records in the instances array).
fvar_instance_count :: proc(self: ^Fvar) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).instance_count)
}

// The size in bytes of each InstanceRecord — set to either axisCount * sizeof(Fixed) + 4, or to axisCount * sizeof(Fixed) + 6.
fvar_instance_size :: proc(self: ^Fvar) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).instance_size)
}

fvar_version_byte_range :: proc(self: ^Fvar) -> Range(int) {
	return {0, size_of(font_types.Major_Minor)}
}

fvar_axis_instance_arrays_offset_byte_range :: proc(self: ^Fvar) -> Range(int) {
	start := fvar_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset16))}
}

fvar__reserved_byte_range :: proc(self: ^Fvar) -> Range(int) {
	start := fvar_axis_instance_arrays_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

fvar_axis_count_byte_range :: proc(self: ^Fvar) -> Range(int) {
	start := fvar__reserved_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

fvar_axis_size_byte_range :: proc(self: ^Fvar) -> Range(int) {
	start := fvar_axis_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

fvar_instance_count_byte_range :: proc(self: ^Fvar) -> Range(int) {
	start := fvar_axis_size_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

fvar_instance_size_byte_range :: proc(self: ^Fvar) -> Range(int) {
	start := fvar_instance_count_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

#assert(FVAR_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

axis_instance_arrays_min_byte_range :: proc(self: ^Axis_Instance_Arrays) -> Range(int) {
	return {0, axis_instance_arrays_instances_byte_range(self).end}
}

// What reading an `Axis_Instance_Arrays` needs from its `Fvar`.
Axis_Instance_Arrays_Args :: struct {
	axis_count:     u16,
	instance_count: u16,
	instance_size:  u16,
}

// impl(FontRead)
axis_instance_arrays_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	args: Axis_Instance_Arrays_Args,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Axis_Instance_Arrays {
	table_data := table_data_read(Axis_Instance_Arrays_Fixed_Header, data, AXIS_INSTANCE_ARRAYS_MIN_SIZE) or_return
	return {
			data = table_data,
			axis_count = args.axis_count,
			instance_count = args.instance_count,
			instance_size = args.instance_size,
		},
		nil
}

// The fields at the start of the table, which are read directly.
Axis_Instance_Arrays_Fixed_Header :: struct {}

#assert(size_of(Axis_Instance_Arrays_Fixed_Header) <= AXIS_INSTANCE_ARRAYS_MIN_SIZE)
#assert(align_of(Axis_Instance_Arrays_Fixed_Header) == 1)

// Shim table to handle combined axis and instance arrays.
Axis_Instance_Arrays :: struct {
	data:           font_types.Table_Data(Axis_Instance_Arrays_Fixed_Header),
	axis_count:     u16,
	instance_count: u16,
	instance_size:  u16,
}

AXIS_INSTANCE_ARRAYS_MIN_SIZE :: 0

// The table's data, from whose start its offsets count.
axis_instance_arrays_offset_data :: #force_inline proc(self: ^Axis_Instance_Arrays) -> Font_Data {
	return {self.data.data}
}

// Variation axis record array.
axis_instance_arrays_axes :: proc(self: ^Axis_Instance_Arrays) -> []Variation_Axis_Record {
	range := axis_instance_arrays_axes_byte_range(self)
	return font_data_read_array(axis_instance_arrays_offset_data(self), Variation_Axis_Record, range) or_else nil
}

// Instance record array.
axis_instance_arrays_instances :: proc(
	self: ^Axis_Instance_Arrays,
) -> Computed_Array(Instance_Record, Instance_Record_Args) {
	range := axis_instance_arrays_instances_byte_range(self)
	args := Instance_Record_Args{self.axis_count, self.instance_size}
	return computed_array_make(Instance_Record, axis_instance_arrays_offset_data(self), range, args) or_else {}
}

axis_instance_arrays_axes_byte_range :: proc(self: ^Axis_Instance_Arrays) -> Range(int) {
	axis_count := self.axis_count
	start := 0
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(axis_count), size_of(Variation_Axis_Record)),
	)
	return {start, end}
}

axis_instance_arrays_instances_byte_range :: proc(self: ^Axis_Instance_Arrays) -> Range(int) {
	instance_count := self.instance_count
	start := axis_instance_arrays_axes_byte_range(self).end
	item_size := compute_size(Instance_Record, Instance_Record_Args{self.axis_count, self.instance_size}) or_else 0
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(instance_count), item_size))
	return {start, end}
}

#assert(AXIS_INSTANCE_ARRAYS_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// The [VariationAxisRecord](https://learn.microsoft.com/en-us/typography/opentype/spec/fvar#variationaxisrecord)
Variation_Axis_Record :: struct {
	// Tag identifying the design variation for the axis.
	axis_tag:      font_types.Big_Endian(font_types.Tag),
	// The minimum coordinate value for the axis.
	min_value:     font_types.Big_Endian(font_types.Fixed),
	// The default coordinate value for the axis.
	default_value: font_types.Big_Endian(font_types.Fixed),
	// The maximum coordinate value for the axis.
	max_value:     font_types.Big_Endian(font_types.Fixed),
	// Axis qualifiers — see details below.
	flags:         font_types.Big_Endian(u16),
	// The name ID for entries in the 'name' table that provide a display name for this axis.
	axis_name_id:  font_types.Big_Endian(font_types.Name_Id),
}

#assert(
	size_of(Variation_Axis_Record) ==
	size_of(font_types.Tag) +
		size_of(font_types.Fixed) +
		size_of(font_types.Fixed) +
		size_of(font_types.Fixed) +
		size_of(u16) +
		size_of(font_types.Name_Id),
)
#assert(align_of(Variation_Axis_Record) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Variation_Axis_Record))

// Tag identifying the design variation for the axis.
variation_axis_record_axis_tag :: proc(self: Variation_Axis_Record) -> font_types.Tag {
	return font_types.big_endian_get(self.axis_tag)
}

// The minimum coordinate value for the axis.
variation_axis_record_min_value :: proc(self: Variation_Axis_Record) -> font_types.Fixed {
	return font_types.big_endian_get(self.min_value)
}

// The default coordinate value for the axis.
variation_axis_record_default_value :: proc(self: Variation_Axis_Record) -> font_types.Fixed {
	return font_types.big_endian_get(self.default_value)
}

// The maximum coordinate value for the axis.
variation_axis_record_max_value :: proc(self: Variation_Axis_Record) -> font_types.Fixed {
	return font_types.big_endian_get(self.max_value)
}

// Axis qualifiers — see details below.
variation_axis_record_flags :: proc(self: Variation_Axis_Record) -> u16 {
	return font_types.big_endian_get(self.flags)
}

// The name ID for entries in the 'name' table that provide a display name for this axis.
variation_axis_record_axis_name_id :: proc(self: Variation_Axis_Record) -> font_types.Name_Id {
	return font_types.big_endian_get(self.axis_name_id)
}
