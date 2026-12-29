package mln_third_party_wuff

import "core:slice"

@(private)
Woff_Version :: enum u8 {
	Woff1 = 1,
	Woff2 = 2,
}

// Accumulates data we may need to reconstruct a single font.
//
// For a TTC, we store one per font in the collection.
// For a single font we store exactly one of these in total.
@(private)
WOFF2_Font_Info :: struct {
	// Map of table tag to the byte offset of that table's entry in the table directory in the output file
	// Allows the checksum, offset and length of the table to be written into the table directory once they are known.
	table_entry_by_tag: map[Tag]int, // Owned.
	// Checksum of the output header
	header_checksum:    u32,
}

// WOFF header that can represent either a WOFF1 or WOFF2 header
//
// <https://www.w3.org/TR/WOFF2/#woff20Header>
@(private)
Woff_Header :: struct {
	// This isn't in the header, but we compute it from the "tag" and store it for convenience.
	woff_version:          Woff_Version,
	// `wOFF` or `wOF2`
	signature:             Tag,
	// The "sfnt version" of the input font.
	flavor:                Tag,
	// Total size of the WOFF file.
	length:                u32,
	// Number of entries in directory of font tables.
	num_tables:            u16,
	// Reserved; set to 0.
	reserved:              u16,
	// Total size needed for the uncompressed font data, including the sfnt header, directory, and font tables (including padding).
	total_sfnt_size:       u32,
	// (WOFF2 only) Total length of the compressed data block.
	total_compressed_size: u32,
	// Major version of the WOFF file.
	major_version:         u16,
	// Minor version of the WOFF file.
	minor_version:         u16,
	// Offset to metadata block, from beginning of WOFF file.
	meta_offset:           u32,
	// Length of compressed metadata block.
	meta_length:           u32,
	// Uncompressed size of metadata block.
	meta_orig_length:      u32,
	// Offset to private data block, from beginning of WOFF file.
	priv_offset:           u32,
	// Length of private data block.
	priv_length:           u32,
}

@(private)
woff_header_parse :: proc(input: ^[]u8) -> (header: Woff_Header, err: Wuff_Err) {
	input_len := len(input^)
	input_len_u32 := u32(input_len)

	// Read signature, validate it, and determine WOFF version
	header.signature = tag_from_u32(buf_try_get_u32(input) or_return)
	switch header.signature {
	case {'w', 'O', 'F', 'F'}:
		header.woff_version = .Woff1
	case {'w', 'O', 'F', '2'}:
		header.woff_version = .Woff2
	case:
		return {}, .Generic_Error
	}

	// Parse other fields
	header.flavor = tag_from_u32(buf_try_get_u32(input) or_return)
	header.length = buf_try_get_u32(input) or_return
	header.num_tables = buf_try_get_u16(input) or_return
	header.reserved = buf_try_get_u16(input) or_return
	header.total_sfnt_size = buf_try_get_u32(input) or_return
	// totalCompressedSize field only exists in WOFF2 headers. It stays zero for WOFF1.
	if header.woff_version == .Woff2 {
		header.total_compressed_size = buf_try_get_u32(input) or_return
	}
	header.major_version = buf_try_get_u16(input) or_return
	header.minor_version = buf_try_get_u16(input) or_return
	header.meta_offset = buf_try_get_u32(input) or_return
	header.meta_length = buf_try_get_u32(input) or_return
	header.meta_orig_length = buf_try_get_u32(input) or_return
	header.priv_offset = buf_try_get_u32(input) or_return
	header.priv_length = buf_try_get_u32(input) or_return

	// Validate
	if header.length != input_len_u32 {
		return {}, .Generic_Error
	}
	if header.num_tables == 0 {
		return {}, .Generic_Error
	}

	// Both the WOFF1 and WOFF2 specs have a reserved field, but:
	//    - The WOFF1 spec requires decoders to reject files with a non-zero reserved field.
	//      <https://www.w3.org/TR/WOFF/#conform-reserved>
	//    - The WOFF2 spec requries decoders to accept files with a non-zero reserved field.
	//      <https://www.w3.org/TR/WOFF2/#conform-mustNotUseReservedValue>
	if header.woff_version == .Woff1 && header.reserved != 0 {
		return {}, .Generic_Error
	}

	if header.meta_offset != 0 {
		if header.meta_offset >= input_len_u32 || input_len_u32 - header.meta_offset < header.meta_length {
			return {}, .Generic_Error
		}
	}
	if header.priv_offset != 0 {
		if header.priv_offset >= input_len_u32 || input_len_u32 - header.priv_offset < header.priv_length {
			return {}, .Generic_Error
		}
	}

	return header, nil
}

