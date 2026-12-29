package mln_sys_platform

import "core:os"
import "core:strings"
import win32 "core:sys/windows"

// What core:os doesn't have, or doesn't report the system's code of. A path is
// UTF-8 and must not hold a NUL, which would end it; `/` and `\` both separate
// its components.

// A file open for positioned reads, which threads can share.
File_Handle :: distinct win32.HANDLE

// No file: `INVALID_HANDLE_VALUE`.
FILE_HANDLE_NONE :: File_Handle(~uintptr(0))

// The most bytes that one call reads.
@(private = "file")
READ_LIMIT :: 1 << 30

// The longest path that the system takes without a prefix, less the room for the
// name of a file in it.
@(private = "file")
PLAIN_PATH_MAX :: win32.MAX_PATH - 12

// Opens the file for reading. The caller closes it with `file_handle_close`.
// Meanwhile others can read, change, rename and remove it, as on Unix.
@(require_results)
file_handle_open :: proc(path: string) -> (file: File_Handle, err: Errno) {
	handle := open_handle(path, win32.FILE_GENERIC_READ, win32.OPEN_EXISTING, win32.FILE_ATTRIBUTE_NORMAL) or_return
	return File_Handle(handle), NO_ERROR
}

file_handle_close :: proc(file: File_Handle) {
	win32.CloseHandle(win32.HANDLE(file))
}

// Reads once from `file` at `offset`: fewer bytes than `buf` has room for may
// come before the file's end, where 0 do. An offset past `i64` is an error.
@(require_results)
file_handle_read_at :: proc(file: File_Handle, buf: []u8, offset: u64) -> (n: int, err: Errno) {
	if offset > u64(max(i64)) {
		// The system reads two of these as the file's own position and its end.
		return 0, Errno(win32.ERROR_NEGATIVE_SEEK)
	}
	at := win32.OVERLAPPED {
		OffsetFull = offset,
	}
	read: win32.DWORD
	if !win32.ReadFile(win32.HANDLE(file), raw_data(buf), win32.DWORD(min(len(buf), READ_LIMIT)), &read, &at) {
		if errno := last_errno(); errno != Errno(win32.ERROR_HANDLE_EOF) {
			return 0, errno
		}
		return 0, NO_ERROR
	}
	return int(read), NO_ERROR
}

// Opens the file `path` for reading and writing, making it if there is none, and
// closes it.
@(require_results)
path_touch :: proc(path: string) -> Errno {
	handle := open_handle(
		path,
		win32.FILE_GENERIC_READ | win32.FILE_GENERIC_WRITE,
		win32.OPEN_ALWAYS,
		win32.FILE_ATTRIBUTE_NORMAL,
	) or_return
	win32.CloseHandle(handle)
	return NO_ERROR
}

// Whether `path` names a file that isn't a directory, through symlinks; an error
// when it names nothing, or its metadata can't be read.
@(require_results)
path_is_file :: proc(path: string) -> (is_file: bool, err: Errno) {
	// Asking for no access is enough for the metadata, and a directory opens only
	// with this flag.
	handle := open_handle(path, 0, win32.OPEN_EXISTING, win32.FILE_FLAG_BACKUP_SEMANTICS) or_return
	defer win32.CloseHandle(handle)
	metadata: win32.BY_HANDLE_FILE_INFORMATION
	if !win32.GetFileInformationByHandle(handle, &metadata) {
		return false, last_errno()
	}
	return metadata.dwFileAttributes & win32.FILE_ATTRIBUTE_DIRECTORY == 0, NO_ERROR
}

// Removes the file `path`, never a directory.
@(require_results)
path_remove_file :: proc(path: string) -> Errno {
	if !win32.DeleteFileW(wide_path(path)) {
		return last_errno()
	}
	return NO_ERROR
}

