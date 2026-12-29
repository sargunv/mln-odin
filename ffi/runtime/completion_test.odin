#+test
#+private file
package mln_ffi_runtime

import "core:slice"
import "core:strings"
import "core:testing"

import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

// What a callback of these tests sends: its result, with only the kind of the
// error, which is all that they read of it.
Sent :: struct($T: typeid) {
	value: T,
	err:   Maybe(mln_style.Error_Kind),
}

// A callback that sends its result to `tx`. Takes ownership of `tx`.
sending :: proc(tx: support.Sender(Sent($T))) -> support.Task(Reply_Result(T)) {
	return support.task_make(tx, proc(tx: ^support.Sender(Sent(T)), result: Reply_Result(T)) {
		sent := Sent(T) {
			value = result.value,
		}
		if result.err != nil {
			sent.err = result.err.kind
		}
		assert(support.sender_send(tx^, sent))
	}, proc(tx: ^support.Sender(Sent(T))) {
		support.sender_destroy(tx)
	})
}

is_empty :: proc(rx: support.Receiver(Sent($T))) -> bool {
	_, ok, _ := support.receiver_try_recv(rx)
	return !ok
}

@(test)
completion__tests__a_callback_runs_once_with_the_result :: proc(t: ^testing.T) {
	testkit.begin(t)
	tx, rx := support.channel_make(Sent(u32))
	defer support.receiver_destroy(&rx)
	resolver := reply_into_resolver(reply_callback(sending(tx)), nil)
	testing.expect(t, is_empty(rx))
	resolver_resolve(resolver, 3)
	result, ok := support.receiver_recv(rx)
	testing.expect(t, ok)
	testing.expect_value(t, result.value, 3)
	testing.expect_value(t, result.err, nil)
	testing.expect(t, is_empty(rx))
}

@(test)
completion__tests__an_unaccepted_reply_drops_without_running :: proc(t: ^testing.T) {
	testkit.begin(t)
	tx, rx := support.channel_make(Sent(u32))
	defer support.receiver_destroy(&rx)
	reply := reply_callback(sending(tx))
	reply_destroy(&reply)
	testing.expect(t, is_empty(rx))
}

@(test)
completion__tests__a_dropped_resolver_cancels :: proc(t: ^testing.T) {
	testkit.begin(t)
	tx, rx := support.channel_make(Sent(struct {}))
	defer support.receiver_destroy(&rx)
	resolver := reply_into_resolver(reply_callback(sending(tx)), nil)
	resolver_destroy(&resolver)
	result, ok := support.receiver_recv(rx)
	testing.expect(t, ok)
	testing.expect_value(t, result.err, mln_style.Error_Kind.Cancelled)
}

// What a discard hook, which captures nothing, was called with. The test that
// uses it frees it.
@(thread_local)
failures: [dynamic]mln_style.Error_Kind

@(test)
completion__tests__a_discarded_reply_passes_on_only_failures :: proc(t: ^testing.T) {
	testkit.begin(t)
	failures = make([dynamic]mln_style.Error_Kind)
	defer {
		delete(failures)
		failures = nil
	}
	on_failure :: proc(error: mln_style.Error) {
		append(&failures, error.kind)
	}
	resolver_resolve(reply_into_resolver(reply_discard(u32, on_failure), nil), 1)
	resolver_resolve(
		reply_into_resolver(reply_discard(u32, on_failure), nil),
		{},
		mln_style.error_invalid_argument("bad"),
	)
	dropped := reply_into_resolver(reply_discard(u32, on_failure), nil)
	resolver_destroy(&dropped)
	testing.expect(t, slice.equal(failures[:], []mln_style.Error_Kind{.Invalid_Argument, .Cancelled}))
}

// A discarded success that owns memory is freed with the resolver's hook, from
// its allocator.
@(test)
port__completion__a_discarded_success_is_dropped :: proc(t: ^testing.T) {
	testkit.begin(t)
	resolver := reply_into_resolver(reply_ignore([dynamic]u32), proc(value: ^[dynamic]u32) {delete(value^)})
	value := make([dynamic]u32)
	append(&value, 1)
	resolver_resolve(resolver, value)
}

// A resolver that was moved from, or resolved, delivers nothing when it is
// destroyed.
@(test)
port__completion__a_moved_resolver_delivers_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	tx, rx := support.channel_make(Sent(u32))
	defer support.receiver_destroy(&rx)
	resolver := reply_into_resolver(reply_callback(sending(tx)), nil)
	moved := resolver
	resolver = {}
	resolver_destroy(&resolver)
	testing.expect(t, is_empty(rx))
	resolver_destroy(&moved)
	resolver_destroy(&moved)
	result, ok := support.receiver_recv(rx)
	testing.expect(t, ok)
	testing.expect_value(t, result.err, mln_style.Error_Kind.Cancelled)
	testing.expect(t, is_empty(rx))
}

// A result that was on its way to a resolver and never got there cancels the
// command and destroys its value; a clone of its error outlives temp memory.
@(test)
port__completion__an_unrun_resolution_cancels_and_drops :: proc(t: ^testing.T) {
	testkit.begin(t)
	tx, rx := support.channel_make(Sent([dynamic]u32))
	defer support.receiver_destroy(&rx)
	destroy :: proc(value: ^[dynamic]u32) {delete(value^)}
	value := make([dynamic]u32)
	append(&value, 1)
	unrun := resolution_make(
		reply_into_resolver(reply_callback(sending(support.sender_clone(tx))), destroy),
		value,
		nil,
	)
	resolution_destroy(&unrun)
	resolution_destroy(&unrun)
	result, ok := support.receiver_recv(rx)
	testing.expect(t, ok && result.value == nil)
	testing.expect_value(t, result.err, mln_style.Error_Kind.Cancelled)

	failed := resolution_make(
		reply_into_resolver(reply_callback(sending(tx)), destroy),
		nil,
		mln_style.error_busy("busy"),
	)
	free_all(context.temp_allocator)
	resolution_run(&failed)
	resolution_destroy(&failed)
	result, ok = support.receiver_recv(rx)
	testing.expect(t, ok)
	testing.expect_value(t, result.err, mln_style.Error_Kind.Busy)
	testing.expect(t, is_empty(rx))
}

@(test)
port__completion__a_reply_prints_its_kind :: proc(t: ^testing.T) {
	testkit.begin(t)
	tx, rx := support.channel_make(Sent(u32))
	defer support.receiver_destroy(&rx)
	b := strings.builder_make(context.temp_allocator)
	callback := reply_callback(sending(tx))
	defer reply_destroy(&callback)
	reply_debug_format(&b, &callback)
	ignored := reply_ignore(u32)
	reply_debug_format(&b, &ignored)
	testing.expect_value(t, strings.to_string(b), `Reply("Callback")Reply("Discard")`)
}
