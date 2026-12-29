package mln_third_party_read_fonts

// `Paint_Glyph` to `Composite_Mode` are in generated_colr_2.odin.
//
// The fixed headers hold an `Extend` as its big-endian `u8`: font_types'
// `scalar_from_raw` group cannot reach this package's types, so each accessor
// converts with `extend_from_raw`.
//
// `Colr_Color_Stop` is a record of the table; `Color_Stop` is what a
// `Paint_Sink` gets.

import "base:intrinsics"
import font_types "mln:third_party/font_types"

colr_min_byte_range :: proc(self: ^Colr) -> Range(int) {
	return {0, colr_num_layer_records_byte_range(self).end}
}

colr_min_table_bytes :: proc(self: ^Colr) -> []u8 {
	data, _ := font_data_slice(colr_offset_data(self), colr_min_byte_range(self))
	return data.bytes
}

COLR_TAG :: font_types.Tag{'C', 'O', 'L', 'R'}

// impl(TopLevelTable)
colr_tag :: proc($T: typeid) -> font_types.Tag where T == Colr {
	return COLR_TAG
}

// impl(FontRead)
colr_read_with_args :: proc($T: typeid, data: Font_Data, _: struct{}) -> (value: T, err: Read_Error) where T == Colr {
	table_data := table_data_read(Colr_Fixed_Header, data, COLR_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Colr_Fixed_Header :: struct {
	version:                   font_types.Big_Endian(u16),
	num_base_glyph_records:    font_types.Big_Endian(u16),
	base_glyph_records_offset: font_types.Big_Endian(font_types.Nullable(font_types.Offset32)),
	layer_records_offset:      font_types.Big_Endian(font_types.Nullable(font_types.Offset32)),
	num_layer_records:         font_types.Big_Endian(u16),
}

#assert(size_of(Colr_Fixed_Header) <= COLR_MIN_SIZE)
#assert(align_of(Colr_Fixed_Header) == 1)

// [COLR (Color)](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#colr-header) table
Colr :: struct {
	data: font_types.Table_Data(Colr_Fixed_Header),
}

COLR_MIN_SIZE ::
	size_of(u16) + size_of(u16) + size_of(font_types.Offset32) + size_of(font_types.Offset32) + size_of(u16)

// The table's data, from whose start its offsets count.
colr_offset_data :: #force_inline proc(self: ^Colr) -> Font_Data {
	return {self.data.data}
}

// Table version number - set to 0 or 1.
colr_version :: proc(self: ^Colr) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).version)
}

// Number of BaseGlyph records; may be 0 in a version 1 table.
colr_num_base_glyph_records :: proc(self: ^Colr) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_base_glyph_records)
}

// Offset to baseGlyphRecords array (may be NULL).
colr_base_glyph_records_offset :: proc(self: ^Colr) -> font_types.Nullable(font_types.Offset32) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).base_glyph_records_offset)
}

// Attempt to resolve `colr_base_glyph_records_offset`.
//
// `ok` is false for a null offset.
colr_base_glyph_records :: proc(self: ^Colr) -> (value: []Base_Glyph, err: Read_Error, ok: bool) {
	data := colr_offset_data(self)
	args := colr_num_base_glyph_records(self)
	return nullable_resolve_with_args(colr_base_glyph_records_offset(self), []Base_Glyph, data, args)
}

// Offset to layerRecords array (may be NULL).
colr_layer_records_offset :: proc(self: ^Colr) -> font_types.Nullable(font_types.Offset32) {
	return font_types.big_endian_get(font_types.table_data_header(self.data).layer_records_offset)
}

// Attempt to resolve `colr_layer_records_offset`.
//
// `ok` is false for a null offset.
colr_layer_records :: proc(self: ^Colr) -> (value: []Layer, err: Read_Error, ok: bool) {
	data := colr_offset_data(self)
	args := colr_num_layer_records(self)
	return nullable_resolve_with_args(colr_layer_records_offset(self), []Layer, data, args)
}

// Number of Layer records; may be 0 in a version 1 table.
colr_num_layer_records :: proc(self: ^Colr) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_layer_records)
}

// Offset to BaseGlyphList table.
colr_base_glyph_list_offset :: proc(self: ^Colr) -> (offset: font_types.Nullable(font_types.Offset32), ok: bool) {
	return font_data_read_optional(
		colr_offset_data(self),
		font_types.Nullable(font_types.Offset32),
		colr_base_glyph_list_offset_byte_range(self),
	)
}

// Attempt to resolve `colr_base_glyph_list_offset`.
//
// `ok` is false when the offset is absent or null.
colr_base_glyph_list :: proc(self: ^Colr) -> (value: Base_Glyph_List, err: Read_Error, ok: bool) {
	data := colr_offset_data(self)
	offset := colr_base_glyph_list_offset(self) or_return
	return nullable_resolve(offset, Base_Glyph_List, data)
}

// Offset to LayerList table (may be NULL).
colr_layer_list_offset :: proc(self: ^Colr) -> (offset: font_types.Nullable(font_types.Offset32), ok: bool) {
	return font_data_read_optional(
		colr_offset_data(self),
		font_types.Nullable(font_types.Offset32),
		colr_layer_list_offset_byte_range(self),
	)
}

// Attempt to resolve `colr_layer_list_offset`.
//
// `ok` is false when the offset is absent or null.
colr_layer_list :: proc(self: ^Colr) -> (value: Layer_List, err: Read_Error, ok: bool) {
	data := colr_offset_data(self)
	offset := colr_layer_list_offset(self) or_return
	return nullable_resolve(offset, Layer_List, data)
}

// Offset to ClipList table (may be NULL).
colr_clip_list_offset :: proc(self: ^Colr) -> (offset: font_types.Nullable(font_types.Offset32), ok: bool) {
	return font_data_read_optional(
		colr_offset_data(self),
		font_types.Nullable(font_types.Offset32),
		colr_clip_list_offset_byte_range(self),
	)
}

// Attempt to resolve `colr_clip_list_offset`.
//
// `ok` is false when the offset is absent or null.
colr_clip_list :: proc(self: ^Colr) -> (value: Clip_List, err: Read_Error, ok: bool) {
	data := colr_offset_data(self)
	offset := colr_clip_list_offset(self) or_return
	return nullable_resolve(offset, Clip_List, data)
}

// Offset to DeltaSetIndexMap table (may be NULL).
colr_var_index_map_offset :: proc(self: ^Colr) -> (offset: font_types.Nullable(font_types.Offset32), ok: bool) {
	return font_data_read_optional(
		colr_offset_data(self),
		font_types.Nullable(font_types.Offset32),
		colr_var_index_map_offset_byte_range(self),
	)
}

// Attempt to resolve `colr_var_index_map_offset`.
//
// `ok` is false when the offset is absent or null.
colr_var_index_map :: proc(self: ^Colr) -> (value: Delta_Set_Index_Map, err: Read_Error, ok: bool) {
	data := colr_offset_data(self)
	offset := colr_var_index_map_offset(self) or_return
	return nullable_resolve(offset, Delta_Set_Index_Map, data)
}

// Offset to ItemVariationStore (may be NULL).
colr_item_variation_store_offset :: proc(self: ^Colr) -> (offset: font_types.Nullable(font_types.Offset32), ok: bool) {
	return font_data_read_optional(
		colr_offset_data(self),
		font_types.Nullable(font_types.Offset32),
		colr_item_variation_store_offset_byte_range(self),
	)
}

// Attempt to resolve `colr_item_variation_store_offset`.
//
// `ok` is false when the offset is absent or null.
colr_item_variation_store :: proc(self: ^Colr) -> (value: Item_Variation_Store, err: Read_Error, ok: bool) {
	data := colr_offset_data(self)
	offset := colr_item_variation_store_offset(self) or_return
	return nullable_resolve(offset, Item_Variation_Store, data)
}

colr_version_byte_range :: proc(self: ^Colr) -> Range(int) {
	return {0, size_of(u16)}
}

colr_num_base_glyph_records_byte_range :: proc(self: ^Colr) -> Range(int) {
	start := colr_version_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

colr_base_glyph_records_offset_byte_range :: proc(self: ^Colr) -> Range(int) {
	start := colr_num_base_glyph_records_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

colr_layer_records_offset_byte_range :: proc(self: ^Colr) -> Range(int) {
	start := colr_base_glyph_records_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset32))}
}

colr_num_layer_records_byte_range :: proc(self: ^Colr) -> Range(int) {
	start := colr_layer_records_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

colr_base_glyph_list_offset_byte_range :: proc(self: ^Colr) -> Range(int) {
	start := colr_num_layer_records_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset32)) if font_types.u16_compatible(colr_version(self), 1) else start
	return {start, end}
}

colr_layer_list_offset_byte_range :: proc(self: ^Colr) -> Range(int) {
	start := colr_base_glyph_list_offset_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset32)) if font_types.u16_compatible(colr_version(self), 1) else start
	return {start, end}
}

colr_clip_list_offset_byte_range :: proc(self: ^Colr) -> Range(int) {
	start := colr_layer_list_offset_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset32)) if font_types.u16_compatible(colr_version(self), 1) else start
	return {start, end}
}

colr_var_index_map_offset_byte_range :: proc(self: ^Colr) -> Range(int) {
	start := colr_clip_list_offset_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset32)) if font_types.u16_compatible(colr_version(self), 1) else start
	return {start, end}
}

colr_item_variation_store_offset_byte_range :: proc(self: ^Colr) -> Range(int) {
	start := colr_var_index_map_offset_byte_range(self).end
	end :=
		usize_saturating_add(start, size_of(font_types.Offset32)) if font_types.u16_compatible(colr_version(self), 1) else start
	return {start, end}
}

