#+test
package mln_engine

// feature: system-fonts
@(require) import "base:runtime"
// feature: system-fonts
@(require) import "core:encoding/endian"
// feature: system-fonts
@(require) import "core:os"
// feature: system-fonts
@(require) import "core:testing"
// feature: system-fonts
@(require) import "core:unicode/utf16"

// feature: system-fonts
@(require) import mln_style "mln:style"
// feature: system-fonts
@(require) import "mln:support"
// feature: system-fonts
@(require) import "mln:support/testkit"
// feature: system-fonts
@(require) import font_types "mln:third_party/font_types"
// feature: system-fonts
@(require) import read_fonts "mln:third_party/read_fonts"

// `has_char`, `weight_axis` and `weight_class` also serve the tests of
// text_system_fonts_glyphs_test.odin and text_system_fonts_apple_test.odin.

when FEATURE_SYSTEM_FONTS {
	// Identifying names read from a font face's `name` table, used to match a
	// descriptor to its face inside a font collection.
	//
	// Both the legacy family/subfamily pair (name IDs 1 and 2, which
	// OpenHarmony's descriptor parser populates) and the typographic pair (name
	// IDs 16 and 17) are retained.
	@(private = "file")
	Face_Names :: struct {
		postscript:       Maybe(string), // Owned.
		full:             Maybe(string), // Owned.
		legacy_family:    Maybe(string), // Owned.
		legacy_subfamily: Maybe(string), // Owned.
		family:           Maybe(string), // Owned.
		subfamily:        Maybe(string), // Owned.
		allocator:        runtime.Allocator, // what the names are from
	}

	// Frees the names.
	@(private = "file")
	face_names_destroy :: proc(self: ^Face_Names) {
		for name in ([]Maybe(string){self.postscript, self.full, self.legacy_family, self.legacy_subfamily, self.family, self.subfamily}) {
			if text, ok := name.?; ok {
				delete(text, self.allocator)
			}
		}
		self^ = {}
	}

	@(private = "file")
	face_names_equal :: proc(a, b: ^Face_Names) -> bool {
		return(
			a.postscript == b.postscript &&
			a.full == b.full &&
			a.legacy_family == b.legacy_family &&
			a.legacy_subfamily == b.legacy_subfamily &&
			a.family == b.family &&
			a.subfamily == b.subfamily \
		)
	}

	// Reads the identifying names from `tables`' `name` table. Free the result
	// with `face_names_destroy`.
	@(private = "file")
	face_names :: proc(tables: []Sfnt_Table) -> Face_Names {
		name, ok := read_name_table(tables)
		if !ok {
			return {allocator = context.allocator}
		}
		return {
			postscript = testkit.maybe(name_string(&name, font_types.NAME_ID_POSTSCRIPT_NAME)),
			full = testkit.maybe(name_string(&name, font_types.NAME_ID_FULL_NAME)),
			legacy_family = testkit.maybe(name_string(&name, font_types.NAME_ID_FAMILY_NAME)),
			legacy_subfamily = testkit.maybe(name_string(&name, font_types.NAME_ID_SUBFAMILY_NAME)),
			family = testkit.maybe(name_string(&name, font_types.NAME_ID_TYPOGRAPHIC_FAMILY_NAME)),
			subfamily = testkit.maybe(name_string(&name, font_types.NAME_ID_TYPOGRAPHIC_SUBFAMILY_NAME)),
			allocator = context.allocator,
		}
	}

	@(private = "file")
	Name_Name :: struct {
		name_id: u16,
		text:    string,
	}

	@(private = "file")
	push_u16 :: proc(out: ^[dynamic]u8, value: u16) {
		bytes_: [2]u8
		endian.unchecked_put_u16be(bytes_[:], value)
		append(out, ..bytes_[:])
	}

	// A `name` table of Windows Unicode records of `names`, by name ID, as a
	// list of one table. Free it with `sfnt_tables_destroy`.
	@(private = "file")
	name :: proc(names: []Name_Name) -> [dynamic]Sfnt_Table {
		table := make([dynamic]u8)
		header_len := 6 + 12 * len(names)
		for word in ([]u16{0, u16(len(names)), u16(header_len)}) {
			push_u16(&table, word)
		}
		strings_ := make([dynamic]u8, context.temp_allocator)
		for entry in names {
			units := make([]u16, len(entry.text), context.temp_allocator)
			text := make([dynamic]u8, context.temp_allocator)
			for unit in units[:utf16.encode_string(units, entry.text)] {
				push_u16(&text, unit)
			}
			for word in ([]u16{3, 1, 0x409, entry.name_id, u16(len(text)), u16(len(strings_))}) {
				push_u16(&table, word)
			}
			append(&strings_, ..text[:])
		}
		append(&table, ..strings_[:])
		tables := make([dynamic]Sfnt_Table)
		append(&tables, Sfnt_Table{{'n', 'a', 'm', 'e'}, table})
		return tables
	}

	@(test)
	text__system_fonts__source__tests__a_fonts_family_is_its_typographic_family_else_its_family :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		expect_family :: proc(t: ^testing.T, names: []Name_Name, want: Maybe(string), loc := #caller_location) {
			tables := name(names)
			defer sfnt_tables_destroy(&tables)
			family := testkit.maybe(family_name(tables[:]))
			defer if text, ok := family.?; ok {
				delete(text)
			}
			testing.expect_value(t, family, want, loc = loc)
		}
		expect_family(t, {{1, "Noto Serif"}, {2, "Regular"}}, "Noto Serif")
		expect_family(t, {{1, "Noto Sans Display SemiBold"}, {16, "Noto Sans Display"}}, "Noto Sans Display")
		expect_family(t, {{2, "Regular"}}, nil)
	}

	@(test)
	text__system_fonts__source__tests__face_names_keep_legacy_and_typographic_pairs :: proc(t: ^testing.T) {
		testkit.begin(t)
		tables := name(
			{
				{1, "Noto Sans CJK JP Bold"},
				{2, "Regular"},
				{4, "Noto Sans CJK JP Bold"},
				{6, "NotoSansCJKjp-Bold"},
				{16, "Noto Sans CJK JP"},
				{17, "Bold"},
			},
		)
		defer sfnt_tables_destroy(&tables)
		names := face_names(tables[:])
		defer face_names_destroy(&names)
		want := Face_Names {
			postscript       = "NotoSansCJKjp-Bold",
			full             = "Noto Sans CJK JP Bold",
			legacy_family    = "Noto Sans CJK JP Bold",
			legacy_subfamily = "Regular",
			family           = "Noto Sans CJK JP",
			subfamily        = "Bold",
		}
		testing.expectf(t, face_names_equal(&names, &want), "%v != %v", names, want)
	}

	// Whether the map can draw `c_` from `source`'s font.
	@(private)
	has_char :: proc(source: ^System_Fonts_Source, c_: rune) -> bool {
		files := files_default()
		defer files_destroy(&files)
		data := files_data(&files, source) or_return
		file := font_file_make(data) or_return
		defer font_file_destroy(&file)
		return font_file_has_char(&file, c_)
	}

	// The range of `source`'s `wght` axis, for a variable font whose weight
	// the platform doesn't pin.
	@(private)
	weight_axis :: proc(source: ^System_Fonts_Source) -> (min_, max_: f32, ok: bool) {
		if file, is_file := &source.(System_Fonts_Source_File); is_file {
			for variation in file.variations {
				if variation.tag == {'w', 'g', 'h', 't'} {
					return
				}
			}
		}
		tables := system_fonts_source_tables(source, {{'f', 'v', 'a', 'r'}}) or_return
		defer sfnt_tables_destroy(&tables)
		if len(tables) == 0 {
			return
		}
		fvar, fvar_err := read_fonts.font_read_read(read_fonts.Fvar, read_fonts.Font_Data{tables[0].bytes[:]})
		if fvar_err != nil {
			return
		}
		axes, axes_err := read_fonts.fvar_axes(&fvar)
		if axes_err != nil {
			return
		}
		for axis in axes {
			if read_fonts.variation_axis_record_axis_tag(axis) == {'w', 'g', 'h', 't'} {
				min_ = f32(font_types.fixed_to_f64(read_fonts.variation_axis_record_min_value(axis)))
				max_ = f32(font_types.fixed_to_f64(read_fonts.variation_axis_record_max_value(axis)))
				return min_, max_, true
			}
		}
		return
	}

	// The weight class in `source`'s `OS/2` table.
	@(private)
	weight_class :: proc(source: ^System_Fonts_Source) -> (class: u16, ok: bool) {
		tables := system_fonts_source_tables(source, {{'O', 'S', '/', '2'}}) or_return
		defer sfnt_tables_destroy(&tables)
		if len(tables) == 0 {
			return
		}
		table, err := read_fonts.font_read_read(read_fonts.Os2, read_fonts.Font_Data{tables[0].bytes[:]})
		if err != nil {
			return
		}
		return read_fonts.os2_us_weight_class(&table), true
	}

	@(test)
	text__system_fonts__source__tests__platform_variations_make_a_source_of_their_own :: proc(t: ^testing.T) {
		testkit.begin(t)
		with_wght :: proc(t: ^testing.T, value: f32) -> System_Fonts_Source {
			variations := make([dynamic]mln_style.Font_Variation)
			width, width_ok := mln_style.font_variation_make({'w', 'd', 't', 'h'}, 100.0)
			weight, weight_ok := mln_style.font_variation_make({'w', 'g', 'h', 't'}, value)
			testing.expect(t, width_ok && weight_ok)
			append(&variations, width, weight)
			return system_fonts_source_with_variations(system_fonts_source_file("/fonts/Khmer-VF.ttf", 0), variations)
		}
		regular, bold := with_wght(t, 90.0), with_wght(t, 151.0)
		defer system_fonts_source_destroy(&regular)
		defer system_fonts_source_destroy(&bold)
		testing.expect(t, !system_fonts_source_equal(&regular, &bold))
		regular_url := system_fonts_source_url(&regular, context.temp_allocator)
		bold_url := system_fonts_source_url(&bold, context.temp_allocator)
		testing.expectf(t, regular_url != bold_url, "%s", regular_url)
	}

	// A file is mapped once, its bytes outlive the `Files` that mapped it, and
	// a file that can't be opened warns once: contracts of `files_data` that no
	// other test covers on macOS, where every font comes from CoreText.
	@(test)
	port__text__system_fonts__source__a_file_is_mapped_once :: proc(t: ^testing.T) {
		testkit.begin(t)
		dir := testkit.temp_dir(t)
		path := support.path_join(dir, "font.ttf", context.temp_allocator)
		empty_path := support.path_join(dir, "empty.ttf", context.temp_allocator)
		if !testing.expect(t, os.write_entire_file(path, "bytes") == nil) do return
		if !testing.expect(t, os.write_entire_file(empty_path, "") == nil) do return
		source := system_fonts_source_file(path, 2)
		defer system_fonts_source_destroy(&source)
		empty := system_fonts_source_file(empty_path, 0)
		defer system_fonts_source_destroy(&empty)
		missing := system_fonts_source_file("/no/such/font.ttf", 0)
		defer system_fonts_source_destroy(&missing)

		capture := support.capture_make()
		defer support.capture_destroy(&capture)
		subscriber := support.capture_subscriber(&capture)
		files := files_default()
		first, second, nothing: Maybe(Font_Data)
		{
			context.logger = support.subscriber_logger(&subscriber)
			first = testkit.maybe(files_data(&files, &source))
			second = testkit.maybe(files_data(&files, &source))
			nothing = testkit.maybe(files_data(&files, &empty))
			for _ in 0 ..< 2 {
				testing.expect(t, testkit.maybe(files_data(&files, &missing)) == nil)
			}
		}
		files_destroy(&files)

		mapped, mapped_ok := &first.?
		again, again_ok := &second.?
		none, none_ok := &nothing.?
		if !testing.expect(t, mapped_ok && again_ok && none_ok) do return
		testing.expect_value(t, string(font_data_as_bytes(mapped)), "bytes")
		testing.expect_value(t, mapped.face_index, 2)
		testing.expect(t, raw_data(font_data_as_bytes(mapped)) == raw_data(font_data_as_bytes(again)))
		testing.expect_value(t, len(font_data_as_bytes(none)), 0)
		font_data_destroy(mapped)
		testing.expect_value(t, string(font_data_as_bytes(again)), "bytes")
		font_data_destroy(again)
		font_data_destroy(none)

		if !testing.expect_value(t, len(capture.events), 1) do return
		event := capture.events[0]
		testing.expect_value(t, event.level, support.Level.Warn)
		testing.expect_value(t, event.target, LOG_TARGET_GLYPH)
		testing.expect_value(t, event.message, "Couldn't open a font file")
		testing.expect_value(t, event.fields[0].value.(string) or_else "", "/no/such/font.ttf")
		testing.expect_value(t, event.fields[1].value.(string) or_else "", testkit.MISSING_FILE_TEXT)
	}

	// The url of a source, and the comparison of every part of a source.
	@(test)
	port__text__system_fonts__source__a_url_names_every_part :: proc(t: ^testing.T) {
		testkit.begin(t)
		make_ :: proc(path: string, index: u32, slant: f32) -> System_Fonts_Source {
			variations := make([dynamic]mln_style.Font_Variation)
			append(&variations, mln_style.font_variation_make({'w', 'd', 't', 'h'}, 87.5) or_else {})
			append(&variations, mln_style.font_variation_make({'w', 'g', 'h', 't'}, 400) or_else {})
			append(&variations, mln_style.font_variation_make({'s', 'l', 'n', 't'}, slant) or_else {})
			return system_fonts_source_with_variations(system_fonts_source_file(path, index), variations)
		}
		source := make_("/fonts/\u00e9 a.ttc", 2, -0.1)
		defer system_fonts_source_destroy(&source)
		testing.expect_value(
			t,
			system_fonts_source_url(&source, context.temp_allocator),
			"file:///fonts/\u00e9 a.ttc?wdth=87.5&wght=400&slnt=-0.1#2",
		)
		clone := system_fonts_source_clone(&source)
		defer system_fonts_source_destroy(&clone)
		testing.expect(t, system_fonts_source_equal(&source, &clone))
		others := []System_Fonts_Source {
			make_("/fonts/a.ttc", 2, -0.1),
			make_("/fonts/\u00e9 a.ttc", 1, -0.1),
			make_("/fonts/\u00e9 a.ttc", 2, -0.2),
			system_fonts_source_file("/fonts/\u00e9 a.ttc", 2),
		}
		for &other in others {
			testing.expect(t, !system_fonts_source_equal(&source, &other))
			system_fonts_source_destroy(&other)
		}
	}
}
