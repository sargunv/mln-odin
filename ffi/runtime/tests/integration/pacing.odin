#+test
#+private file
package mln_ffi_runtime_tests_integration

// Render sessions that a frame pacer demands frames of: a fake display that the
// tests refresh, and the platform's display where it has a pacer.

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:sync"
import "core:testing"
import "core:time"
import mln_engine "mln:engine"
import mln_runtime "mln:ffi/runtime"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

SIZE :: mln_style.Size{16, 16}

// Gives the map a background of `color`, and returns the map update
// generation of the frames that show it.
paint :: proc(map_: ^mln_runtime.Map, color: string, loc := #caller_location) -> u64 {
	return wait(command(map_, mln_runtime.map_set_style_json, solid_style(color)), loc).render_update_generation
}

// A fake display

// A display that the test refreshes, at a refresh interval of 16 ms on a
// clock of its own. Crosses threads.
Fake_Display :: struct {
	using arc:       support.Arc,
	// Written once, by `fake_display_pacer`. Owned.
	vsyncs:          mln_engine.Vsyncs,
	// How many refreshes the test sent.
	refreshes:       u64, // atomic
	scheduled_mutex: sync.Mutex,
	// How many refreshes the pacer scheduled that the test hasn't sent.
	scheduled:       u32, // guarded by scheduled_mutex
	changed:         sync.Cond,
	schedules_mutex: sync.Mutex,
	// A count that each scheduled refresh adds to, for a test that waits
	// for a frame or a refresh to send. nil: none.
	schedules:       Count, // guarded by schedules_mutex. Owned.
	dropped_mutex:   sync.Mutex,
	dropped:         bool, // guarded by dropped_mutex
}

// Release it with `support.arc_release`.
fake_display_create :: proc() -> ^Fake_Display {
	return support.arc_create(Fake_Display{}, fake_display_destroy, support.process_allocator())
}

fake_display_destroy :: proc(self: ^Fake_Display) {
	mln_engine.vsyncs_destroy(&self.vsyncs)
	count_destroy(&self.schedules)
}

Fake_Source :: struct {
	vsync_source: mln_engine.Vsync_Source,
	display:      ^Fake_Display, // Strong.
	allocator:    runtime.Allocator, // Of this box.
}

@(rodata)
fake_source_vtable := mln_engine.Vsync_Source_VTable {
	schedule = fake_source_schedule,
	destroy  = fake_source_destroy,
}

fake_source_schedule :: proc(vsync_source: ^mln_engine.Vsync_Source) {
	display := container_of(vsync_source, Fake_Source, "vsync_source").display
	if sync.guard(&display.scheduled_mutex) {
		display.scheduled += 1
	}
	sync.cond_broadcast(&display.changed)
	if sync.guard(&display.schedules_mutex) {
		if display.schedules != nil {
			count_add(&display.schedules)
		}
	}
}

fake_source_destroy :: proc(vsync_source: ^mln_engine.Vsync_Source) {
	self := container_of(vsync_source, Fake_Source, "vsync_source")
	if sync.guard(&self.display.dropped_mutex) {
		self.display.dropped = true
	}
	support.arc_release(self.display)
	free(self, self.allocator)
}

// A pacer on the display: a strong reference.
fake_display_pacer :: proc(self: ^Fake_Display, loc := #caller_location) -> ^mln_engine.Frame_Pacer {
	source :: proc(
		vsyncs: mln_engine.Vsyncs,
		_: Maybe(mln_engine.Limit),
		display: ^Fake_Display,
	) -> (
		source: ^mln_engine.Vsync_Source,
		err: mln_style.Error,
	) {
		vsyncs := vsyncs
		if display.vsyncs == nil {
			display.vsyncs = vsyncs
		} else {
			mln_engine.vsyncs_destroy(&vsyncs)
		}
		allocator := support.process_allocator()
		fake_source := new_clone(Fake_Source{display = support.arc_clone(display), allocator = allocator}, allocator)
		fake_source.vsync_source.vtable = &fake_source_vtable
		return &fake_source.vsync_source, nil
	}
	pacer, err := mln_engine.frame_pacer_with_source(nil, source, self, support.process_allocator())
	expect_ok(err, loc)
	return pacer
}

