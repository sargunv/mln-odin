package mln_engine

// feature: system-fonts
@(require) import "base:runtime"
// feature: system-fonts
@(require) import "core:slice"
// feature: system-fonts
@(require) import "core:strings"
// feature: system-fonts
@(require) import CF "core:sys/darwin/CoreFoundation"
// feature: system-fonts
@(require) import CG "core:sys/darwin/CoreGraphics"
// feature: system-fonts
@(require) import CT "core:sys/darwin/CoreText"
// feature: system-fonts
@(require) import "core:unicode/utf16"
// feature: system-fonts
@(require) import "core:unicode/utf8"

// feature: system-fonts
@(require) import mln_style "mln:style"
// feature: system-fonts
@(require) import "mln:support"
// feature: system-fonts
@(require) import read_fonts "mln:third_party/read_fonts"

// The fonts for a character from CoreText: the font asked for by name, or the
// system UI font, then the default cascade list of that font for the text's
// languages (`CTFontCopyDefaultCascadeListForLanguages`), the fonts that
// Apple's platforms draw text in when a font lacks a glyph. An iOS app can't
// read the system's font files, so a font's bytes come from its tables,
// through CoreText.
//
// Apple's Chinese system fonts keep their outlines only in Apple's `hvgl`
// table, which the map doesn't read. CoreText draws those outlines
// instead (`Outlines`), and a font's bytes leave them out.
//
// CoreText's font objects can be used from several threads at once
// ("Core Text Programming Guide: Thread Safety").