#assert(COLR_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
colr_default :: proc() -> Colr {
	table_data, _ := font_types.table_data_make(Colr_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

// [BaseGlyph](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#baseglyph-and-layer-records) record
Base_Glyph :: struct {
	// Glyph ID of the base glyph.
	glyph_id:          font_types.Big_Endian(font_types.Glyph_Id16),
	// Index (base 0) into the layerRecords array.
	first_layer_index: font_types.Big_Endian(u16),
	// Number of color layers associated with this glyph.
	num_layers:        font_types.Big_Endian(u16),
}

// Glyph ID of the base glyph.
base_glyph_glyph_id :: proc(self: Base_Glyph) -> font_types.Glyph_Id16 {
	return font_types.big_endian_get(self.glyph_id)
}

// Index (base 0) into the layerRecords array.
base_glyph_first_layer_index :: proc(self: Base_Glyph) -> u16 {
	return font_types.big_endian_get(self.first_layer_index)
}

// Number of color layers associated with this glyph.
base_glyph_num_layers :: proc(self: Base_Glyph) -> u16 {
	return font_types.big_endian_get(self.num_layers)
}

#assert(size_of(Base_Glyph) == size_of(font_types.Glyph_Id16) + size_of(u16) + size_of(u16))
#assert(align_of(Base_Glyph) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Base_Glyph))

// [Layer](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#baseglyph-and-layer-records) record
Layer :: struct {
	// Glyph ID of the glyph used for a given layer.
	glyph_id:      font_types.Big_Endian(font_types.Glyph_Id16),
	// Index (base 0) for a palette entry in the CPAL table.
	palette_index: font_types.Big_Endian(u16),
}

// Glyph ID of the glyph used for a given layer.
layer_glyph_id :: proc(self: Layer) -> font_types.Glyph_Id16 {
	return font_types.big_endian_get(self.glyph_id)
}

// Index (base 0) for a palette entry in the CPAL table.
layer_palette_index :: proc(self: Layer) -> u16 {
	return font_types.big_endian_get(self.palette_index)
}

#assert(size_of(Layer) == size_of(font_types.Glyph_Id16) + size_of(u16))
#assert(align_of(Layer) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Layer))

base_glyph_list_min_byte_range :: proc(self: ^Base_Glyph_List) -> Range(int) {
	return {0, base_glyph_list_base_glyph_paint_records_byte_range(self).end}
}

base_glyph_list_min_table_bytes :: proc(self: ^Base_Glyph_List) -> []u8 {
	data, _ := font_data_slice(base_glyph_list_offset_data(self), base_glyph_list_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
base_glyph_list_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Base_Glyph_List {
	table_data := table_data_read(Base_Glyph_List_Fixed_Header, data, BASE_GLYPH_LIST_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Base_Glyph_List_Fixed_Header :: struct {
	num_base_glyph_paint_records: font_types.Big_Endian(u32),
}

#assert(size_of(Base_Glyph_List_Fixed_Header) <= BASE_GLYPH_LIST_MIN_SIZE)
#assert(align_of(Base_Glyph_List_Fixed_Header) == 1)

// [BaseGlyphList](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#baseglyphlist-layerlist-and-cliplist) table
Base_Glyph_List :: struct {
	data: font_types.Table_Data(Base_Glyph_List_Fixed_Header),
}

BASE_GLYPH_LIST_MIN_SIZE :: size_of(u32)

// The table's data, from whose start its offsets count.
base_glyph_list_offset_data :: #force_inline proc(self: ^Base_Glyph_List) -> Font_Data {
	return {self.data.data}
}

base_glyph_list_num_base_glyph_paint_records :: proc(self: ^Base_Glyph_List) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_base_glyph_paint_records)
}

base_glyph_list_base_glyph_paint_records :: proc(self: ^Base_Glyph_List) -> []Base_Glyph_Paint {
	range := base_glyph_list_base_glyph_paint_records_byte_range(self)
	return font_data_read_array(base_glyph_list_offset_data(self), Base_Glyph_Paint, range) or_else nil
}

base_glyph_list_num_base_glyph_paint_records_byte_range :: proc(self: ^Base_Glyph_List) -> Range(int) {
	return {0, size_of(u32)}
}

base_glyph_list_base_glyph_paint_records_byte_range :: proc(self: ^Base_Glyph_List) -> Range(int) {
	num_base_glyph_paint_records := base_glyph_list_num_base_glyph_paint_records(self)
	start := base_glyph_list_num_base_glyph_paint_records_byte_range(self).end
	end := usize_saturating_add(
		start,
		usize_saturating_mul(try_into_usize(num_base_glyph_paint_records), size_of(Base_Glyph_Paint)),
	)
	return {start, end}
}

#assert(BASE_GLYPH_LIST_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
base_glyph_list_default :: proc() -> Base_Glyph_List {
	table_data, _ := font_types.table_data_make(Base_Glyph_List_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

// [BaseGlyphPaint](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#baseglyphlist-layerlist-and-cliplist) record
Base_Glyph_Paint :: struct {
	// Glyph ID of the base glyph.
	glyph_id:     font_types.Big_Endian(font_types.Glyph_Id16),
	// Offset to a Paint table, from the beginning of the `Base_Glyph_List` table.
	paint_offset: font_types.Big_Endian(font_types.Offset32),
}

// Glyph ID of the base glyph.
base_glyph_paint_glyph_id :: proc(self: Base_Glyph_Paint) -> font_types.Glyph_Id16 {
	return font_types.big_endian_get(self.glyph_id)
}

// Offset to a Paint table, from the beginning of the `Base_Glyph_List` table.
base_glyph_paint_paint_offset :: proc(self: Base_Glyph_Paint) -> font_types.Offset32 {
	return font_types.big_endian_get(self.paint_offset)
}

// Offset to a Paint table, from the beginning of the `Base_Glyph_List` table.
//
// `data` is the parent table's `offset_data`.
base_glyph_paint_paint :: proc(self: Base_Glyph_Paint, data: Font_Data) -> (value: Paint, err: Read_Error) {
	return offset_resolve(base_glyph_paint_paint_offset(self), Paint, data)
}

#assert(size_of(Base_Glyph_Paint) == size_of(font_types.Glyph_Id16) + size_of(font_types.Offset32))
#assert(align_of(Base_Glyph_Paint) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Base_Glyph_Paint))

layer_list_min_byte_range :: proc(self: ^Layer_List) -> Range(int) {
	return {0, layer_list_paint_offsets_byte_range(self).end}
}

layer_list_min_table_bytes :: proc(self: ^Layer_List) -> []u8 {
	data, _ := font_data_slice(layer_list_offset_data(self), layer_list_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
layer_list_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Layer_List {
	table_data := table_data_read(Layer_List_Fixed_Header, data, LAYER_LIST_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Layer_List_Fixed_Header :: struct {
	num_layers: font_types.Big_Endian(u32),
}

#assert(size_of(Layer_List_Fixed_Header) <= LAYER_LIST_MIN_SIZE)
#assert(align_of(Layer_List_Fixed_Header) == 1)

// [LayerList](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#baseglyphlist-layerlist-and-cliplist) table
Layer_List :: struct {
	data: font_types.Table_Data(Layer_List_Fixed_Header),
}

LAYER_LIST_MIN_SIZE :: size_of(u32)

// The table's data, from whose start its offsets count.
layer_list_offset_data :: #force_inline proc(self: ^Layer_List) -> Font_Data {
	return {self.data.data}
}

layer_list_num_layers :: proc(self: ^Layer_List) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_layers)
}

// Offsets to Paint tables.
layer_list_paint_offsets :: proc(self: ^Layer_List) -> []font_types.Big_Endian(font_types.Offset32) {
	range := layer_list_paint_offsets_byte_range(self)
	data := layer_list_offset_data(self)
	return font_data_read_array(data, font_types.Big_Endian(font_types.Offset32), range) or_else nil
}

// A dynamically resolving wrapper for `layer_list_paint_offsets`.
layer_list_paints :: proc(self: ^Layer_List) -> Array_Of_Offsets(Paint, font_types.Offset32, struct {}) {
	data := layer_list_offset_data(self)
	offsets := layer_list_paint_offsets(self)
	return array_of_offsets_make(Paint, offsets, data)
}

layer_list_num_layers_byte_range :: proc(self: ^Layer_List) -> Range(int) {
	return {0, size_of(u32)}
}

layer_list_paint_offsets_byte_range :: proc(self: ^Layer_List) -> Range(int) {
	num_layers := layer_list_num_layers(self)
	start := layer_list_num_layers_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(num_layers), size_of(font_types.Offset32)))
	return {start, end}
}

#assert(LAYER_LIST_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
layer_list_default :: proc() -> Layer_List {
	table_data, _ := font_types.table_data_make(Layer_List_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

clip_list_min_byte_range :: proc(self: ^Clip_List) -> Range(int) {
	return {0, clip_list_clips_byte_range(self).end}
}

clip_list_min_table_bytes :: proc(self: ^Clip_List) -> []u8 {
	data, _ := font_data_slice(clip_list_offset_data(self), clip_list_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
clip_list_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Clip_List {
	table_data := table_data_read(Clip_List_Fixed_Header, data, CLIP_LIST_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Clip_List_Fixed_Header :: struct {
	format:    u8,
	num_clips: font_types.Big_Endian(u32),
}

#assert(size_of(Clip_List_Fixed_Header) <= CLIP_LIST_MIN_SIZE)
#assert(align_of(Clip_List_Fixed_Header) == 1)

// [ClipList](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#baseglyphlist-layerlist-and-cliplist) table
Clip_List :: struct {
	data: font_types.Table_Data(Clip_List_Fixed_Header),
}

CLIP_LIST_MIN_SIZE :: size_of(u8) + size_of(u32)

// The table's data, from whose start its offsets count.
clip_list_offset_data :: #force_inline proc(self: ^Clip_List) -> Font_Data {
	return {self.data.data}
}

// Set to 1.
clip_list_format :: proc(self: ^Clip_List) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Number of Clip records.
clip_list_num_clips :: proc(self: ^Clip_List) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_clips)
}

// Clip records. Sorted by startGlyphID.
clip_list_clips :: proc(self: ^Clip_List) -> []Clip {
	range := clip_list_clips_byte_range(self)
	return font_data_read_array(clip_list_offset_data(self), Clip, range) or_else nil
}

clip_list_format_byte_range :: proc(self: ^Clip_List) -> Range(int) {
	return {0, size_of(u8)}
}

clip_list_num_clips_byte_range :: proc(self: ^Clip_List) -> Range(int) {
	start := clip_list_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

clip_list_clips_byte_range :: proc(self: ^Clip_List) -> Range(int) {
	num_clips := clip_list_num_clips(self)
	start := clip_list_num_clips_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(num_clips), size_of(Clip)))
	return {start, end}
}

#assert(CLIP_LIST_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
clip_list_default :: proc() -> Clip_List {
	table_data, _ := font_types.table_data_make(Clip_List_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

// [Clip](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#baseglyphlist-layerlist-and-cliplist) record
Clip :: struct {
	// First glyph ID in the range.
	start_glyph_id:  font_types.Big_Endian(font_types.Glyph_Id16),
	// Last glyph ID in the range.
	end_glyph_id:    font_types.Big_Endian(font_types.Glyph_Id16),
	// Offset to a ClipBox table, from the beginning of the `Clip_List` table.
	clip_box_offset: font_types.Big_Endian(font_types.Offset24),
}

// First glyph ID in the range.
clip_start_glyph_id :: proc(self: Clip) -> font_types.Glyph_Id16 {
	return font_types.big_endian_get(self.start_glyph_id)
}

// Last glyph ID in the range.
clip_end_glyph_id :: proc(self: Clip) -> font_types.Glyph_Id16 {
	return font_types.big_endian_get(self.end_glyph_id)
}

// Offset to a ClipBox table, from the beginning of the `Clip_List` table.
clip_clip_box_offset :: proc(self: Clip) -> font_types.Offset24 {
	return font_types.big_endian_get(self.clip_box_offset)
}

// Offset to a ClipBox table, from the beginning of the `Clip_List` table.
//
// `data` is the parent table's `offset_data`.
clip_clip_box :: proc(self: Clip, data: Font_Data) -> (value: Clip_Box, err: Read_Error) {
	return offset_resolve(clip_clip_box_offset(self), Clip_Box, data)
}

#assert(
	size_of(Clip) == size_of(font_types.Glyph_Id16) + size_of(font_types.Glyph_Id16) + size_of(font_types.Offset24),
)
#assert(align_of(Clip) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Clip))

// [ClipBox](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#baseglyphlist-layerlist-and-cliplist) table
//
// Its default is `clip_box_default()`, not the zero value.
Clip_Box :: union #no_nil {
	Clip_Box_Format1,
	Clip_Box_Format2,
}

// A default `Clip_Box_Format1`.
clip_box_default :: proc() -> Clip_Box {
	return clip_box_format1_default()
}

// Set to 1.
clip_box_format :: proc(self: ^Clip_Box) -> u8 {
	switch &item in self {
	case Clip_Box_Format1:
		return clip_box_format1_format(&item)
	case Clip_Box_Format2:
		return clip_box_format2_format(&item)
	}
	return 0
}

// Minimum x of clip box.
clip_box_x_min :: proc(self: ^Clip_Box) -> font_types.F_Word {
	switch &item in self {
	case Clip_Box_Format1:
		return clip_box_format1_x_min(&item)
	case Clip_Box_Format2:
		return clip_box_format2_x_min(&item)
	}
	return {}
}

// Minimum y of clip box.
clip_box_y_min :: proc(self: ^Clip_Box) -> font_types.F_Word {
	switch &item in self {
	case Clip_Box_Format1:
		return clip_box_format1_y_min(&item)
	case Clip_Box_Format2:
		return clip_box_format2_y_min(&item)
	}
	return {}
}

// Maximum x of clip box.
clip_box_x_max :: proc(self: ^Clip_Box) -> font_types.F_Word {
	switch &item in self {
	case Clip_Box_Format1:
		return clip_box_format1_x_max(&item)
	case Clip_Box_Format2:
		return clip_box_format2_x_max(&item)
	}
	return {}
}

// Maximum y of clip box.
clip_box_y_max :: proc(self: ^Clip_Box) -> font_types.F_Word {
	switch &item in self {
	case Clip_Box_Format1:
		return clip_box_format1_y_max(&item)
	case Clip_Box_Format2:
		return clip_box_format2_y_max(&item)
	}
	return {}
}

// impl(FontRead)
clip_box_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Clip_Box {
	format := font_data_read_at(data, u8, 0) or_return
	switch format {
	case CLIP_BOX_FORMAT1_FORMAT:
		table := font_read_read(Clip_Box_Format1, data) or_return
		return table, nil
	case CLIP_BOX_FORMAT2_FORMAT:
		table := font_read_read(Clip_Box_Format2, data) or_return
		return table, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

clip_box_min_byte_range :: proc(self: ^Clip_Box) -> Range(int) {
	switch &item in self {
	case Clip_Box_Format1:
		return clip_box_format1_min_byte_range(&item)
	case Clip_Box_Format2:
		return clip_box_format2_min_byte_range(&item)
	}
	return {}
}

clip_box_min_table_bytes :: proc(self: ^Clip_Box) -> []u8 {
	switch &item in self {
	case Clip_Box_Format1:
		return clip_box_format1_min_table_bytes(&item)
	case Clip_Box_Format2:
		return clip_box_format2_min_table_bytes(&item)
	}
	return nil
}

CLIP_BOX_FORMAT1_FORMAT :: u8(1)

clip_box_format1_min_byte_range :: proc(self: ^Clip_Box_Format1) -> Range(int) {
	return {0, clip_box_format1_y_max_byte_range(self).end}
}

clip_box_format1_min_table_bytes :: proc(self: ^Clip_Box_Format1) -> []u8 {
	data, _ := font_data_slice(clip_box_format1_offset_data(self), clip_box_format1_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
clip_box_format1_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Clip_Box_Format1 {
	table_data := table_data_read(Clip_Box_Format1_Fixed_Header, data, CLIP_BOX_FORMAT1_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Clip_Box_Format1_Fixed_Header :: struct {
	format: u8,
	x_min:  font_types.Big_Endian(font_types.F_Word),
	y_min:  font_types.Big_Endian(font_types.F_Word),
	x_max:  font_types.Big_Endian(font_types.F_Word),
	y_max:  font_types.Big_Endian(font_types.F_Word),
}

#assert(size_of(Clip_Box_Format1_Fixed_Header) <= CLIP_BOX_FORMAT1_MIN_SIZE)
#assert(align_of(Clip_Box_Format1_Fixed_Header) == 1)

// [ClipBoxFormat1](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#baseglyphlist-layerlist-and-cliplist) record
Clip_Box_Format1 :: struct {
	data: font_types.Table_Data(Clip_Box_Format1_Fixed_Header),
}

CLIP_BOX_FORMAT1_MIN_SIZE ::
	size_of(u8) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word)

// The table's data, from whose start its offsets count.
clip_box_format1_offset_data :: #force_inline proc(self: ^Clip_Box_Format1) -> Font_Data {
	return {self.data.data}
}

// Set to 1.
clip_box_format1_format :: proc(self: ^Clip_Box_Format1) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Minimum x of clip box.
clip_box_format1_x_min :: proc(self: ^Clip_Box_Format1) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x_min)
}

// Minimum y of clip box.
clip_box_format1_y_min :: proc(self: ^Clip_Box_Format1) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_min)
}

// Maximum x of clip box.
clip_box_format1_x_max :: proc(self: ^Clip_Box_Format1) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x_max)
}

// Maximum y of clip box.
clip_box_format1_y_max :: proc(self: ^Clip_Box_Format1) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_max)
}

clip_box_format1_format_byte_range :: proc(self: ^Clip_Box_Format1) -> Range(int) {
	return {0, size_of(u8)}
}

clip_box_format1_x_min_byte_range :: proc(self: ^Clip_Box_Format1) -> Range(int) {
	start := clip_box_format1_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

clip_box_format1_y_min_byte_range :: proc(self: ^Clip_Box_Format1) -> Range(int) {
	start := clip_box_format1_x_min_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

clip_box_format1_x_max_byte_range :: proc(self: ^Clip_Box_Format1) -> Range(int) {
	start := clip_box_format1_y_min_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

clip_box_format1_y_max_byte_range :: proc(self: ^Clip_Box_Format1) -> Range(int) {
	start := clip_box_format1_x_max_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

#assert(CLIP_BOX_FORMAT1_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A format 1 table over otherwise all-zero data.
clip_box_format1_default :: proc() -> Clip_Box_Format1 {
	table_data, _ := font_types.table_data_make(
		Clip_Box_Format1_Fixed_Header,
		font_data_default_format_1_u8_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

CLIP_BOX_FORMAT2_FORMAT :: u8(2)

clip_box_format2_min_byte_range :: proc(self: ^Clip_Box_Format2) -> Range(int) {
	return {0, clip_box_format2_var_index_base_byte_range(self).end}
}

clip_box_format2_min_table_bytes :: proc(self: ^Clip_Box_Format2) -> []u8 {
	data, _ := font_data_slice(clip_box_format2_offset_data(self), clip_box_format2_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
clip_box_format2_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Clip_Box_Format2 {
	table_data := table_data_read(Clip_Box_Format2_Fixed_Header, data, CLIP_BOX_FORMAT2_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Clip_Box_Format2_Fixed_Header :: struct {
	format:         u8,
	x_min:          font_types.Big_Endian(font_types.F_Word),
	y_min:          font_types.Big_Endian(font_types.F_Word),
	x_max:          font_types.Big_Endian(font_types.F_Word),
	y_max:          font_types.Big_Endian(font_types.F_Word),
	var_index_base: font_types.Big_Endian(u32),
}

#assert(size_of(Clip_Box_Format2_Fixed_Header) <= CLIP_BOX_FORMAT2_MIN_SIZE)
#assert(align_of(Clip_Box_Format2_Fixed_Header) == 1)

// [ClipBoxFormat2](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#baseglyphlist-layerlist-and-cliplist) record
Clip_Box_Format2 :: struct {
	data: font_types.Table_Data(Clip_Box_Format2_Fixed_Header),
}

CLIP_BOX_FORMAT2_MIN_SIZE ::
	size_of(u8) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(u32)

// The table's data, from whose start its offsets count.
clip_box_format2_offset_data :: #force_inline proc(self: ^Clip_Box_Format2) -> Font_Data {
	return {self.data.data}
}

// Set to 2.
clip_box_format2_format :: proc(self: ^Clip_Box_Format2) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Minimum x of clip box. For variation, use varIndexBase + 0.
clip_box_format2_x_min :: proc(self: ^Clip_Box_Format2) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x_min)
}

// Minimum y of clip box. For variation, use varIndexBase + 1.
clip_box_format2_y_min :: proc(self: ^Clip_Box_Format2) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_min)
}

// Maximum x of clip box. For variation, use varIndexBase + 2.
clip_box_format2_x_max :: proc(self: ^Clip_Box_Format2) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x_max)
}

// Maximum y of clip box. For variation, use varIndexBase + 3.
clip_box_format2_y_max :: proc(self: ^Clip_Box_Format2) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y_max)
}

// Base index into DeltaSetIndexMap.
clip_box_format2_var_index_base :: proc(self: ^Clip_Box_Format2) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).var_index_base)
}

