package mln_examples_desktop

// The network the app loads over: as it is, offline, or slowed to a mobile
// link like browsers' developer tools' throttling presets. Each is a
// resource provider on the context, and choosing one replaces the last.

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:time"

import mln_engine "mln:engine"
import mln_style "mln:style"
import "mln:support"
import "mln:sys/platform"

// The bytes of a response's status line and headers.
@(private = "file")
HEADER_BYTES :: u64(300)

// A network to load over.
@(private)
Network :: enum {
	Online,
	Fast4g,
	Slow4g,
	Three_G,
	// Every request fails; the cache still answers those it can.
	Offline,
}

// Every network, in the order the controls list them.
@(private)
NETWORK_ALL :: [5]Network{.Online, .Fast4g, .Slow4g, .Three_G, .Offline}

// The network that the command line names: `online`, `fast-4g`,
// `slow-4g`, `3g` or `offline`. The error text lives in temp memory.
@(private, require_results)
network_parse :: proc(name: string) -> (network: Network, err: Maybe(string)) {
	switch name {
	case "online":
		return .Online, nil
	case "fast-4g":
		return .Fast4g, nil
	case "slow-4g":
		return .Slow4g, nil
	case "3g":
		return .Three_G, nil
	case "offline":
		return .Offline, nil
	}
	return .Online, fmt.tprintf("Unknown network '%s' (online, fast-4g, slow-4g, 3g or offline)", name)
}

@(private, require_results)
network_key :: proc(self: Network) -> string {
	@(static, rodata)
	keys := [Network]string {
		.Online  = "online",
		.Fast4g  = "fast-4g",
		.Slow4g  = "slow-4g",
		.Three_G = "3g",
		.Offline = "offline",
	}
	return keys[self]
}

@(private, require_results)
network_label :: proc(self: Network) -> string {
	@(static, rodata)
	labels := [Network]string {
		.Online  = "No throttling",
		.Fast4g  = "Fast 4G: 9 Mbps, 170 ms",
		.Slow4g  = "Slow 4G: 1.6 Mbps, 300 ms",
		.Three_G = "3G: 500 kbps, 400 ms",
		.Offline = "Offline",
	}
	return labels[self]
}

// The link a throttled network loads over.
@(private = "file", require_results)
network_link :: proc(self: Network) -> (link: Link, ok: bool) {
	switch self {
	case .Fast4g:
		return link_make(170, 9_000), true
	case .Slow4g:
		return link_make(300, 1_600), true
	case .Three_G:
		return link_make(400, 500), true
	case .Online, .Offline:
	}
	return {}, false
}

// Makes `context_` load over this network.
@(private)
network_apply :: proc(self: Network, context_: ^mln_engine.Context) -> mln_style.Error {
	// The provider serves requests on any thread, and may go last there.
	allocator := support.process_allocator()
	if self == .Offline {
		offline: support.Closure(proc(env: rawptr, request: mln_engine.Resource_Request)) = {
			call = proc(_: rawptr, request: mln_engine.Resource_Request) {
				response := mln_engine.response_error(
					mln_engine.resource_error_make(.Connection, "The application is offline"),
					support.process_allocator(),
				)
				_ = mln_engine.resource_request_respond(request, response)
			},
		}
		provider := mln_engine.resource_provider_from_closure(offline, allocator)
		mln_engine.context_set_resource_provider(context_, provider)
		return nil
	}
	link, throttled := network_link(self)
	if !throttled {
		mln_engine.context_clear_resource_provider(context_)
		return nil
	}
	throttle := throttle_create(link) or_return
	provide := support.closure_create(throttle, proc(env: rawptr, request: mln_engine.Resource_Request) {
			throttle_load((^^Throttle)(env)^, request)
		}, proc(throttle: ^^Throttle) {support.arc_release(throttle^)}, allocator)
	provider := mln_engine.resource_provider_from_closure(provide, allocator)
	mln_engine.context_set_resource_provider(context_, provider)
	return nil
}

// A link's round trip, from a request to the first byte of its answer, and
// its bandwidth.
@(private)
Link :: struct {
	rtt:              time.Duration,
	bytes_per_second: u64,
}

@(private, require_results)
link_make :: proc(rtt_ms: u64, kbps: u64) -> Link {
	return Link{rtt = time.Duration(rtt_ms) * time.Millisecond, bytes_per_second = kbps * 1_000 / 8}
}

// When the last byte of an answer of `bytes_` arrives, for a request sent at
// `sent`, if the link is busy with earlier answers until `busy_until`.
@(private, require_results)
link_arrival :: proc(self: Link, sent: time.Tick, busy_until: time.Tick, bytes_: u64) -> time.Tick {
	// Always a duration, as a link has a bandwidth.
	transfer, _ := support.duration_try_from_secs_f64(f64(bytes_) / f64(self.bytes_per_second))
	answered := time.tick_add(sent, self.rtt)
	start := busy_until if time.tick_diff(answered, busy_until) > 0 else answered
	return time.tick_add(start, transfer)
}

// Loads requests over the network with an online file source of its own
// (without the runtime's transforms of URLs and headers, which the app sets
// none of), and answers each once it would have come over the link.
//
// The link carries one answer at a time, in the order they come: the
// answers in flight together take as long as if they shared it. A request
// cancelled while its answer waits still takes its turn.
//
// Always behind its reference count, from `support.process_allocator()`: the
// requests in flight hold their own references. Crosses threads.
@(private = "file")
Throttle :: struct {
	using arc:        support.Arc,
	link:             Link,
	online:           ^mln_engine.Online_File_Source, // Strong.
	_network_guard:   mln_engine.Network_Guard, // Owned.
	busy_until_mutex: sync.Mutex,
	busy_until:       time.Tick, // guarded by busy_until_mutex
	// To the thread that answers each request at its time, in order. The
	// thread ends once the throttle and the requests in flight are gone.
	answers:          support.Sender(Throttle_Answer), // Owned.
}

