package mln_engine

// feature: system-fonts
@(require) import "base:intrinsics"
// feature: system-fonts
@(require) import "base:runtime"
// feature: system-fonts
@(require) import "core:encoding/endian"
// feature: system-fonts
@(require) import "core:io"
// feature: system-fonts
@(require) import "core:slice"

// feature: system-fonts
@(require) import "mln:support"
// feature: system-fonts
@(require) import "mln:sys/platform"

// The tables of a font file's face, and font files made of tables.
//
// A read fails with `.Not_Exist` for a face the file lacks, `.Invalid_File` for
// a table too large and `.Unexpected_EOF` past the file's end.

when FEATURE_SYSTEM_FONTS {
	// A table's tag and its bytes.
	@(private)
	Sfnt_Table :: struct {
		tag:   [4]u8,
		bytes: [dynamic]u8, // Owned.
	}

	// Frees each table's bytes and the list.
	@(private)
	sfnt_tables_destroy :: proc(tables: ^[dynamic]Sfnt_Table) {
		for table in tables {
			delete(table.bytes)
		}
		delete(tables^)
		tables^ = {}
	}

	// The largest table that `read_tables` reads, well above the `cmap` of a
	// CJK font.
	@(private = "file")
	MAX_TABLE_LEN :: u32(1 << 24)

	when ODIN_TEST || ODIN_OS == .Darwin {
		// A font file with `tables`, in tag order, as the sfnt format requires.
		// Takes ownership of `tables`. Returns memory from `allocator`; free it
		// with `delete`.
		@(private, require_results)
		sfnt_build :: proc(tables: [dynamic]Sfnt_Table, allocator := context.allocator) -> [dynamic]u8 {
			tables := tables
			defer sfnt_tables_destroy(&tables)
			slice.sort_by(tables[:], proc(a, b: Sfnt_Table) -> bool {
				return tag_value(a.tag) < tag_value(b.tag)
			})
			count := u16(len(tables))
			cff := false
			for table in tables {
				cff ||= table.tag == {'C', 'F', 'F', ' '} || table.tag == {'C', 'F', 'F', '2'}
			}
			// searchRange, entrySelector and rangeShift: the largest power of two
			// at most `count`, for a binary search of the records.
			entry_selector := u16(0) if count == 0 else 15 - intrinsics.count_leading_zeros(count)
			search_range := (u16(1) << entry_selector) * 16
			header_len := 12 + 16 * len(tables)
			data_len := 0
			for table in tables {
				data_len += support.next_multiple_of(len(table.bytes), 4)
			}

			out := make([dynamic]u8, 0, header_len + data_len, allocator)
			version := [4]u8{'O', 'T', 'T', 'O'} if cff else [4]u8{0, 1, 0, 0}
			append(&out, ..version[:])
			push_u16(&out, count)
			push_u16(&out, search_range)
			push_u16(&out, entry_selector)
			push_u16(&out, intrinsics.saturating_sub(count * 16, search_range))
			offset := header_len
			for table in tables {
				tag := table.tag
				append(&out, ..tag[:])
				push_u32(&out, checksum(table.bytes[:]))
				push_u32(&out, u32(offset))
				push_u32(&out, u32(len(table.bytes)))
				offset += support.next_multiple_of(len(table.bytes), 4)
			}
			for table in tables {
				append(&out, ..table.bytes[:])
				resize(&out, support.next_multiple_of(len(out), 4))
			}
			return out
		}

		// The big-endian value of four bytes: tags in this order are in the
		// order of their bytes.
		@(private = "file", require_results)
		tag_value :: proc(bytes_: [4]u8) -> u32 {
			return u32(transmute(u32be)bytes_)
		}

		@(private = "file")
		push_u16 :: proc(out: ^[dynamic]u8, value: u16) {
			bytes_ := transmute([2]u8)u16be(value)
			append(out, ..bytes_[:])
		}

		@(private = "file")
		push_u32 :: proc(out: ^[dynamic]u8, value: u32) {
			bytes_ := transmute([4]u8)u32be(value)
			append(out, ..bytes_[:])
		}

		// The sum of a table's big-endian 32-bit words, its last zero-padded.
		@(private = "file", require_results)
		checksum :: proc(data: []u8) -> u32 {
			sum := u32(0)
			for at := 0; at < len(data); at += 4 {
				word: [4]u8
				copy(word[:], data[at:])
				sum += tag_value(word)
			}
			return sum
		}
	}

	// The tables `tags` of face `index` of the font file at `path`, which it
	// reads without the rest of the file. A tag the face lacks is left out.
	// Returns memory from `allocator`; free it with `sfnt_tables_destroy`.
	@(private, require_results)
	read_tables :: proc(
		path: string,
		index: u32,
		tags: [][4]u8,
		allocator := context.allocator,
	) -> (
		tables: [dynamic]Sfnt_Table,
		err: platform.Error,
	) {
		file := platform.file_open(path) or_return
		defer platform.file_close(file)
		header: [12]u8
		read_exact(file, header[:]) or_return
		directory := u64(0)
		if string(header[:4]) == "ttcf" {
			if index >= be32(header[8:]) {
				return {}, .Not_Exist // no such face in the collection
			}
			offset: [4]u8
			platform.file_seek(file, 12 + 4 * i64(index), .Start) or_return
			read_exact(file, offset[:]) or_return
			directory = u64(be32(offset[:]))
			platform.file_seek(file, i64(directory), .Start) or_return
			read_exact(file, header[:]) or_return
		} else if index != 0 {
			return {}, .Not_Exist // not a collection
		}
		return read_face_tables(file, directory, header, tags, allocator)
	}

	// Reads the tables `tags` of a single sfnt face whose 12-byte offset table
	// (`header`) starts at `directory` in `file`. Returns memory from
	// `allocator`; free it with `sfnt_tables_destroy`.
	@(private, require_results)
	read_face_tables :: proc(
		file: ^platform.File,
		directory: u64,
		header: [12]u8,
		tags: [][4]u8,
		allocator := context.allocator,
	) -> (
		tables: [dynamic]Sfnt_Table,
		err: platform.Error,
	) {
		count := int(header[4]) << 8 | int(header[5])
		records := make([]u8, 16 * count, context.temp_allocator)
		platform.file_seek(file, i64(directory + 12), .Start) or_return
		read_exact(file, records) or_return

		found := make([dynamic]Sfnt_Table, allocator)
		defer if err != nil {
			sfnt_tables_destroy(&found)
		}
		for i in 0 ..< count {
			record := records[16 * i:][:16]
			tag := [4]u8{record[0], record[1], record[2], record[3]}
			if !slice.contains(tags, tag) {
				continue
			}
			data := read_table(file, be32(record[8:]), be32(record[12:]), allocator) or_return
			append(&found, Sfnt_Table{tag, data})
		}
		return found, nil
	}

	// The loop body of `read_face_tables`: the `len_` bytes at `offset` of
	// `file`. Returns memory from `allocator`; free it with `delete`.
	@(private = "file", require_results)
	read_table :: proc(
		file: ^platform.File,
		offset, len_: u32,
		allocator: runtime.Allocator,
	) -> (
		data: [dynamic]u8,
		err: platform.Error,
	) {
		if len_ > MAX_TABLE_LEN {
			return {}, .Invalid_File // table too large
		}
		platform.file_seek(file, i64(offset), .Start) or_return
		table := make([dynamic]u8, int(len_), allocator)
		defer if err != nil {
			delete(table)
		}
		read_exact(file, table[:]) or_return
		return table, nil
	}

	// Fills `buf` from `file`; `.Unexpected_EOF` if the file ends before.
	@(private = "file")
	read_exact :: proc(file: ^platform.File, buf: []u8) -> platform.Error {
		n, err := platform.file_read_full(file, buf)
		if err == .EOF || err == nil && n < len(buf) {
			return io.Error.Unexpected_EOF
		}
		return err
	}

	// The big-endian number at the start of `bytes_`, which has at least four
	// bytes.
	@(private, require_results)
	be32 :: proc(bytes_: []u8) -> u32 {
		return endian.unchecked_get_u32be(bytes_)
	}
}
