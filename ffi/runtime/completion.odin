package mln_ffi_runtime

import "base:runtime"
import "core:strings"
import mln_style "mln:style"
import "mln:support"

// Callback-at-submit delivery for asynchronous runtime commands.

// What a `Reply`'s callback is called with. The call takes ownership of
// `value`, zero when `err` is set. `err` is borrowed: valid until the call
// returns, so a callback that keeps it clones it.
Reply_Result :: struct($T: typeid) {
	value: T,
	err:   mln_style.Error, // nil: a success.
}

// The zero value, a callback without a task, delivers nothing, so a moved-from
// `Reply` or `Resolver` is one.
@(private = "file")
Target :: union($T: typeid) #no_nil {
	support.Task(Reply_Result(T)), // Owned.
	// The result is discarded, except for a failure, which goes here.
	Target_Discard,
	Target_Resolved,
}

@(private = "file")
Target_Discard :: distinct proc(err: mln_style.Error)

@(private = "file")
Target_Resolved :: struct {}

// Discards a callback without running it.
@(private = "file")
target_destroy :: proc(self: ^Target($T)) {
	if held, ok := &self.(support.Task(Reply_Result(T))); ok {
		support.task_discard(held)
	}
	self^ = {}
}

// Where an asynchronous runtime command delivers its result once accepted.
//
// Construct with `reply_callback`, `reply_discard` (zero allocations; reports
// only errors), or `reply_ignore` (zero allocations).
//
// If submitting the command fails synchronously (returning an error), the
// `Reply` is destroyed without being invoked. Once accepted (returning nil),
// the callback runs exactly once on the completing thread; if the command is
// discarded before running it receives `mln_style.Error_Kind.Cancelled`.
//
// The value that a result owns memory with comes from the runtime's allocator,
// `context.allocator` during the call. Crosses threads.
Reply :: struct($T: typeid) {
	target: Target(T), // Owned.
}

// For a reply that no command accepted: discards the callback without running
// it.
reply_destroy :: proc(self: ^Reply($T)) {
	target_destroy(&self.target)
}

// The refusal of a command: destroys its `reply` without running it, and
// returns `err`. Takes ownership of `reply`.
@(private, require_results)
reply_refuse :: proc(reply: Reply($T), err: mln_style.Error) -> mln_style.Error {
	reply := reply
	reply_destroy(&reply)
	return err
}

// Writes `Reply("Callback")`, `Reply("Discard")` or `Reply("Resolved")`.
reply_debug_format :: proc(b: ^strings.Builder, self: ^Reply($T)) {
	switch _ in self.target {
	case support.Task(Reply_Result(T)):
		strings.write_string(b, `Reply("Callback")`)
	case Target_Discard:
		strings.write_string(b, `Reply("Discard")`)
	case Target_Resolved:
		strings.write_string(b, `Reply("Resolved")`)
	}
}

// Delivers the command's result to `callback` once it runs. Takes ownership of
// `callback`.
@(require_results)
reply_callback :: proc(callback: support.Task(Reply_Result($T))) -> Reply(T) {
	return {target = callback}
}

// Discards successful results and forwards failures (including cancellations)
// to `on_failure` on the resolving thread, allocating nothing. `on_failure`
// borrows the error: valid until the call returns.
@(require_results)
reply_discard :: proc($T: typeid, on_failure: proc(err: mln_style.Error)) -> Reply(T) {
	return {target = Target_Discard(on_failure)}
}

// Discards all results and errors, allocating nothing.
@(require_results)
reply_ignore :: proc($T: typeid) -> Reply(T) {
	return {target = Target_Discard(proc(_: mln_style.Error) {})}
}

// Commits this reply to a `Resolver` whose destroy cancels it if unresolved.
// Takes ownership of `self`.
//
// `destroy_t` destroys a result that nobody takes (nil when `T` owns nothing).
// `allocator` is the runtime's, which the results' memory comes from: the
// callback and `destroy_t` run with `context.allocator` set to it, on whichever
// thread completes the command.
@(private, require_results)
reply_into_resolver :: proc(
	self: Reply($T),
	destroy_t: proc(value: ^T),
	allocator := context.allocator,
) -> Resolver(T) {
	return {target = self.target, destroy_t = destroy_t, allocator = allocator}
}