// When to answer a request, the request and its answer.
@(private = "file")
Throttle_Answer :: struct {
	at:       time.Tick,
	request:  mln_engine.Resource_Request, // Owned.
	response: mln_engine.Response, // Owned.
}

// Fails the request of an answer that nobody took.
@(private = "file")
throttle_answer_destroy :: proc(self: ^Throttle_Answer) {
	mln_engine.resource_request_destroy(&self.request)
	mln_engine.response_destroy(&self.response)
	self^ = {}
}

// Closes the channel last, which ends the thread that answers.
@(private = "file")
throttle_destroy :: proc(self: ^Throttle) {
	support.arc_release(self.online)
	mln_engine.network_guard_destroy(&self._network_guard)
	support.sender_destroy(&self.answers)
}

// Starts the thread that answers the requests, and acquires the network. The
// thread ends alone, so what it and the requests share comes from
// `support.process_allocator()`. Release the result with
// `support.arc_release`; the error's text lives in temp memory.
@(private = "file", require_results)
throttle_create :: proc(link: Link) -> (throttle: ^Throttle, err: mln_style.Error) {
	allocator := support.process_allocator()
	answers, queue := support.channel_make(Throttle_Answer, throttle_answer_destroy, allocator)
	thread, spawn_err := mln_engine.spawn(
		"network-throttle",
		support.job_make(
			queue,
			proc(queue_: ^support.Receiver(Throttle_Answer)) {
				for {
					answer := support.receiver_recv(queue_^) or_break
					// The sleep is the link's delay, in real time.
					time.sleep(max(time.tick_diff(mln_style.clock_now(nil), answer.at), 0))
					_ = mln_engine.resource_request_respond(answer.request, answer.response)
					free_all(context.temp_allocator)
				}
			},
			proc(queue_: ^support.Receiver(Throttle_Answer)) {support.receiver_destroy(queue_)},
			allocator,
		),
		allocator,
	)
	if spawn_err != platform.NO_ERROR {
		support.sender_destroy(&answers)
		message := strings.builder_make(context.temp_allocator)
		strings.write_string(&message, "Failed to start the network throttle: ")
		support.write_rust_os_error(&message, i32(spawn_err))
		return nil, mln_style.error_failed(strings.to_string(message))
	}
	mln_engine.join_handle_destroy(&thread) // The thread runs alone.
	controller := mln_engine.network_controller_global()
	guard := mln_engine.network_controller_acquire(controller)
	status := support.arc_clone(controller.status)
	throttle = support.arc_create(
		Throttle {
			link = link,
			online = mln_engine.online_file_source_create(status, allocator),
			_network_guard = guard,
			busy_until = mln_style.clock_now(nil),
			answers = answers,
		},
		throttle_destroy,
		allocator,
	)
	return throttle, nil
}

// The transfer that answers a request, until the map cancels the request.
// Crosses threads.
@(private = "file")
Throttle_Transfer :: struct {
	using arc:     support.Arc,
	request_mutex: sync.Mutex,
	request:       mln_engine.Request, // guarded by request_mutex. Owned; zero without a transfer.
}

@(private = "file")
throttle_transfer_destroy :: proc(self: ^Throttle_Transfer) {
	mln_engine.request_destroy(&self.request)
}

// Takes ownership of `request`.
@(private = "file")
throttle_load :: proc(self: ^Throttle, request: mln_engine.Resource_Request) {
	// What the requests need later is freed on any thread.
	context.allocator = support.process_allocator()
	request := request
	// The transfer stops when the map cancels the request.
	transfer := support.arc_create(Throttle_Transfer{}, throttle_transfer_destroy)
	defer support.arc_release(transfer)
	cancel := support.arc_clone(transfer)
	on_cancel := support.job_make(cancel, proc(cancel: ^^Throttle_Transfer) {
		sync.guard(&cancel^.request_mutex)
		mln_engine.request_destroy(&cancel^.request)
	}, proc(cancel: ^^Throttle_Transfer) {
		support.arc_release(cancel^)
	})
	if mln_engine.resource_request_on_cancel(&request, on_cancel) != nil {
		mln_engine.resource_request_destroy(&request)
		return
	}
	resource := mln_engine.resource_clone(&request.resource)
	defer mln_engine.resource_destroy(&resource)
	Captured :: struct {
		throttle: ^Throttle, // Strong.
		sent:     time.Tick,
		request:  mln_engine.Resource_Request, // Owned.
	}
	captured := Captured {
		throttle = support.arc_clone(self),
		sent     = mln_style.clock_now(nil),
		request  = request,
	}
	upstream, responder := mln_engine.request_once(
		support.task_make(captured, proc(captured: ^Captured, response: mln_engine.Response) {
				response := response
				body := 0
				if data := mln_engine.response_data(&response); data != nil {
					body = len(data.bytes)
				}
				throttle := captured.throttle
				at: time.Tick
				{
					sync.guard(&throttle.busy_until_mutex)
					throttle.busy_until = link_arrival(
						throttle.link,
						captured.sent,
						throttle.busy_until,
						HEADER_BYTES + u64(body),
					)
					at = throttle.busy_until
				}
				request := captured.request
				captured.request = {}
				_ = support.sender_send(throttle.answers, Throttle_Answer{at, request, response})
			}, proc(captured: ^Captured) {
				support.arc_release(captured.throttle)
				mln_engine.resource_request_destroy(&captured.request)
			}),
	)
	{
		sync.guard(&transfer.request_mutex)
		transfer.request = upstream
	}
	mln_engine.file_source_load(&self.online.file_source, &resource, responder)
}
