package mln_third_party_skrifa

// Management of function and instruction definitions.
//
// The procs of `Definition` and the maps of definitions are in
// `outline_glyf_hint_definition_2.odin`.

// Code range and properties for a function or instruction definition.
//
// Note: this type is designed to support allocation from user memory
// so make sure the fields are all tightly packed and only use integral
// types.
// See <https://gitlab.freedesktop.org/freetype/freetype/-/blob/57617782464411201ce7bbc93b086c1b4d7d84a5/src/truetype/ttobjs.h#L158>
Definition :: struct {
	start:     u32,
	end:       u32,
	// The function number for an FDEF or opcode for an IDEF.
	key:       i32,
	_pad:      u16,
	program:   u8,
	is_active: u8,
}
#assert(size_of(Definition) == 16)
#assert(offset_of(Definition, start) == 0)
#assert(offset_of(Definition, end) == 4)
#assert(offset_of(Definition, key) == 8)
#assert(offset_of(Definition, _pad) == 12)
#assert(offset_of(Definition, program) == 14)
#assert(offset_of(Definition, is_active) == 15)
