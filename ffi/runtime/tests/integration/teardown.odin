#+test
#+private file
package mln_ffi_runtime_tests_integration

// Dropping a runtime or a render session waits for the threads that it owns to
// end, and a drop on one of the library's threads doesn't wait there.

import "core:c"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import "mln:support"
import "mln:support/testkit"
import httpmock "mln:third_party/httpmock"

when ODIN_OS == .Darwin {
	foreign import pthread "system:System"
} else {
	foreign import pthread "system:c"
}

@(default_calling_convention = "c")
foreign pthread {
	pthread_getname_np :: proc(thread: posix.pthread_t, name: [^]u8, len: c.size_t) -> posix.Errno ---
}

// The calling thread's name, and a flag that it sets once it has ended.
//
// A handle whose clones share the flag: free each with `ended_destroy`.
Ended :: struct {
	thread: string, // Owned, from the process's allocator.
	// Counts one once the thread has ended.
	flag:   Count, // Owned.
}

ended_clone :: proc(self: ^Ended) -> Ended {
	return {strings.clone(self.thread, support.process_allocator()), count_clone(&self.flag)}
}

ended_destroy :: proc(self: ^Ended) {
	delete(self.thread, support.process_allocator())
	count_destroy(&self.flag)
	self^ = {}
}

// What `ended_here` made on this thread. Its destructor sets the flag as the
// thread's locals are destroyed, which is after the thread's work and before a
// join of it returns.
@(thread_local)
thread_ended: Maybe(Ended)

ended_here :: proc() -> Ended {
	if ended, ok := &thread_ended.?; ok {
		return ended_clone(ended)
	}
	buffer: [64]u8
	name := "unnamed"
	if pthread_getname_np(posix.pthread_self(), &buffer[0], len(buffer)) == .NONE && buffer[0] != 0 {
		name = string(cstring(&buffer[0]))
	}
	thread_ended = Ended{strings.clone(name, support.process_allocator()), count_make()}
	support.thread_destructor_register({
		run = proc(_: rawptr) {
			if ended, ok := &thread_ended.?; ok {
				count_add(&ended.flag)
				ended_destroy(ended)
			}
			thread_ended = nil
		},
	})
	return ended_clone(&thread_ended.?)
}

ended_has :: proc(self: ^Ended) -> bool {
	return count_get(&self.flag) > 0
}

// Waits until the thread has ended.
ended_wait :: proc(self: ^Ended) {
	count_wait_for(&self.flag, 1)
}

// The runtime's thread. Free it with `ended_destroy`.
runtime_thread :: proc(map_: ^mln_runtime.Map, loc := #caller_location) -> Ended {
	return wait_with_core(
		map_,
		proc(_: ^mln_engine.Map) -> Ended {return ended_here()},
		destroy_r = ended_destroy,
		loc = loc,
	)
}

// Attaches an offscreen target whose frame wake increments `dropped` when
// retired during teardown. Takes ownership of `dropped`.
attach_tracking_wake :: proc(map_: ^mln_runtime.Map, dropped: Count, loc := #caller_location) {
	// The wake's destroy adds to the captured count.
	options := mln_runtime.Attach_Options {
		frame_wake = support.arc_closure_create(dropped, proc(env: rawptr) {}, proc(env: ^Count) {
				count_add(env)
				count_destroy(env)
			}, support.process_allocator()),
	}
	wait(command(map_, mln_runtime.map_attach_target, offscreen({64, 64}), options), loc)
}

online_runtime :: proc(loc := #caller_location) -> mln_runtime.Runtime {
	options := online_options()
	defer mln_engine.context_options_destroy(&options)
	return runtime_make(&options, loc)
}

default_runtime :: proc(loc := #caller_location) -> mln_runtime.Runtime {
	options: mln_engine.Context_Options
	return runtime_make(&options, loc)
}

// A server of the empty style at /style.json. Free it with
// `httpmock.mock_server_destroy`.
style_server :: proc(loc := #caller_location) -> ^httpmock.Mock_Server {
	server, err := httpmock.mock_server_start(support.process_allocator())
	fmt.assertf(err == nil, "the mock server starts: %v", err, loc = loc)
	httpmock.mock_server_mock(server, {method = "GET", path = "/style.json"}, {status = 200, body = EMPTY_STYLE})
	return server
}

// Sets a resource transform that changes nothing and sends the thread that it
// runs on: that of the runtime's network file source. The channel of the
// threads goes to the test, which frees each with `ended_destroy`.
send_network_thread :: proc(runtime_: ^mln_runtime.Runtime, loc := #caller_location) -> support.Receiver(Ended) {
	Captures :: struct {
		mutex:   sync.Mutex,
		network: support.Sender(Ended), // guarded by mutex. Owned.
	}
	Transform :: support.Closure(
		proc(env: rawptr, kind: mln_engine.Kind, url: string, finished: mln_engine.Finished_Callback),
	)
	network, network_thread := support.channel_make(Ended, ended_destroy, support.process_allocator())
	transform := Transform(
		support.closure_create(
			Captures{network = network},
			proc(env: rawptr, _: mln_engine.Kind, _: string, finished: mln_engine.Finished_Callback) {
				c_, finished := (^Captures)(env), finished
				if sync.guard(&c_.mutex) {
					support.sender_send(c_.network, ended_here())
				}
				transformed := mln_engine.Transformed {
					allocator = support.process_allocator(),
				}
				support.task_run(&finished, mln_engine.Transform_Result{value = transformed})
			},
			proc(env: ^Captures) {support.sender_destroy(&env.network)},
			support.process_allocator(),
		),
	)
	wait(command(runtime_, mln_runtime.runtime_set_resource_transform, transform), loc)
	return network_thread
}

