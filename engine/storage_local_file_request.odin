package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:io"
import "core:strings"
import "mln:support"
import "mln:sys/platform"
import percent_encoding "mln:third_party/percent_encoding"
import mln_wire "mln:wire"

// Reading local files, whole or by byte range, for the file sources.
//
// They read an `platform.File_Stream`, `file.stream` of an open `^platform.File`: its
// errors are `platform.Error`s, which keep the `errno` that the messages print. The
// caller keeps the file and closes it.

// Why reading a range failed: the file's own error, or one that says why the
// range is invalid. nil is success; converting a nil `platform.Error` makes it
// non-nil, so convert only errors. The text lives in temp memory.
@(private)
Range_Read_Error :: union {
	platform.Error,
	Range_Read_Error_Invalid_Input,
}

// Why the range is invalid.
@(private)
Range_Read_Error_Invalid_Input :: distinct string

// Writes the text of an OS error (`support.write_rust_io_error`), or the
// message of an invalid range. Writes nothing for nil.
@(private)
range_read_error_format :: proc(b: ^strings.Builder, err: Range_Read_Error) {
	switch e in err {
	case platform.Error:
		support.write_rust_io_error(b, e)
	case Range_Read_Error_Invalid_Input:
		strings.write_string(b, string(e))
	}
}

// The path bytes as they are (POSIX paths are bytes; on other platforms
// paths are Unicode, so invalid UTF-8 is an error).
//
// Borrowed: valid while `path` is. Only on Windows can a path fail.
@(private, require_results)
path_from_utf8 :: proc(path: []u8) -> (path_buf: string, err: Maybe(string)) {
	when ODIN_OS == .Windows {
		if _, ok := support.utf8_validate(path); !ok {
			return "", "Invalid UTF-8 in path"
		}
	}
	return string(path), nil
}

// Why no file has the path `path`, which holds a NUL, or nil. A C string would
// end at the NUL and name another file.
@(private, require_results)
path_nul_error :: proc(path: string) -> platform.Error {
	if strings.index_byte(path, 0) >= 0 {
		return .Invalid_Path
	}
	return nil
}

// The caller closes the file.
@(private, require_results)
file_open :: proc(path: string) -> (file: ^platform.File, err: platform.Error) {
	path_nul_error(path) or_return
	if path == "" {
		// The OS's answer, which core:os doesn't ask for.
		return nil, .Not_Exist
	}
	return platform.file_open(path)
}

// Percent-decodes the path portion of a local URL (`file://` or `mbtiles://`),
// on Windows without the `/` before a drive's letter (`/C:/..`), with which it
// would be no path.
//
// Returns memory from `allocator`.
@(private, require_results)
decode_url_path :: proc(raw: string, allocator := context.allocator) -> []u8 {
	bytes_ := percent_encoding.percent_decode_str(raw)
	lower, _ := percent_encoding.percent_decode_size_hint(bytes_)
	path := make([dynamic]u8, 0, lower, allocator)
	for byte_ in percent_encoding.percent_decode_next(&bytes_) {
		append(&path, byte_)
	}
	when ODIN_OS == .Windows {
		if len(path) > 0 && path[0] == '/' && len(support.path_root(string(path[1:]))) > 1 && path[2] == ':' {
			ordered_remove(&path, 0)
		}
	}
	return path[:]
}

when ODIN_TEST {
	// The file at `path`, read as `read_range` reads it. Returns memory from
	// `allocator`.
	@(private, require_results)
	read_file :: proc(
		path: string,
		data_range: Maybe([2]u64),
		allocator := context.allocator,
	) -> (
		data: [dynamic]u8,
		err: Range_Read_Error,
	) {
		file, open_err := file_open(path)
		if open_err != nil {
			return nil, open_err
		}
		defer platform.file_close(file)
		read := read_range_with_size(file.stream, data_range, allocator)
		return read.data, read.err
	}
}

// What `read_range_with_size` read. The total size is there with an error too.
@(private)
Range_Read :: struct {
	// Owned; nil with an `err`.
	data:       [dynamic]u8,
	// The file's total length, of a ranged read that got as far as measuring
	// it.
	total_size: Maybe(u64),
	err:        Range_Read_Error,
}

// The least room that a read gets when the file's length is unknown.
@(private = "file")
READ_ROOM_MIN :: 8 * 1024

// Reads `file` to its end, or up to `limit` bytes. `size_hint` is how many
// bytes the file probably has; a failed allocation for them is an error of the
// read. The data is from `allocator`, and freed on an error.
@(private = "file", require_results)
read_to_end :: proc(
	file: platform.File_Stream,
	limit: u64,
	size_hint: u64,
	allocator: runtime.Allocator,
) -> (
	data: [dynamic]u8,
	err: platform.Error,
) {
	support.fallible_scope()
	bytes_ := make([dynamic]u8, allocator)
	left := limit
	for left > 0 {
		start := len(bytes_)
		if start == cap(bytes_) {
			room := max(start, READ_ROOM_MIN)
			if start == 0 && size_hint > 0 {
				// The byte past the hint is for the read that finds the end.
				room = int(min(size_hint, left - 1, u64(max(int) - 1)) + 1)
			}
			if reserve_err := non_zero_reserve(&bytes_, start + room); reserve_err != nil {
				delete(bytes_)
				return nil, reserve_err
			}
		}
		count := int(min(left, u64(cap(bytes_) - start)))
		non_zero_resize(&bytes_, start + count)
		read, read_err := file.procedure(file.data, .Read, bytes_[start:], 0, .Start, runtime.nil_allocator())
		resize(&bytes_, start + int(read))
		left -= u64(read)
		if read_err != nil && read_err != io.Error.EOF {
			delete(bytes_)
			return nil, read_err
		}
		if read_err != nil || read == 0 {
			break
		}
	}
	return bytes_, nil
}