when FEATURE_SYSTEM_FONTS {
	@(private = "file")
	UTF8 :: CF.StringEncoding(CF.StringBuiltInEncodings.UTF8)

	// Releases a CoreFoundation object, or nothing for nil.
	@(private = "file")
	cf_release :: proc(object: CF.TypeRef) {
		if object != nil {
			CF.Release(object)
		}
	}

	// `text` as a +1 `CFString`, nil for bytes that aren't UTF-8.
	@(private = "file", require_results)
	string_create :: proc(text: string) -> CF.StringRef {
		return CF.StringCreateWithBytes(nil, raw_data(text), CF.Index(len(text)), UTF8, false)
	}

	// The text of `text`, with U+FFFD for each code unit that UTF-8 can't
	// write, a lone surrogate. Takes ownership of `text`, a +1 reference; nil
	// is no text. Returns memory from `allocator`.
	@(private = "file", require_results)
	string_take :: proc(text: CF.StringRef, allocator: runtime.Allocator) -> string {
		if text == nil {
			return ""
		}
		defer cf_release(text)
		b := strings.builder_make(allocator)
		length := CF.StringGetLength(text)
		for at := CF.Index(0); at < length; {
			buffer: [32]u8
			written: CF.Index
			read := CF.StringGetBytes(
				text,
				CF.Range{at, length - at},
				UTF8,
				0, // No conversion character
				false,
				raw_data(buffer[:]),
				len(buffer),
				&written,
			)
			if read <= 0 {
				strings.write_rune(&b, utf8.RUNE_ERROR)
				at += 1
				continue
			}
			at += read
			strings.write_bytes(&b, buffer[:written])
		}
		return strings.to_string(b)
	}

	// A CoreText font, named by its PostScript name, which identifies it.
	// Crosses threads.
	@(private)
	Font :: struct {
		name:      string, // Owned.
		font:      CT.FontRef, // Strong (+1).
		allocator: runtime.Allocator, // what `name` is from
	}

	// The same CoreText font. Returns memory from `allocator`; free it with
	// `font_destroy`.
	@(private, require_results)
	font_clone :: proc(self: ^Font, allocator := context.allocator) -> Font {
		if self.font != nil {
			CF.Retain(self.font)
		}
		return {name = strings.clone(self.name, allocator), font = self.font, allocator = allocator}
	}

	// Frees the name and releases the CoreText font.
	@(private)
	font_destroy :: proc(self: ^Font) {
		delete(self.name, self.allocator)
		cf_release(self.font)
		self^ = {}
	}

	// Fonts of one name are equal.
	@(private, require_results)
	font_equal :: proc(a, b: ^Font) -> bool {
		return a.name == b.name
	}

	// Its tables `tags`, those it has. Returns memory from `allocator`; free it
	// with `sfnt_tables_destroy`.
	@(private, require_results)
	font_tables :: proc(self: ^Font, tags: [][4]u8, allocator := context.allocator) -> [dynamic]Sfnt_Table {
		tables := make([dynamic]Sfnt_Table, allocator)
		for tag in tags {
			append(&tables, Sfnt_Table{tag, font_table(self, tag, allocator) or_continue})
		}
		return tables
	}

	@(private = "file", require_results)
	font_table :: proc(self: ^Font, tag: [4]u8, allocator := context.allocator) -> (table: [dynamic]u8, ok: bool) {
		data := CT.FontCopyTable(self.font, CT.FontTableTag(transmute(u32be)tag), {})
		if data == nil {
			return
		}
		defer CF.Release(data)
		bytes_ := slice.from_ptr(CF.DataGetBytePtr(data), int(CF.DataGetLength(data)))
		return slice.clone_to_dynamic(bytes_, allocator), true
	}

	// A font file of its tables, but for the outlines that CoreText
	// draws, which are tens of megabytes. Returns memory from `allocator`; free
	// it with `delete`.
	@(private, require_results)
	font_file :: proc(self: ^Font, allocator := context.allocator) -> [dynamic]u8 {
		tags := table_tags(self.font, context.temp_allocator)
		tables := make([dynamic]Sfnt_Table, allocator)
		outlines := CORE_TEXT_OUTLINES
		for tag in tags {
			if slice.contains(outlines[:], tag) {
				continue
			}
			append(&tables, Sfnt_Table{tag, font_table(self, tag, allocator) or_continue})
		}
		return sfnt_build(tables, allocator)
	}

	// Whether CoreText draws its outlines: it has `hvgl` outlines and
	// none that the map reads.
	@(private, require_results)
	font_has_core_text_outlines :: proc(self: ^Font) -> bool {
		tags := table_tags(self.font, context.temp_allocator)
		if !slice.contains(tags, [4]u8{'h', 'v', 'g', 'l'}) {
			return false
		}
		read := READ_OUTLINES
		for tag in tags {
			if slice.contains(read[:], tag) {
				return false
			}
		}
		return true
	}

	// The outline tables that the map reads.
	@(private = "file")
	READ_OUTLINES :: [3][4]u8{{'g', 'l', 'y', 'f'}, {'C', 'F', 'F', ' '}, {'C', 'F', 'F', '2'}}

	// The tables of the outlines that CoreText draws for the map: Apple's
	// `hvgl` and the part map `hvpm` that goes with it.
	@(private = "file")
	CORE_TEXT_OUTLINES :: [2][4]u8{{'h', 'v', 'g', 'l'}, {'h', 'v', 'p', 'm'}}

	// A font's glyph outlines from CoreText, at `SDF_FONT_SIZE`, in pixels
	// with y up. Crosses threads.
	@(private)
	Outlines :: struct {
		font:        CT.FontRef, // Strong (+1).
		glyph_count: int,
	}

	// `font`'s outlines, at `weight` on its `wght` axis, or at its own
	// weight for nil. Free it with `outlines_destroy`.
	@(private, require_results)
	outlines_make :: proc(font: ^Font, weight: Maybe(f32)) -> Outlines {
		descriptor := CT.FontCopyFontDescriptor(font.font)
		if weight_, ok := weight.?; ok {
			tag := i32(transmute(i32be)[4]u8{'w', 'g', 'h', 't'})
			axis := CF.NumberCreate(nil, .SInt32Type, &tag)
			varied := CT.FontDescriptorCreateCopyWithVariation(descriptor, axis, f64(weight_))
			cf_release(axis)
			cf_release(descriptor)
			descriptor = varied
		}
		sized := CT.FontCreateWithFontDescriptor(descriptor, f64(SDF_FONT_SIZE), nil)
		cf_release(descriptor)
		glyph_count := max(int(CT.FontGetGlyphCount(sized)), 0)
		return {font = sized, glyph_count = glyph_count}
	}

	// The same CoreText font. Free it with `outlines_destroy`.
	@(private, require_results)
	outlines_clone :: proc(self: ^Outlines) -> Outlines {
		if self.font != nil {
			CF.Retain(self.font)
		}
		return self^
	}

	// Releases the CoreText font.
	@(private)
	outlines_destroy :: proc(self: ^Outlines) {
		cf_release(self.font)
		self^ = {}
	}

	// Whether the font has `glyph`.
	@(private, require_results)
	outlines_has_glyph :: proc(self: ^Outlines, glyph: u16) -> bool {
		return int(glyph) < self.glyph_count
	}

	// Draws `glyph`'s outline into `sink`; false when the font lacks
	// the glyph. A glyph without an outline, such as a space, draws
	// nothing.
	@(private)
	outlines_draw :: proc(self: ^Outlines, glyph: u16, sink: ^read_fonts.Path_Sink) -> bool {
		if !outlines_has_glyph(self, glyph) {
			return false
		}
		if path := CT.FontCreatePathForGlyph(self.font, CG.Glyph(glyph), nil); path != nil {
			CG.PathApply(path, sink, add_element)
			CG.PathRelease(path)
		}
		return true
	}

	// Adds a path's element to the `^read_fonts.Path_Sink` that `info` is: the
	// callback of `CGPathApply`.
	@(private = "file")
	add_element :: proc "c" (info: rawptr, element: ^CG.PathElement) {
		context = support.thread_context(support.process_allocator())
		sink := (^read_fonts.Path_Sink)(info)
		// An element has as many points as its type takes.
		points := ([^]CG.Point)(element.points)
		point :: proc(point: CG.Point) -> (x, y: f32) {
			return f32(point.x), f32(point.y)
		}

		#partial switch element.type {
		case .MoveToPoint:
			x, y := point(points[0])
			read_fonts.path_sink_move_to(sink, x, y)
		case .AddLineToPoint:
			x, y := point(points[0])
			read_fonts.path_sink_line_to(sink, x, y)
		case .AddQuadCurveToPoint:
			cx, cy := point(points[0])
			x, y := point(points[1])
			read_fonts.path_sink_quad_to(sink, cx, cy, x, y)
		case .AddCurveToPoint:
			cx0, cy0 := point(points[0])
			cx1, cy1 := point(points[1])
			x, y := point(points[2])
			read_fonts.path_sink_curve_to(sink, cx0, cy0, cx1, cy1, x, y)
		case .CloseSubpath:
			read_fonts.path_sink_close(sink)
		}
	}

	// The tags of `font`'s tables. Returns memory from `allocator`; free it with
	// `delete`.
	@(private = "file", require_results)
	table_tags :: proc(font: CT.FontRef, allocator := context.allocator) -> [][4]u8 {
		out := make([dynamic][4]u8, allocator)
		tags := CT.FontCopyAvailableTables(font, {})
		if tags == nil {
			return out[:]
		}
		defer CF.Release(tags)
		for i in 0 ..< CF.ArrayGetCount(tags) {
			// The array holds `CTFontTableTag`s as its values, not objects.
			tag := u32(uintptr(CF.ArrayGetValueAtIndex(tags, i)))
			append(&out, transmute([4]u8)u32be(tag))
		}
		return out[:]
	}

	// Whether `font` has outlines that the map draws: `glyf`, `CFF ` or
	// `CFF2`, which it reads, or `hvgl`, which CoreText draws for it.
	@(private, require_results)
	has_outlines :: proc(font: CT.FontRef) -> bool {
		read := READ_OUTLINES
		for tag in table_tags(font, context.temp_allocator) {
			if slice.contains(read[:], tag) || tag == {'h', 'v', 'g', 'l'} {
				return true
			}
		}
		return false
	}

	// CoreText's font matcher. It keeps each cascade list it makes, which
	// takes milliseconds, since a map asks for one for every character that
	// the fonts it has found lack. Make one with `core_text_default`.
	@(private)
	Core_Text :: struct {
		// The fonts of the cascade list of a font, by its PostScript name, for
		// languages and symbolic traits, with their family names. A sorted map,
		// as Odin's `map` can't hash the list of languages.
		cascades:  mln_style.Sorted_Map(Core_Text_Cascade, Cascade), // Owned.
		allocator: runtime.Allocator,
	}

	// The key of `Core_Text.cascades`: a font's PostScript name, languages and
	// symbolic traits.
	@(private = "file")
	Core_Text_Cascade :: struct {
		name:      string, // Owned.
		languages: [dynamic]string, // Owned, with its strings.
		traits:    u32,
	}

	// An order to find a key by, which no code observes.
	@(private = "file", require_results)
	core_text_cascade_cmp :: proc(a, b: Core_Text_Cascade) -> slice.Ordering {
		if ordering := slice.cmp(a.name, b.name); ordering != .Equal {
			return ordering
		}
		for i in 0 ..< min(len(a.languages), len(b.languages)) {
			if ordering := slice.cmp(a.languages[i], b.languages[i]); ordering != .Equal {
				return ordering
			}
		}
		if ordering := slice.cmp(len(a.languages), len(b.languages)); ordering != .Equal {
			return ordering
		}
		return slice.cmp(a.traits, b.traits)
	}

	// Frees a key of `Core_Text.cascades`, made in the map's allocator.
	@(private = "file")
	core_text_cascade_destroy :: proc(self: ^Core_Text_Cascade) {
		delete(self.name)
		for language in self.languages {
			delete(language)
		}
		delete(self.languages)
		self^ = {}
	}

	// A font and its family name.
	@(private = "file")
	Cascade_Font :: struct {
		family: string, // Owned.
		font:   Font, // Owned.
	}

	// The fonts of a cascade list, with their family names.
	@(private = "file")
	Cascade :: [dynamic]Cascade_Font

	// Frees each family name, made in the list's allocator, and each font, then
	// the list.
	@(private = "file")
	cascade_destroy :: proc(self: ^Cascade) {
		for &entry in self {
			delete(entry.family, self.allocator)
			font_destroy(&entry.font)
		}
		delete(self^)
		self^ = {}
	}

	// No cascade lists yet. Returns memory from `allocator`; free it with
	// `core_text_destroy`.
	@(private, require_results)
	core_text_default :: proc(allocator := context.allocator) -> Core_Text {
		return {
			cascades = mln_style.sorted_map_make(
				Core_Text_Cascade,
				Cascade,
				core_text_cascade_destroy,
				cascade_destroy,
				core_text_cascade_cmp,
				allocator,
			),
			allocator = allocator,
		}
	}

	// Frees the cascade lists.
	@(private)
	core_text_destroy :: proc(self: ^Core_Text) {
		mln_style.sorted_map_destroy(&self.cascades)
		self^ = {}
	}

	// A font that may draw a character, and its family name, which is from the
	// allocator of the list that holds it. Free a list with
	// `core_text_candidates_results_destroy`.
	@(private)
	Core_Text_Candidates_Result :: struct {
		family: string, // Owned.
		source: System_Fonts_Source, // Owned.
	}

	// Whether `font` has the character `probe`, one or two UTF-16 code units.
	@(private = "file", require_results)
	covers :: proc(font: CT.FontRef, probe: []u16) -> bool {
		glyphs: [2]CG.Glyph
		return bool(CT.FontGetGlyphsForCharacters(font, raw_data(probe), raw_data(glyphs[:]), CF.Index(len(probe))))
	}

	// `font` with its family name, both from `allocator`. Takes over the
	// reference to `font`.
	@(private = "file", require_results)
	font_and_family :: proc(font: CT.FontRef, allocator: runtime.Allocator) -> (family: string, named: Font) {
		family = string_take(CT.FontCopyFamilyName(font), allocator)
		name := string_take(CT.FontCopyPostScriptName(font), allocator)
		return family, Font{name = name, font = font, allocator = allocator}
	}

	// The font that `name` names, if it is of `query`'s family: a new
	// reference, nil for none.
	//
	// CoreText finds a font by its PostScript or full name, and falls back to
	// another for a name it lacks (sometimes the family's regular face,
	// e.g. "Helvetica Italic" returning regular "Helvetica").
	@(private = "file", require_results)
	font_by_name :: proc(query: ^Query, name: string) -> CT.FontRef {
		text := string_create(name)
		if text == nil {
			return nil
		}
		defer cf_release(text)
		font := CT.FontCreateWithName(text, 0.0, nil)
		if font == nil {
			return nil
		}
		family := string_take(CT.FontCopyFamilyName(font), context.temp_allocator)
		if asked, ok := query.family.?; ok && support.eq_ignore_ascii_case(asked, family) {
			return font
		}
		cf_release(font)
		return nil
	}

	// Whether `name` is `font`'s full or PostScript name, in any case.
	@(private = "file", require_results)
	exact_match :: proc(font: CT.FontRef, name: string) -> bool {
		full := string_take(CT.FontCopyFullName(font), context.temp_allocator)
		ps := string_take(CT.FontCopyPostScriptName(font), context.temp_allocator)
		return support.eq_ignore_ascii_case(full, name) || support.eq_ignore_ascii_case(ps, name)
	}

	// The fonts that may draw `query`'s character, best first: the font of
	// its name or family, or the system UI font, then those of its cascade
	// list that have the character, at its weight and style where they have
	// them. Returns memory from `allocator`; free it with
	// `core_text_candidates_results_destroy`.
	@(private, require_results)
	core_text_candidates :: proc(
		self: ^Core_Text,
		query: ^Query,
		allocator := context.allocator,
	) -> [dynamic]Core_Text_Candidates_Result {
		candidates := make([dynamic]Core_Text_Candidates_Result, allocator)
		units: [2]u16
		probe := units[:utf16.encode(units[:], {query.probe})]
		traits: CT.FontSymbolicTraits
		if query.weight >= 600 {
			traits += {.Bold}
		}
		if query.italic {
			traits += {.Italic}
		}

		// A font found by its family alone, a fallback from an unmatched full
		// name, or the system UI font takes the weight and style asked for
		// where its family has them.
		base: CT.FontRef
		if family, asked := query.family.?; asked && !is_generic(family) {
			if name, ok := query.name.?; ok {
				if font := font_by_name(query, name); font != nil {
					base = font if exact_match(font, name) else styled(font, traits)
				}
			}
			if base == nil {
				if font := font_by_name(query, family); font != nil {
					base = styled(font, traits)
				}
			}
		}
		if base == nil {
			font := CT.FontCreateUIFontForLanguage(.System, 0.0, nil)
			if font == nil {
				return candidates
			}
			base = styled(font, traits)
		}
		defer cf_release(base)
		if has_outlines(base) && covers(base, probe) {
			CF.Retain(base)
			family, font := font_and_family(base, allocator)
			append(&candidates, Core_Text_Candidates_Result{family, font})
		}
		// Borrows the languages: an insert copies the key.
		key := Core_Text_Cascade {
			name      = string_take(CT.FontCopyPostScriptName(base), context.temp_allocator),
			languages = slice.clone_to_dynamic(query.languages, context.temp_allocator),
			traits    = transmute(u32)traits,
		}
		fonts, found := mln_style.sorted_map_get(&self.cascades, key)
		if !found {
			owned := Core_Text_Cascade {
				name      = strings.clone(key.name, self.allocator),
				languages = make([dynamic]string, 0, len(query.languages), self.allocator),
				traits    = key.traits,
			}
			for language in query.languages {
				append(&owned.languages, strings.clone(language, self.allocator))
			}
			mln_style.sorted_map_insert(&self.cascades, owned, cascade(base, query.languages, traits, self.allocator))
			fonts, _ = mln_style.sorted_map_get(&self.cascades, key)
		}
		for &entry in fonts {
			if covers(entry.font.font, probe) {
				append(
					&candidates,
					Core_Text_Candidates_Result {
						strings.clone(entry.family, allocator),
						font_clone(&entry.font, allocator),
					},
				)
			}
		}
		return candidates
	}

	// `font` with `traits` where its family has them, else as much of `traits` as
	// its family has (preferring italic over bold), else `font`. Takes over the
	// reference to `font`; the caller releases the result.
	@(private = "file", require_results)
	styled :: proc(font: CT.FontRef, traits: CT.FontSymbolicTraits) -> CT.FontRef {
		if traits == {} {
			return font
		}
		// A copy with traits the font's family lacks is nil.
		if copy_ := CT.FontCreateCopyWithSymbolicTraits(font, 0.0, nil, traits, traits); copy_ != nil {
			cf_release(font)
			return copy_
		}
		if traits == {.Bold, .Italic} {
			for trait in ([2]CT.FontSymbolicTraits{{.Italic}, {.Bold}}) {
				if copy_ := CT.FontCreateCopyWithSymbolicTraits(font, 0.0, nil, trait, trait); copy_ != nil {
					cf_release(font)
					return copy_
				}
			}
		}
		return font
	}

	// The fonts of `base`'s default cascade list for `languages` that have
	// outlines the map draws, with `traits` where their families have them, and
	// their family names. Returns memory from `allocator`; free it with
	// `cascade_destroy`.
	@(private = "file", require_results)
	cascade :: proc(
		base: CT.FontRef,
		languages: []string,
		traits: CT.FontSymbolicTraits,
		allocator := context.allocator,
	) -> Cascade {
		fonts := make(Cascade, allocator)
		tags := make([dynamic]rawptr, 0, len(languages), context.temp_allocator)
		defer for tag in tags {
			CF.Release(tag)
		}
		for language in languages {
			if tag := string_create(language); tag != nil {
				append(&tags, rawptr(tag))
			}
		}
		list := CF.ArrayCreate(nil, raw_data(tags), CF.Index(len(tags)), &CF.kTypeArrayCallBacks)
		defer cf_release(list)
		descriptors := CT.FontCopyDefaultCascadeListForLanguages(base, list)
		if descriptors == nil {
			return fonts
		}
		defer cf_release(descriptors)
		for i in 0 ..< CF.ArrayGetCount(descriptors) {
			descriptor := CT.FontDescriptorRef(CF.ArrayGetValueAtIndex(descriptors, i))
			font := CT.FontCreateWithFontDescriptor(descriptor, 0.0, nil)
			if font == nil {
				continue
			}
			font = styled(font, traits)
			if !has_outlines(font) {
				cf_release(font)
				continue
			}
			family, named := font_and_family(font, allocator)
			append(&fonts, Cascade_Font{family, named})
		}
		return fonts
	}

	// The platform part of text_system_fonts_languages.odin: `get_locales` of
	// sys-locale 0.3.2 (its src/apple.rs), the user's preferred languages from
	// CoreFoundation, as far as the first that can't be read. Returns memory
	// from `allocator`; free the strings and the list with `delete`.
	@(private, require_results)
	sys_locale_get_locales :: proc(allocator := context.allocator) -> [dynamic]string {
		locales := make([dynamic]string, allocator)
		languages := CF.LocaleCopyPreferredLanguages()
		if languages == nil {
			return locales
		}
		defer cf_release(languages)
		for i in 0 ..< CF.ArrayGetCount(languages) {
			// Borrowed from the array.
			locale := CF.StringRef(CF.ArrayGetValueAtIndex(languages, i))
			range := CF.Range{0, CF.StringGetLength(locale)}
			capacity: CF.Index
			CF.StringGetBytes(locale, range, UTF8, 0, false, nil, 0, &capacity)
			if capacity == 0 {
				break
			}
			buffer := make([]u8, int(capacity), allocator)
			length: CF.Index
			CF.StringGetBytes(locale, range, UTF8, 0, false, raw_data(buffer), capacity, &length)
			if _, valid := support.utf8_validate(buffer[:length]); !valid {
				delete(buffer, allocator)
				break
			}
			append(&locales, string(buffer[:length]))
		}
		return locales
	}
}
