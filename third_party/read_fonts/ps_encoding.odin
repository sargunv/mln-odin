package mln_third_party_read_fonts

// Predefined encodings.
//
// This maps font specific character codes to string ids.
//
// See "Glyph Organization" at <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5176.CFF.pdf#page=18>
// for an explanation of how charsets, encodings and glyphs are related.

// Predefined encodings for Adobe CFF and Type1 fonts.
//
// Encodings map character codes to glyph names.
//
// See
// <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5176.CFF.pdf#page=37>.
Predefined_Encoding :: enum u8 {
	Standard,
	Expert,
	Iso_Latin1,
}

// Converts a character code to the associated glyph name according to
// the selected encoding. The name is static data.
predefined_encoding_name :: proc "contextless" (self: Predefined_Encoding, code: u8) -> string {
	code_ix := int(code)
	// All arrays have 256 entries so code is guaranteed to be in bounds
	sid: u16
	switch self {
	case .Standard:
		sid = u16(standard_encoding[code_ix])
	case .Expert:
		sid = expert_encoding[code_ix]
	case .Iso_Latin1:
		// The standard string set is missing names for non breaking
		// space and soft hyphen so catch these here and return names
		// from the Adobe Glyph List.
		//
		// nonbreakingspace;00A0
		// softhyphen;00AD
		//
		// See <https://github.com/adobe-type-tools/agl-aglfn/blob/4036a9ca80a62f64f9de4f7321a9a045ad0ecfd6/glyphlist.txt>
		switch code_ix {
		case 0x00A0:
			return "nonbreakingspace"
		case 0x00AD:
			return "softhyphen"
		case:
			sid = iso_latin1_encoding[code_ix]
		}
	}
	if int(sid) < len(standard_strings) {
		return standard_strings[sid]
	}
	return ""
}

// Returns the string id for the given character code; `ok` is false for the ISO
// Latin-1 encoding, some of whose names have none.
predefined_encoding_sid :: proc "contextless" (self: Predefined_Encoding, code: u8) -> (sid: Sid, ok: bool) {
	switch self {
	case .Standard:
		return Sid(standard_encoding[code]), true
	case .Expert:
		return Sid(expert_encoding[code]), true
	case .Iso_Latin1:
	}
	return
}

// See "Standard" encoding at <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5176.CFF.pdf#page=37>
// for this particular mapping.
// odinfmt: disable
@(private, rodata)
standard_encoding := [256]u8 {
	  0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,
	  0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,
	  1,   2,   3,   4,   5,   6,   7,   8,   9,  10,  11,  12,  13,  14,  15,  16,
	 17,  18,  19,  20,  21,  22,  23,  24,  25,  26,  27,  28,  29,  30,  31,  32,
	 33,  34,  35,  36,  37,  38,  39,  40,  41,  42,  43,  44,  45,  46,  47,  48,
	 49,  50,  51,  52,  53,  54,  55,  56,  57,  58,  59,  60,  61,  62,  63,  64,
	 65,  66,  67,  68,  69,  70,  71,  72,  73,  74,  75,  76,  77,  78,  79,  80,
	 81,  82,  83,  84,  85,  86,  87,  88,  89,  90,  91,  92,  93,  94,  95,   0,
	  0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,
	  0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,
	  0,  96,  97,  98,  99, 100, 101, 102, 103, 104, 105, 106, 107, 108, 109, 110,
	  0, 111, 112, 113, 114,   0, 115, 116, 117, 118, 119, 120, 121, 122,   0, 123,
	  0, 124, 125, 126, 127, 128, 129, 130, 131,   0, 132, 133,   0, 134, 135, 136,
	137,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,
	  0, 138,   0, 139,   0,   0,   0,   0, 140, 141, 142, 143,   0,   0,   0,   0,
	  0, 144,   0,   0,   0, 145,   0,   0, 146, 147, 148, 149,   0,   0,   0,   0,
}
// odinfmt: enable

