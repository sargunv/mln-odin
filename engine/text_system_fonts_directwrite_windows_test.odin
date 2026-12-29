#+build windows
#+test
#+private file
package mln_engine

@(require) import "core:testing" // feature: system-fonts

@(require) import "mln:support/testkit" // feature: system-fonts

when FEATURE_SYSTEM_FONTS {
	query :: proc(probe: rune, languages: []string) -> Query {
		return {probe = probe, languages = languages, weight = 400}
	}

	// The process's matcher, which fails the test when there is none.
	matcher :: proc(t: ^testing.T) -> (fallback: Direct_Write) {
		ok: bool
		fallback, ok = direct_write_make()
		if !ok {
			testing.fail_now(t, "DirectWrite's font fallback")
		}
		return
	}

	@(test)
	text__system_fonts__directwrite__tests__every_script_has_a_font_that_draws_it :: proc(t: ^testing.T) {
		testkit.begin(t)
		fallback := matcher(t)
		defer direct_write_destroy(&fallback)
		for script in scripts {
			query_ := query(script.probe, {script.language})
			found := direct_write_candidates(&fallback, &query_)
			defer font_candidates_destroy(&found)
			if testing.expectf(t, len(found) > 0, "no font for %04X", script.probe) {
				testing.expectf(
					t,
					has_char(&found[0].source, script.probe),
					"%s for %04X",
					found[0].family,
					script.probe,
				)
			}
		}
	}

	@(test)
	text__system_fonts__directwrite__tests__ideographs_take_a_font_for_the_users_language :: proc(t: ^testing.T) {
		testkit.begin(t)
		fallback := matcher(t)
		defer direct_write_destroy(&fallback)
		first :: proc(t: ^testing.T, fallback: ^Direct_Write, languages: []string) -> [dynamic]Font_Candidate {
			query_ := query('中', languages)
			found := direct_write_candidates(fallback, &query_)
			if len(found) == 0 {
				testing.fail_now(t, "no font for an ideograph")
			}
			return found
		}
		japanese := first(t, &fallback, {"ja-JP"})
		defer font_candidates_destroy(&japanese)
		chinese := first(t, &fallback, {"zh-CN"})
		defer font_candidates_destroy(&chinese)
		testing.expect(t, !system_fonts_source_equal(&japanese[0].source, &chinese[0].source))
		// The first language that writes ideographs, after one that doesn't.
		mixed := first(t, &fallback, {"en-US", "ja-JP"})
		defer font_candidates_destroy(&mixed)
		testing.expect(t, system_fonts_source_equal(&mixed[0].source, &japanese[0].source))
	}

	// A family that the system has comes back by its name, and a generic name as the
	// family that Edge draws it in.
	@(test)
	port__text__system_fonts__directwrite__a_family_is_found_by_its_name :: proc(t: ^testing.T) {
		testkit.begin(t)
		fallback := matcher(t)
		defer direct_write_destroy(&fallback)
		for case_ in ([][2]string{{"arial", "Arial"}, {"monospace", "Consolas"}, {"system-ui", "Segoe UI"}}) {
			query_ := query('a', {})
			query_.family = case_[0]
			found, weight := finder_named(&fallback, &query_)
			defer font_candidates_destroy(&found)
			testing.expect_value(t, weight, 400)
			if testing.expect_value(t, len(found), 1) {
				testing.expect_value(t, found[0].family, case_[1])
			}
		}
		// Another family has the character, but isn't the one asked for.
		query_ := query('a', {})
		query_.family = "No Such Family"
		found, _ := finder_named(&fallback, &query_)
		defer font_candidates_destroy(&found)
		testing.expect_value(t, len(found), 0)
	}
}
