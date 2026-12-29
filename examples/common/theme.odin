package mln_examples_common

// Shared Survey Ink design tokens read from `examples/common/tokens.json` so
// the web (Tailwind v4) and desktop shells share one palette.

import "core:math"
import "core:sync"
import "mln:support"
import serde_json "mln:third_party/serde_json"

// Raw JSON of `examples/common/tokens.json`.
TOKENS_JSON :: #load("../../upstream/examples/common/tokens.json", string)

// Parsed RGBA color (`0..=255`).
Rgba :: struct {
	r: u8,
	g: u8,
	b: u8,
	a: u8,
}

@(require_results)
rgba_with_alpha :: proc(self: Rgba, a: u8) -> Rgba {
	result := self
	result.a = a
	return result
}

// One polarity (light or dark) of the Survey Ink palette.
Palette :: struct {
	paper:       Rgba,
	well:        Rgba,
	surface:     Rgba,
	ink:         Rgba,
	ink_muted:   Rgba,
	rule:        Rgba,
	accent:      Rgba,
	accent_text: Rgba,
	signal:      Rgba,
}

// Both polarities of the Survey Ink palette.
Theme_Tokens :: struct {
	light: Palette,
	dark:  Palette,
}

@(require_results)
theme_tokens_for_dark :: proc(self: ^Theme_Tokens, dark: bool) -> Palette {
	return self.dark if dark else self.light
}

// One polarity as `tokens.json` has it, under the camelCase of each field's
// name.
//
// It holds no allocator: `raw_palette_destroy` takes that of its strings.
// derive(Json)
@(private)
Raw_Palette :: struct {
	paper:       string, // Owned.
	paper_alpha: f32 `json:"paperAlpha"`,
	well:        string, // Owned.
	surface:     string, // Owned.
	ink:         string, // Owned.
	ink_muted:   string `json:"inkMuted"`, // Owned.
	rule:        string, // Owned.
	accent:      string, // Owned.
	accent_text: string `json:"accentText"`, // Owned.
	signal:      string, // Owned.
}

// Frees the strings, which came from `allocator`.
@(private)
raw_palette_destroy :: proc(self: ^Raw_Palette, allocator := context.allocator) {
	delete(self.paper, allocator)
	delete(self.well, allocator)
	delete(self.surface, allocator)
	delete(self.ink, allocator)
	delete(self.ink_muted, allocator)
	delete(self.rule, allocator)
	delete(self.accent, allocator)
	delete(self.accent_text, allocator)
	delete(self.signal, allocator)
	self^ = {}
}

// `tokens.json`.
//
// It holds no allocator: `raw_tokens_destroy` takes that of its strings.
// derive(Json)
@(private)
Raw_Tokens :: struct {
	light: Raw_Palette, // Owned.
	dark:  Raw_Palette, // Owned.
}

// Frees both palettes' strings, which came from `allocator`.
@(private)
raw_tokens_destroy :: proc(self: ^Raw_Tokens, allocator := context.allocator) {
	raw_palette_destroy(&self.light, allocator)
	raw_palette_destroy(&self.dark, allocator)
	self^ = {}
}

@(private = "file")
parse_hex :: proc(hex_: string) -> Rgba {
	hex_digits := support.trim_start_matches(support.trim(hex_), "#")
	if len(hex_digits) == 6 {
		r, r_ok := support.parse_int_radix(u8, hex_digits[0:2], 16)
		g, g_ok := support.parse_int_radix(u8, hex_digits[2:4], 16)
		b, b_ok := support.parse_int_radix(u8, hex_digits[4:6], 16)
		if r_ok && g_ok && b_ok {
			return Rgba{r = r, g = g, b = b, a = 255}
		}
	}
	return Rgba{r = 128, g = 128, b = 128, a = 255}
}

@(private = "file")
build_palette :: proc(raw: ^Raw_Palette) -> Palette {
	paper_a := support.saturating_cast(u8, math.round(support.clamp_nan(raw.paper_alpha, 0.0, 1.0) * 255.0))
	return Palette {
		paper = rgba_with_alpha(parse_hex(raw.paper), paper_a),
		well = parse_hex(raw.well),
		surface = parse_hex(raw.surface),
		ink = parse_hex(raw.ink),
		ink_muted = parse_hex(raw.ink_muted),
		rule = parse_hex(raw.rule),
		accent = parse_hex(raw.accent),
		accent_text = parse_hex(raw.accent_text),
		signal = parse_hex(raw.signal),
	}
}

// The palettes of `TOKENS_JSON`, read once. They own no memory.
@(private = "file")
theme_tokens: struct {
	once:   sync.Once,
	tokens: Theme_Tokens,
}

// Returns the shared Survey Ink palette tokens. Borrowed: valid for the
// process.
@(require_results)
tokens :: proc() -> ^Theme_Tokens {
	sync.once_do(&theme_tokens.once, proc() {
		allocator := support.process_allocator()
		raw, err := serde_json.read_document(string(TOKENS_JSON), raw_tokens_from_json, allocator)
		defer raw_tokens_destroy(&raw, allocator)
		assert(err == nil, "examples/common/tokens.json is valid JSON")
		theme_tokens.tokens = Theme_Tokens {
			light = build_palette(&raw.light),
			dark  = build_palette(&raw.dark),
		}
	})
	return &theme_tokens.tokens
}
