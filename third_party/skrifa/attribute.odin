package mln_third_party_skrifa

// Visual style or 'slope' of a font.
//
// In variable fonts, this can be controlled with the `ital` and `slnt` axes for
// italic and oblique styles, respectively.
//
// See <https://fonts.google.com/knowledge/glossary/style>
Style :: union #no_nil {
	// An upright or "roman" style.
	Style_Normal,
	// Generally a slanted style, originally based on semi-cursive forms.
	// This often has a different structure from the normal style.
	Style_Italic,
	// Oblique (or slanted) style with an optional angle in degrees,
	// counter-clockwise from the vertical.
	Style_Oblique,
}

// An upright or "roman" style.
Style_Normal :: struct {}

// Generally a slanted style.
Style_Italic :: struct {}

// Oblique (or slanted) style with an optional angle in degrees,
// counter-clockwise from the vertical.
Style_Oblique :: distinct Maybe(f32)
