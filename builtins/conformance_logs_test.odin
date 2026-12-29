#+test
#+private file
package mln_builtins

@(require) import "core:mem" // feature: gpu-conformance
@(require) import "core:sync" // feature: gpu-conformance
@(require) import "core:testing" // feature: gpu-conformance
@(require) import "core:thread" // feature: gpu-conformance
@(require) import "mln:support" // feature: gpu-conformance
@(require) import "mln:support/testkit" // feature: gpu-conformance

when FEATURE_GPU_CONFORMANCE {
	emit_from_fresh_callsite :: proc(value: string) {
		support.log_event(.Info, "mln_capture_test::render", "captured", {"value", support.Str(value)})
	}

	// The test joins the other thread before these go.
	Barriers :: struct {
		entered:    sync.Barrier,
		registered: sync.Barrier,
	}

	@(test)
	conformance__logs__tests__capture_still_sees_callsite_registered_first_on_another_thread :: proc(t: ^testing.T) {
		testkit.begin(t)
		barriers: Barriers
		sync.barrier_init(&barriers.entered, 2)
		sync.barrier_init(&barriers.registered, 2)
		other := thread.create_and_start_with_poly_data(&barriers, proc(barriers: ^Barriers) {
			sync.barrier_wait(&barriers.entered)
			emit_from_fresh_callsite("other")
			sync.barrier_wait(&barriers.registered)
		})

		capture: Capture
		capture_init(&capture, "mln_capture_test")
		defer capture_destroy(&capture)
		{
			context.logger = support.subscriber_logger(&capture.subscriber)
			sync.barrier_wait(&barriers.entered)
			sync.barrier_wait(&barriers.registered)
			emit_from_fresh_callsite("mine")
		}
		thread.join(other)
		thread.destroy(other)

		caught := capture.caught
		if !testing.expect_value(t, len(caught), 1) do return
		testing.expect_value(t, caught[0].level, support.Level.Info)
		testing.expect_value(t, caught[0].target, "mln_capture_test::render")
		testing.expect_value(t, caught[0].message, "captured value=mine")
	}

	// A capture inside another gets the events of its own package that are logged
	// under it, then the outer one goes on.
	@(test)
	port__conformance_logs__nested_captures_restore_the_outer :: proc(t: ^testing.T) {
		testkit.begin(t)
		outer_capture, inner_capture: Capture
		capture_init(&outer_capture, "mln_outer")
		defer capture_destroy(&outer_capture)
		capture_init(&inner_capture, "mln_inner")
		defer capture_destroy(&inner_capture)
		{
			context.logger = support.subscriber_logger(&outer_capture.subscriber)
			support.log_event(.Warn, "mln_outer", "before", {"count", i64(-3)}, {"empty", nil}, {"size", u64(7)})
			{
				context.logger = support.subscriber_logger(&inner_capture.subscriber)
				log_inside()
			}
			support.log_event(.Debug, "mln_outer::a", "after")
			support.log_event(.Info, "mln_inner", "for no one")
		}
		support.log_event(.Info, "mln_outer", "after the capture")

		outer, inner := outer_capture.caught, inner_capture.caught
		if !testing.expect_value(t, len(outer), 2) do return
		testing.expect_value(t, outer[0], Caught{.Warn, "mln_outer", "before count=-3 size=7"})
		testing.expect_value(t, outer[1], Caught{.Debug, "mln_outer::a", "after"})
		if !testing.expect_value(t, len(inner), 1) do return
		testing.expect_value(t, inner[0], Caught{.Error, "mln_inner::x::y", "inside scale=2.0 on=true"})
	}

	// What a capture returns is all in the allocator it was given, whichever
	// one the code that logs runs with.
	@(test)
	port__conformance_logs__a_capture_keeps_its_events_in_its_allocator :: proc(t: ^testing.T) {
		testkit.begin(t)
		tracking: mem.Tracking_Allocator
		mem.tracking_allocator_init(&tracking, context.allocator)
		defer mem.tracking_allocator_destroy(&tracking)
		capture: Capture
		capture_init(&capture, "mln_inner", mem.tracking_allocator(&tracking))
		{
			context.logger = support.subscriber_logger(&capture.subscriber)
			context.allocator = context.temp_allocator
			log_inside()
		}
		if testing.expect_value(t, len(capture.caught), 1) {
			// The array, the target and the text.
			testing.expect_value(t, len(tracking.allocation_map), 3)
			testing.expect_value(t, capture.caught[0].message, "inside scale=2.0 on=true")
		}
		capture_destroy(&capture)
		testing.expect_value(t, len(tracking.allocation_map), 0)
	}

	log_inside :: proc() {
		support.log_event(.Error, "mln_inner::x::y", "inside", {"scale", f64(2)}, {"on", true})
		support.log_event(.Info, "mln_outer", "for no one")
		support.log_event(.Info, "mln_inner_too", "for no one")
	}
}
