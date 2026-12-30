package mln_third_party_harfrust

// The buffer's types, constants and public API. The operations that shaping
// works with are in buffer_2.odin.

import "base:runtime"
import font_types "mln:third_party/font_types"
import read_fonts "mln:third_party/read_fonts"

@(private)
CONTEXT_LENGTH :: 5

// The advances and offsets of a shaped glyph.
//
// Values use the scale of the shaping font. Offsets move a glyph relative to
// the current point without changing the position of the next glyph.
Glyph_Position :: struct {
	// Horizontal advance after drawing this glyph.
	x_advance: i32,
	// Vertical advance after drawing this glyph.
	y_advance: i32,
	// Horizontal offset from the current point.
	x_offset:  i32,
	// Vertical offset from the current point.
	y_offset:  i32,
	// Internal: the GPOS attachment chain and type (`glyph_position_attach_*`).
	var:       u32,
}

#assert(size_of(Glyph_Position) == 20)
#assert(offset_of(Glyph_Position, var) == 16)

// A glyph and its relationship to the input text.
//
// Before shaping, each entry holds a Unicode codepoint. After shaping, it
// holds a glyph ID and the cluster of input text that produced it.
Glyph_Info :: struct {
	// NOTE: Stores a Unicode codepoint before shaping and a glyph ID after.
	//       Just like harfbuzz, we are using the same variable for two purposes.

	// Unicode codepoint before shaping; glyph ID after shaping.
	//
	// Glyph IDs are not confined to `u16`: user-provided glyphs (the
	// invisible glyph, the not-found glyph, the not-found variation selector
	// glyph) are provided as is and can be larger than `u16` or the number of
	// glyphs in the font.
	glyph_id: u32,
	// Internal: the glyph's feature mask (and, after shaping, its flags).
	mask:     Mask,
	// Index into the original input text for this glyph's cluster.
	//
	// See https://harfbuzz.github.io/clusters.html.
	cluster:  u32,
	// Internal: shaping scratch variables (`glyph_info_<var>` accessors).
	vars:     [2]u32,
}

#assert(size_of(Glyph_Info) == 20)
#assert(offset_of(Glyph_Info, vars) == 12)

// Where a buffer variable lives in a glyph's `vars`: `width` bytes at byte
// `index * width` of `vars[var_index - 1]`.
@(private)
Buffer_Var_Shape :: struct {
	width:     u8,
	var_index: u8,
	index:     u8,
}

// The properties of a glyph.
Glyph_Flag :: enum u32 {
	// Breaking before this cluster may change the shaping on either side.
	//
	// On the flip side, it means that when this flag is not present,
	// then it's safe to break the glyph-run at the beginning of this cluster,
	// and the two sides represent the exact same result one would get if breaking input text
	// at the beginning of this cluster and shaping the two sides separately.
	// This can be used to optimize paragraph layout, by avoiding re-shaping of each line
	// after line-breaking, or limiting the reshaping to a small piece around
	// the breaking point only.
	Unsafe_To_Break,
	// Changing text beside this cluster may affect shaping across its boundary.
	// Note that the absence of this flag will NOT by itself mean that it IS safe to concat
	// text. Only two pieces of text both of which clear of this flag can be concatenated
	// safely.
	//
	// This can be used to optimize paragraph layout, by avoiding re-shaping of each line after
	// line-breaking, by limiting the reshaping to a small piece around the breaking position
	// only, even if the breaking position carries the unsafe-to-break flag or when hyphenation
	// or other text transformation happens at line-break position, in the following way:
	// 1. Iterate back from the line-break position until the first cluster start position
	//    that is NOT unsafe-to-concat.
	// 2. Shape the segment from there till the end of line.
	// 3. Check whether the resulting glyph-run also is clear of the unsafe-to-concat at its
	//    start-of-text position; if it is, just splice it into place and the line is shaped;
	//    If not, move on to a position further back that is clear of unsafe-to-concat and retry
	//    from there, and repeat.
	//
	// At the start of next line a similar algorithm can be implemented. That is:
	// 1. Iterate forward from the line-break position until the first cluster start position that is
	//    NOT unsafe-to-concat.
	// 2. Shape the segment from beginning of the line to that position.
	// 3. Check whether the resulting glyph-run also is clear of the unsafe-to-concat at its end-of-text
	//    position; if it is, just splice it into place and the beginning is shaped; If not, move on to a
	//    position further forward that is clear of unsafe-to-concat and retry up to there, and repeat. A
	//    slight complication will arise in the implementation of the algorithm above, because while our
	//    buffer API has a way to return flags for position corresponding to start-of-text, there is currently
	//    no position corresponding to end-of-text. This limitation can be alleviated by shaping more text
	//    than needed and looking for unsafe-to-concat flag within text clusters. The unsafe-to-break flag will
	//    always imply this flag. To use this flag, you must enable the buffer flag `.Produce_Unsafe_To_Concat`
	//    during shaping, otherwise the buffer flag will not be reliably produced.
	Unsafe_To_Concat,
	// A U+0640 TATWEEL can safely be inserted before this cluster.
	//
	// In scripts that use elongation (Arabic, Mongolian, Syriac, etc.), this flag does not
	// determine the script-specific elongation places, but only when it is safe to do the elongation
	// without interrupting text shaping.
	Safe_To_Insert_Tatweel,
}

