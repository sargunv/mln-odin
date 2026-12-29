#+test
#+private file
package mln_engine

@(require) import "base:runtime" // feature: metal
import "core:fmt"
import "core:os"
import "core:strings"
@(require) import "core:sync" // feature: metal
import "core:testing"
@(require) import "core:time" // feature: metal
@(require) import mln_mtl "mln:backends/metal" // feature: metal
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

still :: proc() -> Still_Image_Id {
	return Still_Image_Id(7)
}

// The still image that ended, or 0 for none.
still_ended :: proc(failed: bool, outcome: Still_Outcome) -> Still_Image_Id {
	allocator := support.process_allocator()
	events := [?]Renderer_Event {
		Renderer_Event_Render_Frame_Finished {
			mode = .Full,
			repaint = Repaint_Idle{},
			placement_changed = false,
			still_image = still(),
			update_id = Update_Id(0),
			stats = mln_gfx.shared_rendering_stats_create({}, allocator),
			error = mln_style.error_clone(mln_style.error_failed("the device was reset"), allocator) if failed else nil,
		},
	}
	defer renderer_event_destroy(&events[0])
	disown_still(events[:], outcome)
	finished, ok := events[0].(Renderer_Event_Render_Frame_Finished)
	assert(ok)
	return finished.still_image
}

@(test)
target__attachment__tests__a_frame_ends_its_still_when_handed_over_or_failed_but_not_for_a_demand :: proc(
	t: ^testing.T,
) {
	testkit.begin(t)
	Case :: struct {
		failed:  bool,
		outcome: Still_Outcome,
		ended:   bool,
	}
	cases := [?]Case {
		{false, .Handed, true},
		{true, .Handed, true},
		{true, .Dropped, true},
		{false, .Dropped, false},
		{false, .For_Demand, false},
		{true, .For_Demand, false},
	}
	for c in cases {
		expected := still() if c.ended else 0
		actual := still_ended(c.failed, c.outcome)
		testing.expectf(
			t,
			expected == actual,
			"failed %v, %s: %v != %v",
			c.failed,
			still_outcome_debug_names[c.outcome],
			expected,
			actual,
		)
	}
}

expect_error :: proc(
	t: ^testing.T,
	err: mln_style.Error,
	kind: mln_style.Error_Kind,
	message: string,
	loc := #caller_location,
) {
	if testing.expectf(t, err != nil, "expected %q", message, loc = loc) {
		testing.expect_value(t, err.kind, kind, loc = loc)
		testing.expect_value(t, err.message, message, loc = loc)
	}
}

// Every pair of a target and a change, against the oracle's answers in
// testdata/engine-target-02/check.txt.
@(test)
port__target__attachment__check_answers_as_rust_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := testkit.package_file("testdata/engine-target-02/check.txt")
	data, read_err := os.read_entire_file(path, context.temp_allocator)
	testing.expectf(t, read_err == nil, "%s: %v", path, read_err)
	lines := strings.split_lines(strings.trim_suffix(string(data), "\n"), context.temp_allocator)

	plan := Ring_Plan {
		depth       = 3,
		producer    = .Cpu_Complete,
		consumer    = mln_gfx.SYNC_KINDS_NONE,
		export_kind = nil,
	}
	exported_plan := plan
	exported_plan.export_kind = .Io_Surface
	targets := [?]Target_Kind{Target_Kind_Offscreen{}, Target_Kind_Surface{}, plan, exported_plan}
	same := mln_gfx.Exported_Ring {
		depth = 3,
		kinds = {.Dma_Buf, .Io_Surface},
	}
	other_kind := mln_gfx.Exported_Ring {
		depth = 3,
		kinds = {.Dma_Buf},
	}
	other_depth := mln_gfx.Exported_Ring {
		depth = 2,
		kinds = {.Io_Surface},
	}
	changes := [?]Target_Change {
		Target_Change_Resize{},
		Target_Change_Surface(nil),
		Target_Change_Surface(mln_style.error_invalid_state("no area")),
		Target_Change_Borrowed{depth = 3, pixels = {4, 4}},
		Target_Change_Borrowed{depth = 2, pixels = {0, 4}},
		Target_Change_Borrowed{depth = 3, pixels = {0, 4}},
		Target_Change_Exported(nil),
		Target_Change_Exported(&same),
		Target_Change_Exported(&other_kind),
		Target_Change_Exported(&other_depth),
		Target_Change_Release{},
	}
	if !testing.expect_value(t, len(lines), len(targets) * 2 * len(changes)) {
		return
	}
	line := 0
	for target, i in targets {
		for acquired in ([?]bool{false, true}) {
			for change, j in changes {
				answer := "ok"
				if err := target_kind_check(target, change, acquired); err != nil {
					names := mln_style.error_kind_debug_names
					answer = fmt.tprintf("%s: %s", names[err.kind], err.message)
				}
				testing.expectf(
					t,
					answer == lines[line],
					"target %d, acquired %v, change %d: %q != %q",
					i,
					acquired,
					j,
					answer,
					lines[line],
				)
				line += 1
			}
		}
		plan_, is_ring := target_kind_ring(target)
		testing.expect_value(t, is_ring, i >= 2)
		testing.expect_value(t, plan_.depth, 3 if i >= 2 else 0)
		readback := target_kind_check_readback(target)
		testing.expect_value(t, readback == nil, i == 0)
	}
}