@(private)
woff_header_is_collection :: proc "contextless" (self: ^Woff_Header) -> bool {
	TTC_COLLECTION_FLAVOR :: Tag{'t', 't', 'c', 'f'}
	return self.flavor == TTC_COLLECTION_FLAVOR
}

@(private)
Table_Directory :: struct {
	tables:            [dynamic]Table_Directory_Entry, // Owned.
	// Expected size of the decompressed data block in bytes
	// (WOFF2 only: the sum of the lengths of all tables)
	uncompressed_size: int,
}

// Frees `self.tables`.
@(private)
table_directory_destroy :: proc(self: ^Table_Directory) {
	delete(self.tables)
	self^ = {}
}

// Returns memory from `allocator`; free it with `table_directory_destroy`.
// Nothing is returned on error.
@(private)
table_directory_parse_woff1 :: proc(
	input: ^[]u8,
	num_tables: int,
	allocator := context.allocator,
) -> (
	directory: Table_Directory,
	err: Wuff_Err,
) {
	initial_remaining := len(input^)

	tables := make([dynamic]Table_Directory_Entry, 0, num_tables, allocator)
	defer if err != nil {
		delete(tables)
	}
	for _ in 0 ..< num_tables {
		append(&tables, table_directory_entry_parse_woff1(input) or_return)
	}

	if initial_remaining - len(input^) != num_tables * 20 {
		return {}, .Generic_Error
	}

	return {tables = tables}, nil
}

// Returns memory from `allocator`; free it with `table_directory_destroy`.
// Nothing is returned on error.
@(private)
table_directory_parse_woff2 :: proc(
	input: ^[]u8,
	num_tables: int,
	allocator := context.allocator,
) -> (
	directory: Table_Directory,
	err: Wuff_Err,
) {
	// Tables in the CompressedFontData field of the WOFF are stored directly after each other
	// in the order they specified in the header. So we can determine the offset for each table
	// by adding up the lengths of each table (which are stored in the directory entries).
	//
	// <https://www.w3.org/TR/WOFF2/#table_format>
	offset_in_woff: int = 0

	tables := make([dynamic]Table_Directory_Entry, 0, num_tables, allocator)
	defer if err != nil {
		delete(tables)
	}
	for _ in 0 ..< num_tables {
		table := table_directory_entry_parse_woff2(input) or_return
		table.woff_offset = u32(offset_in_woff)

		// Add the length of the table to offset_in_woff to determine the offset of the next table
		offset_in_woff += int(table.woff_length)

		append(&tables, table)
	}

	// Tables are stored consecutively in the decompressed data block, so once all
	// tables have been processed `offset_in_woff` is the expected size of that block.
	return {tables = tables, uncompressed_size = offset_in_woff}, nil
}

// <https://www.w3.org/TR/WOFF2/#table_dir_format>
@(private)
Table_Directory_Entry :: struct {
	// The version of the WOFF file that the entry is in.
	version:       Woff_Version,
	// 4-byte tag (optional)
	tag:           Tag,
	// 2 bits representing the format of the table (WOFF2 only)
	format:        u8,
	// Offset of the table within the (decompressed) CompressedFontData field of the WOFF
	woff_offset:   u32, // Computed
	// Length of the table within the (decompressed) CompressedFontData field of the WOFF
	woff_length:   u32, // uBase128,
	// Length of original table. This may be innacurate in the case of transformed tables.
	orig_length:   u32, // uBase128,
	// Checksum of original table (WOFF1 only)
	orig_checksum: u32, // uBase128,
}

