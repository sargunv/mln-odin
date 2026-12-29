#+test
package mln_engine

// `read_range` is visible to the package, as storage_local_file_request.odin's
// `read_file` names it; the rest is the file's.

import "base:runtime"
import "core:bytes"
import "core:io"
import "core:os"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

// `file`'s bytes, as `read_range_with_size` reads them. Returns memory from
// `allocator`.
@(private, require_results)
read_range :: proc(
	file: os.File_Stream,
	data_range: Maybe([2]u64),
	allocator := context.allocator,
) -> (
	data: [dynamic]u8,
	err: Range_Read_Error,
) {
	read := read_range_with_size(file, data_range, allocator)
	return read.data, read.err
}

// Reads and seeks as its cursor does, but fails every read after its
// first `good` bytes.
@(private = "file")
Failing :: struct {
	cursor:    bytes.Reader, // Its bytes `s`: Owned.
	good:      u64,
	allocator: runtime.Allocator,
}

@(private = "file")
failing_destroy :: proc(self: ^Failing) {
	delete(self.cursor.s, self.allocator)
	self^ = {}
}

// The error of a read past the first `good` bytes, whose text is `UNREADABLE`.
// An `os.Error` carries no text of its own, so it is an error of the OS.
@(private = "file")
UNREADABLE_ERROR :: os.Platform_Error(1117 when ODIN_OS == .Windows else 5) // `ERROR_IO_DEVICE`, `EIO`
@(private = "file")
UNREADABLE ::
	"The request could not be performed because of an I/O device error. (os error 1117)" when ODIN_OS ==
	.Windows else "I/O error (os error 5)" when ODIN_PLATFORM_SUBTARGET ==
	.Android else "Input/output error (os error 5)"

@(private = "file")
failing_read :: proc(self: ^Failing, buffer: []u8) -> (n: int, err: os.Error) {
	left := max(i64(self.good) - self.cursor.i, 0)
	if left == 0 {
		return 0, UNREADABLE_ERROR
	}
	len_ := min(len(buffer), int(left))
	return bytes.reader_read(&self.cursor, buffer[:len_])
}

@(private = "file")
failing_seek :: proc(self: ^Failing, offset: i64, whence: io.Seek_From) -> (position: i64, err: os.Error) {
	return bytes.reader_seek(&self.cursor, offset, whence)
}

// `self` as a file. Borrows `self`.
@(private = "file")
failing_stream :: proc(self: ^Failing) -> os.File_Stream {
	return {
		procedure = proc(
			stream_data: rawptr,
			mode: os.File_Stream_Mode,
			p: []u8,
			offset: i64,
			whence: io.Seek_From,
			_: runtime.Allocator,
		) -> (
			n: i64,
			err: os.Error,
		) {
			failing := (^Failing)(stream_data)
			#partial switch mode {
			case .Read:
				count := 0
				count, err = failing_read(failing, p)
				return i64(count), err
			case .Seek:
				return failing_seek(failing, offset, whence)
			}
			return 0, .Unsupported
		},
		data = self,
	}
}

// `self` as a file. Borrows `self`.
@(private = "file")
cursor_stream :: proc(self: ^bytes.Reader) -> os.File_Stream {
	return {
		procedure = proc(
			stream_data: rawptr,
			mode: os.File_Stream_Mode,
			p: []u8,
			offset: i64,
			whence: io.Seek_From,
			_: runtime.Allocator,
		) -> (
			n: i64,
			err: os.Error,
		) {
			cursor := (^bytes.Reader)(stream_data)
			#partial switch mode {
			case .Read:
				count := 0
				count, err = bytes.reader_read(cursor, p)
				return i64(count), err
			case .Seek:
				return bytes.reader_seek(cursor, offset, whence)
			}
			return 0, .Unsupported
		},
		data = self,
	}
}

// `err.to_string()`. In temp memory.
@(private = "file")
to_string :: proc(err: Range_Read_Error) -> string {
	b := strings.builder_make(context.temp_allocator)
	range_read_error_format(&b, err)
	return strings.to_string(b)
}

@(test)
storage__local_file_request__tests__a_read_error_fails_the_read :: proc(t: ^testing.T) {
	testkit.begin(t)
	failing :: proc() -> Failing {
		self := Failing {
			good      = 4,
			allocator = context.allocator,
		}
		bytes.reader_init(&self.cursor, transmute([]u8)strings.clone("0123456789"))
		return self
	}
	{
		file := failing()
		defer failing_destroy(&file)
		_, err := read_range(failing_stream(&file), nil)
		testing.expect_value(t, to_string(err), UNREADABLE)
	}
	{
		file := failing()
		defer failing_destroy(&file)
		_, err := read_range(failing_stream(&file), [2]u64{2, 8})
		testing.expect_value(t, to_string(err), UNREADABLE)
	}
	{
		file := failing()
		defer failing_destroy(&file)
		data, err := read_range(failing_stream(&file), [2]u64{1, 3})
		defer delete(data)
		testing.expect(t, err == nil)
		testing.expect_value(t, string(data[:]), "123")
	}
}

@(test)
storage__local_file_request__tests__a_range_reads_its_bytes_up_to_the_end :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Reads `data_range` of a fresh `Cursor` over `file`.
	read :: proc(file: string, data_range: Maybe([2]u64)) -> (data: string, err: Range_Read_Error) {
		cursor: bytes.Reader
		bytes.reader_init(&cursor, transmute([]u8)file)
		bytes_ := read_range(cursor_stream(&cursor), data_range, context.temp_allocator) or_return
		return string(bytes_[:]), nil
	}
	Case :: struct {
		data_range: Maybe([2]u64),
		expected:   string,
	}
	file := "0123456789"
	cases := []Case {
		{nil, "0123456789"},
		{[2]u64{2, 4}, "234"},
		{[2]u64{9, 9}, "9"},
		{[2]u64{8, 20}, "89"},
		{[2]u64{0, max(u64)}, "0123456789"},
	}
	for c in cases {
		data, err := read(file, c.data_range)
		testing.expectf(t, err == nil, "%v: %v", c.data_range, err)
		testing.expect_value(t, data, c.expected)
	}
	for range in ([][2]u64{{10, 10}, {11, 20}, {5, 4}}) {
		_, err := read(file, range)
		_, invalid_input := err.(Range_Read_Error_Invalid_Input)
		testing.expectf(t, invalid_input, "%v: %v", range, err)
	}
	_, err := read("", [2]u64{0, 0})
	_, invalid_input := err.(Range_Read_Error_Invalid_Input)
	testing.expectf(t, invalid_input, "%v", err)
}

// A read of many blocks, of a file that doesn't tell its size.
@(test)
port__storage__local_file_request__a_long_file_reads_whole :: proc(t: ^testing.T) {
	testkit.begin(t)
	content := make([]u8, 100_000)
	defer delete(content)
	for &byte_, i in content {
		byte_ = u8(i % 251)
	}
	for range in ([]Maybe([2]u64){nil, [2]u64{0, max(u64)}, [2]u64{7, 99_998}, [2]u64{8192, 16_383}}) {
		cursor: bytes.Reader
		bytes.reader_init(&cursor, content)
		data, err := read_range(cursor_stream(&cursor), range)
		defer delete(data)
		testing.expectf(t, err == nil, "%v: %v", range, err)
		expected := content
		if r, ok := range.?; ok {
			expected = content[r[0]:min(r[1], u64(len(content) - 1)) + 1]
		}
		testing.expectf(t, bytes.equal(data[:], expected), "%v: %d bytes", range, len(data))
	}
}
