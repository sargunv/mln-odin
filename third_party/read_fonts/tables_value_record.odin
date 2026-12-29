package mln_third_party_read_fonts

// A GPOS ValueRecord

import "base:intrinsics"
import "core:fmt"
import "core:strings"
import font_types "mln:third_party/font_types"

// A mask with all the device/variation index bits set
VALUE_FORMAT_ANY_DEVICE_OR_VARIDX :: Value_Format {
	.X_Placement_Device,
	.Y_Placement_Device,
	.X_Advance_Device,
	.Y_Advance_Device,
}

// Return the number of bytes required to store a `Value_Record` in this format.
value_format_record_byte_len :: #force_inline proc "contextless" (self: Value_Format) -> int {
	return int(intrinsics.count_ones(transmute(u16)self)) * size_of(u16)
}

// A GPOS ValueRecord, with fields read on demand.
//
// The contents of a value record are described by a `Value_Format` stored in
// the parent table, so a record cannot be located or interpreted on its own.
// This type stores the position of the record within its parent table's data
// alongside that format, and reads individual fields only when they are asked
// for; constructing one performs no reads at all.
//
// `value_record_equal` compares two.
Value_Record :: struct {
	// The offset data of the table *containing* the record.
	data:   Font_Data,
	// The position of the record within `data`.
	offset: u32,
	format: Value_Format,
}

// Creates a value record positioned at `offset` within `data`.
//
// `data` must be the offset data of the table containing the record, and
// not merely the bytes of the record itself: the device and variation
// index offsets in a value record are resolved relative to that table.
value_record_make :: #force_inline proc "contextless" (
	data: Font_Data,
	offset: int,
	format: Value_Format,
) -> Value_Record {
	// an offset that doesn't fit is out of bounds by definition, and
	// saturating here lets every subsequent read fail cleanly
	offset32 := u32(offset) if offset >= 0 && i64(offset) <= i64(max(u32)) else max(u32)
	return {data = data, offset = offset32, format = format}
}

// The number of bytes occupied by this record.
value_record_byte_len :: #force_inline proc "contextless" (self: Value_Record) -> int {
	return value_format_record_byte_len(self.format)
}

// Returns `true` if this record contains no fields.
value_record_is_empty :: #force_inline proc "contextless" (self: Value_Record) -> bool {
	return self.format == {}
}

// The offset data of the table containing this record.
value_record_offset_data :: #force_inline proc "contextless" (self: Value_Record) -> Font_Data {
	return self.data
}

value_record_x_placement :: #force_inline proc(self: Value_Record) -> (value: i16, ok: bool) {
	return value_record_read_i16(self, {.X_Placement})
}

value_record_y_placement :: #force_inline proc(self: Value_Record) -> (value: i16, ok: bool) {
	return value_record_read_i16(self, {.Y_Placement})
}

value_record_x_advance :: #force_inline proc(self: Value_Record) -> (advance: i16, ok: bool) {
	return value_record_read_i16(self, {.X_Advance})
}

value_record_y_advance :: #force_inline proc(self: Value_Record) -> (advance: i16, ok: bool) {
	return value_record_read_i16(self, {.Y_Advance})
}

// `ok` is false when the format has no such field.
value_record_x_placement_device :: #force_inline proc(
	self: Value_Record,
) -> (
	value: Device_Or_Variation_Index,
	err: Read_Error,
	ok: bool,
) {
	return value_record_read_device(self, {.X_Placement_Device})
}

// `ok` is false when the format has no such field.
value_record_y_placement_device :: #force_inline proc(
	self: Value_Record,
) -> (
	value: Device_Or_Variation_Index,
	err: Read_Error,
	ok: bool,
) {
	return value_record_read_device(self, {.Y_Placement_Device})
}

// `ok` is false when the format has no such field.
value_record_x_advance_device :: #force_inline proc(
	self: Value_Record,
) -> (
	value: Device_Or_Variation_Index,
	err: Read_Error,
	ok: bool,
) {
	return value_record_read_device(self, {.X_Advance_Device})
}

// `ok` is false when the format has no such field.
value_record_y_advance_device :: #force_inline proc(
	self: Value_Record,
) -> (
	value: Device_Or_Variation_Index,
	err: Read_Error,
	ok: bool,
) {
	return value_record_read_device(self, {.Y_Advance_Device})
}

// Returns the raw, unresolved offset for the given device field.
//
// The returned offset is relative to `value_record_offset_data`.
// Returns `nil` if the field is not present in this record's format, or
// if the record is truncated.
value_record_device_offset :: #force_inline proc(
	self: Value_Record,
	field: Value_Format,
) -> (
	offset: font_types.Nullable(font_types.Offset16),
	ok: bool,
) {
	pos := value_record_field_offset(self, field) or_return
	value, err := font_data_read_at(self.data, font_types.Nullable(font_types.Offset16), pos)
	return value, err == nil
}