clip_box_format2_format_byte_range :: proc(self: ^Clip_Box_Format2) -> Range(int) {
	return {0, size_of(u8)}
}

clip_box_format2_x_min_byte_range :: proc(self: ^Clip_Box_Format2) -> Range(int) {
	start := clip_box_format2_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

clip_box_format2_y_min_byte_range :: proc(self: ^Clip_Box_Format2) -> Range(int) {
	start := clip_box_format2_x_min_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

clip_box_format2_x_max_byte_range :: proc(self: ^Clip_Box_Format2) -> Range(int) {
	start := clip_box_format2_y_min_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

clip_box_format2_y_max_byte_range :: proc(self: ^Clip_Box_Format2) -> Range(int) {
	start := clip_box_format2_x_max_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

clip_box_format2_var_index_base_byte_range :: proc(self: ^Clip_Box_Format2) -> Range(int) {
	start := clip_box_format2_y_max_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

// [ColorStop](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#color-references-colorstop-and-colorline) record
Colr_Color_Stop :: struct {
	// Position on a color line.
	stop_offset:   font_types.Big_Endian(font_types.F2_Dot14),
	// Index for a CPAL palette entry.
	palette_index: font_types.Big_Endian(u16),
	// Alpha value.
	alpha:         font_types.Big_Endian(font_types.F2_Dot14),
}

// Position on a color line.
colr_color_stop_stop_offset :: proc(self: Colr_Color_Stop) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(self.stop_offset)
}

// Index for a CPAL palette entry.
colr_color_stop_palette_index :: proc(self: Colr_Color_Stop) -> u16 {
	return font_types.big_endian_get(self.palette_index)
}

// Alpha value.
colr_color_stop_alpha :: proc(self: Colr_Color_Stop) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(self.alpha)
}

#assert(size_of(Colr_Color_Stop) == size_of(font_types.F2_Dot14) + size_of(u16) + size_of(font_types.F2_Dot14))
#assert(align_of(Colr_Color_Stop) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Colr_Color_Stop))

// [VarColorStop](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#color-references-colorstop-and-colorline) record
Var_Color_Stop :: struct {
	// Position on a color line. For variation, use varIndexBase + 0.
	stop_offset:    font_types.Big_Endian(font_types.F2_Dot14),
	// Index for a CPAL palette entry.
	palette_index:  font_types.Big_Endian(u16),
	// Alpha value. For variation, use varIndexBase + 1.
	alpha:          font_types.Big_Endian(font_types.F2_Dot14),
	// Base index into DeltaSetIndexMap.
	var_index_base: font_types.Big_Endian(u32),
}

// Position on a color line. For variation, use varIndexBase + 0.
var_color_stop_stop_offset :: proc(self: Var_Color_Stop) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(self.stop_offset)
}

// Index for a CPAL palette entry.
var_color_stop_palette_index :: proc(self: Var_Color_Stop) -> u16 {
	return font_types.big_endian_get(self.palette_index)
}

// Alpha value. For variation, use varIndexBase + 1.
var_color_stop_alpha :: proc(self: Var_Color_Stop) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(self.alpha)
}

// Base index into DeltaSetIndexMap.
var_color_stop_var_index_base :: proc(self: Var_Color_Stop) -> u32 {
	return font_types.big_endian_get(self.var_index_base)
}

#assert(
	size_of(Var_Color_Stop) ==
	size_of(font_types.F2_Dot14) + size_of(u16) + size_of(font_types.F2_Dot14) + size_of(u32),
)
#assert(align_of(Var_Color_Stop) == 1)
#assert(!intrinsics.type_struct_has_implicit_padding(Var_Color_Stop))

color_line_min_byte_range :: proc(self: ^Color_Line) -> Range(int) {
	return {0, color_line_color_stops_byte_range(self).end}
}

color_line_min_table_bytes :: proc(self: ^Color_Line) -> []u8 {
	data, _ := font_data_slice(color_line_offset_data(self), color_line_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
color_line_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Color_Line {
	table_data := table_data_read(Color_Line_Fixed_Header, data, COLOR_LINE_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
//
// `extend` is an `Extend`, held as its `u8`.
Color_Line_Fixed_Header :: struct {
	extend:    font_types.Big_Endian(u8),
	num_stops: font_types.Big_Endian(u16),
}

#assert(size_of(Color_Line_Fixed_Header) <= COLOR_LINE_MIN_SIZE)
#assert(align_of(Color_Line_Fixed_Header) == 1)

// [ColorLine](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#color-references-colorstop-and-colorline) table
Color_Line :: struct {
	data: font_types.Table_Data(Color_Line_Fixed_Header),
}

COLOR_LINE_MIN_SIZE :: size_of(Extend) + size_of(u16)

// The table's data, from whose start its offsets count.
color_line_offset_data :: #force_inline proc(self: ^Color_Line) -> Font_Data {
	return {self.data.data}
}

// An Extend enum value.
color_line_extend :: proc(self: ^Color_Line) -> Extend {
	return extend_from_raw(font_types.table_data_header(self.data).extend.raw)
}

// Number of ColorStop records.
color_line_num_stops :: proc(self: ^Color_Line) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_stops)
}

color_line_color_stops :: proc(self: ^Color_Line) -> []Colr_Color_Stop {
	range := color_line_color_stops_byte_range(self)
	return font_data_read_array(color_line_offset_data(self), Colr_Color_Stop, range) or_else nil
}

color_line_extend_byte_range :: proc(self: ^Color_Line) -> Range(int) {
	return {0, size_of(Extend)}
}

color_line_num_stops_byte_range :: proc(self: ^Color_Line) -> Range(int) {
	start := color_line_extend_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

color_line_color_stops_byte_range :: proc(self: ^Color_Line) -> Range(int) {
	num_stops := color_line_num_stops(self)
	start := color_line_num_stops_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(num_stops), size_of(Colr_Color_Stop)))
	return {start, end}
}

