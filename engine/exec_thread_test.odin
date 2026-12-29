#+test
#+private file
package mln_engine

@(require) import "base:runtime" // Darwin
import "core:c"
@(require) import "core:os" // Darwin
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
@(require) import "mln:sys/darwin"
import "mln:sys/platform"

when ODIN_OS == .Darwin {
	foreign import pthread "system:System"
} else {
	foreign import pthread "system:c"
}

@(default_calling_convention = "c")
foreign pthread {
	pthread_getname_np :: proc(thread: posix.pthread_t, name: [^]u8, len: c.size_t) -> posix.Errno ---
}

@(test)
exec__thread__tests__names_the_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	thread, err := builder_spawn(builder("parse"), support.task_from_proc(proc(name: ^string) {
			buf: [64]u8
			if pthread_getname_np(posix.pthread_self(), &buf[0], len(buf)) == .NONE {
				name^ = strings.clone(string(cstring(&buf[0])))
			}
		}))
	testing.expect_value(t, err, platform.NO_ERROR)
	name := join_handle_join(thread)
	defer delete(name)
	testing.expect_value(t, name, "parse")
}

// A flag that a test and its thread share.
Shared_Flag :: struct {
	using arc: support.Arc,
	set:       bool, // atomic
}

flag_is_set :: proc(flag: ^Shared_Flag) -> bool {
	return sync.atomic_load_explicit(&flag.set, .Seq_Cst)
}

// What the gated thread holds.
Gated :: struct {
	gate: support.Receiver(struct {}),
	flag: ^Shared_Flag, // Strong.
}

// A library thread that ends once `gate` closes, and the flag that it sets as
// it ends.
gated :: proc(t: ^testing.T) -> (joined: Joined, open: support.Sender(struct {}), ended: ^Shared_Flag) {
	gate: support.Receiver(struct {})
	open, gate = support.channel_make(struct {})
	ended = support.arc_create(Shared_Flag{})
	flag := support.arc_clone(ended)
	thread, err := spawn("gated", support.job_make(Gated{gate, flag}, proc(captured: ^Gated) {
			_, _ = support.receiver_recv(captured.gate)
			sync.atomic_store_explicit(&captured.flag.set, true, .Seq_Cst)
		}, proc(captured: ^Gated) {
			support.receiver_destroy(&captured.gate)
			support.arc_release(captured.flag)
		}))
	testing.expect_value(t, err, platform.NO_ERROR)
	return joined_make(thread), open, ended
}

@(test)
exec__thread__tests__a_drop_on_a_host_thread_waits_for_the_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	joined, open, ended := gated(t)
	defer support.arc_release(ended)
	support.sender_destroy(&open)
	joined_destroy(&joined)
	testing.expect(t, flag_is_set(ended))
}

@(test)
exec__thread__tests__a_drop_on_a_library_thread_leaves_the_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The gated thread may outlive the test, whose allocator it must not use.
	context.allocator = support.process_allocator()
	joined, open, ended := gated(t)
	defer support.arc_release(ended)
	owner, err := spawn("owner", support.job_make(joined, proc(joined: ^Joined) {
			joined_destroy(joined)
		}))
	testing.expect_value(t, err, platform.NO_ERROR)
	_ = join_handle_join(owner)
	testing.expect(t, !flag_is_set(ended))
	support.sender_destroy(&open)
}

@(test)
exec__thread__tests__a_drop_on_the_thread_itself_leaves_it :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The thread may outlive the test, whose allocator it must not use.
	context.allocator = support.process_allocator()
	joined, joined_here := support.channel_make(Joined, joined_destroy)
	thread, err := spawn("itself", support.job_make(joined_here, proc(joined_here: ^support.Receiver(Joined)) {
			own, ok := support.receiver_recv(joined_here^)
			assert(ok)
			joined_destroy(&own)
		}, proc(joined_here: ^support.Receiver(Joined)) {
			support.receiver_destroy(joined_here)
		}))
	testing.expect_value(t, err, platform.NO_ERROR)
	testing.expect(t, support.sender_send(joined, joined_make(thread)))
	// The thread ends, and nothing waits for it.
	support.sender_destroy(&joined)
}

// The priorities of a display thread and of a normal thread that it starts,
// each as the thread reads its own.
display_then_normal :: proc(t: ^testing.T, read: proc() -> $P) -> (display, normal: P) {
	Both :: struct {
		display, normal: P,
	}
	thread, err := spawn_with_priority(
		"display",
		.Display,
		support.task_make(read, proc(read: ^proc() -> P, both: ^Both) {
				normal, normal_err := spawn("normal", support.task_make(read^, proc(read: ^proc() -> P, own: ^P) {
							own^ = read^()
						}))
				assert(normal_err == .NONE)
				both.normal = join_handle_join(normal)
				both.display = read^()
			}),
	)
	testing.expect_value(t, err, platform.NO_ERROR)
	both := join_handle_join(thread)
	return both.display, both.normal
}

when ODIN_OS == .Darwin {
	@(test)
	exec__thread__tests__a_normal_thread_started_by_a_display_thread_has_the_default_class :: proc(t: ^testing.T) {
		testkit.begin(t)
		class :: proc() -> darwin.qos_class_t {
			class := darwin.qos_class_t.UNSPECIFIED
			relative: c.int
			darwin.pthread_get_qos_class_np(posix.pthread_self(), &class, &relative)
			return class
		}
		display, normal := display_then_normal(t, class)
		testing.expect_value(t, display, darwin.qos_class_t.USER_INTERACTIVE)
		testing.expect_value(t, normal, darwin.qos_class_t.DEFAULT)
	}
}