// What a target's plan refuses before it asks for a device; the plan owns what
// it refuses, which the leak check of the test covers.
@(test)
port__target__attachment__plan_refuses_a_target_without_a_device :: proc(t: ^testing.T) {
	testkit.begin(t)
	NO_SIZE :: "logical size dimensions must be positive"
	SIZE :: mln_style.Size{8, 8}
	exported :: proc(size: mln_style.Size, depth: int, kinds: mln_gfx.Export_Kinds) -> Map_Target {
		formats := make([dynamic]mln_gfx.Dma_Buf_Format)
		append(&formats, mln_gfx.Dma_Buf_Format{})
		return Map_Target_Exported {
			size = size,
			ring = mln_gfx.Exported_Ring{depth = depth, kinds = kinds, dma_buf_formats = formats},
			device = nil,
			producer_sync_kinds = mln_gfx.SYNC_KINDS_NONE,
		}
	}
	_, no_images := map_target_plan(exported({}, 0, {}))
	expect_error(t, no_images, .Invalid_Argument, "an exported ring needs at least one image")
	_, no_kinds := map_target_plan(exported({}, 1, {}))
	expect_error(t, no_kinds, .Invalid_Argument, "an exported ring needs a kind of image to share")
	_, no_size := map_target_plan(exported({}, 1, mln_gfx.Export_Kinds{.Io_Surface}))
	expect_error(t, no_size, .Invalid_Argument, NO_SIZE)
	_, no_pixels := map_target_plan(Map_Target_Offscreen{size = {0, 8}, device = nil})
	expect_error(t, no_pixels, .Invalid_Argument, NO_SIZE)

	plan, err := map_target_plan(Map_Target_Offscreen{size = SIZE, device = nil})
	defer target_plan_destroy(&plan)
	testing.expect(t, err == nil)
	testing.expect(t, target_plan_kind(&plan) == Target_Kind(Target_Kind_Offscreen{}))
	testing.expect_value(t, plan.size, SIZE)
	testing.expect(t, !target_plan_is_presenting(&plan))
	testing.expect(t, target_plan_ring(&plan) == nil)
	testing.expect(t, target_plan_borrowed_ring(&plan) == nil)
	mapped := target_plan_map_surface(plan, proc(surface: Device_Surface) -> int {return 1}, nil)
	plan = {}
	testing.expect_value(t, mapped.size, SIZE)
	leased, _ := target_plan_lease_devices(mapped)
	testing.expect(t, target_plan_kind(&leased) == Target_Kind(Target_Kind_Offscreen{}))
	target_plan_destroy(&leased)
}

@(test)
port__target__attachment__try_map_surface_keeps_an_offscreen_plan :: proc(t: ^testing.T) {
	testkit.begin(t)
	SIZE :: mln_style.Size{8, 8}
	plan, err := map_target_plan(Map_Target_Offscreen{size = SIZE, device = nil})
	testing.expect(t, err == nil)
	mapped, map_err := target_plan_try_map_surface(plan, proc(surface: Device_Surface) -> (int, mln_style.Error) {
			return 0, mln_style.error_failed("an offscreen plan has no surface")
		}, nil)
	defer target_plan_destroy(&mapped)
	testing.expect(t, map_err == nil)
	testing.expect_value(t, mapped.size, SIZE)
	testing.expect(t, target_plan_kind(&mapped) == Target_Kind(Target_Kind_Offscreen{}))
}

@(test)
port__target__attachment__physical_size :: proc(t: ^testing.T) {
	testkit.begin(t)
	scaled, err := physical_size({10, 20}, 1.5)
	testing.expect(t, err == nil)
	testing.expect_value(t, scaled, mln_style.Size{15, 30})
	_, no_size := physical_size({10, 0}, 0.0)
	expect_error(t, no_size, .Invalid_Argument, "logical size dimensions must be positive")
	_, no_scale := physical_size({10, 20}, 0.0)
	testing.expect(t, no_scale != nil && no_scale.kind == .Invalid_Argument)
	_, too_large := physical_size({4_000_000_000, 20}, 2.0)
	expect_error(t, too_large, .Invalid_Argument, "scaled extent dimensions are too large")
}