#assert(COLOR_LINE_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
color_line_default :: proc() -> Color_Line {
	table_data, _ := font_types.table_data_make(Color_Line_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

var_color_line_min_byte_range :: proc(self: ^Var_Color_Line) -> Range(int) {
	return {0, var_color_line_color_stops_byte_range(self).end}
}

var_color_line_min_table_bytes :: proc(self: ^Var_Color_Line) -> []u8 {
	data, _ := font_data_slice(var_color_line_offset_data(self), var_color_line_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
var_color_line_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Var_Color_Line {
	table_data := table_data_read(Var_Color_Line_Fixed_Header, data, VAR_COLOR_LINE_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
//
// `extend` is an `Extend`, held as its `u8`.
Var_Color_Line_Fixed_Header :: struct {
	extend:    font_types.Big_Endian(u8),
	num_stops: font_types.Big_Endian(u16),
}

#assert(size_of(Var_Color_Line_Fixed_Header) <= VAR_COLOR_LINE_MIN_SIZE)
#assert(align_of(Var_Color_Line_Fixed_Header) == 1)

// [VarColorLine](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#color-references-colorstop-and-colorline) table
Var_Color_Line :: struct {
	data: font_types.Table_Data(Var_Color_Line_Fixed_Header),
}

VAR_COLOR_LINE_MIN_SIZE :: size_of(Extend) + size_of(u16)

// The table's data, from whose start its offsets count.
var_color_line_offset_data :: #force_inline proc(self: ^Var_Color_Line) -> Font_Data {
	return {self.data.data}
}

// An Extend enum value.
var_color_line_extend :: proc(self: ^Var_Color_Line) -> Extend {
	return extend_from_raw(font_types.table_data_header(self.data).extend.raw)
}

// Number of ColorStop records.
var_color_line_num_stops :: proc(self: ^Var_Color_Line) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).num_stops)
}

// Allows for variations.
var_color_line_color_stops :: proc(self: ^Var_Color_Line) -> []Var_Color_Stop {
	range := var_color_line_color_stops_byte_range(self)
	return font_data_read_array(var_color_line_offset_data(self), Var_Color_Stop, range) or_else nil
}

var_color_line_extend_byte_range :: proc(self: ^Var_Color_Line) -> Range(int) {
	return {0, size_of(Extend)}
}

var_color_line_num_stops_byte_range :: proc(self: ^Var_Color_Line) -> Range(int) {
	start := var_color_line_extend_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

var_color_line_color_stops_byte_range :: proc(self: ^Var_Color_Line) -> Range(int) {
	num_stops := var_color_line_num_stops(self)
	start := var_color_line_num_stops_byte_range(self).end
	end := usize_saturating_add(start, usize_saturating_mul(try_into_usize(num_stops), size_of(Var_Color_Stop)))
	return {start, end}
}

#assert(VAR_COLOR_LINE_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A table over all-zero data.
var_color_line_default :: proc() -> Var_Color_Line {
	table_data, _ := font_types.table_data_make(Var_Color_Line_Fixed_Header, font_data_default_table_data().bytes) // the default data covers MIN_SIZE
	return {data = table_data}
}

// How a gradient's color line extends beyond its minimum and maximum stop offsets.
//
// The interval is determined by the color stops, and is not necessarily [0, 1].
// Extension applies in both directions along the color line.
//
// See the [OpenType specification](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#color-references-colorstop-and-colorline).
//
// derive(Debug)
Extend :: enum u8 {
	// Use the nearest endpoint's color outside the interval.
	Pad = 0,
	// Repeat the color line at intervals equal to the distance between its endpoints.
	Repeat = 1,
	// Repeat the color line, reversing its direction in each successive interval.
	Reflect = 2,
	// A value that the format doesn't define.
	Unknown,
}

// `.Unknown` for a value that the format doesn't define.
extend_make :: proc(raw: u8) -> Extend {
	switch raw {
	case 0:
		return .Pad
	case 1:
		return .Repeat
	case 2:
		return .Reflect
	case:
		return .Unknown
	}
}

extend_from_raw :: proc(raw: [1]u8) -> Extend {
	t := font_types.u8_from_raw(u8, raw)
	return extend_make(t)
}

// [Paint](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#paint-tables) tables
//
// Its default is `paint_default()`, not the zero value.
Paint :: union #no_nil {
	Paint_Colr_Layers,
	Paint_Solid,
	Paint_Var_Solid,
	Paint_Linear_Gradient,
	Paint_Var_Linear_Gradient,
	Paint_Radial_Gradient,
	Paint_Var_Radial_Gradient,
	Paint_Sweep_Gradient,
	Paint_Var_Sweep_Gradient,
	Paint_Glyph,
	Paint_Colr_Glyph,
	Paint_Transform,
	Paint_Var_Transform,
	Paint_Translate,
	Paint_Var_Translate,
	Paint_Scale,
	Paint_Var_Scale,
	Paint_Scale_Around_Center,
	Paint_Var_Scale_Around_Center,
	Paint_Scale_Uniform,
	Paint_Var_Scale_Uniform,
	Paint_Scale_Uniform_Around_Center,
	Paint_Var_Scale_Uniform_Around_Center,
	Paint_Rotate,
	Paint_Var_Rotate,
	Paint_Rotate_Around_Center,
	Paint_Var_Rotate_Around_Center,
	Paint_Skew,
	Paint_Var_Skew,
	Paint_Skew_Around_Center,
	Paint_Var_Skew_Around_Center,
	Paint_Composite,
	Paint_Glyph2,
}

// A default `Paint_Colr_Layers`.
paint_default :: proc() -> Paint {
	return paint_colr_layers_default()
}

// The data of the table that `self` holds, from whose start its offsets count.
paint_offset_data :: proc(self: ^Paint) -> Font_Data {
	switch &item in self {
	case Paint_Colr_Layers:
		return paint_colr_layers_offset_data(&item)
	case Paint_Solid:
		return paint_solid_offset_data(&item)
	case Paint_Var_Solid:
		return paint_var_solid_offset_data(&item)
	case Paint_Linear_Gradient:
		return paint_linear_gradient_offset_data(&item)
	case Paint_Var_Linear_Gradient:
		return paint_var_linear_gradient_offset_data(&item)
	case Paint_Radial_Gradient:
		return paint_radial_gradient_offset_data(&item)
	case Paint_Var_Radial_Gradient:
		return paint_var_radial_gradient_offset_data(&item)
	case Paint_Sweep_Gradient:
		return paint_sweep_gradient_offset_data(&item)
	case Paint_Var_Sweep_Gradient:
		return paint_var_sweep_gradient_offset_data(&item)
	case Paint_Glyph:
		return paint_glyph_offset_data(&item)
	case Paint_Colr_Glyph:
		return paint_colr_glyph_offset_data(&item)
	case Paint_Transform:
		return paint_transform_offset_data(&item)
	case Paint_Var_Transform:
		return paint_var_transform_offset_data(&item)
	case Paint_Translate:
		return paint_translate_offset_data(&item)
	case Paint_Var_Translate:
		return paint_var_translate_offset_data(&item)
	case Paint_Scale:
		return paint_scale_offset_data(&item)
	case Paint_Var_Scale:
		return paint_var_scale_offset_data(&item)
	case Paint_Scale_Around_Center:
		return paint_scale_around_center_offset_data(&item)
	case Paint_Var_Scale_Around_Center:
		return paint_var_scale_around_center_offset_data(&item)
	case Paint_Scale_Uniform:
		return paint_scale_uniform_offset_data(&item)
	case Paint_Var_Scale_Uniform:
		return paint_var_scale_uniform_offset_data(&item)
	case Paint_Scale_Uniform_Around_Center:
		return paint_scale_uniform_around_center_offset_data(&item)
	case Paint_Var_Scale_Uniform_Around_Center:
		return paint_var_scale_uniform_around_center_offset_data(&item)
	case Paint_Rotate:
		return paint_rotate_offset_data(&item)
	case Paint_Var_Rotate:
		return paint_var_rotate_offset_data(&item)
	case Paint_Rotate_Around_Center:
		return paint_rotate_around_center_offset_data(&item)
	case Paint_Var_Rotate_Around_Center:
		return paint_var_rotate_around_center_offset_data(&item)
	case Paint_Skew:
		return paint_skew_offset_data(&item)
	case Paint_Var_Skew:
		return paint_var_skew_offset_data(&item)
	case Paint_Skew_Around_Center:
		return paint_skew_around_center_offset_data(&item)
	case Paint_Var_Skew_Around_Center:
		return paint_var_skew_around_center_offset_data(&item)
	case Paint_Composite:
		return paint_composite_offset_data(&item)
	case Paint_Glyph2:
		return paint_glyph2_offset_data(&item)
	}
	return {}
}

// Set to 1.
paint_format :: proc(self: ^Paint) -> u8 {
	switch &item in self {
	case Paint_Colr_Layers:
		return paint_colr_layers_format(&item)
	case Paint_Solid:
		return paint_solid_format(&item)
	case Paint_Var_Solid:
		return paint_var_solid_format(&item)
	case Paint_Linear_Gradient:
		return paint_linear_gradient_format(&item)
	case Paint_Var_Linear_Gradient:
		return paint_var_linear_gradient_format(&item)
	case Paint_Radial_Gradient:
		return paint_radial_gradient_format(&item)
	case Paint_Var_Radial_Gradient:
		return paint_var_radial_gradient_format(&item)
	case Paint_Sweep_Gradient:
		return paint_sweep_gradient_format(&item)
	case Paint_Var_Sweep_Gradient:
		return paint_var_sweep_gradient_format(&item)
	case Paint_Glyph:
		return paint_glyph_format(&item)
	case Paint_Colr_Glyph:
		return paint_colr_glyph_format(&item)
	case Paint_Transform:
		return paint_transform_format(&item)
	case Paint_Var_Transform:
		return paint_var_transform_format(&item)
	case Paint_Translate:
		return paint_translate_format(&item)
	case Paint_Var_Translate:
		return paint_var_translate_format(&item)
	case Paint_Scale:
		return paint_scale_format(&item)
	case Paint_Var_Scale:
		return paint_var_scale_format(&item)
	case Paint_Scale_Around_Center:
		return paint_scale_around_center_format(&item)
	case Paint_Var_Scale_Around_Center:
		return paint_var_scale_around_center_format(&item)
	case Paint_Scale_Uniform:
		return paint_scale_uniform_format(&item)
	case Paint_Var_Scale_Uniform:
		return paint_var_scale_uniform_format(&item)
	case Paint_Scale_Uniform_Around_Center:
		return paint_scale_uniform_around_center_format(&item)
	case Paint_Var_Scale_Uniform_Around_Center:
		return paint_var_scale_uniform_around_center_format(&item)
	case Paint_Rotate:
		return paint_rotate_format(&item)
	case Paint_Var_Rotate:
		return paint_var_rotate_format(&item)
	case Paint_Rotate_Around_Center:
		return paint_rotate_around_center_format(&item)
	case Paint_Var_Rotate_Around_Center:
		return paint_var_rotate_around_center_format(&item)
	case Paint_Skew:
		return paint_skew_format(&item)
	case Paint_Var_Skew:
		return paint_var_skew_format(&item)
	case Paint_Skew_Around_Center:
		return paint_skew_around_center_format(&item)
	case Paint_Var_Skew_Around_Center:
		return paint_var_skew_around_center_format(&item)
	case Paint_Composite:
		return paint_composite_format(&item)
	case Paint_Glyph2:
		return paint_glyph2_format(&item)
	}
	return 0
}

// impl(FontRead)
paint_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint {
	format := font_data_read_at(data, u8, 0) or_return
	switch format {
	case PAINT_COLR_LAYERS_FORMAT:
		table := font_read_read(Paint_Colr_Layers, data) or_return
		return table, nil
	case PAINT_SOLID_FORMAT:
		table := font_read_read(Paint_Solid, data) or_return
		return table, nil
	case PAINT_VAR_SOLID_FORMAT:
		table := font_read_read(Paint_Var_Solid, data) or_return
		return table, nil
	case PAINT_LINEAR_GRADIENT_FORMAT:
		table := font_read_read(Paint_Linear_Gradient, data) or_return
		return table, nil
	case PAINT_VAR_LINEAR_GRADIENT_FORMAT:
		table := font_read_read(Paint_Var_Linear_Gradient, data) or_return
		return table, nil
	case PAINT_RADIAL_GRADIENT_FORMAT:
		table := font_read_read(Paint_Radial_Gradient, data) or_return
		return table, nil
	case PAINT_VAR_RADIAL_GRADIENT_FORMAT:
		table := font_read_read(Paint_Var_Radial_Gradient, data) or_return
		return table, nil
	case PAINT_SWEEP_GRADIENT_FORMAT:
		table := font_read_read(Paint_Sweep_Gradient, data) or_return
		return table, nil
	case PAINT_VAR_SWEEP_GRADIENT_FORMAT:
		table := font_read_read(Paint_Var_Sweep_Gradient, data) or_return
		return table, nil
	case PAINT_GLYPH_FORMAT:
		table := font_read_read(Paint_Glyph, data) or_return
		return table, nil
	case PAINT_COLR_GLYPH_FORMAT:
		table := font_read_read(Paint_Colr_Glyph, data) or_return
		return table, nil
	case PAINT_TRANSFORM_FORMAT:
		table := font_read_read(Paint_Transform, data) or_return
		return table, nil
	case PAINT_VAR_TRANSFORM_FORMAT:
		table := font_read_read(Paint_Var_Transform, data) or_return
		return table, nil
	case PAINT_TRANSLATE_FORMAT:
		table := font_read_read(Paint_Translate, data) or_return
		return table, nil
	case PAINT_VAR_TRANSLATE_FORMAT:
		table := font_read_read(Paint_Var_Translate, data) or_return
		return table, nil
	case PAINT_SCALE_FORMAT:
		table := font_read_read(Paint_Scale, data) or_return
		return table, nil
	case PAINT_VAR_SCALE_FORMAT:
		table := font_read_read(Paint_Var_Scale, data) or_return
		return table, nil
	case PAINT_SCALE_AROUND_CENTER_FORMAT:
		table := font_read_read(Paint_Scale_Around_Center, data) or_return
		return table, nil
	case PAINT_VAR_SCALE_AROUND_CENTER_FORMAT:
		table := font_read_read(Paint_Var_Scale_Around_Center, data) or_return
		return table, nil
	case PAINT_SCALE_UNIFORM_FORMAT:
		table := font_read_read(Paint_Scale_Uniform, data) or_return
		return table, nil
	case PAINT_VAR_SCALE_UNIFORM_FORMAT:
		table := font_read_read(Paint_Var_Scale_Uniform, data) or_return
		return table, nil
	case PAINT_SCALE_UNIFORM_AROUND_CENTER_FORMAT:
		table := font_read_read(Paint_Scale_Uniform_Around_Center, data) or_return
		return table, nil
	case PAINT_VAR_SCALE_UNIFORM_AROUND_CENTER_FORMAT:
		table := font_read_read(Paint_Var_Scale_Uniform_Around_Center, data) or_return
		return table, nil
	case PAINT_ROTATE_FORMAT:
		table := font_read_read(Paint_Rotate, data) or_return
		return table, nil
	case PAINT_VAR_ROTATE_FORMAT:
		table := font_read_read(Paint_Var_Rotate, data) or_return
		return table, nil
	case PAINT_ROTATE_AROUND_CENTER_FORMAT:
		table := font_read_read(Paint_Rotate_Around_Center, data) or_return
		return table, nil
	case PAINT_VAR_ROTATE_AROUND_CENTER_FORMAT:
		table := font_read_read(Paint_Var_Rotate_Around_Center, data) or_return
		return table, nil
	case PAINT_SKEW_FORMAT:
		table := font_read_read(Paint_Skew, data) or_return
		return table, nil
	case PAINT_VAR_SKEW_FORMAT:
		table := font_read_read(Paint_Var_Skew, data) or_return
		return table, nil
	case PAINT_SKEW_AROUND_CENTER_FORMAT:
		table := font_read_read(Paint_Skew_Around_Center, data) or_return
		return table, nil
	case PAINT_VAR_SKEW_AROUND_CENTER_FORMAT:
		table := font_read_read(Paint_Var_Skew_Around_Center, data) or_return
		return table, nil
	case PAINT_COMPOSITE_FORMAT:
		table := font_read_read(Paint_Composite, data) or_return
		return table, nil
	case PAINT_GLYPH2_FORMAT:
		table := font_read_read(Paint_Glyph2, data) or_return
		return table, nil
	case:
		return {}, Read_Error_Invalid_Format(i64(format))
	}
}

paint_min_byte_range :: proc(self: ^Paint) -> Range(int) {
	switch &item in self {
	case Paint_Colr_Layers:
		return paint_colr_layers_min_byte_range(&item)
	case Paint_Solid:
		return paint_solid_min_byte_range(&item)
	case Paint_Var_Solid:
		return paint_var_solid_min_byte_range(&item)
	case Paint_Linear_Gradient:
		return paint_linear_gradient_min_byte_range(&item)
	case Paint_Var_Linear_Gradient:
		return paint_var_linear_gradient_min_byte_range(&item)
	case Paint_Radial_Gradient:
		return paint_radial_gradient_min_byte_range(&item)
	case Paint_Var_Radial_Gradient:
		return paint_var_radial_gradient_min_byte_range(&item)
	case Paint_Sweep_Gradient:
		return paint_sweep_gradient_min_byte_range(&item)
	case Paint_Var_Sweep_Gradient:
		return paint_var_sweep_gradient_min_byte_range(&item)
	case Paint_Glyph:
		return paint_glyph_min_byte_range(&item)
	case Paint_Colr_Glyph:
		return paint_colr_glyph_min_byte_range(&item)
	case Paint_Transform:
		return paint_transform_min_byte_range(&item)
	case Paint_Var_Transform:
		return paint_var_transform_min_byte_range(&item)
	case Paint_Translate:
		return paint_translate_min_byte_range(&item)
	case Paint_Var_Translate:
		return paint_var_translate_min_byte_range(&item)
	case Paint_Scale:
		return paint_scale_min_byte_range(&item)
	case Paint_Var_Scale:
		return paint_var_scale_min_byte_range(&item)
	case Paint_Scale_Around_Center:
		return paint_scale_around_center_min_byte_range(&item)
	case Paint_Var_Scale_Around_Center:
		return paint_var_scale_around_center_min_byte_range(&item)
	case Paint_Scale_Uniform:
		return paint_scale_uniform_min_byte_range(&item)
	case Paint_Var_Scale_Uniform:
		return paint_var_scale_uniform_min_byte_range(&item)
	case Paint_Scale_Uniform_Around_Center:
		return paint_scale_uniform_around_center_min_byte_range(&item)
	case Paint_Var_Scale_Uniform_Around_Center:
		return paint_var_scale_uniform_around_center_min_byte_range(&item)
	case Paint_Rotate:
		return paint_rotate_min_byte_range(&item)
	case Paint_Var_Rotate:
		return paint_var_rotate_min_byte_range(&item)
	case Paint_Rotate_Around_Center:
		return paint_rotate_around_center_min_byte_range(&item)
	case Paint_Var_Rotate_Around_Center:
		return paint_var_rotate_around_center_min_byte_range(&item)
	case Paint_Skew:
		return paint_skew_min_byte_range(&item)
	case Paint_Var_Skew:
		return paint_var_skew_min_byte_range(&item)
	case Paint_Skew_Around_Center:
		return paint_skew_around_center_min_byte_range(&item)
	case Paint_Var_Skew_Around_Center:
		return paint_var_skew_around_center_min_byte_range(&item)
	case Paint_Composite:
		return paint_composite_min_byte_range(&item)
	case Paint_Glyph2:
		return paint_glyph2_min_byte_range(&item)
	}
	return {}
}

paint_min_table_bytes :: proc(self: ^Paint) -> []u8 {
	switch &item in self {
	case Paint_Colr_Layers:
		return paint_colr_layers_min_table_bytes(&item)
	case Paint_Solid:
		return paint_solid_min_table_bytes(&item)
	case Paint_Var_Solid:
		return paint_var_solid_min_table_bytes(&item)
	case Paint_Linear_Gradient:
		return paint_linear_gradient_min_table_bytes(&item)
	case Paint_Var_Linear_Gradient:
		return paint_var_linear_gradient_min_table_bytes(&item)
	case Paint_Radial_Gradient:
		return paint_radial_gradient_min_table_bytes(&item)
	case Paint_Var_Radial_Gradient:
		return paint_var_radial_gradient_min_table_bytes(&item)
	case Paint_Sweep_Gradient:
		return paint_sweep_gradient_min_table_bytes(&item)
	case Paint_Var_Sweep_Gradient:
		return paint_var_sweep_gradient_min_table_bytes(&item)
	case Paint_Glyph:
		return paint_glyph_min_table_bytes(&item)
	case Paint_Colr_Glyph:
		return paint_colr_glyph_min_table_bytes(&item)
	case Paint_Transform:
		return paint_transform_min_table_bytes(&item)
	case Paint_Var_Transform:
		return paint_var_transform_min_table_bytes(&item)
	case Paint_Translate:
		return paint_translate_min_table_bytes(&item)
	case Paint_Var_Translate:
		return paint_var_translate_min_table_bytes(&item)
	case Paint_Scale:
		return paint_scale_min_table_bytes(&item)
	case Paint_Var_Scale:
		return paint_var_scale_min_table_bytes(&item)
	case Paint_Scale_Around_Center:
		return paint_scale_around_center_min_table_bytes(&item)
	case Paint_Var_Scale_Around_Center:
		return paint_var_scale_around_center_min_table_bytes(&item)
	case Paint_Scale_Uniform:
		return paint_scale_uniform_min_table_bytes(&item)
	case Paint_Var_Scale_Uniform:
		return paint_var_scale_uniform_min_table_bytes(&item)
	case Paint_Scale_Uniform_Around_Center:
		return paint_scale_uniform_around_center_min_table_bytes(&item)
	case Paint_Var_Scale_Uniform_Around_Center:
		return paint_var_scale_uniform_around_center_min_table_bytes(&item)
	case Paint_Rotate:
		return paint_rotate_min_table_bytes(&item)
	case Paint_Var_Rotate:
		return paint_var_rotate_min_table_bytes(&item)
	case Paint_Rotate_Around_Center:
		return paint_rotate_around_center_min_table_bytes(&item)
	case Paint_Var_Rotate_Around_Center:
		return paint_var_rotate_around_center_min_table_bytes(&item)
	case Paint_Skew:
		return paint_skew_min_table_bytes(&item)
	case Paint_Var_Skew:
		return paint_var_skew_min_table_bytes(&item)
	case Paint_Skew_Around_Center:
		return paint_skew_around_center_min_table_bytes(&item)
	case Paint_Var_Skew_Around_Center:
		return paint_var_skew_around_center_min_table_bytes(&item)
	case Paint_Composite:
		return paint_composite_min_table_bytes(&item)
	case Paint_Glyph2:
		return paint_glyph2_min_table_bytes(&item)
	}
	return nil
}

PAINT_COLR_LAYERS_FORMAT :: u8(1)

paint_colr_layers_min_byte_range :: proc(self: ^Paint_Colr_Layers) -> Range(int) {
	return {0, paint_colr_layers_first_layer_index_byte_range(self).end}
}

paint_colr_layers_min_table_bytes :: proc(self: ^Paint_Colr_Layers) -> []u8 {
	data, _ := font_data_slice(paint_colr_layers_offset_data(self), paint_colr_layers_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
paint_colr_layers_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Colr_Layers {
	table_data := table_data_read(Paint_Colr_Layers_Fixed_Header, data, PAINT_COLR_LAYERS_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Colr_Layers_Fixed_Header :: struct {
	format:            u8,
	num_layers:        u8,
	first_layer_index: font_types.Big_Endian(u32),
}

#assert(size_of(Paint_Colr_Layers_Fixed_Header) <= PAINT_COLR_LAYERS_MIN_SIZE)
#assert(align_of(Paint_Colr_Layers_Fixed_Header) == 1)

// [PaintColrLayers](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#format-1-paintcolrlayers) table
Paint_Colr_Layers :: struct {
	data: font_types.Table_Data(Paint_Colr_Layers_Fixed_Header),
}

PAINT_COLR_LAYERS_MIN_SIZE :: size_of(u8) + size_of(u8) + size_of(u32)

// The table's data, from whose start its offsets count.
paint_colr_layers_offset_data :: #force_inline proc(self: ^Paint_Colr_Layers) -> Font_Data {
	return {self.data.data}
}

// Set to 1.
paint_colr_layers_format :: proc(self: ^Paint_Colr_Layers) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Number of offsets to paint tables to read from LayerList.
paint_colr_layers_num_layers :: proc(self: ^Paint_Colr_Layers) -> u8 {
	return font_types.table_data_header(self.data).num_layers
}

// Index (base 0) into the LayerList.
paint_colr_layers_first_layer_index :: proc(self: ^Paint_Colr_Layers) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).first_layer_index)
}

paint_colr_layers_format_byte_range :: proc(self: ^Paint_Colr_Layers) -> Range(int) {
	return {0, size_of(u8)}
}

paint_colr_layers_num_layers_byte_range :: proc(self: ^Paint_Colr_Layers) -> Range(int) {
	start := paint_colr_layers_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u8))}
}

