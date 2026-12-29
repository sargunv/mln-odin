#+test
#+private file
package mln_engine

@(require) import "core:testing" // feature: system-fonts
@(require) import "mln:support/testkit" // feature: system-fonts

when FEATURE_SYSTEM_FONTS {
	name :: proc(family: string, weight: u16, italic: bool) -> Font_Name {
		return {family = family, weight = weight, italic = italic}
	}

	@(test)
	text__font_name__tests__a_name_is_a_family_and_a_style :: proc(t: ^testing.T) {
		testkit.begin(t)
		testing.expect_value(t, font_name_parse("Open Sans Regular"), name("Open Sans", 400, false))
		testing.expect_value(t, font_name_parse("Open Sans Semibold Italic"), name("Open Sans", 600, true))
		testing.expect_value(t, font_name_parse("Noto Sans CJK JP Bold"), name("Noto Sans CJK JP", 700, false))
		testing.expect_value(t, font_name_parse("Roboto Extra Bold"), name("Roboto", 800, false))
		testing.expect_value(t, font_name_parse("Arial Unicode MS Regular"), name("Arial Unicode MS", 400, false))
		testing.expect_value(t, font_name_parse("Metropolis Black Oblique"), name("Metropolis", 900, true))
	}

	@(test)
	text__font_name__tests__a_name_without_a_style_is_its_family :: proc(t: ^testing.T) {
		testkit.begin(t)
		testing.expect_value(t, font_name_parse("Helvetica"), name("Helvetica", 400, false))
		testing.expect_value(t, font_name_parse("Bold"), name("Bold", 700, false))
	}

	@(test)
	text__font_name__tests__style_words_inside_a_family_stay :: proc(t: ^testing.T) {
		testkit.begin(t)
		testing.expect_value(t, font_name_parse("Boldonse Regular"), name("Boldonse", 400, false))
		testing.expect_value(t, font_name_parse("Light Sans Bold"), name("Light Sans", 700, false))
	}

	// Words end where a letter, a digit or `_` doesn't, and only the words
	// after the last space are the style's.
	@(test)
	port__text__font_name__odd_names_read_as_in_rust :: proc(t: ^testing.T) {
		testkit.begin(t)
		testing.expect_value(t, font_name_parse("x_bold"), name("x_bold", 400, false))
		testing.expect_value(t, font_name_parse("caf\u00e9bold"), name("caf\u00e9bold", 700, false))
		testing.expect_value(t, font_name_parse("Bold2 Sans"), name("Bold2 Sans", 400, false))
		testing.expect_value(t, font_name_parse(" Helvetica  Bold "), name(" Helvetica", 700, false))
		testing.expect_value(t, font_name_parse("Ultra Light  oblique"), name("Ultra Light  oblique", 300, true))
		testing.expect_value(t, font_name_parse("Extra Black"), name("Extra Black", 950, false))
		testing.expect_value(t, font_name_parse("A B Semi Bold"), name("A B", 700, false))
		testing.expect_value(t, font_name_parse("Sans BOLD\u00a0"), name("Sans", 700, false))
		testing.expect_value(t, font_name_parse(""), name("", 400, false))
		testing.expect_value(t, font_name_parse("Bold "), name("Bold", 700, false))
		testing.expect_value(t, font_name_parse("Demi"), name("Demi", 400, false))
		testing.expect_value(t, font_name_parse("Thin Hairline"), name("Thin Hairline", 100, false))
	}
}
