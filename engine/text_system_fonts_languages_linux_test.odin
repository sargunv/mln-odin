#+build linux
#+build !linux:android
#+test
#+private file
package mln_engine

@(require) import "core:slice" // feature: system-fonts
@(require) import "core:testing" // feature: system-fonts

@(require) import "mln:support/testkit" // feature: system-fonts

when FEATURE_SYSTEM_FONTS {
	@(test)
	port__text__system_fonts__languages__the_environment_names_the_languages_in_order :: proc(t: ^testing.T) {
		testkit.begin(t)
		languages := environment_languages(proc(name: string) -> string {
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
		none := environment_languages(proc(name: string) -> string {return ""}, context.temp_allocator)
		testing.expect_value(t, len(none), 0)
	}
}
