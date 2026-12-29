package mln_engine

// feature: system-fonts
@(require) import "base:runtime"
// feature: system-fonts
@(require) import "core:slice"
// feature: system-fonts
@(require) import "core:strings"
// feature: system-fonts
@(require) import "core:sync"

// feature: system-fonts
@(require) import mln_style "mln:style"
// feature: system-fonts
@(require) import "mln:support"

// The system's font for each cluster of a label, a character and the marks
// and joiners after it, which shapes it or draws its glyph.
//
// The font of a cluster, for a label in a font stack, is the first font the
// stack names that the system has and that draws the whole cluster, else
// the font the system picks for it at the weight and style of the stack's
// first name, else the font of its first character alone. Each name is
// looked up once, and a font the system picked for one character of a class
// (`class`) serves the others of the class it has, so that a map's labels
// look up a few fonts, not one for every character.

when FEATURE_SYSTEM_FONTS {
	// The system's fonts as a `Font_Chooser` (see the file's docs). Every
	// chooser shares the fonts the process has found. Crosses threads.
	//
	// Made by `system_fonts_create`.
	System_Fonts :: struct {
		using arc:    support.Arc,
		font_chooser: Font_Chooser,
	}

	@(private = "file", rodata)
	system_fonts_vtable := Font_Chooser_VTable {
		choose = system_fonts_choose,
	}

	// One strong reference. Returns memory from `allocator`; release it with
	// `font_chooser_release`.
	@(private, require_results)
	system_fonts_create :: proc(allocator := context.allocator) -> ^Font_Chooser {
		self := support.arc_create(System_Fonts{}, allocator)
		self.font_chooser = {
			owner  = &self.arc,
			vtable = &system_fonts_vtable,
		}
		return &self.font_chooser
	}

	@(private = "file")
	system_fonts_choose :: proc(
		self: ^Font_Chooser,
		font_stack: ^Font_Stack,
		cluster: []rune,
		allocator: runtime.Allocator,
	) -> (
		face: Font_Face,
		ok: bool,
	) {
		system_ := system()
		if system_.fonts == nil {
			return
		}
		sync.guard(&system_.mutex)
		fonts := (&system_.fonts.?) or_return
		font := font_for(fonts, font_stack, cluster)
		if font == nil {
			return
		}
		defer support.arc_release(font)
		return font_face_clone(&font.face, allocator), true
	}

	// A font the system has, at the weight it was found for. Crosses threads.
	@(private)
	System_Font :: struct {
		using arc: support.Arc,
		file:      Font_File, // Owned.
		face:      Font_Face, // Owned.
	}

	// Frees the file and the face.
	@(private)
	system_font_destroy :: proc(self: ^System_Font) {
		font_file_destroy(&self.file)
		font_face_destroy(&self.face)
	}

	@(private = "file", require_results)
	system_font_draws :: proc(self: ^System_Font, cluster: []rune) -> bool {
		for c_ in cluster {
			font_file_has_char(&self.file, c_) or_return
		}
		return true
	}

	// A font stack and a class of characters.
	@(private = "file")
	Fonts_Picked :: struct {
		font_stack: Font_Stack, // Owned.
		char_class: u32,
	}

	// An order to find a key by, which no code observes.
	@(private = "file", require_results)
	fonts_picked_cmp :: proc(a, b: Fonts_Picked) -> slice.Ordering {
		if ordering := font_stack_cmp(a.font_stack, b.font_stack); ordering != .Equal {
			return ordering
		}
		return slice.cmp(a.char_class, b.char_class)
	}

	@(private = "file")
	fonts_picked_destroy :: proc(self: ^Fonts_Picked) {
		font_stack_destroy(&self.font_stack)
		self^ = {}
	}

	// Releases each font and frees the list.
	@(private = "file")
	system_font_list_destroy :: proc(fonts: ^[dynamic]^System_Font) {
		for font in fonts {
			support.arc_release(font)
		}
		delete(fonts^)
		fonts^ = {}
	}

	// A font stack and a cluster.
	@(private = "file")
	Fonts_Missing :: struct {
		font_stack: Font_Stack, // Owned.
		cluster:    [dynamic]rune, // Owned.
	}

	// An order to find a key by, which no code observes.
	@(private = "file", require_results)
	fonts_missing_cmp :: proc(a, b: Fonts_Missing) -> slice.Ordering {
		if ordering := font_stack_cmp(a.font_stack, b.font_stack); ordering != .Equal {
			return ordering
		}
		for i in 0 ..< min(len(a.cluster), len(b.cluster)) {
			if ordering := slice.cmp(a.cluster[i], b.cluster[i]); ordering != .Equal {
				return ordering
			}
		}
		return slice.cmp(len(a.cluster), len(b.cluster))
	}

	@(private = "file")
	fonts_missing_destroy :: proc(self: ^Fonts_Missing) {
		font_stack_destroy(&self.font_stack)
		delete(self.cluster)
		self^ = {}
	}

	// The platform's font matcher, and the fonts found with it so far. The maps
	// keyed by lists are sorted ones, as Odin's `map` can't hash a list.
	@(private)
	Fonts :: struct {
		finder:    Finder, // Owned.
		files:     Files, // Owned.
		// The font of each font name, or nil if the system lacks it.
		named:     map[string]^System_Font, // Owned keys; each value Strong.
		// The fonts the system picked for each font stack and class of
		// characters, in the order found.
		picked:    mln_style.Sorted_Map(Fonts_Picked, [dynamic]^System_Font), // Owned; each font Strong.
		// The clusters that no font draws whole, for each font stack.
		missing:   mln_style.Sorted_Set(Fonts_Missing), // Owned.
		allocator: runtime.Allocator,
	}

	// No fonts found yet with `finder`, which it takes ownership of. The
	// process's `System` keeps it for good.
	@(private, require_results)
	fonts_make :: proc(finder: Finder, allocator := context.allocator) -> Fonts {
		return {
			finder = finder,
			files = files_default(allocator),
			named = make(map[string]^System_Font, allocator),
			picked = mln_style.sorted_map_make(
				Fonts_Picked,
				[dynamic]^System_Font,
				fonts_picked_destroy,
				system_font_list_destroy,
				fonts_picked_cmp,
				allocator,
			),
			missing = mln_style.sorted_set_make(Fonts_Missing, fonts_missing_destroy, fonts_missing_cmp, allocator),
			allocator = allocator,
		}
	}

	// The font that draws `cluster` for a label in `font_stack` (see the file's
	// docs): a new strong reference, nil for none.
	@(private = "file", require_results)
	font_for :: proc(fonts: ^Fonts, font_stack: ^Font_Stack, cluster: []rune) -> ^System_Font {
		if len(cluster) == 0 {
			return nil
		}
		c_ := cluster[0]
		names_ := names(font_stack, context.temp_allocator)
		// Borrowed from `fonts.named`, which drops none.
		named := make([dynamic]Maybe(^System_Font), 0, len(names_), context.temp_allocator)
		for &entry in names_ {
			font, found := fonts.named[entry.name]
			if !found {
				candidates, weight := named_fonts(&fonts.finder, entry.name, &entry.parts, context.temp_allocator)
				font = first_drawing(&fonts.files, candidates, {' '}, weight, entry.parts.italic, fonts.allocator)
				fonts.named[strings.clone(entry.name, fonts.allocator)] = font
			}
			append(&named, font)
		}
		// Borrows the stack: an insert below copies it.
		key := Fonts_Picked{font_stack^, class(c_)}
		picked: []^System_Font
		if list, found := mln_style.sorted_map_get(&fonts.picked, key); found {
			picked = list[:]
		}
		draws :: proc(font: ^^System_Font, cluster: []rune) -> bool {
			return system_font_draws(font^, cluster)
		}
		if font := first_with(named[:], picked, draws, cluster); font != nil {
			return support.arc_clone(font^)
		}
		// Borrows the stack too.
		missing := Fonts_Missing{font_stack^, slice.clone_to_dynamic(cluster, context.temp_allocator)}
		if !mln_style.sorted_set_contains(&fonts.missing, missing) {
			first_name := ""
			first := Font_Name {
				weight = 400,
			}
			if len(names_) != 0 {
				first_name = names_[0].name
				first = names_[0].parts
			}
			languages := system().preferred[:] if class(c_) == max(u32) else nil
			candidates, weight := picked_fonts(
				&fonts.finder,
				first_name,
				&first,
				c_,
				languages,
				context.temp_allocator,
			)
			font := first_drawing(&fonts.files, candidates, cluster, weight, first.italic, fonts.allocator)
			if font != nil {
				list, found := mln_style.sorted_map_get(&fonts.picked, key)
				if !found {
					owned := Fonts_Picked{font_stack_clone(font_stack, fonts.allocator), key.char_class}
					mln_style.sorted_map_insert(&fonts.picked, owned, make([dynamic]^System_Font, fonts.allocator))
					list, _ = mln_style.sorted_map_get(&fonts.picked, key)
				}
				append(list, support.arc_clone(font))
				return font
			}
			mln_style.sorted_set_insert(
				&fonts.missing,
				Fonts_Missing {
					font_stack_clone(font_stack, fonts.allocator),
					slice.clone_to_dynamic(cluster, fonts.allocator),
				},
			)
		}
		// A mark that no font draws with its character goes with the
		// character's font, which draws what it can.
		return font_for(fonts, font_stack, cluster[:1]) if len(cluster) > 1 else nil
	}

	// The first font that has a character, as `has` says: of the stack's
	// `named` fonts in order, else of the fonts the system `picked`. nil for
	// none; else it points into `named` or `picked`.
	@(private, require_results)
	first_with :: proc(named: []Maybe($F), picked: []F, has: proc(font: ^F, data: $D) -> bool, data: D) -> ^F {
		for &font in named {
			// Asked first: `&font.?` is always `ok` for a `Maybe` of a pointer.
			if font == nil {
				continue
			}
			if value, _ := &font.?; has(value, data) {
				return value
			}
		}
		for &font in picked {
			if has(&font, data) {
				return &font
			}
		}
		return nil
	}

	// The first of `candidates` that the map can draw `cluster` from, as a face
	// at `weight` and `italic`: a new strong reference from `allocator`, nil for
	// none. Takes ownership of `candidates`.
	@(private = "file", require_results)
	first_drawing :: proc(
		files: ^Files,
		candidates: [dynamic]Core_Text_Candidates_Result,
		cluster: []rune,
		weight: u16,
		italic: bool,
		allocator := context.allocator,
	) -> ^System_Font {
		candidates := candidates
		defer core_text_candidates_results_destroy(&candidates)
		for &candidate in candidates {
			source := &candidate.source
			data := files_data(files, source, allocator) or_continue
			file, ok := font_file_make(font_data_clone(&data, allocator), allocator)
			if !ok {
				font_data_destroy(&data)
				continue
			}
			url := system_fonts_source_url(source, context.temp_allocator)
			face := font_face_device(url, weight, italic, data, allocator)
			font := System_Font {
				file = file,
				face = face,
			}
			if system_font_draws(&font, cluster) {
				return support.arc_create(font, system_font_destroy, allocator)
			}
			system_font_destroy(&font)
		}
		return nil
	}

	// A name and its parts.
	@(private = "file")
	Names_Result :: struct {
		name:  string, // Borrowed: valid while the font stack is.
		parts: Font_Name,
	}

	// The names of `font_stack` that name a font, with their parts. Returns
	// memory from `allocator`; free it with `delete`.
	@(private = "file", require_results)
	names :: proc(font_stack: ^Font_Stack, allocator := context.allocator) -> []Names_Result {
		names_ := make([dynamic]Names_Result, allocator)
		for name in font_stack {
			if support.trim(name) != "" {
				append(&names_, Names_Result{name, font_name_parse(name)})
			}
		}
		return names_[:]
	}

	// The class of `c_` whose fonts are found together: CJK ideographs, kana
	// and hangul (`mln_style.allows_fixed_width_glyph_generation`), which a font
	// for the user's languages draws together; else the 256 code points
	// around it.
	@(private, require_results)
	class :: proc(c_: rune) -> u32 {
		ideograph := mln_style.allows_fixed_width_glyph_generation(c_)
		return max(u32) if ideograph else u32(c_) >> 8
	}

	// The fonts of the family that `name` names, if the system has it, best
	// first as the platform orders them, with their family name and effective
	// weight to draw at. Returns memory from `allocator`; free it with
	// `core_text_candidates_results_destroy`.
	@(private, require_results)
	named_fonts :: proc(
		finder: ^Finder,
		name: string,
		parsed: ^Font_Name,
		allocator := context.allocator,
	) -> (
		candidates: [dynamic]Core_Text_Candidates_Result,
		weight: u16,
	) {
		// Every font has a space, so the lookup finds the family whatever it
		// draws.
		query := Query {
			name   = name,
			family = parsed.family,
			probe  = ' ',
			weight = parsed.weight,
			italic = parsed.italic,
		}
		return finder_named(finder, &query, allocator)
	}

	// The fonts the platform picks for `c_` in the family, weight and style of
	// `first`, the font stack's first name, best first as the platform orders
	// them, along with the effective weight to draw at. Returns memory from
	// `allocator`; free it with `core_text_candidates_results_destroy`.
	@(private, require_results)
	picked_fonts :: proc(
		finder: ^Finder,
		name: string,
		first: ^Font_Name,
		c_: rune,
		languages: []string,
		allocator := context.allocator,
	) -> (
		candidates: [dynamic]Core_Text_Candidates_Result,
		weight: u16,
	) {
		query := Query {
			probe     = c_,
			languages = languages,
			weight    = first.weight,
			italic    = first.italic,
		}
		if name != "" {
			query.name = name
		}
		if first.family != "" {
			query.family = first.family
		}
		return finder_picked(finder, &query, allocator)
	}
}
