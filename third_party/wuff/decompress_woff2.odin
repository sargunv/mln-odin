package mln_third_party_wuff

import "base:intrinsics"
import "base:runtime"
import "core:encoding/endian"

// Over 14k test fonts the max compression ratio seen to date was ~20.
// >100 suggests you wrote a bad uncompressed size.
@(private = "file")
MAX_PLAUSIBLE_COMPRESSION_RATIO :: 100

// Absolute cap on the decompressed data and reconstructed font size (matches upstream woff2's
// `kDefaultMaxSize`). The compression-ratio check alone permits huge outputs for large inputs.
@(private = "file")
MAX_OUTPUT_SIZE: int : 128 * 1024 * 1024

// Decompress a WOFF2 file using a brotli decompressor passed by the caller
//
// `decompress_brotli` is called once, with the file's compressed data block
// and the size the table directory gives it. Returns memory from `allocator`;
// free it with `delete`. Nothing is returned on error.
decompress_woff2_with_custom_brotli :: proc(
	raw_woff_data: []u8,
	decompress_brotli: Decompress_Proc,
	allocator := context.allocator,
) -> (
	out: [dynamic]u8,
	err: Wuff_Err,
) {
	// The parsers advance `input` past what they have read; `raw_woff_data`
	// stays the full data of the WOFF.
	input := raw_woff_data
	full_input_len := len(input)

	// Parse header, table directory and collection directory
	header := woff_header_parse(&input) or_return
	if header.woff_version != .Woff2 {
		return nil, .Generic_Error
	}

	table_directory := table_directory_parse_woff2(&input, int(header.num_tables), allocator) or_return
	defer table_directory_destroy(&table_directory)
	collection_directory: Collection_Directory
	if woff_header_is_collection(&header) {
		collection_directory = collection_directory_parse(&input, &table_directory, allocator) or_return
	} else {
		collection_directory = collection_directory_generate_for_single_font(
			header.flavor,
			&table_directory,
			allocator,
		)
	}
	defer collection_directory_destroy(&collection_directory)

	// Validate header (blocks do not overlap, and have at most 3 bytes padding between them)

	compressed_offset := full_input_len - len(input)
	if compressed_offset > int(max(u32)) {
		return nil, .Generic_Error
	}

	src_offset := round4(compressed_offset + int(header.total_compressed_size))
	if src_offset > full_input_len {
		return nil, .Generic_Error
	}

	if header.meta_offset != 0 {
		if src_offset != int(header.meta_offset) {
			return nil, .Generic_Error
		}
		src_offset = round4(int(header.meta_offset) + int(header.meta_length))
		if src_offset > int(max(u32)) {
			return nil, .Generic_Error
		}
	}

	if header.priv_offset != 0 {
		if src_offset != int(header.priv_offset) {
			return nil, .Generic_Error
		}
		src_offset = round4(int(header.priv_offset) + int(header.priv_length))
		if src_offset > int(max(u32)) {
			return nil, .Generic_Error
		}
	}

	if src_offset != round4(full_input_len) {
		return nil, .Generic_Error
	}

	// Re-order tables in output (OTSpec) order
	collection_directory_sort_tables_within_each_font(&collection_directory, &table_directory)
	num_fonts := len(collection_directory.fonts)

	// Compute compression ratio using the trusted, table-directory-derived uncompressed size
	// (not the untrusted `totalSfntSize` from the file header). Perform the plausibility check
	// BEFORE decompressing so an implausible size never drives allocation/decompression.
	compression_ratio := f32(table_directory.uncompressed_size) / f32(len(raw_woff_data))

	// Validate header (and compression ratio)
	if header.total_sfnt_size < 1 {
		return nil, .Generic_Error
	}
	if compression_ratio > MAX_PLAUSIBLE_COMPRESSION_RATIO {
		return nil, .Generic_Error
	}
	if table_directory.uncompressed_size > MAX_OUTPUT_SIZE {
		return nil, .Generic_Error
	}

	// Decompress data with brotli decoder. We pass the trusted `uncompressed_size` as the hard
	// upper bound on the size of the decompressed data.
	compressed_data := input[0:int(header.total_compressed_size)]
	decompressed_data, decompressed := decompress_brotli(compressed_data, table_directory.uncompressed_size, allocator)
	defer delete(decompressed_data)
	if !decompressed {
		return nil, .Generic_Error
	}

	// The decompressed data block must be exactly the size of the tables it contains
	// (tables are stored consecutively with no padding or extraneous data).
	// <https://www.w3.org/TR/WOFF2/#conform-mustRejectExtraData>
	if len(decompressed_data) != table_directory.uncompressed_size {
		return nil, .Generic_Error
	}

	// Output capacity hint. `totalSfntSize` is exact for a well-formed font but untrusted, so
	// only use it if it is bounded by the directory-derived size (headers + padded `origLength`s,
	// a slight over-estimate for conformant fonts), falling back to that size otherwise. Both are
	// clamped to the compression-ratio limit and `MAX_OUTPUT_SIZE` since `origLength` is also
	// attacker-controlled.
	tables_size: u64 = 0
	for &table in table_directory.tables {
		tables_size += round4(u64(table.orig_length))
	}
	expected_sfnt_size: u64 =
		u64(compute_header_size(&collection_directory, woff_header_is_collection(&header))) + tables_size
	total_sfnt_size := u64(header.total_sfnt_size)
	sfnt_size_is_plausible :=
		total_sfnt_size <= expected_sfnt_size && total_sfnt_size >= u64(table_directory.uncompressed_size)
	max_plausible_size, max_overflowed := intrinsics.overflow_mul(
		u64(len(raw_woff_data)),
		MAX_PLAUSIBLE_COMPRESSION_RATIO,
	)
	if max_overflowed {
		max_plausible_size = max(u64)
	}
	capacity_hint := int(
		min(sfnt_size_is_plausible ? total_sfnt_size : expected_sfnt_size, max_plausible_size, u64(MAX_OUTPUT_SIZE)),
	)
	// Freed on every error return below, which all leave `out` nil.
	output := make([dynamic]u8, 0, capacity_hint, allocator)
	defer if err != nil {
		delete(output)
	}

	out_header := generate_header(&header, &table_directory, &collection_directory, allocator)
	defer header_data_destroy(&out_header)
	append(&output, ..out_header.data[:])

	// Metadata for tables that have been written. Index corresponds to the table's index within the table directory
	table_metadata := make([]Maybe(Table_Metadata), int(header.num_tables), allocator)
	defer delete(table_metadata, allocator)
	for i in 0 ..< num_fonts {
		reconstruct_font(
			decompressed_data[:],
			&header,
			&table_directory,
			&collection_directory.fonts[i],
			&out_header,
			table_metadata,
			&output,
			i,
			allocator,
		) or_return
	}

	if len(output) > MAX_OUTPUT_SIZE {
		return nil, .Generic_Error
	}

	// Update header
	copy(output[0:len(out_header.data)], out_header.data[:])

	// The hint may over-estimate (the directory-derived fallback is a slight over-estimate, and an
	// inflated `origLength` can make it a large one), or the buffer may have outgrown it (leaving
	// up to ~2x excess). Callers tend to retain the buffer, so shrink it if the excess is
	// significant.
	SHRINK_SLACK :: 1024
	if cap(output) > len(output) + len(output) / 16 + SHRINK_SLACK {
		shrink(&output)
	}

	return output, nil
}

