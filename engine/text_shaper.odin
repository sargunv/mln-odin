package mln_engine

@(require) import "base:runtime" // feature: font-face-shaper
import "core:slice"
@(require) import "core:sync" // feature: font-face-shaper

@(require) import mln_style "mln:style" // feature: font-face-shaper
import "mln:support"
@(require) import font_types "mln:third_party/font_types" // feature: font-face-shaper
@(require) import harfrust "mln:third_party/harfrust" // feature: font-face-shaper
@(require) import read_fonts "mln:third_party/read_fonts" // feature: font-face-shaper
@(require) import unicode_properties "mln:third_party/unicode_properties" // feature: font-face-shaper

// Text shapes with HarfRust on the face's font, with its own character map
// and advances, at 24 px in 26.6 fixed point, in the language it's given
// (the font's default forms without one), and:
// - the font's tables, including the AAT ones (morx, kerx, trak and the
//   rest) and `kern`: some system fonts, like Apple's Tibetan font Kailasa,
//   shape only through `morx`;
// - the glyph extents of the face's outlines, which a font without mark
//   positioning of its own stacks its marks around their bases with.
// Shaping and drawing use the same variable font instance.

// Where a shaped glyph goes, in pixels at 24 px: its offset from the pen,
// and how far it moves the pen. A glyph shaped top to bottom has no offset,
// and its advance is down the line: the layout stands it upright in its em
// box.
// derive(Wire)
Glyph_Adjust :: struct {
	x_offset: f32,
	y_offset: f32,
	advance:  f32,
}

// The direction a run of text shapes in.
Shape_Direction :: enum u8 {
	Left_To_Right = 0,
	Right_To_Left = 1,
	// Upright down a vertical line, with the font's vertical forms.
	Top_To_Bottom = 2,
}

// The horizontal direction: right to left if `rtl`.
@(require_results)
shape_direction_horizontal :: proc(rtl: bool) -> Shape_Direction {
	return .Right_To_Left if rtl else .Left_To_Right
}

// The direction whose number is `code`, if it is one.
@(require_results)
shape_direction_from_code :: proc(code: u8) -> (direction: Shape_Direction, ok: bool) {
	if code >= len(Shape_Direction) {
		return
	}
	return Shape_Direction(code), true
}

// Shaped text: its glyphs in visual order, and where each goes.
//
// Make one with `shaped_text_default`, or from the two lists; free it with
// `shaped_text_destroy`. Shared, it is a strong `^Shaped_Text`, made by
// `support.arc_create(shaped, shaped_text_destroy, allocator)`; held by value,
// its `arc` is zero. Crosses threads.
// derive(Wire)
Shaped_Text :: struct {
	using arc: support.Arc `wire:"skip"`,
	glyphs:    [dynamic]Glyph_ID, // Owned.
	adjusts:   [dynamic]Glyph_Adjust, // Owned.
}

// No glyphs, in lists that grow in `allocator`. Free it with
// `shaped_text_destroy`.
@(require_results)
shaped_text_default :: proc(allocator := context.allocator) -> Shaped_Text {
	return {glyphs = make([dynamic]Glyph_ID, allocator), adjusts = make([dynamic]Glyph_Adjust, allocator)}
}