paint_colr_layers_first_layer_index_byte_range :: proc(self: ^Paint_Colr_Layers) -> Range(int) {
	start := paint_colr_layers_num_layers_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

#assert(PAINT_COLR_LAYERS_MIN_SIZE <= FONT_DATA_NULL_POOL_SIZE)

// A format 1 table over otherwise all-zero data.
paint_colr_layers_default :: proc() -> Paint_Colr_Layers {
	table_data, _ := font_types.table_data_make(
		Paint_Colr_Layers_Fixed_Header,
		font_data_default_format_1_u8_table_data().bytes,
	) // the default data covers MIN_SIZE
	return {data = table_data}
}

PAINT_SOLID_FORMAT :: u8(2)

paint_solid_min_byte_range :: proc(self: ^Paint_Solid) -> Range(int) {
	return {0, paint_solid_alpha_byte_range(self).end}
}

paint_solid_min_table_bytes :: proc(self: ^Paint_Solid) -> []u8 {
	data, _ := font_data_slice(paint_solid_offset_data(self), paint_solid_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
paint_solid_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Solid {
	table_data := table_data_read(Paint_Solid_Fixed_Header, data, PAINT_SOLID_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Solid_Fixed_Header :: struct {
	format:        u8,
	palette_index: font_types.Big_Endian(u16),
	alpha:         font_types.Big_Endian(font_types.F2_Dot14),
}

#assert(size_of(Paint_Solid_Fixed_Header) <= PAINT_SOLID_MIN_SIZE)
#assert(align_of(Paint_Solid_Fixed_Header) == 1)

// [PaintSolid](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-2-and-3-paintsolid-paintvarsolid) table
Paint_Solid :: struct {
	data: font_types.Table_Data(Paint_Solid_Fixed_Header),
}

PAINT_SOLID_MIN_SIZE :: size_of(u8) + size_of(u16) + size_of(font_types.F2_Dot14)

// The table's data, from whose start its offsets count.
paint_solid_offset_data :: #force_inline proc(self: ^Paint_Solid) -> Font_Data {
	return {self.data.data}
}

// Set to 2.
paint_solid_format :: proc(self: ^Paint_Solid) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Index for a CPAL palette entry.
paint_solid_palette_index :: proc(self: ^Paint_Solid) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).palette_index)
}

// Alpha value.
paint_solid_alpha :: proc(self: ^Paint_Solid) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).alpha)
}

