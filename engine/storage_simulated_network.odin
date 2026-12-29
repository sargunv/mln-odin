package mln_engine

// feature: bench
@(require) import "core:time"

import "mln:support"

// The online file source over a simulated network: its transfers go to a
// `Transport` of the caller's, its deadlines (retries after errors,
// revalidations) go by a `Simulated_Network_Clock` of the caller's, and its
// core runs on the caller's thread when it calls `online_driver_run`, so that
// its limit on requests in flight, their priorities, cancellation and backoff
// run as they do in an application, on a schedule that only the caller
// advances. The benchmarks (tools/bench, with the `bench` feature) and
// this package's tests run it. Hidden: it isn't API.

// The type of `Adapter.transport`, which only the builds with the simulated network
// have.
when ODIN_TEST || FEATURE_BENCH {
	@(private = "file")
	Adapter_Transport :: ^Transport // Strong.
} else {
	@(private = "file")
	Adapter_Transport :: struct {}
}

// Starts the online core's transfers with a `Transport`. Always behind an Arc.
//
// It is outside the `when` below, where Odin rejects a file's declaration of a
// name that another file declares for the package.
@(private = "file")
Adapter :: struct {
	using arc:      support.Arc,
	http_transport: Http_Transport,
	transport:      Adapter_Transport,
}

