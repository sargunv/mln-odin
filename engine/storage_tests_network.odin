#+test
package mln_engine

import "core:strings"
import "core:sync"
import "core:time"
import "mln:support"

// The network of the online file source's and the loader's tests: an online
// file source over the simulated network (storage_simulated_network.odin),
// whose transfers a `Server` answers on the test's thread with real status
// codes and headers, and whose clock moves only when the test moves it.

// How a `Server` answers a transfer. It holds no allocator: its procs take
// it, and use one another's by their defaults on the test's thread.
@(private)
Network_Reply :: union #no_nil {
	Network_Reply_Http,
	Network_Reply_Refused,
	Network_Reply_Hold,
}

// An HTTP response: its status, its headers in order and its body.
@(private)
Network_Reply_Http :: struct {
	status:  u16,
	headers: Http_Headers, // Owned.
	body:    [dynamic]u8, // Owned.
}

// No response: the connection failed.
@(private)
Network_Reply_Refused :: struct {}

// Not yet: the transfer waits for the test in `server_held`.
@(private)
Network_Reply_Hold :: struct {}

// A 200 with `body` and no headers. Copies `body`. Returns memory from
// `allocator`.
@(private, require_results)
network_reply_ok :: proc(body: string, allocator := context.allocator) -> Network_Reply {
	bytes_ := make([dynamic]u8, allocator)
	append(&bytes_, body)
	return Network_Reply_Http{200, make(Http_Headers, allocator), bytes_}
}

// A response of `status` with no headers and no body. Returns memory from
// `allocator`.
@(private, require_results)
network_reply_status :: proc(status: u16, allocator := context.allocator) -> Network_Reply {
	return Network_Reply_Http{status, make(Http_Headers, allocator), make([dynamic]u8, allocator)}
}

// The response with the header `name: value` after its others. Takes
// ownership of `self`, whose memory is from `allocator`; copies `name` and
// `value`.
@(private, require_results)
network_reply_header :: proc(
	self: Network_Reply,
	name, value: string,
	allocator := context.allocator,
) -> Network_Reply {
	reply := self
	if http, ok := &reply.(Network_Reply_Http); ok {
		append(&http.headers, Http_Headers_Header{strings.clone(name, allocator), strings.clone(value, allocator)})
	}
	return reply
}

// Takes ownership of `self`, whose memory is from `allocator`, and of
// `transfer`, which it returns when it isn't answered yet.
@(private = "file", require_results)
network_reply_answer :: proc(
	self: Network_Reply,
	transfer: Transfer,
	allocator := context.allocator,
) -> (
	held: Transfer,
	ok: bool,
) {
	switch reply in self {
	case Network_Reply_Http:
		transfer_respond(transfer, reply.status, reply.headers, reply.body, allocator)
	case Network_Reply_Refused:
		transfer_fail(transfer, "Connection refused")
	case Network_Reply_Hold:
		return transfer, true
	}
	return {}, false
}

// What answers a request to a `Server`. Crosses threads. The caller owns the
// reply, from `context.allocator`.
@(private = "file")
Route :: support.Closure(proc(env: rawptr, resource: ^Resource) -> Network_Reply)

// Answers each transfer as its route says, at once, and keeps the
// resource and the host's headers of each it was asked for.
//
// Always behind an Arc; what it keeps is from `arc.allocator`.
@(private)
Server :: struct {
	using arc:               support.Arc,
	transport:               Transport,
	route:                   Route, // Owned.
	held_mutex:              sync.Mutex,
	held:                    [dynamic]Transfer, // guarded by held_mutex. Owned.
	requested_mutex:         sync.Mutex,
	requested:               [dynamic]Resource, // guarded by requested_mutex. Owned.
	requested_headers_mutex: sync.Mutex,
	requested_headers:       [dynamic]Http_Headers, // guarded by requested_headers_mutex. Owned.
}

// For the last `arc_release`.
@(private = "file")
server_destroy :: proc(self: ^Server) {
	support.closure_destroy(&self.route)
	support.destroy_list(&self.held, transfer_destroy)
	support.destroy_list(&self.requested, resource_destroy)
	support.destroy_list(&self.requested_headers, http_headers_destroy, self.arc.allocator)
}

// Takes the transfers that wait for an answer, the first started first. The
// caller owns the list and each transfer.
@(private, require_results)
server_held :: proc(self: ^Server) -> [dynamic]Transfer {
	sync.guard(&self.held_mutex)
	held := take_all(&self.held)
	return held
}

// Takes the URLs of the transfers started since the last call, in the
// order they started. The list and its URLs are from `allocator`, temp memory
// by default.
@(private, require_results)
server_requested :: proc(self: ^Server, allocator := context.temp_allocator) -> []string {
	sync.guard(&self.requested_mutex)
	urls := make([dynamic]string, 0, len(self.requested), allocator)
	for &resource in self.requested {
		append(&urls, strings.clone(resource.url, allocator))
		resource_destroy(&resource)
	}
	clear(&self.requested)
	return urls[:]
}