// Whether the table has been transformed
//
// For all tables in a font, except for 'glyf' and 'loca' tables, any non-zero transformation version indicates that the
// table is transformed (transformation version 0 is the null transform where the original table data is passed directly
// to the Brotli compressor). Unsupported transforms are rejected later during reconstruction. For 'glyf' and 'loca'
// tables the rule is inverted: transformation version 0 indicates a transform, while any non-zero version (e.g. version 3)
// is the null transform where the original table data was passed directly to the Brotli compressor without applying any
// pre-processing defined in subclause 5.1 and subclause 5.3.
@(private)
table_directory_entry_is_transformed :: proc "contextless" (self: ^Table_Directory_Entry) -> bool {
	switch self.version {
	case .Woff1:
		return self.orig_length != self.woff_length
	case .Woff2:
		return is_transformed(self.tag, self.format)
	}
	return false
}

// The table's bytes in `data`. Borrowed: valid while `data` is.
@(private)
table_directory_entry_data_as_slice :: proc "contextless" (
	self: ^Table_Directory_Entry,
	data: []u8,
) -> (
	table_data: []u8,
	err: Wuff_Err,
) {
	end := int(self.woff_offset) + int(self.woff_length)
	if end > len(data) {
		return nil, .Generic_Error
	}
	return data[int(self.woff_offset):end], nil
}

@(private)
table_directory_entry_parse_woff1 :: proc "contextless" (
	input: ^[]u8,
) -> (
	entry: Table_Directory_Entry,
	err: Wuff_Err,
) {
	tag := tag_from_u32(buf_try_get_u32(input) or_return)
	woff_offset := buf_try_get_u32(input) or_return
	woff_length := buf_try_get_u32(input) or_return
	orig_length := buf_try_get_u32(input) or_return
	orig_checksum := buf_try_get_u32(input) or_return

	// TODO: Validate

	entry = {
		version       = .Woff1,
		tag           = tag,
		woff_offset   = woff_offset,
		woff_length   = woff_length,
		orig_length   = orig_length,
		orig_checksum = orig_checksum,
	}
	return entry, nil
}

@(private)
table_directory_entry_parse_woff2 :: proc(input: ^[]u8) -> (entry: Table_Directory_Entry, err: Wuff_Err) {
	flags := buf_try_get_u8(input) or_return
	known_tag, format := table_directory_entry_parse_flags(flags)

	// Note: we only parse the tag field from the input if it is not contained within the flags
	tag, ok := known_tag.?
	if !ok {
		tag = tag_from_u32(buf_try_get_u32(input) or_return)
	}

	orig_length := read_base128(input) or_return

	// The transformLength field is present in the table directory entry if, and only if, the table has been processed by
	// a non-null transform prior to Brotli compression. For tables that are not transformed, no transformLength field
	// is present in the directory entry.
	woff_length := orig_length
	if is_transformed(tag, format) {
		woff_length = read_base128(input) or_return
		// A transformed loca table is rebuilt from glyf, and has no data of its own
		if tag == LOCA && woff_length != 0 {
			return {}, .Generic_Error
		}
	}

	entry = {
		version     = .Woff2,
		tag         = tag,
		format      = format,
		woff_length = woff_length,
		orig_length = orig_length,
	}
	return entry, nil
}

