package mln_third_party_regex

import "core:fmt"
import "core:strings"

// Lower level primitive types:
//
// * `Pattern_ID` - the identifier of a regex pattern.
// * `State_ID` - the identifier of a finite automaton state.
// * `Small_Index` - the internal representation of both a `Pattern_ID` and a
//   `State_ID`: an index that fits in 32 bits.
// * `Non_Max_Usize` - an offset or nothing, in the size of an offset.

// An unsigned integer that cannot be `max(uint)`, or nothing. It is stored as
// the value plus one, so that 0 is nothing. A capture slot holds one. Create
// one with `non_max_usize_make` and read it with `non_max_usize_get` after
// checking that it is not 0.
Non_Max_Usize :: distinct uint

// Returns 0 (nothing) only for -1.
non_max_usize_make :: proc "contextless" (value: int) -> Non_Max_Usize {
	return Non_Max_Usize(uint(value) + 1) // Wraps: -1 gives 0.
}

// Returns the value; `v` must not be 0.
non_max_usize_get :: proc "contextless" (v: Non_Max_Usize) -> int {
	return int(uint(v) - 1)
}

// A type that represents a "small" index.
//
// The main idea of this type is to provide something that can index memory, but
// uses less memory than an `int`.
//
// The only valid values of this type are in the range `0..=SMALL_INDEX_MAX`.
Small_Index :: distinct u32

// The maximum index value.
SMALL_INDEX_MAX :: Small_Index(max(i32) - 1)

// The total number of values that can be represented as a small index.
SMALL_INDEX_LIMIT :: int(SMALL_INDEX_MAX) + 1

// The zero index value.
SMALL_INDEX_ZERO :: Small_Index(0)

// The number of bytes that a single small index uses in memory.
SMALL_INDEX_SIZE :: size_of(Small_Index)

// Create a new small index.
//
// If the given index exceeds `SMALL_INDEX_MAX`, then this returns an error.
small_index_make :: proc(index: int) -> (idx: Small_Index, err: Small_Index_Error) {
	if uint(index) > uint(SMALL_INDEX_MAX) {
		return {}, Small_Index_Error(new_clone(Small_Index_Error_Data{attempted = u64(uint(index))}, context.temp_allocator))
	}
	return Small_Index(index), nil
}

// Returns one more than this small index.
small_index_one_more :: proc "contextless" (idx: Small_Index) -> int {
	return int(idx) + 1
}

// This error occurs when a small index could not be constructed.
//
// This occurs when given an integer exceeding the maximum small index value.
// Lives in temp memory; nil is success.
Small_Index_Error :: distinct ^Small_Index_Error_Data

// The data of a `Small_Index_Error`.
Small_Index_Error_Data :: struct {
	attempted: u64,
}

// The identifier of a regex pattern, represented by a `Small_Index`.
//
// The identifier for a pattern corresponds to its relative position among
// other patterns in a single finite state machine. Namely, when building
// a multi-pattern regex engine, one must supply a sequence of patterns to
// match. The position (starting at 0) of each pattern in that sequence
// represents its identifier.
//
// The only valid values of this type are in the range `0..=PATTERN_ID_MAX`.
Pattern_ID :: distinct u32

// The maximum pattern ID value.
PATTERN_ID_MAX :: Pattern_ID(SMALL_INDEX_MAX)

// The total number of patterns that are allowed in any single regex engine.
PATTERN_ID_LIMIT :: SMALL_INDEX_LIMIT

// Create a new pattern ID.
//
// If the given identifier exceeds `PATTERN_ID_MAX`, then this returns an error.
pattern_id_make :: proc(value: int) -> (pid: Pattern_ID, err: Pattern_ID_Error) {
	idx, idx_err := small_index_make(value)
	if idx_err != nil {
		return {}, Pattern_ID_Error(idx_err)
	}
	return Pattern_ID(idx), nil
}

// This error occurs when a pattern ID could not be constructed.
//
// This occurs when given an integer exceeding the maximum pattern ID value.
// Lives in temp memory; nil is success.
Pattern_ID_Error :: distinct Small_Index_Error

// Returns the value that could not be converted to a pattern ID.
pattern_id_error_attempted :: proc(err: Pattern_ID_Error) -> u64 {
	return Small_Index_Error(err).attempted
}

pattern_id_error_format :: proc(b: ^strings.Builder, err: Pattern_ID_Error) {
	fmt.sbprintf(
		b,
		"failed to create PatternID from %d, which exceeds PatternID(%d)",
		pattern_id_error_attempted(err),
		u32(PATTERN_ID_MAX),
	)
}

// An identifier for a state in a regex engine, represented by a `Small_Index`.
//
// A state ID is always just a position in a sequence of states: the first
// state has ID 0, the second 1 and so on.
//
// The only valid values of this type are below `STATE_ID_LIMIT`.
State_ID :: distinct u32

// The total number of states that are allowed in any single regex engine.
STATE_ID_LIMIT :: SMALL_INDEX_LIMIT

// The zero state ID value.
STATE_ID_ZERO :: State_ID(0)

// The number of bytes that a single `State_ID` uses in memory.
STATE_ID_SIZE :: SMALL_INDEX_SIZE

// Create a new state ID.
//
// If the given identifier is not below `STATE_ID_LIMIT`, then this returns an error.
state_id_make :: proc(value: int) -> (sid: State_ID, err: State_ID_Error) {
	idx, idx_err := small_index_make(value)
	if idx_err != nil {
		return {}, State_ID_Error(idx_err)
	}
	return State_ID(idx), nil
}

// This error occurs when a state ID could not be constructed.
//
// This occurs when given an integer exceeding the maximum state ID value. Lives
// in temp memory; nil is success.
State_ID_Error :: distinct Small_Index_Error
