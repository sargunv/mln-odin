#+test
#+private file
#+build !js
package mln_sys_platform

import "base:runtime"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "mln:support/testkit"

@(test)
port__platform__an_empty_variable_is_set :: proc(t: ^testing.T) {
	testkit.begin(t)
	NAME :: "MLN_PLATFORM_TEST_EMPTY"
	_, set := environment_lookup(NAME, context.temp_allocator)
	testing.expect(t, !set)
	testing.expect_value(t, os.set_env(NAME, ""), nil)
	value, found := environment_lookup(NAME, context.temp_allocator)
	testing.expect(t, found && value == "")
}

@(test)
port__platform__a_file_is_made_read_mapped_and_removed :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	path := strings.concatenate({dir, "/a"}, context.temp_allocator)
	_, missing := path_is_file(path)
	testing.expect(t, errno_is_not_found(missing))
	testing.expect_value(t, path_touch(path), NO_ERROR)

	file, create_err := file_create(path)
	testing.expect_value(t, create_err, nil)
	n, write_err := file_write(file, transmute([]u8)string("0123456789"))
	testing.expect_value(t, n, 10)
	testing.expect_value(t, write_err, nil)
	file_close(file)
	is_file, err := path_is_file(path)
	testing.expect(t, is_file && err == NO_ERROR)

	handle, open_err := file_handle_open(path)
	testing.expect_value(t, open_err, NO_ERROR)
	buf: [8]u8
	got, read_err := file_handle_read_at(handle, buf[:], 6)
	testing.expect_value(t, read_err, NO_ERROR)
	testing.expect_value(t, string(buf[:got]), "6789")
	got, read_err = file_handle_read_at(handle, buf[:], 10)
	testing.expect(t, got == 0 && read_err == NO_ERROR)
	_, read_err = file_handle_read_at(handle, buf[:], 1 << 63)
	testing.expect(t, read_err != NO_ERROR)
	file_handle_close(handle)

	opened, _ := file_open(path)
	testing.expect(t, !file_is_directory(opened))
	bytes, map_err := file_map(opened, 10)
	file_close(opened)
	testing.expect_value(t, map_err, NO_ERROR)
	testing.expect_value(t, string(bytes), "0123456789")
	file_unmap(bytes)

	testing.expect_value(t, path_remove_file(path), NO_ERROR)
	testing.expect(t, errno_is_not_found(path_remove_file(path)))
	_, gone := file_handle_open(path)
	testing.expect(t, errno_is_not_found(gone))
}

@(test)
port__platform__an_empty_file_maps_to_no_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := strings.concatenate({testkit.temp_dir(t), "/empty"}, context.temp_allocator)
	testing.expect_value(t, path_touch(path), NO_ERROR)
	file, _ := file_open(path)
	defer file_close(file)
	bytes, err := file_map(file, 0)
	testing.expect_value(t, err, NO_ERROR)
	testing.expect_value(t, len(bytes), 0)
	file_unmap(bytes)
}

// Windows takes a path of more than 260 characters only in another form.
@(test)
port__platform__a_long_path_works_as_a_short_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	name := strings.repeat("long", 20, context.temp_allocator)
	for _ in 0 ..< 4 {
		dir = strings.concatenate({dir, "/", name}, context.temp_allocator)
	}
	testing.expect_value(t, path_make_directories(dir), nil)
	path := strings.concatenate({dir, "/a"}, context.temp_allocator)
	testing.expect_value(t, path_touch(path), NO_ERROR)
	is_file, _ := path_is_file(path)
	testing.expect(t, is_file)
	canonical, err := path_canonical(path, context.temp_allocator)
	testing.expect_value(t, err, NO_ERROR)
	testing.expect(t, strings.has_suffix(canonical, path[len(path) - 4 * (len(name) + 1):]))
	testing.expect_value(t, path_remove_file(path), NO_ERROR)
}