// The absolute path of the file or directory `path`, without symlinks, and with
// `/` between its components as on other systems: `C:/maps/a.db`, or
// `//server/share/a.db`. Returns memory from `allocator`.
@(require_results)
path_canonical :: proc(path: string, allocator := context.allocator) -> (canonical: string, err: Errno) {
	// Both open a directory without access to what it holds.
	handle := open_handle(path, 0, win32.OPEN_EXISTING, win32.FILE_FLAG_BACKUP_SEMANTICS) or_return
	defer win32.CloseHandle(handle)
	buf := make([]u16, win32.MAX_PATH, context.temp_allocator)
	for {
		n := int(win32.GetFinalPathNameByHandleW(handle, cstring16(raw_data(buf)), win32.DWORD(len(buf)), 0))
		if n == 0 {
			return "", last_errno()
		}
		if n < len(buf) {
			buf = buf[:n]
			break
		}
		// The room that it asks for, with the NUL.
		buf = make([]u16, n, context.temp_allocator)
	}
	verbatim, _ := win32.utf16_to_utf8(buf, context.temp_allocator)
	prefix := ""
	if share := strings.trim_prefix(verbatim, `\\?\UNC\`); len(share) != len(verbatim) {
		prefix, verbatim = "//", share
	}
	plain, _ := strings.replace_all(strings.trim_prefix(verbatim, `\\?\`), `\`, "/", context.temp_allocator)
	return strings.concatenate({prefix, plain}, allocator), NO_ERROR
}

// Maps the first `size` bytes of `file` for reading; `file_unmap` unmaps them.
// The mapping outlives the open file, which can't be shortened meanwhile.
@(require_results)
file_map :: proc(file: ^File, size: int) -> (bytes_: []u8, err: Errno) {
	if size == 0 {
		// The system maps no empty file.
		return nil, NO_ERROR
	}
	mapping := win32.CreateFileMappingW(
		win32.HANDLE(os.fd(file)),
		nil,
		win32.PAGE_READONLY,
		win32.DWORD(size >> 32),
		win32.DWORD(size & 0xffff_ffff),
		nil,
	)
	if mapping == nil {
		return nil, last_errno()
	}
	// A view keeps its mapping.
	defer win32.CloseHandle(mapping)
	address := win32.MapViewOfFile(mapping, win32.FILE_MAP_READ, 0, 0, uint(size))
	if address == nil {
		return nil, last_errno()
	}
	return ([^]u8)(address)[:size], NO_ERROR
}

file_unmap :: proc(bytes_: []u8) {
	if len(bytes_) > 0 {
		win32.UnmapViewOfFile(raw_data(bytes_))
	}
}

// The caller closes the handle.
@(private = "file", require_results)
open_handle :: proc(path: string, access, creation, flags: win32.DWORD) -> (handle: win32.HANDLE, err: Errno) {
	SHARE_ALL :: win32.FILE_SHARE_READ | win32.FILE_SHARE_WRITE | win32.FILE_SHARE_DELETE
	handle = win32.CreateFileW(wide_path(path), access, SHARE_ALL, nil, creation, flags, nil)
	if handle == win32.INVALID_HANDLE_VALUE {
		return nil, last_errno()
	}
	return handle, NO_ERROR
}

// `path` as the system's calls take it, a long one with the prefix that it needs;
// an empty path, which names nothing, for one that isn't UTF-8. In temp memory.
@(private, require_results)
wide_path :: proc(path: string) -> cstring16 {
	// The system replaces a `/` itself, but not after the prefix.
	backslashed, _ := strings.replace_all(path, "/", `\`, context.temp_allocator)
	wide := win32.utf8_to_wstring(backslashed, context.temp_allocator)
	if wide == nil {
		return ""
	}
	if len(path) < PLAIN_PATH_MAX || strings.has_prefix(backslashed, `\\?\`) {
		return wide
	}
	room := win32.GetFullPathNameW(wide, 0, nil, nil)
	full := make([]u16, room, context.temp_allocator)
	n := win32.GetFullPathNameW(wide, room, cstring16(raw_data(full)), nil)
	if n == 0 || n >= room {
		return wide
	}
	absolute, _ := win32.utf16_to_utf8(full[:n], context.temp_allocator)
	prefix := `\\?\`
	if share := strings.trim_prefix(absolute, `\\`); len(share) != len(absolute) {
		prefix, absolute = `\\?\UNC\`, share
	}
	return win32.utf8_to_wstring(
		strings.concatenate({prefix, absolute}, context.temp_allocator),
		context.temp_allocator,
	)
}