load_style :: proc(map_: ^mln_runtime.Map, server: ^httpmock.Mock_Server, loc := #caller_location) {
	url := httpmock.mock_server_url(server, "/style.json", context.temp_allocator)
	wait(command(map_, mln_runtime.map_set_style_url, url), loc)
}

@(test)
teardown__dropping_a_runtime_waits_for_its_threads :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, mln_engine.HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	server := style_server()
	defer httpmock.mock_server_destroy(server)
	runtime_ := online_runtime()
	defer mln_runtime.runtime_destroy(&runtime_)
	// The resource transform runs on the thread of the runtime's network
	// file source.
	network_thread := send_network_thread(&runtime_)
	defer support.receiver_destroy(&network_thread)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	load_style(&map_, server)
	threads := [2]Ended{runtime_thread(&map_), receive(network_thread)}
	mln_runtime.map_destroy(&map_)
	mln_runtime.runtime_destroy(&runtime_)
	for &ended in threads {
		testing.expectf(t, ended_has(&ended), "the runtime's %s thread runs", ended.thread)
		ended_destroy(&ended)
	}
}

@(test)
teardown__dropping_a_runtime_waits_for_its_network_thread_that_a_request_holds :: proc(t: ^testing.T) {
	testkit.begin(t)
	if !testkit.require_service(t, mln_engine.HAS_HTTP_TRANSPORT, "an HTTP transport") {
		return
	}
	context.allocator = support.process_allocator()
	server := style_server()
	defer httpmock.mock_server_destroy(server)
	runtime_ := online_runtime()
	defer mln_runtime.runtime_destroy(&runtime_)
	network_thread := send_network_thread(&runtime_)
	defer support.receiver_destroy(&network_thread)
	// The provider passes the first style through, to the network, and
	// hands the request for the second to this thread, which holds it, and
	// the network file source with it, past the runtime's drop.
	Requests :: support.Sender(mln_engine.Resource_Request)
	held, requests := support.channel_make(mln_engine.Resource_Request, mln_engine.resource_request_destroy)
	defer support.receiver_destroy(&requests)
	provider := mln_engine.resource_provider_from_closure(
		support.closure_create(held, proc(env: rawptr, request: mln_engine.Resource_Request) {
				request := request
				if strings.has_prefix(request.resource.url, "custom://") {
					fmt.assertf(support.sender_send((^Requests)(env)^, request), "unwrap: the test is gone")
				} else {
					expect_ok(mln_engine.resource_request_pass_through(request))
				}
			}, support.sender_destroy),
	)
	wait(command(&runtime_, mln_runtime.runtime_set_resource_provider, provider))
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	load_style(&map_, server)
	network := receive(network_thread)
	defer ended_destroy(&network)
	held_style := mln_runtime.reply_ignore(mln_runtime.Applied)
	expect_ok(mln_runtime.map_set_style_url(&map_, "custom://held", held_style))
	request := receive(requests)
	defer mln_engine.resource_request_destroy(&request)
	mln_runtime.map_destroy(&map_)
	mln_runtime.runtime_destroy(&runtime_)
	testing.expectf(t, ended_has(&network), "the runtime's %s thread runs", network.thread)
}

@(test)
teardown__dropping_a_map_waits_for_its_render_target_teardown :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := default_runtime()
	defer mln_runtime.runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	detached := count_make()
	defer count_destroy(&detached)
	attach_tracking_wake(&map_, count_clone(&detached))
	wait(command(&map_, mln_runtime.map_detach_target))
	testing.expect(t, count_get(&detached) == 1, "the target hadn't finished tearing down before detach completed")
	// The map claim is already released, so another target can attach at once.
	torn_down := count_make()
	defer count_destroy(&torn_down)
	attach_tracking_wake(&map_, count_clone(&torn_down))
	mln_runtime.map_destroy(&map_)
	testing.expect(t, count_get(&torn_down) == 1, "the target hadn't finished tearing down before drop returned")
}

// The two calls on the runtime's or the target's thread that two tests send.
receive_gate :: proc(gate: ^support.Receiver(struct {})) {
	receive(gate^)
}

gate_receiver_destroy :: proc(gate: ^support.Receiver(struct {})) {
	support.receiver_destroy(gate)
}

