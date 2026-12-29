package mln_style

import "core:fmt"
import "core:strings"
import "mln:support"
import mln_wire "mln:wire"

// The error type of the library's fallible calls.
//
// An `Error` pairs an `Error_Kind`, which callers branch on, with a
// message for people. The kinds are the C API's `mln_status` values, so a C
// binding maps one to the other. Failures that callers handle
// case by case have their own types instead, such as a style's load error or
// a resource request's error.

// What went wrong, as a caller would react to it.
// derive(Debug, Wire)
Error_Kind :: enum {
	// An argument is invalid, such as malformed JSON or a value out of range.
	Invalid_Argument,
	// The call doesn't fit the current state, such as adding a layer to a
	// style that hasn't loaded.
	Invalid_State,
	// The platform, the build or the render target lacks the feature.
	Unsupported,
	// The library or the platform hit an error, such as a malformed tile or
	// a failed graphics driver call.
	Failed,
	// The work stopped before it finished, such as when its owner went away.
	Cancelled,
	// Another call is still using the same object.
	Busy,
	// The render target can't be drawn to anymore.
	Target_Lost,
	// Nothing has the given ID.
	Not_Found,
	// Something already has the given ID.
	Already_Exists,
}

// The data that an `Error` points at. Other packages read it through `Error`
// and build it with `error_make` and the procs of each kind.
// derive(Wire)
Error_Data :: struct {
	kind:    Error_Kind,
	// Owned by the memory the error lives in: temp memory, or the allocator
	// of `error_clone` or `error_read`.
	message: string,
}

// A failed call: its `Error_Kind` and a message that says what failed; nil
// is success. The error and its text live in temp memory: who keeps it clones
// it with `error_clone`.
Error :: distinct ^Error_Data

// Copies `message`; the error lives in temp memory.
@(require_results)
error_make :: proc(kind: Error_Kind, message: string) -> Error {
	data := Error_Data {
		kind    = kind,
		message = strings.clone(message, context.temp_allocator),
	}
	return Error(new_clone(data, context.temp_allocator))
}

@(require_results)
error_invalid_argument :: proc(message: string) -> Error {
	return error_make(.Invalid_Argument, message)
}

// The procs that end in `f` format their message as `fmt.tprintf` does.
@(require_results)
error_invalid_argumentf :: proc(format: string, args: ..any) -> Error {
	return error_make(.Invalid_Argument, fmt.tprintf(format, ..args))
}

@(require_results)
error_invalid_state :: proc(message: string) -> Error {
	return error_make(.Invalid_State, message)
}

@(require_results)
error_invalid_statef :: proc(format: string, args: ..any) -> Error {
	return error_make(.Invalid_State, fmt.tprintf(format, ..args))
}

@(require_results)
error_unsupported :: proc(message: string) -> Error {
	return error_make(.Unsupported, message)
}

@(require_results)
error_unsupportedf :: proc(format: string, args: ..any) -> Error {
	return error_make(.Unsupported, fmt.tprintf(format, ..args))
}

@(require_results)
error_failed :: proc(message: string) -> Error {
	return error_make(.Failed, message)
}

@(require_results)
error_failedf :: proc(format: string, args: ..any) -> Error {
	return error_make(.Failed, fmt.tprintf(format, ..args))
}

@(require_results)
error_cancelled :: proc(message: string) -> Error {
	return error_make(.Cancelled, message)
}

@(require_results)
error_busy :: proc(message: string) -> Error {
	return error_make(.Busy, message)
}

@(require_results)
error_target_lost :: proc(message: string) -> Error {
	return error_make(.Target_Lost, message)
}

@(require_results)
error_not_found :: proc(message: string) -> Error {
	return error_make(.Not_Found, message)
}

@(require_results)
error_not_foundf :: proc(format: string, args: ..any) -> Error {
	return error_make(.Not_Found, fmt.tprintf(format, ..args))
}

@(require_results)
error_already_exists :: proc(message: string) -> Error {
	return error_make(.Already_Exists, message)
}

@(require_results)
error_already_existsf :: proc(format: string, args: ..any) -> Error {
	return error_make(.Already_Exists, fmt.tprintf(format, ..args))
}

// A copy of `err` and its message (nil stays nil). Returns memory from
// `allocator`; free with `error_destroy`.
error_clone :: proc(err: Error, allocator := context.allocator) -> Error {
	if err == nil {
		return nil
	}
	data := Error_Data {
		kind    = err.kind,
		message = strings.clone(err.message, allocator),
	}
	return Error(new_clone(data, allocator))
}

// Frees an error that `error_clone` or `error_read` made from `allocator`, and
// leaves it nil.
error_destroy :: proc(err: ^Error, allocator := context.allocator) {
	if err^ == nil {
		return
	}
	delete(err^.message, allocator)
	free(err^, allocator)
	err^ = nil
}

// Whether the kinds and the messages are equal; nil equals only nil.
error_equal :: proc(a, b: Error) -> bool {
	if a == nil || b == nil {
		return a == b
	}
	return a.kind == b.kind && a.message == b.message
}

// Hashes the kind, then the message, into `h`; nothing for nil.
error_hash :: proc(err: Error, h: ^support.Hasher) {
	if err == nil {
		return
	}
	support.hasher_write_u64(h, u64(err.kind))
	support.hasher_write_string(h, err.message)
}

// Writes the message.
error_format :: proc(b: ^strings.Builder, err: Error) {
	if err == nil {
		return
	}
	strings.write_string(b, err.message)
}

// Writes its kind, then its message. Written by hand, as derive_gen derives
// nothing on a pointer type.
// impl(Wire)
error_write :: proc(self: ^Error, w: ^mln_wire.Writer) {
	assert(self^ != nil, "a nil error has no Wire form")
	error_data_write((^Error_Data)(self^), w)
}

// Reads what `error_write` wrote into an error from `context.allocator` (free
// it with `error_destroy`).
// impl(Wire)
error_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Error {
	data := error_data_read(Error_Data, r) or_return
	return T(new_clone(data)), true
}

// What parsing an enum from its name fails with: the string names none of
// the enum's values. `.None` is success.
Parse_Enum_Error :: enum u8 {
	None,
	Invalid,
}

// Writes what went wrong; nothing for `.None`.
parse_enum_error_format :: proc(b: ^strings.Builder, err: Parse_Enum_Error) {
	switch err {
	case .None:
	case .Invalid:
		strings.write_string(b, "unknown enumeration value")
	}
}
