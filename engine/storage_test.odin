#+test
package mln_engine

// The file sources' tests, and the helpers they and the offline tests share.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import "mln:sys/platform"
import mln_wire "mln:wire"

// The path of a fixture in the package's testdata/test/fixtures. In memory from
// `allocator`, temp memory by default.
@(private, require_results)
fixture :: proc(relative: string, allocator := context.temp_allocator) -> string {
	return support.path_join(testkit.crate_file("crates/core/engine", "testdata/test/fixtures"), relative, allocator)
}

// Requests `resource` from `source` and waits for its first answer, which
// the source sends from any thread. The caller owns the answer: free it with
// `response_destroy`. The request is from `allocator`.
@(private, require_results)
answer :: proc(source: ^File_Source, resource: ^Resource, allocator := context.allocator) -> Response {
	answered, first := support.channel_make(Response, response_destroy, allocator)
	defer support.receiver_destroy(&first)
	request := file_source_ext_request(
		source,
		resource,
		support.closure_create(answered, proc(env: rawptr, response: Response) {
				_ = support.sender_send((^support.Sender(Response))(env)^, response)
			}, support.sender_destroy, allocator),
		allocator,
	)
	defer request_destroy(&request)
	response, ok := support.receiver_recv(first)
	fmt.assertf(ok, "an answer")
	return response
}

// A pool for a test's file sources. Returns memory from `allocator`; free it
// with `pool_destroy`.
@(private, require_results)
storage_tests_pool :: proc(allocator := context.allocator) -> Pool {
	return pool_make(4, allocator)
}

// `size` bytes that don't compress. A strong reference from `allocator`;
// release it with `support.arc_release`.
@(private, require_results)
incompressible :: proc(size: int, allocator := context.allocator) -> Data {
	// xorshift64*: any seed but zero gives a sequence without a pattern
	// deflate can use.
	state := u64(0x9E37_79B9_7F4A_7C15)
	bytes := make([dynamic]u8, 0, size, allocator)
	for _ in 0 ..< size {
		state ~= state >> 12
		state ~= state << 25
		state ~= state >> 27
		append(&bytes, u8((state * 0x2545_F491_4F6C_DD1D) >> 56))
	}
	return mln_wire.shared_bytes_create(bytes, allocator)
}

// Holds a worker's thread in `hold`, until the guard `paused` is destroyed:
// send `hold` to the worker, then call `paused_wait`, which returns once the
// thread is held, after the work already sent to it. The work sent meanwhile
// queues up and runs in one go after that. Destroy the guard before the
// worker's owner, whose destruction waits for the worker.
//
// The caller owns both. Memory from `allocator`; free `paused` with
// `paused_destroy`.
@(private, require_results)
pause :: proc(allocator := context.allocator) -> (paused: Paused, hold: support.Job) {
	Hold :: struct {
		paused:  support.Sender(struct {}), // Owned.
		resumed: support.Receiver(struct {}), // Owned.
	}
	is_paused, resumed: support.Receiver(struct {})
	held, resume: support.Sender(struct {})
	held, is_paused = support.channel_make(struct {}, nil, allocator)
	resume, resumed = support.channel_make(struct {}, nil, allocator)
	hold = support.job_make(
		Hold{held, resumed},
		proc(hold: ^Hold) {
			_ = support.sender_send(hold.paused)
			// Returns once `paused_destroy` drops its sender.
			_, _ = support.receiver_recv(hold.resumed)
		},
		proc(hold: ^Hold) {
			support.sender_destroy(&hold.paused)
			support.receiver_destroy(&hold.resumed)
		},
		allocator,
	)
	return {_is_paused = is_paused, _resume = resume}, hold
}

// Resumes the thread that `pause` holds when it is destroyed.
@(private)
Paused :: struct {
	_is_paused: support.Receiver(struct {}), // Owned: until `paused_wait`.
	_resume:    support.Sender(struct {}), // Owned.
}