// The raw bytes of this record. `ok` is false if the data is truncated.
value_record_bytes :: #force_inline proc(self: Value_Record) -> (record: []u8, ok: bool) {
	start := int(self.offset)
	end, overflow := intrinsics.overflow_add(start, value_record_byte_len(self))
	data := self.data.bytes
	if overflow || end > len(data) {
		return
	}
	return data[start:end], true
}

// Returns the position of `field` within `value_record_offset_data`.
// `ok` is false if this record's format doesn't include it.
//
// Fields are laid out in the order of their format bits and each occupies
// two bytes, so a field's position is fixed by the number of lower format
// bits that are set.
@(private = "file")
value_record_field_offset :: #force_inline proc "contextless" (
	self: Value_Record,
	field: Value_Format,
) -> (
	offset: int,
	ok: bool,
) {
	if !(self.format >= field) {
		return {}, false
	}
	preceding := int(intrinsics.count_ones(transmute(u16)self.format & (transmute(u16)field - 1)))
	return int(self.offset) + preceding * size_of(u16), true
}

@(private = "file")
value_record_read_i16 :: #force_inline proc(self: Value_Record, field: Value_Format) -> (value: i16, ok: bool) {
	pos := value_record_field_offset(self, field) or_return
	read, err := font_data_read_at(self.data, i16, pos)
	return read, err == nil
}

@(private = "file")
value_record_read_device :: #force_inline proc(
	self: Value_Record,
	field: Value_Format,
) -> (
	value: Device_Or_Variation_Index,
	err: Read_Error,
	ok: bool,
) {
	pos := value_record_field_offset(self, field) or_return
	offset, read_err := font_data_read_at(self.data, font_types.Nullable(font_types.Offset16), pos)
	if read_err != nil {
		return {}, read_err, true
	}
	return nullable_resolve(offset, Device_Or_Variation_Index, self.data)
}

// impl(ComputeSize)
value_record_compute_size :: #force_inline proc(
	$T: typeid,
	args: Value_Format,
) -> (
	size: int,
	err: Read_Error,
) where T ==
	Value_Record {
	return value_format_record_byte_len(args), nil
}

// impl(FontReadAt)
value_record_read_at :: #force_inline proc(
	$T: typeid,
	data: Font_Data,
	offset: int,
	args: Value_Format,
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Value_Record {
	return value_record_make(data, offset, args), nil
}

// Two records are equal when they describe the same positioning: same format,
// and the same bytes for the fields that format selects.
value_record_equal :: proc(a, b: Value_Record) -> bool {
	if a.format != b.format {
		return false
	}
	a_bytes, a_ok := value_record_bytes(a)
	b_bytes, b_ok := value_record_bytes(b)
	return a_ok == b_ok && string(a_bytes) == string(b_bytes)
}

// Writes `ValueRecord { <field>: <value>, .. }` with the fields its format has,
// and the device offsets that are not null.
value_record_debug_format :: proc(b: ^strings.Builder, self: Value_Record) {
	strings.write_string(b, "ValueRecord")
	first := true
	field :: proc(b: ^strings.Builder, first: ^bool, name: string) {
		strings.write_string(b, " { " if first^ else ", ")
		first^ = false
		strings.write_string(b, name)
		strings.write_string(b, ": ")
	}
	if x, ok := value_record_x_placement(self); ok {
		field(b, &first, "x_placement")
		fmt.sbprint(b, x)
	}
	if y, ok := value_record_y_placement(self); ok {
		field(b, &first, "y_placement")
		fmt.sbprint(b, y)
	}
	if x, ok := value_record_x_advance(self); ok {
		field(b, &first, "x_advance")
		fmt.sbprint(b, x)
	}
	if y, ok := value_record_y_advance(self); ok {
		field(b, &first, "y_advance")
		fmt.sbprint(b, y)
	}
	Device_Field :: struct {
		name:  string,
		field: Value_Format,
	}
	devices := [?]Device_Field {
		{"x_placement_device", {.X_Placement_Device}},
		{"y_placement_device", {.Y_Placement_Device}},
		{"x_advance_device", {.X_Advance_Device}},
		{"y_advance_device", {.Y_Advance_Device}},
	}
	for device in devices {
		if offset, ok := value_record_device_offset(self, device.field); ok && !font_types.nullable_is_null(offset) {
			field(b, &first, device.name)
			fmt.sbprintf(b, "Nullable(Offset16(%d))", u32(offset.offset))
		}
	}
	strings.write_string(b, " }" if !first else "")
}