// Takes the resources of the transfers started since the last call. The caller
// owns the list and each resource: free it with
// `stub_file_source_resources_destroy`.
@(private, require_results)
server_requested_resources :: proc(self: ^Server) -> [dynamic]Resource {
	sync.guard(&self.requested_mutex)
	requested := take_all(&self.requested)
	return requested
}

// Takes the host's headers of the transfers started since the last
// call, in the order they started. The list and the headers are from
// `allocator`, temp memory by default.
@(private, require_results)
server_requested_headers :: proc(self: ^Server, allocator := context.temp_allocator) -> []Http_Headers {
	sync.guard(&self.requested_headers_mutex)
	taken := make([dynamic]Http_Headers, 0, len(self.requested_headers), allocator)
	for &headers in self.requested_headers {
		append(&taken, http_headers_clone(headers[:], allocator))
		http_headers_destroy(&headers, self.arc.allocator)
	}
	clear(&self.requested_headers)
	return taken[:]
}

@(private = "file", rodata)
server_vtable := Transport_VTable {
	start = server_start,
}

// `Transport_VTable.start` of a `Server`. Takes ownership of `transfer`.
@(private = "file")
server_start :: proc(transport: ^Transport, transfer: Transfer) {
	self := container_of(transport, Server, "transport")
	transfer := transfer
	{
		sync.guard(&self.requested_mutex)
		append(&self.requested, resource_clone(transfer_resource(&transfer), self.arc.allocator))
	}
	{
		sync.guard(&self.requested_headers_mutex)
		append(&self.requested_headers, http_headers_clone(transfer_headers(&transfer), self.arc.allocator))
	}
	reply := self.route.call(self.route.env, transfer_resource(&transfer))
	if held, ok := network_reply_answer(reply, transfer); ok {
		sync.guard(&self.held_mutex)
		append(&self.held, held)
	}
}

// How far a clock moved, in nanoseconds, which its handles share.
@(private = "file")
Test_Clock_Elapsed :: struct {
	using arc:  support.Arc,
	atomic_u64: u64, // atomic
}

// The time on a `Network`'s clock, which starts at the system's time
// when the network is made and moves only with `test_clock_advance`.
@(private)
Test_Clock :: struct {
	base:    time.Tick,
	elapsed: ^Test_Clock_Elapsed, // Strong.
}

// Another handle to the same clock; free it with `test_clock_destroy`.
@(private, require_results)
test_clock_clone :: proc(self: ^Test_Clock) -> Test_Clock {
	return {base = self.base, elapsed = support.arc_clone(self.elapsed)}
}

@(private)
test_clock_destroy :: proc(self: ^Test_Clock) {
	support.arc_release(self.elapsed)
	self^ = {}
}

// Moves the clock on by `by`. The network runs the deadlines that
// passed in its next `network_run`.
@(private)
test_clock_advance :: proc(self: ^Test_Clock, by: time.Duration) {
	sync.atomic_add_explicit(&self.elapsed.atomic_u64, u64(by), .Seq_Cst)
}

@(private = "file")
test_clock_now :: proc(self: ^Test_Clock) -> time.Tick {
	return time.tick_add(self.base, time.Duration(sync.atomic_load_explicit(&self.elapsed.atomic_u64, .Seq_Cst)))
}

// What `Answers` refers to.
@(private = "file")
Answers_Responses :: struct {
	using arc: support.Arc,
	mutex:     sync.Mutex,
	responses: [dynamic]Response, // guarded by mutex. Owned.
}

// The answers to a request, in the order they came.
//
// A strong reference, shared with `support.arc_clone` and
// `support.arc_release`. Crosses threads.
@(private)
Answers :: ^Answers_Responses

// No answers yet. Returns memory from `allocator`.
@(private = "file", require_results)
answers_default :: proc(allocator := context.allocator) -> Answers {
	return support.arc_create(Answers_Responses{responses = make([dynamic]Response, allocator)}, proc(self: Answers) {
			support.destroy_list(&self.responses, response_destroy)
		}, allocator)
}

// How many answers came so far.
@(private, require_results)
answers_len :: proc(self: Answers) -> int {
	sync.guard(&self.mutex)
	return len(self.responses)
}

// An online file source over a `Server`, following `status`, whose core
// runs only in `network_run` and whose deadlines go by `clock`.
//
// A movable value; free it with `network_destroy`.
@(private)
Network :: struct {
	source: ^Online_File_Source, // Strong.
	status: ^Network_Status, // Strong.
	server: ^Server, // Strong.
	clock:  Test_Clock, // Owned.
	driver: Online_Driver, // Owned.
	// Woken by the source and by answers, for `network_run_until`
	// to park on.
	turns:  Queue(struct {}), // Owned.
}

@(private)
network_destroy :: proc(self: ^Network) {
	support.arc_release(self.source)
	support.arc_release(self.status)
	support.arc_release(self.server)
	test_clock_destroy(&self.clock)
	online_driver_destroy(&self.driver)
	queue_destroy(&self.turns)
	self^ = {}
}

