package mln_plugin_sdk

import "core:fmt"
import "core:strings"

// The status code of a host call, with the plugin ABI's numbers. A host may
// return a code without a name here: it stays what it is.
Status :: enum i32 {
	Ok               = 0,
	Invalid_Argument = -1,
	Invalid_State    = -2,
	Wrong_Thread     = -3,
	Unsupported      = -4,
	Native_Error     = -5,
	Cancelled        = -6,
	Busy             = -7,
	Target_Lost      = -8,
	Not_Found        = -10,
	Already_Exists   = -11,
}

// The data an `Error` points at. Other packages read it through `Error` and
// build it with `error_make`.
@(private)
Error_Data :: struct {
	status:  Status,
	// Owned by the memory the error lives in: temp memory, or the allocator
	// of `error_clone`.
	message: string,
}

// Error returned by plugin host calls, with an optional diagnostic message;
// nil is success. The error and its text live in temp memory: who keeps one
// clones it with `error_clone`.
Error :: distinct ^Error_Data

// A value or an error, where one type has to hold both; a proc returns
// `(value, err: Error)`.
Result :: struct($T: typeid) {
	value: T,
	err:   Error,
}

// Copies `message`; the error lives in temp memory.
@(require_results)
error_make :: proc(status: Status, message: string) -> Error {
	data := Error_Data{status, strings.clone(message, context.temp_allocator)}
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
error_unsupported :: proc(message: string) -> Error {
	return error_make(.Unsupported, message)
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

@(require_results)
error_native :: proc(message: string) -> Error {
	return error_make(.Native_Error, message)
}

@(require_results)
error_nativef :: proc(format: string, args: ..any) -> Error {
	return error_make(.Native_Error, fmt.tprintf(format, ..args))
}

// Copies `err` and its message to `allocator`; nil stays nil. Free the copy
// with `error_destroy`.
error_clone :: proc(err: Error, allocator := context.allocator) -> Error {
	if err == nil {
		return nil
	}
	data := Error_Data{err.status, strings.clone(err.message, allocator)}
	return Error(new_clone(data, allocator))
}

// Frees an error that `error_clone` made in `allocator`, and sets it to nil.
error_destroy :: proc(err: ^Error, allocator := context.allocator) {
	if err^ == nil {
		return
	}
	data := err^
	err^ = nil
	delete(data.message, allocator)
	free(data, allocator)
}

// Whether two errors have the same status and message. nil equals only nil.
error_equal :: proc(a, b: Error) -> bool {
	if a == nil || b == nil {
		return a == b
	}
	return a.status == b.status && a.message == b.message
}

// Writes the status, then `: ` and the message unless that is empty. Writes
// nothing for nil.
error_format :: proc(b: ^strings.Builder, err: Error) {
	if err == nil {
		return
	}
	status_debug_format(b, err.status)
	if err.message != "" {
		strings.write_string(b, ": ")
		strings.write_string(b, err.message)
	}
}

// The status as error messages name it: `InvalidArgument`, or `Other(5)` for a
// code without a name, 0 included.
@(private)
status_debug_format :: proc(b: ^strings.Builder, status: Status) {
	if name := status_name(status); name != "" {
		strings.write_string(b, name)
	} else {
		fmt.sbprintf(b, "Other(%d)", i32(status))
	}
}

// Empty for a code without a name.
@(private = "file")
status_name :: proc(status: Status) -> string {
	switch status {
	case .Ok:
		return ""
	case .Invalid_Argument:
		return "InvalidArgument"
	case .Invalid_State:
		return "InvalidState"
	case .Wrong_Thread:
		return "WrongThread"
	case .Unsupported:
		return "Unsupported"
	case .Native_Error:
		return "NativeError"
	case .Cancelled:
		return "Cancelled"
	case .Busy:
		return "Busy"
	case .Target_Lost:
		return "TargetLost"
	case .Not_Found:
		return "NotFound"
	case .Already_Exists:
		return "AlreadyExists"
	}
	return ""
}
