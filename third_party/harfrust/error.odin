package mln_third_party_harfrust

import "core:strings"

// The reason a call to `shape` could not produce glyphs; nil when it
// succeeded.
//
// Each of these is a misuse of the API. Running out of room is not among
// them: pathological input can provoke it, so it is reported through the
// buffer's allocation flag rather than as a failure to shape.
Shape_Error :: union {
	Shape_Error_Already_Shaped,
	Shape_Error_Direction_Unset,
	Shape_Error_Direction_Mismatch,
	Shape_Error_Script_Mismatch,
}

// The buffer already holds the glyphs from an earlier call.
//
// To shape the same contents again, set the content type back to
// `.Unicode`; to shape something else, clear the buffer and fill it afresh.
Shape_Error_Already_Shaped :: struct {}

// The buffer has no direction, so no plan could be built for it.
//
// Set one with `buffer_set_direction`.
Shape_Error_Direction_Unset :: struct {}

// The buffer's direction is not the one the supplied plan was built for.
Shape_Error_Direction_Mismatch :: struct {
	// The direction the plan was built for.
	plan:   Direction,
	// The direction the buffer carries.
	buffer: Direction,
}

// The buffer's script is not the one the supplied plan was built for.
Shape_Error_Script_Mismatch :: struct {
	// The script the plan was built for.
	plan:   Script,
	// The script the buffer carries.
	buffer: Script,
}

// Writes the error's text; nothing for nil.
shape_error_format :: proc(b: ^strings.Builder, err: Shape_Error) {
	switch e in err {
	case Shape_Error_Already_Shaped:
		strings.write_string(b, "buffer already holds shaped glyphs")
	case Shape_Error_Direction_Unset:
		strings.write_string(b, "buffer has no direction set")
	case Shape_Error_Direction_Mismatch:
		strings.write_string(b, "buffer direction does not match plan direction: ")
		strings.write_string(b, direction_debug_names[e.buffer])
		strings.write_string(b, " != ")
		strings.write_string(b, direction_debug_names[e.plan])
	case Shape_Error_Script_Mismatch:
		strings.write_string(b, "buffer script does not match plan script: ")
		script_debug_format(b, e.buffer)
		strings.write_string(b, " != ")
		script_debug_format(b, e.plan)
	}
}