paint_solid_format_byte_range :: proc(self: ^Paint_Solid) -> Range(int) {
	return {0, size_of(u8)}
}

paint_solid_palette_index_byte_range :: proc(self: ^Paint_Solid) -> Range(int) {
	start := paint_solid_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

paint_solid_alpha_byte_range :: proc(self: ^Paint_Solid) -> Range(int) {
	start := paint_solid_palette_index_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

PAINT_VAR_SOLID_FORMAT :: u8(3)

paint_var_solid_min_byte_range :: proc(self: ^Paint_Var_Solid) -> Range(int) {
	return {0, paint_var_solid_var_index_base_byte_range(self).end}
}

paint_var_solid_min_table_bytes :: proc(self: ^Paint_Var_Solid) -> []u8 {
	data, _ := font_data_slice(paint_var_solid_offset_data(self), paint_var_solid_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
paint_var_solid_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Var_Solid {
	table_data := table_data_read(Paint_Var_Solid_Fixed_Header, data, PAINT_VAR_SOLID_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Var_Solid_Fixed_Header :: struct {
	format:         u8,
	palette_index:  font_types.Big_Endian(u16),
	alpha:          font_types.Big_Endian(font_types.F2_Dot14),
	var_index_base: font_types.Big_Endian(u32),
}

#assert(size_of(Paint_Var_Solid_Fixed_Header) <= PAINT_VAR_SOLID_MIN_SIZE)
#assert(align_of(Paint_Var_Solid_Fixed_Header) == 1)

// [PaintVarSolid](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-2-and-3-paintsolid-paintvarsolid) table
Paint_Var_Solid :: struct {
	data: font_types.Table_Data(Paint_Var_Solid_Fixed_Header),
}

PAINT_VAR_SOLID_MIN_SIZE :: size_of(u8) + size_of(u16) + size_of(font_types.F2_Dot14) + size_of(u32)

// The table's data, from whose start its offsets count.
paint_var_solid_offset_data :: #force_inline proc(self: ^Paint_Var_Solid) -> Font_Data {
	return {self.data.data}
}

// Set to 3.
paint_var_solid_format :: proc(self: ^Paint_Var_Solid) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Index for a CPAL palette entry.
paint_var_solid_palette_index :: proc(self: ^Paint_Var_Solid) -> u16 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).palette_index)
}

// Alpha value. For variation, use varIndexBase + 0.
paint_var_solid_alpha :: proc(self: ^Paint_Var_Solid) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).alpha)
}

// Base index into DeltaSetIndexMap.
paint_var_solid_var_index_base :: proc(self: ^Paint_Var_Solid) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).var_index_base)
}

paint_var_solid_format_byte_range :: proc(self: ^Paint_Var_Solid) -> Range(int) {
	return {0, size_of(u8)}
}

paint_var_solid_palette_index_byte_range :: proc(self: ^Paint_Var_Solid) -> Range(int) {
	start := paint_var_solid_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u16))}
}

paint_var_solid_alpha_byte_range :: proc(self: ^Paint_Var_Solid) -> Range(int) {
	start := paint_var_solid_palette_index_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

paint_var_solid_var_index_base_byte_range :: proc(self: ^Paint_Var_Solid) -> Range(int) {
	start := paint_var_solid_alpha_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

PAINT_LINEAR_GRADIENT_FORMAT :: u8(4)

paint_linear_gradient_min_byte_range :: proc(self: ^Paint_Linear_Gradient) -> Range(int) {
	return {0, paint_linear_gradient_y2_byte_range(self).end}
}

paint_linear_gradient_min_table_bytes :: proc(self: ^Paint_Linear_Gradient) -> []u8 {
	data, _ := font_data_slice(paint_linear_gradient_offset_data(self), paint_linear_gradient_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
paint_linear_gradient_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Linear_Gradient {
	table_data := table_data_read(Paint_Linear_Gradient_Fixed_Header, data, PAINT_LINEAR_GRADIENT_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Linear_Gradient_Fixed_Header :: struct {
	format:            u8,
	color_line_offset: font_types.Big_Endian(font_types.Offset24),
	x0:                font_types.Big_Endian(font_types.F_Word),
	y0:                font_types.Big_Endian(font_types.F_Word),
	x1:                font_types.Big_Endian(font_types.F_Word),
	y1:                font_types.Big_Endian(font_types.F_Word),
	x2:                font_types.Big_Endian(font_types.F_Word),
	y2:                font_types.Big_Endian(font_types.F_Word),
}

#assert(size_of(Paint_Linear_Gradient_Fixed_Header) <= PAINT_LINEAR_GRADIENT_MIN_SIZE)
#assert(align_of(Paint_Linear_Gradient_Fixed_Header) == 1)

// [PaintLinearGradient](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-4-and-5-paintlineargradient-paintvarlineargradient) table
Paint_Linear_Gradient :: struct {
	data: font_types.Table_Data(Paint_Linear_Gradient_Fixed_Header),
}

PAINT_LINEAR_GRADIENT_MIN_SIZE ::
	size_of(u8) +
	size_of(font_types.Offset24) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word)

// The table's data, from whose start its offsets count.
paint_linear_gradient_offset_data :: #force_inline proc(self: ^Paint_Linear_Gradient) -> Font_Data {
	return {self.data.data}
}

// Set to 4.
paint_linear_gradient_format :: proc(self: ^Paint_Linear_Gradient) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to ColorLine table.
paint_linear_gradient_color_line_offset :: proc(self: ^Paint_Linear_Gradient) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).color_line_offset)
}

// Attempt to resolve `paint_linear_gradient_color_line_offset`.
paint_linear_gradient_color_line :: proc(self: ^Paint_Linear_Gradient) -> (value: Color_Line, err: Read_Error) {
	data := paint_linear_gradient_offset_data(self)
	return offset_resolve(paint_linear_gradient_color_line_offset(self), Color_Line, data)
}

// Start point (p₀) x coordinate.
paint_linear_gradient_x0 :: proc(self: ^Paint_Linear_Gradient) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x0)
}

// Start point (p₀) y coordinate.
paint_linear_gradient_y0 :: proc(self: ^Paint_Linear_Gradient) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y0)
}

// End point (p₁) x coordinate.
paint_linear_gradient_x1 :: proc(self: ^Paint_Linear_Gradient) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x1)
}

// End point (p₁) y coordinate.
paint_linear_gradient_y1 :: proc(self: ^Paint_Linear_Gradient) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y1)
}

// Rotation point (p₂) x coordinate.
paint_linear_gradient_x2 :: proc(self: ^Paint_Linear_Gradient) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x2)
}

// Rotation point (p₂) y coordinate.
paint_linear_gradient_y2 :: proc(self: ^Paint_Linear_Gradient) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y2)
}

paint_linear_gradient_format_byte_range :: proc(self: ^Paint_Linear_Gradient) -> Range(int) {
	return {0, size_of(u8)}
}

paint_linear_gradient_color_line_offset_byte_range :: proc(self: ^Paint_Linear_Gradient) -> Range(int) {
	start := paint_linear_gradient_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_linear_gradient_x0_byte_range :: proc(self: ^Paint_Linear_Gradient) -> Range(int) {
	start := paint_linear_gradient_color_line_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_linear_gradient_y0_byte_range :: proc(self: ^Paint_Linear_Gradient) -> Range(int) {
	start := paint_linear_gradient_x0_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_linear_gradient_x1_byte_range :: proc(self: ^Paint_Linear_Gradient) -> Range(int) {
	start := paint_linear_gradient_y0_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_linear_gradient_y1_byte_range :: proc(self: ^Paint_Linear_Gradient) -> Range(int) {
	start := paint_linear_gradient_x1_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_linear_gradient_x2_byte_range :: proc(self: ^Paint_Linear_Gradient) -> Range(int) {
	start := paint_linear_gradient_y1_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_linear_gradient_y2_byte_range :: proc(self: ^Paint_Linear_Gradient) -> Range(int) {
	start := paint_linear_gradient_x2_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

PAINT_VAR_LINEAR_GRADIENT_FORMAT :: u8(5)

paint_var_linear_gradient_min_byte_range :: proc(self: ^Paint_Var_Linear_Gradient) -> Range(int) {
	return {0, paint_var_linear_gradient_var_index_base_byte_range(self).end}
}

paint_var_linear_gradient_min_table_bytes :: proc(self: ^Paint_Var_Linear_Gradient) -> []u8 {
	data, _ := font_data_slice(
		paint_var_linear_gradient_offset_data(self),
		paint_var_linear_gradient_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
paint_var_linear_gradient_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Var_Linear_Gradient {
	table_data := table_data_read(
		Paint_Var_Linear_Gradient_Fixed_Header,
		data,
		PAINT_VAR_LINEAR_GRADIENT_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Var_Linear_Gradient_Fixed_Header :: struct {
	format:            u8,
	color_line_offset: font_types.Big_Endian(font_types.Offset24),
	x0:                font_types.Big_Endian(font_types.F_Word),
	y0:                font_types.Big_Endian(font_types.F_Word),
	x1:                font_types.Big_Endian(font_types.F_Word),
	y1:                font_types.Big_Endian(font_types.F_Word),
	x2:                font_types.Big_Endian(font_types.F_Word),
	y2:                font_types.Big_Endian(font_types.F_Word),
	var_index_base:    font_types.Big_Endian(u32),
}

#assert(size_of(Paint_Var_Linear_Gradient_Fixed_Header) <= PAINT_VAR_LINEAR_GRADIENT_MIN_SIZE)
#assert(align_of(Paint_Var_Linear_Gradient_Fixed_Header) == 1)

// [PaintVarLinearGradient](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-4-and-5-paintlineargradient-paintvarlineargradient) table
Paint_Var_Linear_Gradient :: struct {
	data: font_types.Table_Data(Paint_Var_Linear_Gradient_Fixed_Header),
}

PAINT_VAR_LINEAR_GRADIENT_MIN_SIZE ::
	size_of(u8) +
	size_of(font_types.Offset24) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(u32)

// The table's data, from whose start its offsets count.
paint_var_linear_gradient_offset_data :: #force_inline proc(self: ^Paint_Var_Linear_Gradient) -> Font_Data {
	return {self.data.data}
}

// Set to 5.
paint_var_linear_gradient_format :: proc(self: ^Paint_Var_Linear_Gradient) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to VarColorLine table.
paint_var_linear_gradient_color_line_offset :: proc(self: ^Paint_Var_Linear_Gradient) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).color_line_offset)
}

// Attempt to resolve `paint_var_linear_gradient_color_line_offset`.
paint_var_linear_gradient_color_line :: proc(
	self: ^Paint_Var_Linear_Gradient,
) -> (
	value: Var_Color_Line,
	err: Read_Error,
) {
	data := paint_var_linear_gradient_offset_data(self)
	return offset_resolve(paint_var_linear_gradient_color_line_offset(self), Var_Color_Line, data)
}

// Start point (p₀) x coordinate. For variation, use
// varIndexBase + 0.
paint_var_linear_gradient_x0 :: proc(self: ^Paint_Var_Linear_Gradient) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x0)
}

// Start point (p₀) y coordinate. For variation, use
// varIndexBase + 1.
paint_var_linear_gradient_y0 :: proc(self: ^Paint_Var_Linear_Gradient) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y0)
}

// End point (p₁) x coordinate. For variation, use varIndexBase
// + 2.
paint_var_linear_gradient_x1 :: proc(self: ^Paint_Var_Linear_Gradient) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x1)
}

// End point (p₁) y coordinate. For variation, use varIndexBase
// + 3.
paint_var_linear_gradient_y1 :: proc(self: ^Paint_Var_Linear_Gradient) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y1)
}

