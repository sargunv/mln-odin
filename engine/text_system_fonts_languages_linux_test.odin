#+build linux
#+build !linux:android
#+test
#+private file
package mln_engine

@(require) import "core:slice" // feature: system-fonts
@(require) import "core:testing" // feature: system-fonts

@(require) import "mln:support/testkit" // feature: system-fonts

when FEATURE_SYSTEM_FONTS {
	script :: proc(tag: string) -> string {
		likely, _ := maximized(tag, context.temp_allocator)
		return subtags_of(likely).script
	}

	@(test)
	text__system_fonts__languages__tests__ideographs_take_the_users_cjk_languages_in_order :: proc(t: ^testing.T) {
		testkit.begin(t)
		cjk := ideographic({"en-US", "ja-JP", "zh-Hant"}, context.temp_allocator)
		testing.expect(t, slice.equal(cjk[:], []Ideographic{{"ja-JP", "Jpan"}, {"zh-Hant", "Hant"}}))
		testing.expect_value(t, len(ideographic({"en-US", "de"}, context.temp_allocator)), 0)
	}

	@(test)
	text__system_fonts__languages__tests__a_lookup_takes_the_first_language_that_writes_ideographs :: proc(
		t: ^testing.T,
	) {
		testkit.begin(t)
		testing.expect_value(t, for_lookup({"en-US", "ko-KR", "ja"}), "ko-KR")
		testing.expect_value(t, for_lookup({"hi", "de"}), "hi")
		testing.expect_value(t, for_lookup({}), "")
	}

	@(test)
	text__system_fonts__languages__tests__chinese_writes_the_script_its_tag_or_region_tells :: proc(t: ^testing.T) {
		testkit.begin(t)
		testing.expect_value(t, script("zh"), "Hans")
		testing.expect_value(t, script("zh_CN"), "Hans")
		testing.expect_value(t, script("zh-SG"), "Hans")
		testing.expect_value(t, script("zh_TW"), "Hant")
		testing.expect_value(t, script("zh-HK"), "Hant")
		testing.expect_value(t, script("zh-Hans-HK"), "Hans")
		testing.expect_value(t, script("yue-HK"), "Hant")
		testing.expect_value(t, script("ko"), "Kore")
	}

	@(test)
	text__system_fonts__languages__tests__a_language_the_data_doesnt_know_has_no_script :: proc(t: ^testing.T) {
		testkit.begin(t)
		testing.expect_value(t, script("xx"), "")
		_, ok := maximized("not a tag", context.temp_allocator)
		testing.expect(t, !ok)
	}

	@(test)
	text__system_fonts__languages__tests__subtags_are_read_in_their_places :: proc(t: ^testing.T) {
		testkit.begin(t)
		testing.expect_value(t, subtags_of("zh-Hant-TW-u-co-stroke"), Subtags{"zh", "Hant", "TW"})
		testing.expect_value(t, subtags_of("es-419"), Subtags{"es", "", "419"})
		testing.expect_value(t, subtags_of("en-x-abcd"), Subtags{"en", "", ""})
	}

	@(test)
	port__text__system_fonts__languages__the_environment_names_the_languages_in_order :: proc(t: ^testing.T) {
		testkit.begin(t)
		languages := environment_languages(proc(name: cstring) -> string {
				switch name {
				case "LANGUAGE":
					return "zh_TW:ja"
				case "LC_ALL":
					return "de_DE.UTF-8@euro"
				case "LANG":
					return "ja"
				}
				return ""
			}, context.temp_allocator)
		testing.expect(t, slice.equal(languages[:], []string{"zh-TW", "ja", "de-DE"}))
		none := environment_languages(proc(name: cstring) -> string {return ""}, context.temp_allocator)
		testing.expect_value(t, len(none), 0)
	}
}