Glyph_Flags :: distinct bit_set[Glyph_Flag;u32]

// All the currently defined flags.
GLYPH_FLAGS_ALL :: Glyph_Flags{.Unsafe_To_Break, .Unsafe_To_Concat, .Safe_To_Insert_Tatweel}

// The flags of a shaped glyph.
@(require_results)
glyph_info_flags :: proc(self: ^Glyph_Info) -> Glyph_Flags {
	return transmute(Glyph_Flags)self.mask & GLYPH_FLAGS_ALL
}

@(private)
Cluster_Level_Code :: u32
@(private)
HB_BUFFER_CLUSTER_LEVEL_MONOTONE_GRAPHEMES :: u32(0)
@(private)
HB_BUFFER_CLUSTER_LEVEL_MONOTONE_CHARACTERS :: u32(1)
@(private)
HB_BUFFER_CLUSTER_LEVEL_CHARACTERS :: u32(2)
@(private)
HB_BUFFER_CLUSTER_LEVEL_GRAPHEMES :: u32(3)
@(private)
HB_BUFFER_CLUSTER_LEVEL_DEFAULT :: HB_BUFFER_CLUSTER_LEVEL_MONOTONE_GRAPHEMES

// How the clusters of a buffer's items are ordered.
@(private)
Cluster_Order :: enum u8 {
	Ascending,
	Descending,
	Unsorted,
}

// The type of contents currently held by a `Buffer`.
//
// This matches HarfBuzz's `hb_buffer_content_type_t`.
Content_Type :: enum u8 {
	// The buffer holds input characters, ready for shaping.
	Unicode,
	// The buffer holds the glyphs produced by shaping.
	Glyphs,
}

// A buffer of text to be shaped, and of the glyphs that shaping produces.
//
// This is the unified buffer type, matching HarfBuzz's `hb_buffer_t`. It
// carries a `Content_Type` describing which of the two states it is
// currently in. Make it with `buffer_make`; free it with `buffer_destroy`.
Buffer :: struct {
	allocator:                    runtime.Allocator,

	// Information about how the text in the buffer should be treated.
	flags:                        Buffer_Flags,
	cluster_level:                Cluster_Level_Code,
	invisible:                    Maybe(font_types.Glyph_Id),
	// The glyph that stands for characters not found in the font; glyph zero,
	// also known as `.notdef`, when nil. It is taken as is and does not have to
	// be present in the font.
	not_found:                    Maybe(u32),
	not_found_variation_selector: Maybe(u32),

	// Buffer contents.
	content_type:                 Maybe(Content_Type),
	direction:                    Direction,
	script:                       Maybe(Script),
	language:                     Maybe(Language), // Owned (from `allocator`).

	// Allocations successful.
	successful:                   bool,
	// Whether we have an output buffer going on.
	have_output:                  bool,
	have_separate_output:         bool,
	// Whether we have positions
	have_positions:               bool,
	idx:                          int,
	len:                          int,
	out_len:                      int,
	info:                         [dynamic]Glyph_Info, // Owned.
	pos:                          [dynamic]Glyph_Position, // Owned.

	// Text before / after the main buffer contents.
	// Always in Unicode, and ordered outward.
	// Index 0 is for "pre-context", 1 for "post-context".
	context_:                     [2][CONTEXT_LENGTH]Codepoint `debug:"context"`,
	context_len:                  [2]int,
	digest:                       Set_Digest,
	glyph_set:                    read_fonts.U32_Set, // Owned.

	// Managed by enter / leave
	allocated_var_bits:           u8,
	serial:                       u8,
	scratch_flags:                Scratch_Flags,
	// Maximum allowed len.
	max_len:                      int,
	// Maximum allowed operations.
	max_ops:                      i32,
}

