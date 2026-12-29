package mln_third_party_read_fonts

// The fixed header holds a `Composite_Mode` as its big-endian `u8`: font_types'
// `scalar_from_raw` group cannot reach this package's types, so the accessor
// converts with `composite_mode_from_raw`.

import font_types "mln:third_party/font_types"

PAINT_GLYPH_FORMAT :: u8(10)

paint_glyph_min_byte_range :: proc(self: ^Paint_Glyph) -> Range(int) {
	return {0, paint_glyph_glyph_id_byte_range(self).end}
}

paint_glyph_min_table_bytes :: proc(self: ^Paint_Glyph) -> []u8 {
	data, _ := font_data_slice(paint_glyph_offset_data(self), paint_glyph_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
paint_glyph_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Glyph {
	table_data := table_data_read(Paint_Glyph_Fixed_Header, data, PAINT_GLYPH_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Glyph_Fixed_Header :: struct {
	format:       u8,
	paint_offset: font_types.Big_Endian(font_types.Offset24),
	glyph_id:     font_types.Big_Endian(font_types.Glyph_Id16),
}

#assert(size_of(Paint_Glyph_Fixed_Header) <= PAINT_GLYPH_MIN_SIZE)
#assert(align_of(Paint_Glyph_Fixed_Header) == 1)

// [PaintGlyph](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#format-10-paintglyph) table
Paint_Glyph :: struct {
	data: font_types.Table_Data(Paint_Glyph_Fixed_Header),
}

PAINT_GLYPH_MIN_SIZE :: size_of(u8) + size_of(font_types.Offset24) + size_of(font_types.Glyph_Id16)

// Resolve the provided offset from the start of this table.
paint_glyph_resolve_offset :: proc(self: ^Paint_Glyph, $R: typeid, offset: $O) -> (value: R, err: Read_Error) {
	return offset_resolve(offset, R, paint_glyph_offset_data(self))
}

// The table's data, from whose start its offsets count.
paint_glyph_offset_data :: #force_inline proc(self: ^Paint_Glyph) -> Font_Data {
	return {self.data.data}
}

// Set to 10.
paint_glyph_format :: proc(self: ^Paint_Glyph) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to a Paint table.
paint_glyph_paint_offset :: proc(self: ^Paint_Glyph) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).paint_offset)
}

// Attempt to resolve `paint_glyph_paint_offset`.
paint_glyph_paint :: proc(self: ^Paint_Glyph) -> (value: Paint, err: Read_Error) {
	data := paint_glyph_offset_data(self)
	return offset_resolve(paint_glyph_paint_offset(self), Paint, data)
}

// Glyph ID for the source outline.
paint_glyph_glyph_id :: proc(self: ^Paint_Glyph) -> font_types.Glyph_Id16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_id)
}

paint_glyph_format_byte_range :: proc(self: ^Paint_Glyph) -> Range(int) {
	return {0, size_of(u8)}
}

paint_glyph_paint_offset_byte_range :: proc(self: ^Paint_Glyph) -> Range(int) {
	start := paint_glyph_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_glyph_glyph_id_byte_range :: proc(self: ^Paint_Glyph) -> Range(int) {
	start := paint_glyph_paint_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Glyph_Id16))}
}

PAINT_GLYPH2_FORMAT :: u8(33)

paint_glyph2_min_byte_range :: proc(self: ^Paint_Glyph2) -> Range(int) {
	return {0, paint_glyph2_glyph_id_byte_range(self).end}
}

paint_glyph2_min_table_bytes :: proc(self: ^Paint_Glyph2) -> []u8 {
	data, _ := font_data_slice(paint_glyph2_offset_data(self), paint_glyph2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
paint_glyph2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Glyph2 {
	table_data := table_data_read(Paint_Glyph2_Fixed_Header, data, PAINT_GLYPH2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Glyph2_Fixed_Header :: struct {
	format:       u8,
	paint_offset: font_types.Big_Endian(font_types.Offset24),
	glyph_id:     font_types.Big_Endian(font_types.Glyph_Id24),
}

#assert(size_of(Paint_Glyph2_Fixed_Header) <= PAINT_GLYPH2_MIN_SIZE)
#assert(align_of(Paint_Glyph2_Fixed_Header) == 1)

// PaintGlyph2, format 33 (ISO/IEC 14496-22:2026).
Paint_Glyph2 :: struct {
	data: font_types.Table_Data(Paint_Glyph2_Fixed_Header),
}

PAINT_GLYPH2_MIN_SIZE :: size_of(u8) + size_of(font_types.Offset24) + size_of(font_types.Glyph_Id24)

// Resolve the provided offset from the start of this table.
paint_glyph2_resolve_offset :: proc(self: ^Paint_Glyph2, $R: typeid, offset: $O) -> (value: R, err: Read_Error) {
	return offset_resolve(offset, R, paint_glyph2_offset_data(self))
}

// The table's data, from whose start its offsets count.
paint_glyph2_offset_data :: #force_inline proc(self: ^Paint_Glyph2) -> Font_Data {
	return {self.data.data}
}

// Set to 33.
paint_glyph2_format :: proc(self: ^Paint_Glyph2) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to a Paint table.
paint_glyph2_paint_offset :: proc(self: ^Paint_Glyph2) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).paint_offset)
}

// Attempt to resolve `paint_glyph2_paint_offset`.
paint_glyph2_paint :: proc(self: ^Paint_Glyph2) -> (value: Paint, err: Read_Error) {
	data := paint_glyph2_offset_data(self)
	return offset_resolve(paint_glyph2_paint_offset(self), Paint, data)
}

// Glyph ID for the source outline.
paint_glyph2_glyph_id :: proc(self: ^Paint_Glyph2) -> font_types.Glyph_Id24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_id)
}

paint_glyph2_format_byte_range :: proc(self: ^Paint_Glyph2) -> Range(int) {
	return {0, size_of(u8)}
}

paint_glyph2_paint_offset_byte_range :: proc(self: ^Paint_Glyph2) -> Range(int) {
	start := paint_glyph2_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_glyph2_glyph_id_byte_range :: proc(self: ^Paint_Glyph2) -> Range(int) {
	start := paint_glyph2_paint_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Glyph_Id24))}
}

PAINT_COLR_GLYPH_FORMAT :: u8(11)

paint_colr_glyph_min_byte_range :: proc(self: ^Paint_Colr_Glyph) -> Range(int) {
	return {0, paint_colr_glyph_glyph_id_byte_range(self).end}
}

paint_colr_glyph_min_table_bytes :: proc(self: ^Paint_Colr_Glyph) -> []u8 {
	data, _ := font_data_slice(paint_colr_glyph_offset_data(self), paint_colr_glyph_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
paint_colr_glyph_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Colr_Glyph {
	table_data := table_data_read(Paint_Colr_Glyph_Fixed_Header, data, PAINT_COLR_GLYPH_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Colr_Glyph_Fixed_Header :: struct {
	format:   u8,
	glyph_id: font_types.Big_Endian(font_types.Glyph_Id16),
}

#assert(size_of(Paint_Colr_Glyph_Fixed_Header) <= PAINT_COLR_GLYPH_MIN_SIZE)
#assert(align_of(Paint_Colr_Glyph_Fixed_Header) == 1)

// [PaintColrGlyph](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#format-11-paintcolrglyph) table
Paint_Colr_Glyph :: struct {
	data: font_types.Table_Data(Paint_Colr_Glyph_Fixed_Header),
}

PAINT_COLR_GLYPH_MIN_SIZE :: size_of(u8) + size_of(font_types.Glyph_Id16)

// Resolve the provided offset from the start of this table.
paint_colr_glyph_resolve_offset :: proc(
	self: ^Paint_Colr_Glyph,
	$R: typeid,
	offset: $O,
) -> (
	value: R,
	err: Read_Error,
) {
	return offset_resolve(offset, R, paint_colr_glyph_offset_data(self))
}

// The table's data, from whose start its offsets count.
paint_colr_glyph_offset_data :: #force_inline proc(self: ^Paint_Colr_Glyph) -> Font_Data {
	return {self.data.data}
}

// Set to 11.
paint_colr_glyph_format :: proc(self: ^Paint_Colr_Glyph) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Glyph ID for a BaseGlyphList base glyph.
paint_colr_glyph_glyph_id :: proc(self: ^Paint_Colr_Glyph) -> font_types.Glyph_Id16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).glyph_id)
}

paint_colr_glyph_format_byte_range :: proc(self: ^Paint_Colr_Glyph) -> Range(int) {
	return {0, size_of(u8)}
}

paint_colr_glyph_glyph_id_byte_range :: proc(self: ^Paint_Colr_Glyph) -> Range(int) {
	start := paint_colr_glyph_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Glyph_Id16))}
}

PAINT_TRANSFORM_FORMAT :: u8(12)

paint_transform_min_byte_range :: proc(self: ^Paint_Transform) -> Range(int) {
	return {0, paint_transform_transform_offset_byte_range(self).end}
}

paint_transform_min_table_bytes :: proc(self: ^Paint_Transform) -> []u8 {
	data, _ := font_data_slice(paint_transform_offset_data(self), paint_transform_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
paint_transform_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Transform {
	table_data := table_data_read(Paint_Transform_Fixed_Header, data, PAINT_TRANSFORM_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Transform_Fixed_Header :: struct {
	format:           u8,
	paint_offset:     font_types.Big_Endian(font_types.Offset24),
	transform_offset: font_types.Big_Endian(font_types.Offset24),
}

#assert(size_of(Paint_Transform_Fixed_Header) <= PAINT_TRANSFORM_MIN_SIZE)
#assert(align_of(Paint_Transform_Fixed_Header) == 1)

// [PaintTransform](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-12-and-13-painttransform-paintvartransform) table
Paint_Transform :: struct {
	data: font_types.Table_Data(Paint_Transform_Fixed_Header),
}

PAINT_TRANSFORM_MIN_SIZE :: size_of(u8) + size_of(font_types.Offset24) + size_of(font_types.Offset24)

// Resolve the provided offset from the start of this table.
paint_transform_resolve_offset :: proc(self: ^Paint_Transform, $R: typeid, offset: $O) -> (value: R, err: Read_Error) {
	return offset_resolve(offset, R, paint_transform_offset_data(self))
}

// The table's data, from whose start its offsets count.
paint_transform_offset_data :: #force_inline proc(self: ^Paint_Transform) -> Font_Data {
	return {self.data.data}
}

// Set to 12.
paint_transform_format :: proc(self: ^Paint_Transform) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to a Paint subtable.
paint_transform_paint_offset :: proc(self: ^Paint_Transform) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).paint_offset)
}

// Attempt to resolve `paint_transform_paint_offset`.
paint_transform_paint :: proc(self: ^Paint_Transform) -> (value: Paint, err: Read_Error) {
	data := paint_transform_offset_data(self)
	return offset_resolve(paint_transform_paint_offset(self), Paint, data)
}

// Offset to an Affine2x3 table.
paint_transform_transform_offset :: proc(self: ^Paint_Transform) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).transform_offset)
}

// Attempt to resolve `paint_transform_transform_offset`.
paint_transform_transform :: proc(self: ^Paint_Transform) -> (value: Affine2x3, err: Read_Error) {
	data := paint_transform_offset_data(self)
	return offset_resolve(paint_transform_transform_offset(self), Affine2x3, data)
}

paint_transform_format_byte_range :: proc(self: ^Paint_Transform) -> Range(int) {
	return {0, size_of(u8)}
}

paint_transform_paint_offset_byte_range :: proc(self: ^Paint_Transform) -> Range(int) {
	start := paint_transform_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_transform_transform_offset_byte_range :: proc(self: ^Paint_Transform) -> Range(int) {
	start := paint_transform_paint_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

PAINT_VAR_TRANSFORM_FORMAT :: u8(13)

paint_var_transform_min_byte_range :: proc(self: ^Paint_Var_Transform) -> Range(int) {
	return {0, paint_var_transform_transform_offset_byte_range(self).end}
}

paint_var_transform_min_table_bytes :: proc(self: ^Paint_Var_Transform) -> []u8 {
	data, _ := font_data_slice(paint_var_transform_offset_data(self), paint_var_transform_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
paint_var_transform_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Var_Transform {
	table_data := table_data_read(Paint_Var_Transform_Fixed_Header, data, PAINT_VAR_TRANSFORM_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Var_Transform_Fixed_Header :: struct {
	format:           u8,
	paint_offset:     font_types.Big_Endian(font_types.Offset24),
	transform_offset: font_types.Big_Endian(font_types.Offset24),
}

#assert(size_of(Paint_Var_Transform_Fixed_Header) <= PAINT_VAR_TRANSFORM_MIN_SIZE)
#assert(align_of(Paint_Var_Transform_Fixed_Header) == 1)

// [PaintVarTransform](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-12-and-13-painttransform-paintvartransform) table
Paint_Var_Transform :: struct {
	data: font_types.Table_Data(Paint_Var_Transform_Fixed_Header),
}

PAINT_VAR_TRANSFORM_MIN_SIZE :: size_of(u8) + size_of(font_types.Offset24) + size_of(font_types.Offset24)

// Resolve the provided offset from the start of this table.
paint_var_transform_resolve_offset :: proc(
	self: ^Paint_Var_Transform,
	$R: typeid,
	offset: $O,
) -> (
	value: R,
	err: Read_Error,
) {
	return offset_resolve(offset, R, paint_var_transform_offset_data(self))
}

// The table's data, from whose start its offsets count.
paint_var_transform_offset_data :: #force_inline proc(self: ^Paint_Var_Transform) -> Font_Data {
	return {self.data.data}
}

// Set to 13.
paint_var_transform_format :: proc(self: ^Paint_Var_Transform) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to a Paint subtable.
paint_var_transform_paint_offset :: proc(self: ^Paint_Var_Transform) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).paint_offset)
}

// Attempt to resolve `paint_var_transform_paint_offset`.
paint_var_transform_paint :: proc(self: ^Paint_Var_Transform) -> (value: Paint, err: Read_Error) {
	data := paint_var_transform_offset_data(self)
	return offset_resolve(paint_var_transform_paint_offset(self), Paint, data)
}

// Offset to a VarAffine2x3 table.
paint_var_transform_transform_offset :: proc(self: ^Paint_Var_Transform) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).transform_offset)
}