@(test)
teardown__a_runtime_dropped_on_its_own_thread_ends :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	runtime_ := default_runtime()
	defer mln_runtime.runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	ended := runtime_thread(&map_)
	defer ended_destroy(&ended)
	mln_runtime.runtime_destroy(&runtime_)
	// The runtime's thread waits until this thread has let go of the map,
	// then drops the map's last handle, and the runtime's with it.
	open, gate := support.channel_make(struct {})
	defer support.sender_destroy(&open)
	post_with_core(&map_, gate, proc(gate: ^support.Receiver(struct {}), _: ^mln_engine.Map) {
			receive_gate(gate)
		}, gate_receiver_destroy)
	post_with_core(&map_, mln_runtime.map_clone(&map_), proc(last: ^mln_runtime.Map, _: ^mln_engine.Map) {
			mln_runtime.map_destroy(last)
		}, mln_runtime.map_destroy)
	mln_runtime.map_destroy(&map_)
	testing.expect(t, support.sender_send(open))
	ended_wait(&ended)
}

@(test)
teardown__a_map_dropped_in_its_target_callback_ends :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := default_runtime()
	defer mln_runtime.runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	torn_down := count_make()
	defer count_destroy(&torn_down)
	attach_tracking_wake(&map_, count_clone(&torn_down))
	// The runtime's thread waits in a callback until this thread has let go
	// of the map, then drops its last handle in the next one without
	// deadlocking on itself.
	Unit_Result :: mln_runtime.Reply_Result(struct {})
	open, gate := support.channel_make(struct {})
	defer support.sender_destroy(&open)
	waiting := support.task_make(
		gate,
		proc(gate: ^support.Receiver(struct {}), _: Unit_Result) {receive_gate(gate)},
		gate_receiver_destroy,
	)
	expect_ok(mln_runtime.map_render_barrier(&map_, mln_runtime.reply_callback(waiting)))
	dropping := support.task_make(
		mln_runtime.map_clone(&map_),
		proc(last: ^mln_runtime.Map, _: Unit_Result) {mln_runtime.map_destroy(last)},
		mln_runtime.map_destroy,
	)
	expect_ok(mln_runtime.map_render_barrier(&map_, mln_runtime.reply_callback(dropping)))
	mln_runtime.map_destroy(&map_)
	testing.expect(t, support.sender_send(open))
	count_wait_for(&torn_down, 1)
}

@(test)
teardown__dropping_a_released_runtime_doesnt_wait_for_its_thread :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	// Waits as it drops, on the runtime's thread, for this thread to go on
	// past the drop of the runtime, then says so. A drop of the runtime that
	// waited for its thread would wait for ever.
	Waits_For_Host :: struct {
		gone_on: support.Receiver(struct {}), // Owned.
		saw:     support.Sender(struct {}), // Owned.
	}
	runtime_ := default_runtime()
	defer mln_runtime.runtime_destroy(&runtime_)
	go_on, gone_on := support.channel_make(struct {})
	defer support.sender_destroy(&go_on)
	saw, saw_host := support.channel_make(struct {})
	defer support.receiver_destroy(&saw_host)
	handler := mln_runtime.Event_Handler(
		support.arc_closure_create(
			Waits_For_Host{gone_on, saw},
			proc(env: rawptr, _: []mln_runtime.Runtime_Event) {},
			proc(blocker: ^Waits_For_Host) {
				if _, went_on := support.receiver_recv(blocker.gone_on); went_on {
					support.sender_send(blocker.saw)
				}
				support.receiver_destroy(&blocker.gone_on)
				support.sender_destroy(&blocker.saw)
			},
		),
	)
	wait(command(&runtime_, mln_runtime.runtime_set_event_handler, handler))
	released := start(command(&runtime_, mln_runtime.runtime_release))
	mln_runtime.runtime_destroy(&runtime_)
	testing.expect(t, support.sender_send(go_on))
	_, saw_this := support.receiver_recv(saw_host)
	testing.expect(t, saw_this, "the runtime's thread saw this one go on")
	_, released_err := reply_waiter_wait(released)
	expect_ok(released_err)
}

@(test)
teardown__orderly_release_retires_session_wakes_before_completion :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_metal(t, has_metal_device()) do return
	runtime_ := default_runtime()
	defer mln_runtime.runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)

	// Detaching a target retires its wakes before completion, even when the
	// caller still holds the Map handle.
	detach_dropped := count_make()
	defer count_destroy(&detach_dropped)
	attach_tracking_wake(&map_, count_clone(&detach_dropped))
	wait(command(&map_, mln_runtime.map_detach_target))
	testing.expect(t, count_get(&detach_dropped) == 1, "the target's wake outlived its detach")

	// Releasing the map with an attached target retires its wakes before
	// completion and completes cleanly before runtime release.
	release_dropped := count_make()
	defer count_destroy(&release_dropped)
	attach_tracking_wake(&map_, count_clone(&release_dropped))
	wait(command(&map_, mln_runtime.map_release))
	testing.expect(t, count_get(&release_dropped) == 1, "the target's wake outlived map release")

	wait(command(&runtime_, mln_runtime.runtime_release))
}