// Returns once the thread that got `hold` is held.
@(private)
paused_wait :: proc(self: ^Paused) {
	_, ok := support.receiver_recv(self._is_paused)
	fmt.assertf(ok, "the thread holds")
	support.receiver_destroy(&self._is_paused)
}

// Resumes the thread.
@(private)
paused_destroy :: proc(self: ^Paused) {
	support.receiver_destroy(&self._is_paused)
	support.sender_destroy(&self._resume)
}

// Numbers the directories of `temp_path`.
@(private = "file")
temp_path_counter: int // atomic

// A fresh path in a temporary directory of its own. The directory is
// unique to this process, so concurrent test runs never share a file, and
// destroying the guard removes it with everything SQLite wrote beside the
// path. A directory that can't be made ends the test with its path.
//
// Returns memory from `allocator`; free it with `temp_path_destroy`.
@(private, require_results)
temp_path :: proc(name: string, allocator := context.allocator) -> Temp_Path {
	n := sync.atomic_add_explicit(&temp_path_counter, 1, .Seq_Cst)
	temp_dir, _ := os.temp_directory(context.temp_allocator)
	temp_dir, _ = os.replace_path_separators(temp_dir, '/', context.temp_allocator)
	dir := support.path_join(temp_dir, fmt.tprintf("mln-storage-test-%d-%d", os.get_pid(), n), allocator)
	// A test process that died leaves its directory, and a later one can have
	// its id.
	_ = os.remove_all(dir)
	if err := platform.path_make_directories(dir); err != nil && err != .Exist {
		b := strings.builder_make(context.temp_allocator)
		support.write_rust_io_error(&b, err)
		fmt.panicf("Cannot create %s: %s", dir, strings.to_string(b))
	}
	path := support.path_join(dir, name, allocator)
	return {dir = dir, path = path, allocator = allocator}
}

// A path from `temp_path`, with its directory.
@(private)
Temp_Path :: struct {
	dir:       string, // Owned.
	path:      string, // Owned.
	allocator: runtime.Allocator,
}

// Another path in the same directory. In memory from `allocator`, temp memory
// by default.
@(private, require_results)
temp_path_sibling :: proc(self: ^Temp_Path, name: string, allocator := context.temp_allocator) -> string {
	return support.path_join(self.dir, name, allocator)
}

// Writes the path.
@(private)
temp_path_format :: proc(b: ^strings.Builder, self: ^Temp_Path) {
	strings.write_string(b, self.path)
}

// Removes the directory with everything in it, and frees the paths.
@(private)
temp_path_destroy :: proc(self: ^Temp_Path) {
	if self.dir == "" {
		return
	}
	_ = os.remove_all(self.dir)
	delete(self.dir, self.allocator)
	delete(self.path, self.allocator)
	self^ = {}
}

// feature: sqlite-cache
when HAS_CACHE_DATABASE {
	// A callback for an operation of a `Database_File_Source`, and where
	// `database_result_wait` gets what it was called with.
	@(private)
	database_callback_make :: proc(
		$T: typeid,
	) -> (
		done: support.Task(Database_Result(T)),
		result: support.Receiver(Database_Result(T)),
	) {
		Done :: struct {
			tx:        support.Sender(Database_Result(T)), // Owned.
			allocator: runtime.Allocator,
		}
		tx, rx := support.channel_make(Database_Result(T))
		callback := support.task_make(
		Done{tx, context.allocator},
		proc(done: ^Done, result: Database_Result(T)) {
			// The error lives in the database thread's temp memory.
			result := result
			result.err = database_error_clone(result.err, done.allocator)
			assert(support.sender_send(done.tx, result))
		},
		proc(done: ^Done) {
			support.sender_destroy(&done.tx)
		},
		)
		return callback, rx
	}

	// Waits until the callback was called. Takes ownership of `result`. The
	// caller owns `value`; `err` is in the caller's temp memory.
	@(private)
	database_result_wait :: proc(result: support.Receiver(Database_Result($T))) -> (value: T, err: Database_Error) {
		rx := result
		defer support.receiver_destroy(&rx)
		called, received := support.receiver_recv(rx)
		assert(received, "callback")
		err = database_error_clone(called.err, context.temp_allocator)
		database_error_destroy(&called.err)
		return called.value, err
	}
}

