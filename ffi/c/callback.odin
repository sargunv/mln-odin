package mln_ffi_c

import "core:sync"
import "mln:support"

// A registration and its queued calls share the host's `user_data`. Dispatch
// runs the normal release after the last call. If the queue closes first,
// the last owner runs the queue's native cleanup hook, if any.
//
// A registration is created unaccepted: destroying it then releases nothing,
// because the function that took it failed and the caller still owns its
// `user_data`. Accepting it hands that ownership to the library. A call
// that sends a command which might fail takes it through a `Claim`
// instead, which gives it back unless the call commits.

// A host's `user_data`, which the library passes back to the host's
// callbacks on whichever thread runs them.
//
// Crosses threads: the headers let a registration's callbacks run on any
// thread, so making `user_data` safe to use there is the host's contract; the
// library only carries the pointer and never reads through it.
@(private)
User_Data :: distinct rawptr

// Whether the library owns a host's `user_data`: the host keeps it until
// then, and the library releases it on destroy once it is owned. The zero
// value is not owned.
@(private)
Ownership :: distinct bool // atomic

// Takes ownership for good, once everything that could fail has not.
@(private)
ownership_accept :: proc(self: ^Ownership) {
	sync.atomic_store_explicit(self, true, .Release)
}

// Takes ownership now, and gives it back when the claim is destroyed
// uncommitted. The claim borrows `self`.
@(private, require_results)
ownership_claim :: proc(self: ^Ownership) -> Claim {
	// The library's own calls never claim twice.
	assert(!ownership_owned(self), "user data claimed while already owned")
	sync.atomic_store_explicit(self, true, .Release)
	return Claim{ownership = self}
}

@(private = "file")
ownership_give_back :: proc(self: ^Ownership) {
	sync.atomic_store_explicit(self, false, .Release)
}

@(private, require_results)
ownership_owned :: proc(self: ^Ownership) -> bool {
	return bool(sync.atomic_load_explicit(self, .Acquire))
}

// For a `_destroy` proc, whose caller has the only reference.
@(private, require_results)
ownership_is_owned :: proc(self: ^Ownership) -> bool {
	return bool(sync.atomic_load_explicit(self, .Relaxed))
}

// Ownership taken before a command goes out. Destroying it without
// `claim_commit` gives the user data back to the caller, so that a command
// that failed releases nothing: write `defer claim_destroy(&claim)` on the
// line after it is made. The zero value claims nothing.
@(private)
Claim :: struct {
	ownership: ^Ownership, // Borrowed: valid until the claim is destroyed.
	kept:      bool,
}

// Keeps the ownership for good.
@(private)
claim_commit :: proc(self: ^Claim) {
	self.kept = true
}

// Gives the user data back unless the claim was committed.
@(private)
claim_destroy :: proc(self: ^Claim) {
	if self.ownership == nil {
		return
	}
	if !self.kept {
		ownership_give_back(self.ownership)
	}
	self^ = {}
}

// A `Claim` on a wake that holds a reference to the wake, for a caller that
// must let go of its own references before the command finishes. Destroying it
// uncommitted gives the user data back before it lets go of the wake.
@(private)
Wake_Claim :: distinct ^Wake // Strong. Nil: committed or destroyed.

// Keeps the ownership for good, and lets go of the wake.
@(private)
wake_claim_commit :: proc(self: ^Wake_Claim) {
	wake := (^Wake)(self^)
	self^ = nil
	support.arc_release(wake)
}

// Gives the user data back unless the claim was committed, then lets go of the
// wake.
@(private)
wake_claim_destroy :: proc(self: ^Wake_Claim) {
	if self^ == nil {
		return
	}
	wake := (^Wake)(self^)
	self^ = nil
	ownership_give_back(registration_ownership(&wake.registration))
	support.arc_release(wake)
}