// See "Expert" encoding at <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5176.CFF.pdf#page=40>
// for this particular mapping.
// odinfmt: disable
@(private, rodata)
expert_encoding := [256]u16 {
	  0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,
	  0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,
	  1, 229, 230,   0, 231, 232, 233, 234, 235, 236, 237, 238,  13,  14,  15,  99,
	239, 240, 241, 242, 243, 244, 245, 246, 247, 248,  27,  28, 249, 250, 251, 252,
	  0, 253, 254, 255, 256, 257,   0,   0,   0, 258,   0,   0, 259, 260, 261, 262,
	  0,   0, 263, 264, 265,   0, 266, 109, 110, 267, 268, 269,   0, 270, 271, 272,
	273, 274, 275, 276, 277, 278, 279, 280, 281, 282, 283, 284, 285, 286, 287, 288,
	289, 290, 291, 292, 293, 294, 295, 296, 297, 298, 299, 300, 301, 302, 303,   0,
	  0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,
	  0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,
	  0, 304, 305, 306,   0,   0, 307, 308, 309, 310, 311,   0, 312,   0,   0, 313,
	  0,   0, 314, 315,   0,   0, 316, 317, 318,   0,   0,   0, 158, 155, 163, 319,
	320, 321, 322, 323, 324, 325,   0,   0, 326, 150, 164, 169, 327, 328, 329, 330,
	331, 332, 333, 334, 335, 336, 337, 338, 339, 340, 341, 342, 343, 344, 345, 346,
	347, 348, 349, 350, 351, 352, 353, 354, 355, 356, 357, 358, 359, 360, 361, 362,
	363, 364, 365, 366, 367, 368, 369, 370, 371, 372, 373, 374, 375, 376, 377, 378,
}
// odinfmt: enable

// Maps ISO Latin-1 byte codes (0-255) to Adobe CFF Standard String IDs (SIDs).
// SIDs are based on the Adobe CFF Specification, Appendix A.
//
// Note that U+00A0 (non breaking space) and U+00AD (soft hyphen) do not have
// corresponding SIDs. These are mapped here to space and hyphen, respectively,
// but are special cased to return correct values in the public API below.
//
// See <https://adobe-type-tools.github.io/font-tech-notes/pdfs/5176.CFF.pdf>
// odinfmt: disable
@(private, rodata)
iso_latin1_encoding := [256]u16 {
	  0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,
	  0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,
	  1,   2,   3,   4,   5,   6,   7, 104,   9,  10,  11,  12,  13,  14,  15,  16,
	 17,  18,  19,  20,  21,  22,  23,  24,  25,  26,  27,  28,  29,  30,  31,  32,
	 33,  34,  35,  36,  37,  38,  39,  40,  41,  42,  43,  44,  45,  46,  47,  48,
	 49,  50,  51,  52,  53,  54,  55,  56,  57,  58,  59,  60,  61,  62,  63,  64,
	 65,  66,  67,  68,  69,  70,  71,  72,  73,  74,  75,  76,  77,  78,  79,  80,
	 81,  82,  83,  84,  85,  86,  87,  88,  89,  90,  91,  92,  93,  94,  95,   0,
	  0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,
	  0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,   0,
	  1,  96,  97,  98, 103, 100, 160, 102, 131, 170, 139, 106, 151,  14, 165, 128,
	161, 156, 164, 169, 125, 152, 115, 114, 133, 150, 143, 120, 158, 155, 163, 123,
	174, 171, 172, 176, 173, 175, 138, 177, 181, 178, 179, 180, 185, 182, 183, 184,
	154, 186, 190, 187, 188, 191, 189, 168, 141, 196, 193, 194, 195, 197, 157, 149,
	203, 200, 201, 205, 202, 204, 144, 206, 210, 207, 208, 209, 214, 211, 212, 213,
	167, 215, 219, 216, 217, 220, 218, 159, 147, 225, 222, 223, 224, 226, 162, 227,
}
// odinfmt: enable