// A function that sees the rendered fields of every thread's warnings and
// errors. Crosses threads. `message` is borrowed for the call.
@(private)
Watch :: support.Closure(proc(env: rawptr, message: string))

// A watch and the id its guard removes it by.
@(private = "file")
Watches_Entry :: struct {
	id:    int,
	watch: Watch, // Owned.
}

@(private = "file")
watch_list: struct {
	mutex:   sync.Mutex,
	watches: [dynamic]Watches_Entry, // guarded by mutex. Owned: from `support.process_allocator()`.
}

// Hands the library's warnings and errors to the process's `watch`es. `data` is
// nil.
@(private = "file")
watcher_on_event :: proc(data: rawptr, event: ^support.Event) {
	if !strings.has_prefix(event.target, "mln_") || event.level < .Warn {
		return
	}
	message := strings.builder_make(context.temp_allocator)
	// `message` is the first field of a `tracing` event.
	strings.write_string(&message, " message=")
	support.event_write_line(&message, event^)
	watches := &watch_list
	sync.guard(&watches.mutex)
	for entry in watches.watches {
		entry.watch.call(entry.watch.env, strings.to_string(message))
	}
}

// The subscriber that `watch` installs.
@(private = "file")
watcher := support.Subscriber {
	event = watcher_on_event,
}

// The id of the next watch.
@(private = "file")
watch_next_id: int // atomic

// Installs `watcher` once.
@(private = "file")
watch_install: sync.Once

// The guard that `watch` returns: destroying it removes the watch.
// Holds the watch's id, or nil once it was removed.
@(private)
Unwatch :: distinct Maybe(int)

// Removes the watch, which sees nothing after that, and destroys it.
@(private)
unwatch_destroy :: proc(self: ^Unwatch) {
	id, watching := self.?
	if !watching {
		return
	}
	self^ = nil
	removed: Watch
	{
		watches := &watch_list
		sync.guard(&watches.mutex)
		for entry, i in watches.watches {
			if entry.id == id {
				removed = entry.watch
				ordered_remove(&watches.watches, i)
				break
			}
		}
	}
	support.closure_destroy(&removed)
}

// Hands the rendered fields of every thread's warnings and errors to
// `watch_` until the guard is destroyed (`unwatch_destroy`), for a test of work
// on a thread it doesn't own. It sees the records of the tests that share its
// process too. Takes ownership of `watch_`.
@(private, require_results)
watch :: proc(watch_: Watch) -> Unwatch {
	sync.once_do(&watch_install, proc() {
		watch_list.watches = make([dynamic]Watches_Entry, support.process_allocator())
		fmt.assertf(support.log_set_global(&watcher), "the test binary has no other global subscriber")
	})
	id := sync.atomic_add_explicit(&watch_next_id, 1, .Relaxed)
	watches := &watch_list
	sync.guard(&watches.mutex)
	append(&watches.watches, Watches_Entry{id, watch_})
	return Unwatch(id)
}

// Tests of the helpers above and of storage_stub_file_source.odin.

// The responses a request got, on the threads that sent them.
@(private = "file")
Answers :: support.Receiver(Response)

// Requests `url`'s style from `stub`; the responses reach `answers`.
@(private = "file")
request_style :: proc(stub: ^Stub_File_Source, url: string) -> (request: Request, answers: Answers) {
	answered: support.Sender(Response)
	answered, answers = support.channel_make(Response, response_destroy)
	resource := resource_style(url)
	defer resource_destroy(&resource)
	request = file_source_ext_request(
		&stub.file_source,
		&resource,
		support.closure_create(answered, proc(env: rawptr, response: Response) {
				_ = support.sender_send((^support.Sender(Response))(env)^, response)
			}, support.sender_destroy),
	)
	return
}

// Whether `answers` holds a response now, which this drops.
@(private = "file")
answered_now :: proc(answers: Answers) -> bool {
	response, ok, _ := support.receiver_try_recv(answers)
	response_destroy(&response)
	return ok
}

