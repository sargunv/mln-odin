#+test
#+private file
package mln_engine

@(require) import "core:encoding/endian" // feature: system-fonts
@(require) import "core:io" // feature: system-fonts
@(require) import "core:os" // feature: system-fonts
@(require) import "core:slice" // feature: system-fonts
@(require) import "core:testing" // feature: system-fonts

@(require) import "mln:support" // feature: system-fonts
@(require) import "mln:support/testkit" // feature: system-fonts
@(require) import read_fonts "mln:third_party/read_fonts" // feature: system-fonts
@(require) import skrifa "mln:third_party/skrifa" // feature: system-fonts

when FEATURE_SYSTEM_FONTS {
	// The tables `tags` of every face in the font file or collection at `path`,
	// read in one pass over the file. Free the result with `faces_destroy`.
	read_collection_tables :: proc(
		path: string,
		tags: [][4]u8,
	) -> (
		faces: [dynamic][dynamic]Sfnt_Table,
		err: os.Error,
	) {
		file := os.open(path) or_return
		defer os.close(file)
		header: [12]u8
		read_exact(file, header[:]) or_return
		if string(header[:4]) != "ttcf" {
			tables := read_face_tables(file, 0, header, tags) or_return
			append(&faces, tables)
			return faces, nil
		}
		count := int(be32(header[8:]))
		// Cap absurd collection counts from malformed headers.
		offset_bytes := make([]u8, 4 * min(count, 4096), context.temp_allocator)
		read_exact(file, offset_bytes) or_return
		faces = make([dynamic][dynamic]Sfnt_Table, 0, len(offset_bytes) / 4)
		for i in 0 ..< len(offset_bytes) / 4 {
			tables, face_err := read_collection_face(file, u64(be32(offset_bytes[4 * i:])), tags)
			if face_err != nil {
				faces_destroy(&faces)
				return {}, face_err
			}
			append(&faces, tables)
		}
		return faces, nil
	}

	// The tables of the face whose offset table starts at `directory`.
	read_collection_face :: proc(
		file: ^os.File,
		directory: u64,
		tags: [][4]u8,
	) -> (
		tables: [dynamic]Sfnt_Table,
		err: os.Error,
	) {
		os.seek(file, i64(directory), .Start) or_return
		face_header: [12]u8
		read_exact(file, face_header[:]) or_return
		return read_face_tables(file, directory, face_header, tags)
	}

	// Fills `buf` from `file`; `.Unexpected_EOF` if the file ends before.
	read_exact :: proc(file: ^os.File, buf: []u8) -> os.Error {
		n, err := os.read_full(file, buf)
		if err == .EOF || err == nil && n < len(buf) {
			return io.Error.Unexpected_EOF
		}
		return err
	}

	// Frees the tables of every face.
	faces_destroy :: proc(faces: ^[dynamic][dynamic]Sfnt_Table) {
		support.destroy_all(faces[:], sfnt_tables_destroy)
		delete(faces^)
		faces^ = {}
	}

	push_u16 :: proc(out: ^[dynamic]u8, value: u16) {
		bytes_: [2]u8
		endian.unchecked_put_u16be(bytes_[:], value)
		append(out, ..bytes_[:])
	}

	push_u32 :: proc(out: ^[dynamic]u8, value: u32) {
		bytes_: [4]u8
		endian.unchecked_put_u32be(bytes_[:], value)
		append(out, ..bytes_[:])
	}

	// A font with a `cmap` that maps 'A' to glyph 1, and an `OS/2` of the
	// given weight.
	font :: proc(weight: u16) -> [dynamic]u8 {
		tables := make([dynamic]Sfnt_Table)
		append(&tables, Sfnt_Table{{'c', 'm', 'a', 'p'}, cmap_a()}, Sfnt_Table{{'O', 'S', '/', '2'}, os2(weight)})
		return sfnt_build(tables)
	}

	// A format 4 `cmap` that maps U+0041 to glyph 1.
	cmap_a :: proc() -> [dynamic]u8 {
		table := make([dynamic]u8)
		// version, numTables, then a Windows Unicode BMP record at offset 12.
		for word in ([]u16{0, 1, 3, 1}) {
			push_u16(&table, word)
		}
		push_u32(&table, 12)
		// Format 4 with segments [0x41, 0x41] (delta 1 - 0x41) and the end
		// segment.
		one := u16(1)
		words := [16]u16 {
			4,
			32,
			0,
			4,
			4,
			1,
			0,
			0x41,
			0xFFFF,
			0,
			0x41,
			0xFFFF,
			one - 0x41, /* wrapping */
			1,
			0,
			0,
		}
		for word in words {
			push_u16(&table, word)
		}
		return table
	}

	os2 :: proc(weight: u16) -> [dynamic]u8 {
		table := make([dynamic]u8, 78)
		endian.unchecked_put_u16be(table[4:6], weight)
		return table
	}

	// A collection of `fonts`, sharing nothing.
	collection :: proc(fonts: [][dynamic]u8) -> []u8 {
		out := make([dynamic]u8)
		append(&out, "ttcf")
		append(&out, 0, 1, 0, 0)
		push_u32(&out, u32(len(fonts)))
		offset := 12 + 4 * len(fonts)
		offsets := make([dynamic]int, context.temp_allocator)
		for font in fonts {
			append(&offsets, offset)
			offset += len(font)
		}
		for start in offsets {
			push_u32(&out, u32(start))
		}
		// Each font's table offsets are from the start of its own file,
		// so move them by its place in the collection.
		for source, i in fonts {
			base := offsets[i]
			font := slice.clone(source[:], context.temp_allocator)
			count := int(endian.unchecked_get_u16be(font[4:6]))
			for record in 0 ..< count {
				at := 12 + 16 * record + 8
				moved := be32(font[at:]) + u32(base)
				endian.unchecked_put_u32be(font[at:at + 4], moved)
			}
			append(&out, ..font)
		}
		return out[:]
	}

	weight :: proc(data: []u8) -> (class: u16, err: read_fonts.Read_Error) {
		font := read_fonts.font_ref_make(data) or_return
		table := read_fonts.table_provider_os2(&font) or_return
		return read_fonts.os2_us_weight_class(&table), nil
	}

	// Whether the tables are the same, in the same order.
	tables_equal :: proc(a, b: []Sfnt_Table) -> bool {
		if len(a) != len(b) {
			return false
		}
		for table, i in a {
			if table.tag != b[i].tag || !slice.equal(table.bytes[:], b[i].bytes[:]) {
				return false
			}
		}
		return true
	}

	// Expects that `tables` are the one table `bytes_` tagged `tag`. Takes
	// ownership of `bytes_`.
	expect_table :: proc(
		t: ^testing.T,
		tables: []Sfnt_Table,
		tag: [4]u8,
		bytes_: [dynamic]u8,
		loc := #caller_location,
	) {
		defer delete(bytes_)
		want := [1]Sfnt_Table{{tag, bytes_}}
		testing.expectf(t, tables_equal(tables, want[:]), "%v != %v", tables, want, loc = loc)
	}

	@(test)
	text__system_fonts__sfnt__tests__a_built_font_reads_back :: proc(t: ^testing.T) {
		testkit.begin(t)
		data := font(400)
		defer delete(data)
		font, font_err := read_fonts.font_ref_make(data[:])
		if !testing.expect(t, font_err == nil, "a font") do return
		charmap := skrifa.font_ref_charmap(&font)
		glyph, mapped := skrifa.charmap_map(&charmap, u32('A'))
		testing.expect(t, mapped && u32(glyph) == 1)
		class, err := weight(data[:])
		testing.expect(t, err == nil)
		testing.expect_value(t, class, 400)
		testing.expect(t, slice.equal(data[:4], []u8{0, 1, 0, 0}))
	}

	@(test)
	text__system_fonts__sfnt__tests__tables_read_from_a_file_face :: proc(t: ^testing.T) {
		testkit.begin(t)
		dir := testkit.temp_dir(t)
		OS2 :: [4]u8{'O', 'S', '/', '2'}
		CMAP :: [4]u8{'c', 'm', 'a', 'p'}
		FVAR :: [4]u8{'f', 'v', 'a', 'r'}
		{
			path := support.path_join(dir, "fonts.ttc", context.temp_allocator)
			fonts := [2][dynamic]u8{font(100), font(400)}
			defer for font in fonts {
				delete(font)
			}
			file := collection(fonts[:])
			defer delete(file, context.allocator)
			if !testing.expect(t, os.write_entire_file(path, file) == nil) do return
			tables, err := read_tables(path, 1, {OS2})
			defer sfnt_tables_destroy(&tables)
			if !testing.expectf(t, err == nil, "%v", err) do return
			testing.expect_value(t, len(tables), 1)
			want := os2(400)
			defer delete(want)
			testing.expect(t, slice.equal(tables[0].bytes[:], want[:]))
			none, none_err := read_tables(path, 2, {OS2})
			defer sfnt_tables_destroy(&none)
			testing.expect(t, none_err != nil)

			all, all_err := read_collection_tables(path, {OS2})
			defer faces_destroy(&all)
			if !testing.expectf(t, all_err == nil, "%v", all_err) do return
			if !testing.expect_value(t, len(all), 2) do return
			expect_table(t, all[0][:], OS2, os2(100))
			expect_table(t, all[1][:], OS2, os2(400))
		}

		path := support.path_join(dir, "font.ttf", context.temp_allocator)
		file := font(400)
		defer delete(file)
		if !testing.expect(t, os.write_entire_file(path, file[:]) == nil) do return
		tables, err := read_tables(path, 0, {CMAP, FVAR})
		defer sfnt_tables_destroy(&tables)
		testing.expectf(t, err == nil, "%v", err)
		expect_table(t, tables[:], CMAP, cmap_a())
		all, all_err := read_collection_tables(path, {CMAP})
		defer faces_destroy(&all)
		testing.expectf(t, all_err == nil, "%v", all_err)
		if !testing.expect_value(t, len(all), 1) do return
		expect_table(t, all[0][:], CMAP, cmap_a())
	}

	// The oracle's bytes for tables out of order whose lengths aren't multiples
	// of four, for no tables, and for `CFF2` outlines.
	@(test)
	port__text__system_fonts__sfnt__a_font_is_built_as_in_rust :: proc(t: ^testing.T) {
		testkit.begin(t)
		table :: proc(tag: string, length: int) -> Sfnt_Table {
			result := Sfnt_Table {
				bytes = make([dynamic]u8, length),
			}
			copy(result.tag[:], tag)
			for &byte_, i in result.bytes {
				byte_ = u8((i * 37 + 201) & 0xff)
			}
			return result
		}
		tables := make([dynamic]Sfnt_Table)
		append(&tables, table("name", 5), table("CFF ", 1), table("OS/2", 8), table("cmap", 7), table("head", 0))
		built := sfnt_build(tables)
		defer delete(built)
		testing.expect_value(t, len(built), 120)
		hash_ := u64(0xcbf2_9ce4_8422_2325) // FNV-1a
		for byte_ in built {
			hash_ = (hash_ ~ u64(byte_)) * 0x0100_0000_01b3
		}
		testing.expect_value(t, hash_, 0xdf7e702e5cfa3358)

		empty := sfnt_build(make([dynamic]Sfnt_Table))
		defer delete(empty)
		testing.expect(t, slice.equal(empty[:], []u8{0, 1, 0, 0, 0, 0, 0, 0x10, 0, 0, 0, 0}))

		outlines := make([dynamic]Sfnt_Table)
		append(&outlines, table("CFF2", 2))
		cff2 := sfnt_build(outlines)
		defer delete(cff2)
			//odinfmt: disable
		expected := []u8 {
			'O', 'T', 'T', 'O', 0, 1, 0, 0x10, 0, 0, 0, 0,
			'C', 'F', 'F', '2', 0xc9, 0xee, 0, 0, 0, 0, 0, 0x1c, 0, 0, 0, 2,
			0xc9, 0xee, 0, 0,
		}
		//odinfmt: enable
		testing.expect(t, slice.equal(cff2[:], expected))
	}

	// What a file that isn't what it says answers.
	@(test)
	port__text__system_fonts__sfnt__a_broken_file_has_no_tables :: proc(t: ^testing.T) {
		testkit.begin(t)
		dir := testkit.temp_dir(t)
		path := support.path_join(dir, "font.ttf", context.temp_allocator)
		read :: proc(t: ^testing.T, path: string, bytes_: []u8, index: u32) -> os.Error {
			if !testing.expect(t, os.write_entire_file(path, bytes_) == nil) do return nil
			tables, err := read_tables(path, index, {{'c', 'm', 'a', 'p'}})
			sfnt_tables_destroy(&tables)
			return err
		}
		tables := make([dynamic]Sfnt_Table)
		append(&tables, Sfnt_Table{{'c', 'm', 'a', 'p'}, make([dynamic]u8, 8)})
		font := sfnt_build(tables)
		defer delete(font)
		testing.expect_value(t, read(t, path, font[:], 0), nil)
		testing.expect_value(t, read(t, path, font[:], 1), os.General_Error.Not_Exist)
		testing.expect_value(t, read(t, path, font[:11], 0), io.Error.Unexpected_EOF)
		testing.expect_value(t, read(t, path, font[:20], 0), io.Error.Unexpected_EOF)
		testing.expect_value(t, read(t, path, font[:len(font) - 1], 0), io.Error.Unexpected_EOF)
		// A table of 2^24 bytes is read, if they are there, and no larger one.
		font[24], font[27] = 1, 0
		testing.expect_value(t, read(t, path, font[:], 0), io.Error.Unexpected_EOF)
		font[27] = 1
		testing.expect_value(t, read(t, path, font[:], 0), os.General_Error.Invalid_File)
	}
}
