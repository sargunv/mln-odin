package mln_engine

// feature: system-fonts
@(require) import "base:runtime"
// feature: system-fonts
@(require) import "core:os"
// feature: system-fonts
@(require) import "core:slice"
// feature: system-fonts
@(require) import "core:strings"
// feature: system-fonts
@(require) import "core:sys/posix"

// feature: system-fonts
@(require) import "mln:support"
// feature: system-fonts
@(require) import font_types "mln:third_party/font_types"
// feature: system-fonts
@(require) import read_fonts "mln:third_party/read_fonts"
// feature: system-fonts
@(require) import mln_wire "mln:wire"

// Where a system font's bytes come from, whether the map can draw a script
// with it, and its bytes, mapped when the font is first chosen.

when FEATURE_SYSTEM_FONTS {
	// A font that the platform found.
	@(private)
	System_Fonts_Source :: union #no_nil {
		System_Fonts_Source_File,
		// A font that CoreText holds.
		Font,
	}

	// Face `index` of the font file at `path`, with any variation coordinates
	// the platform configured for it (`variations`).
	@(private)
	System_Fonts_Source_File :: struct {
		path:       string, // Owned.
		index:      u32,
		variations: [dynamic]Variation, // Owned.
		allocator:  runtime.Allocator, // what `path` is from
	}

	// Returns memory from `allocator`; free it with
	// `system_fonts_source_destroy`.
	@(private, require_results)
	system_fonts_source_clone :: proc(
		self: ^System_Fonts_Source,
		allocator := context.allocator,
	) -> System_Fonts_Source {
		switch &source in self {
		case System_Fonts_Source_File:
			return System_Fonts_Source_File {
				path = strings.clone(source.path, allocator),
				index = source.index,
				variations = slice.clone_to_dynamic(source.variations[:], allocator),
				allocator = allocator,
			}
		case Font:
			return font_clone(&source, allocator)
		}
		return {}
	}

	// Frees the variant's memory.
	@(private)
	system_fonts_source_destroy :: proc(self: ^System_Fonts_Source) {
		switch &source in self {
		case System_Fonts_Source_File:
			delete(source.path, source.allocator)
			delete(source.variations)
		case Font:
			font_destroy(&source)
		}
		self^ = {}
	}

	// CoreText fonts are compared by `font_equal`.
	@(private, require_results)
	system_fonts_source_equal :: proc(a, b: ^System_Fonts_Source) -> bool {
		switch &source in a {
		case System_Fonts_Source_File:
			other := (&b.(System_Fonts_Source_File)) or_return
			return(
				source.path == other.path &&
				source.index == other.index &&
				slice.equal(source.variations[:], other.variations[:]) \
			)
		case Font:
			other := (&b.(Font)) or_return
			return font_equal(&source, other)
		}
		return false
	}

	// Face `index` of the font file at `path`, without platform variation
	// coordinates. Copies `path` into `allocator`; free the result with
	// `system_fonts_source_destroy`.
	@(private, require_results)
	system_fonts_source_file :: proc(path: string, index: u32, allocator := context.allocator) -> System_Fonts_Source {
		return System_Fonts_Source_File {
			path = strings.clone(path, allocator),
			index = index,
			variations = make([dynamic]Variation, allocator),
			allocator = allocator,
		}
	}

	// `self` with `variations` from the platform's font configuration. Takes
	// ownership of `self` and `variations`.
	@(private, require_results)
	system_fonts_source_with_variations :: proc(
		self: System_Fonts_Source,
		variations: [dynamic]Variation,
	) -> System_Fonts_Source {
		self := self
		switch &source in self {
		case System_Fonts_Source_File:
			delete(source.variations)
			source.variations = variations
		case Font:
			delete(variations)
		}
		return self
	}

	// A url that names the font, unique to it. Returns memory from `allocator`.
	@(private, require_results)
	system_fonts_source_url :: proc(self: ^System_Fonts_Source, allocator := context.allocator) -> string {
		url := strings.builder_make(allocator)
		switch &source in self {
		case System_Fonts_Source_File:
			strings.write_string(&url, "file://")
			strings.write_string(&url, source.path)
			for variation, i in source.variations {
				strings.write_byte(&url, '?' if i == 0 else '&')
				font_types.tag_format(&url, font_types.Tag(variation.tag))
				strings.write_byte(&url, '=')
				support.write_rust_display_f32(&url, variation.value)
			}
			if source.index != 0 {
				strings.write_byte(&url, '#')
				strings.write_uint(&url, uint(source.index))
			}
		case Font:
			strings.write_string(&url, "font://")
			strings.write_string(&url, source.name)
		}
		return strings.to_string(url)
	}

	// The font's tables `tags`, those it has; `ok` is false for a file that can't be
	// read. Returns memory from `allocator`; free it with `sfnt_tables_destroy`.
	@(private, require_results)
	system_fonts_source_tables :: proc(
		self: ^System_Fonts_Source,
		tags: [][4]u8,
		allocator := context.allocator,
	) -> (
		sfnt_tables: [dynamic]Sfnt_Table,
		ok: bool,
	) {
		switch &source in self {
		case System_Fonts_Source_File:
			tables, err := read_tables(source.path, source.index, tags, allocator)
			return tables, err == nil
		case Font:
			return font_tables(&source, tags, allocator), true
		}
		return
	}

	// The family name in `tables`' `name` table: the typographic family, where
	// the font has one, else the family. Returns memory from `allocator`.
	@(private, require_results)
	family_name :: proc(tables: []Sfnt_Table, allocator := context.allocator) -> (family: string, ok: bool) {
		name := read_name_table(tables) or_return
		family, ok = name_string(&name, font_types.NAME_ID_TYPOGRAPHIC_FAMILY_NAME, allocator)
		if ok {
			return family, true
		}
		return name_string(&name, font_types.NAME_ID_FAMILY_NAME, allocator)
	}

	// The `name` table in `tables`, which it borrows; `ok` is false without one
	// that reads.
	@(private, require_results)
	read_name_table :: proc(tables: []Sfnt_Table) -> (name: read_fonts.Name, ok: bool) {
		for table in tables {
			if table.tag == {'n', 'a', 'm', 'e'} {
				err: read_fonts.Read_Error
				name, err = read_fonts.font_read_read(read_fonts.Name, read_fonts.Font_Data{table.bytes[:]})
				return name, err == nil
			}
		}
		return
	}

	// The first string of `id` in `name` that decodes. Returns memory from
	// `allocator`.
	@(private, require_results)
	name_string :: proc(
		name: ^read_fonts.Name,
		id: font_types.Name_Id,
		allocator := context.allocator,
	) -> (
		value: string,
		ok: bool,
	) {
		for record in read_fonts.name_name_record(name) {
			if read_fonts.name_record_name_id(record) != id {
				continue
			}
			text := read_fonts.name_record_string(record, read_fonts.name_string_data(name)) or_continue
			b := strings.builder_make(allocator)
			read_fonts.name_string_format(&b, text)
			return strings.to_string(b), true
		}
		return
	}

	// A read-only mapping of a whole file, which a `Font_Data` and a font read
	// as a strong `^read_fonts.Blob_Owner` (`&mmap.blob_owner`). The last
	// reference unmaps it. Crosses threads.
	@(private = "file")
	Mmap :: struct {
		using arc:  support.Arc,
		blob_owner: read_fonts.Blob_Owner,
		bytes:      []u8, // Owned: the mapping.
	}

	@(private = "file", rodata)
	mmap_vtable := read_fonts.Blob_Owner_VTable {
		bytes = mmap_bytes,
	}

	// The mapping's bytes, for `mmap_vtable`.
	@(private = "file")
	mmap_bytes :: proc(self: ^read_fonts.Blob_Owner) -> []u8 {
		return container_of(self, Mmap, "blob_owner").bytes
	}

	// Unmaps the file.
	@(private = "file")
	mmap_destroy :: proc(self: ^Mmap) {
		// An empty file is mapped as one byte (`map_`).
		posix.munmap(raw_data(self.bytes), uint(max(len(self.bytes), 1)))
	}

	// The font files of the chosen fonts, each shared by the faces that use it.
	// Make one with `files_default`.
	@(private)
	Files :: struct {
		// Each file mapped, by its path, or nil where it couldn't be.
		files:     map[string]^Mmap, // Owned keys; each value Strong.
		// The font file made of each CoreText font's tables, by the name of the
		// font, which is all that `font_equal` compares.
		fonts:     map[string]^mln_wire.Shared_Bytes, // Owned keys; each value Strong.
		allocator: runtime.Allocator,
	}

	// No files. Returns memory from `allocator`; free it with `files_destroy`.
	@(private, require_results)
	files_default :: proc(allocator := context.allocator) -> Files {
		return {
			files = make(map[string]^Mmap, allocator),
			fonts = make(map[string]^mln_wire.Shared_Bytes, allocator),
			allocator = allocator,
		}
	}

	// Releases every file.
	@(private)
	files_destroy :: proc(self: ^Files) {
		for path, file in self.files {
			delete(path, self.allocator)
			support.arc_release(file)
		}
		delete(self.files)
		for name, file in self.fonts {
			delete(name, self.allocator)
			support.arc_release(file)
		}
		delete(self.fonts)
		self^ = {}
	}

	// The bytes of `source`'s font: its file, memory-mapped, or a file of a
	// CoreText font's tables, with CoreText drawing the outlines that the
	// map doesn't read. `ok` is false for a file that can't be mapped, which logs
	// a warning once. Returns memory from `allocator`; free it with
	// `font_data_destroy`. The bytes outlive `self`.
	@(private, require_results)
	files_data :: proc(
		self: ^Files,
		source: ^System_Fonts_Source,
		allocator := context.allocator,
	) -> (
		data: Font_Data,
		ok: bool,
	) {
		switch &source_ in source {
		case System_Fonts_Source_File:
			file, found := self.files[source_.path]
			if !found {
				file = map_(source_.path, self.allocator)
				self.files[strings.clone(source_.path, self.allocator)] = file
			}
			if file == nil {
				return
			}
			data = font_data_make(read_fonts.blob_owner_retain(&file.blob_owner))
			data = font_data_with_face_index(data, source_.index)
			return font_data_with_variations(data, slice.clone_to_dynamic(source_.variations[:], allocator)), true
		case Font:
			file, found := self.fonts[source_.name]
			if !found {
				file = mln_wire.shared_bytes_create(font_file(&source_, self.allocator), self.allocator)
				self.fonts[strings.clone(source_.name, self.allocator)] = file
			}
			data = font_data_from_shared_bytes(support.arc_clone(file), allocator)
			when ODIN_OS == .Darwin {
				if font_has_core_text_outlines(&source_) {
					data = font_data_with_core_text_outlines(data, font_clone(&source_, allocator))
				}
			}
			return data, true
		}
		return
	}

	// The file at `path`, memory-mapped: a new strong reference, nil when it
	// can't be, which logs a warning. A map reads only the pages it draws
	// from: a CJK font is tens of megabytes, and a map's labels use a few
	// thousand of its glyphs.
	//
	// The mapping is read-only, and system font files aren't changed in place:
	// an update replaces a font by renaming a new file over it, which leaves
	// the mapped file as it was.
	@(private = "file", require_results)
	map_ :: proc(path: string, allocator := context.allocator) -> ^Mmap {
		// Logs `message` with the path and the error's text.
		warn_file :: proc(message, path: string, err: os.Error) {
			text := strings.builder_make(context.temp_allocator)
			support.write_rust_io_error(&text, err)
			support.log_event(.Warn, LOG_TARGET_GLYPH, message, {"path", path}, {"error", strings.to_string(text)})
		}
		file, open_err := os.open(path)
		if open_err != nil {
			warn_file("Couldn't open a font file", path, open_err)
			return nil
		}
		defer os.close(file)
		size, size_err := os.file_size(file)
		if size_err != nil {
			warn_file("Couldn't map a font file", path, size_err)
			return nil
		}
		// `mmap` maps no empty range, so an empty file takes one byte, which nothing
		// reads.
		address := posix.mmap(nil, uint(max(size, 1)), {.READ}, {.SHARED}, posix.FD(os.fd(file)))
		if address == posix.MAP_FAILED {
			warn_file("Couldn't map a font file", path, os.Platform_Error(posix.errno()))
			return nil
		}
		self := support.arc_create(Mmap{bytes = ([^]u8)(address)[:size]}, mmap_destroy, allocator)
		self.blob_owner = {
			owner  = &self.arc,
			vtable = &mmap_vtable,
		}
		return self
	}
}
