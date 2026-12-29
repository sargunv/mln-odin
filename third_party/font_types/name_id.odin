package mln_third_party_font_types

// Name Identifiers
//
// Although these are treated as u16s in the spec, we choose to represent them
// as a distinct type.

import "base:intrinsics"
import "core:fmt"
import "core:strings"

// Identifier for an informational string (or name).
//
// A set of predefined identifiers exist for accessing names and other various metadata
// about the font: the `NAME_ID_*` constants.
//
// IDs 26 to 255, inclusive, are reserved for future standard names. IDs 256 to 32767,
// inclusive, are reserved for font-specific names such as those referenced by a font's
// layout features.
//
// For more detail, see <https://learn.microsoft.com/en-us/typography/opentype/spec/name#name-ids>
//
// Its default is `NAME_ID_DEFAULT`, not the zero value.
Name_Id :: distinct u16

NAME_ID_DEFAULT :: Name_Id(0xFFFF)

// Copyright notice.
NAME_ID_COPYRIGHT_NOTICE :: Name_Id(0)

// Font family name.
//
// The font family name is used in combination with font subfamily name (ID 2),
// and should be shared among at most four fonts that differ only in weight or style (as described below).
NAME_ID_FAMILY_NAME :: Name_Id(1)

// Font subfamily name.
//
// The font subfamily name is used in combination with font family name (ID 1),
// and distinguishes the fonts in a group with the same font family name. This should be used for style
// and weight variants only (as described below).
NAME_ID_SUBFAMILY_NAME :: Name_Id(2)

// Unique font identifier.
NAME_ID_UNIQUE_ID :: Name_Id(3)

// Full font name that reflects all family and relevant subfamily descriptors.
//
// The full font name is generally a combination of IDs 1 and 2, or of IDs 16 and
// 17, or a similar human-readable variant.
NAME_ID_FULL_NAME :: Name_Id(4)

// Version string.
//
// Should begin with the syntax “Version number.number” (upper case, lower case, or mixed,
// with a space between “Version” and the number).
NAME_ID_VERSION_STRING :: Name_Id(5)

// PostScript name for the font.
//
// ID 6 specifies a string which is used to invoke a PostScript language font
// that corresponds to this OpenType font. When translated to ASCII, the name string must be no longer than 63
// characters and restricted to the printable ASCII subset, codes 33 to 126, except for the 10 characters '[', ']',
// '(', ')', '{', '}', '<', '>', '/', '%'.
NAME_ID_POSTSCRIPT_NAME :: Name_Id(6)

// Trademark; this is used to save any trademark notice/information for this font.
//
// Such information should be based on legal advice. This is distinctly separate from the copyright.
NAME_ID_TRADEMARK :: Name_Id(7)

// Manufacturer name.
NAME_ID_MANUFACTURER :: Name_Id(8)

// Name of the designer of the typeface.
NAME_ID_DESIGNER :: Name_Id(9)

// Description of the typeface.
//
// Can contain revision information, usage recommendations, history, features, etc.
NAME_ID_DESCRIPTION :: Name_Id(10)

// URL of font vendor (with protocol, e.g., http://, ftp://).
//
// If a unique serial number is embedded in the URL, it can be used to register the font.
NAME_ID_VENDOR_URL :: Name_Id(11)

// URL of typeface designer (with protocol, e.g., http://, ftp://).
NAME_ID_DESIGNER_URL :: Name_Id(12)

// License description.
//
// A description of how the font may be legally used, or different example scenarios for licensed use.
// This field should be written in plain language, not legalese.
NAME_ID_LICENSE_DESCRIPTION :: Name_Id(13)

// URL where additional licensing information can be found.
NAME_ID_LICENSE_URL :: Name_Id(14)

// Typographic family name.
//
// The typographic family grouping doesn't impose any constraints on the number of faces within it,
// in contrast with the 4-style family grouping (ID 1), which is present both for historical reasons and to express style
// linking groups.
NAME_ID_TYPOGRAPHIC_FAMILY_NAME :: Name_Id(16)