// Parse flags field into "known tag" and "format"
//
// The interpretation of the flags field is as follows. Bits [0..5] contain an index to the "known tag" table,
// which represents tags likely to appear in fonts. If the tag is not present in this table, then the value of
// this bit field is 63. Bits 6 and 7 indicate the preprocessing transformation version number (0-3) that was
// applied to each table.
@(private)
table_directory_entry_parse_flags :: proc "contextless" (flags: u8) -> (tag: Maybe(Tag), format: u8) {
	TAG_MASK :: u8(0b00111111)
	FORMAT_MASK :: u8(0b11000000)
	tag_bits := flags & TAG_MASK
	format = (flags & FORMAT_MASK) >> 6
	if int(tag_bits) < len(known_table_tags) {
		tag = known_table_tags[tag_bits]
	}
	return tag, format
}

@(private = "file")
is_transformed :: proc "contextless" (tag: Tag, format: u8) -> bool {
	if tag == GLYF || tag == LOCA {
		// glyf/loca use transform version 0; any other version is the null transform.
		return format == 0
	}
	// For all other tables, any non-zero transform version indicates a transform.
	return format != 0
}

// <https://www.w3.org/TR/WOFF2/#collection_dir_format>
@(private)
Collection_Directory :: struct {
	// The Version of the TTC Header in the original font.
	version: u32,
	// Number of fonts in the file
	fonts:   [dynamic]Collection_Directory_Entry, // Owned.
}

// Frees `self.fonts` and each font's tables.
@(private)
collection_directory_destroy :: proc(self: ^Collection_Directory) {
	for &font in self.fonts {
		collection_directory_entry_destroy(&font)
	}
	delete(self.fonts)
	self^ = {}
}

// Returns memory from `allocator`; free it with
// `collection_directory_destroy`. Nothing is returned on error.
@(private)
collection_directory_parse :: proc(
	input: ^[]u8,
	table_directory: ^Table_Directory,
	allocator := context.allocator,
) -> (
	directory: Collection_Directory,
	err: Wuff_Err,
) {
	version := buf_try_get_u32(input) or_return
	num_fonts := buf_try_get_variable_255_u16(input) or_return

	if version != 0x00010000 && version != 0x00020000 {
		return {}, .Generic_Error
	}
	if num_fonts == 0 {
		return {}, .Generic_Error
	}

	fonts := make([dynamic]Collection_Directory_Entry, 0, int(num_fonts), allocator)
	defer if err != nil {
		for &font in fonts {
			collection_directory_entry_destroy(&font)
		}
		delete(fonts)
	}
	for _ in 0 ..< num_fonts {
		append(&fonts, collection_directory_entry_parse(input, table_directory, allocator) or_return)
	}

	return {version = version, fonts = fonts}, nil
}

// Generate a fake `Collection_Directory` for a single font so that we can share
// serialization logic between collection and single fonts.
//
// Returns memory from `allocator`; free it with `collection_directory_destroy`.
@(private)
collection_directory_generate_for_single_font :: proc(
	flavor: Tag,
	table_directory: ^Table_Directory,
	allocator := context.allocator,
) -> Collection_Directory {
	font := Collection_Directory_Entry {
		flavor        = flavor,
		table_indices = make([dynamic]u16, 0, len(table_directory.tables), allocator),
	}
	for table, table_index in table_directory.tables {
		collection_directory_entry_add_table(&font, table.tag, u16(table_index))
	}
	fonts := make([dynamic]Collection_Directory_Entry, 0, 1, allocator)
	append(&fonts, font)
	return {
		version = 0x00010000, // Hardcode: will be ignored
		fonts   = fonts,
	}
}

// Orders each font's table indices by their tables' tags, equal tags keeping
// their order.
@(private)
collection_directory_sort_tables_within_each_font :: proc(self: ^Collection_Directory, tables: ^Table_Directory) {
	for &font in self.fonts {
		slice.sort_by_with_data(font.table_indices[:], proc(a, b: u16, user_data: rawptr) -> bool {
				tables := (^Table_Directory)(user_data)
				return tag_cmp(tables.tables[a].tag, tables.tables[b].tag) == .Less
			}, tables)
	}
}