// Sends a refresh now when the pacer scheduled one, and says whether it
// did.
fake_display_refresh :: proc(self: ^Fake_Display) -> bool {
	if sync.guard(&self.scheduled_mutex) {
		if self.scheduled == 0 {
			return false
		}
		self.scheduled -= 1
	}
	refresh := sync.atomic_add_explicit(&self.refreshes, 1, .Seq_Cst) + 1
	mln_engine.vsyncs_vsync(&self.vsyncs, time.Second + 16 * time.Millisecond * time.Duration(refresh))
	return true
}

// Waits until the pacer schedules a refresh.
fake_display_wait_until_scheduled :: proc(self: ^Fake_Display) {
	sync.guard(&self.scheduled_mutex)
	for self.scheduled == 0 {
		sync.cond_wait(&self.changed, &self.scheduled_mutex)
	}
}

// Waits until the pacer schedules a refresh, then sends it.
fake_display_refresh_when_scheduled :: proc(self: ^Fake_Display, loc := #caller_location) {
	fake_display_wait_until_scheduled(self)
	fmt.assertf(fake_display_refresh(self), "the pacer scheduled a refresh", loc = loc)
}

// Adds to `count` at each refresh that the pacer schedules from now on.
fake_display_count_schedules :: proc(self: ^Fake_Display, count: ^Count) {
	previous: Count
	if sync.guard(&self.schedules_mutex) {
		previous = self.schedules
		self.schedules = count_clone(count)
	}
	count_destroy(&previous)
}

fake_display_scheduled :: proc(self: ^Fake_Display) -> u32 {
	sync.guard(&self.scheduled_mutex)
	return self.scheduled
}

fake_display_destroyed :: proc(self: ^Fake_Display) -> bool {
	sync.guard(&self.dropped_mutex)
	return self.dropped
}

// Sessions

barrier :: proc(session: ^Session, loc := #caller_location) {
	wait(command(&session.map_, mln_runtime.map_render_barrier), loc)
}

// Takes ownership of the reference; nil takes the pacer away.
set_pacer :: proc(session: ^Session, pacer: ^mln_engine.Frame_Pacer, loc := #caller_location) {
	expect_ok(mln_runtime.map_set_frame_pacer(&session.map_, pacer), loc)
}

// An offscreen session without a redraw wake that has drawn its map, with
// no frame result waiting, so that it has nothing new to draw. Free it with
// `session_destroy`.
settled_session :: proc(map_: ^mln_runtime.Map, loc := #caller_location) -> Session {
	session, attached, err := session_attach(map_, offscreen(SIZE), {})
	expect_ok(err, loc)
	_, attached_err := reply_waiter_wait(attached, loc)
	expect_ok(attached_err, loc)
	// The redraw that the new session's map asks for comes before the
	// barrier, so the demand after answers it.
	barrier(&session, loc)
	demand_frame(&session, .Force, 9, loc)
	barrier(&session, loc)
	results := drain(&session, loc)
	defer frame_results_destroy(&results)
	fmt.assertf(slice.equal(origins(results[:]), []mln_engine.Demand_Origin{host(9)}), "%v", results, loc = loc)
	return session
}

// Free the list with `frame_results_destroy`.
drain :: proc(session: ^Session, loc := #caller_location) -> [dynamic]mln_engine.Frame_Result {
	return drain_frame_results(&session.map_, loc)
}

// In temp memory.
origins :: proc(results: []mln_engine.Frame_Result) -> []mln_engine.Demand_Origin {
	list := make([]mln_engine.Demand_Origin, len(results), context.temp_allocator)
	for result, i in results {
		list[i] = result.origin
	}
	return list
}

// Expects the origins of the session's results, which it takes.
expect_origins :: proc(
	t: ^testing.T,
	session: ^Session,
	expected: []mln_engine.Demand_Origin,
	loc := #caller_location,
) {
	results := drain(session, loc)
	defer frame_results_destroy(&results)
	testing.expectf(t, slice.equal(origins(results[:]), expected), "%v, expected %v", results, expected, loc = loc)
}