// Typographic subfamily name.
//
// This allows font designers to specify a subfamily name within the typographic family grouping.
// This string must be unique within a particular typographic family.
NAME_ID_TYPOGRAPHIC_SUBFAMILY_NAME :: Name_Id(17)

// Compatible full (Macintosh only).
//
// On the Macintosh, the menu name is constructed using the FOND resource. This usually matches
// the full name. If you want the name of the font to appear differently than the Full Name, you can insert the compatible full
// name in ID 18.
NAME_ID_COMPATIBLE_FULL_NAME :: Name_Id(18)

// Sample text.
//
// This can be the font name, or any other text that the designer thinks is the best sample to display the font in.
NAME_ID_SAMPLE_TEXT :: Name_Id(19)

// PostScript CID findfont name.
//
// Its presence in a font means that the ID 6 holds a PostScript font name that is meant to be
// used with the “composefont” invocation in order to invoke the font in a PostScript interpreter.
NAME_ID_POSTSCRIPT_CID_NAME :: Name_Id(20)

// WWS family name.
//
// Used to provide a WWS-conformant family name in case the entries for IDs 16 and 17 do not conform to the WWS model.
NAME_ID_WWS_FAMILY_NAME :: Name_Id(21)

// WWS subfamily name.
//
// Used in conjunction with ID 21, this ID provides a WWS-conformant subfamily name (reflecting only weight, width
// and slope attributes) in case the entries for IDs 16 and 17 do not conform to the WWS model.
NAME_ID_WWS_SUBFAMILY_NAME :: Name_Id(22)

// Light background palette.
//
// This ID, if used in the CPAL table's Palette Labels Array, specifies that the corresponding color palette in
// the CPAL table is appropriate to use with the font when displaying it on a light background such as white.
NAME_ID_LIGHT_BACKGROUND_PALETTE :: Name_Id(23)

// Dark background palette.
//
// This ID, if used in the CPAL table's Palette Labels Array, specifies that the corresponding color palette in
// the CPAL table is appropriate to use with the font when displaying it on a dark background such as black.
NAME_ID_DARK_BACKGROUND_PALETTE :: Name_Id(24)

// Variations PostScript name prefix.
//
// If present in a variable font, it may be used as the family prefix in the PostScript Name Generation
// for Variation Fonts algorithm.
NAME_ID_VARIATIONS_POSTSCRIPT_NAME_PREFIX :: Name_Id(25)

// The last value that is explicitly reserved for standard names.
//
// Values after this are available to be used for font-specific names.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/name#name-ids>
NAME_ID_LAST_RESERVED_NAME_ID :: Name_Id(255)

// The last value that is available for font-specific names.
//
// See <https://learn.microsoft.com/en-us/typography/opentype/spec/name#name-ids>
NAME_ID_LAST_ALLOWED_NAME_ID :: Name_Id(32767)

// An iterator over the predefined identifiers of the specification, `0 ..< 15`
// then `16 ..= 25`: loop with `name_id_predefined_next` from the zero value.
Name_Id_Predefined_Iter :: struct {
	next: u16,
}

// The next predefined identifier; `ok` is false once they are all taken.
name_id_predefined_next :: proc(it: ^Name_Id_Predefined_Iter) -> (id: Name_Id, ok: bool) {
	// Poor name id 15 got lost...
	if it.next == 15 {
		it.next = 16
	}
	if it.next > 25 {
		return
	}
	id = Name_Id(it.next)
	it.next += 1
	return id, true
}

// Returns `true` if self is in the range `0..=255` (reserved for standard names.)
name_id_is_reserved :: #force_inline proc(self: Name_Id) -> bool {
	return self <= NAME_ID_LAST_RESERVED_NAME_ID
}

// Returns a new `Name_Id` by adding `rhs` to the current value.
//
// Returns `ok = false` if the result would be greater than `NAME_ID_LAST_ALLOWED_NAME_ID`.
name_id_checked_add :: proc(self: Name_Id, rhs: u16) -> (value: Name_Id, ok: bool) {
	result := Name_Id(intrinsics.saturating_add(u16(self), rhs))
	if result > NAME_ID_LAST_ALLOWED_NAME_ID {
		return
	}
	return result, true
}