// Attempt to resolve `paint_var_transform_transform_offset`.
paint_var_transform_transform :: proc(self: ^Paint_Var_Transform) -> (value: Var_Affine2x3, err: Read_Error) {
	data := paint_var_transform_offset_data(self)
	return offset_resolve(paint_var_transform_transform_offset(self), Var_Affine2x3, data)
}

paint_var_transform_format_byte_range :: proc(self: ^Paint_Var_Transform) -> Range(int) {
	return {0, size_of(u8)}
}

paint_var_transform_paint_offset_byte_range :: proc(self: ^Paint_Var_Transform) -> Range(int) {
	start := paint_var_transform_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_var_transform_transform_offset_byte_range :: proc(self: ^Paint_Var_Transform) -> Range(int) {
	start := paint_var_transform_paint_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

affine2x3_min_byte_range :: proc(self: ^Affine2x3) -> Range(int) {
	return {0, affine2x3_dy_byte_range(self).end}
}

affine2x3_min_table_bytes :: proc(self: ^Affine2x3) -> []u8 {
	data, _ := font_data_slice(affine2x3_offset_data(self), affine2x3_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
affine2x3_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Affine2x3 {
	table_data := table_data_read(Affine2x3_Fixed_Header, data, AFFINE2X3_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Affine2x3_Fixed_Header :: struct {
	xx: font_types.Big_Endian(font_types.Fixed),
	yx: font_types.Big_Endian(font_types.Fixed),
	xy: font_types.Big_Endian(font_types.Fixed),
	yy: font_types.Big_Endian(font_types.Fixed),
	dx: font_types.Big_Endian(font_types.Fixed),
	dy: font_types.Big_Endian(font_types.Fixed),
}

#assert(size_of(Affine2x3_Fixed_Header) <= AFFINE2X3_MIN_SIZE)
#assert(align_of(Affine2x3_Fixed_Header) == 1)

// [Affine2x3](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-12-and-13-painttransform-paintvartransform) record
Affine2x3 :: struct {
	data: font_types.Table_Data(Affine2x3_Fixed_Header),
}

AFFINE2X3_MIN_SIZE ::
	size_of(font_types.Fixed) +
	size_of(font_types.Fixed) +
	size_of(font_types.Fixed) +
	size_of(font_types.Fixed) +
	size_of(font_types.Fixed) +
	size_of(font_types.Fixed)

// Resolve the provided offset from the start of this table.
affine2x3_resolve_offset :: proc(self: ^Affine2x3, $R: typeid, offset: $O) -> (value: R, err: Read_Error) {
	return offset_resolve(offset, R, affine2x3_offset_data(self))
}

// The table's data, from whose start its offsets count.
affine2x3_offset_data :: #force_inline proc(self: ^Affine2x3) -> Font_Data {
	return {self.data.data}
}

// x-component of transformed x-basis vector.
affine2x3_xx :: proc(self: ^Affine2x3) -> font_types.Fixed {
	return font_types.big_endian_get(font_types.table_data_header(self.data).xx)
}

// y-component of transformed x-basis vector.
affine2x3_yx :: proc(self: ^Affine2x3) -> font_types.Fixed {
	return font_types.big_endian_get(font_types.table_data_header(self.data).yx)
}

// x-component of transformed y-basis vector.
affine2x3_xy :: proc(self: ^Affine2x3) -> font_types.Fixed {
	return font_types.big_endian_get(font_types.table_data_header(self.data).xy)
}

// y-component of transformed y-basis vector.
affine2x3_yy :: proc(self: ^Affine2x3) -> font_types.Fixed {
	return font_types.big_endian_get(font_types.table_data_header(self.data).yy)
}

// Translation in x direction.
affine2x3_dx :: proc(self: ^Affine2x3) -> font_types.Fixed {
	return font_types.big_endian_get(font_types.table_data_header(self.data).dx)
}

// Translation in y direction.
affine2x3_dy :: proc(self: ^Affine2x3) -> font_types.Fixed {
	return font_types.big_endian_get(font_types.table_data_header(self.data).dy)
}

affine2x3_xx_byte_range :: proc(self: ^Affine2x3) -> Range(int) {
	return {0, size_of(font_types.Fixed)}
}

affine2x3_yx_byte_range :: proc(self: ^Affine2x3) -> Range(int) {
	start := affine2x3_xx_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Fixed))}
}

affine2x3_xy_byte_range :: proc(self: ^Affine2x3) -> Range(int) {
	start := affine2x3_yx_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Fixed))}
}

affine2x3_yy_byte_range :: proc(self: ^Affine2x3) -> Range(int) {
	start := affine2x3_xy_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Fixed))}
}

affine2x3_dx_byte_range :: proc(self: ^Affine2x3) -> Range(int) {
	start := affine2x3_yy_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Fixed))}
}

affine2x3_dy_byte_range :: proc(self: ^Affine2x3) -> Range(int) {
	start := affine2x3_dx_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Fixed))}
}

#assert(AFFINE2X3_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
affine2x3_default :: proc() -> Affine2x3 {
	table_data, _ := font_types.table_data_make(Affine2x3_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

var_affine2x3_min_byte_range :: proc(self: ^Var_Affine2x3) -> Range(int) {
	return {0, var_affine2x3_var_index_base_byte_range(self).end}
}

var_affine2x3_min_table_bytes :: proc(self: ^Var_Affine2x3) -> []u8 {
	data, _ := font_data_slice(var_affine2x3_offset_data(self), var_affine2x3_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
var_affine2x3_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Var_Affine2x3 {
	table_data := table_data_read(Var_Affine2x3_Fixed_Header, data, VAR_AFFINE2X3_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Var_Affine2x3_Fixed_Header :: struct {
	xx:             font_types.Big_Endian(font_types.Fixed),
	yx:             font_types.Big_Endian(font_types.Fixed),
	xy:             font_types.Big_Endian(font_types.Fixed),
	yy:             font_types.Big_Endian(font_types.Fixed),
	dx:             font_types.Big_Endian(font_types.Fixed),
	dy:             font_types.Big_Endian(font_types.Fixed),
	var_index_base: font_types.Big_Endian(u32),
}

#assert(size_of(Var_Affine2x3_Fixed_Header) <= VAR_AFFINE2X3_MIN_SIZE)
#assert(align_of(Var_Affine2x3_Fixed_Header) == 1)

// [VarAffine2x3](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-12-and-13-painttransform-paintvartransform) record
Var_Affine2x3 :: struct {
	data: font_types.Table_Data(Var_Affine2x3_Fixed_Header),
}

VAR_AFFINE2X3_MIN_SIZE ::
	size_of(font_types.Fixed) +
	size_of(font_types.Fixed) +
	size_of(font_types.Fixed) +
	size_of(font_types.Fixed) +
	size_of(font_types.Fixed) +
	size_of(font_types.Fixed) +
	size_of(u32)

// Resolve the provided offset from the start of this table.
var_affine2x3_resolve_offset :: proc(self: ^Var_Affine2x3, $R: typeid, offset: $O) -> (value: R, err: Read_Error) {
	return offset_resolve(offset, R, var_affine2x3_offset_data(self))
}

// The table's data, from whose start its offsets count.
var_affine2x3_offset_data :: #force_inline proc(self: ^Var_Affine2x3) -> Font_Data {
	return {self.data.data}
}

// x-component of transformed x-basis vector. For variation, use
// varIndexBase + 0.
var_affine2x3_xx :: proc(self: ^Var_Affine2x3) -> font_types.Fixed {
	return font_types.big_endian_get(font_types.table_data_header(self.data).xx)
}

// y-component of transformed x-basis vector. For variation, use
// varIndexBase + 1.
var_affine2x3_yx :: proc(self: ^Var_Affine2x3) -> font_types.Fixed {
	return font_types.big_endian_get(font_types.table_data_header(self.data).yx)
}

// x-component of transformed y-basis vector. For variation, use
// varIndexBase + 2.
var_affine2x3_xy :: proc(self: ^Var_Affine2x3) -> font_types.Fixed {
	return font_types.big_endian_get(font_types.table_data_header(self.data).xy)
}

// y-component of transformed y-basis vector. For variation, use
// varIndexBase + 3.
var_affine2x3_yy :: proc(self: ^Var_Affine2x3) -> font_types.Fixed {
	return font_types.big_endian_get(font_types.table_data_header(self.data).yy)
}

// Translation in x direction. For variation, use varIndexBase + 4.
var_affine2x3_dx :: proc(self: ^Var_Affine2x3) -> font_types.Fixed {
	return font_types.big_endian_get(font_types.table_data_header(self.data).dx)
}

// Translation in y direction. For variation, use varIndexBase + 5.
var_affine2x3_dy :: proc(self: ^Var_Affine2x3) -> font_types.Fixed {
	return font_types.big_endian_get(font_types.table_data_header(self.data).dy)
}

// Base index into DeltaSetIndexMap.
var_affine2x3_var_index_base :: proc(self: ^Var_Affine2x3) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).var_index_base)
}

var_affine2x3_xx_byte_range :: proc(self: ^Var_Affine2x3) -> Range(int) {
	return {0, size_of(font_types.Fixed)}
}

var_affine2x3_yx_byte_range :: proc(self: ^Var_Affine2x3) -> Range(int) {
	start := var_affine2x3_xx_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Fixed))}
}

var_affine2x3_xy_byte_range :: proc(self: ^Var_Affine2x3) -> Range(int) {
	start := var_affine2x3_yx_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Fixed))}
}

var_affine2x3_yy_byte_range :: proc(self: ^Var_Affine2x3) -> Range(int) {
	start := var_affine2x3_xy_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Fixed))}
}

var_affine2x3_dx_byte_range :: proc(self: ^Var_Affine2x3) -> Range(int) {
	start := var_affine2x3_yy_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Fixed))}
}

var_affine2x3_dy_byte_range :: proc(self: ^Var_Affine2x3) -> Range(int) {
	start := var_affine2x3_dx_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Fixed))}
}

var_affine2x3_var_index_base_byte_range :: proc(self: ^Var_Affine2x3) -> Range(int) {
	start := var_affine2x3_dy_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

#assert(VAR_AFFINE2X3_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
var_affine2x3_default :: proc() -> Var_Affine2x3 {
	table_data, _ := font_types.table_data_make(Var_Affine2x3_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

PAINT_TRANSLATE_FORMAT :: u8(14)

paint_translate_min_byte_range :: proc(self: ^Paint_Translate) -> Range(int) {
	return {0, paint_translate_dy_byte_range(self).end}
}

paint_translate_min_table_bytes :: proc(self: ^Paint_Translate) -> []u8 {
	data, _ := font_data_slice(paint_translate_offset_data(self), paint_translate_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
paint_translate_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Translate {
	table_data := table_data_read(Paint_Translate_Fixed_Header, data, PAINT_TRANSLATE_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Translate_Fixed_Header :: struct {
	format:       u8,
	paint_offset: font_types.Big_Endian(font_types.Offset24),
	dx:           font_types.Big_Endian(font_types.F_Word),
	dy:           font_types.Big_Endian(font_types.F_Word),
}

#assert(size_of(Paint_Translate_Fixed_Header) <= PAINT_TRANSLATE_MIN_SIZE)
#assert(align_of(Paint_Translate_Fixed_Header) == 1)

// [PaintTranslate](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-14-and-15-painttranslate-paintvartranslate) table
Paint_Translate :: struct {
	data: font_types.Table_Data(Paint_Translate_Fixed_Header),
}

PAINT_TRANSLATE_MIN_SIZE ::
	size_of(u8) + size_of(font_types.Offset24) + size_of(font_types.F_Word) + size_of(font_types.F_Word)

// Resolve the provided offset from the start of this table.
paint_translate_resolve_offset :: proc(self: ^Paint_Translate, $R: typeid, offset: $O) -> (value: R, err: Read_Error) {
	return offset_resolve(offset, R, paint_translate_offset_data(self))
}

// The table's data, from whose start its offsets count.
paint_translate_offset_data :: #force_inline proc(self: ^Paint_Translate) -> Font_Data {
	return {self.data.data}
}

// Set to 14.
paint_translate_format :: proc(self: ^Paint_Translate) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to a Paint subtable.
paint_translate_paint_offset :: proc(self: ^Paint_Translate) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).paint_offset)
}

// Attempt to resolve `paint_translate_paint_offset`.
paint_translate_paint :: proc(self: ^Paint_Translate) -> (value: Paint, err: Read_Error) {
	data := paint_translate_offset_data(self)
	return offset_resolve(paint_translate_paint_offset(self), Paint, data)
}

// Translation in x direction.
paint_translate_dx :: proc(self: ^Paint_Translate) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).dx)
}

// Translation in y direction.
paint_translate_dy :: proc(self: ^Paint_Translate) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).dy)
}

paint_translate_format_byte_range :: proc(self: ^Paint_Translate) -> Range(int) {
	return {0, size_of(u8)}
}