// Rotation point (p₂) x coordinate. For variation, use
// varIndexBase + 4.
paint_var_linear_gradient_x2 :: proc(self: ^Paint_Var_Linear_Gradient) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x2)
}

// Rotation point (p₂) y coordinate. For variation, use
// varIndexBase + 5.
paint_var_linear_gradient_y2 :: proc(self: ^Paint_Var_Linear_Gradient) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y2)
}

// Base index into DeltaSetIndexMap.
paint_var_linear_gradient_var_index_base :: proc(self: ^Paint_Var_Linear_Gradient) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).var_index_base)
}

paint_var_linear_gradient_format_byte_range :: proc(self: ^Paint_Var_Linear_Gradient) -> Range(int) {
	return {0, size_of(u8)}
}

paint_var_linear_gradient_color_line_offset_byte_range :: proc(self: ^Paint_Var_Linear_Gradient) -> Range(int) {
	start := paint_var_linear_gradient_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_var_linear_gradient_x0_byte_range :: proc(self: ^Paint_Var_Linear_Gradient) -> Range(int) {
	start := paint_var_linear_gradient_color_line_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_var_linear_gradient_y0_byte_range :: proc(self: ^Paint_Var_Linear_Gradient) -> Range(int) {
	start := paint_var_linear_gradient_x0_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_var_linear_gradient_x1_byte_range :: proc(self: ^Paint_Var_Linear_Gradient) -> Range(int) {
	start := paint_var_linear_gradient_y0_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_var_linear_gradient_y1_byte_range :: proc(self: ^Paint_Var_Linear_Gradient) -> Range(int) {
	start := paint_var_linear_gradient_x1_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_var_linear_gradient_x2_byte_range :: proc(self: ^Paint_Var_Linear_Gradient) -> Range(int) {
	start := paint_var_linear_gradient_y1_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_var_linear_gradient_y2_byte_range :: proc(self: ^Paint_Var_Linear_Gradient) -> Range(int) {
	start := paint_var_linear_gradient_x2_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_var_linear_gradient_var_index_base_byte_range :: proc(self: ^Paint_Var_Linear_Gradient) -> Range(int) {
	start := paint_var_linear_gradient_y2_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

PAINT_RADIAL_GRADIENT_FORMAT :: u8(6)

paint_radial_gradient_min_byte_range :: proc(self: ^Paint_Radial_Gradient) -> Range(int) {
	return {0, paint_radial_gradient_radius1_byte_range(self).end}
}

paint_radial_gradient_min_table_bytes :: proc(self: ^Paint_Radial_Gradient) -> []u8 {
	data, _ := font_data_slice(paint_radial_gradient_offset_data(self), paint_radial_gradient_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
paint_radial_gradient_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Radial_Gradient {
	table_data := table_data_read(Paint_Radial_Gradient_Fixed_Header, data, PAINT_RADIAL_GRADIENT_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Radial_Gradient_Fixed_Header :: struct {
	format:            u8,
	color_line_offset: font_types.Big_Endian(font_types.Offset24),
	x0:                font_types.Big_Endian(font_types.F_Word),
	y0:                font_types.Big_Endian(font_types.F_Word),
	radius0:           font_types.Big_Endian(font_types.Uf_Word),
	x1:                font_types.Big_Endian(font_types.F_Word),
	y1:                font_types.Big_Endian(font_types.F_Word),
	radius1:           font_types.Big_Endian(font_types.Uf_Word),
}

#assert(size_of(Paint_Radial_Gradient_Fixed_Header) <= PAINT_RADIAL_GRADIENT_MIN_SIZE)
#assert(align_of(Paint_Radial_Gradient_Fixed_Header) == 1)

// [PaintRadialGradient](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-6-and-7-paintradialgradient-paintvarradialgradient) table
Paint_Radial_Gradient :: struct {
	data: font_types.Table_Data(Paint_Radial_Gradient_Fixed_Header),
}

PAINT_RADIAL_GRADIENT_MIN_SIZE ::
	size_of(u8) +
	size_of(font_types.Offset24) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.Uf_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.Uf_Word)

// The table's data, from whose start its offsets count.
paint_radial_gradient_offset_data :: #force_inline proc(self: ^Paint_Radial_Gradient) -> Font_Data {
	return {self.data.data}
}

// Set to 6.
paint_radial_gradient_format :: proc(self: ^Paint_Radial_Gradient) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to ColorLine table.
paint_radial_gradient_color_line_offset :: proc(self: ^Paint_Radial_Gradient) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).color_line_offset)
}

// Attempt to resolve `paint_radial_gradient_color_line_offset`.
paint_radial_gradient_color_line :: proc(self: ^Paint_Radial_Gradient) -> (value: Color_Line, err: Read_Error) {
	data := paint_radial_gradient_offset_data(self)
	return offset_resolve(paint_radial_gradient_color_line_offset(self), Color_Line, data)
}

// Start circle center x coordinate.
paint_radial_gradient_x0 :: proc(self: ^Paint_Radial_Gradient) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x0)
}

// Start circle center y coordinate.
paint_radial_gradient_y0 :: proc(self: ^Paint_Radial_Gradient) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y0)
}

// Start circle radius.
paint_radial_gradient_radius0 :: proc(self: ^Paint_Radial_Gradient) -> font_types.Uf_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).radius0)
}

// End circle center x coordinate.
paint_radial_gradient_x1 :: proc(self: ^Paint_Radial_Gradient) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x1)
}

// End circle center y coordinate.
paint_radial_gradient_y1 :: proc(self: ^Paint_Radial_Gradient) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y1)
}

// End circle radius.
paint_radial_gradient_radius1 :: proc(self: ^Paint_Radial_Gradient) -> font_types.Uf_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).radius1)
}

paint_radial_gradient_format_byte_range :: proc(self: ^Paint_Radial_Gradient) -> Range(int) {
	return {0, size_of(u8)}
}

paint_radial_gradient_color_line_offset_byte_range :: proc(self: ^Paint_Radial_Gradient) -> Range(int) {
	start := paint_radial_gradient_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_radial_gradient_x0_byte_range :: proc(self: ^Paint_Radial_Gradient) -> Range(int) {
	start := paint_radial_gradient_color_line_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_radial_gradient_y0_byte_range :: proc(self: ^Paint_Radial_Gradient) -> Range(int) {
	start := paint_radial_gradient_x0_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_radial_gradient_radius0_byte_range :: proc(self: ^Paint_Radial_Gradient) -> Range(int) {
	start := paint_radial_gradient_y0_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uf_Word))}
}

paint_radial_gradient_x1_byte_range :: proc(self: ^Paint_Radial_Gradient) -> Range(int) {
	start := paint_radial_gradient_radius0_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_radial_gradient_y1_byte_range :: proc(self: ^Paint_Radial_Gradient) -> Range(int) {
	start := paint_radial_gradient_x1_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_radial_gradient_radius1_byte_range :: proc(self: ^Paint_Radial_Gradient) -> Range(int) {
	start := paint_radial_gradient_y1_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uf_Word))}
}

PAINT_VAR_RADIAL_GRADIENT_FORMAT :: u8(7)

paint_var_radial_gradient_min_byte_range :: proc(self: ^Paint_Var_Radial_Gradient) -> Range(int) {
	return {0, paint_var_radial_gradient_var_index_base_byte_range(self).end}
}

paint_var_radial_gradient_min_table_bytes :: proc(self: ^Paint_Var_Radial_Gradient) -> []u8 {
	data, _ := font_data_slice(
		paint_var_radial_gradient_offset_data(self),
		paint_var_radial_gradient_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
paint_var_radial_gradient_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Var_Radial_Gradient {
	table_data := table_data_read(
		Paint_Var_Radial_Gradient_Fixed_Header,
		data,
		PAINT_VAR_RADIAL_GRADIENT_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Var_Radial_Gradient_Fixed_Header :: struct {
	format:            u8,
	color_line_offset: font_types.Big_Endian(font_types.Offset24),
	x0:                font_types.Big_Endian(font_types.F_Word),
	y0:                font_types.Big_Endian(font_types.F_Word),
	radius0:           font_types.Big_Endian(font_types.Uf_Word),
	x1:                font_types.Big_Endian(font_types.F_Word),
	y1:                font_types.Big_Endian(font_types.F_Word),
	radius1:           font_types.Big_Endian(font_types.Uf_Word),
	var_index_base:    font_types.Big_Endian(u32),
}

#assert(size_of(Paint_Var_Radial_Gradient_Fixed_Header) <= PAINT_VAR_RADIAL_GRADIENT_MIN_SIZE)
#assert(align_of(Paint_Var_Radial_Gradient_Fixed_Header) == 1)

// [PaintVarRadialGradient](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-6-and-7-paintradialgradient-paintvarradialgradient) table
Paint_Var_Radial_Gradient :: struct {
	data: font_types.Table_Data(Paint_Var_Radial_Gradient_Fixed_Header),
}

PAINT_VAR_RADIAL_GRADIENT_MIN_SIZE ::
	size_of(u8) +
	size_of(font_types.Offset24) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.Uf_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.Uf_Word) +
	size_of(u32)

// The table's data, from whose start its offsets count.
paint_var_radial_gradient_offset_data :: #force_inline proc(self: ^Paint_Var_Radial_Gradient) -> Font_Data {
	return {self.data.data}
}

// Set to 7.
paint_var_radial_gradient_format :: proc(self: ^Paint_Var_Radial_Gradient) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to VarColorLine table.
paint_var_radial_gradient_color_line_offset :: proc(self: ^Paint_Var_Radial_Gradient) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).color_line_offset)
}

// Attempt to resolve `paint_var_radial_gradient_color_line_offset`.
paint_var_radial_gradient_color_line :: proc(
	self: ^Paint_Var_Radial_Gradient,
) -> (
	value: Var_Color_Line,
	err: Read_Error,
) {
	data := paint_var_radial_gradient_offset_data(self)
	return offset_resolve(paint_var_radial_gradient_color_line_offset(self), Var_Color_Line, data)
}

// Start circle center x coordinate. For variation, use
// varIndexBase + 0.
paint_var_radial_gradient_x0 :: proc(self: ^Paint_Var_Radial_Gradient) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x0)
}

// Start circle center y coordinate. For variation, use
// varIndexBase + 1.
paint_var_radial_gradient_y0 :: proc(self: ^Paint_Var_Radial_Gradient) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y0)
}

// Start circle radius. For variation, use varIndexBase + 2.
paint_var_radial_gradient_radius0 :: proc(self: ^Paint_Var_Radial_Gradient) -> font_types.Uf_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).radius0)
}

// End circle center x coordinate. For variation, use varIndexBase
// + 3.
paint_var_radial_gradient_x1 :: proc(self: ^Paint_Var_Radial_Gradient) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).x1)
}

// End circle center y coordinate. For variation, use varIndexBase
// + 4.
paint_var_radial_gradient_y1 :: proc(self: ^Paint_Var_Radial_Gradient) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).y1)
}

// End circle radius. For variation, use varIndexBase + 5.
paint_var_radial_gradient_radius1 :: proc(self: ^Paint_Var_Radial_Gradient) -> font_types.Uf_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).radius1)
}

// Base index into DeltaSetIndexMap.
paint_var_radial_gradient_var_index_base :: proc(self: ^Paint_Var_Radial_Gradient) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).var_index_base)
}

