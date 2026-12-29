#+build darwin
#+test
#+private file
package mln_sys_darwin

import "core:c"
import "core:strings"
import "core:sync"
import "core:sys/darwin"
import "core:sys/posix"
import "core:testing"
import "mln:support/testkit"

foreign import libsystem "system:System"

@(default_calling_convention = "c")
foreign libsystem {
	// Test-only: reads back the name `pthread_setname_np` gave.
	pthread_getname_np :: proc(thread: posix.pthread_t, name: [^]u8, len: c.size_t) -> posix.Errno ---
}

Thread_Report :: struct {
	set_status:  c.int,
	get_status:  c.int,
	class:       qos_class_t,
	relative:    c.int,
	name_status: posix.Errno,
	name:        [64]u8,
	main:        c.int,
	id:          int,
	// The test's: signaled once the fields above are set, and when to end.
	set, done:   sync.One_Shot_Event,
}

// A thread of its own, so the runner's threads keep their QoS. Its body is
// contextless.
report_thread :: proc "c" (arg: rawptr) -> rawptr {
	r := (^Thread_Report)(arg)
	r.set_status = pthread_set_qos_class_self_np(.USER_INTERACTIVE, 0)
	r.get_status = pthread_get_qos_class_np(posix.pthread_self(), &r.class, &r.relative)
	r.name_status = pthread_setname_np("MLN sys-darwin test")
	pthread_getname_np(posix.pthread_self(), &r.name[0], len(r.name))
	r.main = pthread_main_np()
	r.id = sync.current_thread_id()
	sync.one_shot_event_signal(&r.set)
	sync.one_shot_event_wait(&r.done)
	return nil
}

@(test)
port__libsystem__a_thread_has_a_qos_class_a_name_and_an_id :: proc(t: ^testing.T) {
	testkit.begin(t)
	report: Thread_Report
	thread: posix.pthread_t
	if !testing.expect_value(t, posix.pthread_create(&thread, nil, report_thread, &report), posix.Errno.NONE) {
		return
	}
	sync.one_shot_event_wait(&report.set)
	id, own_id: u64
	testing.expect_value(t, pthread_threadid_np(thread, &id), posix.Errno.NONE)
	testing.expect_value(t, pthread_threadid_np(nil, &own_id), posix.Errno.NONE)
	sync.one_shot_event_signal(&report.done)
	posix.pthread_join(thread, nil)
	testing.expect_value(t, int(id), report.id)
	testing.expect_value(t, int(own_id), sync.current_thread_id())
	testing.expect(t, id != own_id)
	testing.expect_value(t, report.set_status, 0)
	testing.expect_value(t, report.get_status, 0)
	testing.expect_value(t, report.class, qos_class_t.USER_INTERACTIVE)
	testing.expect_value(t, report.relative, 0)
	testing.expect_value(t, report.name_status, posix.Errno.NONE)
	testing.expect_value(t, string(cstring(&report.name[0])), "MLN sys-darwin test")
	testing.expect_value(t, report.main, 0)
}

@(test)
port__libsystem__process_counters_and_the_host_clock_advance :: proc(t: ^testing.T) {
	testkit.begin(t)
	before := mach_absolute_time()
	info: rusage_info_v4
	testing.expect_value(t, darwin.proc_pid_rusage(posix.getpid(), .V4, &info), 0)
	testing.expect(t, info.ri_user_time > 0, "the process has run")
	testing.expect(t, info.ri_resident_size > 0)
	// The process started on the same host clock, before this test.
	testing.expect(t, info.ri_proc_start_abstime > 0 && info.ri_proc_start_abstime <= before)
	testing.expect(t, mach_absolute_time() >= before)
}

@(test)
port__libsystem__load_average_and_sysctl_read_the_system :: proc(t: ^testing.T) {
	testkit.begin(t)
	load: [3]f64
	testing.expect_value(t, getloadavg(&load[0], 1), 1)
	testing.expect(t, load[0] >= 0)

	size: c.size_t
	testing.expect_value(t, sysctlbyname("kern.ostype", nil, &size, nil, 0), 0)
	buffer := make([]u8, size)
	defer delete(buffer)
	testing.expect_value(t, sysctlbyname("kern.ostype", raw_data(buffer), &size, nil, 0), 0)
	testing.expect_value(t, strings.trim_right_null(string(buffer[:size])), "Darwin")
	testing.expect(t, sysctlbyname("kern.no-such-name", nil, &size, nil, 0) != 0)
}

@(test)
port__libsystem__a_spawn_attribute_takes_flags_and_spawns :: proc(t: ^testing.T) {
	testkit.begin(t)
	attr: posix_spawnattr_t
	testing.expect_value(t, posix_spawnattr_init(&attr), posix.Errno.NONE)
	// SETEXEC would replace the test process: set it and clear it again.
	testing.expect_value(t, posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETEXEC), posix.Errno.NONE)
	testing.expect_value(t, posix_spawnattr_setflags(&attr, 0), posix.Errno.NONE)
	pid: posix.pid_t
	argv := [?]cstring{"/usr/bin/true", nil}
	testing.expect_value(t, posix.posix_spawn(&pid, "/usr/bin/true", nil, &attr, &argv[0], nil), posix.Errno.NONE)
	status: c.int
	testing.expect_value(t, posix.waitpid(pid, &status, {}), pid)
	testing.expect(t, posix.WIFEXITED(status) && posix.WEXITSTATUS(status) == 0)
	testing.expect_value(t, posix_spawnattr_destroy(&attr), posix.Errno.NONE)
}

@(test)
port__libsystem__an_exclusive_flock_excludes_another_descriptor :: proc(t: ^testing.T) {
	testkit.begin(t)
	dir := testkit.temp_dir(t)
	path := strings.clone_to_cstring(
		strings.concatenate({dir, "/lock"}, context.temp_allocator),
		context.temp_allocator,
	)
	first := posix.open(path, {.CREAT, .RDWR}, {.IRUSR, .IWUSR})
	second := posix.open(path, {.RDWR})
	defer posix.close(first)
	defer posix.close(second)
	if !testing.expect(t, first >= 0 && second >= 0, "the lock file opens twice") {
		return
	}
	testing.expect_value(t, flock(first, {.EX}), 0)
	testing.expect_value(t, flock(second, {.EX, .NB}), -1)
	testing.expect_value(t, posix.errno(), posix.Errno.EWOULDBLOCK)
	testing.expect_value(t, flock(second, {.SH, .NB}), -1)
	testing.expect_value(t, flock(first, {.UN}), 0)
	testing.expect_value(t, flock(second, {.SH, .NB}), 0)
	testing.expect_value(t, flock(first, {.SH, .NB}), 0)
	testing.expect_value(t, flock(second, {.UN}), 0)
}