@(private = "file")
expect_urls :: proc(t: ^testing.T, resources: [dynamic]Resource, urls: []string, loc := #caller_location) {
	resources := resources
	defer stub_file_source_resources_destroy(&resources)
	testing.expect_value(t, len(resources), len(urls), loc)
	for resource, i in resources {
		testing.expect_value(t, resource.url, urls[i], loc)
	}
}

@(private = "file")
no_content :: proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
	return response_no_content()
}

// A failed response is retried at the next poll, which the waker asks for from
// another thread, through the queue.
@(test)
port__storage__stub_file_source__a_queue_polls_until_the_answer_is_no_error :: proc(t: ^testing.T) {
	testkit.begin(t)
	turns := queue_make(int)
	defer queue_destroy(&turns)
	stub := stub_file_source_on_queue(&turns, .Asynchronous)
	defer support.arc_release(stub)
	calls := 0
	stub_file_source_set_response(
		stub,
		.Style,
		support.closure_create(&calls, proc(env: rawptr, _: ^Resource) -> Maybe(Response) {
				calls := (^^int)(env)^
				calls^ += 1
				switch calls^ {
				case 1:
					return nil
				case 2:
					return response_not_found("not yet")
				}
				return response_no_content()
			}),
	)

	request, answers := request_style(stub, "a")
	defer support.receiver_destroy(&answers)
	defer request_destroy(&request)
	testing.expect_value(t, calls, 0)
	state := 0
	for calls < 3 {
		queue_park(&turns)
		_ = queue_run_once(&turns, &state)
	}

	failed, _, _ := support.receiver_try_recv(answers)
	testing.expect(t, response_is_error(&failed))
	response_destroy(&failed)
	answered, ok, _ := support.receiver_try_recv(answers)
	testing.expect(t, ok && response_is_no_content(&answered))
	response_destroy(&answered)
	expect_urls(t, stub_file_source_held(stub), {})
	expect_urls(t, stub_file_source_requests(stub), {"a"})
}

// The last reference to a stub ends the requests it holds, and waits for the
// thread that calls its waker, which then asks for a poll of nothing.
@(test)
port__storage__stub_file_source__dropping_a_stub_ends_its_requests :: proc(t: ^testing.T) {
	testkit.begin(t)
	turns := queue_make(int)
	defer queue_destroy(&turns)
	stub := stub_file_source_on_queue(&turns, .Asynchronous)
	stub_file_source_set_response(stub, .Style, {
		call = proc(env: rawptr, _: ^Resource) -> Maybe(Response) {
			return nil
		},
	})
	request, answers := request_style(stub, "a")
	defer support.receiver_destroy(&answers)
	defer request_destroy(&request)
	state := 0
	_ = queue_run_once(&turns, &state)
	support.arc_release(stub)
	_, ok := support.receiver_recv(answers)
	testing.expect(t, !ok)
	_ = queue_run_once(&turns, &state)
}

// A synchronous stub answers inside `load`, the answer for every kind first,
// and holds the requests that have none.
@(test)
port__storage__stub_file_source__a_synchronous_stub_answers_in_load :: proc(t: ^testing.T) {
	testkit.begin(t)
	stub := stub_file_source_create(.Synchronous)
	defer support.arc_release(stub)
	stub_file_source_set_response(stub, .Style, {call = no_content})
	stub_file_source_set_response(stub, .Style, {call = no_content})
	request, answers := request_style(stub, "a")
	testing.expect(t, answered_now(answers))
	request_destroy(&request)
	support.receiver_destroy(&answers)

	stub_file_source_set_global_response(stub, {
		call = proc(env: rawptr, _: ^Resource) -> Maybe(Response) {
			return nil
		},
	})
	request, answers = request_style(stub, "b")
	testing.expect(t, !answered_now(answers))
	expect_urls(t, stub_file_source_held(stub), {"b"})
	request_destroy(&request)
	support.receiver_destroy(&answers)
	expect_urls(t, stub_file_source_held(stub), {})
	expect_urls(t, stub_file_source_cancelled(stub), {"a", "b"})
	expect_urls(t, stub_file_source_requests(stub), {"a", "b"})
}