paint_translate_paint_offset_byte_range :: proc(self: ^Paint_Translate) -> Range(int) {
	start := paint_translate_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_translate_dx_byte_range :: proc(self: ^Paint_Translate) -> Range(int) {
	start := paint_translate_paint_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_translate_dy_byte_range :: proc(self: ^Paint_Translate) -> Range(int) {
	start := paint_translate_dx_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

PAINT_VAR_TRANSLATE_FORMAT :: u8(15)

paint_var_translate_min_byte_range :: proc(self: ^Paint_Var_Translate) -> Range(int) {
	return {0, paint_var_translate_var_index_base_byte_range(self).end}
}

paint_var_translate_min_table_bytes :: proc(self: ^Paint_Var_Translate) -> []u8 {
	data, _ := font_data_slice(paint_var_translate_offset_data(self), paint_var_translate_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
paint_var_translate_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Var_Translate {
	table_data := table_data_read(Paint_Var_Translate_Fixed_Header, data, PAINT_VAR_TRANSLATE_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Var_Translate_Fixed_Header :: struct {
	format:         u8,
	paint_offset:   font_types.Big_Endian(font_types.Offset24),
	dx:             font_types.Big_Endian(font_types.F_Word),
	dy:             font_types.Big_Endian(font_types.F_Word),
	var_index_base: font_types.Big_Endian(u32),
}

#assert(size_of(Paint_Var_Translate_Fixed_Header) <= PAINT_VAR_TRANSLATE_MIN_SIZE)
#assert(align_of(Paint_Var_Translate_Fixed_Header) == 1)

// [PaintVarTranslate](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-14-and-15-painttranslate-paintvartranslate) table
Paint_Var_Translate :: struct {
	data: font_types.Table_Data(Paint_Var_Translate_Fixed_Header),
}

PAINT_VAR_TRANSLATE_MIN_SIZE ::
	size_of(u8) + size_of(font_types.Offset24) + size_of(font_types.F_Word) + size_of(font_types.F_Word) + size_of(u32)

// Resolve the provided offset from the start of this table.
paint_var_translate_resolve_offset :: proc(
	self: ^Paint_Var_Translate,
	$R: typeid,
	offset: $O,
) -> (
	value: R,
	err: Read_Error,
) {
	return offset_resolve(offset, R, paint_var_translate_offset_data(self))
}

// The table's data, from whose start its offsets count.
paint_var_translate_offset_data :: #force_inline proc(self: ^Paint_Var_Translate) -> Font_Data {
	return {self.data.data}
}

// Set to 15.
paint_var_translate_format :: proc(self: ^Paint_Var_Translate) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to a Paint subtable.
paint_var_translate_paint_offset :: proc(self: ^Paint_Var_Translate) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).paint_offset)
}

// Attempt to resolve `paint_var_translate_paint_offset`.
paint_var_translate_paint :: proc(self: ^Paint_Var_Translate) -> (value: Paint, err: Read_Error) {
	data := paint_var_translate_offset_data(self)
	return offset_resolve(paint_var_translate_paint_offset(self), Paint, data)
}

// Translation in x direction. For variation, use varIndexBase + 0.
paint_var_translate_dx :: proc(self: ^Paint_Var_Translate) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).dx)
}

// Translation in y direction. For variation, use varIndexBase + 1.
paint_var_translate_dy :: proc(self: ^Paint_Var_Translate) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).dy)
}

// Base index into DeltaSetIndexMap.
paint_var_translate_var_index_base :: proc(self: ^Paint_Var_Translate) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).var_index_base)
}

paint_var_translate_format_byte_range :: proc(self: ^Paint_Var_Translate) -> Range(int) {
	return {0, size_of(u8)}
}

paint_var_translate_paint_offset_byte_range :: proc(self: ^Paint_Var_Translate) -> Range(int) {
	start := paint_var_translate_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_var_translate_dx_byte_range :: proc(self: ^Paint_Var_Translate) -> Range(int) {
	start := paint_var_translate_paint_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_var_translate_dy_byte_range :: proc(self: ^Paint_Var_Translate) -> Range(int) {
	start := paint_var_translate_dx_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_var_translate_var_index_base_byte_range :: proc(self: ^Paint_Var_Translate) -> Range(int) {
	start := paint_var_translate_dy_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

PAINT_SCALE_FORMAT :: u8(16)

paint_scale_min_byte_range :: proc(self: ^Paint_Scale) -> Range(int) {
	return {0, paint_scale_scale_y_byte_range(self).end}
}

paint_scale_min_table_bytes :: proc(self: ^Paint_Scale) -> []u8 {
	data, _ := font_data_slice(paint_scale_offset_data(self), paint_scale_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
paint_scale_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Scale {
	table_data := table_data_read(Paint_Scale_Fixed_Header, data, PAINT_SCALE_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Scale_Fixed_Header :: struct {
	format:       u8,
	paint_offset: font_types.Big_Endian(font_types.Offset24),
	scale_x:      font_types.Big_Endian(font_types.F2_Dot14),
	scale_y:      font_types.Big_Endian(font_types.F2_Dot14),
}

#assert(size_of(Paint_Scale_Fixed_Header) <= PAINT_SCALE_MIN_SIZE)
#assert(align_of(Paint_Scale_Fixed_Header) == 1)

// [PaintScale](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-16-to-23-paintscale-and-variant-scaling-formats) table
Paint_Scale :: struct {
	data: font_types.Table_Data(Paint_Scale_Fixed_Header),
}

PAINT_SCALE_MIN_SIZE ::
	size_of(u8) + size_of(font_types.Offset24) + size_of(font_types.F2_Dot14) + size_of(font_types.F2_Dot14)

// Resolve the provided offset from the start of this table.
paint_scale_resolve_offset :: proc(self: ^Paint_Scale, $R: typeid, offset: $O) -> (value: R, err: Read_Error) {
	return offset_resolve(offset, R, paint_scale_offset_data(self))
}

// The table's data, from whose start its offsets count.
paint_scale_offset_data :: #force_inline proc(self: ^Paint_Scale) -> Font_Data {
	return {self.data.data}
}

// Set to 16.
paint_scale_format :: proc(self: ^Paint_Scale) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to a Paint subtable.
paint_scale_paint_offset :: proc(self: ^Paint_Scale) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).paint_offset)
}

// Attempt to resolve `paint_scale_paint_offset`.
paint_scale_paint :: proc(self: ^Paint_Scale) -> (value: Paint, err: Read_Error) {
	data := paint_scale_offset_data(self)
	return offset_resolve(paint_scale_paint_offset(self), Paint, data)
}

// Scale factor in x direction.
paint_scale_scale_x :: proc(self: ^Paint_Scale) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).scale_x)
}

// Scale factor in y direction.
paint_scale_scale_y :: proc(self: ^Paint_Scale) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).scale_y)
}

paint_scale_format_byte_range :: proc(self: ^Paint_Scale) -> Range(int) {
	return {0, size_of(u8)}
}

paint_scale_paint_offset_byte_range :: proc(self: ^Paint_Scale) -> Range(int) {
	start := paint_scale_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_scale_scale_x_byte_range :: proc(self: ^Paint_Scale) -> Range(int) {
	start := paint_scale_paint_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

paint_scale_scale_y_byte_range :: proc(self: ^Paint_Scale) -> Range(int) {
	start := paint_scale_scale_x_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

PAINT_VAR_SCALE_FORMAT :: u8(17)

paint_var_scale_min_byte_range :: proc(self: ^Paint_Var_Scale) -> Range(int) {
	return {0, paint_var_scale_var_index_base_byte_range(self).end}
}

paint_var_scale_min_table_bytes :: proc(self: ^Paint_Var_Scale) -> []u8 {
	data, _ := font_data_slice(paint_var_scale_offset_data(self), paint_var_scale_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
paint_var_scale_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Var_Scale {
	table_data := table_data_read(Paint_Var_Scale_Fixed_Header, data, PAINT_VAR_SCALE_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Var_Scale_Fixed_Header :: struct {
	format:         u8,
	paint_offset:   font_types.Big_Endian(font_types.Offset24),
	scale_x:        font_types.Big_Endian(font_types.F2_Dot14),
	scale_y:        font_types.Big_Endian(font_types.F2_Dot14),
	var_index_base: font_types.Big_Endian(u32),
}

#assert(size_of(Paint_Var_Scale_Fixed_Header) <= PAINT_VAR_SCALE_MIN_SIZE)
#assert(align_of(Paint_Var_Scale_Fixed_Header) == 1)

// [PaintVarScale](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-16-to-23-paintscale-and-variant-scaling-formats) table
Paint_Var_Scale :: struct {
	data: font_types.Table_Data(Paint_Var_Scale_Fixed_Header),
}

PAINT_VAR_SCALE_MIN_SIZE ::
	size_of(u8) +
	size_of(font_types.Offset24) +
	size_of(font_types.F2_Dot14) +
	size_of(font_types.F2_Dot14) +
	size_of(u32)

// Resolve the provided offset from the start of this table.
paint_var_scale_resolve_offset :: proc(self: ^Paint_Var_Scale, $R: typeid, offset: $O) -> (value: R, err: Read_Error) {
	return offset_resolve(offset, R, paint_var_scale_offset_data(self))
}

// The table's data, from whose start its offsets count.
paint_var_scale_offset_data :: #force_inline proc(self: ^Paint_Var_Scale) -> Font_Data {
	return {self.data.data}
}

// Set to 17.
paint_var_scale_format :: proc(self: ^Paint_Var_Scale) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to a Paint subtable.
paint_var_scale_paint_offset :: proc(self: ^Paint_Var_Scale) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).paint_offset)
}

// Attempt to resolve `paint_var_scale_paint_offset`.
paint_var_scale_paint :: proc(self: ^Paint_Var_Scale) -> (value: Paint, err: Read_Error) {
	data := paint_var_scale_offset_data(self)
	return offset_resolve(paint_var_scale_paint_offset(self), Paint, data)
}

// Scale factor in x direction. For variation, use varIndexBase +
// 0.
paint_var_scale_scale_x :: proc(self: ^Paint_Var_Scale) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).scale_x)
}

// Scale factor in y direction. For variation, use varIndexBase +
// 1.
paint_var_scale_scale_y :: proc(self: ^Paint_Var_Scale) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).scale_y)
}

// Base index into DeltaSetIndexMap.
paint_var_scale_var_index_base :: proc(self: ^Paint_Var_Scale) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).var_index_base)
}

paint_var_scale_format_byte_range :: proc(self: ^Paint_Var_Scale) -> Range(int) {
	return {0, size_of(u8)}
}

paint_var_scale_paint_offset_byte_range :: proc(self: ^Paint_Var_Scale) -> Range(int) {
	start := paint_var_scale_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_var_scale_scale_x_byte_range :: proc(self: ^Paint_Var_Scale) -> Range(int) {
	start := paint_var_scale_paint_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

paint_var_scale_scale_y_byte_range :: proc(self: ^Paint_Var_Scale) -> Range(int) {
	start := paint_var_scale_scale_x_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

paint_var_scale_var_index_base_byte_range :: proc(self: ^Paint_Var_Scale) -> Range(int) {
	start := paint_var_scale_scale_y_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

PAINT_SCALE_AROUND_CENTER_FORMAT :: u8(18)

paint_scale_around_center_min_byte_range :: proc(self: ^Paint_Scale_Around_Center) -> Range(int) {
	return {0, paint_scale_around_center_center_y_byte_range(self).end}
}

paint_scale_around_center_min_table_bytes :: proc(self: ^Paint_Scale_Around_Center) -> []u8 {
	data, _ := font_data_slice(
		paint_scale_around_center_offset_data(self),
		paint_scale_around_center_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
paint_scale_around_center_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Scale_Around_Center {
	table_data := table_data_read(
		Paint_Scale_Around_Center_Fixed_Header,
		data,
		PAINT_SCALE_AROUND_CENTER_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Scale_Around_Center_Fixed_Header :: struct {
	format:       u8,
	paint_offset: font_types.Big_Endian(font_types.Offset24),
	scale_x:      font_types.Big_Endian(font_types.F2_Dot14),
	scale_y:      font_types.Big_Endian(font_types.F2_Dot14),
	center_x:     font_types.Big_Endian(font_types.F_Word),
	center_y:     font_types.Big_Endian(font_types.F_Word),
}

#assert(size_of(Paint_Scale_Around_Center_Fixed_Header) <= PAINT_SCALE_AROUND_CENTER_MIN_SIZE)
#assert(align_of(Paint_Scale_Around_Center_Fixed_Header) == 1)

// [PaintScaleAroundCenter](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-16-to-23-paintscale-and-variant-scaling-formats) table
Paint_Scale_Around_Center :: struct {
	data: font_types.Table_Data(Paint_Scale_Around_Center_Fixed_Header),
}

PAINT_SCALE_AROUND_CENTER_MIN_SIZE ::
	size_of(u8) +
	size_of(font_types.Offset24) +
	size_of(font_types.F2_Dot14) +
	size_of(font_types.F2_Dot14) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word)

// Resolve the provided offset from the start of this table.
paint_scale_around_center_resolve_offset :: proc(
	self: ^Paint_Scale_Around_Center,
	$R: typeid,
	offset: $O,
) -> (
	value: R,
	err: Read_Error,
) {
	return offset_resolve(offset, R, paint_scale_around_center_offset_data(self))
}

// The table's data, from whose start its offsets count.
paint_scale_around_center_offset_data :: #force_inline proc(self: ^Paint_Scale_Around_Center) -> Font_Data {
	return {self.data.data}
}

// Set to 18.
paint_scale_around_center_format :: proc(self: ^Paint_Scale_Around_Center) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to a Paint subtable.
paint_scale_around_center_paint_offset :: proc(self: ^Paint_Scale_Around_Center) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).paint_offset)
}

// Attempt to resolve `paint_scale_around_center_paint_offset`.
paint_scale_around_center_paint :: proc(self: ^Paint_Scale_Around_Center) -> (value: Paint, err: Read_Error) {
	data := paint_scale_around_center_offset_data(self)
	return offset_resolve(paint_scale_around_center_paint_offset(self), Paint, data)
}

// Scale factor in x direction.
paint_scale_around_center_scale_x :: proc(self: ^Paint_Scale_Around_Center) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).scale_x)
}