// Appends the tables of the font `font_entry` to `out`, and writes their
// entries in `out_header`, whose offset tables hold zeros until then.
//
// `allocator` holds the scratch tables the reconstruction makes.
@(private = "file")
reconstruct_font :: proc(
	woff_data: []u8,
	header: ^Woff_Header,
	tables: ^Table_Directory,
	font_entry: ^Collection_Directory_Entry,
	out_header: ^Header_Data,
	table_metadata: []Maybe(Table_Metadata),
	out: ^[dynamic]u8,
	font_idx: int,
	allocator: runtime.Allocator,
) -> (
	err: Wuff_Err,
) {
	glyf_idx, has_glyf := font_entry.glyf_idx.?
	loca_idx, has_loca := font_entry.loca_idx.?
	hhea_idx, has_hhea := font_entry.hhea_idx.?

	// Check the glyf and loca tables are compatible with each other
	// 'glyf' without 'loca' doesn't make sense
	if has_glyf != has_loca {
		return .Generic_Error
	}
	// Neither can be transformed without the other
	if has_glyf &&
	   table_directory_entry_is_transformed(&tables.tables[glyf_idx]) !=
		   table_directory_entry_is_transformed(&tables.tables[loca_idx]) {
		return .Generic_Error
	}

	is_collection := woff_header_is_collection(header)
	font_checksum := out_header.font_infos[font_idx].header_checksum if is_collection else out_header.checksum

	// Read and store "num_hmetrics" from "hhea" table and then used to reconstruct "hmtx"
	num_hmetrics: Maybe(u16)
	if has_hhea {
		hhea_table := &tables.tables[hhea_idx]
		num_hmetrics = read_num_hmetrics(
			table_directory_entry_data_as_slice(hhea_table, woff_data) or_return,
		) or_return
	}

	// These are read from "glyf" and then used to reconstruct "hmtx"
	num_glyphs: Maybe(u16)
	x_mins: Maybe([dynamic]i16) // Owned.
	defer if m, ok := x_mins.?; ok {
		delete(m)
	}

	// Iterate over the tables for this font.
	// Note: tables within each font (what we are iterating over here) have already been sorted in alphabetical table tag order.
	for table_idx in font_entry.table_indices {
		table := &tables.tables[table_idx]
		// TODO(user) a collection with optimized hmtx that reused glyf/loca
		// would fail. We don't optimize hmtx for collections yet.
		if int(table.woff_offset) + int(table.woff_length) > len(woff_data) {
			return .Generic_Error
		}

		// Check to see if we have already processed and saved metadata for this table.
		// If we have then
		// There are two cases when this occurs:
		//   - When a table is reused between fonts in a collection (and this table has already been processed for an earlier font)
		//   - For the "loca" table. This table gets processed as part of processing "glyf"
		metadata: Table_Metadata
		if computed, already := table_metadata[table_idx].?; already {
			// Tables shouldn't be reused within a single font (they should be reused between different
			// fonts in a collection). So if we encounter a table we have already computed metadata for in the first
			// font unless the table is a "loca" table because we compute metadata for this table when processing the "glyf"
			// table (so for "loca" encountering already-computed metadata doesn't necessarily indicate reuse).
			if font_idx == 0 && table.tag != LOCA {
				return .Generic_Error
			}

			metadata = computed
		} else if !table_directory_entry_is_transformed(table) {
			// Any table which does not need to be transformed
			check_sum_adjustment: u32 = 0
			if table.tag == HEAD {
				if table.woff_length < 12 {
					return .Generic_Error
				}
				checksum_slice := woff_data[(int(table.woff_offset) + 8):(int(table.woff_offset) + 12)]
				check_sum_adjustment = endian.unchecked_get_u32be(checksum_slice)
			}

			table_data := table_directory_entry_data_as_slice(table, woff_data) or_return
			checksum := compute_checksum(table_data) - check_sum_adjustment

			metadata = {
				dst_offset = u32(len(out)),
				dst_length = table.woff_length,
				checksum   = checksum,
			}
			table_metadata[table_idx] = metadata

			append(out, ..table_data)
			resize(out, round4(len(out)))
		} else if table.tag == GLYF {
			// glyf table (also process loca table)

			// We already returned an error if glyf is present but loca isn't
			if !has_loca {
				return .Generic_Error
			}

			// Generate transformed glyf and loca tables
			raw_glyf_table_data := table_directory_entry_data_as_slice(table, woff_data) or_return
			glyf_and_loca_data := transform_glyf_table(raw_glyf_table_data, allocator) or_return
			defer glyf_and_loca_data_destroy(&glyf_and_loca_data)

			// The origLength of the loca table declared in the table directory must exactly
			// match the size of the reconstructed loca table.
			// <https://www.w3.org/TR/WOFF2/#conform-mustRejectLoca>
			// "loca table origLength does not match reconstructed loca size"
			if int(tables.tables[loca_idx].orig_length) != len(glyf_and_loca_data.loca_table) {
				return .Generic_Error
			}

			// Store num_glyphs and x_mins
			num_glyphs = glyf_and_loca_data.num_glyphs
			if previous, ok := x_mins.?; ok {
				delete(previous)
			}
			x_mins = glyf_and_loca_data.x_mins
			glyf_and_loca_data.x_mins = {}

			// Write glyf table
			glyf_dest_offset := len(out)
			append(out, ..glyf_and_loca_data.glyf_table[:])
			resize(out, round4(len(out)))
			glyf_metadata := Table_Metadata {
				checksum   = glyf_and_loca_data.glyf_checksum,
				dst_offset = u32(glyf_dest_offset),
				dst_length = u32(len(glyf_and_loca_data.glyf_table)),
			}
			table_metadata[table_idx] = glyf_metadata

			// Write loca table
			loca_dest_offset := len(out)
			append(out, ..glyf_and_loca_data.loca_table[:])
			resize(out, round4(len(out)))
			loca_metdata := Table_Metadata {
				checksum   = glyf_and_loca_data.loca_checksum,
				dst_offset = u32(loca_dest_offset),
				dst_length = u32(len(glyf_and_loca_data.loca_table)),
			}
			table_metadata[loca_idx] = loca_metdata

			// Return glyf metadata
			metadata = glyf_metadata
		} else if table.tag == LOCA {
			// A "loca" table whose metadata has not already been computed. Only the font's
			// `loca_idx` is processed alongside "glyf" (and "glyf" sorts first), so this is a
			// second "loca" within the same font. Table tags must be unique within a font, so
			// reject.
			return .Generic_Error
		} else if table.tag == HMTX {
			// hmtx table

			// Tables are sorted so all the info we need has been gathered.
			// TODO: better error_handling
			glyph_count, has_num_glyphs := num_glyphs.?
			if !has_num_glyphs {
				return .Generic_Error
			}
			hmetric_count, has_num_hmetrics := num_hmetrics.?
			if !has_num_hmetrics {
				return .Generic_Error
			}
			glyph_x_mins, has_x_mins := x_mins.?
			if !has_x_mins {
				return .Generic_Error
			}

			// Generate reconstructed hmtx table
			raw_hmtx_table_data := table_directory_entry_data_as_slice(table, woff_data) or_return
			hmtx_data := decode_hmtx_table(
				&raw_hmtx_table_data,
				glyph_count,
				hmetric_count,
				glyph_x_mins[:],
				allocator,
			) or_return
			defer hmtx_data_destroy(&hmtx_data)
			hmtx_table := generate_hmtx_table(&hmtx_data, allocator)
			defer delete(hmtx_table)
			checksum := compute_checksum(hmtx_table[:])

			// Write table to output buffer
			dest_offset := len(out)
			append(out, ..hmtx_table[:])
			resize(out, round4(len(out)))
			// Note: like the reference implementation, we record the origLength declared in
			// the WOFF2 table directory (rather than the size of the reconstructed table)
			// in the output table directory entry. The two may legitimately differ.
			hmtx_metadata := Table_Metadata {
				checksum   = checksum,
				dst_offset = u32(dest_offset),
				dst_length = table.orig_length,
			}
			table_metadata[table_idx] = hmtx_metadata

			metadata = hmtx_metadata
		} else {
			return .Generic_Error
		}

		// Update font checksum with the checksum for the table
		font_checksum += metadata.checksum

		// update the table entry with real values. We replaced 0's, so update  checksum.
		header_data_update_table_entry(out_header, font_idx, table.tag, metadata)
		font_checksum += table_metadata_header_checksum_contribution(metadata)

		// The table (as recorded in the output table directory) must not extend past the end
		// of the data written (including padding) so far.
		if u64(metadata.dst_offset) + u64(metadata.dst_length) > u64(len(out)) {
			return .Generic_Error
		}
	}

	// Update 'head' checkSumAdjustment. We already set it to 0 and summed font.
	//
	// The 'head' table is a special case in checksum calculations, as it includes a checksumAdjustment field
	// that is calculated and written after the table’s checksum is calculated and written into the table directory entry,
	// necessarily invalidating that checksum value.
	//
	// When generating font data, to calculate and write the 'head' table checksum and checksumAdjustment field, do the following:
	//
	//   1. Set the checksumAdjustment field to 0.
	//   2. Calculate the checksum for all tables including the 'head' table and enter the value
	//      for each table into the corresponding record in the table directory.
	//   3. Calculate the checksum for the entire font.
	//   4. Subtract that value from 0xB1B0AFBA.
	//   5. Store the result in the 'head' table checksumAdjustment field.
	//
	// <https://learn.microsoft.com/en-us/typography/opentype/spec/otff#calculating-checksums>
	checksum_adjustment := u32(0xB1B0AFBA) - font_checksum
	if head_table_idx, ok := font_entry.head_idx.?; ok {
		// Every table in the font should have metadata at this point
		head_table_metadata, has_metadata := table_metadata[head_table_idx].?
		if !has_metadata {
			return .Generic_Error
		}
		writer := out[int(head_table_metadata.dst_offset) + 8:]
		slice_put_u32(&writer, checksum_adjustment)
	}

	return nil
}

