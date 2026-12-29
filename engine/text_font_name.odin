package mln_engine

// feature: system-fonts
@(require) import "core:strings"

// feature: system-fonts
@(require) import "mln:support"

// What a `text-font` name says about the font it names, such as "Open Sans
// Semibold Italic": a family, a weight and a style. Local fonts are looked
// up by these.

when FEATURE_SYSTEM_FONTS || ODIN_OS == .JS {
	// The parts of a font name.
	@(private)
	Font_Name :: struct {
		// The name without the style words at its end: "Open Sans". The whole
		// name when it has nothing else.
		family: string, // Borrowed: valid while the parsed name is.
		// The OpenType weight (`usWeightClass`) of the last weight word in the
		// name, or 400.
		weight: u16,
		// Whether the name says "Italic" or "Oblique".
		italic: bool,
	}

	@(private = "file")
	Weights_Entry :: struct {
		word:   string,
		weight: u16,
	}

	// The weight words, as whole words of a name in any case, with the weights
	// they name. A later word wins over an earlier one, so "Extra Bold" is 800
	// rather than 700.
	@(private = "file", rodata)
	weights := [17]Weights_Entry {
		{"thin", 100},
		{"hairline", 100},
		{"extra light", 200},
		{"ultra light", 200},
		{"light", 300},
		{"normal", 400},
		{"regular", 400},
		{"medium", 500},
		{"semibold", 600},
		{"demibold", 600},
		{"bold", 700},
		{"extra bold", 800},
		{"ultra bold", 800},
		{"black", 900},
		{"heavy", 900},
		{"extra black", 950},
		{"ultra black", 950},
	}

	// The words that end a name without naming its family.
	@(private = "file", rodata)
	style_words := [22]string {
		"thin",
		"hairline",
		"extra",
		"ultra",
		"semi",
		"demi",
		"extralight",
		"ultralight",
		"light",
		"normal",
		"regular",
		"book",
		"medium",
		"semibold",
		"demibold",
		"bold",
		"extrabold",
		"ultrabold",
		"black",
		"heavy",
		"italic",
		"oblique",
	}

	// Reads `name`, which the result borrows.
	@(private, require_results)
	font_name_parse :: proc(name: string) -> Font_Name {
		lower := support.to_ascii_lowercase(name, context.temp_allocator)
		weight := u16(400)
		#reverse for entry in weights {
			if has_word(lower, entry.word) {
				weight = entry.weight
				break
			}
		}
		italic := has_word(lower, "italic") || has_word(lower, "oblique")
		family := support.trim_end(name)
		for {
			rest, last := support.rsplit_once(family, " ") or_break
			if !is_style_word(last) {
				break
			}
			family = support.trim_end(rest)
		}
		if is_style_word(family) {
			family = support.trim(name)
		}
		return {family = family, weight = weight, italic = italic}
	}

	// Whether `text` is one of `style_words`, in any case.
	@(private = "file", require_results)
	is_style_word :: proc(text: string) -> bool {
		for word in style_words {
			if support.eq_ignore_ascii_case(text, word) {
				return true
			}
		}
		return false
	}

	// Whether `word` is in `text` between word boundaries (`\b` in a regular
	// expression).
	@(private = "file", require_results)
	has_word :: proc(text: string, word: string) -> bool {
		is_word :: proc(c_: u8) -> bool {
			return support.is_ascii_alphanumeric(c_) || c_ == '_'
		}
		for start := 0; start <= len(text); {
			found := strings.index(text[start:], word)
			if found < 0 {
				break
			}
			at := start + found
			end := at + len(word)
			// A word character is ASCII, so the byte beside the match tells.
			if (at == 0 || !is_word(text[at - 1])) && (end == len(text) || !is_word(text[end])) {
				return true
			}
			start = end
		}
		return false
	}
}
