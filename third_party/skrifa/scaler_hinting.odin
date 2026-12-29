package mln_third_party_skrifa

// Hinting configuration for a `Scaler_Font`.

// The rasterization target for a hinted outline.
Raster_Target :: enum u8 {
	// One bit per pixel with no antialiasing. Hinting is strong and rounds
	// in both directions.
	Mono,
	// Grayscale antialiasing.
	Normal,
	// Grayscale antialiasing with lighter hinting. There is less adjustment
	// in the horizontal direction, and the automatic hinter moves points
	// only vertically.
	Light,
	// Subpixel rendering on a display whose subpixels run horizontally.
	Lcd,
	// Subpixel rendering on a display whose subpixels run vertically.
	Vertical_Lcd,
}

// The hinting engine a scaler runs.
//
// `Hint_Options` asks for an engine, and the font decides which one runs:
// `HINT_OPTIONS_AUTO_FALLBACK` runs the font's own hints where they are
// worth running and the automatic hinter otherwise, and a font that needs
// its instructions for correct contours always runs them.
Hint_Engine :: enum u8 {
	// The font's TrueType instructions.
	True_Type,
	// The font's PostScript hints.
	Post_Script,
	// The automatic hinter.
	Auto,
}

// The hinting engine requested by a configuration.
@(private)
Engine_Request :: enum u8 {
	// The font's own instructions.
	Interpreter,
	// The interpreter if the font has instructions, and the automatic hinter
	// otherwise.
	Auto_Fallback,
	// The automatic hinter.
	Auto,
}

// Hinting configuration for a `Scaler_Font`.
Hint_Options :: struct {
	engine:                  Engine_Request,
	target:                  Raster_Target,
	// Whether the interpreter keeps the classic behavior rather than the
	// enhanced one. With it, every glyph is grid fitted, the symmetric rendering
	// bit of `GETINFO` follows `symmetric_rendering` alone, and horizontal moves
	// round to whole pixels.
	//
	// The setting also chooses when an advance comes from the `hdmx` table.
	// By default, as in FreeType, the table is read at the size rounded to
	// a whole pixel and ignored for a font that `post` marks as fixed
	// pitch. With the classic behavior, it is read only at a whole pixel
	// size, for any font.
	//
	// See <https://github.com/googlefonts/fontations/issues/2112>.
	classic_cleartype:       bool,
	symmetric_rendering:     bool,
	preserve_linear_metrics: bool,
	pedantic:                bool,
}

// A configuration that chooses the engine based on the font, with a grayscale
// target.
//
// Uses the font's own instructions when it has any, and the automatic hinter
// otherwise. A TrueType font with no glyph, font or control value program is
// autohinted.
HINT_OPTIONS_AUTO_FALLBACK :: Hint_Options {
	engine                  = .Auto_Fallback,
	target                  = .Normal,
	classic_cleartype       = false,
	symmetric_rendering     = true,
	preserve_linear_metrics = false,
	pedantic                = false,
}

// Creates the defaults for a grayscale target that uses `engine`.
@(private)
hint_options_with_engine :: proc(engine: Engine_Request) -> Hint_Options {
	return {engine = engine, target = .Normal, symmetric_rendering = true}
}

// Returns the target in the form the hinting engines use.
@(private)
hint_options_outline_target :: proc(self: Hint_Options) -> Target {
	mode: Smooth_Mode
	switch self.target {
	case .Mono:
		return Target_Mono{}
	case .Normal:
		mode = .Normal
	case .Light:
		mode = .Light
	case .Lcd:
		mode = .Lcd
	case .Vertical_Lcd:
		mode = .Vertical_Lcd
	}
	return Target_Smooth {
		mode = mode,
		symmetric_rendering = self.symmetric_rendering,
		preserve_linear_metrics = self.preserve_linear_metrics,
	}
}