// Frees both lists, with their own allocators. Leaves the zero value but for
// `arc`.
shaped_text_destroy :: proc(self: ^Shaped_Text) {
	delete(self.glyphs)
	delete(self.adjusts)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// Whether both have the same glyphs in the same places.
@(require_results)
shaped_text_equal :: proc(a, b: ^Shaped_Text) -> bool {
	return slice.equal(a.glyphs[:], b.glyphs[:]) && slice.equal(a.adjusts[:], b.adjusts[:])
}

when FEATURE_FONT_FACE_SHAPER {
	@(private = "file", thread_local)
	thread_buffer: ^harfrust.Buffer // Owned; nil until the thread's first use.

	// Reusable HarfRust buffer so shaping avoids per-run allocations.
	//
	// The calling thread's buffer. It lives on `support.process_allocator()`;
	// the first use on a thread makes it and registers its destructor
	// (`support.thread_destructor_register`). The variable is a pointer, as the
	// address of a thread-local buffer is looked up again at each use of it.
	@(private = "file")
	shape_buffer :: proc() -> ^harfrust.Buffer {
		if thread_buffer == nil {
			thread_buffer = new_clone(harfrust.buffer_make(support.process_allocator()), support.process_allocator())
			support.thread_destructor_register({
				run = proc(data: rawptr) {
					harfrust.buffer_destroy(thread_buffer)
					free(thread_buffer, support.process_allocator())
					thread_buffer = nil
				},
			})
		}
		return thread_buffer
	}

	// The script of `c_`, as an ISO 15924 tag. Combining marks inherit the
	// script of their bases, regardless of their own script. Uses the Unicode
	// version of HarfRust's own tables.
	@(private, require_results)
	unicode_script :: proc(c_: rune) -> [4]u8 {
		if unicode_properties.rune_general_category(c_) == .Nonspacing_Mark {
			return ([4]u8)(harfrust.script_tag(harfrust.SCRIPT_INHERITED))
		}
		return ([4]u8)(harfrust.script_tag(harfrust.unicode_script(u32(c_))))
	}

	// The key of `Shape_Plans`.
	@(private = "file")
	Shape_Plans_Key :: struct {
		script:    [4]u8,
		direction: Shape_Direction,
		language:  Maybe(harfrust.Language), // Owned.
	}

	// A counted shape plan. Crosses threads: shaping only reads it.
	@(private = "file")
	Shared_Shape_Plan :: struct {
		using arc:  support.Arc,
		shape_plan: harfrust.Shape_Plan, // Owned.
	}

	// Shape plans by script tag, direction and language: the keys' languages
	// are owned and each plan is a strong reference.
	@(private = "file")
	Shape_Plans :: map[Shape_Plans_Key]^Shared_Shape_Plan

	// A font file that shapes text with HarfRust and draws its glyphs.
	//
	// A strong `^Shaper` (`shaper_create`, `shaper_at_weight`,
	// `shaper_at_style`), shared with `support.arc_clone` and freed with
	// `support.arc_release`: `font_face_shaper` is the shaper as
	// text_font_face_engine.odin's interface, which shares the one count.
	// Crosses threads.
	Shaper :: struct {
		using arc:          support.Arc,
		// Set when the shaper is used as a `Font_Face_Shaper`.
		font_face_shaper:   Font_Face_Shaper,
		font:               Glyph_Font,
		face:               Face, // Owned.
		// What all text shapes with.
		features:           []harfrust.Feature, // Owned, in `contents_allocator`.
		plans_mutex:        sync.Mutex,
		// Shape plans, cached per segment properties (script, direction and
		// language).
		plans:              Shape_Plans, // guarded by plans_mutex. Owned.
		// What the plans and their keys are from.
		contents_allocator: runtime.Allocator,
	}

	// A shaper for the font in `data`, whose glyphs are of `font`. It
	// keeps `data` instead of copying it.
	//
	// Takes ownership of `data`. One strong reference, from `allocator`, which the
	// shaper also allocates from later; release it with `support.arc_release`.
	@(require_results)
	shaper_create :: proc(font: Glyph_Font, data: Font_Data, allocator := context.allocator) -> ^Shaper {
		return shaper_at_weight(font, data, REGULAR_WEIGHT, allocator)
	}

	// `shaper_create`, with a variable font at the OpenType `weight` within
	// its `wght` axis rather than at regular weight.
	@(require_results)
	shaper_at_weight :: proc(
		font: Glyph_Font,
		data: Font_Data,
		weight: f32,
		allocator := context.allocator,
	) -> ^Shaper {
		return shaper_at_style(font, data, weight, false, allocator)
	}

	// `shaper_create`, with a variable font at the OpenType `weight` within
	// its `wght` axis and italic (`ital` or `slnt`) when `italic` is set.
	@(require_results)
	shaper_at_style :: proc(
		font: Glyph_Font,
		data: Font_Data,
		weight: f32,
		italic: bool,
		allocator := context.allocator,
	) -> ^Shaper {
		return shaper_with_palette(font, data, weight, italic, {}, nil, allocator)
	}

	// A shaper that shapes and draws with one font instance, that of `options`,
	// which it borrows for the call. As `shaper_create`.
	@(require_results)
	shaper_with_options :: proc(
		font: Glyph_Font,
		data: Font_Data,
		options: ^Font_Face_Load_Options,
		allocator := context.allocator,
	) -> ^Shaper {
		data := data
		if len(options.variations) > 0 {
			data = font_data_with_variations(data, slice.clone_to_dynamic(options.variations[:], allocator))
		}
		shaper := shaper_with_palette(
			font,
			data,
			f32(options.weight),
			options.italic,
			options.palette,
			options.palette_overrides[:],
			allocator,
		)
		if len(options.features) > 0 {
			shaper.features = make([]harfrust.Feature, len(options.features), allocator)
			for feature, i in options.features {
				shaper.features[i] = harfrust.feature_make(font_types.Tag(feature.tag), feature.value, nil, nil)
			}
		}
		return shaper
	}

	// `shaper_at_style`, whose color glyphs draw with `palette` of the font, with
	// `overrides` in place of its colors.
	@(require_results)
	shaper_with_palette :: proc(
		font: Glyph_Font,
		data: Font_Data,
		weight: f32,
		italic: bool,
		palette: mln_style.Font_Palette,
		overrides: []mln_style.Palette_Override,
		allocator := context.allocator,
	) -> ^Shaper {
		return support.arc_create(
			Shaper {
				font = font,
				face = face_with_palette(data, weight, italic, palette, overrides, allocator),
				plans = make(Shape_Plans, allocator),
				contents_allocator = allocator,
			},
			shaper_destroy,
			allocator,
		)
	}

	// Destroys what the shaper holds, but not the block.
	shaper_destroy :: proc(self: ^Shaper) {
		face_destroy(&self.face)
		delete(self.features, self.contents_allocator)
		for key, plan in self.plans {
			if language, ok := key.language.?; ok {
				harfrust.language_destroy(&language, self.contents_allocator)
			}
			support.arc_release(plan)
		}
		delete(self.plans)
	}

	// Whether the data is a font the shaper reads.
	@(require_results)
	shaper_valid :: proc(self: ^Shaper) -> bool {
		return face_is_valid(&self.face)
	}

	// Whether `glyph` is a color glyph, of the font's `COLR`, `sbix` or `CBDT`
	// table.
	@(require_results)
	shaper_is_color_glyph :: proc(self: ^Shaper, glyph: Glyph_ID) -> bool {
		return face_is_color_glyph(&self.face, glyph.code)
	}

	// The glyph the font maps `c_` to, unshaped; `ok` is false unless it has one
	// that the shaper draws, a glyph other than `.notdef` with colors or an
	// outline it reads.
	@(require_results)
	shaper_glyph_of :: proc(self: ^Shaper, c_: rune) -> (glyph: Glyph_ID, ok: bool) {
		index := face_glyph_of(&self.face, c_) or_return
		return {code = index, font = self.font}, true
	}

	// The glyph's coverage at 24 px, before the signed distance field, or its
	// colors at `DEFAULT_COLOR_SCALE`. Returns memory from `allocator`; free it
	// with `glyph_destroy`.
	@(require_results)
	shaper_rasterize_glyph :: proc(self: ^Shaper, glyph: Glyph_ID, allocator := context.allocator) -> Glyph {
		return shaper_rasterize_color_glyph(self, glyph, DEFAULT_COLOR_SCALE, allocator)
	}

	// The glyph's colors at `scale`, one of `COLOR_SCALE_BUCKETS`, or its
	// coverage as `shaper_rasterize_glyph` draws it if it has none. Returns
	// memory from `allocator`; free it with `glyph_destroy`.
	@(require_results)
	shaper_rasterize_color_glyph :: proc(
		self: ^Shaper,
		glyph: Glyph_ID,
		scale: u8,
		allocator := context.allocator,
	) -> Glyph {
		return rasterize_glyph_at_scale(&self.face, glyph, scale, allocator)
	}

	// The plan for the segment properties, cached: a new strong reference,
	// which the caller releases with `support.arc_release`. `language` is
	// borrowed, or nil for the font's default forms.
	@(private = "file", require_results)
	shaper_plan :: proc(
		self: ^Shaper,
		font: ^read_fonts.Font,
		script: [4]u8,
		direction: Shape_Direction,
		language: ^harfrust.Language,
	) -> ^Shared_Shape_Plan {
		sync.guard(&self.plans_mutex)
		key := Shape_Plans_Key {
			script    = script,
			direction = direction,
		}
		if language != nil {
			key.language = language^ // Borrowed for the lookup; the entry gets a copy.
		}
		if plan, ok := self.plans[key]; ok {
			return support.arc_clone(plan)
		}
		plan := support.arc_create(
			Shared_Shape_Plan {
				shape_plan = harfrust.shape_plan_make(
					font,
					to_direction(direction),
					to_script(script),
					language,
					self.features,
					self.contents_allocator,
				),
			},
			proc(self: ^Shared_Shape_Plan) {harfrust.shape_plan_destroy(&self.shape_plan)},
			self.contents_allocator,
		)
		if language != nil {
			key.language = harfrust.language_clone(language^, self.contents_allocator)
		}
		self.plans[key] = plan
		return support.arc_clone(plan)
	}

	// Appends the glyphs of `text`, one run of one direction in logical
	// order, and where each goes. Glyphs come back in visual order, so a
	// right-to-left run's glyphs come back reversed.
	//
	// `language`, a BCP 47 tag such as "sr" or "zh-Hant", picks the forms
	// the font draws for that language, such as Serbian Cyrillic's or
	// Traditional Chinese's. Without it (nil), or for a language the font has no
	// forms of its own for, the font draws its default forms.
	shaper_shape :: proc(
		self: ^Shaper,
		text: []rune,
		direction: Shape_Direction,
		language: Maybe(string),
		shaped: ^Shaped_Text,
	) {
		Text_Part :: struct {
			range:  support.Range(int),
			script: [4]u8,
		}

		// No script, for a part that holds no letters yet.
		INVALID :: [4]u8{0, 0, 0, 0}

		if len(text) == 0 {
			return
		}
		// An invalid font shapes nothing.
		font := face_font(&self.face)
		if font == nil {
			return
		}

		ZYYY :: [4]u8{'Z', 'y', 'y', 'y'}
		ZINH :: [4]u8{'Z', 'i', 'n', 'h'}
		ZZZZ :: [4]u8{'Z', 'z', 'z', 'z'}
		is_neutral :: proc(script: [4]u8) -> bool {
			return script == ZYYY || script == ZINH || script == ZZZZ
		}
		rtl := direction == .Right_To_Left

		text_parts := make([dynamic]Text_Part, context.temp_allocator)
		if rtl {
			// A right-to-left run may hold more than one script, such as
			// Hebrew and Arabic. Each script is shaped on its own, so the
			// font applies that script's rules, such as Arabic joining.
			// Spaces, punctuation, and marks belong to the letters before
			// them, or to the first letters.
			for ch, idx in text {
				script := unicode_script(ch)
				part_script := INVALID if is_neutral(script) else script
				last: ^Text_Part
				if len(text_parts) > 0 {
					last = &text_parts[len(text_parts) - 1]
				}
				if last != nil && (part_script == INVALID || last.script == script || last.script == INVALID) {
					if last.script == INVALID {
						last.script = part_script
					}
					last.range.end = idx + 1
				} else {
					append(&text_parts, Text_Part{range = {idx, idx + 1}, script = part_script})
				}
			}
			for &text_part in text_parts {
				if text_part.script == INVALID {
					text_part.script = {'A', 'r', 'a', 'b'}
				}
			}
			// HarfRust returns each part's glyphs in visual order, and the
			// run's later parts lie to the left of its earlier ones.
			slice.reverse(text_parts[:])
		} else {
			for ch, idx in text {
				script := unicode_script(ch)
				last: ^Text_Part
				if len(text_parts) > 0 {
					last = &text_parts[len(text_parts) - 1]
				}
				if last != nil && (last.script == script || script == ZINH) {
					last.range.end = idx + 1
				} else {
					append(&text_parts, Text_Part{range = {idx, idx + 1}, script = script})
				}
			}
		}

		// The buffer and the plans keep copies of `language_`; `language_ref`
		// is nil without a language.
		language_: harfrust.Language
		language_ref: ^harfrust.Language
		if tag, ok := language.?; ok {
			if language_, ok = harfrust.language_make(tag, context.temp_allocator); ok {
				language_ref = &language_
			}
		}
		shaper_font := harfrust.shaper_font_with_scale(harfrust.shaper_font_make(font), SDF_FONT_SIZE * 64)

		buffer := shape_buffer()
		for text_part in text_parts {
			harfrust.buffer_clear(buffer)
			harfrust.buffer_set_direction(buffer, to_direction(direction))
			harfrust.buffer_set_script(buffer, to_script(text_part.script))
			if language_ref != nil {
				harfrust.buffer_set_language(buffer, harfrust.language_clone(language_ref^, buffer.allocator))
			} else {
				harfrust.buffer_set_language(buffer, nil)
			}
			// Each character is a cluster of its own, with no pre- or
			// post-context.
			for c_, cluster in text[text_part.range.start:text_part.range.end] {
				harfrust.buffer_push(buffer, u32(c_), u32(cluster))
			}

			plan := shaper_plan(self, font, text_part.script, direction, language_ref)
			defer support.arc_release(plan)
			// hb_shape cannot fail on a valid buffer; HarfRust only fails on
			// plan/buffer mismatches, which cannot happen here.
			if harfrust.shape(&shaper_font, buffer, {plan = &plan.shape_plan, features = self.features}) != nil {
				continue
			}

			glyph_info := harfrust.buffer_glyph_infos(buffer)
			glyph_pos := harfrust.buffer_glyph_positions(buffer)
			// `reserve` alone would grow the lists by just this run, for every
			// run; many runs are of a character or two.
			if needed := len(shaped.glyphs) + len(glyph_info); needed > cap(shaped.glyphs) {
				reserve(&shaped.glyphs, max(needed, 2 * cap(shaped.glyphs), 4))
			}
			if needed := len(shaped.adjusts) + len(glyph_info); needed > cap(shaped.adjusts) {
				reserve(&shaped.adjusts, max(needed, 2 * cap(shaped.adjusts), 4))
			}
			for i in 0 ..< min(len(glyph_info), len(glyph_pos)) {
				pos := glyph_pos[i]
				append(&shaped.glyphs, Glyph_ID{code = u16(glyph_info[i].glyph_id), font = self.font})
				if direction == .Top_To_Bottom {
					// HarfRust's offsets lead from the glyph's vertical
					// origin, which the layout doesn't use, and its
					// vertical advances point up.
					append(&shaped.adjusts, Glyph_Adjust{advance = f32(-pos.y_advance) / 64.0})
				} else {
					append(
						&shaped.adjusts,
						Glyph_Adjust {
							x_offset = f32(pos.x_offset) / 64.0,
							y_offset = f32(-pos.y_offset) / 64.0,
							advance = f32(pos.x_advance) / 64.0,
						},
					)
				}
			}
		}
	}

	// A direction as HarfRust's.
	@(private = "file", require_results)
	to_direction :: proc(direction: Shape_Direction) -> harfrust.Direction {
		switch direction {
		case .Left_To_Right:
			return .Left_To_Right
		case .Right_To_Left:
			return .Right_To_Left
		case .Top_To_Bottom:
			return .Top_To_Bottom
		}
		return {}
	}

	// A script tag as a HarfRust script.
	@(private = "file", require_results)
	to_script :: proc(tag: [4]u8) -> harfrust.Script {
		return harfrust.script_from_iso15924_tag(font_types.Tag(tag)) or_else harfrust.SCRIPT_UNKNOWN
	}
}