// A test takes held requests by predicate, the newest, all and by waiting, and
// a request that is taken and dropped unanswered ends.
@(test)
port__storage__stub_file_source__a_test_takes_held_requests :: proc(t: ^testing.T) {
	testkit.begin(t)
	stub := stub_file_source_create(.Manual)
	defer support.arc_release(stub)
	requests: [5]Request
	answers: [5]Answers
	for url, i in ([5]string{"a", "b", "c", "d", "e"}) {
		requests[i], answers[i] = request_style(stub, url)
	}
	defer for i in 0 ..< len(requests) {
		request_destroy(&requests[i])
		support.receiver_destroy(&answers[i])
	}

	is_b :: proc(resource: ^Resource) -> bool {
		return resource.url == "b"
	}
	resource, responder, ok := stub_file_source_take_first(stub, is_b)
	testing.expect(t, ok)
	testing.expect_value(t, resource.url, "b")
	resource_destroy(&resource)
	responder_destroy(&responder)
	_, received := support.receiver_recv(answers[1])
	testing.expect(t, !received)
	_, _, ok = stub_file_source_take_first(stub, is_b)
	testing.expect(t, !ok)

	resource, responder, ok = stub_file_source_take_newest(stub)
	testing.expect(t, ok)
	testing.expect_value(t, resource.url, "e")
	responder_send(&responder, response_no_content())
	testing.expect(t, answered_now(answers[4]))
	resource_destroy(&resource)
	responder_destroy(&responder)

	resource, responder = stub_file_source_wait_for_held(stub)
	testing.expect_value(t, resource.url, "a")
	resource_destroy(&resource)
	responder_destroy(&responder)

	taken := stub_file_source_take_held(stub)
	defer delete(taken, context.allocator)
	testing.expect_value(t, len(taken), 2)
	urls := [2]string{"c", "d"}
	for &held, i in taken {
		testing.expect_value(t, held.resource.url, urls[i])
		stub_file_source_take_held_result_destroy(&held)
	}
	_, _, ok = stub_file_source_take_newest(stub)
	testing.expect(t, !ok)
}

// `stub_file_source_wait_for_held` wakes for a request from another thread.
@(test)
port__storage__stub_file_source__waiting_for_a_request_from_another_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	stub := stub_file_source_create(.Manual)
	defer support.arc_release(stub)
	thread_, err := spawn("requester", support.job_make(stub, proc(stub: ^^Stub_File_Source) {
			resource := resource_style("a")
			defer resource_destroy(&resource)
			response := answer(&stub^.file_source, &resource)
			response_destroy(&response)
		}))
	testing.expect_value(t, err, nil)
	resource, responder := stub_file_source_wait_for_held(stub)
	testing.expect_value(t, resource.url, "a")
	responder_send(&responder, response_no_content())
	_ = join_handle_join(thread_)
	resource_destroy(&resource)
	responder_destroy(&responder)
}

// `stub_file_source_respond_held` answers what it has an answer for, keeps the
// rest, and `stub_file_source_respond_again` answers the former until they are
// cancelled.
@(test)
port__storage__stub_file_source__held_requests_are_answered_again :: proc(t: ^testing.T) {
	testkit.begin(t)
	stub := stub_file_source_create(.Manual)
	defer support.arc_release(stub)
	first, first_answers := request_style(stub, "a")
	defer support.receiver_destroy(&first_answers)
	second, second_answers := request_style(stub, "b")
	defer support.receiver_destroy(&second_answers)
	defer request_destroy(&second)

	stub_file_source_respond_held(stub, proc(resource: ^Resource) -> (response: Response, ok: bool) {
		if resource.url == "b" {
			return
		}
		return response_no_content(), true
	})
	testing.expect(t, answered_now(first_answers))
	testing.expect(t, !answered_now(second_answers))
	expect_urls(t, stub_file_source_held(stub), {"b"})

	stub_file_source_respond_again(
		stub,
		proc(_: ^Resource) -> (response: Response, ok: bool) {return response_no_content(), true},
	)
	testing.expect(t, answered_now(first_answers))
	testing.expect(t, !answered_now(second_answers))
	request_destroy(&first)
	stub_file_source_respond_again(
		stub,
		proc(_: ^Resource) -> (response: Response, ok: bool) {return response_no_content(), true},
	)
	testing.expect(t, !answered_now(first_answers))

	stub_file_source_set_response(stub, .Style, {call = no_content})
	stub_file_source_respond_to_all(stub)
	testing.expect(t, answered_now(second_answers))
	expect_urls(t, stub_file_source_held(stub), {})
}

