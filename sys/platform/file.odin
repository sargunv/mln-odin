#+build !js
package mln_sys_platform

import "core:os"

// Files by path, and open ones as core:os has them. handle_unix.odin has what
// it lacks.

File :: os.File

// What a `File` reads and writes through, in `file.stream`.
File_Stream :: os.File_Stream
File_Stream_Mode :: os.File_Stream_Mode

// Opens a file: for reading, unless `flags` says otherwise. The caller closes it
// with `file_close`.
file_open :: os.open
file_close :: os.close
file_read :: os.read
// Reads until the buffer is full; `.EOF` where the file ends before.
file_read_full :: os.read_full
file_write :: os.write
file_seek :: os.seek
file_size :: os.file_size

// Makes the file `path`, or empties it, and opens it for writing. The caller
// closes it with `file_close`.
@(require_results)
file_create :: proc(path: string) -> (file: ^File, err: Error) {
	return os.open(path, {.Write, .Create, .Trunc}, os.Permissions_Default_File)
}

// False also when its metadata can't be read.
@(require_results)
file_is_directory :: proc(file: ^File) -> bool {
	metadata, err := os.fstat(file, context.temp_allocator)
	return err == nil && metadata.type == .Directory
}

// Renames a file, over another that has the name.
path_rename :: os.rename
// Removes a file or an empty directory.
path_remove :: os.remove
path_is_directory :: os.is_directory

when ODIN_OS != .Linux { 	// file_linux.odin
	// Makes a directory and its parents; `.Exist` where it is there.
	path_make_directories :: os.make_directory_all
}