// Calls `release` with `user_data`, unless the process is exiting.
@(private = "file")
call_release :: proc(release: proc "c" (user_data: rawptr), user_data: User_Data) {
	if exiting() {
		return
	}
	// The host's release function, called once with the user data it was
	// registered with, as the headers promise.
	release(rawptr(user_data))
}

// The last user releases accepted data. For queued calls this is the
// abandon hook, unless dispatch takes the data for normal delivery first.
//
// `arc` is zero when it is held by value, as a direct registration's and a
// completion's are. Crosses threads.
@(private)
Callback_Data :: struct {
	using arc: support.Arc,
	user_data: User_Data,
	release:   mln_user_data_release, // nil: none
	ownership: Ownership,
}

@(private)
callback_data_accept :: proc(self: ^Callback_Data) {
	ownership_accept(&self.ownership)
}

// The user data, whose release is the caller's from here on.
@(private, require_results)
callback_data_take :: proc(self: ^Callback_Data) -> User_Data {
	ownership_give_back(&self.ownership)
	return self.user_data
}

// Releases accepted data. Leaves the zero value but for `arc`.
@(private)
callback_data_destroy :: proc(self: ^Callback_Data) {
	if ownership_is_owned(&self.ownership) && self.release != nil {
		call_release(self.release, self.user_data)
	}
	ownership_give_back(&self.ownership)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// Resolves a registration's `queue` member: none, nil, for the null handle.
// Returns a new strong reference.
@(private, require_results)
resolve_queue :: proc(queue_: mln_delivery_queue) -> (value: ^Queue, err: Error) {
	if queue_ == NULL {
		return nil, nil
	}
	return delivery_resolve(queue_)
}

// A registration whose calls take its user data, such as a resource
// provider or an event handler. Free it with `registration_destroy`.
//
// Crosses threads. A claim on it borrows it, so it must not move while one
// lives.
@(private)
Registration :: union #no_nil {
	Callback_Data, // Calls run at once.
	Registration_Queued,
}

@(private)
Registration_Queued :: struct {
	queue:   ^Queue, // Strong.
	data:    ^Callback_Data, // Strong.
	release: mln_user_data_release, // nil: none
}

// A registration that calls in flight share.
@(private)
Shared_Registration :: struct {
	using arc:    support.Arc,
	registration: Registration, // Owned.
}

// Takes ownership of `registration`. Returns memory from `allocator` with one
// strong reference; let go of it with `support.arc_release`.
@(private, require_results)
shared_registration_create :: proc(
	registration: Registration,
	allocator := context.allocator,
) -> ^Shared_Registration {
	return support.arc_create(Shared_Registration{registration = registration}, proc(self: ^Shared_Registration) {
			registration_destroy(&self.registration)
		}, allocator)
}

// Takes ownership of `queue_`, a strong reference (nil: none).
@(private = "file", require_results)
registration_from_parts :: proc(
	user_data: rawptr,
	release: mln_user_data_release,
	queue_: ^Queue,
	allocator := context.allocator,
) -> Registration {
	data := User_Data(user_data)
	if queue_ == nil {
		return Callback_Data{user_data = data, release = release}
	}
	abandon := queue_.abandon if release != nil else nil
	return Registration_Queued {
		queue = queue_,
		data = support.arc_create(
			Callback_Data{user_data = data, release = abandon},
			callback_data_destroy,
			allocator,
		),
		release = release,
	}
}

// Borrowed: valid while `self` is, and does not move.
@(private = "file", require_results)
registration_ownership :: proc(self: ^Registration) -> ^Ownership {
	switch &registration in self {
	case Callback_Data:
		return &registration.ownership
	case Registration_Queued:
		return &registration.data.ownership
	}
	return nil
}