@(private)
BUFFER_MAX_LEN_FACTOR :: 512
@(private)
BUFFER_MAX_LEN_MIN :: 65536
// Shaping more than a billion chars? Let us know!
@(private)
BUFFER_MAX_LEN_DEFAULT :: 0x3FFF_FFFF

// Duployan fonts spend up to ~4.3K operations per input character on words and
// sentences. Allow over ten times that.
@(private)
BUFFER_MAX_OPS_FACTOR :: i32(65536)
// Short Duployan inputs spend up to ~37K operations before the linear allowance
// takes over.
@(private)
BUFFER_MAX_OPS_MIN :: i32(524_288)
// Shaping more than a billion operations? Let us know!
@(private)
BUFFER_MAX_OPS_DEFAULT :: i32(0x3FFF_FFFF)

// An empty buffer. Returns memory from `allocator`; free it with
// `buffer_destroy`.
buffer_make :: proc(allocator := context.allocator) -> Buffer {
	return Buffer {
		allocator = allocator,
		cluster_level = HB_BUFFER_CLUSTER_LEVEL_DEFAULT,
		max_len = BUFFER_MAX_LEN_DEFAULT,
		max_ops = BUFFER_MAX_OPS_DEFAULT,
		successful = true,
		info = make([dynamic]Glyph_Info, allocator),
		pos = make([dynamic]Glyph_Position, allocator),
		glyph_set = read_fonts.u32_set_empty(allocator),
	}
}

buffer_destroy :: proc(self: ^Buffer) {
	if language, ok := self.language.?; ok {
		language_destroy(&language, self.allocator)
	}
	delete(self.info)
	delete(self.pos)
	read_fonts.u32_set_destroy(&self.glyph_set)
	self^ = {}
}

// Clears the contents of the buffer, retaining its allocation.
//
// This matches HarfBuzz's `hb_buffer_clear_contents`.
buffer_clear :: proc(self: ^Buffer) {
	self.content_type = nil
	self.direction = .Invalid
	self.script = nil
	if language, ok := self.language.?; ok {
		self.language = nil
		language_destroy(&language, self.allocator)
	}

	self.successful = true
	self.have_output = false
	self.have_positions = false

	self.idx = 0
	clear(&self.info)
	clear(&self.pos)
	self.len = 0
	self.out_len = 0
	self.have_separate_output = false

	self.context_ = {}
	self.context_len = {}

	self.serial = 0
	self.scratch_flags = {}
	// What `buffer_enter` lowers and `buffer_leave` restores. None of this is in
	// use outside of shaping.
	self.max_len = BUFFER_MAX_LEN_DEFAULT
	self.max_ops = BUFFER_MAX_OPS_DEFAULT
	self.allocated_var_bits = 0
	// How the buffer is configured -- its flags, cluster level, invisible
	// glyph and not-found fallbacks -- outlives its contents, as it does in
	// `hb_buffer_clear_contents`.
}

// Appends a codepoint to the buffer with the given cluster value.
//
// This matches HarfBuzz's `hb_buffer_add`.
buffer_push :: proc(self: ^Buffer, codepoint: u32, cluster: u32) {
	self.content_type = .Unicode
	if !buffer_ensure(self, self.len + 1) {
		return
	}
	if self.len >= len(self.info) {
		return
	}
	self.info[self.len] = Glyph_Info {
		glyph_id = codepoint,
		cluster  = cluster,
	}
	self.len += 1
}

