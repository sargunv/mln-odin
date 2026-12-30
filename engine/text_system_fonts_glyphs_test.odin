#+test
#+private file
package mln_engine

@(require) import "core:fmt" // feature: system-fonts
@(require) import "core:strings" // feature: system-fonts
@(require) import "core:sync" // feature: system-fonts
@(require) import "core:testing" // feature: system-fonts

@(require) import "mln:support" // feature: system-fonts
@(require) import "mln:support/testkit" // feature: system-fonts

// Which fonts the system has depends on the machine, so the tests check
// the fonts it finds, and pass with none; they print them.

when FEATURE_SYSTEM_FONTS {
	// Free it with `font_stack_destroy`.
	stack :: proc(names: []string) -> Font_Stack {
		font_stack := make(Font_Stack)
		for name in names {
			append(&font_stack, strings.clone(name))
		}
		return font_stack
	}

	// What `f` finds with the platform's font matcher: nil without one. An `f`
	// without a result is not called without one.
	with_finder :: proc {
		with_finder_value,
		with_finder_plain,
	}

	with_finder_plain :: proc(f: proc(finder: ^Finder, data: $D), data: D) {
		system_ := system()
		if system_.fonts == nil {
			return
		}
		sync.guard(&system_.mutex)
		fonts, _ := &system_.fonts.?
		f(&fonts.finder, data)
	}

	with_finder_value :: proc(f: proc(finder: ^Finder, data: $D) -> $R, data: D) -> Maybe(R) {
		system_ := system()
		if system_.fonts == nil {
			return nil
		}
		sync.guard(&system_.mutex)
		fonts, _ := &system_.fonts.?
		return f(&fonts.finder, data)
	}

	// Free it with `font_candidates_destroy`.
	pick :: proc(finder: ^Finder, name: string, c_: rune) -> [dynamic]Font_Candidate {
		languages := system().preferred[:] if class(c_) == max(u32) else nil
		parsed := font_name_parse(name)
		candidates, _ := picked_fonts(finder, name, &parsed, c_, languages)
		return candidates
	}

	// The glyph that the face chosen for `c_` in `font_stack` maps it to. Free
	// it with `glyph_destroy`.
	chosen_glyph :: proc(t: ^testing.T, font_stack: []string, c_: rune) -> (glyph: Glyph, ok: bool) {
		chooser := system_fonts_create()
		defer font_chooser_release(chooser)
		names := stack(font_stack)
		defer font_stack_destroy(&names)
		face := font_chooser_choose(chooser, &names, []rune{c_}) or_return
		defer font_face_destroy(&face)
		data, has_data := &face.data.?
		if !testing.expect(t, has_data, "a device face holds its file") {
			return
		}
		shaper := shaper_at_style(Glyph_Font(1), font_data_clone(data), f32(face.weight), face.italic)
		defer support.arc_release(shaper)
		id, has_glyph := shaper_glyph_of(shaper, c_)
		if !testing.expectf(t, has_glyph, "no glyph for %v in %s", c_, face.url) {
			return
		}
		return shaper_rasterize_glyph(shaper, id), true
	}

	@(test)
	text__system_fonts__glyphs__tests__a_name_gets_its_family_if_the_system_has_it :: proc(t: ^testing.T) {
		testkit.begin(t)
		with_finder(
			proc(finder: ^Finder, t: ^testing.T) {
				// The family the platform picks for 'a' is one the system has.
				picked := pick(finder, "", 'a')
				defer font_candidates_destroy(&picked)
				if len(picked) == 0 {
					return
				}
				family := picked[0].family
				name := fmt.tprintf("%s Bold", family)
				parsed := font_name_parse(name)
				found, _ := named_fonts(finder, name, &parsed)
				defer font_candidates_destroy(&found)
				fmt.printfln("%s: %v", name, found[:min(len(found), 1)])
				testing.expect(t, len(found) != 0)
				for candidate in found {
					testing.expect(t, support.eq_ignore_ascii_case(candidate.family, family))
				}
				missing := "No Such Font Regular"
				missing_parsed := font_name_parse(missing)
				none, _ := named_fonts(finder, missing, &missing_parsed)
				defer font_candidates_destroy(&none)
				testing.expect_value(t, len(none), 0)
			},
			t,
		)
	}

	// A font the system picked, or a later name's, draws only what the
	// stack's earlier fonts lack, whatever was drawn before.
	@(test)
	text__system_fonts__glyphs__tests__the_stacks_fonts_come_first_in_order :: proc(t: ^testing.T) {
		testkit.begin(t)
		expect_first :: proc(
			t: ^testing.T,
			named: []Maybe(string),
			picked: []string,
			c_: rune,
			want: Maybe(string),
			loc := #caller_location,
		) {
			has :: proc(font: ^string, c_: rune) -> bool {
				return strings.contains_rune(font^, c_)
			}
			found: Maybe(string)
			if font := first_with(named, picked, has, c_); font != nil {
				found = font^
			}
			testing.expect_value(t, found, want, loc = loc)
		}
		ascii: Maybe(string) = "ab"
		broad: Maybe(string) = "abé"
		picked := []string{"abéz"}
		expect_first(t, {ascii, broad}, picked, 'a', "ab")
		expect_first(t, {ascii, broad}, picked, 'é', "abé")
		expect_first(t, {nil, broad}, picked, 'a', "abé")
		expect_first(t, {ascii, broad}, picked, 'z', "abéz")
		expect_first(t, {ascii, broad}, picked, 'q', nil)
	}

	@(test)
	text__system_fonts__glyphs__tests__a_chosen_face_draws_its_character :: proc(t: ^testing.T) {
		testkit.begin(t)
		defer support.run_thread_destructors()
		for c_ in ([]rune{'a', 'ä', 'Ж', 'α', 'א', 'ب', '中', 'あ', '한', 'ሀ'}) {
			for name in ([]string{"", "Open Sans Regular", "Noto Sans Bold"}) {
				glyph, drawn := chosen_glyph(t, {name}, c_)
				if !drawn {
					fmt.printfln("%v for %q: none", c_, name)
					continue
				}
				defer glyph_destroy(&glyph)
				fmt.printfln("%v for %q: %v", c_, name, glyph.metrics)
				testing.expectf(t, glyph.metrics.advance > 0, "%v for %q", c_, name)
				testing.expectf(t, ink(&glyph) > 0, "%v for %q", c_, name)
			}
		}
	}

	// The sum of `glyph`'s coverage.
	ink :: proc(glyph: ^Glyph) -> (sum: u64) {
		for alpha in glyph_bitmap_data(&glyph.bitmap) {
			sum += u64(alpha)
		}
		return
	}

	// A variable font draws at each name's weight, a static family from its
	// file of that weight.
	@(test)
	text__system_fonts__glyphs__tests__a_bold_name_draws_bolder_where_the_system_has_a_bolder_font :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		defer support.run_thread_destructors()

		// The family of the first font the platform picks for `env`'s character,
		// "" for none, in temp memory.
		pick_family :: proc(finder: ^Finder, c_: rune) -> string {
			picked := pick(finder, "", c_)
			defer font_candidates_destroy(&picked)
			return strings.clone(picked[0].family, context.temp_allocator) if len(picked) != 0 else ""
		}
		// The sum of the coverage of `c_`'s glyph for `name`; nil without one.
		chosen_ink :: proc(t: ^testing.T, name: string, c_: rune) -> Maybe(u64) {
			glyph, drawn := chosen_glyph(t, {name}, c_)
			if !drawn {
				return nil
			}
			defer glyph_destroy(&glyph)
			return ink(&glyph)
		}
		// The source of the first font of the family that `name` names, if it has
		// `c_`. Free it with `system_fonts_source_destroy`.
		named :: proc(name: string, c_: rune) -> (source: System_Fonts_Source, ok: bool) {
			found := with_finder(proc(finder: ^Finder, name: string) -> Maybe(System_Fonts_Source) {
					parsed := font_name_parse(name)
					candidates, _ := named_fonts(finder, name, &parsed)
					defer font_candidates_destroy(&candidates)
					if len(candidates) == 0 {
						return nil
					}
					return system_fonts_source_clone(&candidates[0].source)
				}, name)
			flattened := found.? or_else nil
			source = flattened.? or_return
			if !has_char(&source, c_) {
				system_fonts_source_destroy(&source)
				return
			}
			return source, true
		}

		for c_ in ([]rune{'a', 'Ж', 'α', 'א', 'ب'}) {
			family := with_finder(pick_family, c_).? or_else ""
			if family == "" do continue
			regular, bold := fmt.tprintf("%s Regular", family), fmt.tprintf("%s Bold", family)
			regular_source, has_regular := named(regular, c_)
			defer if has_regular {
				system_fonts_source_destroy(&regular_source)
			}
			bold_source, has_bold := named(bold, c_)
			defer if has_bold {
				system_fonts_source_destroy(&bold_source)
			}
			if !has_regular || !has_bold do continue
			// A bolder face of its own for bold, or a variable font that goes
			// bolder than regular.
			bolder: bool
			if system_fonts_source_equal(&bold_source, &regular_source) {
				min_, max_, variable := weight_axis(&bold_source)
				bolder = variable && max_ > support.max_num(min_, 400.0)
			} else {
				bold_class, bold_ok := weight_class(&bold_source)
				regular_class, regular_ok := weight_class(&regular_source)
				bolder = bold_ok && regular_ok && bold_class > regular_class
			}
			regular_ink, bold_ink := chosen_ink(t, regular, c_), chosen_ink(t, bold, c_)
			fmt.printfln("%v: %v, %v from %v", c_, regular_ink, bold_ink, bold_source)
			if bolder {
				// nil is less than any ink.
				bold_sum, bold_drawn := bold_ink.?
				regular_sum, regular_drawn := regular_ink.?
				testing.expectf(t, bold_drawn && (!regular_drawn || bold_sum > regular_sum), "%v in %s", c_, family)
			}
		}
	}

	// A generic name names a family wherever it is in a stack: the one the
	// platform's matcher picks for it, or the one its browser draws it in.
	@(test)
	text__system_fonts__glyphs__tests__a_generic_name_names_a_family :: proc(t: ^testing.T) {
		testkit.begin(t)
		with_finder(proc(finder: ^Finder, t: ^testing.T) {
				picked := pick(finder, "", 'a')
				defer font_candidates_destroy(&picked)
				has_fonts := len(picked) != 0
				for name in ([]string{"serif", "sans-serif Bold", "monospace", "system-ui"}) {
					parsed := font_name_parse(name)
					found, _ := named_fonts(finder, name, &parsed)
					defer font_candidates_destroy(&found)
					fmt.printfln("%s: %v", name, found[:min(len(found), 1)])
					testing.expectf(t, !has_fonts || len(found) != 0, "%s", name)
					if named_family, ok := family(parsed.family); ok {
						testing.expectf(
							t,
							len(found) != 0 && support.eq_ignore_ascii_case(found[0].family, named_family),
							"%s",
							name,
						)
					}
				}
			}, t)
	}

	@(test)
	text__system_fonts__glyphs__tests__cjk_characters_share_a_class :: proc(t: ^testing.T) {
		testkit.begin(t)
		testing.expect_value(t, class('中'), class('あ'))
		testing.expect_value(t, class('中'), class('한'))
		testing.expect_value(t, class('a'), class('ä'))
		testing.expect(t, class('a') != class('Ж'))
	}

	// The url of the font that `chooser` has for `cluster`, in temp memory; ""
	// for none.
	chosen_url :: proc(chooser: ^Font_Chooser, font_stack: ^Font_Stack, cluster: []rune) -> string {
		face, chosen := font_chooser_choose(chooser, font_stack, cluster)
		if !chosen {
			return ""
		}
		defer font_face_destroy(&face)
		return strings.clone(face.url, context.temp_allocator)
	}

	// A cluster that no font draws whole gets its character's font, however often
	// it is asked for, and an unassigned character alone gets none.
	@(test)
	port__text__system_fonts__glyphs__a_mark_no_font_draws_goes_with_its_character :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_service(t, HAS_FONT_MATCHER, "a font matcher") {
			return
		}
		chooser := system_fonts_create()
		defer font_chooser_release(chooser)
		names := stack({"No Such Font", " ", "Helvetica Bold"})
		defer font_stack_destroy(&names)
		// Helvetica on Apple's platforms, elsewhere the font that the machine has
		// for Latin; and a character that no font has, where GNU Unifont has the
		// unassigned ones.
		latin, unassigned := "font://Helvetica-Bold", '\u0378'
		when ODIN_OS != .Darwin {
			latin, unassigned = chosen_url(chooser, &names, {'a'}), '\U0010ffff'
			if latin == "" {
				return
			}
		}
		for _ in 0 ..< 2 {
			testing.expect_value(t, chosen_url(chooser, &names, {}), "")
			testing.expect_value(t, chosen_url(chooser, &names, {unassigned}), "")
			testing.expect_value(t, chosen_url(chooser, &names, {'a'}), latin)
			testing.expect_value(t, chosen_url(chooser, &names, {'a', unassigned}), latin)
			testing.expect_value(t, chosen_url(chooser, &names, {'a', '\u0301'}), latin)
			// The font of its own that the system picks for it is found again.
			ideograph := chosen_url(chooser, &names, {'\u4e2d'})
			when ODIN_OS == .Darwin {
				testing.expect(t, ideograph != "" && ideograph != latin)
			}
			testing.expect_value(t, chosen_url(chooser, &names, {'\u4e2d', unassigned}), ideograph)
		}
	}
}