// The thread that `pause` holds runs what was sent to it meanwhile in one go.
@(test)
port__storage__tests__pause_holds_a_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	tasks, waiting := support.channel_make(support.Job, proc(task: ^support.Job) {
		support.job_discard(task)
	})
	defer support.sender_destroy(&tasks)
	worker, err := spawn("worker", support.job_make(waiting, proc(waiting: ^support.Receiver(support.Job)) {
			for {
				task := support.receiver_recv(waiting^) or_break
				support.job_run(&task)
			}
		}, proc(waiting: ^support.Receiver(support.Job)) {
			support.receiver_destroy(waiting)
		}))
	testing.expect_value(t, err, nil)

	paused, hold := pause()
	_ = support.sender_send(tasks, hold)
	paused_wait(&paused)
	ran := false
	_ = support.sender_send(tasks, support.job_make(&ran, proc(ran: ^^bool) {
			ran^^ = true
		}))
	paused_destroy(&paused)
	paused_destroy(&paused)
	support.sender_destroy(&tasks)
	_ = join_handle_join(worker)
	testing.expect(t, ran)
}

@(test)
port__storage__tests__temp_paths_are_removed_with_their_directory :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := temp_path("a.db")
	other := temp_path("a.db")
	defer temp_path_destroy(&other)
	testing.expect(t, path.path != other.path)
	testing.expect(t, os.is_directory(path.dir))
	sibling := temp_path_sibling(&path, "b.db")
	testing.expect(t, strings.has_suffix(sibling, "/b.db"))
	for file in ([2]string{path.path, sibling}) {
		testing.expect_value(t, os.write_entire_file(file, "x"), nil)
	}
	b := strings.builder_make(context.temp_allocator)
	temp_path_format(&b, &path)
	testing.expect_value(t, strings.to_string(b), path.path)
	dir := strings.clone(path.dir, context.temp_allocator)
	temp_path_destroy(&path)
	temp_path_destroy(&path)
	testing.expect(t, !os.exists(dir))
	testing.expect(t, os.exists(fixture("storage/assets")))
}

// The first bytes of the sequence, computed apart from `incompressible`, from
// its three shifts and one multiplication.
@(test)
port__storage__tests__incompressible_bytes :: proc(t: ^testing.T) {
	testkit.begin(t)
	data := incompressible(8)
	defer support.arc_release(data)
	testing.expect_value(t, len(data.bytes), 8)
	for byte_, i in ([8]u8{0xd, 0x54, 0xa8, 0x7d, 0x90, 0x9d, 0xd5, 0x67}) {
		testing.expect_value(t, data.bytes[i], byte_)
	}
}