// Sets the buffer's text direction.
buffer_set_direction :: #force_inline proc "contextless" (self: ^Buffer, direction: Direction) {
	self.direction = direction
}

// Sets the buffer's script from an ISO 15924 tag, or clears it (nil).
buffer_set_script :: #force_inline proc "contextless" (self: ^Buffer, script: Maybe(Script)) {
	self.script = script
}

// Sets the buffer's language, or clears it (nil). Takes ownership of
// `language`, which must come from the buffer's allocator; frees the
// language it replaces.
buffer_set_language :: proc(self: ^Buffer, language: Maybe(Language)) {
	if old, ok := self.language.?; ok {
		language_destroy(&old, self.allocator)
	}
	self.language = language
}

// Returns the buffer contents.
//
// Before shaping, `Glyph_Info.glyph_id` holds the input Unicode codepoint
// rather than a glyph id. Borrowed: valid until the buffer next changes.
buffer_glyph_infos :: proc "contextless" (self: ^Buffer) -> []Glyph_Info {
	assert_contextless(self.len <= len(self.info))
	if self.len > len(self.info) {
		return nil
	}
	return self.info[:self.len]
}

// Returns the glyph positions.
//
// Returns an empty slice if the buffer has not been shaped and has no
// positions allocated. Borrowed: valid until the buffer next changes.
buffer_glyph_positions :: proc "contextless" (self: ^Buffer) -> []Glyph_Position {
	if !self.have_positions {
		return nil
	}
	if self.len > len(self.pos) {
		return nil
	}
	return self.pos[:self.len]
}

// Bits 0-4 hold the general category (`UNICODE_PROPS_GENERAL_CATEGORY`), the
// rest are flags.
@(private)
Unicode_Props_Flag :: enum u16 {
	General_Category_0 = 0,
	General_Category_1 = 1,
	General_Category_2 = 2,
	General_Category_3 = 3,
	General_Category_4 = 4,
	Ignorable          = 5,
	// MONGOLIAN FREE VARIATION SELECTOR 1..4, or TAG characters, or CGJ sometimes
	Hidden             = 6,
	Continuation       = 7,

	// If GEN_CAT=FORMAT, top byte masks:
	Cf_Zwj             = 8,
	Cf_Zwnj            = 9,
	Cf_Vs              = 10,
	Cf_Aat_Deleted     = 11,
}

@(private)
Unicode_Props :: bit_set[Unicode_Props_Flag;u16]

// The bits of the general category.
@(private)
UNICODE_PROPS_GENERAL_CATEGORY :: Unicode_Props {
	.General_Category_0,
	.General_Category_1,
	.General_Category_2,
	.General_Category_3,
	.General_Category_4,
}

// What a glyph is, from GDEF, and what the lookups did to it.
@(private)
Glyph_Props_Flag :: enum u16 {
	// The following three match the `LOOKUP_FLAGS_IGNORE_*` bits.
	Base_Glyph  = 1,
	Ligature    = 2,
	Mark        = 3,

	// The following are used internally; not derived from GDEF.
	Substituted = 4,
	Ligated     = 5,
	Multiplied  = 6,
}

@(private)
Glyph_Props_Flags :: bit_set[Glyph_Props_Flag;u16]

@(private)
GLYPH_PROPS_FLAGS_PRESERVE :: Glyph_Props_Flags{.Substituted, .Ligated, .Multiplied}

@(private)
Scratch_Flag :: enum u32 {
	Has_Fraction_Slash,
	Has_Default_Ignorables,
	Has_Space_Fallback,
	Has_Gpos_Attachment,
	Has_CGJ,
	Has_Broken_Syllable,
	Has_Variation_Selector_Fallback,
	Has_Continuations,
	// For shapers' internal use, as are bits 25 to 27.
	Shaper0 = 24,
}

@(private)
Scratch_Flags :: distinct bit_set[Scratch_Flag;u32]
