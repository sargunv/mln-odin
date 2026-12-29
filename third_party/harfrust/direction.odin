package mln_third_party_harfrust

// The direction in which text is to be read.
// derive(Debug)
Direction :: enum u8 {
	// Initial, unset direction.
	Invalid,
	// Text is set horizontally from left to right.
	Left_To_Right,
	// Text is set horizontally from right to left.
	Right_To_Left,
	// Text is set vertically from top to bottom.
	Top_To_Bottom,
	// Text is set vertically from bottom to top.
	Bottom_To_Top,
}

@(private)
direction_is_horizontal :: #force_inline proc "contextless" (self: Direction) -> bool {
	return self == .Left_To_Right || self == .Right_To_Left
}

@(private)
direction_is_vertical :: #force_inline proc "contextless" (self: Direction) -> bool {
	return !direction_is_horizontal(self)
}

@(private)
direction_is_forward :: #force_inline proc "contextless" (self: Direction) -> bool {
	return self == .Left_To_Right || self == .Top_To_Bottom
}

@(private)
direction_is_backward :: #force_inline proc "contextless" (self: Direction) -> bool {
	return !direction_is_forward(self)
}

@(private)
direction_reverse :: #force_inline proc "contextless" (self: Direction) -> Direction {
	@(static, rodata)
	reversed := [Direction]Direction {
		.Invalid       = .Invalid,
		.Left_To_Right = .Right_To_Left,
		.Right_To_Left = .Left_To_Right,
		.Top_To_Bottom = .Bottom_To_Top,
		.Bottom_To_Top = .Top_To_Bottom,
	}
	return reversed[self]
}

// The direction `script` is written in; `ok` is false for the scripts
// HarfBuzz leaves without one (https://github.com/harfbuzz/harfbuzz/issues/1000).
@(private)
direction_from_script :: proc "contextless" (script: Script) -> (direction: Direction, ok: bool) {
	// https://docs.google.com/spreadsheets/d/1Y90M0Ie3MUJ6UVCRDOypOtijlMDLNNyyLk36T6iMu0o

	switch script {
	case SCRIPT_ARABIC, // Unicode-1.1 additions
	     SCRIPT_HEBREW,
	     // Unicode-3.0 additions
	     SCRIPT_SYRIAC,
	     SCRIPT_THAANA,
	     // Unicode-4.0 additions
	     SCRIPT_CYPRIOT,
	     // Unicode-4.1 additions
	     SCRIPT_KHAROSHTHI,
	     // Unicode-5.0 additions
	     SCRIPT_PHOENICIAN,
	     SCRIPT_NKO,
	     // Unicode-5.1 additions
	     SCRIPT_LYDIAN,
	     // Unicode-5.2 additions
	     SCRIPT_AVESTAN,
	     SCRIPT_IMPERIAL_ARAMAIC,
	     SCRIPT_INSCRIPTIONAL_PAHLAVI,
	     SCRIPT_INSCRIPTIONAL_PARTHIAN,
	     SCRIPT_OLD_SOUTH_ARABIAN,
	     SCRIPT_OLD_TURKIC,
	     SCRIPT_SAMARITAN,
	     // Unicode-6.0 additions
	     SCRIPT_MANDAIC,
	     // Unicode-6.1 additions
	     SCRIPT_MEROITIC_CURSIVE,
	     SCRIPT_MEROITIC_HIEROGLYPHS,
	     // Unicode-7.0 additions
	     SCRIPT_MANICHAEAN,
	     SCRIPT_MENDE_KIKAKUI,
	     SCRIPT_NABATAEAN,
	     SCRIPT_OLD_NORTH_ARABIAN,
	     SCRIPT_PALMYRENE,
	     SCRIPT_PSALTER_PAHLAVI,
	     // Unicode-8.0 additions
	     SCRIPT_HATRAN,
	     // Unicode-9.0 additions
	     SCRIPT_ADLAM,
	     // Unicode-11.0 additions
	     SCRIPT_HANIFI_ROHINGYA,
	     SCRIPT_OLD_SOGDIAN,
	     SCRIPT_SOGDIAN,
	     // Unicode-12.0 additions
	     SCRIPT_ELYMAIC,
	     // Unicode-13.0 additions
	     SCRIPT_CHORASMIAN,
	     SCRIPT_YEZIDI,
	     // Unicode-14.0 additions
	     SCRIPT_OLD_UYGHUR,
	     // Unicode-16.0 additions
	     SCRIPT_GARAY,
	     // Unicode-17.0 additions
	     SCRIPT_SIDETIC:
		return .Right_To_Left, true

	// https://github.com/harfbuzz/harfbuzz/issues/1000
	case SCRIPT_OLD_HUNGARIAN, SCRIPT_OLD_ITALIC, SCRIPT_RUNIC, SCRIPT_TIFINAGH:
		return {}, false

	case:
		return .Left_To_Right, true
	}
}