// Waits until `session` has a frame that the pacer demanded and that shows
// the map update `generation`, skipping the pacer's frames before it, and
// refreshes `display` (nil: none) each time it looks.
poll_for_paced_frame :: proc(
	session: ^Session,
	generation: u64,
	display: ^Fake_Display = nil,
	loc := #caller_location,
) {
	Env :: struct {
		session:    ^Session,
		generation: u64,
		display:    ^Fake_Display,
		loc:        runtime.Source_Code_Location,
	}
	env := Env{session, generation, display, loc}
	until(&session.frame_wakes, proc(c_: ^Env) -> bool {
			if c_.display != nil {
				fake_display_refresh(c_.display)
			}
			results := drain(c_.session, c_.loc)
			defer frame_results_destroy(&results)
			for result in results {
				fmt.assertf(
					result.origin == mln_engine.Demand_Origin(mln_engine.Demand_Origin_Paced{}),
					"only the pacer demands frames: %v",
					result.origin,
					loc = c_.loc,
				)
				if result.disposition == .Rendered && result.map_update_generation >= c_.generation {
					return true
				}
			}
			return false
		}, &env)
}

@(test)
pacing__a_paced_session_draws_each_change_at_the_next_refresh :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	display := fake_display_create()
	defer support.arc_release(display)
	session := settled_session(&map_)
	defer session_destroy(&session)
	set_pacer(&session, fake_display_pacer(display))
	barrier(&session)
	testing.expect(t, fake_display_scheduled(display) == 0, "the session had nothing new to draw")

	for color in ([?]string{"red", "blue"}) {
		generation := paint(&map_, color)
		fake_display_refresh_when_scheduled(display)
		barrier(&session)
		results := drain(&session)
		defer frame_results_destroy(&results)
		if testing.expectf(t, len(results) == 1, "%v", results) {
			expect_end(t, &results[0], mln_engine.Demand_Origin_Paced{}, .Rendered)
			testing.expect(t, results[0].map_update_generation >= generation)
		}
	}
}

@(test)
pacing__a_paced_session_draws_a_late_update_after_an_active_refresh :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	display := fake_display_create()
	defer support.arc_release(display)
	session := settled_session(&map_)
	defer session_destroy(&session)
	set_pacer(&session, fake_display_pacer(display))

	// First update renders at vsync 1 and arms a follow-up refresh.
	first := paint(&map_, "red")
	fake_display_refresh_when_scheduled(display)
	poll_for_paced_frame(&session, first)

	// Vsync 2 fires before the host's next update arrives (as when host UI
	// runs just after the pacer on a shared display vsync).
	fake_display_refresh_when_scheduled(display)

	// The late update spends the refresh credit immediately without needing a
	// third refresh.
	second := paint(&map_, "blue")
	poll_for_paced_frame(&session, second)
}

@(test)
pacing__a_refresh_credit_spent_before_a_later_command_ran_draws_once_it_runs :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	display := fake_display_create()
	defer support.arc_release(display)
	session := settled_session(&map_)
	defer session_destroy(&session)
	set_pacer(&session, fake_display_pacer(display))
	first := paint(&map_, "red")
	fake_display_refresh_when_scheduled(display)
	poll_for_paced_frame(&session, first)
	// An idle refresh leaves a refresh credit.
	fake_display_refresh_when_scheduled(display)

	// The runtime's thread holds between the repaint, which posts its
	// update for the session, and that update: a query, which changes
	// nothing that renders, is sent in between, so the update spends the
	// credit on a demand that waits for the query.
	repainted := start(command(&map_, mln_runtime.map_request_repaint))
	Captures :: struct {
		entered: support.Sender(struct {}), // Owned.
		parked:  support.Receiver(struct {}), // Owned.
	}
	entered, entry := support.channel_make(struct {})
	defer support.receiver_destroy(&entry)
	gate, parked := support.channel_make(struct {})
	defer support.sender_destroy(&gate)
	held := start_with_core(&map_, Captures{entered, parked}, proc(c_: ^Captures, _: ^mln_engine.Map) {
		fmt.assertf(support.sender_send(c_.entered), "unwrap: the test is gone")
		receive(c_.parked)
	}, proc(c_: ^Captures) {
		support.sender_destroy(&c_.entered)
		support.receiver_destroy(&c_.parked)
	})
	receive(entry)
	queried := start(command(&map_, mln_runtime.map_camera))
	testing.expect(t, support.sender_send(gate))
	applied, repainted_err := reply_waiter_wait(repainted)
	expect_ok(repainted_err)
	second := applied.render_update_generation
	_, held_err := reply_waiter_wait(held)
	expect_ok(held_err)
	_, queried_err := reply_waiter_wait(queried)
	expect_ok(queried_err)

	poll_for_paced_frame(&session, second)
}

