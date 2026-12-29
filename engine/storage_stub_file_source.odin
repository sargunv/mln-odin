package mln_engine

// feature: stub-file-source
@(require) import "base:runtime"
// feature: stub-file-source
@(require) import "core:fmt"
// feature: stub-file-source
@(require) import "core:slice"
// feature: stub-file-source
@(require) import "core:sync"
// feature: stub-file-source
@(require) import "core:time"

// feature: stub-file-source
@(require) import mln_style "mln:style"
// feature: stub-file-source
@(require) import "mln:support"
// feature: stub-file-source
@(require) import "mln:sys/platform"

// A stub answers each request with the answer for its resource: the one
// for every kind if it has one, else the one for the resource's kind at the
// time it answers, so that an answer replaced while a request waits (as
// after an error response) answers the retry. It records every request and
// cancellation, and holds the requests that it doesn't answer yet for the
// test to take, answer, or answer again.

// What answers a request: its response, which the caller owns, or nil to answer
// it later. Crosses threads: it runs on the thread that answers.
//
// It is outside the `when` below, where Odin rejects a file's declaration of a
// name that another file declares for the package.
@(private = "file")
Answer :: support.Arc_Closure(proc(env: rawptr, resource: ^Resource) -> Maybe(Response))

when ODIN_TEST || FEATURE_STUB_FILE_SOURCE {
	Response_Type :: enum {
		// Requests wait for a `stub_file_source_poll`, which the waker asks for.
		Asynchronous,
		// Requests are answered inside `load`, and those whose answer is nil are
		// held.
		Synchronous,
		// Requests are held: they wait for `stub_file_source_respond_to_all`, or
		// for the test to take or answer them.
		Manual,
	}

	// What a stub runs when it wants a `stub_file_source_poll`. Crosses
	// threads.
	@(private)
	Stub_File_Source_Waker :: support.Arc_Closure(proc(env: rawptr))

	@(private = "file")
	Pending :: struct {
		resource:  Resource, // Owned.
		// The answer for every kind when the request came, if there was one (nil:
		// none).
		answer:    ^Answer, // Strong.
		responder: Responder, // Owned.
	}

	// Ends the request, unless its responder is held elsewhere.
	@(private = "file")
	pending_destroy :: proc(self: ^Pending) {
		resource_destroy(&self.resource)
		support.arc_release(self.answer)
		responder_destroy(&self.responder)
		self^ = {}
	}

	// What `Stub_File_Source.state_mutex` guards. Made by `state_default`; free
	// it with `state_destroy`.
	@(private = "file")
	State :: struct {
		// The held requests by the order they came in. Owned; made with
		// `pending_destroy`.
		pending:     mln_style.Sorted_Map(u64, Pending),
		next_id:     u64,
		// Every resource requested, in order.
		requests:    [dynamic]Resource, // Owned.
		// The requests that `stub_file_source_respond_held` answered, which
		// `stub_file_source_respond_again` may answer again.
		answered:    [dynamic]State_Answered, // Owned.
		responders:  map[Kind]^Answer, // Owned, each value Strong.
		// The answer for every kind; by default (nil) the per-kind ones.
		response:    ^Answer, // Strong.
		waker:       ^Stub_File_Source_Waker, // Strong; nil for none.
		// The waker has asked for a poll that hasn't started yet.
		poll_asked:  bool,
		// The thread that `stub_file_source_poll` last started to call the
		// waker, if any. The stub waits for it as it is destroyed, or as it
		// starts the next one, so that none outlives the memory it frees.
		waker_timer: Maybe(Join_Handle(struct {})), // Owned.
		allocator:   runtime.Allocator,
	}

	// An answered request that its requester may still wait on.
	@(private = "file")
	State_Answered :: struct {
		resource:  Resource, // Owned.
		responder: Responder, // Owned.
	}

	// Returns memory from `allocator`, which the state also allocates from
	// later; free it with `state_destroy`.
	@(private = "file", require_results)
	state_default :: proc(allocator := context.allocator) -> State {
		return {
			pending = mln_style.sorted_map_make(u64, Pending, nil, pending_destroy, nil, allocator),
			requests = make([dynamic]Resource, allocator),
			answered = make([dynamic]State_Answered, allocator),
			responders = make(map[Kind]^Answer, allocator),
			allocator = allocator,
		}
	}

	// Ends the requests it holds.
	@(private = "file")
	state_destroy :: proc(self: ^State) {
		mln_style.sorted_map_destroy(&self.pending)
		stub_file_source_resources_destroy(&self.requests)
		for &answered in self.answered {
			resource_destroy(&answered.resource)
			responder_destroy(&answered.responder)
		}
		delete(self.answered)
		for _, responder in self.responders {
			support.arc_release(responder)
		}
		delete(self.responders)
		support.arc_release(self.response)
		support.arc_release(self.waker)
		waker_timer_end(self.waker_timer)
		self^ = {}
	}

	// Destroys the held requests that their requesters cancelled.
	@(private = "file")
	state_remove_cancelled :: proc(self: ^State) {
		mln_style.sorted_map_retain(&self.pending, proc(id: u64, pending: ^Pending) -> bool {
			return !responder_is_cancelled(&pending.responder)
		})
	}

	// Takes the held request `id`; `ok` is false when there is none. The caller
	// owns both.
	@(private = "file")
	state_take :: proc(self: ^State, id: u64) -> (resource: Resource, responder: Responder, ok: bool) {
		pending := mln_style.sorted_map_remove(&self.pending, id) or_return
		support.arc_release(pending.answer)
		return pending.resource, pending.responder, true
	}

	// Takes every held request. The caller owns the requests and both arrays.
	@(private = "file")
	state_take_pending :: proc(self: ^State) -> mln_style.Map_Entries(u64, Pending) {
		pending := self.pending
		self.pending = mln_style.sorted_map_make(u64, Pending, nil, pending_destroy, nil, self.allocator)
		return mln_style.sorted_map_into_entries(pending)
	}

	// Waits for a `State.waker_timer` to end and takes it. The timer's own thread,
	// where the waker can drop the stub or poll it, leaves itself to end alone.
	//
	// A `Joined` would not do: on a library thread, where a queue's turns poll the
	// stub, it doesn't wait.
	@(private = "file")
	waker_timer_end :: proc(timer: Maybe(Join_Handle(struct {}))) {
		handle, ok := timer.?
		if !ok {
			return
		}
		if join_handle_thread_id(&handle) == platform.thread_current_id() {
			join_handle_destroy(&handle)
			return
		}
		_ = join_handle_join(handle)
	}

	// A strong reference to an answer that calls `responder`. Takes ownership
	// of `responder`.
	@(private = "file", require_results)
	answer_create :: proc(
		responder: support.Closure(proc(env: rawptr, resource: ^Resource) -> Maybe(Response)),
		allocator: runtime.Allocator,
	) -> ^Answer {
		return support.arc_create(Answer{closure = responder}, proc(self: ^Answer) {
				support.closure_destroy(&self.closure)
			}, allocator)
	}

	// Returns memory from `allocator`; free it with
	// `stub_file_source_resources_destroy`.
	@(private = "file", require_results)
	resources_clone :: proc(resources: []Resource, allocator: runtime.Allocator) -> [dynamic]Resource {
		copied := make([dynamic]Resource, 0, len(resources), allocator)
		for &resource in resources {
			append(&copied, resource_clone(&resource, allocator))
		}
		return copied
	}

	// What `Stub_File_Source.cancelled` holds, which the cancel hook of each
	// request shares. Crosses threads.
	@(private = "file")
	Stub_File_Source_Cancelled :: struct {
		using arc: support.Arc,
		mutex:     sync.Mutex,
		cancelled: [dynamic]Resource, // guarded by mutex. Owned.
	}

	// A file source for tests, which answers requests with the answers the
	// test sets, at once, at polls or when the test says.
	//
	// `stub_file_source_create` makes one, always behind its count: share it
	// with `support.arc_clone` and let go of it with `support.arc_release`.
	// `&source.file_source` is its `File_Source`, which shares the count.
	// Crosses threads.
	Stub_File_Source :: struct {
		using arc:   support.Arc,
		file_source: File_Source,
		kind:        Response_Type,
		state_mutex: sync.Mutex,
		state:       State, // guarded by state_mutex. Owned.
		// Notified when a request is held.
		held:        sync.Cond,
		// The resources of the requests that their requesters cancelled, in
		// order.
		cancelled:   ^Stub_File_Source_Cancelled, // Strong.
	}

	// The answer of a stub that has none for `resource`: it panics, which fails
	// the test.
	@(private = "file")
	unexpected :: proc(resource: ^Resource) -> (response: Response, ok: bool) {
		fmt.panicf("unexpected %s request: %s", kind_debug_names[resource.kind], resource.url) // lint: panic (test double: a request the test didn't expect)
	}

	// One strong reference. Returns memory from `allocator`, which the stub
	// also allocates from later; release it with `support.arc_release`.
	@(require_results)
	stub_file_source_create :: proc(kind: Response_Type, allocator := context.allocator) -> ^Stub_File_Source {
		cancelled := support.arc_create(
			Stub_File_Source_Cancelled{cancelled = make([dynamic]Resource, allocator)},
			proc(self: ^Stub_File_Source_Cancelled) {
				stub_file_source_resources_destroy(&self.cancelled)
			},
			allocator,
		)
		self := support.arc_create(
			Stub_File_Source{kind = kind, state = state_default(allocator), cancelled = cancelled},
			stub_file_source_destroy,
			allocator,
		)
		self.file_source = {
			owner  = &self.arc,
			vtable = &stub_file_source_vtable,
		}
		return self
	}

	// For the last `support.arc_release`: ends the requests it holds, and waits
	// for the thread that calls the waker.
	stub_file_source_destroy :: proc(self: ^Stub_File_Source) {
		state_destroy(&self.state)
		support.arc_release(self.cancelled)
	}

	// A stub whose asynchronous requests wait for polls that run in the
	// turns of `queue_`: one strong reference, as `stub_file_source_create`
	// returns. It keeps no strong handle to the queue.
	@(require_results)
	stub_file_source_on_queue :: proc(
		queue_: ^Queue($S),
		kind: Response_Type,
		allocator := context.allocator,
	) -> ^Stub_File_Source {
		// The captures of the waker.
		Waker_Env :: struct {
			weak:      support.Weak(Stub_File_Source), // Weak.
			queue_:    Weak_Queue(S), // Weak.
			allocator: runtime.Allocator,
		}
		wake :: proc(env: rawptr) {
			captured := (^Waker_Env)(env)
			if queue_, ok := weak_queue_upgrade(&captured.queue_); ok {
				queue_post(
					&queue_,
					support.task_make(support.weak_clone(captured.weak), run, destroy_weak, captured.allocator),
				)
				queue_destroy(&queue_)
			}
		}
		run :: proc(weak: ^support.Weak(Stub_File_Source), _: ^S) {
			if stub := support.weak_upgrade(weak^); stub != nil {
				stub_file_source_poll(stub)
				support.arc_release(stub)
			}
		}
		destroy_weak :: proc(weak: ^support.Weak(Stub_File_Source)) {
			support.weak_release(weak)
		}
		waker_env_destroy :: proc(self: ^Waker_Env) {
			support.weak_release(&self.weak)
			weak_queue_destroy(&self.queue_)
		}
		stub := stub_file_source_create(kind, allocator)
		env := Waker_Env{support.arc_downgrade(stub), queue_downgrade(queue_), allocator}
		stub_file_source_set_waker(stub, support.arc_closure_create(env, wake, waker_env_destroy, allocator))
		return stub
	}

	// Sets what an asynchronous stub runs, on any thread, when it wants the
	// test to call `stub_file_source_poll`; nil for nothing. It asks once until
	// the poll starts. Takes ownership of `waker`, one strong reference.
	@(private)
	stub_file_source_set_waker :: proc(self: ^Stub_File_Source, waker: ^Stub_File_Source_Waker) {
		sync.mutex_lock(&self.state_mutex)
		previous := self.state.waker
		self.state.waker = waker
		sync.mutex_unlock(&self.state_mutex)
		support.arc_release(previous)
	}

	// Sets the responder for one resource kind. Takes ownership of `responder`,
	// which returns a response that the stub then owns, or nil to answer later;
	// it runs on whichever thread answers.
	stub_file_source_set_response :: proc(
		self: ^Stub_File_Source,
		kind: Kind,
		responder: support.Closure(proc(env: rawptr, resource: ^Resource) -> Maybe(Response)),
	) {
		answer_ := answer_create(responder, self.arc.allocator)
		sync.mutex_lock(&self.state_mutex)
		previous := self.state.responders[kind]
		self.state.responders[kind] = answer_
		sync.mutex_unlock(&self.state_mutex)
		support.arc_release(previous)
	}

	// Replaces the responder for all kinds. Takes ownership of `responder`, as
	// `stub_file_source_set_response` does.
	stub_file_source_set_global_response :: proc(
		self: ^Stub_File_Source,
		responder: support.Closure(proc(env: rawptr, resource: ^Resource) -> Maybe(Response)),
	) {
		answer_ := answer_create(responder, self.arc.allocator)
		sync.mutex_lock(&self.state_mutex)
		previous := self.state.response
		self.state.response = answer_
		sync.mutex_unlock(&self.state_mutex)
		support.arc_release(previous)
	}

	// Answers `resource` with `answer_`, or, when it is nil, with the per-kind
	// responder now. The caller owns the response.
	@(private = "file")
	stub_file_source_answer :: proc(
		self: ^Stub_File_Source,
		answer_: ^Answer,
		resource: ^Resource,
	) -> (
		response: Response,
		ok: bool,
	) {
		current := support.arc_clone(answer_)
		if current == nil {
			sync.mutex_lock(&self.state_mutex)
			current = support.arc_clone(self.state.responders[resource.kind])
			sync.mutex_unlock(&self.state_mutex)
			if current == nil {
				return unexpected(resource)
			}
		}
		defer support.arc_release(current)
		return current.closure.call(current.closure.env, resource).?
	}

	// Answers the requests pending now. Only for `Response_Type.Manual`.
	stub_file_source_respond_to_all :: proc(self: ^Stub_File_Source) {
		if self.kind != .Manual {
			fmt.panicf("this method can only be called with ResponseType::Manual") // lint: panic (test double: its caller's mistake)
		}
		sync.mutex_lock(&self.state_mutex)
		ids := slice.clone(mln_style.sorted_map_keys(&self.state.pending), context.temp_allocator)
		sync.mutex_unlock(&self.state_mutex)
		for id in ids {
			// A callback can cancel or start requests, so take each one out
			// of `pending` before calling it.
			sync.mutex_lock(&self.state_mutex)
			pending, held := mln_style.sorted_map_remove(&self.state.pending, id)
			sync.mutex_unlock(&self.state_mutex)
			if !held {
				continue
			}
			defer pending_destroy(&pending)
			if responder_is_cancelled(&pending.responder) {
				continue
			}
			if res, ok := stub_file_source_answer(self, pending.answer, &pending.resource); ok {
				responder_send(&pending.responder, res)
			}
		}
	}

	// Answers the waiting requests of an asynchronous stub, on this thread.
	// A request whose answer is an error, or nil, waits for the next
	// poll, which the waker asks for a millisecond later, from another
	// thread.
	@(private)
	stub_file_source_poll :: proc(self: ^Stub_File_Source) {
		// A held request, taken out to be answered without the lock.
		Poll_Pending :: struct {
			id:        u64,
			resource:  Resource, // Owned.
			answer:    ^Answer, // Strong.
			responder: Responder, // Owned.
		}
		pending: [dynamic]Poll_Pending
		{
			sync.guard(&self.state_mutex)
			self.state.poll_asked = false
			state_remove_cancelled(&self.state)
			// A copy: an answer may start or cancel requests.
			pending = make(
				[dynamic]Poll_Pending,
				0,
				mln_style.sorted_map_len(&self.state.pending),
				context.temp_allocator,
			)
			it := mln_style.sorted_map_iter(&self.state.pending)
			for id, held in mln_style.sorted_map_iter_next(&it) {
				append(
					&pending,
					Poll_Pending {
						id,
						resource_clone(&held.resource, self.arc.allocator),
						support.arc_clone(held.answer),
						responder_clone(&held.responder),
					},
				)
			}
		}
		for &entry in pending {
			defer {
				responder_destroy(&entry.responder)
				support.arc_release(entry.answer)
				resource_destroy(&entry.resource)
			}
			if responder_is_cancelled(&entry.responder) {
				continue
			}
			if res, ok := stub_file_source_answer(self, entry.answer, &entry.resource); ok {
				// A request that failed is retried at the next poll.
				if !response_is_error(&res) {
					sync.mutex_lock(&self.state_mutex)
					answered, _ := mln_style.sorted_map_remove(&self.state.pending, entry.id)
					sync.mutex_unlock(&self.state_mutex)
					pending_destroy(&answered)
				}
				responder_send(&entry.responder, res)
			}
		}
		waker: ^Stub_File_Source_Waker
		{
			sync.guard(&self.state_mutex)
			state_remove_cancelled(&self.state)
			if mln_style.sorted_map_is_empty(&self.state.pending) {
				return
			}
			if self.state.poll_asked {
				return
			}
			self.state.poll_asked = true
			waker = support.arc_clone(self.state.waker)
		}
		// The next timer tick, which leaves the thread that polls free
		// meanwhile.
		if waker != nil {
			timer, err := builder_spawn(
				builder("mln-stub-waker"),
				support.job_make(
					waker,
					proc(waker: ^^Stub_File_Source_Waker) {
						time.sleep(time.Millisecond) // lint: clock (stub file source's timer thread)
						waker^.closure.call(waker^.closure.env)
					},
					proc(waker: ^^Stub_File_Source_Waker) {
						support.arc_release(waker^)
					},
					self.arc.allocator,
				),
				self.arc.allocator,
			)
			if err != platform.NO_ERROR {
				fmt.panicf("failed to spawn thread: %v", err) // lint: panic (test double: no thread to call the waker on)
			}
			sync.mutex_lock(&self.state_mutex)
			previous := self.state.waker_timer
			self.state.waker_timer = timer
			sync.mutex_unlock(&self.state_mutex)
			waker_timer_end(previous)
		}
	}

	// Every resource requested so far, in order. Returns memory from
	// `allocator`; free it with `stub_file_source_resources_destroy`.
	@(require_results)
	stub_file_source_requests :: proc(self: ^Stub_File_Source, allocator := context.allocator) -> [dynamic]Resource {
		sync.guard(&self.state_mutex)
		return resources_clone(self.state.requests[:], allocator)
	}

	// The resources of the requests that their requesters cancelled so far,
	// in order. Returns memory from `allocator`; free it with
	// `stub_file_source_resources_destroy`.
	@(require_results)
	stub_file_source_cancelled :: proc(self: ^Stub_File_Source, allocator := context.allocator) -> [dynamic]Resource {
		sync.guard(&self.cancelled.mutex)
		return resources_clone(self.cancelled.cancelled[:], allocator)
	}

	// The resources of the held requests that their requesters haven't
	// cancelled, oldest first. Returns memory from `allocator`; free it with
	// `stub_file_source_resources_destroy`.
	@(require_results)
	stub_file_source_held :: proc(self: ^Stub_File_Source, allocator := context.allocator) -> [dynamic]Resource {
		sync.guard(&self.state_mutex)
		state_remove_cancelled(&self.state)
		values := mln_style.sorted_map_values(&self.state.pending)
		resources := make([dynamic]Resource, 0, len(values), allocator)
		for &pending in values {
			append(&resources, resource_clone(&pending.resource, allocator))
		}
		return resources
	}

	// Frees what `stub_file_source_requests`, `stub_file_source_cancelled` and
	// `stub_file_source_held` return.
	stub_file_source_resources_destroy :: proc(resources: ^[dynamic]Resource) {
		support.destroy_all(resources[:], resource_destroy)
		delete(resources^)
		resources^ = nil
	}

	// Takes the oldest held request that `accepts` returns true for, for the
	// test to answer; `ok` is false when there is none. The caller owns both.
	stub_file_source_take_first :: proc {
		stub_file_source_take_first_plain,
		stub_file_source_take_first_data,
	}

	stub_file_source_take_first_plain :: proc(
		self: ^Stub_File_Source,
		accepts: proc(resource: ^Resource) -> bool,
	) -> (
		resource: Resource,
		responder: Responder,
		ok: bool,
	) {
		return stub_file_source_take_first_data(
			self,
			proc(resource: ^Resource, accepts: proc(resource: ^Resource) -> bool) -> bool {return accepts(resource)},
			accepts,
		)
	}

	// `accepts` gets `data`.
	stub_file_source_take_first_data :: proc(
		self: ^Stub_File_Source,
		accepts: proc(resource: ^Resource, data: $T) -> bool,
		data: T,
	) -> (
		resource: Resource,
		responder: Responder,
		ok: bool,
	) {
		sync.guard(&self.state_mutex)
		state_remove_cancelled(&self.state)
		it := mln_style.sorted_map_iter(&self.state.pending)
		for id, held in mln_style.sorted_map_iter_next(&it) {
			if accepts(&held.resource, data) {
				return state_take(&self.state, id)
			}
		}
		return {}, {}, false
	}

	// Takes the newest held request; `ok` is false when there is none. The
	// caller owns both.
	stub_file_source_take_newest :: proc(
		self: ^Stub_File_Source,
	) -> (
		resource: Resource,
		responder: Responder,
		ok: bool,
	) {
		sync.guard(&self.state_mutex)
		state_remove_cancelled(&self.state)
		ids := mln_style.sorted_map_keys(&self.state.pending)
		if len(ids) == 0 {
			return {}, {}, false
		}
		return state_take(&self.state, ids[len(ids) - 1])
	}

	// A request that `stub_file_source_take_held` took. Free it with
	// `stub_file_source_take_held_result_destroy`.
	Stub_File_Source_Take_Held_Result :: struct {
		resource:  Resource, // Owned.
		responder: Responder, // Owned.
	}

	// Ends a request that nobody answered.
	stub_file_source_take_held_result_destroy :: proc(self: ^Stub_File_Source_Take_Held_Result) {
		resource_destroy(&self.resource)
		responder_destroy(&self.responder)
	}

	// Takes every held request, oldest first. Returns memory from `allocator`:
	// free each request with `stub_file_source_take_held_result_destroy`, then the
	// array.
	@(require_results)
	stub_file_source_take_held :: proc(
		self: ^Stub_File_Source,
		allocator := context.allocator,
	) -> []Stub_File_Source_Take_Held_Result {
		sync.guard(&self.state_mutex)
		pending := state_take_pending(&self.state)
		defer delete(pending.keys)
		defer delete(pending.values)
		taken := make([dynamic]Stub_File_Source_Take_Held_Result, 0, len(pending.values), allocator)
		for held in pending.values {
			support.arc_release(held.answer)
			append(&taken, Stub_File_Source_Take_Held_Result{held.resource, held.responder})
		}
		return taken[:]
	}

	// Waits until a request is held, and takes the oldest. The caller owns both.
	stub_file_source_wait_for_held :: proc(self: ^Stub_File_Source) -> (resource: Resource, responder: Responder) {
		sync.guard(&self.state_mutex)
		for {
			state_remove_cancelled(&self.state)
			if ids := mln_style.sorted_map_keys(&self.state.pending); len(ids) != 0 {
				resource, responder, _ = state_take(&self.state, ids[0])
				return resource, responder
			}
			sync.cond_wait(&self.held, &self.state_mutex)
		}
	}

	// Answers each held request that `answer_` has a response for, which
	// `stub_file_source_respond_again` may answer again; the others stay held.
	// Takes ownership of each response.
	stub_file_source_respond_held :: proc {
		stub_file_source_respond_held_plain,
		stub_file_source_respond_held_data,
	}

	stub_file_source_respond_held_plain :: proc(
		self: ^Stub_File_Source,
		answer_: proc(resource: ^Resource) -> (response: Response, ok: bool),
	) {
		stub_file_source_respond_held_data(self, plain_answer, answer_)
	}

	// `answer_` gets `data`.
	stub_file_source_respond_held_data :: proc(
		self: ^Stub_File_Source,
		answer_: proc(resource: ^Resource, data: $T) -> (response: Response, ok: bool),
		data: T,
	) {
		sync.mutex_lock(&self.state_mutex)
		pending := state_take_pending(&self.state)
		sync.mutex_unlock(&self.state_mutex)
		defer delete(pending.keys)
		defer delete(pending.values)
		for &held in pending.values {
			if responder_is_cancelled(&held.responder) {
				pending_destroy(&held)
				continue
			}
			if response, ok := answer_(&held.resource, data); ok {
				responder_send(&held.responder, response)
				sync.mutex_lock(&self.state_mutex)
				append(&self.state.answered, State_Answered{held.resource, held.responder})
				sync.mutex_unlock(&self.state_mutex)
				support.arc_release(held.answer)
			} else {
				stub_file_source_hold(self, held.resource, held.answer, held.responder)
			}
		}
	}

	// Answers again each request that `stub_file_source_respond_held`
	// answered, that its requester still waits on, and that `answer_` has a
	// response for, as a source answers a request again when its data changes.
	// Takes ownership of each response.
	stub_file_source_respond_again :: proc {
		stub_file_source_respond_again_plain,
		stub_file_source_respond_again_data,
	}

	stub_file_source_respond_again_plain :: proc(
		self: ^Stub_File_Source,
		answer_: proc(resource: ^Resource) -> (response: Response, ok: bool),
	) {
		stub_file_source_respond_again_data(self, plain_answer, answer_)
	}

	// `answer_` gets `data`.
	stub_file_source_respond_again_data :: proc(
		self: ^Stub_File_Source,
		answer_: proc(resource: ^Resource, data: $T) -> (response: Response, ok: bool),
		data: T,
	) {
		for &entry in stub_file_source_answered(self) {
			if response, ok := answer_(&entry.resource, data); ok {
				responder_send(&entry.responder, response)
			}
			responder_destroy(&entry.responder)
			resource_destroy(&entry.resource)
		}
	}

	// The answer of a proc that takes no data, which is the data here.
	@(private = "file")
	plain_answer :: proc(
		resource: ^Resource,
		answer_: proc(resource: ^Resource) -> (response: Response, ok: bool),
	) -> (
		response: Response,
		ok: bool,
	) {
		return answer_(resource)
	}

	// Copies of the answered requests that their requesters still wait on, in
	// temp memory; the caller destroys the resource and responder of each. The
	// others are forgotten.
	@(private = "file")
	stub_file_source_answered :: proc(self: ^Stub_File_Source) -> []State_Answered {
		cancelled := make([dynamic]State_Answered, context.temp_allocator)
		answered: [dynamic]State_Answered
		{
			sync.guard(&self.state_mutex)
			kept := 0
			for &entry in self.state.answered {
				if responder_is_cancelled(&entry.responder) {
					append(&cancelled, entry)
				} else {
					self.state.answered[kept] = entry
					kept += 1
				}
			}
			resize(&self.state.answered, kept)
			answered = make([dynamic]State_Answered, 0, kept, context.temp_allocator)
			for &entry in self.state.answered {
				append(
					&answered,
					State_Answered {
						resource_clone(&entry.resource, self.arc.allocator),
						responder_clone(&entry.responder),
					},
				)
			}
		}
		for &entry in cancelled {
			resource_destroy(&entry.resource)
			responder_destroy(&entry.responder)
		}
		return answered[:]
	}

	// Holds a request until a test or a poll answers it. Takes ownership of
	// `resource`, of `answer_`, a strong reference (nil: none), and of
	// `responder`.
	@(private = "file")
	stub_file_source_hold :: proc(
		self: ^Stub_File_Source,
		resource: Resource,
		answer_: ^Answer,
		responder: Responder,
	) {
		sync.guard(&self.state_mutex)
		self.state.next_id += 1
		id := self.state.next_id
		_, _ = mln_style.sorted_map_insert(&self.state.pending, id, Pending{resource, answer_, responder})
		sync.cond_broadcast(&self.held)
	}

	@(private = "file")
	stub_file_source_ask_for_poll :: proc(self: ^Stub_File_Source) {
		waker: ^Stub_File_Source_Waker
		{
			sync.guard(&self.state_mutex)
			if self.state.poll_asked {
				return
			}
			self.state.poll_asked = true
			waker = support.arc_clone(self.state.waker)
		}
		if waker != nil {
			waker.closure.call(waker.closure.env)
			support.arc_release(waker)
		}
	}

	@(private = "file", rodata)
	stub_file_source_vtable := File_Source_VTable {
		load        = stub_file_source_load,
		can_request = stub_file_source_can_request,
	}

	// `File_Source_VTable.load` of a `Stub_File_Source`. Takes ownership of
	// `responder`.
	@(private = "file")
	stub_file_source_load :: proc(file_source: ^File_Source, resource: ^Resource, responder: Responder) {
		Cancel_Env :: struct {
			cancelled:          ^Stub_File_Source_Cancelled, // Strong.
			cancelled_resource: Resource, // Owned.
		}
		self := container_of(file_source, Stub_File_Source, "file_source")
		allocator := self.arc.allocator
		responder := responder
		env := Cancel_Env{support.arc_clone(self.cancelled), resource_clone(resource, allocator)}
		responder_on_cancel(&responder, support.job_make(env, proc(captured: ^Cancel_Env) {
					sync.guard(&captured.cancelled.mutex)
					append(&captured.cancelled.cancelled, captured.cancelled_resource)
					captured.cancelled_resource = {}
				}, proc(captured: ^Cancel_Env) {
					support.arc_release(captured.cancelled)
					resource_destroy(&captured.cancelled_resource)
				}, allocator))
		answer_: ^Answer
		{
			sync.guard(&self.state_mutex)
			append(&self.state.requests, resource_clone(resource, allocator))
			answer_ = support.arc_clone(self.state.response)
		}
		switch self.kind {
		case .Synchronous:
			if res, ok := stub_file_source_answer(self, answer_, resource); ok {
				responder_send(&responder, res)
				responder_destroy(&responder)
				support.arc_release(answer_)
			} else {
				stub_file_source_hold(self, resource_clone(resource, allocator), answer_, responder)
			}
		case .Asynchronous, .Manual:
			stub_file_source_hold(self, resource_clone(resource, allocator), answer_, responder)
			if self.kind == .Asynchronous {
				stub_file_source_ask_for_poll(self)
			}
		}
	}

	// `File_Source_VTable.can_request` of a `Stub_File_Source`.
	@(private = "file")
	stub_file_source_can_request :: proc(_: ^File_Source, _: ^Resource) -> bool {
		return true
	}
}
