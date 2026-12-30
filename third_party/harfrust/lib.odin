// Package harfrust shapes text: it turns Unicode text into positioned glyphs of
// a font. It has the code of the harfrust crate 0.16.2 (MIT), a version of
// HarfBuzz (https://harfbuzz.github.io/), without its serialization and tracing.
//
// Create a `Shaper_Font` from a read_fonts `Font`, add Unicode text to a
// `Buffer`, and call `shape` to replace the text with positioned glyphs. Glyph
// ids and tags are font_types' own types.
package mln_third_party_harfrust

// A glyph mask: the feature bits a glyph carries through shaping.
@(private)
Mask :: u32

@(private)
clamp_i64_to_i32 :: #force_inline proc "contextless" (value: i64) -> i32 {
	return i32(clamp(value, i64(min(i32)), i64(max(i32))))
}

// Flags that control how a buffer is shaped.
Buffer_Flag :: enum u32 {
	// Treat the buffer as the beginning of a paragraph.
	//
	// Set this when the buffer includes the beginning of the text, rather
	// than a segment shaped with surrounding context.
	Beginning_Of_Text              = 0,
	// Treat the buffer as the end of a paragraph.
	//
	// See `.Beginning_Of_Text`.
	End_Of_Text                    = 1,
	// Keep glyphs for default-ignorable Unicode characters.
	//
	// Without this flag, shaping hides them by substituting a space glyph
	// with zero advance. This takes precedence over
	// `.Remove_Default_Ignorables`.
	Preserve_Default_Ignorables    = 2,
	// Remove default-ignorable Unicode characters from the glyph output.
	//
	// `.Preserve_Default_Ignorables` takes precedence.
	Remove_Default_Ignorables      = 3,
	// Suppress dotted circles for broken character sequences.
	Do_Not_Insert_Dotted_Circle    = 4,
	// Reserved for HarfBuzz-compatible shaping verification.
	//
	// Verification is not implemented.
	Verify                         = 5,
	// Produce `Glyph_Flag.Unsafe_To_Concat` on output glyphs.
	//
	// Disabled by default because it adds shaping work.
	Produce_Unsafe_To_Concat       = 6,
	// Produce `Glyph_Flag.Safe_To_Insert_Tatweel` on output glyphs.
	Produce_Safe_To_Insert_Tatweel = 7,
}

Buffer_Flags :: bit_set[Buffer_Flag;u32]

// All currently defined flags.
BUFFER_FLAGS_DEFINED :: Buffer_Flags {
	.Beginning_Of_Text,
	.End_Of_Text,
	.Preserve_Default_Ignorables,
	.Remove_Default_Ignorables,
	.Do_Not_Insert_Dotted_Circle,
	.Verify,
	.Produce_Unsafe_To_Concat,
	.Produce_Safe_To_Insert_Tatweel,
}

// How input text clusters are assigned to output glyphs.
//
// Cluster values relate glyphs to positions in the input. Monotone levels
// preserve cluster order, which is useful for finding line break positions.
Cluster_Level :: enum u8 {
	// Keep grapheme clusters together and preserve cluster order.
	Monotone_Graphemes,
	// Preserve cluster order, allowing characters to keep separate clusters.
	Monotone_Characters,
	// Allow separate character clusters without preserving cluster order.
	Characters,
	// Keep grapheme clusters together without preserving cluster order.
	Graphemes,
}

@(private)
cluster_level_make :: #force_inline proc "contextless" (level: u32) -> Cluster_Level {
	switch level {
	case 1:
		return .Monotone_Characters
	case 2:
		return .Characters
	case 3:
		return .Graphemes
	}
	return .Monotone_Graphemes
}

@(private)
cluster_level_is_monotone :: #force_inline proc "contextless" (self: Cluster_Level) -> bool {
	return self == .Monotone_Graphemes || self == .Monotone_Characters
}

@(private)
cluster_level_is_graphemes :: #force_inline proc "contextless" (self: Cluster_Level) -> bool {
	return self == .Monotone_Graphemes || self == .Graphemes
}

// Flags used for serializing a buffer.
Serialize_Flag :: enum u8 {
	// Omit glyph cluster values.
	No_Clusters    = 0,
	// Omit glyph position information.
	No_Positions   = 1,
	// Serialize glyph IDs instead of glyph names.
	No_Glyph_Names = 2,
	// Serialize glyph extents.
	Glyph_Extents  = 3,
	// Serialize glyph flags.
	Glyph_Flags    = 4,
	// Omit advances and report offsets as absolute glyph positions.
	No_Advances    = 5,
}

Serialize_Flags :: bit_set[Serialize_Flag;u8]

// All currently defined flags.
SERIALIZE_FLAGS_DEFINED :: Serialize_Flags {
	.No_Clusters,
	.No_Positions,
	.No_Glyph_Names,
	.Glyph_Extents,
	.Glyph_Flags,
	.No_Advances,
}
