#+test
#+private file
package mln_examples_common

import "core:fmt"
import "core:testing"
import "mln:support/testkit"
import serde_json "mln:third_party/serde_json"

@(test)
theme__tests__tokens_parse_for_both_polarities :: proc(t: ^testing.T) {
	testkit.begin(t)
	theme := tokens()
	testing.expect_value(t, theme.light.accent, Rgba{r = 0x0F, g = 0x5C, b = 0x99, a = 255})
	testing.expect_value(t, theme.dark.accent, Rgba{r = 0x4F, g = 0xA3, b = 0xE3, a = 255})
	testing.expect(t, theme.light.paper.a > 200)
	testing.expect(t, theme.dark.paper.a > 200)
}

@(test)
port__theme__each_token_is_its_color_in_the_file :: proc(t: ^testing.T) {
	testkit.begin(t)
	document, err := serde_json.from_str(TOKENS_JSON, context.temp_allocator)
	testing.expect(t, err == nil)
	for dark in ([2]bool{false, true}) {
		file := serde_json.value_index(document, "dark" if dark else "light")
		palette := theme_tokens_for_dark(tokens(), dark)
		// `paper` with 0.94 and 0.92 of 255.
		testing.expect_value(t, palette.paper.a, 235 if dark else 240)
		palette.paper.a = 255
		Token :: struct {
			name:  string,
			color: Rgba,
		}
		for token in ([?]Token{{"paper", palette.paper}, {"well", palette.well}, {"surface", palette.surface}, {"ink", palette.ink}, {"inkMuted", palette.ink_muted}, {"rule", palette.rule}, {"accent", palette.accent}, {"accentText", palette.accent_text}, {"signal", palette.signal}}) {
			expected, _ := serde_json.value_as_str(serde_json.value_index(file, token.name))
			c := token.color
			testing.expect_value(t, fmt.tprintf("#%02X%02X%02X", c.r, c.g, c.b), expected)
			testing.expect_value(t, c.a, 255)
		}
	}
}