@(test)
pacing__a_paced_session_goes_idle_after_unused_refreshes_without_spurious_results :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	display := fake_display_create()
	defer support.arc_release(display)
	session := settled_session(&map_)
	defer session_destroy(&session)
	set_pacer(&session, fake_display_pacer(display))

	first := paint(&map_, "red")
	fake_display_refresh_when_scheduled(display)
	poll_for_paced_frame(&session, first)

	// One idle refresh grants a refresh credit; the next expires it and stops
	// requesting refreshes.
	fake_display_refresh_when_scheduled(display)
	fake_display_refresh_when_scheduled(display)
	barrier(&session)
	testing.expect(t, fake_display_scheduled(display) == 0, "the idle pacer should stop scheduling refreshes")
	expect_origins(t, &session, {})

	// A later update once idle waits for its own refresh rather than rendering
	// off-vsync on a stale credit.
	second := paint(&map_, "blue")
	fake_display_wait_until_scheduled(display)
	expect_origins(t, &session, {})
	testing.expect(t, fake_display_refresh(display))
	poll_for_paced_frame(&session, second)
}

@(test)
pacing__a_resize_during_a_refresh_credit_renders_at_the_new_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	display := fake_display_create()
	defer support.arc_release(display)
	session := settled_session(&map_)
	defer session_destroy(&session)
	set_pacer(&session, fake_display_pacer(display))

	first := paint(&map_, "red")
	fake_display_refresh_when_scheduled(display)
	poll_for_paced_frame(&session, first)

	// An idle follow-up refresh leaves a refresh credit available.
	fake_display_refresh_when_scheduled(display)

	resized := mln_style.Size{32, 24}
	wait(command(&session.map_, mln_runtime.map_resize, mln_engine.Logical_Extent{size = resized, scale_factor = 1.0}))
	// The resize spends the credit once the resized target has landed, drawing
	// directly into the resized backing target without needing another refresh.
	Env :: struct {
		session: ^Session,
		results: [dynamic]mln_engine.Frame_Result,
	}
	env := Env {
		session = &session,
		results = make([dynamic]mln_engine.Frame_Result),
	}
	defer frame_results_destroy(&env.results)
	until(&session.frame_wakes, proc(c_: ^Env) -> bool {
			extend_with_frame_results(&c_.results, &c_.session.map_)
			return len(c_.results) != 0
		}, &env)
	if testing.expectf(t, len(env.results) == 1, "%v", env.results) {
		expect_end(t, &env.results[0], mln_engine.Demand_Origin_Paced{}, .Rendered)
		testing.expect_value(t, frame_view(&env.results[0]).extent.size, resized)
	}
	image := wait(command(&session.map_, mln_runtime.map_read_texture))
	defer mln_style.bitmap_image_destroy(&image)
	testing.expect_value(t, image.size, resized)
}

@(test)
pacing__stopping_pacing_or_demanding_a_frame_clears_refresh_credit_silently :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	display := fake_display_create()
	defer support.arc_release(display)
	pacer := fake_display_pacer(display)
	defer support.arc_release(pacer)
	session := settled_session(&map_)
	defer session_destroy(&session)
	set_pacer(&session, support.arc_clone(pacer))

	// Stopping pacing while a refresh credit is active emits no result and
	// leaves later updates unrendered.
	first := paint(&map_, "red")
	fake_display_refresh_when_scheduled(display)
	poll_for_paced_frame(&session, first)
	fake_display_refresh_when_scheduled(display)
	set_pacer(&session, nil)
	testing.expect(t, fake_display_refresh(display))
	barrier(&session)
	testing.expect_value(t, fake_display_scheduled(display), 0)
	expect_origins(t, &session, {})
	paint(&map_, "blue")
	barrier(&session)
	expect_origins(t, &session, {})

	// A host demand while a refresh credit is active clears it silently.
	set_pacer(&session, support.arc_clone(pacer))
	second := paint(&map_, "green")
	barrier(&session)
	fake_display_refresh_when_scheduled(display)
	poll_for_paced_frame(&session, second)
	fake_display_refresh_when_scheduled(display)
	demand_frame(&session, .Force, 7)
	barrier(&session)
	expect_origins(t, &session, {host(7)})
	testing.expect(t, fake_display_refresh(display))
	barrier(&session)
	testing.expect_value(t, fake_display_scheduled(display), 0)
	expect_origins(t, &session, {})

	// A barrier while a refresh credit is active clears it so a later update
	// waits for its own refresh.
	third := paint(&map_, "yellow")
	fake_display_refresh_when_scheduled(display)
	poll_for_paced_frame(&session, third)
	fake_display_refresh_when_scheduled(display)
	barrier(&session)
	expect_origins(t, &session, {})
	fourth := paint(&map_, "purple")
	barrier(&session)
	expect_origins(t, &session, {})
	fake_display_refresh_when_scheduled(display)
	poll_for_paced_frame(&session, fourth)
}