// Scale factor in y direction.
paint_scale_around_center_scale_y :: proc(self: ^Paint_Scale_Around_Center) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).scale_y)
}

// x coordinate for the center of scaling.
paint_scale_around_center_center_x :: proc(self: ^Paint_Scale_Around_Center) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).center_x)
}

// y coordinate for the center of scaling.
paint_scale_around_center_center_y :: proc(self: ^Paint_Scale_Around_Center) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).center_y)
}

paint_scale_around_center_format_byte_range :: proc(self: ^Paint_Scale_Around_Center) -> Range(int) {
	return {0, size_of(u8)}
}

paint_scale_around_center_paint_offset_byte_range :: proc(self: ^Paint_Scale_Around_Center) -> Range(int) {
	start := paint_scale_around_center_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_scale_around_center_scale_x_byte_range :: proc(self: ^Paint_Scale_Around_Center) -> Range(int) {
	start := paint_scale_around_center_paint_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

paint_scale_around_center_scale_y_byte_range :: proc(self: ^Paint_Scale_Around_Center) -> Range(int) {
	start := paint_scale_around_center_scale_x_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

paint_scale_around_center_center_x_byte_range :: proc(self: ^Paint_Scale_Around_Center) -> Range(int) {
	start := paint_scale_around_center_scale_y_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_scale_around_center_center_y_byte_range :: proc(self: ^Paint_Scale_Around_Center) -> Range(int) {
	start := paint_scale_around_center_center_x_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

PAINT_VAR_SCALE_AROUND_CENTER_FORMAT :: u8(19)

paint_var_scale_around_center_min_byte_range :: proc(self: ^Paint_Var_Scale_Around_Center) -> Range(int) {
	return {0, paint_var_scale_around_center_var_index_base_byte_range(self).end}
}

paint_var_scale_around_center_min_table_bytes :: proc(self: ^Paint_Var_Scale_Around_Center) -> []u8 {
	data, _ := font_data_slice(
		paint_var_scale_around_center_offset_data(self),
		paint_var_scale_around_center_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
paint_var_scale_around_center_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Var_Scale_Around_Center {
	table_data := table_data_read(
		Paint_Var_Scale_Around_Center_Fixed_Header,
		data,
		PAINT_VAR_SCALE_AROUND_CENTER_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Var_Scale_Around_Center_Fixed_Header :: struct {
	format:         u8,
	paint_offset:   font_types.Big_Endian(font_types.Offset24),
	scale_x:        font_types.Big_Endian(font_types.F2_Dot14),
	scale_y:        font_types.Big_Endian(font_types.F2_Dot14),
	center_x:       font_types.Big_Endian(font_types.F_Word),
	center_y:       font_types.Big_Endian(font_types.F_Word),
	var_index_base: font_types.Big_Endian(u32),
}

#assert(size_of(Paint_Var_Scale_Around_Center_Fixed_Header) <= PAINT_VAR_SCALE_AROUND_CENTER_MIN_SIZE)
#assert(align_of(Paint_Var_Scale_Around_Center_Fixed_Header) == 1)

// [PaintVarScaleAroundCenter](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-16-to-23-paintscale-and-variant-scaling-formats) table
Paint_Var_Scale_Around_Center :: struct {
	data: font_types.Table_Data(Paint_Var_Scale_Around_Center_Fixed_Header),
}

PAINT_VAR_SCALE_AROUND_CENTER_MIN_SIZE ::
	size_of(u8) +
	size_of(font_types.Offset24) +
	size_of(font_types.F2_Dot14) +
	size_of(font_types.F2_Dot14) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(u32)

// Resolve the provided offset from the start of this table.
paint_var_scale_around_center_resolve_offset :: proc(
	self: ^Paint_Var_Scale_Around_Center,
	$R: typeid,
	offset: $O,
) -> (
	value: R,
	err: Read_Error,
) {
	return offset_resolve(offset, R, paint_var_scale_around_center_offset_data(self))
}

// The table's data, from whose start its offsets count.
paint_var_scale_around_center_offset_data :: #force_inline proc(self: ^Paint_Var_Scale_Around_Center) -> Font_Data {
	return {self.data.data}
}

// Set to 19.
paint_var_scale_around_center_format :: proc(self: ^Paint_Var_Scale_Around_Center) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to a Paint subtable.
paint_var_scale_around_center_paint_offset :: proc(self: ^Paint_Var_Scale_Around_Center) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).paint_offset)
}

// Attempt to resolve `paint_var_scale_around_center_paint_offset`.
paint_var_scale_around_center_paint :: proc(self: ^Paint_Var_Scale_Around_Center) -> (value: Paint, err: Read_Error) {
	data := paint_var_scale_around_center_offset_data(self)
	return offset_resolve(paint_var_scale_around_center_paint_offset(self), Paint, data)
}

// Scale factor in x direction. For variation, use varIndexBase +
// 0.
paint_var_scale_around_center_scale_x :: proc(self: ^Paint_Var_Scale_Around_Center) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).scale_x)
}

// Scale factor in y direction. For variation, use varIndexBase +
// 1.
paint_var_scale_around_center_scale_y :: proc(self: ^Paint_Var_Scale_Around_Center) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).scale_y)
}

// x coordinate for the center of scaling. For variation, use
// varIndexBase + 2.
paint_var_scale_around_center_center_x :: proc(self: ^Paint_Var_Scale_Around_Center) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).center_x)
}

// y coordinate for the center of scaling. For variation, use
// varIndexBase + 3.
paint_var_scale_around_center_center_y :: proc(self: ^Paint_Var_Scale_Around_Center) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).center_y)
}

// Base index into DeltaSetIndexMap.
paint_var_scale_around_center_var_index_base :: proc(self: ^Paint_Var_Scale_Around_Center) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).var_index_base)
}

paint_var_scale_around_center_format_byte_range :: proc(self: ^Paint_Var_Scale_Around_Center) -> Range(int) {
	return {0, size_of(u8)}
}

paint_var_scale_around_center_paint_offset_byte_range :: proc(self: ^Paint_Var_Scale_Around_Center) -> Range(int) {
	start := paint_var_scale_around_center_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_var_scale_around_center_scale_x_byte_range :: proc(self: ^Paint_Var_Scale_Around_Center) -> Range(int) {
	start := paint_var_scale_around_center_paint_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

paint_var_scale_around_center_scale_y_byte_range :: proc(self: ^Paint_Var_Scale_Around_Center) -> Range(int) {
	start := paint_var_scale_around_center_scale_x_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

paint_var_scale_around_center_center_x_byte_range :: proc(self: ^Paint_Var_Scale_Around_Center) -> Range(int) {
	start := paint_var_scale_around_center_scale_y_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_var_scale_around_center_center_y_byte_range :: proc(self: ^Paint_Var_Scale_Around_Center) -> Range(int) {
	start := paint_var_scale_around_center_center_x_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_var_scale_around_center_var_index_base_byte_range :: proc(self: ^Paint_Var_Scale_Around_Center) -> Range(int) {
	start := paint_var_scale_around_center_center_y_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

PAINT_SCALE_UNIFORM_FORMAT :: u8(20)

paint_scale_uniform_min_byte_range :: proc(self: ^Paint_Scale_Uniform) -> Range(int) {
	return {0, paint_scale_uniform_scale_byte_range(self).end}
}

paint_scale_uniform_min_table_bytes :: proc(self: ^Paint_Scale_Uniform) -> []u8 {
	data, _ := font_data_slice(paint_scale_uniform_offset_data(self), paint_scale_uniform_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
paint_scale_uniform_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Scale_Uniform {
	table_data := table_data_read(Paint_Scale_Uniform_Fixed_Header, data, PAINT_SCALE_UNIFORM_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Scale_Uniform_Fixed_Header :: struct {
	format:       u8,
	paint_offset: font_types.Big_Endian(font_types.Offset24),
	scale:        font_types.Big_Endian(font_types.F2_Dot14),
}

#assert(size_of(Paint_Scale_Uniform_Fixed_Header) <= PAINT_SCALE_UNIFORM_MIN_SIZE)
#assert(align_of(Paint_Scale_Uniform_Fixed_Header) == 1)

// [PaintScaleUniform](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-16-to-23-paintscale-and-variant-scaling-formats) table
Paint_Scale_Uniform :: struct {
	data: font_types.Table_Data(Paint_Scale_Uniform_Fixed_Header),
}

PAINT_SCALE_UNIFORM_MIN_SIZE :: size_of(u8) + size_of(font_types.Offset24) + size_of(font_types.F2_Dot14)

// Resolve the provided offset from the start of this table.
paint_scale_uniform_resolve_offset :: proc(
	self: ^Paint_Scale_Uniform,
	$R: typeid,
	offset: $O,
) -> (
	value: R,
	err: Read_Error,
) {
	return offset_resolve(offset, R, paint_scale_uniform_offset_data(self))
}

// The table's data, from whose start its offsets count.
paint_scale_uniform_offset_data :: #force_inline proc(self: ^Paint_Scale_Uniform) -> Font_Data {
	return {self.data.data}
}

// Set to 20.
paint_scale_uniform_format :: proc(self: ^Paint_Scale_Uniform) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to a Paint subtable.
paint_scale_uniform_paint_offset :: proc(self: ^Paint_Scale_Uniform) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).paint_offset)
}

// Attempt to resolve `paint_scale_uniform_paint_offset`.
paint_scale_uniform_paint :: proc(self: ^Paint_Scale_Uniform) -> (value: Paint, err: Read_Error) {
	data := paint_scale_uniform_offset_data(self)
	return offset_resolve(paint_scale_uniform_paint_offset(self), Paint, data)
}

// Scale factor in x and y directions.
paint_scale_uniform_scale :: proc(self: ^Paint_Scale_Uniform) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).scale)
}

paint_scale_uniform_format_byte_range :: proc(self: ^Paint_Scale_Uniform) -> Range(int) {
	return {0, size_of(u8)}
}

paint_scale_uniform_paint_offset_byte_range :: proc(self: ^Paint_Scale_Uniform) -> Range(int) {
	start := paint_scale_uniform_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_scale_uniform_scale_byte_range :: proc(self: ^Paint_Scale_Uniform) -> Range(int) {
	start := paint_scale_uniform_paint_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

PAINT_VAR_SCALE_UNIFORM_FORMAT :: u8(21)

paint_var_scale_uniform_min_byte_range :: proc(self: ^Paint_Var_Scale_Uniform) -> Range(int) {
	return {0, paint_var_scale_uniform_var_index_base_byte_range(self).end}
}

paint_var_scale_uniform_min_table_bytes :: proc(self: ^Paint_Var_Scale_Uniform) -> []u8 {
	data, _ := font_data_slice(paint_var_scale_uniform_offset_data(self), paint_var_scale_uniform_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
paint_var_scale_uniform_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Var_Scale_Uniform {
	table_data := table_data_read(
		Paint_Var_Scale_Uniform_Fixed_Header,
		data,
		PAINT_VAR_SCALE_UNIFORM_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Var_Scale_Uniform_Fixed_Header :: struct {
	format:         u8,
	paint_offset:   font_types.Big_Endian(font_types.Offset24),
	scale:          font_types.Big_Endian(font_types.F2_Dot14),
	var_index_base: font_types.Big_Endian(u32),
}

#assert(size_of(Paint_Var_Scale_Uniform_Fixed_Header) <= PAINT_VAR_SCALE_UNIFORM_MIN_SIZE)
#assert(align_of(Paint_Var_Scale_Uniform_Fixed_Header) == 1)

// [PaintVarScaleUniform](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-16-to-23-paintscale-and-variant-scaling-formats) table
Paint_Var_Scale_Uniform :: struct {
	data: font_types.Table_Data(Paint_Var_Scale_Uniform_Fixed_Header),
}

PAINT_VAR_SCALE_UNIFORM_MIN_SIZE ::
	size_of(u8) + size_of(font_types.Offset24) + size_of(font_types.F2_Dot14) + size_of(u32)

// Resolve the provided offset from the start of this table.
paint_var_scale_uniform_resolve_offset :: proc(
	self: ^Paint_Var_Scale_Uniform,
	$R: typeid,
	offset: $O,
) -> (
	value: R,
	err: Read_Error,
) {
	return offset_resolve(offset, R, paint_var_scale_uniform_offset_data(self))
}

// The table's data, from whose start its offsets count.
paint_var_scale_uniform_offset_data :: #force_inline proc(self: ^Paint_Var_Scale_Uniform) -> Font_Data {
	return {self.data.data}
}

// Set to 21.
paint_var_scale_uniform_format :: proc(self: ^Paint_Var_Scale_Uniform) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to a Paint subtable.
paint_var_scale_uniform_paint_offset :: proc(self: ^Paint_Var_Scale_Uniform) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).paint_offset)
}

// Attempt to resolve `paint_var_scale_uniform_paint_offset`.
paint_var_scale_uniform_paint :: proc(self: ^Paint_Var_Scale_Uniform) -> (value: Paint, err: Read_Error) {
	data := paint_var_scale_uniform_offset_data(self)
	return offset_resolve(paint_var_scale_uniform_paint_offset(self), Paint, data)
}

// Scale factor in x and y directions. For variation, use
// varIndexBase + 0.
paint_var_scale_uniform_scale :: proc(self: ^Paint_Var_Scale_Uniform) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).scale)
}

// Base index into DeltaSetIndexMap.
paint_var_scale_uniform_var_index_base :: proc(self: ^Paint_Var_Scale_Uniform) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).var_index_base)
}