// A watch sees the warnings of every thread with their fields, the library's
// only, until its guard is destroyed.
@(test)
port__storage__tests__a_watch_sees_warnings_until_it_is_dropped :: proc(t: ^testing.T) {
	testkit.begin(t)
	seen, watched := support.channel_make(struct {})
	defer support.receiver_destroy(&watched)
	unwatch := watch(support.closure_create(seen, proc(env: rawptr, message: string) {
				if message == " message=a watched event url=port-watch-test count=2" {
					_ = support.sender_send((^support.Sender(struct {}))(env)^)
				}
			}, support.sender_destroy))
	log := proc(level: support.Level, target: string) {
		support.log_event(level, target, "a watched event", {"url", support.Str("port-watch-test")}, {"count", i64(2)})
	}
	log(.Info, "mln_engine::storage")
	log(.Error, "another_crate")
	_, ok, _ := support.receiver_try_recv(watched)
	testing.expect(t, !ok)
	log(.Warn, "mln_engine::storage")
	_, ok, _ = support.receiver_try_recv(watched)
	testing.expect(t, ok)
	unwatch_destroy(&unwatch)
	unwatch_destroy(&unwatch)
	log(.Warn, "mln_engine::storage")
	_, received := support.receiver_recv(watched)
	testing.expect(t, !received)
}

// A waker that sends to `wake`, which it owns.
@(private = "file")
sending_waker :: proc(wake: support.Sender(struct {})) -> ^Stub_File_Source_Waker {
	return support.arc_closure_create(wake, proc(env: rawptr) {
			_ = support.sender_send((^support.Sender(struct {}))(env)^)
		}, support.sender_destroy)
}

// How many wakes have come since the last count.
@(private = "file")
wakes_now :: proc(woken: support.Receiver(struct {})) -> int {
	count := 0
	for {
		_, ok, _ := support.receiver_try_recv(woken)
		if !ok {
			return count
		}
		count += 1
	}
}

// An asynchronous stub asks for a poll once until the poll starts, and a poll
// asks again only for the requests it leaves, unless a request that came
// meanwhile has asked.
@(test)
port__storage__stub_file_source__a_stub_asks_for_one_poll_at_a_time :: proc(t: ^testing.T) {
	testkit.begin(t)
	// An answer that requests another style the first time.
	Asker :: struct {
		stub:    ^Stub_File_Source,
		request: Request,
		answers: Answers,
	}
	wake, woken := support.channel_make(struct {})
	defer support.receiver_destroy(&woken)
	stub := stub_file_source_create(.Asynchronous)
	stub_file_source_set_waker(stub, sending_waker(wake))
	asker := Asker {
		stub = stub,
	}
	stub_file_source_set_response(
		stub,
		.Style,
		support.closure_create(&asker, proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
				asker := (^^Asker)(env)^
				if resource.url == "asks" && asker.request.shared == nil {
					asker.request, asker.answers = request_style(asker.stub, "later")
				}
				return nil
			}),
	)
	testing.expect(t, file_source_can_request(&stub.file_source, nil))
	first, first_answers := request_style(stub, "asks")
	second, second_answers := request_style(stub, "b")
	testing.expect_value(t, wakes_now(woken), 1)
	// The request that the poll's answer makes asks for the next poll, so the
	// poll doesn't.
	stub_file_source_poll(stub)
	testing.expect_value(t, wakes_now(woken), 1)
	testing.expect(t, stub.state.waker_timer == nil)
	expect_urls(t, stub_file_source_held(stub), {"asks", "b", "later"})
	// A poll asks for the next from another thread, once.
	stub_file_source_poll(stub)
	_, ok := support.receiver_recv(woken)
	testing.expect(t, ok)
	third, third_answers := request_style(stub, "c")
	testing.expect_value(t, wakes_now(woken), 0)

	for request in ([]^Request{&first, &second, &third, &asker.request}) {
		request_destroy(request)
	}
	// Nobody waits, so the poll asks for no other.
	stub_file_source_poll(stub)
	// This waits for the threads that wake.
	support.arc_release(stub)
	testing.expect_value(t, wakes_now(woken), 0)
	for answers in ([]^Answers{&first_answers, &second_answers, &third_answers, &asker.answers}) {
		support.receiver_destroy(answers)
	}
}