@(test)
exec__thread__tests__a_detached_thread_is_left_to_end_alone :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The gated thread may outlive the test, whose allocator it must not use.
	context.allocator = support.process_allocator()
	joined, open, ended := gated(t)
	defer support.arc_release(ended)
	joined_detach(&joined)
	joined_destroy(&joined)
	testing.expect(t, !flag_is_set(ended))
	support.sender_destroy(&open)
}

@(test)
port__exec__thread__a_taken_thread_is_the_takers_to_join :: proc(t: ^testing.T) {
	testkit.begin(t)
	joined, open, ended := gated(t)
	defer support.arc_release(ended)
	taken, ok := joined_take(&joined)
	testing.expect(t, ok)
	joined_destroy(&joined)
	testing.expect(t, !flag_is_set(ended))
	support.sender_destroy(&open)
	_ = join_handle_join(taken)
	testing.expect(t, flag_is_set(ended))
}

@(test)
port__exec__thread__work_whose_thread_cannot_start_drops :: proc(t: ^testing.T) {
	testkit.begin(t)
	dropped := 0
	// More stack than an address space holds, in whole pages.
	too_big := Builder {
		name       = "too big",
		stack_size = max(int) &~ 0xffff,
	}
	_, err := builder_spawn(too_big, support.job_make(&dropped, proc(_: ^^int) {
			assert(false, "the thread started")
		}, proc(dropped: ^^int) {
			dropped^^ += 1
		}))
	testing.expect(t, err != .NONE)
	testing.expect_value(t, dropped, 1)
}

// What the thread under test counts the drop of its thread-local value in.
@(thread_local)
drops_here: ^int

// The thread-local values drop on their thread, while it still has them, before
// a join returns.
@(test)
port__exec__thread__a_thread_drops_its_thread_locals_before_a_join_returns :: proc(t: ^testing.T) {
	testkit.begin(t)
	drops := 0
	thread, err := builder_spawn(builder("destructors"), support.job_make(&drops, proc(drops: ^^int) {
			drops_here = drops^
			support.thread_destructor_register({
				run = proc(_: rawptr) {
					if drops_here != nil {
						drops_here^ += 1
					}
				},
			})
			assert(drops^^ == 0)
		}))
	testing.expect_value(t, err, platform.NO_ERROR)
	_ = join_handle_join(thread)
	testing.expect_value(t, drops, 1)
}

// A thread that nothing joins is detached, so that the system frees it as it
// ends.
@(test)
port__exec__thread__a_destroyed_handle_detaches_its_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The gated thread may outlive the test, whose allocator it must not use.
	context.allocator = support.process_allocator()
	joined, open, ended := gated(t)
	defer support.arc_release(ended)
	handle, ok := joined_take(&joined)
	testing.expect(t, ok)
	thread := handle.thread
	join_handle_destroy(&handle)
	join_handle_destroy(&handle)
	// It is detached already, and still runs.
	testing.expect_value(t, posix.pthread_detach(thread), posix.Errno.EINVAL)
	testing.expect(t, !flag_is_set(ended))
	support.sender_destroy(&open)
}

when ODIN_OS == .Darwin {
	foreign import libsystem "system:System"

	// <malloc/malloc.h>
	Malloc_Statistics :: struct {
		blocks_in_use:   u32,
		size_in_use:     uint,
		max_size_in_use: uint,
		size_allocated:  uint,
	}

	@(default_calling_convention = "c")
	foreign libsystem {
		// A nil `zone` sums every zone.
		malloc_zone_statistics :: proc(zone: rawptr, stats: ^Malloc_Statistics) ---
	}

	// The bytes of the process's live blocks.
	heap_in_use :: proc() -> int {
		statistics: Malloc_Statistics
		malloc_zone_statistics(nil, &statistics)
		return int(statistics.size_in_use)
	}
}

// A thread that called core:os frees the temp arenas that core:os keeps for
// it, before a join returns. The test counts the bytes of a process of its
// own, as other tests allocate too.
@(test)
port__exec__thread__a_thread_that_called_os_frees_its_temp_arenas :: proc(t: ^testing.T) {
	testkit.begin(t)
	when ODIN_OS == .Darwin {
		if !testkit.in_child_run() {
			run_, ok := testkit.child_run(t, {#procedure})
			if !ok do return
			testing.expectf(t, run_.exited && run_.exit_code == 0, "%s", run_.output)
			return
		}
		round :: proc(t: ^testing.T) {
			thread, err := builder_spawn(builder("files"), support.job_from_proc(proc() {
					_ = os.exists("/no/such/file")
					_, _ = os.lookup_env("MLN_NO_SUCH_VARIABLE", context.temp_allocator)
				}))
			if testing.expect_value(t, err, platform.NO_ERROR) {
				_ = join_handle_join(thread)
			}
		}
		ROUNDS :: 8
		round(t)
		before := heap_in_use()
		for _ in 0 ..< ROUNDS {
			round(t)
		}
		growth := heap_in_use() - before
		// Each arena's first block takes 4 MiB.
		testing.expectf(t, growth < runtime.Megabyte, "%d bytes leaked in %d threads", growth, ROUNDS)
	}
}