paint_var_scale_uniform_format_byte_range :: proc(self: ^Paint_Var_Scale_Uniform) -> Range(int) {
	return {0, size_of(u8)}
}

paint_var_scale_uniform_paint_offset_byte_range :: proc(self: ^Paint_Var_Scale_Uniform) -> Range(int) {
	start := paint_var_scale_uniform_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_var_scale_uniform_scale_byte_range :: proc(self: ^Paint_Var_Scale_Uniform) -> Range(int) {
	start := paint_var_scale_uniform_paint_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

paint_var_scale_uniform_var_index_base_byte_range :: proc(self: ^Paint_Var_Scale_Uniform) -> Range(int) {
	start := paint_var_scale_uniform_scale_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

PAINT_SCALE_UNIFORM_AROUND_CENTER_FORMAT :: u8(22)

paint_scale_uniform_around_center_min_byte_range :: proc(self: ^Paint_Scale_Uniform_Around_Center) -> Range(int) {
	return {0, paint_scale_uniform_around_center_center_y_byte_range(self).end}
}

paint_scale_uniform_around_center_min_table_bytes :: proc(self: ^Paint_Scale_Uniform_Around_Center) -> []u8 {
	data, _ := font_data_slice(
		paint_scale_uniform_around_center_offset_data(self),
		paint_scale_uniform_around_center_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
paint_scale_uniform_around_center_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Scale_Uniform_Around_Center {
	table_data := table_data_read(
		Paint_Scale_Uniform_Around_Center_Fixed_Header,
		data,
		PAINT_SCALE_UNIFORM_AROUND_CENTER_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Scale_Uniform_Around_Center_Fixed_Header :: struct {
	format:       u8,
	paint_offset: font_types.Big_Endian(font_types.Offset24),
	scale:        font_types.Big_Endian(font_types.F2_Dot14),
	center_x:     font_types.Big_Endian(font_types.F_Word),
	center_y:     font_types.Big_Endian(font_types.F_Word),
}

#assert(size_of(Paint_Scale_Uniform_Around_Center_Fixed_Header) <= PAINT_SCALE_UNIFORM_AROUND_CENTER_MIN_SIZE)
#assert(align_of(Paint_Scale_Uniform_Around_Center_Fixed_Header) == 1)

// [PaintScaleUniformAroundCenter](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-16-to-23-paintscale-and-variant-scaling-formats) table
Paint_Scale_Uniform_Around_Center :: struct {
	data: font_types.Table_Data(Paint_Scale_Uniform_Around_Center_Fixed_Header),
}

PAINT_SCALE_UNIFORM_AROUND_CENTER_MIN_SIZE ::
	size_of(u8) +
	size_of(font_types.Offset24) +
	size_of(font_types.F2_Dot14) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word)

// Resolve the provided offset from the start of this table.
paint_scale_uniform_around_center_resolve_offset :: proc(
	self: ^Paint_Scale_Uniform_Around_Center,
	$R: typeid,
	offset: $O,
) -> (
	value: R,
	err: Read_Error,
) {
	return offset_resolve(offset, R, paint_scale_uniform_around_center_offset_data(self))
}

// The table's data, from whose start its offsets count.
paint_scale_uniform_around_center_offset_data :: #force_inline proc(
	self: ^Paint_Scale_Uniform_Around_Center,
) -> Font_Data {
	return {self.data.data}
}

// Set to 22.
paint_scale_uniform_around_center_format :: proc(self: ^Paint_Scale_Uniform_Around_Center) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to a Paint subtable.
paint_scale_uniform_around_center_paint_offset :: proc(
	self: ^Paint_Scale_Uniform_Around_Center,
) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).paint_offset)
}

// Attempt to resolve `paint_scale_uniform_around_center_paint_offset`.
paint_scale_uniform_around_center_paint :: proc(
	self: ^Paint_Scale_Uniform_Around_Center,
) -> (
	value: Paint,
	err: Read_Error,
) {
	data := paint_scale_uniform_around_center_offset_data(self)
	return offset_resolve(paint_scale_uniform_around_center_paint_offset(self), Paint, data)
}

// Scale factor in x and y directions.
paint_scale_uniform_around_center_scale :: proc(self: ^Paint_Scale_Uniform_Around_Center) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).scale)
}

// x coordinate for the center of scaling.
paint_scale_uniform_around_center_center_x :: proc(self: ^Paint_Scale_Uniform_Around_Center) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).center_x)
}

// y coordinate for the center of scaling.
paint_scale_uniform_around_center_center_y :: proc(self: ^Paint_Scale_Uniform_Around_Center) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).center_y)
}

paint_scale_uniform_around_center_format_byte_range :: proc(self: ^Paint_Scale_Uniform_Around_Center) -> Range(int) {
	return {0, size_of(u8)}
}

paint_scale_uniform_around_center_paint_offset_byte_range :: proc(
	self: ^Paint_Scale_Uniform_Around_Center,
) -> Range(int) {
	start := paint_scale_uniform_around_center_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_scale_uniform_around_center_scale_byte_range :: proc(self: ^Paint_Scale_Uniform_Around_Center) -> Range(int) {
	start := paint_scale_uniform_around_center_paint_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

paint_scale_uniform_around_center_center_x_byte_range :: proc(self: ^Paint_Scale_Uniform_Around_Center) -> Range(int) {
	start := paint_scale_uniform_around_center_scale_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_scale_uniform_around_center_center_y_byte_range :: proc(self: ^Paint_Scale_Uniform_Around_Center) -> Range(int) {
	start := paint_scale_uniform_around_center_center_x_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

PAINT_VAR_SCALE_UNIFORM_AROUND_CENTER_FORMAT :: u8(23)

paint_var_scale_uniform_around_center_min_byte_range :: proc(
	self: ^Paint_Var_Scale_Uniform_Around_Center,
) -> Range(int) {
	return {0, paint_var_scale_uniform_around_center_var_index_base_byte_range(self).end}
}

paint_var_scale_uniform_around_center_min_table_bytes :: proc(self: ^Paint_Var_Scale_Uniform_Around_Center) -> []u8 {
	data, _ := font_data_slice(
		paint_var_scale_uniform_around_center_offset_data(self),
		paint_var_scale_uniform_around_center_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
paint_var_scale_uniform_around_center_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Var_Scale_Uniform_Around_Center {
	table_data := table_data_read(
		Paint_Var_Scale_Uniform_Around_Center_Fixed_Header,
		data,
		PAINT_VAR_SCALE_UNIFORM_AROUND_CENTER_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Var_Scale_Uniform_Around_Center_Fixed_Header :: struct {
	format:         u8,
	paint_offset:   font_types.Big_Endian(font_types.Offset24),
	scale:          font_types.Big_Endian(font_types.F2_Dot14),
	center_x:       font_types.Big_Endian(font_types.F_Word),
	center_y:       font_types.Big_Endian(font_types.F_Word),
	var_index_base: font_types.Big_Endian(u32),
}

#assert(size_of(Paint_Var_Scale_Uniform_Around_Center_Fixed_Header) <= PAINT_VAR_SCALE_UNIFORM_AROUND_CENTER_MIN_SIZE)
#assert(align_of(Paint_Var_Scale_Uniform_Around_Center_Fixed_Header) == 1)

// [PaintVarScaleUniformAroundCenter](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-16-to-23-paintscale-and-variant-scaling-formats) table
Paint_Var_Scale_Uniform_Around_Center :: struct {
	data: font_types.Table_Data(Paint_Var_Scale_Uniform_Around_Center_Fixed_Header),
}

PAINT_VAR_SCALE_UNIFORM_AROUND_CENTER_MIN_SIZE ::
	size_of(u8) +
	size_of(font_types.Offset24) +
	size_of(font_types.F2_Dot14) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(u32)

// Resolve the provided offset from the start of this table.
paint_var_scale_uniform_around_center_resolve_offset :: proc(
	self: ^Paint_Var_Scale_Uniform_Around_Center,
	$R: typeid,
	offset: $O,
) -> (
	value: R,
	err: Read_Error,
) {
	return offset_resolve(offset, R, paint_var_scale_uniform_around_center_offset_data(self))
}

// The table's data, from whose start its offsets count.
paint_var_scale_uniform_around_center_offset_data :: #force_inline proc(
	self: ^Paint_Var_Scale_Uniform_Around_Center,
) -> Font_Data {
	return {self.data.data}
}

// Set to 23.
paint_var_scale_uniform_around_center_format :: proc(self: ^Paint_Var_Scale_Uniform_Around_Center) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to a Paint subtable.
paint_var_scale_uniform_around_center_paint_offset :: proc(
	self: ^Paint_Var_Scale_Uniform_Around_Center,
) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).paint_offset)
}

// Attempt to resolve `paint_var_scale_uniform_around_center_paint_offset`.
paint_var_scale_uniform_around_center_paint :: proc(
	self: ^Paint_Var_Scale_Uniform_Around_Center,
) -> (
	value: Paint,
	err: Read_Error,
) {
	data := paint_var_scale_uniform_around_center_offset_data(self)
	return offset_resolve(paint_var_scale_uniform_around_center_paint_offset(self), Paint, data)
}

// Scale factor in x and y directions. For variation, use
// varIndexBase + 0.
paint_var_scale_uniform_around_center_scale :: proc(
	self: ^Paint_Var_Scale_Uniform_Around_Center,
) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).scale)
}

// x coordinate for the center of scaling. For variation, use
// varIndexBase + 1.
paint_var_scale_uniform_around_center_center_x :: proc(
	self: ^Paint_Var_Scale_Uniform_Around_Center,
) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).center_x)
}

// y coordinate for the center of scaling. For variation, use
// varIndexBase + 2.
paint_var_scale_uniform_around_center_center_y :: proc(
	self: ^Paint_Var_Scale_Uniform_Around_Center,
) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).center_y)
}

// Base index into DeltaSetIndexMap.
paint_var_scale_uniform_around_center_var_index_base :: proc(self: ^Paint_Var_Scale_Uniform_Around_Center) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).var_index_base)
}

paint_var_scale_uniform_around_center_format_byte_range :: proc(
	self: ^Paint_Var_Scale_Uniform_Around_Center,
) -> Range(int) {
	return {0, size_of(u8)}
}