@(test)
pacing__a_new_pacer_draws_what_the_session_had_to_draw :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	display := fake_display_create()
	defer support.arc_release(display)
	session := settled_session(&map_)
	defer session_destroy(&session)
	generation := paint(&map_, "red")
	barrier(&session)
	set_pacer(&session, fake_display_pacer(display))
	testing.expect_value(t, fake_display_scheduled(display), 1)
	testing.expect(t, fake_display_refresh(display))
	poll_for_paced_frame(&session, generation)
}

@(test)
pacing__a_demand_answers_what_the_session_had_to_draw :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	display := fake_display_create()
	defer support.arc_release(display)
	session := settled_session(&map_)
	defer session_destroy(&session)
	set_pacer(&session, fake_display_pacer(display))
	paint(&map_, "red")
	fake_display_wait_until_scheduled(display)
	demand_frame(&session, .If_Changed, 5)
	barrier(&session)
	expect_origins(t, &session, {host(5)})
	// The host's demand answered the redraw, so the refresh demands nothing.
	testing.expect(t, fake_display_refresh(display))
	barrier(&session)
	expect_origins(t, &session, {})
}

@(test)
pacing__a_hosts_demand_with_token_0_is_told_apart_from_the_pacers :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	display := fake_display_create()
	defer support.arc_release(display)
	session := settled_session(&map_)
	defer session_destroy(&session)
	set_pacer(&session, fake_display_pacer(display))
	paint(&map_, "red")
	fake_display_wait_until_scheduled(display)
	demand_frame(&session, .If_Changed, 0)
	barrier(&session)
	expect_origins(t, &session, {host(0)})
	testing.expect(t, fake_display_refresh(display))
	barrier(&session)
	paint(&map_, "blue")
	fake_display_refresh_when_scheduled(display)
	barrier(&session)
	expect_origins(t, &session, {mln_engine.Demand_Origin_Paced{}})
}

@(test)
pacing__a_refresh_that_an_earlier_pacer_asked_for_demands_nothing :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	first, second := fake_display_create(), fake_display_create()
	defer support.arc_release(first)
	defer support.arc_release(second)
	first_pacer := fake_display_pacer(first)
	defer support.arc_release(first_pacer)
	session := settled_session(&map_)
	defer session_destroy(&session)
	set_pacer(&session, support.arc_clone(first_pacer))
	generation := paint(&map_, "red")
	fake_display_wait_until_scheduled(first)
	// The new pacer asks at once for what the session has to draw.
	set_pacer(&session, fake_display_pacer(second))
	testing.expect_value(t, fake_display_scheduled(second), 1)
	testing.expect(t, fake_display_refresh(first))
	barrier(&session)
	expect_origins(t, &session, {})
	testing.expect(t, fake_display_refresh(second))
	poll_for_paced_frame(&session, generation)
}