when HAS_ANY_BACKEND {
	SESSION_SIZE :: mln_style.Size{16, 8}

	// What the `reserve` of a session's frames reads: the ring, and the
	// target's generation.
	Reservation :: struct {
		ring:              Ring_State,
		target_generation: u64,
		// Whether the last frame drew.
		drew:              bool,
	}

	render :: proc(
		session: ^Target_Session,
		origin: Demand_Origin,
		mode: Demand_Mode,
		latest: ^Update,
		reservation: ^Reservation,
	) -> (
		output: Frame_Output,
		block: Frame_Block,
	) {
		return target_session_render_frame(
			session,
			origin,
			mode,
			latest,
			proc(draw: bool, reservation: ^Reservation) -> (pick: Ring_Pick, target_generation: u64) {
				reservation.drew = draw
				return ring_state_pick_slot(&reservation.ring, draw), reservation.target_generation
			},
			reservation,
			nil,
		)
	}

	// Renders one frame that draws, publishes it to the ring, and drops the rest.
	render_published :: proc(
		t: ^testing.T,
		session: ^Target_Session,
		update: ^Update,
		reservation: ^Reservation,
		loc := #caller_location,
	) {
		output, block := render(session, Demand_Origin_Paced{}, .Force, update, reservation)
		defer frame_output_destroy(&output)
		testing.expect(t, block == nil, loc = loc)
		testing.expect_value(t, output.result.disposition, Frame_Disposition.Rendered, loc)
		output.result.needs_repaint = true
		frame_output_finish_slot(&output, &reservation.ring)
		testing.expect(t, output.slot == nil, loc = loc)
	}

	// Runs `body` with a session on `target`, at a scale factor of 2, whose tiles'
	// workers are instances of their own, and an update of an empty style with a
	// red background.
	with_session :: proc(
		t: ^testing.T,
		target: Map_Target,
		body: proc(t: ^testing.T, session: ^Target_Session, update: ^Update, reservation: ^Reservation),
	) {
		status := support.arc_create(network_status_make(), network_status_destroy)
		defer support.arc_release(status)
		options := Context_Options {
			network_status = status,
		}
		context_, context_err := context_with_registry(&options, registry())
		fmt.assertf(context_err == nil, "the context")
		defer context_destroy(&context_)
		plan, plan_err := map_target_plan(target)
		fmt.assertf(plan_err == nil, "the plan")
		physical, size_err := physical_size(plan.size, 2.0)
		fmt.assertf(size_err == nil, "the size")
		reservation := Reservation {
			target_generation = 5,
		}
		ring := target_plan_ring(&plan)
		reservation.ring = ring_state_make(ring.depth if ring != nil else 0)
		defer ring_state_destroy(&reservation.ring)
		leased, lease := target_plan_lease_devices(plan)
		defer device_lease_destroy(&lease)
		local, build_err := target_plan_build(leased, physical, nil)
		fmt.assertf(build_err == nil, "the target")

		plain := context_renderer_factory(&context_, Local_Glyphs{})
		factory := renderer_factory_with_text_language(&plain, support.shared_string_create("sr"))
		renderer_factory_destroy(&plain)
		factory.tile_worker_instances = 1
		waker := support.arc_closure_from_proc(proc(env: rawptr) {})
		defer support.arc_release(waker)
		renderer_factory_install(&factory, &local, 2.0, true, waker, nil)
		session := target_session_make(local, factory, SESSION_SIZE, 2.0, nil)

		transform := transform_make(.None)
		defer transform_destroy(&transform)
		fmt.assertf(transform_resize(&transform, SESSION_SIZE) == nil, "the view")
		style_ := mln_style.shared_style_create(style_of(`{"version": 8, "sources": {}, "layers": []}`))
		parameters := update_parameters(style_, view_clone(&transform.state.view), .Continuous)
		parameters.pixel_ratio = 2.0
		parameters.clear_color = mln_style.color_rgba(1.0, 0.0, 0.0, 1.0)
		update := Update {
			generation = 1,
			parameters = support.arc_create(parameters, update_parameters_destroy),
		}
		defer update_destroy(&update)
		body(t, &session, &update, &reservation)
		test_renderer_events_destroy(target_session_tear_down(session))
	}

	// A session on an offscreen target through its frames, its demands without
	// one, a readback, a resize and the calls that return the renderer's events.
	@(test)
	port__target__session__offscreen_frames :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_device(t, unified_has_device()) do return
		target := Map_Target_Offscreen {
			size   = SESSION_SIZE,
			device = nil,
		}
		with_session(
			t,
			target,
			proc(t: ^testing.T, session: ^Target_Session, update: ^Update, reservation: ^Reservation) {
				// Without an update, a demand waits or finishes without a frame.
				_, block := render(session, u64(3), .Wait_For_Update, nil, reservation)
				testing.expect(t, block == Frame_Block(Frame_Disposition.No_Update))
				output: Frame_Output
				output, block = render(session, u64(3), .If_Changed, nil, reservation)
				testing.expect(t, block == nil && !reservation.drew)
				testing.expect_value(t, output.result.disposition, Frame_Disposition.No_Update)
				testing.expect_value(t, output.still, Still_Progress.Wait_For_Update)
				testing.expect(t, output.handoff_none && !output.entered_render)
				frame_output_destroy(&output)
				_, unread := target_session_read_pixels(session)
				expect_error(
					t,
					unread,
					.Invalid_State,
					"the map has no rendered frame since its target was attached or resized",
				)

				// The update's first frame, and no second one for it.
				output, block = render(session, u64(3), .If_Changed, update, reservation)
				testing.expect(t, block == nil && reservation.drew)
				testing.expect(t, output.entered_render && !output.handoff_none && output.slot == nil)
				testing.expect_value(t, output.result.disposition, Frame_Disposition.Rendered)
				testing.expect(t, output.result.origin == Demand_Origin(u64(3)))
				testing.expect_value(t, output.result.map_update_generation, 1)
				testing.expect_value(t, output.result.generation, 5)
				testing.expect_value(t, output.result.frame_generation, 1)
				testing.expect(t, output.result.view != nil && output.result.transform != nil)
				frame_output_destroy(&output)
				testing.expect_value(t, session.rendered_update, 1)
				image, read := target_session_read_pixels(session)
				testing.expect(t, read == nil)
				testing.expect_value(t, image.size, mln_style.Size{32, 16})
				for channel, i in image.data {
					testing.expect_value(t, channel, 255 if i % 4 == 0 || i % 4 == 3 else 0)
				}
				mln_style.bitmap_image_destroy(&image)
				output, block = render(session, u64(3), .If_Changed, update, reservation)
				testing.expect(t, block == nil && !reservation.drew)
				testing.expect_value(t, output.result.disposition, Frame_Disposition.No_Update)
				frame_output_destroy(&output)

				// A new size draws the same update again.
				outcome, resize_err := target_session_resize(session, SESSION_SIZE, 1.0, {})
				testing.expect(t, resize_err == nil && outcome == Resize_Outcome(Resize_Outcome_Resized{false}))
				outcome, resize_err = target_session_resize(session, SESSION_SIZE, 1.0, {})
				testing.expect(t, resize_err == nil && outcome == Resize_Outcome(Resize_Outcome_Unchanged{}))
				testing.expect(t, target_session_has_unrendered_change(session, 1))
				testing.expect(t, !target_session_has_unrendered_change(session, 0))
				testing.expect_value(t, local_target_renderer(&session.local).encoder.pixel_ratio, 1.0)
				_, unread = target_session_read_pixels(session)
				expect_error(
					t,
					unread,
					.Invalid_State,
					"the map has no rendered frame since its target was attached or resized",
				)

				// The still image's demand, and an update with other sources.
				style_ := mln_style.shared_style_create(style_of(`{"version": 8, "sources": {}, "layers": []}`))
				support.arc_release(update.parameters.style)
				update.parameters.style = style_
				update.parameters.still_image = still()
				update.generation = 2
				output, block = render(session, Demand_Origin_Still_Image{}, .If_Changed, update, reservation)
				testing.expect(t, block == nil)
				testing.expect_value(t, output.result.disposition, Frame_Disposition.Rendered)
				testing.expect_value(t, output.still, Still_Progress.Finished)
				completed := false
				for &event in output.events {
					if finished, ok := event.(Renderer_Event_Render_Frame_Finished); ok {
						completed = finished.still_image == still()
					}
				}
				testing.expect(t, completed)
				frame_output_destroy(&output)
				testing.expect(t, session.sources == style_.style.sources)

				geometry: Rendered_Query_Geometry = Screen_Coordinate{1, 1}
				options: Rendered_Query_Options
				features, events, query_err := target_session_query_rendered_features(session, &geometry, &options)
				testing.expect(t, query_err == nil && len(features) == 0)
				delete(features)
				test_renderer_events_destroy(events)
				test_renderer_events_destroy(target_session_receive_tiles(session))
				test_renderer_events_destroy(target_session_reduce_memory_use(session))
				test_renderer_events_destroy(target_session_clear_data(session))
				testing.expect_value(t, session.rendered_update, 0)
			},
		)
	}

	// The events that a frame queued decide how a still image's demand goes on,
	// and what a readback finds; another demand's frame is drawn either way.
	@(test)
	port__target__session__a_frames_events_decide_the_still :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_device(t, unified_has_device()) do return
		target := Map_Target_Offscreen {
			size   = SESSION_SIZE,
			device = nil,
		}
		with_session(
			t,
			target,
			proc(t: ^testing.T, session: ^Target_Session, update: ^Update, reservation: ^Reservation) {
				Case :: struct {
					name:          string,
					still_owner:   bool,
					mode:          Maybe(Render_Mode), // nil: no frame finished.
					failed:        bool,
					still_image:   Still_Image_Id,
					resource:      bool, // A resource failed before the frame finished.
					repaint:       Repaint,
					disposition:   Frame_Disposition,
					still:         Still_Progress,
					needs_repaint: bool,
					readable:      bool, // Whether the target has a frame to read.
				}
				other := Still_Image_Id(8)
				cases := [?]Case {
					{
						"no frame yet",
						true,
						nil,
						false,
						0,
						false,
						Repaint_Idle{},
						.No_Update,
						.Wait_For_Update,
						false,
						false,
					},
					{
						"complete",
						true,
						.Full,
						false,
						still(),
						false,
						Repaint_Idle{},
						.Rendered,
						.Finished,
						false,
						true,
					},
					{
						"no frame",
						true,
						nil,
						false,
						0,
						false,
						Repaint_Idle{},
						.No_Update,
						.Wait_For_Update,
						false,
						true,
					},
					{
						"partial",
						true,
						.Partial,
						false,
						still(),
						false,
						Repaint_Now{},
						.No_Update,
						.Wait_For_Update,
						false,
						false,
					},
					{"another's", true, .Full, true, other, false, Repaint_Now{}, .Rendered, .Finished, true, true},
					{"failed", true, .Full, true, still(), false, Repaint_Now{}, .No_Update, .Finished, false, false},
					{
						"a demand",
						false,
						.Partial,
						true,
						still(),
						true,
						Repaint_Now{},
						.Rendered,
						.Finished,
						true,
						true,
					},
					{
						"no resource",
						true,
						.Full,
						false,
						still(),
						true,
						Repaint_Idle{},
						.No_Update,
						.Finished,
						false,
						false,
					},
				}
				update.parameters.still_image = still()
				allocator := support.process_allocator()
				queue := event_queue_make(Renderer_Event, renderer_event_destroy)
				defer event_queue_destroy(&queue)
				for c in cases {
					if c.resource {
						error := mln_style.error_clone(mln_style.error_not_found("no tile"), allocator)
						event_queue_push(&queue, Renderer_Event_Resource_Error(error))
					}
					if mode, finished := c.mode.?; finished {
						event_queue_push(
							&queue,
							Renderer_Event_Render_Frame_Finished {
								mode = mode,
								repaint = c.repaint,
								still_image = c.still_image,
								stats = mln_gfx.shared_rendering_stats_create({}, allocator),
								error = mln_style.error_clone(mln_style.error_failed("reset"), allocator) if c.failed else nil,
							},
						)
					}
					origin: Demand_Origin = Demand_Origin_Paced{}
					if c.still_owner {
						origin = Demand_Origin_Still_Image{}
					}
					update.generation += 1
					target_generation := u64(5)
					output, block := target_session_render_frame(
						session,
						origin,
						.Force,
						update,
						proc(_: bool, generation: ^u64) -> (pick: Ring_Pick, target_generation: u64) {
							return Ring_Pick_None{}, generation^
						},
						&target_generation,
						&queue,
					)
					defer frame_output_destroy(&output)
					testing.expect(t, block == nil && output.entered_render, c.name)
					testing.expectf(
						t,
						output.result.disposition == c.disposition && output.still == c.still,
						"%s: %v, %v",
						c.name,
						output.result.disposition,
						output.still,
					)
					testing.expect(t, output.result.needs_repaint == c.needs_repaint, c.name)
					testing.expect_value(t, session.rendered_update, update.generation)
					image, err := target_session_read_pixels(session)
					mln_style.bitmap_image_destroy(&image)
					testing.expect(t, (err == nil) == c.readable, c.name)
				}
			},
		)
	}

	// What the graphics of `a_frame_that_is_not_handed_over` answer a render with.
	Fake_Render :: struct {
		handoff: mln_gfx.Handoff,
		err:     mln_style.Error, // In temp memory.
		drawn:   bool,
	}

	@(thread_local)
	fake_render: Fake_Render

	// A target that fails to hand its frame over, or that draws none, retries or
	// waits, unless the still image failed.
	@(test)
	port__target__session__a_frame_that_is_not_handed_over :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_device(t, unified_has_device()) do return
		target := Map_Target_Offscreen {
			size   = SESSION_SIZE,
			device = nil,
		}
		with_session(
			t,
			target,
			proc(t: ^testing.T, session: ^Target_Session, update: ^Update, reservation: ^Reservation) {
				Case :: struct {
					render:       Fake_Render,
					failed:       bool, // Whether a resource of the still image failed.
					finished:     bool, // Whether the renderer finished a frame.
					disposition:  Frame_Disposition,
					still:        Still_Progress,
					handoff_none: bool,
				}
				refused := mln_style.error_failed("no present")
				cases := [?]Case {
					{{err = refused, drawn = true}, false, true, .Target_Not_Ready, .Retry, false},
					{{err = refused, drawn = true}, true, true, .No_Update, .Finished, false},
					{{handoff = mln_gfx.Handoff_Dropped{}, drawn = true}, false, true, .Rendered, .Finished, false},
					{{}, false, false, .No_Update, .Wait_For_Update, true},
				}
				gfx := session.local.gfx
				own := gfx.render
				defer gfx.render = own
				gfx.render = proc(
					self: ^Gfx,
					update: ^Update_Parameters,
				) -> (
					handoff: mln_gfx.Handoff,
					err: mln_style.Error,
					drawn: bool,
				) {
					return fake_render.handoff, fake_render.err, fake_render.drawn
				}
				update.parameters.still_image = still()
				allocator := support.process_allocator()
				queue := event_queue_make(Renderer_Event, renderer_event_destroy)
				defer event_queue_destroy(&queue)
				for c, i in cases {
					fake_render = c.render
					if c.failed {
						error := mln_style.error_clone(mln_style.error_not_found("no tile"), allocator)
						event_queue_push(&queue, Renderer_Event_Resource_Error(error))
					}
					if c.finished {
						event_queue_push(
							&queue,
							Renderer_Event_Render_Frame_Finished {
								mode = .Full,
								still_image = still(),
								stats = mln_gfx.shared_rendering_stats_create({}, allocator),
							},
						)
					}
					target_generation := u64(5)
					output, block := target_session_render_frame(
						session,
						Demand_Origin_Still_Image{},
						.Force,
						update,
						proc(_: bool, generation: ^u64) -> (pick: Ring_Pick, target_generation: u64) {
							return Ring_Pick_None{}, generation^
						},
						&target_generation,
						&queue,
					)
					defer frame_output_destroy(&output)
					testing.expectf(t, block == nil && output.entered_render, "case %d", i)
					testing.expectf(
						t,
						output.result.disposition == c.disposition &&
						output.still == c.still &&
						output.handoff_none == c.handoff_none,
						"case %d: %v, %v, %v",
						i,
						output.result.disposition,
						output.still,
						output.handoff_none,
					)
				}
			},
		)
	}

	// A session on an exported ring through a release, a resize with a held
	// frame, a release of its images, a restore and a full ring.
	@(test)
	port__target__session__exported_ring_frames :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_device(t, unified_has_device()) do return
		kinds: mln_gfx.Export_Kinds
		for kind in mln_gfx.EXPORT_KIND_BY_PREFERENCE {
			kinds += {kind}
		}
		target := Map_Target_Exported {
			size = SESSION_SIZE,
			ring = mln_gfx.Exported_Ring{depth = 2, kinds = kinds, keep_depth = true},
			device = nil,
			producer_sync_kinds = mln_gfx.SYNC_KINDS_NONE,
		}
		with_session(
			t,
			target,
			proc(t: ^testing.T, session: ^Target_Session, update: ^Update, reservation: ^Reservation) {
				ring := &reservation.ring
				render_published(t, session, update, reservation)
				slot, frame, ok := ring_state_acquire_newest(ring)
				testing.expect(t, ok && slot == 0 && frame.result.needs_repaint)
				texture, has_texture := &frame.texture.?
				if testing.expect(t, has_texture) {
					testing.expect_value(t, texture.size, mln_gfx.Size{32, 16})
					testing.expect(t, texture.depth != nil)
				}
				published_frame_destroy(&frame)
				consumer := mln_gfx.Consumer_Sync {
					sync = {kind = .Cpu_Complete},
				}
				released := target_session_release_slot(session, slot, consumer)
				testing.expect(t, ring_state_finish_release(ring, slot, .Cpu_Complete, released) == nil)

				render_published(t, session, update, reservation)
				slot, frame, ok = ring_state_acquire_newest(ring)
				testing.expect(t, ok && slot == 1)
				outcome, resize_err := target_session_resize(
					session,
					SESSION_SIZE,
					1.0,
					proc(allocator: runtime.Allocator, ring: ^Ring_State) -> []int {
						return ring_state_held_slots(ring, allocator)
					},
					ring,
				)
				testing.expect(t, resize_err == nil && outcome == Resize_Outcome(Resize_Outcome_Resized{true}))
				ring_state_on_exported_resized(ring)
				target_session_discard_slot(session, slot)
				ring_state_mark_discarded(ring, slot)
				published_frame_destroy(&frame)

				_, has_sync, release_err := target_session_release_target(session)
				testing.expect(t, release_err == nil && !has_sync)
				ring_state_reset_slots(ring)
				output, block := render(session, Demand_Origin_Paced{}, .Force, update, reservation)
				testing.expect(t, block == nil && !reservation.drew)
				testing.expect_value(t, output.result.disposition, Frame_Disposition.Target_Not_Ready)
				testing.expect_value(t, output.still, Still_Progress.Wait_For_Target)
				frame_output_destroy(&output)
				_, block = render(session, Demand_Origin_Paced{}, .Wait_For_Update, nil, reservation)
				testing.expect(t, block == Frame_Block(Frame_Disposition.Target_Not_Ready))

				testing.expect(t, target_session_restore_exported(session, SESSION_SIZE, 2.0) == nil)
				for _ in 0 ..< 2 {
					render_published(t, session, update, reservation)
					_, frame, ok = ring_state_acquire_newest(ring)
					testing.expect(t, ok)
					published_frame_destroy(&frame)
				}
				_, block = render(session, Demand_Origin_Paced{}, .Force, update, reservation)
				testing.expect(t, block == Frame_Block(Frame_Block_Ring_Full{}))
			},
		)
	}
}