// A network whose server answers by `route`, of which it takes ownership.
// Returns memory from `allocator`; free it with `network_destroy`.
@(private, require_results)
network_serving :: proc(route: Route, allocator := context.allocator) -> Network {
	server := support.arc_create(
		Server {
			route = route,
			held = make([dynamic]Transfer, allocator),
			requested = make([dynamic]Resource, allocator),
			requested_headers = make([dynamic]Http_Headers, allocator),
		},
		server_destroy,
		allocator,
	)
	server.transport = {
		owner  = &server.arc,
		vtable = &server_vtable,
	}
	clock := Test_Clock {
		base    = start_time(),
		elapsed = support.arc_create(Test_Clock_Elapsed{}, allocator),
	}
	time_: Simulated_Network_Clock = support.arc_closure_create(
		test_clock_clone(&clock),
		proc(env: rawptr) -> time.Tick {
			return test_clock_now((^Test_Clock)(env))
		},
		test_clock_destroy,
		allocator,
	)
	status := support.arc_create(network_status_make(allocator), network_status_destroy, allocator)
	source, driver := online_file_source(status, transport_retain(&server.transport), time_, allocator)
	return {
		source = source,
		status = status,
		server = server,
		clock = clock,
		driver = driver,
		turns = queue_make(struct {}, allocator),
	}
}

// A network whose server holds every transfer for the test to answer.
// Returns memory from `allocator`; free it with `network_destroy`.
@(private, require_results)
network_holding :: proc(allocator := context.allocator) -> Network {
	return network_serving({
			call = proc(env: rawptr, _: ^Resource) -> Network_Reply {return Network_Reply_Hold{}},
		}, allocator)
}

// Runs what the source has to do now, until nothing is left: its
// requests, the server's answers, and the deadlines that passed.
@(private)
network_run :: proc(self: ^Network) {
	online_driver_run(&self.driver)
}

// Moves the clock on by `by`, then `network_run`s.
@(private)
network_advance :: proc(self: ^Network, by: time.Duration) {
	test_clock_advance(&self.clock, by)
	network_run(self)
}

// Requests `resource` from the network's source, whose answers the
// returned list collects until the returned request is destroyed. The caller
// owns both.
@(private, require_results)
network_request :: proc(
	self: ^Network,
	resource: ^Resource,
	allocator := context.allocator,
) -> (
	request: Request,
	answers: Answers,
) {
	return network_request_from(self, &self.source.file_source, resource, allocator)
}

// Requests `resource` from `source`, which loads over this network, and
// whose answers the returned list collects, from any thread, until the
// returned request is destroyed. The caller owns both.
@(private, require_results)
network_request_from :: proc(
	self: ^Network,
	source: ^File_Source,
	resource: ^Resource,
	allocator := context.allocator,
) -> (
	request: Request,
	answers: Answers,
) {
	Captures :: struct {
		collected: Answers, // Strong.
		turns:     Queue(struct {}), // Owned.
	}
	answers = answers_default(allocator)
	captures := Captures {
		collected = support.arc_clone(answers),
		turns     = queue_clone(&self.turns),
	}
	request = file_source_ext_request(
		source,
		resource,
		support.closure_create(captures, proc(env: rawptr, response: Response) {
				captures := (^Captures)(env)
				{
					sync.guard(&captures.collected.mutex)
					append(&captures.collected.responses, response)
				}
				queue_wake(&captures.turns)
			}, proc(captures: ^Captures) {
				support.arc_release(captures.collected)
				queue_destroy(&captures.turns)
			}, allocator),
		allocator,
	)
	return request, answers
}

// Runs the network on this thread until `answers` holds `count`.
@(private)
network_run_until :: proc(self: ^Network, answers: Answers, count: int) {
	waker := queue_clone(&self.turns)
	online_driver_set_waker(&self.driver, support.arc_closure_create(waker, proc(env: rawptr) {
				queue_wake((^Queue(struct {}))(env))
			}, queue_destroy))
	for {
		online_driver_run(&self.driver)
		if answers_len(answers) >= count {
			break
		}
		queue_park(&self.turns)
	}
	online_driver_set_waker(&self.driver, nil)
}

// The first `count` answers to `resource` from `source`, which loads
// over this network. The caller owns the list, from `allocator`, and each
// response (`response_destroy`).
@(private, require_results)
network_answers :: proc(
	self: ^Network,
	source: ^File_Source,
	resource: ^Resource,
	count: int,
	allocator := context.allocator,
) -> [dynamic]Response {
	request, answers := network_request_from(self, source, resource, allocator)
	defer support.arc_release(answers)
	network_run_until(self, answers, count)
	request_destroy(&request)
	sync.guard(&answers.mutex)
	first := make([dynamic]Response, 0, count, allocator)
	append(&first, ..answers.responses[:count])
	remove_range(&answers.responses, 0, count)
	return first
}
