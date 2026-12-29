package mln_sys_platform

import "base:runtime"
import "core:io"

// There are no files: what opens or changes one fails with `.Unsupported`.

File :: struct {
	stream: File_Stream,
}

// What a `File` reads and writes through, in `file.stream`.
File_Stream :: struct {
	procedure: File_Stream_Proc,
	data:      rawptr,
}

// core:os's of the same name.
File_Stream_Proc :: #type proc(
	stream_data: rawptr,
	mode: File_Stream_Mode,
	p: []byte,
	offset: i64,
	whence: io.Seek_From,
	allocator: runtime.Allocator,
) -> (
	n: i64,
	err: Error,
)

// core:os's of the same name.
File_Stream_Mode :: enum {
	Close,
	Flush,
	Read,
	Read_At,
	Write,
	Write_At,
	Seek,
	Size,
	Destroy,
	Query,
	Fstat,
}

file_open :: proc(path: string) -> (file: ^File, err: Error) {
	return nil, .Unsupported
}

file_close :: proc(file: ^File) -> Error {
	return .Unsupported
}

file_read :: proc(file: ^File, buf: []byte) -> (n: int, err: Error) {
	return 0, .Unsupported
}

file_read_full :: proc(file: ^File, buf: []byte) -> (n: int, err: Error) {
	return 0, .Unsupported
}

file_write :: proc(file: ^File, bytes_: []byte) -> (n: int, err: Error) {
	return 0, .Unsupported
}

file_seek :: proc(file: ^File, offset: i64, whence: io.Seek_From) -> (position: i64, err: Error) {
	return 0, .Unsupported
}

file_size :: proc(file: ^File) -> (size: i64, err: Error) {
	return 0, .Unsupported
}

@(require_results)
file_create :: proc(path: string) -> (file: ^File, err: Error) {
	return nil, .Unsupported
}

@(require_results)
file_is_directory :: proc(file: ^File) -> bool {
	return false
}

path_rename :: proc(old_path, new_path: string) -> Error {
	return .Unsupported
}

path_remove :: proc(path: string) -> Error {
	return .Unsupported
}

path_is_directory :: proc(path: string) -> bool {
	return false
}

path_make_directories :: proc(path: string) -> Error {
	return .Unsupported
}
