#+test
#+private file
package mln_facade

import "core:testing"
import mln_engine "mln:engine"
import mln_gfx "mln:gfx"
import "mln:support"
import "mln:support/testkit"

@(test)
tests__context_uses_builtin_registry :: proc(t: ^testing.T) {
	testkit.begin(t)
	options: Context_Options
	ctx, err := context_(&options)
	defer mln_engine.context_destroy(&ctx)
	if !testing.expect(t, err == nil, "context") {
		return
	}
	shared := registry()
	defer support.arc_release(shared)
	testing.expect(t, mln_engine.context_registry(&ctx) == shared)
}

// The context is made from the caller's options and allocator, and reports
// what is wrong with the options.
@(test)
port__lib__context_uses_the_options_and_the_allocator :: proc(t: ^testing.T) {
	testkit.begin(t)
	allocator := support.process_allocator()
	testing.expect(t, allocator != context.allocator)
	ctx, err := context_(&Context_Options{user_agent = "mln facade/1"}, allocator)
	defer mln_engine.context_destroy(&ctx)
	if !testing.expect(t, err == nil, "context") {
		return
	}
	testing.expect_value(t, ctx.inner.allocator, allocator)
	testing.expect_value(t, ctx.inner.user_agent.? or_else "", "mln facade/1")

	invalid, invalid_err := context_(&Context_Options{user_agent = "a\nb"})
	defer mln_engine.context_destroy(&invalid)
	testing.expect(t, invalid.inner == nil)
	if testing.expect(t, invalid_err != nil, "a header value holds no newline") {
		testing.expect_value(t, invalid_err.kind, Error_Kind.Invalid_Argument)
	}
}

@(test)
tests__facade_exports_ring_target_types :: proc(t: ^testing.T) {
	testkit.begin(t)
	// The parameters' types are the assertion: this compiles or it doesn't.
	assert_types :: proc(
		_: proc(self: ^Map) -> (frame: mln_engine.Acquired_Frame, ok: bool, err: Error),
		_: proc(self: ^Map) -> (plan: mln_engine.Ring_Plan, ok: bool),
		_: proc(
			self: ^Map,
			frame: mln_engine.Acquired_Frame,
			consumer: mln_gfx.Consumer_Sync,
		) -> (
			err: mln_engine.Release_Frame_Error,
		),
		_: proc(self: ^Map, frame: mln_engine.Acquired_Frame) -> (err: mln_engine.Discard_Frame_Error),
		_: proc(
			self: ^Map,
			extent: Logical_Extent,
			ring: mln_engine.Borrowed_Ring,
		) -> (
			sync_: mln_gfx.Gpu_Sync,
			err: Error,
		),
		_: proc(self: ^Map) -> (sync_: mln_gfx.Gpu_Sync, ok: bool, err: Error),
		_: proc(self: ^Map, extent: Logical_Extent) -> (err: Error),
	) {
	}
	assert_types(
		mln_engine.map_acquire_frame,
		mln_engine.map_ring_plan,
		mln_engine.map_release_frame,
		mln_engine.map_discard_frame,
		mln_engine.map_set_ring,
		mln_engine.map_release_target,
		mln_engine.map_restore_exported,
	)
}