// Get numberOfHMetrics, https://www.microsoft.com/typography/otspec/hhea.htm
@(private = "file")
read_num_hmetrics :: proc(hhea_data: []u8) -> (num_hmetrics: u16, err: Wuff_Err) {
	hhea_data := hhea_data
	if len(hhea_data) < 34 {
		return 0, .Generic_Error
	}
	buf_advance(&hhea_data, 34) // Skip 34 to reach 'hhea' numberOfHMetrics
	return buf_try_get_u16(&hhea_data)
}

@(private = "file")
Header_Data :: struct {
	data:       [dynamic]u8, // Owned.
	checksum:   u32,
	font_infos: [dynamic]WOFF2_Font_Info, // Owned.
}

// Frees `self`'s data and font infos.
@(private = "file")
header_data_destroy :: proc(self: ^Header_Data) {
	delete(self.data)
	for info in self.font_infos {
		delete(info.table_entry_by_tag)
	}
	delete(self.font_infos)
	self^ = {}
}

@(private = "file")
Table_Metadata :: struct {
	checksum:   u32,
	dst_offset: u32,
	dst_length: u32,
}

@(private = "file")
table_metadata_header_checksum_contribution :: proc "contextless" (self: Table_Metadata) -> u32 {
	return self.checksum + self.dst_offset + self.dst_length
}