// The resolving side of an accepted `Reply`. Destroying it unresolved cancels
// the command.
//
// A movable value, which `resolver_resolve` uses up; the zero value delivers
// nothing. Crosses threads.
@(private)
Resolver :: struct($T: typeid) {
	// Its face as the work that waits for a session's worker, set once it is
	// boxed there.
	pending_work: Pending_Work,
	target:       Target(T), // Owned.
	// Destroys a result that nobody takes; nil when `T` owns nothing.
	destroy_t:    proc(value: ^T),
	// The runtime's, which the results' memory is from.
	allocator:    runtime.Allocator,
}

// The resolver behind `work`, unless it is another type's. Borrowed: valid
// while `work` is.
@(private, require_results)
as_resolver :: proc($T: typeid, work: ^Pending_Work) -> (resolver: ^Resolver(T), ok: bool) {
	if work == nil || work.vtable != resolver_vtable(T) {
		return nil, false
	}
	return container_of(work, Resolver(T), "pending_work"), true
}

// Delivers the result, `value` or an `err` that isn't nil, to the callback or
// discard hook. Takes ownership of `self` and `value`, and borrows `err`. A
// command without a value resolves with `resolver_resolve(resolver, err)`.
@(private)
resolver_resolve :: proc {
	resolver_resolve_value,
	resolver_resolve_plain,
}

@(private)
resolver_resolve_value :: proc(self: Resolver($T), value: T, err: mln_style.Error = nil) {
	self := self
	resolver_deliver(&self, value, err)
}

@(private)
resolver_resolve_plain :: proc(self: Resolver(struct {}), err: mln_style.Error = nil) {
	self := self
	resolver_deliver(&self, {}, err)
}

// Whether the result is discarded, so that a success has nowhere to go.
@(private, require_results)
resolver_discards :: proc(self: ^Resolver($T)) -> bool {
	_, discards := self.target.(Target_Discard)
	return discards
}

// Takes ownership of `value`, and borrows `err`.
@(private = "file")
resolver_deliver :: proc(self: ^Resolver($T), value: T, err: mln_style.Error) {
	context.allocator = self.allocator if self.allocator.procedure != nil else context.allocator
	target := self.target
	self.target = Target_Resolved{}
	switch &held in target {
	case support.Task(Reply_Result(T)):
		if held.run != nil {
			support.task_run(&held, Reply_Result(T){value, err})
			return
		}
	case Target_Discard:
		if err != nil {
			held(err)
		}
	case Target_Resolved:
	}
	// Nobody took the value.
	if err == nil && self.destroy_t != nil {
		value := value
		self.destroy_t(&value)
	}
}

// Cancels the command unless it was resolved.
@(private)
resolver_destroy :: proc(self: ^Resolver($T)) {
	switch held in self.target {
	case support.Task(Reply_Result(T)):
		// The zero value, which holds nothing.
		if held.run == nil {
			return
		}
	case Target_Discard:
	case Target_Resolved:
		return
	}
	resolver_deliver(self, {}, mln_style.error_cancelled("the command was dropped before it ran"))
}

// A resolver and the result that a posted task resolves it with. A movable
// value, which `resolution_run` uses up. Crosses threads.
@(private)
Resolution :: struct($T: typeid) {
	resolver:      Resolver(T), // Owned.
	value:         T, // Owned; zero when `err` is set.
	err:           mln_style.Error, // Owned: a clone from `err_allocator`; nil: a success.
	// What `err` is from.
	err_allocator: runtime.Allocator,
}

// Takes ownership of `resolver` and `value`, and copies `err` to memory from
// `allocator`.
@(private, require_results)
resolution_make :: proc(
	resolver: Resolver($T),
	value: T,
	err: mln_style.Error,
	allocator := context.allocator,
) -> Resolution(T) {
	return {resolver, value, mln_style.error_clone(err, allocator), allocator}
}

// Resolves with the result.
@(private)
resolution_run :: proc(self: ^Resolution($T)) {
	resolver, value := self.resolver, self.value
	self.resolver, self.value = {}, {}
	resolver_resolve(resolver, value, self.err)
}

// Cancels the command and destroys its result, unless the resolution ran.
@(private)
resolution_destroy :: proc(self: ^Resolution($T)) {
	// A resolver that ran is zero, and has no hook.
	destroy_t := self.resolver.destroy_t
	resolver_destroy(&self.resolver)
	if self.err == nil && destroy_t != nil {
		support.destroy_with(&self.value, destroy_t, self.resolver.allocator)
	}
	mln_style.error_destroy(&self.err, self.err_allocator)
	self^ = {}
}