@(test)
pacing__one_pacer_serves_many_sessions_and_none_stops_one :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	stopped_map, paced_map := map_(&runtime_), map_(&runtime_)
	defer mln_runtime.map_destroy(&stopped_map)
	defer mln_runtime.map_destroy(&paced_map)
	display := fake_display_create()
	defer support.arc_release(display)
	pacer := fake_display_pacer(display)
	defer support.arc_release(pacer)
	stopped, paced := settled_session(&stopped_map), settled_session(&paced_map)
	defer session_destroy(&stopped)
	defer session_destroy(&paced)
	set_pacer(&stopped, support.arc_clone(pacer))
	set_pacer(&paced, support.arc_clone(pacer))
	stopped_generation := paint(&stopped_map, "red")
	paced_generation := paint(&paced_map, "red")
	barrier(&stopped)
	barrier(&paced)
	testing.expect_value(t, fake_display_scheduled(display), 1)
	testing.expect(t, fake_display_refresh(display))
	poll_for_paced_frame(&stopped, stopped_generation)
	poll_for_paced_frame(&paced, paced_generation)

	set_pacer(&stopped, nil)
	barrier(&stopped)
	drained := drain(&stopped)
	frame_results_destroy(&drained)
	paint(&stopped_map, "blue")
	generation := paint(&paced_map, "blue")
	// The first frames can leave a refresh scheduled, which goes out before
	// the paced session's next redraw reaches the pacer. That redraw then
	// schedules one of its own, which the test sends once it is scheduled.
	fake_display_count_schedules(display, &paced.frame_wakes)
	poll_for_paced_frame(&paced, generation, display)
	barrier(&stopped)
	expect_origins(t, &stopped, {})
}

@(test)
pacing__a_released_session_lets_go_of_its_pacer :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	display := fake_display_create()
	defer support.arc_release(display)
	session := settled_session(&map_)
	defer session_destroy(&session)
	set_pacer(&session, fake_display_pacer(display))
	testing.expect(t, !fake_display_destroyed(display))
	copy_ := mln_runtime.map_clone(&session.map_)
	defer mln_runtime.map_destroy(&copy_)
	wait(command(&session.map_, mln_runtime.map_release))
	testing.expect(t, fake_display_destroyed(display))
	expect_kind(t, mln_runtime.map_set_frame_pacer(&copy_, nil), .Invalid_State)
}

@(test)
pacing__a_session_with_a_redraw_wake_takes_no_pacer :: proc(t: ^testing.T) {
	testkit.begin(t)
	context.allocator = support.process_allocator()
	if !testkit.require_device(t, has_device()) do return
	runtime_ := support_runtime_()
	defer test_runtime_destroy(&runtime_)
	map_ := map_(&runtime_)
	defer mln_runtime.map_destroy(&map_)
	options := mln_runtime.Attach_Options {
		redraw_wake = support.arc_closure_from_proc(proc(env: rawptr) {}),
	}
	wait(command(&map_, mln_runtime.map_attach_target, offscreen(SIZE), options))
	display := fake_display_create()
	defer support.arc_release(display)
	pacer := fake_display_pacer(display)
	expect_kind(t, mln_runtime.map_set_frame_pacer(&map_, pacer), .Invalid_State)
	expect_kind(t, mln_runtime.map_set_frame_pacer(&map_, nil), .Invalid_State)
}

when mln_engine.HAS_FRAME_PACER {
	// The platform's display paces a session, where it has a pacer. On Apple's
	// platforms the test refreshes the display link in place of the display,
	// which may sleep.
	@(test)
	pacing__the_platforms_display_paces_a_session :: proc(t: ^testing.T) {
		testkit.begin(t)
		context.allocator = support.process_allocator()
		if !testkit.require_device(t, has_device()) do return
		runtime_ := support_runtime_()
		defer test_runtime_destroy(&runtime_)
		map_ := map_(&runtime_)
		defer mln_runtime.map_destroy(&map_)
		session := settled_session(&map_)
		defer session_destroy(&session)
		pacer, pacer_err := mln_engine.frame_pacer_create(mln_engine.limit_make(30))
		expect_ok(pacer_err)
		set_pacer(&session, pacer)
		// The session had nothing new to draw, so the refreshes answer the
		// paints' schedules.
		barrier(&session)
		when ODIN_OS == .Darwin {
			refreshes := mln_runtime.display_refreshes_make()
		}
		for color, i in ([?]string{"red", "blue"}) {
			generation := paint(&map_, color)
			when ODIN_OS == .Darwin {
				second := time.Duration(i + 1) * time.Second
				expect_ok(mln_runtime.display_refreshes_refresh_when_scheduled(&refreshes, second))
			}
			poll_for_paced_frame(&session, generation)
		}
	}
}