paint_var_scale_uniform_around_center_paint_offset_byte_range :: proc(
	self: ^Paint_Var_Scale_Uniform_Around_Center,
) -> Range(int) {
	start := paint_var_scale_uniform_around_center_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_var_scale_uniform_around_center_scale_byte_range :: proc(
	self: ^Paint_Var_Scale_Uniform_Around_Center,
) -> Range(int) {
	start := paint_var_scale_uniform_around_center_paint_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

paint_var_scale_uniform_around_center_center_x_byte_range :: proc(
	self: ^Paint_Var_Scale_Uniform_Around_Center,
) -> Range(int) {
	start := paint_var_scale_uniform_around_center_scale_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_var_scale_uniform_around_center_center_y_byte_range :: proc(
	self: ^Paint_Var_Scale_Uniform_Around_Center,
) -> Range(int) {
	start := paint_var_scale_uniform_around_center_center_x_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_var_scale_uniform_around_center_var_index_base_byte_range :: proc(
	self: ^Paint_Var_Scale_Uniform_Around_Center,
) -> Range(int) {
	start := paint_var_scale_uniform_around_center_center_y_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

PAINT_ROTATE_FORMAT :: u8(24)

paint_rotate_min_byte_range :: proc(self: ^Paint_Rotate) -> Range(int) {
	return {0, paint_rotate_angle_byte_range(self).end}
}

paint_rotate_min_table_bytes :: proc(self: ^Paint_Rotate) -> []u8 {
	data, _ := font_data_slice(paint_rotate_offset_data(self), paint_rotate_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
paint_rotate_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Rotate {
	table_data := table_data_read(Paint_Rotate_Fixed_Header, data, PAINT_ROTATE_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Rotate_Fixed_Header :: struct {
	format:       u8,
	paint_offset: font_types.Big_Endian(font_types.Offset24),
	angle:        font_types.Big_Endian(font_types.F2_Dot14),
}

#assert(size_of(Paint_Rotate_Fixed_Header) <= PAINT_ROTATE_MIN_SIZE)
#assert(align_of(Paint_Rotate_Fixed_Header) == 1)

// [PaintRotate](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-24-to-27-paintrotate-paintvarrotate-paintrotatearoundcenter-paintvarrotatearoundcenter) table
Paint_Rotate :: struct {
	data: font_types.Table_Data(Paint_Rotate_Fixed_Header),
}

PAINT_ROTATE_MIN_SIZE :: size_of(u8) + size_of(font_types.Offset24) + size_of(font_types.F2_Dot14)

// Resolve the provided offset from the start of this table.
paint_rotate_resolve_offset :: proc(self: ^Paint_Rotate, $R: typeid, offset: $O) -> (value: R, err: Read_Error) {
	return offset_resolve(offset, R, paint_rotate_offset_data(self))
}

// The table's data, from whose start its offsets count.
paint_rotate_offset_data :: #force_inline proc(self: ^Paint_Rotate) -> Font_Data {
	return {self.data.data}
}

// Set to 24.
paint_rotate_format :: proc(self: ^Paint_Rotate) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to a Paint subtable.
paint_rotate_paint_offset :: proc(self: ^Paint_Rotate) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).paint_offset)
}

// Attempt to resolve `paint_rotate_paint_offset`.
paint_rotate_paint :: proc(self: ^Paint_Rotate) -> (value: Paint, err: Read_Error) {
	data := paint_rotate_offset_data(self)
	return offset_resolve(paint_rotate_paint_offset(self), Paint, data)
}

// Rotation angle, 180° in counter-clockwise degrees per 1.0 of
// value.
paint_rotate_angle :: proc(self: ^Paint_Rotate) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).angle)
}

paint_rotate_format_byte_range :: proc(self: ^Paint_Rotate) -> Range(int) {
	return {0, size_of(u8)}
}

paint_rotate_paint_offset_byte_range :: proc(self: ^Paint_Rotate) -> Range(int) {
	start := paint_rotate_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_rotate_angle_byte_range :: proc(self: ^Paint_Rotate) -> Range(int) {
	start := paint_rotate_paint_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

PAINT_VAR_ROTATE_FORMAT :: u8(25)

paint_var_rotate_min_byte_range :: proc(self: ^Paint_Var_Rotate) -> Range(int) {
	return {0, paint_var_rotate_var_index_base_byte_range(self).end}
}

paint_var_rotate_min_table_bytes :: proc(self: ^Paint_Var_Rotate) -> []u8 {
	data, _ := font_data_slice(paint_var_rotate_offset_data(self), paint_var_rotate_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
paint_var_rotate_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Var_Rotate {
	table_data := table_data_read(Paint_Var_Rotate_Fixed_Header, data, PAINT_VAR_ROTATE_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Var_Rotate_Fixed_Header :: struct {
	format:         u8,
	paint_offset:   font_types.Big_Endian(font_types.Offset24),
	angle:          font_types.Big_Endian(font_types.F2_Dot14),
	var_index_base: font_types.Big_Endian(u32),
}

#assert(size_of(Paint_Var_Rotate_Fixed_Header) <= PAINT_VAR_ROTATE_MIN_SIZE)
#assert(align_of(Paint_Var_Rotate_Fixed_Header) == 1)

// [PaintVarRotate](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-24-to-27-paintrotate-paintvarrotate-paintrotatearoundcenter-paintvarrotatearoundcenter) table
Paint_Var_Rotate :: struct {
	data: font_types.Table_Data(Paint_Var_Rotate_Fixed_Header),
}

PAINT_VAR_ROTATE_MIN_SIZE :: size_of(u8) + size_of(font_types.Offset24) + size_of(font_types.F2_Dot14) + size_of(u32)

// Resolve the provided offset from the start of this table.
paint_var_rotate_resolve_offset :: proc(
	self: ^Paint_Var_Rotate,
	$R: typeid,
	offset: $O,
) -> (
	value: R,
	err: Read_Error,
) {
	return offset_resolve(offset, R, paint_var_rotate_offset_data(self))
}

// The table's data, from whose start its offsets count.
paint_var_rotate_offset_data :: #force_inline proc(self: ^Paint_Var_Rotate) -> Font_Data {
	return {self.data.data}
}

// Set to 25.
paint_var_rotate_format :: proc(self: ^Paint_Var_Rotate) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to a Paint subtable.
paint_var_rotate_paint_offset :: proc(self: ^Paint_Var_Rotate) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).paint_offset)
}

// Attempt to resolve `paint_var_rotate_paint_offset`.
paint_var_rotate_paint :: proc(self: ^Paint_Var_Rotate) -> (value: Paint, err: Read_Error) {
	data := paint_var_rotate_offset_data(self)
	return offset_resolve(paint_var_rotate_paint_offset(self), Paint, data)
}

// Rotation angle, 180° in counter-clockwise degrees per 1.0 of
// value. For variation, use varIndexBase + 0.
paint_var_rotate_angle :: proc(self: ^Paint_Var_Rotate) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).angle)
}

// Base index into DeltaSetIndexMap.
paint_var_rotate_var_index_base :: proc(self: ^Paint_Var_Rotate) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).var_index_base)
}

paint_var_rotate_format_byte_range :: proc(self: ^Paint_Var_Rotate) -> Range(int) {
	return {0, size_of(u8)}
}

paint_var_rotate_paint_offset_byte_range :: proc(self: ^Paint_Var_Rotate) -> Range(int) {
	start := paint_var_rotate_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_var_rotate_angle_byte_range :: proc(self: ^Paint_Var_Rotate) -> Range(int) {
	start := paint_var_rotate_paint_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

paint_var_rotate_var_index_base_byte_range :: proc(self: ^Paint_Var_Rotate) -> Range(int) {
	start := paint_var_rotate_angle_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

PAINT_ROTATE_AROUND_CENTER_FORMAT :: u8(26)

paint_rotate_around_center_min_byte_range :: proc(self: ^Paint_Rotate_Around_Center) -> Range(int) {
	return {0, paint_rotate_around_center_center_y_byte_range(self).end}
}

paint_rotate_around_center_min_table_bytes :: proc(self: ^Paint_Rotate_Around_Center) -> []u8 {
	data, _ := font_data_slice(
		paint_rotate_around_center_offset_data(self),
		paint_rotate_around_center_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
paint_rotate_around_center_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Rotate_Around_Center {
	table_data := table_data_read(
		Paint_Rotate_Around_Center_Fixed_Header,
		data,
		PAINT_ROTATE_AROUND_CENTER_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Rotate_Around_Center_Fixed_Header :: struct {
	format:       u8,
	paint_offset: font_types.Big_Endian(font_types.Offset24),
	angle:        font_types.Big_Endian(font_types.F2_Dot14),
	center_x:     font_types.Big_Endian(font_types.F_Word),
	center_y:     font_types.Big_Endian(font_types.F_Word),
}

#assert(size_of(Paint_Rotate_Around_Center_Fixed_Header) <= PAINT_ROTATE_AROUND_CENTER_MIN_SIZE)
#assert(align_of(Paint_Rotate_Around_Center_Fixed_Header) == 1)

// [PaintRotateAroundCenter](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-24-to-27-paintrotate-paintvarrotate-paintrotatearoundcenter-paintvarrotatearoundcenter) table
Paint_Rotate_Around_Center :: struct {
	data: font_types.Table_Data(Paint_Rotate_Around_Center_Fixed_Header),
}

PAINT_ROTATE_AROUND_CENTER_MIN_SIZE ::
	size_of(u8) +
	size_of(font_types.Offset24) +
	size_of(font_types.F2_Dot14) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word)

// Resolve the provided offset from the start of this table.
paint_rotate_around_center_resolve_offset :: proc(
	self: ^Paint_Rotate_Around_Center,
	$R: typeid,
	offset: $O,
) -> (
	value: R,
	err: Read_Error,
) {
	return offset_resolve(offset, R, paint_rotate_around_center_offset_data(self))
}

// The table's data, from whose start its offsets count.
paint_rotate_around_center_offset_data :: #force_inline proc(self: ^Paint_Rotate_Around_Center) -> Font_Data {
	return {self.data.data}
}

// Set to 26.
paint_rotate_around_center_format :: proc(self: ^Paint_Rotate_Around_Center) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to a Paint subtable.
paint_rotate_around_center_paint_offset :: proc(self: ^Paint_Rotate_Around_Center) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).paint_offset)
}

// Attempt to resolve `paint_rotate_around_center_paint_offset`.
paint_rotate_around_center_paint :: proc(self: ^Paint_Rotate_Around_Center) -> (value: Paint, err: Read_Error) {
	data := paint_rotate_around_center_offset_data(self)
	return offset_resolve(paint_rotate_around_center_paint_offset(self), Paint, data)
}

// Rotation angle, 180° in counter-clockwise degrees per 1.0 of
// value.
paint_rotate_around_center_angle :: proc(self: ^Paint_Rotate_Around_Center) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).angle)
}

// x coordinate for the center of rotation.
paint_rotate_around_center_center_x :: proc(self: ^Paint_Rotate_Around_Center) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).center_x)
}

// y coordinate for the center of rotation.
paint_rotate_around_center_center_y :: proc(self: ^Paint_Rotate_Around_Center) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).center_y)
}

paint_rotate_around_center_format_byte_range :: proc(self: ^Paint_Rotate_Around_Center) -> Range(int) {
	return {0, size_of(u8)}
}

paint_rotate_around_center_paint_offset_byte_range :: proc(self: ^Paint_Rotate_Around_Center) -> Range(int) {
	start := paint_rotate_around_center_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_rotate_around_center_angle_byte_range :: proc(self: ^Paint_Rotate_Around_Center) -> Range(int) {
	start := paint_rotate_around_center_paint_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

paint_rotate_around_center_center_x_byte_range :: proc(self: ^Paint_Rotate_Around_Center) -> Range(int) {
	start := paint_rotate_around_center_angle_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_rotate_around_center_center_y_byte_range :: proc(self: ^Paint_Rotate_Around_Center) -> Range(int) {
	start := paint_rotate_around_center_center_x_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

PAINT_VAR_ROTATE_AROUND_CENTER_FORMAT :: u8(27)

paint_var_rotate_around_center_min_byte_range :: proc(self: ^Paint_Var_Rotate_Around_Center) -> Range(int) {
	return {0, paint_var_rotate_around_center_var_index_base_byte_range(self).end}
}

paint_var_rotate_around_center_min_table_bytes :: proc(self: ^Paint_Var_Rotate_Around_Center) -> []u8 {
	data, _ := font_data_slice(
		paint_var_rotate_around_center_offset_data(self),
		paint_var_rotate_around_center_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
paint_var_rotate_around_center_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Var_Rotate_Around_Center {
	table_data := table_data_read(
		Paint_Var_Rotate_Around_Center_Fixed_Header,
		data,
		PAINT_VAR_ROTATE_AROUND_CENTER_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Var_Rotate_Around_Center_Fixed_Header :: struct {
	format:         u8,
	paint_offset:   font_types.Big_Endian(font_types.Offset24),
	angle:          font_types.Big_Endian(font_types.F2_Dot14),
	center_x:       font_types.Big_Endian(font_types.F_Word),
	center_y:       font_types.Big_Endian(font_types.F_Word),
	var_index_base: font_types.Big_Endian(u32),
}

#assert(size_of(Paint_Var_Rotate_Around_Center_Fixed_Header) <= PAINT_VAR_ROTATE_AROUND_CENTER_MIN_SIZE)
#assert(align_of(Paint_Var_Rotate_Around_Center_Fixed_Header) == 1)

// [PaintVarRotateAroundCenter](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-24-to-27-paintrotate-paintvarrotate-paintrotatearoundcenter-paintvarrotatearoundcenter) table
Paint_Var_Rotate_Around_Center :: struct {
	data: font_types.Table_Data(Paint_Var_Rotate_Around_Center_Fixed_Header),
}

PAINT_VAR_ROTATE_AROUND_CENTER_MIN_SIZE ::
	size_of(u8) +
	size_of(font_types.Offset24) +
	size_of(font_types.F2_Dot14) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(u32)

// Resolve the provided offset from the start of this table.
paint_var_rotate_around_center_resolve_offset :: proc(
	self: ^Paint_Var_Rotate_Around_Center,
	$R: typeid,
	offset: $O,
) -> (
	value: R,
	err: Read_Error,
) {
	return offset_resolve(offset, R, paint_var_rotate_around_center_offset_data(self))
}

// The table's data, from whose start its offsets count.
paint_var_rotate_around_center_offset_data :: #force_inline proc(self: ^Paint_Var_Rotate_Around_Center) -> Font_Data {
	return {self.data.data}
}

// Set to 27.
paint_var_rotate_around_center_format :: proc(self: ^Paint_Var_Rotate_Around_Center) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to a Paint subtable.
paint_var_rotate_around_center_paint_offset :: proc(self: ^Paint_Var_Rotate_Around_Center) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).paint_offset)
}

// Attempt to resolve `paint_var_rotate_around_center_paint_offset`.
paint_var_rotate_around_center_paint :: proc(
	self: ^Paint_Var_Rotate_Around_Center,
) -> (
	value: Paint,
	err: Read_Error,
) {
	data := paint_var_rotate_around_center_offset_data(self)
	return offset_resolve(paint_var_rotate_around_center_paint_offset(self), Paint, data)
}

// Rotation angle, 180° in counter-clockwise degrees per 1.0 of
// value. For variation, use varIndexBase + 0.
paint_var_rotate_around_center_angle :: proc(self: ^Paint_Var_Rotate_Around_Center) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).angle)
}

// x coordinate for the center of rotation. For variation, use
// varIndexBase + 1.
paint_var_rotate_around_center_center_x :: proc(self: ^Paint_Var_Rotate_Around_Center) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).center_x)
}

// y coordinate for the center of rotation. For variation, use
// varIndexBase + 2.
paint_var_rotate_around_center_center_y :: proc(self: ^Paint_Var_Rotate_Around_Center) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).center_y)
}

// Base index into DeltaSetIndexMap.
paint_var_rotate_around_center_var_index_base :: proc(self: ^Paint_Var_Rotate_Around_Center) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).var_index_base)
}

paint_var_rotate_around_center_format_byte_range :: proc(self: ^Paint_Var_Rotate_Around_Center) -> Range(int) {
	return {0, size_of(u8)}
}