// Size of the collection header. 0 if version indicates this isn't a
// collection. Ref http://www.microsoft.com/typography/otspec/otff.htm,
// True Type Collections
@(private)
collection_directory_collection_header_required_size :: proc "contextless" (self: ^Collection_Directory) -> int {
	size: int = 0
	if self.version == 0x00020000 {
		size += 12 // ulDsig{Tag,Length,Offset}
	}
	if self.version == 0x00010000 || self.version == 0x00020000 {
		size += 12 + // TTCTag, Version, numFonts
			4 * (len(self.fonts)) // OffsetTable[numFonts]
	}
	return size
}

@(private)
collection_directory_table_directories_required_size :: proc "contextless" (self: ^Collection_Directory) -> int {
	TABLE_DIRECTORY_HEADER_SIZE :: 12
	TABLE_DIRECTORY_ENTRY_SIZE :: 16
	entries_size := 0
	for &font in self.fonts {
		entries_size += TABLE_DIRECTORY_ENTRY_SIZE * len(font.table_indices)
	}
	return(
		collection_directory_collection_header_required_size(self) +
		(TABLE_DIRECTORY_HEADER_SIZE * len(self.fonts)) +
		entries_size \
	)
}

// <https://www.w3.org/TR/WOFF2/#collection_dir_format>
@(private)
Collection_Directory_Entry :: struct {
	// The "sfnt version" of the font
	flavor:        Tag,
	// In a TTC file, each font reference some subset of the tables in the file.
	// This field records which tables this particular font references.
	table_indices: [dynamic]u16, // 255UInt16. Owned.

	// Check the indices of specific tables that we want random access to
	head_idx:      Maybe(u16),
	hhea_idx:      Maybe(u16),
	glyf_idx:      Maybe(u16),
	loca_idx:      Maybe(u16),
}

// Frees `self.table_indices`.
@(private)
collection_directory_entry_destroy :: proc(self: ^Collection_Directory_Entry) {
	delete(self.table_indices)
	self^ = {}
}

// Returns memory from `allocator`; free it with
// `collection_directory_entry_destroy`. Nothing is returned on error.
@(private)
collection_directory_entry_parse :: proc(
	input: ^[]u8,
	tables: ^Table_Directory,
	allocator := context.allocator,
) -> (
	entry: Collection_Directory_Entry,
	err: Wuff_Err,
) {
	num_tables := buf_try_get_variable_255_u16(input) or_return
	flavor := tag_from_u32(buf_try_get_u32(input) or_return)

	if num_tables == 0 {
		return {}, .Generic_Error
	}

	font := Collection_Directory_Entry {
		flavor        = flavor,
		table_indices = make([dynamic]u16, 0, int(num_tables), allocator),
	}
	defer if err != nil {
		collection_directory_entry_destroy(&font)
	}
	for _ in 0 ..< num_tables {
		table_index := buf_try_get_variable_255_u16(input) or_return
		if int(table_index) >= len(tables.tables) {
			return {}, .Generic_Error
		}

		collection_directory_entry_add_table(&font, tables.tables[table_index].tag, table_index)
	}

	// If we have both glyf and loca make sure they are consecutive
	// Reject if we only have one
	glyf, has_glyf := font.glyf_idx.?
	loca, has_loca := font.loca_idx.?
	if has_glyf != has_loca || has_glyf && (glyf > loca || loca - glyf != 1) {
		return {}, .Generic_Error
	}

	return font, nil
}

// Adds the table at `table_index` of the table directory to the font.
@(private = "file")
collection_directory_entry_add_table :: proc(self: ^Collection_Directory_Entry, tag: Tag, table_index: u16) {
	append(&self.table_indices, table_index)
	switch tag {
	case HEAD:
		self.head_idx = table_index
	case HHEA:
		self.hhea_idx = table_index
	case GLYF:
		self.glyf_idx = table_index
	case LOCA:
		self.loca_idx = table_index
	}
}

// The size required for a table directory for this font
@(private)
collection_directory_entry_table_directory_size :: proc "contextless" (self: ^Collection_Directory_Entry) -> int {
	return 12 + (16 * len(self.table_indices))
}