// Writes the name of the identifier's constant, without its `NAME_ID_`, or
// `NameId <number>`.
name_id_debug_format :: proc(b: ^strings.Builder, self: Name_Id) {
	switch self {
	case NAME_ID_COPYRIGHT_NOTICE:
		strings.write_string(b, "COPYRIGHT_NOTICE")
	case NAME_ID_FAMILY_NAME:
		strings.write_string(b, "FAMILY_NAME")
	case NAME_ID_SUBFAMILY_NAME:
		strings.write_string(b, "SUBFAMILY_NAME")
	case NAME_ID_UNIQUE_ID:
		strings.write_string(b, "UNIQUE_ID")
	case NAME_ID_FULL_NAME:
		strings.write_string(b, "FULL_NAME")
	case NAME_ID_VERSION_STRING:
		strings.write_string(b, "VERSION_STRING")
	case NAME_ID_POSTSCRIPT_NAME:
		strings.write_string(b, "POSTSCRIPT_NAME")
	case NAME_ID_TRADEMARK:
		strings.write_string(b, "TRADEMARK")
	case NAME_ID_MANUFACTURER:
		strings.write_string(b, "MANUFACTURER")
	case NAME_ID_DESIGNER:
		strings.write_string(b, "DESIGNER")
	case NAME_ID_DESCRIPTION:
		strings.write_string(b, "DESCRIPTION")
	case NAME_ID_VENDOR_URL:
		strings.write_string(b, "VENDOR_URL")
	case NAME_ID_DESIGNER_URL:
		strings.write_string(b, "DESIGNER_URL")
	case NAME_ID_LICENSE_DESCRIPTION:
		strings.write_string(b, "LICENSE_DESCRIPTION")
	case NAME_ID_LICENSE_URL:
		strings.write_string(b, "LICENSE_URL")
	case NAME_ID_TYPOGRAPHIC_FAMILY_NAME:
		strings.write_string(b, "TYPOGRAPHIC_FAMILY_NAME")
	case NAME_ID_TYPOGRAPHIC_SUBFAMILY_NAME:
		strings.write_string(b, "TYPOGRAPHIC_SUBFAMILY_NAME")
	case NAME_ID_COMPATIBLE_FULL_NAME:
		strings.write_string(b, "COMPATIBLE_FULL_NAME")
	case NAME_ID_SAMPLE_TEXT:
		strings.write_string(b, "SAMPLE_TEXT")
	case NAME_ID_POSTSCRIPT_CID_NAME:
		strings.write_string(b, "POSTSCRIPT_CID_NAME")
	case NAME_ID_WWS_FAMILY_NAME:
		strings.write_string(b, "WWS_FAMILY_NAME")
	case NAME_ID_WWS_SUBFAMILY_NAME:
		strings.write_string(b, "WWS_SUBFAMILY_NAME")
	case NAME_ID_LIGHT_BACKGROUND_PALETTE:
		strings.write_string(b, "LIGHT_BACKGROUND_PALETTE")
	case NAME_ID_DARK_BACKGROUND_PALETTE:
		strings.write_string(b, "DARK_BACKGROUND_PALETTE")
	case NAME_ID_VARIATIONS_POSTSCRIPT_NAME_PREFIX:
		strings.write_string(b, "VARIATIONS_POSTSCRIPT_NAME_PREFIX")
	case:
		fmt.sbprintf(b, "NameId %d", u16(self))
	}
}

// Writes the same text as `name_id_debug_format`.
name_id_format :: proc(b: ^strings.Builder, self: Name_Id) {
	name_id_debug_format(b, self)
}

// impl(Scalar)
name_id_from_raw :: #force_inline proc($T: typeid, raw: [2]u8) -> T where T == Name_Id {
	return Name_Id(transmute(u16be)raw)
}

// impl(Scalar)
name_id_to_raw :: #force_inline proc(self: Name_Id) -> [2]u8 {
	return transmute([2]u8)u16be(self)
}