// All of `file`, or the bytes `first..=last` of `data_range`, as an HTTP
// range request reads a resource: a range that runs past the end is the
// bytes up to the end, and one that starts at or past the end, or ends
// before it starts, fails with `Range_Read_Error_Invalid_Input`. Ranged reads
// also carry the file's total length, including when `first >= len`.
//
// The data is from `allocator`, and freed on an error.
@(private, require_results)
read_range_with_size :: proc(
	file: platform.File_Stream,
	data_range: Maybe([2]u64),
	allocator := context.allocator,
) -> Range_Read {
	seek :: proc(
		file: platform.File_Stream,
		offset: i64,
		whence: io.Seek_From,
	) -> (
		position: i64,
		err: platform.Error,
	) {
		position, err = file.procedure(file.data, .Seek, nil, offset, whence, runtime.nil_allocator())
		if errno := platform.last_errno(); err == io.Error.Unknown && errno != platform.NO_ERROR {
			// core:os drops the `errno` of a failed `lseek`, as on a pipe.
			err = errno
		}
		return position, err
	}

	range, ok := data_range.?
	if !ok {
		size, size_err := file.procedure(file.data, .Size, nil, 0, .Start, runtime.nil_allocator())
		if size_err != nil {
			size = 0
		}
		data, err := read_to_end(file, max(u64), u64(max(size, 0)), allocator)
		if err != nil {
			return {err = err}
		}
		return {data = data}
	}
	first, last := range[0], range[1]
	if last < first {
		return {err = Range_Read_Error_Invalid_Input(fmt.tprintf("the range %d-%d is inverted", first, last))}
	}
	end, end_err := seek(file, 0, .End)
	if end_err != nil {
		return {err = end_err}
	}
	len_ := u64(end)
	if first >= len_ {
		message := fmt.tprintf("the range %d-%d starts past the end, %d bytes", first, last, len_)
		return {total_size = len_, err = Range_Read_Error_Invalid_Input(message)}
	}
	if _, err := seek(file, i64(first), .Start); err != nil {
		return {total_size = len_, err = err}
	}
	// The range holds `last - first + 1` bytes, of which the file has the
	// ones before its end.
	limit := intrinsics.saturating_add(last - first, 1)
	data, err := read_to_end(file, limit, min(limit, len_ - first), allocator)
	if err != nil {
		return {total_size = len_, err = err}
	}
	return {data = data, total_size = len_}
}

// Reads `file` (or `data_range`) into a `Response`, setting `total_size` on
// ranged reads—including when the range starts at or past EOF. An error's
// message is `error_prefix`, `: ` and the read's error.
//
// Returns memory from `allocator`; free it with `response_destroy`.
@(private, require_results)
range_response :: proc(
	file: platform.File_Stream,
	data_range: Maybe([2]u64),
	error_prefix: string,
	allocator := context.allocator,
) -> Response {
	read := read_range_with_size(file, data_range, allocator)
	response: Response
	if read.err == nil {
		response = response_ok(mln_wire.shared_bytes_create(read.data, allocator), allocator)
	} else {
		message := strings.builder_make(context.temp_allocator)
		strings.write_string(&message, error_prefix)
		strings.write_string(&message, ": ")
		range_read_error_format(&message, read.err)
		response = response_error(resource_error_make(.Other, strings.to_string(message)), allocator)
	}
	response.total_size = read.total_size
	return response
}

// The file at `path`, or `data_range`'s bytes of it, or the error that
// reading it ran into.
//
// Returns memory from `allocator`; free it with `response_destroy`.
@(private, require_results)
local_file_response :: proc(path: []u8, data_range: Maybe([2]u64), allocator := context.allocator) -> Response {
	path_display := support.string_from_utf8_lossy(path)
	path_buf, path_err := path_from_utf8(path)
	if message, failed := path_err.?; failed {
		return response_error(resource_error_make(.Other, message), allocator)
	}

	// Open directly to avoid a TOCTOU metadata check; inspect metadata on the
	// open handle so directories are reported as not found.
	file, err := file_open(path_buf)
	#partial switch e in err {
	case platform.General_Error:
		#partial switch e {
		case .Not_Exist:
			return response_not_found(fmt.tprintf("Cannot find file %s", path_display), allocator)
		case .Is_Dir:
			return response_not_found(fmt.tprintf("Cannot read directory %s", path_display), allocator)
		}
	}
	if err != nil {
		message := strings.builder_make(context.temp_allocator)
		fmt.sbprintf(&message, "Cannot read file %s: ", path_display)
		support.write_rust_io_error(&message, err)
		return response_error(resource_error_make(.Other, strings.to_string(message)), allocator)
	}
	defer platform.file_close(file)

	if platform.file_is_directory(file) {
		return response_not_found(fmt.tprintf("Cannot read directory %s", path_display), allocator)
	}

	return range_response(file.stream, data_range, fmt.tprintf("Cannot read file %s", path_display), allocator)
}