// Tests of map_target_2.odin and map_gestures.odin: a map's exported ring, a
// lost device, the wakers, repaints and still images of a map with a target,
// and the camera that its gestures move. Those with textures and layers of the
// host are in map_target_test.odin.
when HAS_METAL {
	SIZE :: mln_style.Size{32, 32}

	// Free it with `mln_mtl.device_destroy`.
	@(require_results)
	library_device :: proc(t: ^testing.T, loc := #caller_location) -> mln_mtl.Device {
		device, err := mln_mtl.device_with_power_preference(.Default)
		testing.expect(t, err == nil, "the library's device", loc = loc)
		return device
	}

	@(require_results)
	acquire :: proc(t: ^testing.T, map_: ^Map, loc := #caller_location) -> Acquired_Frame {
		frame, ok, err := map_acquire_frame(map_)
		unified_unwrap(t, err, "acquire", loc)
		if !ok {
			testing.fail_now(t, "a frame", loc)
		}
		return frame
	}

	expect_no_frame :: proc(t: ^testing.T, map_: ^Map, loc := #caller_location) {
		frame, ok, err := map_acquire_frame(map_)
		defer acquired_frame_destroy(&frame)
		unified_unwrap(t, err, "acquire", loc)
		testing.expect(t, !ok, "no frame", loc = loc)
	}

	@(require_results)
	sync_of :: proc(kind: mln_gfx.Sync_Kind) -> mln_gfx.Consumer_Sync {
		return {sync = {kind = kind}}
	}

	expect_released :: proc(t: ^testing.T, err: Release_Frame_Error, loc := #caller_location) {
		if err != nil {
			unified_unwrap(t, err.error, "release", loc)
		}
	}

	discard :: proc(t: ^testing.T, map_: ^Map, frame: Acquired_Frame, loc := #caller_location) {
		if err := map_discard_frame(map_, frame); err != nil {
			unified_unwrap(t, err.error, "discard", loc)
		}
	}

	// The `Frame_Result.generation` of a frame that `map_` renders.
	@(require_results)
	rendered_generation :: proc(t: ^testing.T, map_: ^Map, loc := #caller_location) -> u64 {
		frame, err := map_render(map_, .Force)
		defer frame_result_destroy(&frame)
		unified_unwrap(t, err, "render", loc)
		testing.expect_value(t, frame.disposition, Frame_Disposition.Rendered, loc)
		return frame.generation
	}

	// Renders a frame of `generation` and acquires it.
	@(require_results)
	acquire_rendered :: proc(t: ^testing.T, map_: ^Map, generation: u64, loc := #caller_location) -> Acquired_Frame {
		testing.expect_value(t, rendered_generation(t, map_, loc), generation, loc)
		return acquire(t, map_, loc)
	}

	// A frame carries the generation of its target, which each change of the
	// target counts, also one that keeps its images.
	@(test)
	port__map__target__an_exported_rings_frames_count_its_changes :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_metal(t, unified_has_device()) do return
		map_ := unified_portable_map(.Continuous, SIZE)
		defer map_destroy(&map_)
		testing.expect(t, map_set_style_json(&map_, solid_background_style("#ff0000")) == nil)
		exported := Map_Target_Exported {
			size = SIZE,
			ring = {depth = 2, kinds = {.Io_Surface}},
			device = nil,
			producer_sync_kinds = mln_gfx.SYNC_KINDS_NONE,
		}
		unified_unwrap(t, map_set_target(&map_, exported))
		testing.expect_value(t, unified_extent(&map_).size, SIZE)
		testing.expect_value(t, rendered_generation(t, &map_), 1)
		unified_unwrap(t, map_resize(&map_, Logical_Extent{size = SIZE, scale_factor = 2.0}))
		testing.expect_value(t, rendered_generation(t, &map_), 2)
		// The same pixels at another scale factor keep the ring's images and
		// its frames.
		unified_unwrap(t, map_resize(&map_, Logical_Extent{size = {64, 64}, scale_factor = 1.0}))
		frame := acquire(t, &map_)
		testing.expect_value(t, frame.result.generation, 2)
		discard(t, &map_, frame)
		testing.expect_value(t, rendered_generation(t, &map_), 3)
		// A resize drops a frame of the old size that nobody acquired, and the
		// quarantine of images that are gone.
		unified_unwrap(t, map_resize(&map_, Logical_Extent{size = {64, 32}, scale_factor = 1.0}))
		expect_no_frame(t, &map_)
		first := acquire_rendered(t, &map_, 4)
		second := acquire_rendered(t, &map_, 4)
		consumer := sync_of(.Cpu_Complete)
		expect_released(t, map_release_frame(&map_, first, consumer))
		discard(t, &map_, second)
		// A restore frees the quarantined slot and drops the frame of the other,
		// as the images are new.
		testing.expect_value(t, rendered_generation(t, &map_), 4)
		_, _, err := map_release_target(&map_)
		unified_unwrap(t, err)
		unified_unwrap(t, map_restore_exported(&map_, Logical_Extent{size = {20, 10}, scale_factor = 1.5}))
		testing.expect_value(t, unified_extent(&map_).size, mln_style.Size{20, 10})
		testing.expect_value(t, map_.scale_factor, 1.5)
		expect_no_frame(t, &map_)
		// So does one of a ring that still has its images.
		testing.expect_value(t, rendered_generation(t, &map_), 6)
		unified_unwrap(t, map_restore_exported(&map_, Logical_Extent{size = {20, 10}, scale_factor = 1.5}))
		expect_no_frame(t, &map_)
		first = acquire_rendered(t, &map_, 7)
		second = acquire_rendered(t, &map_, 7)
		testing.expect_value(t, first.slot, 0)
		testing.expect_value(t, second.slot, 1)
		discard(t, &map_, first)
		discard(t, &map_, second)
	}

	lose :: proc(device: ^mln_mtl.Device) {
		sync.guard(&device.lost.mutex)
		device.lost.message = strings.clone("the GPU is gone", device.lost.allocator)
	}

	// A lost device takes the target along, and fails a still image that waits.
	@(test)
	port__map__target__a_lost_device_detaches_and_fails_the_still :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_metal(t, unified_has_device()) do return
		for mode in ([?]Map_Mode{.Static, .Continuous}) {
			device := library_device(t)
			defer mln_mtl.device_destroy(&device)
			map_ := unified_portable_map(mode, SIZE)
			defer map_destroy(&map_)
			target := Map_Target_Offscreen {
				size   = SIZE,
				device = mln_mtl.device_clone(&device),
			}
			unified_unwrap(t, map_set_target(&map_, target))
			testing.expect(t, map_set_style_json(&map_, solid_background_style("#ff0000")) == nil)
			if mode == .Static {
				unified_unwrap(t, map_request_still_image(&map_))
			}
			lose(&device)
			frame, err := map_render(&map_, .If_Changed)
			frame_result_destroy(&frame)
			if testing.expect(t, err != nil) {
				testing.expect_value(t, err.kind, mln_style.Error_Kind.Target_Lost)
				testing.expect_value(t, err.message, "the GPU is gone")
			}
			testing.expect(t, !map_has_target(&map_))
			still_err, ended := map_take_still_image(&map_)
			testing.expect_value(t, ended, mode == .Static)
			if ended {
				unified_expect_kind(t, still_err, .Target_Lost)
			}
			unified_render(t, &map_, .Force, .Target_Not_Ready, "render detached")
		}

		// `map_render_still` returns the error, and leaves no result behind.
		device := library_device(t)
		defer mln_mtl.device_destroy(&device)
		map_ := unified_portable_map(.Static, SIZE)
		defer map_destroy(&map_)
		target := Map_Target_Offscreen {
			size   = SIZE,
			device = mln_mtl.device_clone(&device),
		}
		unified_unwrap(t, map_set_target(&map_, target))
		testing.expect(t, map_set_style_json(&map_, solid_background_style("#ff0000")) == nil)
		lose(&device)
		image, err := map_render_still(&map_)
		mln_style.bitmap_image_destroy(&image)
		unified_expect_kind(t, err, .Target_Lost)
		_, ended := map_take_still_image(&map_)
		testing.expect(t, !ended && !map_still_image_pending(&map_))
	}

	// A map whose source's tiles workers lay out calls its waker when they are
	// done, and a still image waits for them on a waker that calls the map's.
	@(test)
	port__map__target__tiles_wake_the_owner_and_a_still_image :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_metal(t, unified_has_device()) do return
		Wakes :: struct {
			using arc: support.Arc,
			sema:      sync.Sema,
			count:     int, // atomic
		}
		STYLE :: `{"version": 8, "sources": {"world": {"type": "geojson", "data": {"type": "Polygon",
			"coordinates": [[[-180, -85], [180, -85], [180, 85], [-180, 85], [-180, -85]]]}}},
			"layers": [{"id": "bg", "type": "background", "paint": {"background-color": "#000000"}},
			{"id": "land", "type": "fill", "source": "world", "paint": {"fill-color": "#0000ff"}}]}`
		wakes := support.arc_create(Wakes{})
		defer support.arc_release(wakes)
		waker_of :: proc(wakes: ^Wakes) -> ^Event_Queue_Waker {
			return support.arc_closure_create(support.arc_clone(wakes), proc(env: rawptr) {
				wakes := (^^Wakes)(env)^
				sync.atomic_add_explicit(&wakes.count, 1, .Seq_Cst)
				sync.sema_post(&wakes.sema)
			}, proc(env: ^^Wakes) {
				support.arc_release(env^)
			})
		}
		rendered_features :: proc(t: ^testing.T, map_: ^Map, geometry: Rendered_Query_Geometry) -> int {
			geometry := geometry
			features, err := map_query_rendered_features(map_, &geometry, &Rendered_Query_Options{})
			unified_unwrap(t, err)
			support.destroy_all(features[:], tile_feature_destroy)
			delete(features)
			return len(features)
		}
		source_features :: proc(t: ^testing.T, map_: ^Map) -> int {
			features, err := map_query_source_features(map_, "world", &Source_Query_Options{})
			unified_unwrap(t, err)
			support.destroy_all(features[:], tile_feature_destroy)
			delete(features)
			return len(features)
		}
		{
			map_ := unified_portable_map(.Continuous, SIZE)
			defer map_destroy(&map_)
			map_set_waker(&map_, waker_of(wakes))
			unified_unwrap(t, map_set_target(&map_, Map_Target_Offscreen{size = SIZE, device = nil}))
			testing.expect(t, map_set_style_json(&map_, STYLE) == nil)
			for source_features(t, &map_) == 0 {
				frame, err := map_render(&map_, .If_Changed)
				frame_result_destroy(&frame)
				unified_unwrap(t, err)
				for !map_has_pending_update(&map_) && source_features(t, &map_) == 0 {
					sync.sema_wait(&wakes.sema)
				}
			}
			testing.expect(t, sync.atomic_load_explicit(&wakes.count, .Seq_Cst) > 0)
		}
		{
			map_ := unified_portable_map(.Static, SIZE)
			defer map_destroy(&map_)
			waker := waker_of(wakes)
			map_set_waker(&map_, waker)
			unified_unwrap(t, map_set_target(&map_, Map_Target_Offscreen{size = SIZE, device = nil}))
			testing.expect(t, map_set_style_json(&map_, STYLE) == nil)
			sync.atomic_store_explicit(&wakes.count, 0, .Seq_Cst)
			pixels, err := map_render_still(&map_)
			defer mln_style.bitmap_image_destroy(&pixels)
			unified_unwrap(t, err, "render still")
			testing.expect_value(t, pixels.size, SIZE)
			testing.expect(t, sync.atomic_load_explicit(&wakes.count, .Seq_Cst) > 0)
			testing.expect(t, map_.waker_slot.waker == waker)
			// A box beside the view finds nothing of what covers the world.
			testing.expect_value(t, rendered_features(t, &map_, Screen_Coordinate{16, 16}), 1)
			testing.expect_value(
				t,
				rendered_features(t, &map_, Rendered_Query_Geometry_Box{{-20, -20}, {-10, -10}}),
				0,
			)
			// A map without a target has no still image.
			map_clear_target(&map_)
			_, detached := map_render_still(&map_)
			unified_expect_kind(t, detached, .Invalid_State)
			testing.expect(t, map_.waker_slot.waker == waker)
		}
	}

	// The graphics of a map whose next render reports `event` too.
	Reporting :: struct {
		own:   type_of(Gfx{}.render),
		queue: Renderer_Events, // Borrowed: the map's.
		event: Maybe(Renderer_Event), // Owned until the render reports it.
	}

	@(thread_local)
	reporting: Reporting

	// A frame needs another when what is reported while it is drawn changes the
	// map, or schedules a repaint.
	@(test)
	port__map__target__a_frames_reports_ask_for_the_next :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_metal(t, unified_has_device()) do return
		map_ := unified_portable_map(.Continuous, SIZE)
		defer map_destroy(&map_)
		unified_unwrap(t, map_set_target(&map_, Map_Target_Offscreen{size = SIZE, device = nil}))
		testing.expect(t, map_set_style_json(&map_, solid_background_style("#ff0000")) == nil)
		attached, _ := &map_.attached.?
		gfx := attached.session.local.gfx
		reporting = {
			own   = gfx.render,
			queue = map_.renderer_events,
		}
		defer gfx.render = reporting.own
		gfx.render = proc(
			self: ^Gfx,
			update: ^Update_Parameters,
		) -> (
			handoff: mln_gfx.Handoff,
			err: mln_style.Error,
			drawn: bool,
		) {
			if event, ok := reporting.event.?; ok {
				reporting.event = nil
				event_queue_push(&reporting.queue, event)
			}
			return reporting.own(self, update)
		}
		needs_repaint :: proc(t: ^testing.T, map_: ^Map, loc := #caller_location) -> bool {
			frame, err := map_render(map_, .If_Changed)
			defer frame_result_destroy(&frame)
			unified_unwrap(t, err, "", loc)
			testing.expect_value(t, frame.disposition, Frame_Disposition.Rendered, loc)
			return frame.needs_repaint
		}
		testing.expect(t, !needs_repaint(t, &map_))
		map_trigger_repaint(&map_)
		reporting.event = Renderer_Event(Renderer_Event_Invalidate{})
		testing.expect(t, needs_repaint(t, &map_))
		testing.expect(t, map_has_pending_update(&map_))
		reporting.event = Renderer_Event(
			Renderer_Event_Render_Frame_Finished {
				mode = .Full,
				repaint = Repaint_At(time.tick_add(mln_style.clock_now(nil), time.Hour)),
				stats = mln_gfx.shared_rendering_stats_create({}, support.process_allocator()),
			},
		)
		testing.expect(t, needs_repaint(t, &map_))
		testing.expect(t, map_.repaint_at != nil)
		unified_render(t, &map_, .If_Changed, .No_Update)
	}

	// The graphics of a map whose first `undrawn` renders draw nothing, as those
	// of a still image that waits for ground, and change the map instead.
	Settling :: struct {
		own:     type_of(Gfx{}.render),
		undrawn: int,
		renders: int,
	}

	@(thread_local)
	settling: Settling

	// A still image whose renderer only moved the ground draws again in the same
	// call, as often as ground may move for one still image and once more.
	@(test)
	port__map__target__a_still_image_settles_in_one_render :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_metal(t, unified_has_device()) do return
		BUDGET :: int(MAX_GROUND_MOVES_PER_STILL) + 1
		for undrawn in ([?]int{0, 1, BUDGET, BUDGET + 1}) {
			map_ := unified_portable_map(.Static, SIZE)
			defer map_destroy(&map_)
			unified_unwrap(t, map_set_target(&map_, Map_Target_Offscreen{size = SIZE, device = nil}))
			testing.expect(t, map_set_style_json(&map_, solid_background_style("#ff0000")) == nil)
			unified_unwrap(t, map_request_still_image(&map_))
			attached, _ := &map_.attached.?
			gfx := attached.session.local.gfx
			settling = {
				own     = gfx.render,
				undrawn = undrawn,
			}
			defer gfx.render = settling.own
			gfx.render = proc(
				self: ^Gfx,
				update: ^Update_Parameters,
			) -> (
				handoff: mln_gfx.Handoff,
				err: mln_style.Error,
				drawn: bool,
			) {
				settling.renders += 1
				if settling.renders > settling.undrawn {
					return settling.own(self, update)
				}
				events, buffers := &gfx_renderer(self).pending_events.?
				if buffers {
					append(events, Renderer_Event_Invalidate{})
				}
				return
			}
			settles := undrawn <= BUDGET
			unified_render(t, &map_, .If_Changed, .Rendered if settles else .No_Update)
			testing.expect_value(t, settling.renders, undrawn + 1 if settles else BUDGET + 1)
			still_err, ended := map_take_still_image(&map_)
			testing.expect(t, still_err == nil && ended == settles)
		}
	}

	// A target without pixels is not ready until a resize gives it some.
	@(test)
	port__map__target__a_target_without_pixels_is_not_ready :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_metal(t, unified_has_device()) do return
		map_ := unified_portable_map(.Continuous, SIZE)
		defer map_destroy(&map_)
		unified_unwrap(t, map_set_target(&map_, Map_Target_Offscreen{size = SIZE, device = nil}))
		testing.expect(t, map_set_style_json(&map_, solid_background_style("#ff0000")) == nil)
		unified_unwrap(t, map_resize(&map_, Logical_Extent{size = {1, 64}, scale_factor = 0.25}))
		unified_render(t, &map_, .If_Changed, .Target_Not_Ready)
		unified_unwrap(t, map_resize(&map_, Logical_Extent{size = SIZE, scale_factor = 1.0}))
		unified_render(t, &map_, .If_Changed, .Rendered)
		// One that the map already has draws nothing.
		unified_unwrap(t, map_resize(&map_, Logical_Extent{size = SIZE, scale_factor = 1.0}))
		unified_render(t, &map_, .If_Changed, .No_Update)
	}

	// A frame reports that the map needs another while its camera moves or a
	// later update waits, and a repaint that is due draws without a change.
	@(test)
	port__map__target__a_map_repaints_while_it_moves_and_when_a_repaint_is_due :: proc(t: ^testing.T) {
		testkit.begin(t)
		if !testkit.require_metal(t, unified_has_device()) do return
		map_ := unified_portable_map(.Continuous, SIZE)
		defer map_destroy(&map_)
		frame_clock := map_frame_clock(&map_)
		defer transform_frame_clock_destroy(&frame_clock)
		clock := hold_clock(&frame_clock)
		unified_unwrap(t, map_set_target(&map_, Map_Target_Offscreen{size = SIZE, device = nil}))
		testing.expect(t, map_set_style_json(&map_, solid_background_style("#ff0000")) == nil)
		expect_frame :: proc(
			t: ^testing.T,
			map_: ^Map,
			disposition: Frame_Disposition,
			needs_repaint: bool,
			loc := #caller_location,
		) {
			frame, err := map_render(map_, .If_Changed)
			defer frame_result_destroy(&frame)
			unified_unwrap(t, err, "", loc)
			testing.expect_value(t, frame.disposition, disposition, loc)
			testing.expect_value(t, frame.needs_repaint, needs_repaint, loc)
		}
		expect_frame(t, &map_, .Rendered, false)
		expect_frame(t, &map_, .No_Update, false)

		ease := Camera_Update {
			mode = .Ease,
			camera = {zoom = 3.0},
			animation = Animation_Options{duration = 100 * time.Millisecond},
		}
		map_update_camera(&map_, &ease)
		expect_frame(t, &map_, .Rendered, true)
		transform_frame_clock_hold(&frame_clock, time.tick_add(clock, 50 * time.Millisecond))
		expect_frame(t, &map_, .Rendered, true)
		zoom := map_camera(&map_).zoom
		testing.expect(t, zoom > 0.0 && zoom < 3.0)
		transform_frame_clock_hold(&frame_clock, time.tick_add(clock, 100 * time.Millisecond))
		expect_frame(t, &map_, .Rendered, false)
		testing.expect_value(t, map_camera(&map_).zoom, 3.0)
		expect_frame(t, &map_, .No_Update, false)

		// The frame that comes with a repaint that is due takes it.
		at := time.tick_add(clock, 200 * time.Millisecond)
		map_.repaint_at = at
		transform_frame_clock_hold(&frame_clock, time.tick_add(clock, 200 * time.Millisecond - 1))
		expect_frame(t, &map_, .No_Update, false)
		transform_frame_clock_hold(&frame_clock, at)
		expect_frame(t, &map_, .Rendered, false)
		testing.expect(t, map_.repaint_at == nil)
		expect_frame(t, &map_, .No_Update, false)
	}
}