when ODIN_TEST || FEATURE_BENCH {
	// The time, as the simulation keeps it.
	//
	// It is the strong reference itself, made with
	// `support.arc_closure_create`; nil is no clock. Crosses threads.
	Simulated_Network_Clock :: ^support.Arc_Closure(proc(env: rawptr) -> time.Tick)

	// A transfer the online file source started, for a `Transport` to
	// answer. Destroying it (`transfer_destroy`) unanswered answers nothing, as
	// if it were cancelled. Crosses threads.
	Transfer :: distinct Transfer_Request // Owned.

	// Answers nothing.
	transfer_destroy :: proc(self: ^Transfer) {
		transfer_request_destroy((^Transfer_Request)(self))
	}

	// What to transfer: its URL and kind, and the prior copy's metadata
	// (`prior`), if any. Borrowed: valid while `self` lives.
	@(require_results)
	transfer_resource :: proc(self: ^Transfer) -> ^Resource {
		return &self.resource
	}

	// The headers that the host's resource transform added to the request.
	// Borrowed: valid while `self` lives.
	@(require_results)
	transfer_headers :: proc(self: ^Transfer) -> []Http_Headers_Header {
		return self.headers[:]
	}

	// Whether the online file source no longer waits for the transfer.
	@(require_results)
	transfer_is_cancelled :: proc(self: ^Transfer) -> bool {
		return transfer_request_is_cancelled((^Transfer_Request)(self))
	}

	// Answers with an HTTP response: `status`, the response's `headers` in
	// order, and its `body`, decoded, which only a 200 or 206 reads. Takes
	// ownership of `self`, of `headers`, whose strings are from `allocator`, and
	// of `body`.
	transfer_respond :: proc(
		self: Transfer,
		status: u16,
		headers: Http_Headers,
		body: [dynamic]u8,
		allocator := context.allocator,
	) {
		transfer := Raw_Response {
			status = i64(status),
			headers = headers,
			body = {value = body},
			allocator = allocator,
		}
		transfer_request_finish(Transfer_Request(self), {value = transfer}, self.allocator)
	}

	// Fails with a connection error: no response came. Takes ownership of
	// `self`; copies `message`.
	transfer_fail :: proc(self: Transfer, message: string) {
		transfer_request_finish(
			Transfer_Request(self),
			{err = resource_error_make(.Connection, message)},
			self.allocator,
		)
	}

	// Answers the transfers of an online file source.
	//
	// It is embedded in its implementation; share it with `transport_retain`
	// and `transport_release`. Crosses threads.
	Transport :: struct {
		owner:  ^support.Arc, // the implementation's header
		vtable: ^Transport_VTable,
	}

	// The methods of `Transport`.
	Transport_VTable :: struct {
		// Takes a transfer the source started, without blocking, to answer
		// later from any thread. Takes ownership of `transfer`.
		start: proc(self: ^Transport, transfer: Transfer),
	}

	// Another strong reference to `self`. Nil is allowed.
	transport_retain :: proc(self: ^Transport) -> ^Transport {
		return support.arc_clone(self)
	}

	// Releases a strong reference. Nil is allowed.
	transport_release :: proc(self: ^Transport) {
		if self != nil {
			support.arc_release(self.owner)
		}
	}

	// Takes a transfer the source started, without blocking, to answer
	// later from any thread. Takes ownership of `transfer`.
	transport_start :: proc(self: ^Transport, transfer: Transfer) {
		self.vtable.start(self, transfer)
	}

	@(private = "file")
	adapter_destroy :: proc(self: ^Adapter) {
		transport_release(self.transport)
	}

	@(private = "file", rodata)
	adapter_vtable := Http_Transport_VTable {
		start = adapter_start,
	}

	// `Http_Transport_VTable.start` of an `Adapter`. Takes ownership of
	// `request`.
	@(private = "file")
	adapter_start :: proc(http_transport: ^Http_Transport, request: Transfer_Request) {
		self := container_of(http_transport, Adapter, "http_transport")
		transport_start(self.transport, Transfer(request))
	}

	// Runs the core of an `online_file_source` on the caller's thread. A movable
	// value; free it with `online_driver_destroy`.
	Online_Driver :: struct {
		queue: Online_Queue, // Owned.
		core:  Online_Core, // Owned.
		clock: Simulated_Network_Clock, // Strong.
	}

	// Runs what the source has to do now: its requests and cancellations,
	// the transfers' answers, and the deadlines that have passed by the
	// source's clock, until none is left. Returns whether there was any.
	online_driver_run :: proc(self: ^Online_Driver) -> bool {
		now_ := self.clock.closure.call(self.clock.closure.env)
		ran := false
		// A turn's tasks can set deadlines that have passed already, such
		// as a new request's, which the next turn runs.
		for queue_run_once_at(&self.queue, &self.core, now_) {
			ran = true
		}
		return ran
	}

	// Closes the queue, which ends the requests and fails later ones.
	online_driver_destroy :: proc(self: ^Online_Driver) {
		if self.queue.inner == nil {
			return
		}
		queue_close(&self.queue)
		queue_destroy(&self.queue)
		online_core_destroy(&self.core)
		support.arc_release(self.clock)
		self^ = {}
	}

	// An online file source, a strong reference, whose requests follow
	// `network`, whose transfers go to `transport`, whose deadlines go by
	// `clock`, and whose core runs only in the returned driver's
	// `online_driver_run`.
	//
	// Borrows `network` and takes a reference of its own; takes ownership of
	// `transport` and `clock`, one strong reference each. Both results are from
	// `allocator`: release the source with `support.arc_release`, and free the
	// driver with `online_driver_destroy`.
	@(require_results)
	online_file_source :: proc(
		network: ^Network_Status,
		transport: ^Transport,
		clock: Simulated_Network_Clock,
		allocator := context.allocator,
	) -> (
		source: ^Online_File_Source,
		driver: Online_Driver,
	) {
		adapter := support.arc_create(Adapter{transport = transport}, adapter_destroy, allocator)
		adapter.http_transport = {
			owner  = &adapter.arc,
			vtable = &adapter_vtable,
		}
		source, driver.queue, driver.core = online_file_source_driven(
			support.arc_clone(network),
			&adapter.http_transport,
			support.arc_clone(clock),
			allocator,
		)
		driver.clock = clock
		return source, driver
	}
}

when ODIN_TEST {
	// Calls `waker`, from the posting thread, whenever the source has a
	// task for `online_driver_run`: a request, a cancellation or a
	// transfer's answer. The clock's moves don't call it. Takes ownership of
	// `waker`, one strong reference; nil for none.
	@(private)
	online_driver_set_waker :: proc(self: ^Online_Driver, waker: ^Queue_Waker) {
		queue_set_waker(&self.queue, waker)
	}
}