// Update the table entry with real values.
@(private = "file")
header_data_update_table_entry :: proc(self: ^Header_Data, font_idx: int, tag: Tag, metadata: Table_Metadata) {
	// Write data. Every table of the font has its entry, which
	// `generate_header` made.
	info := &self.font_infos[font_idx]
	table_entry_offset, ok := info.table_entry_by_tag[tag]
	if !ok {
		return
	}

	out := self.data[(table_entry_offset + 4):(table_entry_offset + 16)]
	slice_put_u32(&out, metadata.checksum)
	slice_put_u32(&out, metadata.dst_offset)
	slice_put_u32(&out, metadata.dst_length)

	// Update checksum
	info.header_checksum += table_metadata_header_checksum_contribution(metadata)
}

// First table goes after all the headers, table directory, etc
@(private = "file")
compute_header_size :: proc "contextless" (collection_directory: ^Collection_Directory, is_collection: bool) -> int {
	if is_collection {
		return(
			collection_directory_table_directories_required_size(collection_directory) +
			collection_directory_collection_header_required_size(collection_directory) \
		)
	}
	return collection_directory_table_directories_required_size(collection_directory)
}

// Returns memory from `allocator`; free it with `header_data_destroy`.
@(private = "file")
generate_header :: proc(
	header: ^Woff_Header,
	tables: ^Table_Directory,
	collection_directory: ^Collection_Directory,
	allocator: runtime.Allocator,
) -> Header_Data {
	num_fonts := len(collection_directory.fonts)
	size_of_header := compute_header_size(collection_directory, woff_header_is_collection(header))
	output := make([dynamic]u8, 0, size_of_header, allocator)
	font_infos := make([dynamic]WOFF2_Font_Info, 0, num_fonts, allocator)
	for _ in 0 ..< num_fonts {
		append(&font_infos, WOFF2_Font_Info{table_entry_by_tag = make(map[Tag]int, allocator)})
	}

	checksum: u32 = 0

	// If TTC: write TTC header
	if woff_header_is_collection(header) {
		// TTC header
		buf_put_u32(&output, u32(transmute(u32be)header.flavor)) // TAG TTCTag
		buf_put_u32(&output, collection_directory.version) // FIXED Version
		buf_put_u32(&output, u32(num_fonts)) // ULONG numFonts

		// Write tableDirectoryOffsets
		table_directory_offset := 12 + 4 * u32(num_fonts)
		if collection_directory.version == 0x00020000 {
			table_directory_offset += 12 // the DSIG fields
		}
		for &font in collection_directory.fonts {
			buf_put_u32(&output, table_directory_offset)
			table_directory_offset += u32(collection_directory_entry_table_directory_size(&font))
		}

		// space for DSIG fields for header v2
		if collection_directory.version == 0x00020000 {
			buf_put_u32(&output, 0) // ULONG ulDsigTag
			buf_put_u32(&output, 0) // ULONG ulDsigLength
			buf_put_u32(&output, 0) // ULONG ulDsigOffset
		}

		checksum += compute_checksum(output[:])
	}

	// Write table directory(s)
	// If file is a TTC: one per font. Else for a single font: one in total.
	for &font, i in collection_directory.fonts {
		info := &font_infos[i]
		// write the actual offset table so our header doesn't lie
		start_offset := len(output)
		write_table_directory_header(&output, font.flavor, u16(len(font.table_indices)))

		for table_index in font.table_indices {
			tag := tables.tables[table_index].tag
			info.table_entry_by_tag[tag] = len(output)
			write_empty_offset_table_entry(&output, tag)
		}

		info.header_checksum = compute_checksum(output[start_offset:])
		checksum += info.header_checksum
	}

	return {data = output, font_infos = font_infos, checksum = checksum}
}

// Writes a single Offset Table entry
@(private = "file")
write_empty_offset_table_entry :: proc(output: ^[dynamic]u8, tag: Tag) {
	buf_put_u32(output, u32(transmute(u32be)tag))
	buf_put_u32(output, 0)
	buf_put_u32(output, 0)
	buf_put_u32(output, 0)
}