// The gesture recognizer's camera of a map reads and moves the map's own.
@(test)
port__map__gestures__the_camera_is_the_maps :: proc(t: ^testing.T) {
	testkit.begin(t)
	pool_ := pool()
	ctx := context_with_pool_and_file_source(registry(), pool_, &stub_file_source_create(.Synchronous).file_source)
	defer context_destroy(&ctx)
	options := MAP_OPTIONS_DEFAULT
	options.size = {256, 128}
	options.system_fonts = false
	map_, err := context_create_map(&ctx, options)
	unified_unwrap(t, err)
	defer map_destroy(&map_)
	camera := &map_.gesture_camera
	gesture_camera_update_camera(camera, &Camera_Update{camera = {zoom = 4.0, bearing = 0.0}})
	testing.expect_value(t, map_camera(&map_).zoom, 4.0)
	to_min, to_max := gesture_camera_zoom_headroom(camera)
	testing.expect(t, to_min < 0.0 && to_min >= -4.0)
	testing.expect_value(t, to_max, 22.0 - 4.0)

	// The box of the view is where the camera is, and one of a quarter of it a
	// zoom level closer.
	before := map_camera(&map_).center
	center, zoom, ok := gesture_camera_camera_for_box(camera, {0, 0}, {256, 128})
	testing.expect(t, ok && abs(zoom - 4.0) < 1e-9)
	testing.expect(t, abs(center.lon - before.lon) < 1e-9)
	center, zoom, ok = gesture_camera_camera_for_box(camera, {128, 0}, {256, 64})
	testing.expect(t, ok && abs(zoom - 5.0) < 1e-9)
	testing.expect(t, center.lon > before.lon)
	testing.expect(t, center.lat > before.lat)

	gesture_camera_apply_camera_delta(camera, &Camera_Delta{offset = Screen_Coordinate{-10, 0}})
	testing.expect(t, map_camera(&map_).center.lon > before.lon)
	// A delta that the map rejects moves nothing.
	moved := map_camera(&map_)
	gesture_camera_apply_camera_delta(camera, &Camera_Delta{scale = -1.0})
	testing.expect(t, map_camera(&map_) == moved)
}