// Checks a registration's members: `name` names it in diagnostics, and
// `callback` is the one it needs, which comes back with it. `C` is a type with
// a nil value: a C callback, or a `Maybe`.
//
// What queued calls share is memory from `allocator`, which any thread may
// free to.
@(private, require_results)
registration_make :: proc(
	name: string,
	callback: $C,
	user_data: rawptr,
	release: mln_user_data_release,
	queue_: mln_delivery_queue,
	allocator := context.allocator,
) -> (
	checked: C,
	registration: Registration,
	err: Error,
) {
	if callback == nil {
		return {}, {}, error_invalid_argumentf("%s requires a callback", name)
	}
	resolved := resolve_queue(queue_) or_return
	return callback, registration_from_parts(user_data, release, resolved, allocator), nil
}

@(private)
registration_accept :: proc(self: ^Registration) {
	ownership_accept(registration_ownership(self))
}

// The claim borrows `self`.
@(private, require_results)
registration_claim :: proc(self: ^Registration) -> Claim {
	return ownership_claim(registration_ownership(self))
}

// Returns false when the queue has closed. A queued callback keeps its
// data alive even if it closes its own queue and discards its release.
//
// Takes ownership of `call`, which runs once, or is discarded once the process
// is exiting or the queue has closed.
@(private)
registration_deliver :: proc(self: ^Registration, call: support.Task(User_Data)) -> bool {
	call := call
	switch &registration in self {
	case Callback_Data:
		if exiting() {
			support.task_discard(&call)
		} else {
			support.task_run(&call, registration.user_data)
		}
		return true
	case Registration_Queued:
		Captures :: struct {
			call: support.Task(User_Data), // Owned.
			data: ^Callback_Data, // Strong.
		}
		captures := Captures{call, support.arc_clone(registration.data)}
		return queue_push(registration.queue, support.job_make(captures, proc(captured: ^Captures) {
					support.task_run(&captured.call, captured.data.user_data)
				}, proc(captured: ^Captures) {
					support.task_discard(&captured.call)
					support.arc_release(captured.data)
				}, registration.queue.arc.allocator))
	}
	return false
}

// Releases accepted user data once, after its last call: here for a direct
// registration, else through its queue.
@(private)
registration_destroy :: proc(self: ^Registration) {
	switch &registration in self {
	case Callback_Data:
		callback_data_destroy(&registration)
	case Registration_Queued:
		if registration.release != nil && ownership_owned(&registration.data.ownership) {
			Captures :: struct {
				release: mln_user_data_release,
				data:    ^Callback_Data, // Strong.
			}
			captures := Captures{registration.release, support.arc_clone(registration.data)}
			queue_push(registration.queue, support.job_make(captures, proc(captured: ^Captures) {
						call_release(captured.release, callback_data_take(captured.data))
					}, proc(captured: ^Captures) {
						support.arc_release(captured.data)
					}, registration.queue.arc.allocator))
		}
		support.arc_release(registration.queue)
		support.arc_release(registration.data)
	}
	self^ = {}
}

// The state of a queued wake's call.
@(private = "file")
Wake_Flag :: enum {
	// The call is in its queue.
	Queued,
	// The call still has work to announce when it runs.
	Wanted,
}

@(private = "file")
Wake_Flags :: distinct bit_set[Wake_Flag;u8]

// A host's `mln_wake`: tells the host that work is ready. One that names a
// queue pushes a call there instead, with at most one call pending, which
// runs the callback only if the host hasn't taken the work by then
// (`wake_withdraw`).
//
// `arc` is zero when it is held by value. Crosses threads.
@(private)
Wake :: struct {
	using arc:    support.Arc,
	callback:     mln_wake_callback, // nil: the wake is off
	registration: Registration, // Owned.
	// The flags of a queued wake's call.
	state:        ^Wake_State, // Strong.
	closed:       bool, // atomic
}

// What a wake shares with its queued call.
@(private = "file")
Wake_State :: struct {
	using arc: support.Arc,
	flags:     Wake_Flags, // atomic
}