// A request that its requester cancelled gets no answer, whichever way the test
// answers the rest, and a manual stub never asks for a poll.
@(test)
port__storage__stub_file_source__cancelled_requests_are_never_answered :: proc(t: ^testing.T) {
	testkit.begin(t)
	// An answer that counts its calls, and ends `ends` with the first.
	Counted :: struct {
		calls: int,
		ends:  ^Request,
	}
	count :: proc(resource: ^Resource, counted: ^Counted) -> (response: Response, ok: bool) {
		counted.calls += 1
		if counted.ends != nil {
			request_destroy(counted.ends)
		}
		return response_no_content(), true
	}
	stored_count :: proc(env: rawptr, resource: ^Resource) -> Maybe(Response) {
		response, _ := count(resource, (^Counted)(env))
		return response
	}
	counted: Counted
	{
		wake, woken := support.channel_make(struct {})
		defer support.receiver_destroy(&woken)
		stub := stub_file_source_create(.Manual)
		defer support.arc_release(stub)
		stub_file_source_set_waker(stub, sending_waker(wake))
		stub_file_source_set_response(stub, .Style, {call = stored_count, env = &counted})
		for respond in 0 ..< 2 {
			request, answers := request_style(stub, "a")
			defer support.receiver_destroy(&answers)
			request_destroy(&request)
			if respond == 0 {
				stub_file_source_respond_to_all(stub)
			} else {
				stub_file_source_respond_held(stub, count, &counted)
			}
		}
		testing.expect_value(t, counted.calls, 0)
		testing.expect_value(t, wakes_now(woken), 0)

		request, answers := request_style(stub, "a")
		defer support.receiver_destroy(&answers)
		stub_file_source_respond_held(stub, count, &counted)
		testing.expect_value(t, counted.calls, 1)
		request_destroy(&request)
		stub_file_source_respond_again(stub, count, &counted)
		testing.expect_value(t, counted.calls, 1)
	}
	// An answer ends the request behind it while a poll runs.
	for polls in ([]bool{false, true}) {
		stub := stub_file_source_create(.Asynchronous if polls else .Manual)
		defer support.arc_release(stub)
		first, first_answers := request_style(stub, "a")
		defer support.receiver_destroy(&first_answers)
		defer request_destroy(&first)
		second, second_answers := request_style(stub, "b")
		defer support.receiver_destroy(&second_answers)
		counted = {
			ends = &second,
		}
		stub_file_source_set_response(stub, .Style, {call = stored_count, env = &counted})
		if polls {
			stub_file_source_poll(stub)
		} else {
			stub_file_source_respond_to_all(stub)
		}
		testing.expect_value(t, counted.calls, 1)
		testing.expect(t, answered_now(first_answers) && !answered_now(second_answers))
		expect_urls(t, stub_file_source_cancelled(stub), {"b"})
	}
}

// The panics that fail a test: a request without an answer, and an answer to
// the requests of a stub that isn't manual.
@(private = "file")
expect_stub_panics :: proc(t: ^testing.T, name, message: string, body: proc(stub: ^Stub_File_Source)) {
	if testkit.in_child_run() {
		stub := stub_file_source_create(.Synchronous)
		defer support.arc_release(stub)
		body(stub)
		return
	}
	if !testkit.require_service(t, testkit.HAS_THREAD_END, "the message of a panic") {
		return
	}
	run, ok := testkit.child_run(t, {name})
	if !ok {
		return
	}
	testing.expectf(t, !run.exited || run.exit_code != 0, "the child passed:\n%s", run.output)
	testing.expectf(t, strings.contains(run.output, message), "the child printed:\n%s", run.output)
}

@(test)
port__storage__stub_file_source__an_unexpected_request_panics :: proc(t: ^testing.T) {
	testkit.begin(t)
	expect_stub_panics(t, #procedure, "unexpected Style request: a", proc(stub: ^Stub_File_Source) {
		request, answers := request_style(stub, "a")
		request_destroy(&request)
		support.receiver_destroy(&answers)
	})
}

@(test)
port__storage__stub_file_source__only_a_manual_stub_responds_to_all :: proc(t: ^testing.T) {
	testkit.begin(t)
	MESSAGE :: "this method can only be called with ResponseType::Manual"
	expect_stub_panics(t, #procedure, MESSAGE, stub_file_source_respond_to_all)
}