@(test)
port__platform__a_canonical_path_has_no_symlinks :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	target := strings.concatenate({dir, "/target"}, context.temp_allocator)
	link := strings.concatenate({dir, "/link"}, context.temp_allocator)
	testing.expect_value(t, path_touch(target), NO_ERROR)
	testing.expect_value(t, testkit.symlink(target, link), nil)
	of_target, target_err := path_canonical(target, context.temp_allocator)
	of_link, link_err := path_canonical(link, context.temp_allocator)
	testing.expect(t, target_err == NO_ERROR && link_err == NO_ERROR)
	testing.expect(t, strings.has_suffix(of_target, "/target"))
	testing.expect_value(t, of_link, of_target)
	_, err := path_canonical(strings.concatenate({dir, "/none"}, context.temp_allocator), context.temp_allocator)
	testing.expect(t, errno_is_not_found(err))
}

@(test)
port__platform__error_texts_and_codes :: proc(t: ^testing.T) {
	testkit.begin(t)
	b := strings.builder_make(context.temp_allocator)
	code, ok := error_code(General_Error.Not_Exist)
	testing.expect(t, ok && errno_is_not_found(Errno(code)))
	testing.expect(t, error_is_not_found(General_Error.Not_Exist) && error_is_not_found(Errno(code)))
	testing.expect(t, !error_is_not_found(nil) && !error_is_not_found(General_Error.Exist))
	write_errno_text(&b, code)
	testing.expect_value(
		t,
		strings.to_string(b),
		"The system cannot find the file specified." when ODIN_OS == .Windows else "No such file or directory",
	)
}

@(test)
port__platform__a_thread_has_its_name_and_id_and_runs_its_exit :: proc(t: ^testing.T) {
	testkit.begin(t)
	Seen :: struct {
		id:     int,
		name:   [64]u8,
		length: int,
		exits:  int, // atomic
		thread: Thread,
		joined: Errno, // what the thread's join of itself gave
		go:     sync.Sema,
		ready:  sync.Sema,
	}
	@(static) seen: Seen
	thread, err := thread_start(1 << 20, proc "c" (data: rawptr) -> rawptr {
			context = runtime.default_context()
			seen := (^Seen)(data)
			thread_set_name("mln-platform")
			seen.id = thread_current_id()
			seen.length = len(thread_name(&seen.name))
			thread_at_exit(proc "c" (_: rawptr) {
				sync.atomic_add_explicit(&seen.exits, 1, .Release)
			})
			sync.sema_post(&seen.ready)
			sync.sema_wait(&seen.go)
			seen.joined = thread_join(seen.thread)
			return nil
		}, &seen)
	testing.expect_value(t, err, NO_ERROR)
	sync.sema_wait(&seen.ready)
	testing.expect_value(t, thread_id(thread), seen.id)
	testing.expect(t, seen.id != thread_current_id())
	testing.expect_value(t, string(seen.name[:seen.length]), "mln-platform")
	seen.thread = thread
	sync.sema_post(&seen.go)
	testing.expect_value(t, thread_join(thread), NO_ERROR)
	testing.expect(t, seen.joined != NO_ERROR)
	testing.expect_value(t, sync.atomic_load_explicit(&seen.exits, .Acquire), 1)
}

@(test)
port__platform__a_library_that_is_missing_says_why :: proc(t: ^testing.T) {
	testkit.begin(t)
	library, problem := library_open("mln-no-such-library")
	testing.expect(t, library == nil && problem != "")
}

@(test)
port__platform__the_clock_never_goes_back :: proc(t: ^testing.T) {
	testkit.begin(t)
	first := clock_now()
	second := clock_now()
	testing.expect(t, first._nsec > 0 && second._nsec >= first._nsec)
}

// A clone of a descriptor is of the same file, and outlives the descriptor.
@(test)
port__platform__a_cloned_descriptor_is_of_the_same_file :: proc(t: ^testing.T) {
	testkit.begin(t)
	when ODIN_OS != .Windows {
		path := strings.concatenate({testkit.temp_dir(t), "/file"}, context.temp_allocator)
		testing.expect_value(t, path_touch(path), NO_ERROR)
		file, open_err := file_handle_open(path)
		if !testing.expect_value(t, open_err, NO_ERROR) do return
		fd := FD(file)
		clone, err := fd_clone(fd)
		if !testing.expect_value(t, err, NO_ERROR) do return
		of_fd, _ := fd_identity(fd)
		file_handle_close(file)
		of_clone, clone_err := fd_identity(clone)
		testing.expect_value(t, clone_err, NO_ERROR)
		testing.expect_value(t, of_clone, of_fd)
		fd_close(clone)
	}
}