paint_var_radial_gradient_format_byte_range :: proc(self: ^Paint_Var_Radial_Gradient) -> Range(int) {
	return {0, size_of(u8)}
}

paint_var_radial_gradient_color_line_offset_byte_range :: proc(self: ^Paint_Var_Radial_Gradient) -> Range(int) {
	start := paint_var_radial_gradient_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_var_radial_gradient_x0_byte_range :: proc(self: ^Paint_Var_Radial_Gradient) -> Range(int) {
	start := paint_var_radial_gradient_color_line_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_var_radial_gradient_y0_byte_range :: proc(self: ^Paint_Var_Radial_Gradient) -> Range(int) {
	start := paint_var_radial_gradient_x0_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_var_radial_gradient_radius0_byte_range :: proc(self: ^Paint_Var_Radial_Gradient) -> Range(int) {
	start := paint_var_radial_gradient_y0_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uf_Word))}
}

paint_var_radial_gradient_x1_byte_range :: proc(self: ^Paint_Var_Radial_Gradient) -> Range(int) {
	start := paint_var_radial_gradient_radius0_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_var_radial_gradient_y1_byte_range :: proc(self: ^Paint_Var_Radial_Gradient) -> Range(int) {
	start := paint_var_radial_gradient_x1_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_var_radial_gradient_radius1_byte_range :: proc(self: ^Paint_Var_Radial_Gradient) -> Range(int) {
	start := paint_var_radial_gradient_y1_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Uf_Word))}
}

paint_var_radial_gradient_var_index_base_byte_range :: proc(self: ^Paint_Var_Radial_Gradient) -> Range(int) {
	start := paint_var_radial_gradient_radius1_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}

PAINT_SWEEP_GRADIENT_FORMAT :: u8(8)

paint_sweep_gradient_min_byte_range :: proc(self: ^Paint_Sweep_Gradient) -> Range(int) {
	return {0, paint_sweep_gradient_end_angle_byte_range(self).end}
}

paint_sweep_gradient_min_table_bytes :: proc(self: ^Paint_Sweep_Gradient) -> []u8 {
	data, _ := font_data_slice(paint_sweep_gradient_offset_data(self), paint_sweep_gradient_min_byte_range(self))
	return data.bytes
}

// impl(FontRead)
paint_sweep_gradient_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Sweep_Gradient {
	table_data := table_data_read(Paint_Sweep_Gradient_Fixed_Header, data, PAINT_SWEEP_GRADIENT_MIN_SIZE) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Sweep_Gradient_Fixed_Header :: struct {
	format:            u8,
	color_line_offset: font_types.Big_Endian(font_types.Offset24),
	center_x:          font_types.Big_Endian(font_types.F_Word),
	center_y:          font_types.Big_Endian(font_types.F_Word),
	start_angle:       font_types.Big_Endian(font_types.F2_Dot14),
	end_angle:         font_types.Big_Endian(font_types.F2_Dot14),
}

#assert(size_of(Paint_Sweep_Gradient_Fixed_Header) <= PAINT_SWEEP_GRADIENT_MIN_SIZE)
#assert(align_of(Paint_Sweep_Gradient_Fixed_Header) == 1)

// [PaintSweepGradient](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-8-and-9-paintsweepgradient-paintvarsweepgradient) table
Paint_Sweep_Gradient :: struct {
	data: font_types.Table_Data(Paint_Sweep_Gradient_Fixed_Header),
}

PAINT_SWEEP_GRADIENT_MIN_SIZE ::
	size_of(u8) +
	size_of(font_types.Offset24) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.F2_Dot14) +
	size_of(font_types.F2_Dot14)

// The table's data, from whose start its offsets count.
paint_sweep_gradient_offset_data :: #force_inline proc(self: ^Paint_Sweep_Gradient) -> Font_Data {
	return {self.data.data}
}

// Set to 8.
paint_sweep_gradient_format :: proc(self: ^Paint_Sweep_Gradient) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to ColorLine table.
paint_sweep_gradient_color_line_offset :: proc(self: ^Paint_Sweep_Gradient) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).color_line_offset)
}

// Attempt to resolve `paint_sweep_gradient_color_line_offset`.
paint_sweep_gradient_color_line :: proc(self: ^Paint_Sweep_Gradient) -> (value: Color_Line, err: Read_Error) {
	data := paint_sweep_gradient_offset_data(self)
	return offset_resolve(paint_sweep_gradient_color_line_offset(self), Color_Line, data)
}

// Center x coordinate.
paint_sweep_gradient_center_x :: proc(self: ^Paint_Sweep_Gradient) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).center_x)
}

// Center y coordinate.
paint_sweep_gradient_center_y :: proc(self: ^Paint_Sweep_Gradient) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).center_y)
}

// Start of the angular range of the gradient, 180° in
// counter-clockwise degrees per 1.0 of value.
paint_sweep_gradient_start_angle :: proc(self: ^Paint_Sweep_Gradient) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).start_angle)
}

// End of the angular range of the gradient, 180° in
// counter-clockwise degrees per 1.0 of value.
paint_sweep_gradient_end_angle :: proc(self: ^Paint_Sweep_Gradient) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).end_angle)
}

paint_sweep_gradient_format_byte_range :: proc(self: ^Paint_Sweep_Gradient) -> Range(int) {
	return {0, size_of(u8)}
}

paint_sweep_gradient_color_line_offset_byte_range :: proc(self: ^Paint_Sweep_Gradient) -> Range(int) {
	start := paint_sweep_gradient_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_sweep_gradient_center_x_byte_range :: proc(self: ^Paint_Sweep_Gradient) -> Range(int) {
	start := paint_sweep_gradient_color_line_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_sweep_gradient_center_y_byte_range :: proc(self: ^Paint_Sweep_Gradient) -> Range(int) {
	start := paint_sweep_gradient_center_x_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_sweep_gradient_start_angle_byte_range :: proc(self: ^Paint_Sweep_Gradient) -> Range(int) {
	start := paint_sweep_gradient_center_y_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

paint_sweep_gradient_end_angle_byte_range :: proc(self: ^Paint_Sweep_Gradient) -> Range(int) {
	start := paint_sweep_gradient_start_angle_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

PAINT_VAR_SWEEP_GRADIENT_FORMAT :: u8(9)

paint_var_sweep_gradient_min_byte_range :: proc(self: ^Paint_Var_Sweep_Gradient) -> Range(int) {
	return {0, paint_var_sweep_gradient_var_index_base_byte_range(self).end}
}

paint_var_sweep_gradient_min_table_bytes :: proc(self: ^Paint_Var_Sweep_Gradient) -> []u8 {
	data, _ := font_data_slice(
		paint_var_sweep_gradient_offset_data(self),
		paint_var_sweep_gradient_min_byte_range(self),
	)
	return data.bytes
}

// impl(FontRead)
paint_var_sweep_gradient_read_with_args :: proc(
	$T: typeid,
	data: Font_Data,
	_: struct{},
) -> (
	value: T,
	err: Read_Error,
) where T ==
	Paint_Var_Sweep_Gradient {
	table_data := table_data_read(
		Paint_Var_Sweep_Gradient_Fixed_Header,
		data,
		PAINT_VAR_SWEEP_GRADIENT_MIN_SIZE,
	) or_return
	return {data = table_data}, nil
}

// The fields at the start of the table, which are read directly.
Paint_Var_Sweep_Gradient_Fixed_Header :: struct {
	format:            u8,
	color_line_offset: font_types.Big_Endian(font_types.Offset24),
	center_x:          font_types.Big_Endian(font_types.F_Word),
	center_y:          font_types.Big_Endian(font_types.F_Word),
	start_angle:       font_types.Big_Endian(font_types.F2_Dot14),
	end_angle:         font_types.Big_Endian(font_types.F2_Dot14),
	var_index_base:    font_types.Big_Endian(u32),
}

#assert(size_of(Paint_Var_Sweep_Gradient_Fixed_Header) <= PAINT_VAR_SWEEP_GRADIENT_MIN_SIZE)
#assert(align_of(Paint_Var_Sweep_Gradient_Fixed_Header) == 1)

// [PaintVarSweepGradient](https://learn.microsoft.com/en-us/typography/opentype/spec/colr#formats-8-and-9-paintsweepgradient-paintvarsweepgradient) table
Paint_Var_Sweep_Gradient :: struct {
	data: font_types.Table_Data(Paint_Var_Sweep_Gradient_Fixed_Header),
}

PAINT_VAR_SWEEP_GRADIENT_MIN_SIZE ::
	size_of(u8) +
	size_of(font_types.Offset24) +
	size_of(font_types.F_Word) +
	size_of(font_types.F_Word) +
	size_of(font_types.F2_Dot14) +
	size_of(font_types.F2_Dot14) +
	size_of(u32)

// The table's data, from whose start its offsets count.
paint_var_sweep_gradient_offset_data :: #force_inline proc(self: ^Paint_Var_Sweep_Gradient) -> Font_Data {
	return {self.data.data}
}

// Set to 9.
paint_var_sweep_gradient_format :: proc(self: ^Paint_Var_Sweep_Gradient) -> u8 {
	return font_types.table_data_header(self.data).format
}

// Offset to VarColorLine table.
paint_var_sweep_gradient_color_line_offset :: proc(self: ^Paint_Var_Sweep_Gradient) -> font_types.Offset24 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).color_line_offset)
}

// Attempt to resolve `paint_var_sweep_gradient_color_line_offset`.
paint_var_sweep_gradient_color_line :: proc(
	self: ^Paint_Var_Sweep_Gradient,
) -> (
	value: Var_Color_Line,
	err: Read_Error,
) {
	data := paint_var_sweep_gradient_offset_data(self)
	return offset_resolve(paint_var_sweep_gradient_color_line_offset(self), Var_Color_Line, data)
}

// Center x coordinate. For variation, use varIndexBase + 0.
paint_var_sweep_gradient_center_x :: proc(self: ^Paint_Var_Sweep_Gradient) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).center_x)
}

// Center y coordinate. For variation, use varIndexBase + 1.
paint_var_sweep_gradient_center_y :: proc(self: ^Paint_Var_Sweep_Gradient) -> font_types.F_Word {
	return font_types.big_endian_get(font_types.table_data_header(self.data).center_y)
}

// Start of the angular range of the gradient, 180° in
// counter-clockwise degrees per 1.0 of value. For variation, use
// varIndexBase + 2.
paint_var_sweep_gradient_start_angle :: proc(self: ^Paint_Var_Sweep_Gradient) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).start_angle)
}

// End of the angular range of the gradient, 180° in
// counter-clockwise degrees per 1.0 of value. For variation, use
// varIndexBase + 3.
paint_var_sweep_gradient_end_angle :: proc(self: ^Paint_Var_Sweep_Gradient) -> font_types.F2_Dot14 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).end_angle)
}

// Base index into DeltaSetIndexMap.
paint_var_sweep_gradient_var_index_base :: proc(self: ^Paint_Var_Sweep_Gradient) -> u32 {
	return font_types.big_endian_get(font_types.table_data_header(self.data).var_index_base)
}

paint_var_sweep_gradient_format_byte_range :: proc(self: ^Paint_Var_Sweep_Gradient) -> Range(int) {
	return {0, size_of(u8)}
}

paint_var_sweep_gradient_color_line_offset_byte_range :: proc(self: ^Paint_Var_Sweep_Gradient) -> Range(int) {
	start := paint_var_sweep_gradient_format_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.Offset24))}
}

paint_var_sweep_gradient_center_x_byte_range :: proc(self: ^Paint_Var_Sweep_Gradient) -> Range(int) {
	start := paint_var_sweep_gradient_color_line_offset_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_var_sweep_gradient_center_y_byte_range :: proc(self: ^Paint_Var_Sweep_Gradient) -> Range(int) {
	start := paint_var_sweep_gradient_center_x_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F_Word))}
}

paint_var_sweep_gradient_start_angle_byte_range :: proc(self: ^Paint_Var_Sweep_Gradient) -> Range(int) {
	start := paint_var_sweep_gradient_center_y_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

paint_var_sweep_gradient_end_angle_byte_range :: proc(self: ^Paint_Var_Sweep_Gradient) -> Range(int) {
	start := paint_var_sweep_gradient_start_angle_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(font_types.F2_Dot14))}
}

paint_var_sweep_gradient_var_index_base_byte_range :: proc(self: ^Paint_Var_Sweep_Gradient) -> Range(int) {
	start := paint_var_sweep_gradient_end_angle_byte_range(self).end
	return {start, usize_saturating_add(start, size_of(u32))}
}