// Checks a host's wake. A wake without a callback is off, and then must
// neither retain user data nor name a queue.
//
// Allocates what its calls share from `allocator`, which any thread may free
// to. Free the wake with `wake_destroy`.
@(private, require_results)
wake_make :: proc(wake: ^mln_wake, allocator := context.allocator) -> (value: Wake, err: Error) {
	if wake.callback == nil {
		if wake.release_user_data != nil {
			return {}, error_invalid_argument("a disabled wake must not retain user data")
		}
		if wake.queue != NULL {
			return {}, error_invalid_argument("a disabled wake must not name a queue")
		}
	}
	queue_ := resolve_queue(wake.queue) or_return
	return Wake {
			callback = wake.callback,
			registration = registration_from_parts(wake.user_data, wake.release_user_data, queue_, allocator),
			state = support.arc_create(Wake_State{}, allocator),
		},
		nil
}

// Leaves the zero value but for `arc`.
@(private)
wake_destroy :: proc(self: ^Wake) {
	registration_destroy(&self.registration)
	support.arc_release(self.state)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// Takes ownership of the user data, and turns the wake on.
@(private)
wake_accept :: proc(self: ^Wake) {
	registration_accept(&self.registration)
}

// Takes the user data now, and gives it back when the claim is destroyed
// uncommitted. The claim takes a reference of its own to `this`.
@(private, require_results)
wake_claim_shared :: proc(this: ^Wake) -> Wake_Claim {
	// The library's own calls never claim twice.
	assert(!ownership_owned(registration_ownership(&this.registration)), "user data claimed while already owned")
	registration_accept(&this.registration)
	return Wake_Claim(support.arc_clone(this))
}

// Turns the wake off for good. A call already running finishes.
@(private)
wake_close :: proc(self: ^Wake) {
	sync.atomic_store_explicit(&self.closed, true, .Release)
}

@(private)
wake_notify :: proc(self: ^Wake) {
	if !ownership_owned(registration_ownership(&self.registration)) ||
	   sync.atomic_load_explicit(&self.closed, .Acquire) {
		return
	}
	callback := self.callback
	if callback == nil {
		return
	}
	if !wake_is_queued(self) {
		// The call ends before `registration_deliver` returns, so its capture
		// stays on this stack, and a notify allocates nothing.
		registration_deliver(&self.registration, support.Task(User_Data) {
			run = proc(data: rawptr, user_data: User_Data) {
				(^mln_wake_callback)(data)^(rawptr(user_data))
			},
			data = &callback,
		})
		return
	}
	if .Queued in sync.atomic_or_explicit(&self.state.flags, {.Queued, .Wanted}, .Acq_Rel) {
		return
	}
	Captures :: struct {
		callback: mln_wake_callback,
		state:    ^Wake_State, // Strong.
	}
	captures := Captures{callback, support.arc_clone(self.state)}
	queued := registration_deliver(
		&self.registration,
		support.task_make(
			captures,
			proc(captured: ^Captures, user_data: User_Data) {
				// Cleared before the callback, so that a notify from inside it queues
				// the next call.
				if .Wanted in
				   sync.atomic_and_explicit(&captured.state.flags, ~Wake_Flags{.Queued, .Wanted}, .Acq_Rel) {
					captured.callback(rawptr(user_data))
				}
			},
			proc(captured: ^Captures) {
				support.arc_release(captured.state)
			},
			self.state.arc.allocator,
		),
	)
	if !queued {
		sync.atomic_store_explicit(&self.state.flags, {}, .Release)
	}
}

// Whether the wake names a delivery queue.
@(private, require_results)
wake_is_queued :: proc(self: ^Wake) -> bool {
	_, ok := self.registration.(Registration_Queued)
	return ok
}

// Withdraws the queued call that hasn't run yet, for a host that is about
// to take the work it announces: the call then runs nothing, unless a
// notify after this puts its work back. Returns whether it withdrew one,
// which a `wake_notify` puts back. A wake without a queue has no call to
// withdraw.
@(private)
wake_withdraw :: proc(self: ^Wake) -> bool {
	return .Wanted in sync.atomic_and_explicit(&self.state.flags, ~Wake_Flags{.Wanted}, .Acq_Rel)
}
