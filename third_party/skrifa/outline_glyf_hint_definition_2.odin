package mln_third_party_skrifa

// Management of function and instruction definitions.
//
// `Definition` is in `outline_glyf_hint_definition.odin`.

import "core:slice"
import "mln:support"
import read_fonts "mln:third_party/read_fonts"

// Creates a new definition with the given program, code range and
// key.
//
// The key is either a function number or opcode for function and
// instruction definitions respectively.
@(private)
definition_make :: proc(program: read_fonts.Program, code_range: support.Range(int), key: i32) -> Definition {
	return {
		program   = u8(program),
		// Table sizes are specified in u32 so valid ranges will
		// always fit.
		start     = u32(code_range.start),
		end       = u32(code_range.end),
		key       = key,
		_pad      = 0,
		is_active = 1,
	}
}

// Returns the program that contains this definition.
@(private)
definition_program :: proc(self: Definition) -> read_fonts.Program {
	switch self.program {
	case 0:
		return .Font
	case 1:
		return .Control_Value
	}
	return .Glyph
}

// Returns the byte range of the code for this definition in the source
// program.
@(private)
definition_code_range :: proc(self: Definition) -> support.Range(int) {
	return support.Range(int){int(self.start), int(self.end)}
}

// Returns true if this definition entry has been defined by a program.
@(private)
definition_is_active :: proc(self: Definition) -> bool {
	return self.is_active != 0
}

// Map of function number or opcode to code definitions.
//
// The two kinds exist because definitions can be modified from the font and
// control value programs but not from a glyph program. In addition, hinting
// instance state is immutable once initialized so this captures that in a type
// safe way.
@(private)
Definition_Map :: union #no_nil {
	Definition_Map_Shared,
	Definition_Map_Writable,
}

@(private)
Definition_Map_Shared :: distinct []Definition // Borrowed: valid until the program ends.

@(private)
Definition_Map_Writable :: distinct []Definition // Borrowed: valid until the program ends.

// Attempts to allocate a new definition entry with the given key.
//
// Overriding a definition is legal, so if an existing active entry
// is found with the same key, that one will be returned. Otherwise,
// an inactive entry will be chosen.
//
// Borrowed: valid while the map's slice is.
@(private)
definition_map_allocate :: proc(
	self: ^Definition_Map,
	key: i32,
) -> (
	definition: ^Definition,
	err: read_fonts.Hint_Error_Kind,
) {
	defs, ok := self.(Definition_Map_Writable)
	if !ok {
		return nil, read_fonts.Hint_Error_Kind_Definition_In_Glyph_Program{}
	}
	// First, see if we can use key as an index.
	//
	// For function definitions in well-behaved fonts (that is, where
	// function numbers fall within 0..max_function_defs) this will
	// always work.
	//
	// For instruction definitions, this will likely never work
	// because the number of instruction definitions is usually small
	// (nearly always 0) and the available opcodes are in the higher
	// ranges of u8 space.
	ix := int(key)
	if ix < 0 || ix >= len(defs) || definition_is_active(defs[ix]) && defs[ix].key != key {
		// Otherwise, walk backward looking for an active entry with
		// a matching key. Keep track of the inactive entry with the
		// highest index.
		last_inactive_ix: Maybe(int)
		#reverse for def, i in defs {
			if definition_is_active(def) {
				if def.key == key {
					last_inactive_ix = i
					break
				}
			} else if last_inactive_ix == nil {
				last_inactive_ix = i
			}
		}
		ix, ok = last_inactive_ix.?
		if !ok {
			return nil, read_fonts.Hint_Error_Kind_Too_Many_Definitions{}
		}
	}
	// If the entry is inactive or the key matches, we're good.
	def := &defs[ix]
	def^ = definition_make(.Font, {0, 0}, key)
	return def, nil
}

// Returns the definition with the given key.
//
// Borrowed: valid while the map's slice is.
@(private)
definition_map_get :: proc(
	self: ^Definition_Map,
	key: i32,
) -> (
	definition: ^Definition,
	err: read_fonts.Hint_Error_Kind,
) {
	defs: []Definition
	switch map_ in self {
	case Definition_Map_Writable:
		defs = ([]Definition)(map_)
	case Definition_Map_Shared:
		defs = ([]Definition)(map_)
	}
	// Fast path, try to use key as index.
	if ix := int(key); ix >= 0 && ix < len(defs) {
		def := &defs[ix]
		if definition_is_active(def^) && def.key == key {
			return def, nil
		}
	}
	// Otherwise, walk backward doing a linear search.
	#reverse for &def in defs {
		if definition_is_active(def) && def.key == key {
			return &def, nil
		}
	}
	return nil, read_fonts.Hint_Error_Kind_Invalid_Definition(key)
}

// If the map is mutable, resets all definitions to the default
// value.
@(private)
definition_map_reset :: proc(self: ^Definition_Map) {
	if defs, ok := self.(Definition_Map_Writable); ok {
		slice.zero(defs)
	}
}

// State containing font defined functions and instructions.
@(private)
Definition_State :: struct {
	functions:    Definition_Map,
	instructions: Definition_Map,
}
