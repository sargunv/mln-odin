package mln_third_party_wuff

import "core:slice"

// Decompress a WOFF1 file using a zlib decompressor passed by the caller
//
// `decompress_z` is called once per compressed table with the table's zlib
// stream and its uncompressed length. Returns memory from `allocator`; free it
// with `delete`. Nothing is returned on error.
decompress_woff1_with_custom_z :: proc(
	raw_woff_data: []u8,
	decompress_z: Decompress_Proc,
	allocator := context.allocator,
) -> (
	out: [dynamic]u8,
	err: Wuff_Err,
) {
	// The parsers advance `input` past what they have read; `raw_woff_data`
	// stays the full data of the WOFF.
	input := raw_woff_data

	// Parse header and table directory
	header := woff_header_parse(&input) or_return
	if header.woff_version != .Woff1 {
		return nil, .Generic_Error
	}
	table_directory := table_directory_parse_woff1(&input, int(header.num_tables), allocator) or_return
	defer table_directory_destroy(&table_directory)

	slice.sort_by(table_directory.tables[:], proc(a, b: Table_Directory_Entry) -> bool {
		return tag_cmp(a.tag, b.tag) == .Less
	})

	// Create output buffer
	output := make([dynamic]u8, 0, 0, allocator)
	defer if err != nil {
		delete(output)
	}
	checksum: u32 = 0

	// Write table directory header
	write_table_directory_header(&output, header.flavor, u16(len(table_directory.tables)))
	checksum += compute_checksum(output[:])

	// Reserve space for the rest of the table directory
	table_directory_size := len(table_directory.tables) * 16
	table_directory_start := len(output)
	resize(&output, len(output) + table_directory_size)

	// Sort tables by offset, while keeping track of their order by tag
	// Table directory entries are stored in tag order
	// Tables themselves are stored in woff_offset order
	Table_With_Tag_Idx :: struct {
		table:     ^Table_Directory_Entry, // Borrowed: valid until `table_directory` is destroyed.
		tag_index: int,
	}
	tables_by_offset := make([dynamic]Table_With_Tag_Idx, 0, len(table_directory.tables), allocator)
	defer delete(tables_by_offset)
	for &table, tag_index in table_directory.tables {
		append(&tables_by_offset, Table_With_Tag_Idx{table = &table, tag_index = tag_index})
	}
	slice.sort_by(tables_by_offset[:], proc(a, b: Table_With_Tag_Idx) -> bool {
		return a.table.woff_offset < b.table.woff_offset
	})

	for entry in tables_by_offset {
		table, tag_index := entry.table, entry.tag_index
		table_offset := len(output)
		table_end := table_offset + int(table.orig_length)

		// Write table directory entry for table
		dir_entry_start := table_directory_start + (tag_index * 16)
		dir_entry_end := dir_entry_start + 16
		dir_entry_writer := output[dir_entry_start:dir_entry_end]
		slice_put_u32(&dir_entry_writer, u32(transmute(u32be)table.tag))
		slice_put_u32(&dir_entry_writer, table.orig_checksum)
		slice_put_u32(&dir_entry_writer, u32(table_offset))
		slice_put_u32(&dir_entry_writer, table.orig_length)

		// Write table data
		is_compressed := table.woff_length < table.orig_length
		if is_compressed {
			compressed_data := table_directory_entry_data_as_slice(table, raw_woff_data) or_return
			decompressed_data, ok := decompress_z(compressed_data, int(table.orig_length), allocator)
			defer delete(decompressed_data)
			if !ok || len(decompressed_data) != int(table.orig_length) {
				return nil, .Generic_Error
			}
			append(&output, ..decompressed_data[:])
		} else {
			append(&output, ..(table_directory_entry_data_as_slice(table, raw_woff_data) or_return))
		}

		// Pad output to 4 bytes
		resize(&output, round4(len(output)))

		// Update checksum
		checksum += compute_checksum(output[dir_entry_start:dir_entry_end])
		checksum += compute_checksum(output[table_offset:table_end])
	}

	// TODO: Checksum adjustment

	return output, nil
}
