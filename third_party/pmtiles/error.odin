package mln_third_party_pmtiles

import "core:fmt"
import "core:strings"
import "mln:support"
import "mln:sys/platform"

// Errors that can occur while reading and writing `PMTiles` files; nil is
// success.
Pmt_Error :: union {
	Pmt_Error_Invalid_Magic_Number,
	Pmt_Error_Unsupported_Pm_Tiles_Version,
	Pmt_Error_Invalid_Compression,
	Pmt_Error_Unsupported_Compression,
	Pmt_Error_Invalid_Entry,
	Pmt_Error_Invalid_Header,
	Pmt_Error_Index_Entry_Overflow,
	Pmt_Error_Invalid_Tile_Type,
	Pmt_Error_Reading,
	Pmt_Error_Unexpected_Number_Of_Bytes_Returned,
	Pmt_Error_Invalid_Coordinate,
	Pmt_Error_Invalid_Tile_Id,
}

// Invalid magic number in the `PMTiles` file header.
Pmt_Error_Invalid_Magic_Number :: struct {}

// Unsupported `PMTiles` version.
Pmt_Error_Unsupported_Pm_Tiles_Version :: struct {}

// Invalid compression type specified.
Pmt_Error_Invalid_Compression :: struct {}

// Compression type is not supported.
Pmt_Error_Unsupported_Compression :: distinct Compression

// The `PMTiles` entry is invalid.
Pmt_Error_Invalid_Entry :: struct {}

// The `PMTiles` header is invalid.
Pmt_Error_Invalid_Header :: struct {}

// Directory index entry overflow occurred during writing.
Pmt_Error_Index_Entry_Overflow :: struct {}

// The tile type is invalid.
Pmt_Error_Invalid_Tile_Type :: struct {}

// An I/O error occurred. `message` is empty for an OS error, which `errno`
// holds; otherwise it is a constant, the error's text.
Pmt_Error_Reading :: struct {
	errno:   platform.Errno,
	message: string,
}

// Unexpected number of bytes returned during reading: the expected count, then
// the received one.
Pmt_Error_Unexpected_Number_Of_Bytes_Returned :: struct {
	expected: int,
	received: int,
}

// The tile coordinate is invalid: its zoom, x and y.
Pmt_Error_Invalid_Coordinate :: struct {
	z: u8,
	x: u32,
	y: u32,
}

// The tile ID is invalid.
Pmt_Error_Invalid_Tile_Id :: distinct u64

@(private)
IO_ERROR_UNEXPECTED_EOF :: "unexpected end of file"

// Writes `err`'s message to `b`.
pmt_error_format :: proc(b: ^strings.Builder, err: Pmt_Error) {
	switch e in err {
	case Pmt_Error_Invalid_Magic_Number:
		strings.write_string(b, "Invalid magic number")
	case Pmt_Error_Unsupported_Pm_Tiles_Version:
		strings.write_string(b, "Invalid PMTiles version")
	case Pmt_Error_Invalid_Compression:
		strings.write_string(b, "Invalid compression")
	case Pmt_Error_Unsupported_Compression:
		strings.write_string(b, "Unsupported compression ")
		strings.write_string(b, compression_debug_names[Compression(e)])
	case Pmt_Error_Invalid_Entry:
		strings.write_string(b, "Invalid PMTiles entry")
	case Pmt_Error_Invalid_Header:
		strings.write_string(b, "Invalid header")
	case Pmt_Error_Index_Entry_Overflow:
		strings.write_string(b, "Directory index element overflow")
	case Pmt_Error_Invalid_Tile_Type:
		strings.write_string(b, "Invalid tile type")
	case Pmt_Error_Reading:
		strings.write_string(b, "IO Error ")
		io_error_format(b, e)
	case Pmt_Error_Unexpected_Number_Of_Bytes_Returned:
		fmt.sbprintf(b, "Unexpected number of bytes returned [expected: %d, received: %d].", e.expected, e.received)
	case Pmt_Error_Invalid_Coordinate:
		fmt.sbprintf(b, "Invalid coordinate %d/%d/%d", e.z, e.x, e.y)
	case Pmt_Error_Invalid_Tile_Id:
		fmt.sbprintf(b, "Tile ID is too large. Got %d", e)
	}
}

// Writes the message that `e` carries, or for an OS error the system's
// description and its code, as `<description> (os error <code>)`.
@(private)
io_error_format :: proc(b: ^strings.Builder, e: Pmt_Error_Reading) {
	if e.message != "" {
		strings.write_string(b, e.message)
		return
	}
	support.write_rust_os_error(b, i32(e.errno))
}
