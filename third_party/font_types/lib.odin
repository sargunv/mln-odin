// Package font_types has the scalar types of font files
// (https://learn.microsoft.com/en-us/typography/opentype/spec/otff#data-types):
// fixed-point numbers, 24-bit integers, tags, versions, glyph and name
// identifiers and offsets, with points, boxes and matrices of numbers. It has
// the code of the font-types crate 0.12.7 (MIT or Apache-2.0).
//
// A scalar type is as long as its big-endian encoding (`Uint24`, `Int24`,
// `Glyph_Id24` and `Offset24` are three bytes), so `size_of(T)` is its size in
// a font file and `Big_Endian(T)` holds exactly the bytes of one. Tables are
// read_fonts' part.
//
// The fixed-point types are distinct integers that hold the bits. `+`, `-` and
// the comparisons are the integer's, but a product or a quotient needs its
// named proc (`fixed_mul`, `f26_dot6_div`): Odin's `*` and `/` are plain
// integer arithmetic too.
//
// `<type>_format` writes a value as text, and `<type>_debug_format` as text
// that names the type or the constant, where these differ.
package mln_third_party_font_types

// The header tag for a font collection file.
TTC_HEADER_TAG :: Tag{'t', 't', 'c', 'f'}

// The SFNT version for fonts containing TrueType outlines.
TT_SFNT_VERSION: u32 : 0x00010000
// The SFNT version for legacy Apple fonts containing TrueType outlines.
TRUE_SFNT_VERSION: u32 : 0x74727565
// The SFNT version for fonts containing CFF outlines.
CFF_SFNT_VERSION: u32 : 0x4F54544F
