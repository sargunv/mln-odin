package mln_third_party_unicode_linebreak

// Unicode line breaking class.
// derive(Debug)
Break_Class :: enum u8 {
	// Non-tailorable
	// Cause a line break (after)
	Mandatory,
	// Cause a line break (after), except between CR and LF
	Carriage_Return,
	// Cause a line break (after)
	Line_Feed,
	// Prohibit a line break between the character and the preceding character
	Combining_Mark,
	// Cause a line break (after)
	Next_Line,
	// Do not occur in well-formed text
	Surrogate,
	// Prohibit line breaks before and after
	Word_Joiner,
	// Provide a break opportunity
	Zero_Width_Space,
	// Prohibit line breaks before and after
	Non_Breaking_Glue,
	// Enable indirect line breaks
	Space,
	// Prohibit line breaks within joiner sequences
	Zero_Width_Joiner,
	// Break opportunities
	// Provide a line break opportunity before and after the character
	Before_And_After,
	// Generally provide a line break opportunity after the character
	After,
	// Generally provide a line break opportunity before the character
	Before,
	// Provide a line break opportunity after the character, except in numeric context
	Hyphen,
	// Provide a line break opportunity contingent on additional information
	Contingent,
	// Characters prohibiting certain breaks
	// Prohibit line breaks before
	Close_Punctuation,
	// Prohibit line breaks before
	Close_Parenthesis,
	// Prohibit line breaks before
	Exclamation,
	// Allow only indirect line breaks between pairs
	Inseparable,
	// Allow only indirect line breaks before
	Non_Starter,
	// Prohibit line breaks after
	Open_Punctuation,
	// Act like they are both opening and closing
	Quotation,
	// Numeric context
	// Prevent breaks after any and before numeric
	Infix_Separator,
	// Form numeric expressions for line breaking purposes
	Numeric,
	// Do not break following a numeric expression
	Postfix,
	// Do not break in front of a numeric expression
	Prefix,
	// Prevent a break before, and allow a break after
	Symbol,
	// Other characters
	// Act like AL when the resolved EAW is N; otherwise, act as ID
	Ambiguous,
	// Are alphabetic characters or symbols that are used with alphabetic characters
	Alphabetic,
	// Treat as NS or ID for strict or normal breaking.
	Conditional_Japanese_Starter,
	// Do not break from following Emoji Modifier
	Emoji_Base,
	// Do not break from preceding Emoji Base
	Emoji_Modifier,
	// Form Korean syllable blocks
	Hangul_Lv_Syllable,
	// Form Korean syllable blocks
	Hangul_Lvt_Syllable,
	// Do not break around a following hyphen; otherwise act as Alphabetic
	Hebrew_Letter,
	// Break before or after, except in some numeric context
	Ideographic,
	// Form Korean syllable blocks
	Hangul_L_Jamo,
	// Form Korean syllable blocks
	Hangul_V_Jamo,
	// Form Korean syllable blocks
	Hangul_T_Jamo,
	// Keep pairs together. For pairs, break before and after other classes
	Regional_Indicator,
	// Provide a line break opportunity contingent on additional, language-specific context analysis
	Complex_Context,
	// Have as yet unknown line breaking behavior or unassigned code positions
	Unknown,
}

// Ceiling for code points in the Basic Multilingual Place (BMP).
@(private)
BMP_LIMIT: u32 : 0x10000

// Shift size for getting index-3 table offset.
@(private)
SHIFT_3: u32 : 4
// Shift size for getting index-2 table offset.
@(private)
SHIFT_2: u32 : 5 + SHIFT_3
// Shift size for getting index-1 table offset.
@(private)
SHIFT_1: u32 : 5 + SHIFT_2
// Shift size for getting BMP block start.
@(private)
BMP_SHIFT: u32 : 6

@(private)
INDEX_2_BLOCK_LENGTH: u32 : 1 << (SHIFT_1 - SHIFT_2)
@(private)
INDEX_3_BLOCK_LENGTH: u32 : 1 << (SHIFT_2 - SHIFT_3)
@(private)
SMALL_DATA_BLOCK_LENGTH: u32 : 1 << SHIFT_3
@(private)
BMP_DATA_BLOCK_LENGTH: u32 : 1 << BMP_SHIFT

@(private)
ALLOWED_BREAK_BIT: u8 : 0x80
@(private)
MANDATORY_BREAK_BIT: u8 : 0x40

// The pair table's column for the end of the text.
@(private)
EOT: u8 : 43
// The pair table's state at the start of the text.
@(private)
SOT: u8 : 44
