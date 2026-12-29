package mln_third_party_skrifa

// Support for applying embedded hinting instructions.

// Defines the target settings for hinting.
//
// The default is `target_default()`; the zero value is `Target_Mono`.
Target :: union #no_nil {
	// Strong hinting style that should only be used for aliased, monochromatic
	// rasterization.
	//
	// Corresponds to `FT_LOAD_TARGET_MONO` in FreeType.
	Target_Mono,
	// Hinting style that is suitable for anti-aliased rasterization.
	//
	// Corresponds to the non-monochrome load targets in FreeType. See
	// `Smooth_Mode` for more detail.
	Target_Smooth,
}

// Strong hinting style that should only be used for aliased, monochromatic
// rasterization.
Target_Mono :: struct {}

// Hinting style that is suitable for anti-aliased rasterization.
Target_Smooth :: struct {
	// The basic mode for smooth hinting.
	//
	// Defaults to `.Normal`.
	mode:                    Smooth_Mode,
	// If true, TrueType bytecode may assume that the resulting outline
	// will be rasterized with supersampling in the vertical direction.
	//
	// When this is enabled, ClearType fonts will often generate wider
	// horizontal stems that may lead to blurry images when rendered with
	// an analytical area rasterizer (such as the one in FreeType).
	//
	// The effect of this setting is to control the "ClearType symmetric
	// rendering bit" of the TrueType `GETINFO` instruction. For more
	// detail, see this issue: https://github.com/googlefonts/fontations/issues/1080.
	//
	// FreeType has no corresponding setting and behaves as if this is
	// always enabled.
	//
	// This only applies to the TrueType interpreter.
	//
	// Defaults to `true`.
	symmetric_rendering:     bool,
	// If true, prevents adjustment of the outline in the horizontal
	// direction and preserves inter-glyph spacing.
	//
	// This is useful for performing layout without concern that hinting
	// will modify the advance width of a glyph. Specifically, it means
	// that layout will not require evaluation of glyph outlines.
	//
	// FreeType has no corresponding setting and behaves as if this is
	// always disabled.
	//
	// This applies to the TrueType interpreter and the automatic hinter.
	//
	// Defaults to `false`.
	preserve_linear_metrics: bool,
}

// The target of `Smooth_Mode.Normal`.
target_default :: proc() -> Target {
	return target_from_smooth_mode(.Normal)
}

// Mode selector for a smooth hinting target.
Smooth_Mode :: enum u8 {
	// The standard smooth hinting mode.
	//
	// Corresponds to `FT_LOAD_TARGET_NORMAL` in FreeType.
	Normal,
	// Hinting with a lighter touch, typically meaning less aggressive
	// adjustment in the horizontal direction.
	//
	// Corresponds to `FT_LOAD_TARGET_LIGHT` in FreeType.
	Light,
	// Hinting that is optimized for subpixel rendering with horizontal LCD
	// layouts.
	//
	// Corresponds to `FT_LOAD_TARGET_LCD` in FreeType.
	Lcd,
	// Hinting that is optimized for subpixel rendering with vertical LCD
	// layouts.
	//
	// Corresponds to `FT_LOAD_TARGET_LCD_V` in FreeType.
	Vertical_Lcd,
}

// The target of a smooth mode, with symmetric rendering.
target_from_smooth_mode :: proc(value: Smooth_Mode) -> Target {
	return Target_Smooth{mode = value, symmetric_rendering = true}
}

// Internal helpers for deriving various flags from the mode which
// change the behavior of certain instructions.
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttgload.c#L2222>

@(private)
target_is_smooth :: proc(self: Target) -> bool {
	_, ok := self.(Target_Smooth)
	return ok
}

@(private)
target_is_grayscale_cleartype :: proc(self: Target) -> bool {
	t, ok := self.(Target_Smooth)
	return ok && (t.mode == .Normal || t.mode == .Light)
}

@(private)
target_is_light :: proc(self: Target) -> bool {
	t, ok := self.(Target_Smooth)
	return ok && t.mode == .Light
}

@(private)
target_is_lcd :: proc(self: Target) -> bool {
	t, ok := self.(Target_Smooth)
	return ok && t.mode == .Lcd
}

@(private)
target_is_vertical_lcd :: proc(self: Target) -> bool {
	t, ok := self.(Target_Smooth)
	return ok && t.mode == .Vertical_Lcd
}

@(private)
target_symmetric_rendering :: proc(self: Target) -> bool {
	t, ok := self.(Target_Smooth)
	return ok && t.symmetric_rendering
}

@(private)
target_preserve_linear_metrics :: proc(self: Target) -> bool {
	t, ok := self.(Target_Smooth)
	return ok && t.preserve_linear_metrics
}