paint_var_rotate_around_center_paint_offset_byte_range :: proc(self: ^Paint_Var_Rotate_Around_Center) -> Range(int) {
	start := paint_var_rotate_around_center_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_var_rotate_around_center_angle_byte_range :: proc(self: ^Paint_Var_Rotate_Around_Center) -> Range(int) {
	start := paint_var_rotate_around_center_paint_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

paint_var_rotate_around_center_center_x_byte_range :: proc(self: ^Paint_Var_Rotate_Around_Center) -> Range(int) {
	start := paint_var_rotate_around_center_angle_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_var_rotate_around_center_center_y_byte_range :: proc(self: ^Paint_Var_Rotate_Around_Center) -> Range(int) {
	start := paint_var_rotate_around_center_center_x_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_var_rotate_around_center_var_index_base_byte_range :: proc(self: ^Paint_Var_Rotate_Around_Center) -> Range(int) {
	start := paint_var_rotate_around_center_center_y_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

PAINT_SKEW_FORMAT :: u8(28)

paint_skew_min_byte_range :: proc(self: ^Paint_Skew) -> Range(int) {
	return {0, paint_skew_y_skew_angle_byte_range(self).end}
}

paint_skew_min_table_bytes :: proc(self: ^Paint_Skew) -> []u8 {
	data, _ := font_data_slice(paint_skew_offset_data(self), paint_skew_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
paint_skew_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Skew {
	table_data := table_data_read(Paint_Skew_Fixed_Header, data, PAINT_SKEW_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Skew_Fixed_Header :: struct {
	format:       u8,
	paint_offset: font_types.Big_Endian(font_types.Offset24),
	x_skew_angle: font_types.Big_Endian(font_types.F2_Dot14),
	y_skew_angle: font_types.Big_Endian(font_types.F2_Dot14),
}

#assert(size_of(Paint_Skew_Fixed_Header) <= PAINT_SKEW_MIN_SIZE)
#assert(align_of(Paint_Skew_Fixed_Header) == 1)

// [PaintSkew](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-28-to-31-paintskew-paintvarskew-paintskewaroundcenter-paintvarskewaroundcenter) table
Paint_Skew :: struct {
	data: font_types.Table_Data(Paint_Skew_Fixed_Header),
}

PAINT_SKEW_MIN_SIZE ::
	size_of(u8) + size_of(font_types.Offset24) + size_of(font_types.F2_Dot14) + size_of(font_types.F2_Dot14)

// Resolve the provided offset from the start of this table.
paint_skew_resolve_offset :: proc(self: ^Paint_Skew, $R: typeid, offset: $O) -> (value: R, err: Read_Error) {
	return offset_resolve(offset, R, paint_skew_offset_data(self))
}

// The table's data, from whose start its offsets count.
paint_skew_offset_data :: #force_inline proc(self: ^Paint_Skew) -> Font_Data {
	return {self.data.data}
}

// Set to 28.
paint_skew_format :: proc(self: ^Paint_Skew) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to a Paint subtable.
paint_skew_paint_offset :: proc(self: ^Paint_Skew) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).paint_offset)
}

// Attempt to resolve `paint_skew_paint_offset`.
paint_skew_paint :: proc(self: ^Paint_Skew) -> (value: Paint, err: Read_Error) {
	data := paint_skew_offset_data(self)
	return offset_resolve(paint_skew_paint_offset(self), Paint, data)
}

// Angle of skew in the direction of the x-axis, 180° in
// counter-clockwise degrees per 1.0 of value.
paint_skew_x_skew_angle :: proc(self: ^Paint_Skew) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x_skew_angle)
}

// Angle of skew in the direction of the y-axis, 180° in
// counter-clockwise degrees per 1.0 of value.
paint_skew_y_skew_angle :: proc(self: ^Paint_Skew) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_skew_angle)
}

paint_skew_format_byte_range :: proc(self: ^Paint_Skew) -> Range(int) {
	return {0, size_of(u8)}
}

paint_skew_paint_offset_byte_range :: proc(self: ^Paint_Skew) -> Range(int) {
	start := paint_skew_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_skew_x_skew_angle_byte_range :: proc(self: ^Paint_Skew) -> Range(int) {
	start := paint_skew_paint_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

paint_skew_y_skew_angle_byte_range :: proc(self: ^Paint_Skew) -> Range(int) {
	start := paint_skew_x_skew_angle_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

PAINT_VAR_SKEW_FORMAT :: u8(29)

paint_var_skew_min_byte_range :: proc(self: ^Paint_Var_Skew) -> Range(int) {
	return {0, paint_var_skew_var_index_base_byte_range(self).end}
}

paint_var_skew_min_table_bytes :: proc(self: ^Paint_Var_Skew) -> []u8 {
	data, _ := font_data_slice(paint_var_skew_offset_data(self), paint_var_skew_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
paint_var_skew_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Var_Skew {
	table_data := table_data_read(Paint_Var_Skew_Fixed_Header, data, PAINT_VAR_SKEW_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Var_Skew_Fixed_Header :: struct {
	format:         u8,
	paint_offset:   font_types.Big_Endian(font_types.Offset24),
	x_skew_angle:   font_types.Big_Endian(font_types.F2_Dot14),
	y_skew_angle:   font_types.Big_Endian(font_types.F2_Dot14),
	var_index_base: font_types.Big_Endian(u32),
}

#assert(size_of(Paint_Var_Skew_Fixed_Header) <= PAINT_VAR_SKEW_MIN_SIZE)
#assert(align_of(Paint_Var_Skew_Fixed_Header) == 1)

// [PaintVarSkew](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-28-to-31-paintskew-paintvarskew-paintskewaroundcenter-paintvarskewaroundcenter) table
Paint_Var_Skew :: struct {
	data: font_types.Table_Data(Paint_Var_Skew_Fixed_Header),
}

PAINT_VAR_SKEW_MIN_SIZE ::
	size_of(u8) +
	size_of(font_types.Offset24) +
	size_of(font_types.F2_Dot14) +
	size_of(font_types.F2_Dot14) +
	size_of(u32)

// Resolve the provided offset from the start of this table.
paint_var_skew_resolve_offset :: proc(self: ^Paint_Var_Skew, $R: typeid, offset: $O) -> (value: R, err: Read_Error) {
	return offset_resolve(offset, R, paint_var_skew_offset_data(self))
}

// The table's data, from whose start its offsets count.
paint_var_skew_offset_data :: #force_inline proc(self: ^Paint_Var_Skew) -> Font_Data {
	return {self.data.data}
}

// Set to 29.
paint_var_skew_format :: proc(self: ^Paint_Var_Skew) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to a Paint subtable.
paint_var_skew_paint_offset :: proc(self: ^Paint_Var_Skew) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).paint_offset)
}

// Attempt to resolve `paint_var_skew_paint_offset`.
paint_var_skew_paint :: proc(self: ^Paint_Var_Skew) -> (value: Paint, err: Read_Error) {
	data := paint_var_skew_offset_data(self)
	return offset_resolve(paint_var_skew_paint_offset(self), Paint, data)
}

// Angle of skew in the direction of the x-axis, 180° ┬░ in
// counter-clockwise degrees per 1.0 of value. For variation, use
// varIndexBase + 0.
paint_var_skew_x_skew_angle :: proc(self: ^Paint_Var_Skew) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x_skew_angle)
}

// Angle of skew in the direction of the y-axis, 180° in
// counter-clockwise degrees per 1.0 of value. For variation, use
// varIndexBase + 1.
paint_var_skew_y_skew_angle :: proc(self: ^Paint_Var_Skew) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_skew_angle)
}

// Base index into DeltaSetIndexMap.
paint_var_skew_var_index_base :: proc(self: ^Paint_Var_Skew) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).var_index_base)
}

paint_var_skew_format_byte_range :: proc(self: ^Paint_Var_Skew) -> Range(int) {
	return {0, size_of(u8)}
}

paint_var_skew_paint_offset_byte_range :: proc(self: ^Paint_Var_Skew) -> Range(int) {
	start := paint_var_skew_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_var_skew_x_skew_angle_byte_range :: proc(self: ^Paint_Var_Skew) -> Range(int) {
	start := paint_var_skew_paint_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

paint_var_skew_y_skew_angle_byte_range :: proc(self: ^Paint_Var_Skew) -> Range(int) {
	start := paint_var_skew_x_skew_angle_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

paint_var_skew_var_index_base_byte_range :: proc(self: ^Paint_Var_Skew) -> Range(int) {
	start := paint_var_skew_y_skew_angle_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

PAINT_SKEW_AROUND_CENTER_FORMAT :: u8(30)

paint_skew_around_center_min_byte_range :: proc(self: ^Paint_Skew_Around_Center) -> Range(int) {
	return {0, paint_skew_around_center_center_y_byte_range(self).end}
}

paint_skew_around_center_min_table_bytes :: proc(self: ^Paint_Skew_Around_Center) -> []u8 {
	data, _ := font_data_slice(
		paint_skew_around_center_offset_data(self),
		paint_skew_around_center_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
paint_skew_around_center_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Skew_Around_Center {
	table_data := table_data_read(
		Paint_Skew_Around_Center_Fixed_Header,
		data,
		PAINT_SKEW_AROUND_CENTER_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Skew_Around_Center_Fixed_Header :: struct {
	format:       u8,
	paint_offset: font_types.Big_Endian(font_types.Offset24),
	x_skew_angle: font_types.Big_Endian(font_types.F2_Dot14),
	y_skew_angle: font_types.Big_Endian(font_types.F2_Dot14),
	center_x:     font_types.Big_Endian(font_types.F_Word),
	center_y:     font_types.Big_Endian(font_types.F_Word),
}

#assert(size_of(Paint_Skew_Around_Center_Fixed_Header) <= PAINT_SKEW_AROUND_CENTER_MIN_SIZE)
#assert(align_of(Paint_Skew_Around_Center_Fixed_Header) == 1)

// [PaintSkewAroundCenter](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-28-to-31-paintskew-paintvarskew-paintskewaroundcenter-paintvarskewaroundcenter) table
Paint_Skew_Around_Center :: struct {
	data: font_types.Table_Data(Paint_Skew_Around_Center_Fixed_Header),
}

PAINT_SKEW_AROUND_CENTER_MIN_SIZE ::
	size_of(u8) +
	size_of(font_types.Offset24) +
	size_of(font_types.F2_Dot14) +
	size_of(font_types.F2_Dot14) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word)

// Resolve the provided offset from the start of this table.
paint_skew_around_center_resolve_offset :: proc(
	self: ^Paint_Skew_Around_Center,
	$R: typeid,
	offset: $O,
) -> (
	value: R,
	err: Read_Error,
) {
	return offset_resolve(offset, R, paint_skew_around_center_offset_data(self))
}

// The table's data, from whose start its offsets count.
paint_skew_around_center_offset_data :: #force_inline proc(self: ^Paint_Skew_Around_Center) -> Font_Data {
	return {self.data.data}
}

// Set to 30.
paint_skew_around_center_format :: proc(self: ^Paint_Skew_Around_Center) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to a Paint subtable.
paint_skew_around_center_paint_offset :: proc(self: ^Paint_Skew_Around_Center) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).paint_offset)
}

// Attempt to resolve `paint_skew_around_center_paint_offset`.
paint_skew_around_center_paint :: proc(self: ^Paint_Skew_Around_Center) -> (value: Paint, err: Read_Error) {
	data := paint_skew_around_center_offset_data(self)
	return offset_resolve(paint_skew_around_center_paint_offset(self), Paint, data)
}

// Angle of skew in the direction of the x-axis, 180° in
// counter-clockwise degrees per 1.0 of value.
paint_skew_around_center_x_skew_angle :: proc(self: ^Paint_Skew_Around_Center) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x_skew_angle)
}

// Angle of skew in the direction of the y-axis, 180° in
// counter-clockwise degrees per 1.0 of value.
paint_skew_around_center_y_skew_angle :: proc(self: ^Paint_Skew_Around_Center) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_skew_angle)
}

// x coordinate for the center of rotation.
paint_skew_around_center_center_x :: proc(self: ^Paint_Skew_Around_Center) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).center_x)
}

// y coordinate for the center of rotation.
paint_skew_around_center_center_y :: proc(self: ^Paint_Skew_Around_Center) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).center_y)
}

paint_skew_around_center_format_byte_range :: proc(self: ^Paint_Skew_Around_Center) -> Range(int) {
	return {0, size_of(u8)}
}

paint_skew_around_center_paint_offset_byte_range :: proc(self: ^Paint_Skew_Around_Center) -> Range(int) {
	start := paint_skew_around_center_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_skew_around_center_x_skew_angle_byte_range :: proc(self: ^Paint_Skew_Around_Center) -> Range(int) {
	start := paint_skew_around_center_paint_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

paint_skew_around_center_y_skew_angle_byte_range :: proc(self: ^Paint_Skew_Around_Center) -> Range(int) {
	start := paint_skew_around_center_x_skew_angle_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

paint_skew_around_center_center_x_byte_range :: proc(self: ^Paint_Skew_Around_Center) -> Range(int) {
	start := paint_skew_around_center_y_skew_angle_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_skew_around_center_center_y_byte_range :: proc(self: ^Paint_Skew_Around_Center) -> Range(int) {
	start := paint_skew_around_center_center_x_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

PAINT_VAR_SKEW_AROUND_CENTER_FORMAT :: u8(31)

paint_var_skew_around_center_min_byte_range :: proc(self: ^Paint_Var_Skew_Around_Center) -> Range(int) {
	return {0, paint_var_skew_around_center_var_index_base_byte_range(self).end}
}

paint_var_skew_around_center_min_table_bytes :: proc(self: ^Paint_Var_Skew_Around_Center) -> []u8 {
	data, _ := font_data_slice(
		paint_var_skew_around_center_offset_data(self),
		paint_var_skew_around_center_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
paint_var_skew_around_center_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Var_Skew_Around_Center {
	table_data := table_data_read(
		Paint_Var_Skew_Around_Center_Fixed_Header,
		data,
		PAINT_VAR_SKEW_AROUND_CENTER_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Var_Skew_Around_Center_Fixed_Header :: struct {
	format:         u8,
	paint_offset:   font_types.Big_Endian(font_types.Offset24),
	x_skew_angle:   font_types.Big_Endian(font_types.F2_Dot14),
	y_skew_angle:   font_types.Big_Endian(font_types.F2_Dot14),
	center_x:       font_types.Big_Endian(font_types.F_Word),
	center_y:       font_types.Big_Endian(font_types.F_Word),
	var_index_base: font_types.Big_Endian(u32),
}

#assert(size_of(Paint_Var_Skew_Around_Center_Fixed_Header) <= PAINT_VAR_SKEW_AROUND_CENTER_MIN_SIZE)
#assert(align_of(Paint_Var_Skew_Around_Center_Fixed_Header) == 1)

// [PaintVarSkewAroundCenter](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-28-to-31-paintskew-paintvarskew-paintskewaroundcenter-paintvarskewaroundcenter) table
Paint_Var_Skew_Around_Center :: struct {
	data: font_types.Table_Data(Paint_Var_Skew_Around_Center_Fixed_Header),
}

PAINT_VAR_SKEW_AROUND_CENTER_MIN_SIZE ::
	size_of(u8) +
	size_of(font_types.Offset24) +
	size_of(font_types.F2_Dot14) +
	size_of(font_types.F2_Dot14) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(u32)

// Resolve the provided offset from the start of this table.
paint_var_skew_around_center_resolve_offset :: proc(
	self: ^Paint_Var_Skew_Around_Center,
	$R: typeid,
	offset: $O,
) -> (
	value: R,
	err: Read_Error,
) {
	return offset_resolve(offset, R, paint_var_skew_around_center_offset_data(self))
}

// The table's data, from whose start its offsets count.
paint_var_skew_around_center_offset_data :: #force_inline proc(self: ^Paint_Var_Skew_Around_Center) -> Font_Data {
	return {self.data.data}
}

// Set to 31.
paint_var_skew_around_center_format :: proc(self: ^Paint_Var_Skew_Around_Center) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to a Paint subtable.
paint_var_skew_around_center_paint_offset :: proc(self: ^Paint_Var_Skew_Around_Center) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).paint_offset)
}

// Attempt to resolve `paint_var_skew_around_center_paint_offset`.
paint_var_skew_around_center_paint :: proc(self: ^Paint_Var_Skew_Around_Center) -> (value: Paint, err: Read_Error) {
	data := paint_var_skew_around_center_offset_data(self)
	return offset_resolve(paint_var_skew_around_center_paint_offset(self), Paint, data)
}

// Angle of skew in the direction of the x-axis, 180° in
// counter-clockwise degrees per 1.0 of value. For variation, use
// varIndexBase + 0.
paint_var_skew_around_center_x_skew_angle :: proc(self: ^Paint_Var_Skew_Around_Center) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x_skew_angle)
}

// Angle of skew in the direction of the y-axis, 180° in
// counter-clockwise degrees per 1.0 of value. For variation, use
// varIndexBase + 1.
paint_var_skew_around_center_y_skew_angle :: proc(self: ^Paint_Var_Skew_Around_Center) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_skew_angle)
}

// x coordinate for the center of rotation. For variation, use
// varIndexBase + 2.
paint_var_skew_around_center_center_x :: proc(self: ^Paint_Var_Skew_Around_Center) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).center_x)
}

// y coordinate for the center of rotation. For variation, use
// varIndexBase + 3.
paint_var_skew_around_center_center_y :: proc(self: ^Paint_Var_Skew_Around_Center) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).center_y)
}

// Base index into DeltaSetIndexMap.
paint_var_skew_around_center_var_index_base :: proc(self: ^Paint_Var_Skew_Around_Center) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).var_index_base)
}

paint_var_skew_around_center_format_byte_range :: proc(self: ^Paint_Var_Skew_Around_Center) -> Range(int) {
	return {0, size_of(u8)}
}

paint_var_skew_around_center_paint_offset_byte_range :: proc(self: ^Paint_Var_Skew_Around_Center) -> Range(int) {
	start := paint_var_skew_around_center_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_var_skew_around_center_x_skew_angle_byte_range :: proc(self: ^Paint_Var_Skew_Around_Center) -> Range(int) {
	start := paint_var_skew_around_center_paint_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

paint_var_skew_around_center_y_skew_angle_byte_range :: proc(self: ^Paint_Var_Skew_Around_Center) -> Range(int) {
	start := paint_var_skew_around_center_x_skew_angle_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

paint_var_skew_around_center_center_x_byte_range :: proc(self: ^Paint_Var_Skew_Around_Center) -> Range(int) {
	start := paint_var_skew_around_center_y_skew_angle_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_var_skew_around_center_center_y_byte_range :: proc(self: ^Paint_Var_Skew_Around_Center) -> Range(int) {
	start := paint_var_skew_around_center_center_x_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_var_skew_around_center_var_index_base_byte_range :: proc(self: ^Paint_Var_Skew_Around_Center) -> Range(int) {
	start := paint_var_skew_around_center_center_y_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

PAINT_COMPOSITE_FORMAT :: u8(32)

paint_composite_min_byte_range :: proc(self: ^Paint_Composite) -> Range(int) {
	return {0, paint_composite_backdrop_paint_offset_byte_range(self).end}
}

paint_composite_min_table_bytes :: proc(self: ^Paint_Composite) -> []u8 {
	data, _ := font_data_slice(paint_composite_offset_data(self), paint_composite_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
paint_composite_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Composite {
	table_data := table_data_read(Paint_Composite_Fixed_Header, data, PAINT_COMPOSITE_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
//
// `composite_mode` is a `Composite_Mode`, held as its `u8`.
Paint_Composite_Fixed_Header :: struct {
	format:                u8,
	source_paint_offset:   font_types.Big_Endian(font_types.Offset24),
	composite_mode:        font_types.Big_Endian(u8),
	backdrop_paint_offset: font_types.Big_Endian(font_types.Offset24),
}

#assert(size_of(Paint_Composite_Fixed_Header) <= PAINT_COMPOSITE_MIN_SIZE)
#assert(align_of(Paint_Composite_Fixed_Header) == 1)

// [PaintComposite](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#format-32-paintcomposite) table
Paint_Composite :: struct {
	data: font_types.Table_Data(Paint_Composite_Fixed_Header),
}

PAINT_COMPOSITE_MIN_SIZE ::
	size_of(u8) + size_of(font_types.Offset24) + size_of(Composite_Mode) + size_of(font_types.Offset24)

// Resolve the provided offset from the start of this table.
paint_composite_resolve_offset :: proc(self: ^Paint_Composite, $R: typeid, offset: $O) -> (value: R, err: Read_Error) {
	return offset_resolve(offset, R, paint_composite_offset_data(self))
}

// The table's data, from whose start its offsets count.
paint_composite_offset_data :: #force_inline proc(self: ^Paint_Composite) -> Font_Data {
	return {self.data.data}
}

// Set to 32.
paint_composite_format :: proc(self: ^Paint_Composite) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to a source Paint table.
paint_composite_source_paint_offset :: proc(self: ^Paint_Composite) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).source_paint_offset)
}

// Attempt to resolve `paint_composite_source_paint_offset`.
paint_composite_source_paint :: proc(self: ^Paint_Composite) -> (value: Paint, err: Read_Error) {
	data := paint_composite_offset_data(self)
	return offset_resolve(paint_composite_source_paint_offset(self), Paint, data)
}

// A CompositeMode enumeration value.
paint_composite_composite_mode :: proc(self: ^Paint_Composite) -> Composite_Mode {
	return composite_mode_from_raw(font_types.table_data_header(self.data).composite_mode.raw)
}

// Offset to a backdrop Paint table.
paint_composite_backdrop_paint_offset :: proc(self: ^Paint_Composite) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).backdrop_paint_offset)
}

// Attempt to resolve `paint_composite_backdrop_paint_offset`.
paint_composite_backdrop_paint :: proc(self: ^Paint_Composite) -> (value: Paint, err: Read_Error) {
	data := paint_composite_offset_data(self)
	return offset_resolve(paint_composite_backdrop_paint_offset(self), Paint, data)
}

paint_composite_format_byte_range :: proc(self: ^Paint_Composite) -> Range(int) {
	return {0, size_of(u8)}
}

paint_composite_source_paint_offset_byte_range :: proc(self: ^Paint_Composite) -> Range(int) {
	start := paint_composite_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_composite_composite_mode_byte_range :: proc(self: ^Paint_Composite) -> Range(int) {
	start := paint_composite_source_paint_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(Composite_Mode))}
}

paint_composite_backdrop_paint_offset_byte_range :: proc(self: ^Paint_Composite) -> Range(int) {
	start := paint_composite_composite_mode_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

// How a composite paint combines its source and backdrop paint graphs.
//
// `Src` refers to the source; `Dest` refers to the backdrop (destination).
// Porter-Duff modes control their contributions using alpha coverage. Blend
// modes combine their colors, then use source-over compositing. Separable blend
// modes operate on each RGB component; the HSL modes combine hue, saturation,
// and luminosity from the two colors.
//
// See the [OpenType specification](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#format-32-paintcomposite)
// and [Compositing and Blending Level 1](https://www.w3.org/TR/compositing-1/)
// for the compositing and blending formulas.
//
// Its default is `COMPOSITE_MODE_DEFAULT`, `.Src_Over`, not the zero value.
// derive(Debug)
Composite_Mode :: enum u8 {
	// Produce transparent black, discarding both inputs.
	Clear = 0,
	// Keep only the source.
	Src = 1,
	// Keep only the backdrop.
	Dest = 2,
	// Draw the source over the backdrop using ordinary alpha compositing.
	Src_Over = 3,
	// Draw the backdrop over the source using ordinary alpha compositing.
	Dest_Over = 4,
	// Keep the source, masked by the backdrop's alpha.
	Src_In = 5,
	// Keep the backdrop, masked by the source's alpha.
	Dest_In = 6,
	// Keep the source, masked by the inverse of the backdrop's alpha.
	Src_Out = 7,
	// Keep the backdrop, masked by the inverse of the source's alpha.
	Dest_Out = 8,
	// Draw the source over the backdrop, retaining the backdrop's alpha coverage.
	Src_Atop = 9,
	// Draw the backdrop over the source, retaining the source's alpha coverage.
	Dest_Atop = 10,
	// Combine each input masked by the inverse of the other input's alpha.
	Xor = 11,
	// Add the premultiplied colors and alpha values of both inputs.
	Plus = 12,
	// Multiply the inverted color components, then invert the result.
	Screen = 13,
	// Multiply or screen depending on the backdrop component's brightness.
	Overlay = 14,
	// Select the smaller of each pair of color components.
	Darken = 15,
	// Select the larger of each pair of color components.
	Lighten = 16,
	// Brighten the backdrop according to the source, with black leaving it unchanged.
	Color_Dodge = 17,
	// Darken the backdrop according to the source, with white leaving it unchanged.
	Color_Burn = 18,
	// Multiply or screen depending on the source component's brightness.
	Hard_Light = 19,
	// Gently darken or brighten the backdrop according to the source.
	Soft_Light = 20,
	// Take the absolute difference between corresponding color components.
	Difference = 21,
	// Produce an effect similar to difference, with lower contrast.
	Exclusion = 22,
	// Multiply corresponding color components.
	Multiply = 23,
	// Use the source hue with the backdrop saturation and luminosity.
	Hsl_Hue = 24,
	// Use the source saturation with the backdrop hue and luminosity.
	Hsl_Saturation = 25,
	// Use the source hue and saturation with the backdrop luminosity.
	Hsl_Color = 26,
	// Use the source luminosity with the backdrop hue and saturation.
	Hsl_Luminosity = 27,
	// A value that the format doesn't define.
	Unknown,
}

COMPOSITE_MODE_DEFAULT :: Composite_Mode.Src_Over

// `.Unknown` for a value that the format doesn't define.
composite_mode_make :: proc(raw: u8) -> Composite_Mode {
	switch raw {
	case 0:
		return .Clear
	case 1:
		return .Src
	case 2:
		return .Dest
	case 3:
		return .Src_Over
	case 4:
		return .Dest_Over
	case 5:
		return .Src_In
	case 6:
		return .Dest_In
	case 7:
		return .Src_Out
	case 8:
		return .Dest_Out
	case 9:
		return .Src_Atop
	case 10:
		return .Dest_Atop
	case 11:
		return .Xor
	case 12:
		return .Plus
	case 13:
		return .Screen
	case 14:
		return .Overlay
	case 15:
		return .Darken
	case 16:
		return .Lighten
	case 17:
		return .Color_Dodge
	case 18:
		return .Color_Burn
	case 19:
		return .Hard_Light
	case 20:
		return .Soft_Light
	case 21:
		return .Difference
	case 22:
		return .Exclusion
	case 23:
		return .Multiply
	case 24:
		return .Hsl_Hue
	case 25:
		return .Hsl_Saturation
	case 26:
		return .Hsl_Color
	case 27:
		return .Hsl_Luminosity
	case:
		return .Unknown
	}
}

// Not a member of font_types' `scalar_to_raw` group, which cannot reach this package.
composite_mode_to_raw :: proc(self: Composite_Mode) -> [1]u8 {
	return font_types.u8_to_raw(u8(self))
}

composite_mode_from_raw :: proc(raw: [1]u8) -> Composite_Mode {
	t := font_types.u8_from_raw(u8, raw)
	return composite_mode_make(t)
}
