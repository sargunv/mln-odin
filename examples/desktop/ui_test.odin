#+test
#+private file
package mln_examples_desktop

import "core:fmt"
import "core:math/linalg"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"
import mln_engine "mln:engine"
import mln_example_common "mln:examples/common"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"
import "vendor:microui"

// Runs a pass of the controls with `input`, and adds what they ask to `actions`.
run_input :: proc(ctx: ^Ui_Context, controls: ^Controls, shown: ^Shown, input: Raw_Input, actions: ^[dynamic]Action) {
	ui_context_begin_pass(ctx, input)
	shown_actions := controls_show(controls, ctx, shown)
	defer delete(shown_actions, context.allocator)
	append(actions, ..shown_actions[:])
	output := ui_context_end_pass(ctx)
	full_output_destroy(&output)
}

// The input of a window of 1280 by 800 points, without events.
screen_input :: proc() -> Raw_Input {
	input := raw_input_default()
	input.screen_rect = rect_from_min_size({0.0, 0.0}, {1280.0, 800.0})
	return input
}

actions_destroy :: proc(actions: ^[dynamic]Action) {
	support.destroy_all(actions[:], action_destroy)
	delete(actions^)
	actions^ = nil
}

// Free the actions with `actions_destroy`.
run_frames :: proc(ctx: ^Ui_Context, controls: ^Controls, shown: ^Shown, count: int) -> [dynamic]Action {
	actions := make([dynamic]Action)
	for _ in 0 ..< count {
		run_input(ctx, controls, shown, screen_input(), &actions)
	}
	return actions
}

run_frames_ignored :: proc(ctx: ^Ui_Context, controls: ^Controls, shown: ^Shown, count: int) {
	actions := run_frames(ctx, controls, shown, count)
	actions_destroy(&actions)
}

// Where the area `name` was laid out; without one, the test ends with `message`.
area_rect :: proc(t: ^testing.T, ctx: ^Ui_Context, name, message: string, loc := #caller_location) -> Rect {
	rect, ok := ui_context_area_rect(ctx, name)
	if !ok {
		testing.fail_now(t, message, loc)
	}
	return rect
}

@(test)
ui__tests__dock_sheet_expands_and_instruments_stay_compact_at_right_edge :: proc(t: ^testing.T) {
	testkit.begin(t)
	styles := mln_example_common.styles()
	lab_ := mln_example_common.lab_make()
	defer mln_example_common.lab_destroy(&lab_)
	lab := mln_example_common.lab_snapshot(&lab_, context.temp_allocator)
	attributions := []string{`<a href="https://openfreemap.org">OpenFreeMap</a>`}
	kinds := KIND_ALL
	shown := Shown {
		styles                 = styles,
		style                  = &styles[0],
		dark                   = false,
		style_name             = "Liberty",
		projection             = .Style,
		projection_overridable = true,
		camera                 = mln_example_common.LIVE_CAMERA_DEFAULT,
		north_direction        = f64(0.0),
		attributions           = attributions,
		backend                = kinds[0],
		backends               = kinds[:],
		network                = .Online,
		cache_disabled         = false,
		adapter                = "Test GPU",
		frame_report           = "120 fps",
		box_zoom               = nil,
		lab                    = &lab,
	}

	ctx := ui_context_create()
	defer support.arc_release(ctx)
	controls := controls_default()
	defer controls_destroy(&controls)
	testing.expect(t, controls.attribution_open, "OSM attribution must be visible initially without interaction")

	// Start collapsed (as on launch), then expand Showcases and open Tools.
	run_frames_ignored(ctx, &controls, &shown, 3)
	collapsed := area_rect(t, ctx, "dock_sheet", "dock_sheet rect")
	testing.expectf(t, rect_height(collapsed) < 80.0, "collapsed dock should be compact, got %v", collapsed)
	testing.expectf(t, rect_width(collapsed) <= SHEET_WIDTH + 8.0, "dock width overflow: %v", collapsed)

	controls.sheet_open = true
	controls.tools_open = true
	run_frames_ignored(ctx, &controls, &shown, 3)

	expanded := area_rect(t, ctx, "dock_sheet", "expanded dock_sheet rect")
	testing.expectf(
		t,
		rect_height(expanded) > 450.0,
		"expanded showcase sheet should show multiple showcases, not stall at a minimum height: %v",
		expanded,
	)
	testing.expectf(t, rect_width(expanded) <= SHEET_WIDTH + 8.0, "expanded sheet width overflow: %v", expanded)

	instruments := area_rect(t, ctx, "instruments", "instruments rect")
	testing.expectf(
		t,
		rect_width(instruments) <= TOOL_BTN + 16.0,
		"instruments column must stay compact, not stretch across the screen: %v",
		instruments,
	)
	testing.expectf(
		t,
		instruments.max.x >= 1280.0 - GUTTER - 2.0,
		"instruments column should stay anchored to the right edge: %v",
		instruments,
	)

	tools := area_rect(t, ctx, "tools_popover", "tools_popover rect")
	testing.expectf(t, rect_width(tools) <= 300.0, "tools popover width overflow: %v", tools)
	testing.expect(t, tools.max.x <= instruments.min.x, "tools popover should sit left of instruments")

	// The Camera popover replaces Tools beside the instrument column, and
	// passive repaints with fractional live values must not emit camera actions.
	controls.tools_open = false
	controls.camera_open = true
	shown.camera.pitch = 33.4
	shown.camera.bearing = 17.6
	camera_actions := run_frames(ctx, &controls, &shown, 3)
	defer actions_destroy(&camera_actions)
	testing.expect(t, len(camera_actions) == 0, "passive Camera popover repaint must not emit actions")
	shown.camera = mln_example_common.LIVE_CAMERA_DEFAULT
	camera := area_rect(t, ctx, "camera_popover", "camera_popover rect")
	testing.expectf(t, rect_width(camera) <= 300.0, "camera popover width overflow: %v", camera)
	testing.expect(t, camera.max.x <= instruments.min.x, "camera popover should sit left of instruments")
	testing.expectf(t, rect_height(camera) > 200.0, "camera popover should show its sliders: %v", camera)
	controls.camera_open = false

	// So does the Level of detail popover.
	controls.lod_open = true
	run_frames_ignored(ctx, &controls, &shown, 3)
	lod := area_rect(t, ctx, "lod_popover", "lod_popover rect")
	testing.expectf(t, rect_width(lod) <= 300.0, "level of detail popover width overflow: %v", lod)
	testing.expect(t, lod.max.x <= instruments.min.x, "level of detail popover should sit left of instruments")
	testing.expectf(
		t,
		rect_height(lod) > 120.0,
		"level of detail popover should show its sliders and switches: %v",
		lod,
	)
	controls.lod_open = false

	// Switch to Styles tab and verify it also stays tall and bounded.
	controls.tab = .Styles
	run_frames_ignored(ctx, &controls, &shown, 3)
	styles_sheet := area_rect(t, ctx, "dock_sheet", "styles dock_sheet rect")
	testing.expectf(t, rect_height(styles_sheet) > 350.0, "styles tab should show catalog styles: %v", styles_sheet)
	testing.expectf(t, rect_width(styles_sheet) <= SHEET_WIDTH + 8.0, "styles tab width overflow: %v", styles_sheet)

	// Collapse again and verify the dock shrinks back cleanly.
	controls.sheet_open = false
	run_frames_ignored(ctx, &controls, &shown, 3)
	recollapsed := area_rect(t, ctx, "dock_sheet", "recollapsed dock_sheet rect")
	testing.expectf(t, rect_height(recollapsed) < 80.0, "recollapsed dock should shrink back: %v", recollapsed)

	// Verify a short active showcase shrinks to its content rather than leaving blank scroll area.
	short_lab := lab
	short_controls := make([dynamic]mln_example_common.Control, context.temp_allocator)
	append(&short_controls, mln_example_common.control_switch("s", "Toggle", true, context.temp_allocator))
	short_lab.active = mln_example_common.Active_Probe_Snapshot {
		id          = "short",
		title       = "Short",
		description = "Just one switch.",
		icon        = "sparkles",
		owns_style  = false,
		needs_tap   = false,
		controls    = short_controls[:],
	}
	short_shown := shown
	short_shown.lab = &short_lab
	controls.tab = .Showcases
	controls.sheet_open = true
	run_frames_ignored(ctx, &controls, &short_shown, 3)
	short_sheet := area_rect(t, ctx, "dock_sheet", "short dock_sheet rect")
	testing.expectf(
		t,
		rect_height(short_sheet) < 350.0,
		"short showcase should shrink to fit its controls, not stay forced to scroll_max: %v",
		short_sheet,
	)

	// Clicking the Dock `×` button on an active showcase must emit `Action_Select_Probe{nil}`
	// rather than being swallowed by an outer header click handler.
	close_pos := [2]f32{short_sheet.max.x - 12.0 - 26.0 - 4.0 - 13.0, short_sheet.min.y + 24.0}
	emitted := make([dynamic]Action)
	defer actions_destroy(&emitted)
	for pressed in ([]bool{true, false}) {
		input := screen_input()
		append(&input.events, Event_Pointer_Moved(close_pos))
		append(
			&input.events,
			Event_Pointer_Button{pos = close_pos, button = .Primary, pressed = pressed, modifiers = {}},
		)
		run_input(ctx, &controls, &short_shown, input, &emitted)
	}
	stopped := false
	for action in emitted {
		select, is_select := action.(Action_Select_Probe)
		stopped ||= is_select && select.id == nil
	}
	testing.expect(t, stopped, "clicking the Dock close button must emit Action_Select_Probe{nil}")
}

@(test)
port__ui__colors_are_eguis :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, color32_from_rgba_unmultiplied(255, 128, 0, 0), COLOR32_TRANSPARENT)
	testing.expect_value(t, color32_from_rgba_unmultiplied(255, 128, 0, 255), Color32{255, 128, 0, 255})
	testing.expect_value(t, color32_from_rgba_unmultiplied(255, 128, 0, 128), Color32{128, 64, 0, 128})
	testing.expect_value(t, color32_from_white_alpha(18), Color32{18, 18, 18, 18})
	testing.expect_value(t, color32_from_black_alpha(14), Color32{0, 0, 0, 14})
	testing.expect_value(t, color32_gamma_multiply({255, 100, 0, 255}, 0.5), Color32{128, 50, 0, 128})

	hex, ok := color32_from_hex("#3B82f6")
	testing.expect(t, ok, "six digits are a color")
	testing.expect_value(t, hex, Color32{0x3b, 0x82, 0xf6, 255})
	short: bool
	hex, short = color32_from_hex("#0af")
	testing.expect(t, short, "three digits are a color")
	testing.expect_value(t, hex, Color32{0, 0xaa, 0xff, 255})
	testing.expect(t, testkit.maybe(color32_from_hex("3b82f6")) == nil)
	testing.expect(t, testkit.maybe(color32_from_hex("#3b82f")) == nil)
	testing.expect(t, testkit.maybe(color32_from_hex("#3b82fg")) == nil)
}

@(test)
port__ui__input_taken_and_appended_keeps_the_windows_state :: proc(t: ^testing.T) {
	testkit.begin(t)
	window := raw_input_default()
	defer raw_input_destroy(&window)
	testing.expect(t, window.focused, "a window is focused until it says otherwise")
	window.screen_rect = rect_from_min_size({0.0, 0.0}, {640.0, 480.0})
	window.pixels_per_point = 2.0
	append(&window.events, Event_Text(strings.clone("a")))

	input := raw_input_take(&window)
	defer raw_input_destroy(&input)
	testing.expect_value(t, len(window.events), 0)
	testing.expect_value(t, window.pixels_per_point, 2.0)
	testing.expect_value(t, len(input.events), 1)

	newer := raw_input_take(&window)
	newer.focused = false
	append(&newer.events, Event_Paste(strings.clone("b")))
	raw_input_append(&input, newer)
	testing.expect_value(t, input.screen_rect, rect_from_min_size({0.0, 0.0}, {640.0, 480.0}))
	testing.expect_value(t, input.pixels_per_point, 2.0)
	testing.expect(t, !input.focused, "the newer input's focus counts")
	if testing.expect_value(t, len(input.events), 2) {
		testing.expect_value(t, input.events[0].(Event_Text) or_else "", "a")
		testing.expect_value(t, input.events[1].(Event_Paste) or_else "", "b")
	}

	copy_ := raw_input_clone(&input)
	defer raw_input_destroy(&copy_)
	raw_input_clear_events(&input)
	testing.expect_value(t, len(input.events), 0)
	testing.expect_value(t, len(copy_.events), 2)
}

// A pass that places a widget of 50 by 20 points in an area at (10, 10), and
// what the pointer did to it. The caller destroys the output.
click_target_pass :: proc(ctx: ^Ui_Context, input: Raw_Input) -> (output: Full_Output, response: Response) {
	ui_context_begin_pass(ctx, input)
	{
		ui := area_begin(ctx, area_anchored(ctx, "target", .Left_Top, {10.0, 10.0}, .Foreground))
		defer area_end(ui)
		_, response = ui_allocate_exact_size(ui, {50.0, 20.0}, .Click)
	}
	output = ui_context_end_pass(ctx)
	return output, response
}

@(test)
port__ui__a_click_reaches_the_area_that_the_last_pass_laid_out :: proc(t: ^testing.T) {
	testkit.begin(t)
	ctx := ui_context_create()
	defer support.arc_release(ctx)
	testing.expect(t, !over_controls(ctx, 20.0, 20.0), "nothing is laid out yet")
	for _ in 0 ..< 2 {
		output, response := click_target_pass(ctx, screen_input())
		defer full_output_destroy(&output)
		testing.expect(t, !response.hovered, "the pointer is not in the window")
	}
	testing.expect(t, over_controls(ctx, 20.0, 20.0))
	testing.expect(t, !over_controls(ctx, 500.0, 500.0))
	testing.expect(t, !ui_context_wants_keyboard_input(ctx), "no text field has the keyboard")

	pos := [2]f32{20.0, 20.0}
	for pressed in ([]bool{true, false}) {
		input := screen_input()
		append(&input.events, Event_Pointer_Moved(pos))
		append(&input.events, Event_Pointer_Button{pos = pos, button = .Primary, pressed = pressed})
		output, response := click_target_pass(ctx, input)
		defer full_output_destroy(&output)
		testing.expect(t, response.hovered)
		testing.expect_value(t, response.clicked, !pressed)
	}
}

@(test)
port__ui__only_a_short_press_in_one_place_is_a_click :: proc(t: ^testing.T) {
	testkit.begin(t)
	ctx := ui_context_create()
	defer support.arc_release(ctx)
	time_: f64
	pass :: proc(ctx: ^Ui_Context, time_: ^f64, seconds: f64, events: ..Event) -> Response {
		time_^ += seconds
		input := screen_input()
		input.time = time_^
		append(&input.events, ..events)
		output, response := click_target_pass(ctx, input)
		full_output_destroy(&output)
		return response
	}
	HERE :: [2]f32{20.0, 20.0}
	down, up := click_events(HERE)
	for _ in 0 ..< 2 {
		pass(ctx, &time_, 0.1)
	}

	response := pass(ctx, &time_, 0.1, down, up)
	testing.expect(t, response.clicked, "in one pass")
	response = pass(ctx, &time_, 0.1)
	testing.expect(t, !response.clicked, "once only")

	pass(ctx, &time_, 0.1, down)
	response = pass(ctx, &time_, 0.75, up)
	testing.expect(t, response.clicked, "within 0.8 seconds")
	pass(ctx, &time_, 0.1, down)
	response = pass(ctx, &time_, 0.85, up)
	testing.expect(t, !response.clicked, "after more than that")
	testing.expect(t, response.hovered)

	pass(ctx, &time_, 0.1, down)
	pass(ctx, &time_, 0.1, Event_Pointer_Moved(HERE + {5.0, 3.0}))
	response = pass(ctx, &time_, 0.1, up)
	testing.expect(t, response.clicked, "it moved less than 6 points")
	pass(ctx, &time_, 0.1, down)
	pass(ctx, &time_, 0.1, Event_Pointer_Moved(HERE + {6.5, 0.0}))
	response = pass(ctx, &time_, 0.1, up)
	testing.expect(t, !response.clicked, "it moved farther, and back")
	response = pass(ctx, &time_, 0.1, down, Event_Pointer_Moved(HERE + {7.0, 0.0}), up)
	testing.expect(t, !response.clicked, "also in one pass")

	elsewhere, _ := click_events({300.0, 300.0})
	pass(ctx, &time_, 0.1, elsewhere)
	response = pass(ctx, &time_, 0.1, Event_Pointer_Moved(HERE))
	testing.expect(t, response.hovered, "the button is down on nothing")
	response = pass(ctx, &time_, 0.1, up)
	testing.expect(t, !response.clicked, "it went down elsewhere")
	response = pass(ctx, &time_, 0.1, down, up)
	testing.expect(t, response.clicked, "nothing is left of that")
	response = pass(ctx, &time_, 0.1, Event_Pointer_Gone{})
	testing.expect(t, !response.hovered, "the pointer left the window")
}

@(test)
port__ui__shapes_are_equal_when_all_they_have_is :: proc(t: ^testing.T) {
	testkit.begin(t)
	A :: Stroke{1.0, {1, 2, 3, 4}}
	B :: Stroke{2.0, {1, 2, 3, 4}}
	C :: Color32{9, 9, 9, 9}
	R :: Rect{{1.0, 2.0}, {3.0, 4.0}}
	Q :: Rect{{1.0, 2.0}, {3.0, 5.0}}
	points := [?][2]f32{{1.0, 2.0}, {3.0, 4.0}}
	moved := [?][2]f32{{1.0, 2.0}, {3.0, 5.0}}
	different := []Shape {
		Shape_Noop{},
		Shape_Rect{R, 1.0, C, A, .Inside, 0.0},
		Shape_Rect{Q, 1.0, C, A, .Inside, 0.0},
		Shape_Rect{R, 2.0, C, A, .Inside, 0.0},
		Shape_Rect{R, 1.0, {}, A, .Inside, 0.0},
		Shape_Rect{R, 1.0, C, B, .Inside, 0.0},
		Shape_Rect{R, 1.0, C, A, .Middle, 0.0},
		Shape_Rect{R, 1.0, C, A, .Inside, 3.0},
		Shape_Circle{points[0], 1.0, C, A},
		Shape_Circle{points[1], 1.0, C, A},
		Shape_Circle{points[0], 2.0, C, A},
		Shape_Circle{points[0], 1.0, {}, A},
		Shape_Circle{points[0], 1.0, C, B},
		Shape_Line_Segment{points, A},
		Shape_Line_Segment{moved, A},
		Shape_Line_Segment{points, B},
		Shape_Path{list_of(..points[:]), true, C, A},
		Shape_Path{list_of(..moved[:]), true, C, A},
		Shape_Path{list_of(..points[:1]), true, C, A},
		Shape_Path{list_of(..points[:]), false, C, A},
		Shape_Path{list_of(..points[:]), true, {}, A},
		Shape_Path{list_of(..points[:]), true, C, B},
		Shape_Text{list_of(Glyph{R, {1, 2, 3, 4}}), C},
		Shape_Text{list_of(Glyph{Q, {1, 2, 3, 4}}), C},
		Shape_Text{list_of(Glyph{R, {1, 2, 3, 5}}), C},
		Shape_Text{list_of(Glyph{R, {1, 2, 3, 4}}, Glyph{}), C},
		Shape_Text{list_of(Glyph{R, {1, 2, 3, 4}}), {}},
	}
	for a, i in different {
		one := []Clipped_Shape{{{0, 0, 9, 9}, a}}
		copy_ := clipped_shapes_clone(one)
		defer clipped_shapes_destroy(&copy_)
		testing.expectf(t, clipped_shapes_equal(one, copy_[:]), "a copy of %d", i)
		for b, j in different {
			other := []Clipped_Shape{{{0, 0, 9, 9}, b}}
			testing.expectf(t, clipped_shapes_equal(one, other) == (i == j), "%d and %d", i, j)
		}
		testing.expect(t, !clipped_shapes_equal(one, {{{0, 0, 9, 8}, a}}), "another clip")
		testing.expect(t, !clipped_shapes_equal(one, {}), "another length")
	}
}

@(test)
port__widgets__attributions_split_into_links_and_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	pieces := parse_attribution_pieces(
		`&copy; <a href="https://openfreemap.org">Open<b>FreeMap</b></a> and <a href='javascript:0'>more</a> &amp; data`,
		context.temp_allocator,
	)
	expected := []Attribution_Piece {
		{"\u00a9 ", nil},
		{"OpenFreeMap", "https://openfreemap.org"},
		{" and ", nil},
		{"more", nil}, // Its link is neither HTTP nor HTTPS.
		{" & data", nil},
	}
	if testing.expect_value(t, len(pieces), len(expected)) {
		for piece, i in pieces {
			testing.expect_value(t, piece.text, expected[i].text)
			testing.expect_value(t, piece.url, expected[i].url)
		}
	}
}

// Presses and lets go of the primary button at `pos`: the events of the passes
// of a click.
click_events :: proc(pos: [2]f32) -> (down, up: Event) {
	return Event_Pointer_Button {
		pos = pos,
		button = .Primary,
		pressed = true,
	}, Event_Pointer_Button{pos = pos, button = .Primary}
}

// Puts a slider or a text field in an area at (10, 10), as egui's own answers
// below come from.
Widget_Pass :: struct {
	value:           f64,
	low, high, step: f64,
	text:            ^[dynamic]u8,
	response:        Response,
}

// Runs a pass with `events`, whose texts are constants. Returns what the pass
// asks of the window, in temp memory.
widget_pass :: proc(ctx: ^Ui_Context, pass: ^Widget_Pass, scale: f32, events: ..Event) -> []Output_Command {
	input := screen_input()
	input.pixels_per_point = scale
	for event in events {
		#partial switch e in event {
		case Event_Text:
			append(&input.events, Event_Text(strings.clone(string(e))))
		case Event_Paste:
			append(&input.events, Event_Paste(strings.clone(string(e))))
		case:
			append(&input.events, event)
		}
	}
	ui_context_begin_pass(ctx, input, context.temp_allocator)
	{
		ui := area_begin(ctx, area_anchored(ctx, "target", .Left_Top, {10.0, 10.0}, .Foreground))
		defer area_end(ui)
		if pass.text != nil {
			pass.response = ui_text_edit_singleline(ui, pass.text, "Hint", 200.0, {8.0, 6.0})
		} else {
			ui.spacing.slider_width = 212.0
			pass.response = ui_slider(ui, &pass.value, pass.low, pass.high, pass.step)
		}
	}
	output := ui_context_end_pass(ctx)
	return output.platform_output.commands[:]
}

@(test)
port__widgets__a_link_is_what_its_tag_says :: proc(t: ^testing.T) {
	testkit.begin(t)
	link_of :: proc(html: string) -> string {
		pieces := parse_attribution_pieces(html, context.temp_allocator)
		text := strings.builder_make(context.temp_allocator)
		for piece in pieces {
			fmt.sbprintf(&text, "[%s](%s)", piece.text, piece.url.? or_else "-")
		}
		return strings.to_string(text)
	}
	// Quotes are optional, and a space ends an address without them.
	testing.expect_value(t, link_of(`<a href=http://a.example/x target=y>A</a>`), "[A](http://a.example/x)")
	testing.expect_value(t, link_of(`<a href=http://a.example/x>A</a>`), "[A](http://a.example/x)")
	testing.expect_value(t, link_of(`<a target=y href="http://a.example/x y">A</a>`), "[A](http://a.example/x y)")
	// Those without an address are text.
	testing.expect_value(t, link_of(`<a name="b">A</a>`), "[A](-)")
	testing.expect_value(t, link_of(`<a href=>A</a>`), "[A](-)")
	testing.expect_value(t, link_of(`<a href="http://a.example>A</a>`), "[A](-)")
	testing.expect_value(t, link_of(`<a href="">A</a>`), "[A](-)")
	// Without its end, a tag and all after it are text again.
	testing.expect_value(t, link_of(`B <a href="http://a.example">C`), "[B ](-)[C](-)")
	testing.expect_value(t, link_of(`B <a href="http://a.example"`), "[B ](-)")
	testing.expect_value(t, link_of(`<a href="http://a.example"> </a>`), "")
}

@(test)
port__ui__a_slider_follows_the_pointer_as_eguis_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	// egui 0.37.0's answers to a drag from (16, 20) through these places, each
	// a pass, with `slider_width` 212 and `SliderClamping::Edits`.
	XS :: [18]f32{16, 15, 17, 23.5, 40, 61.25, 77, 93, 116, 117, 139.5, 150, 171, 190, 200.5, 215, 216, 300}
	Case :: struct {
		low, high, step, start: f64,
		scale:                  f32,
		values:                 [18]f64,
	}
	cases := []Case {
		{0, 60, 1, 33.4, 1, {0, 0, 0, 2, 7, 14, 19, 23, 30, 30, 37, 40, 47, 52, 56, 60, 60, 60}},
		{
			-180,
			180,
			0.1,
			17.6,
			2,
			{-180, -180, -178, -166, -136, -98, -70, -41, 0, 1, 42, 61, 99, 133, 152, 178, 180, 180},
		},
		{0.25, 8, 0, 1, 1, {0.25, 0.25, 0.3, 0.55, 1.2, 2, 2.6, 3.2, 4.1, 4.2, 5, 5.45, 6.25, 7, 7.4, 8, 8, 8}},
		{
			0,
			1,
			0.05,
			0.5,
			2,
			{
				0,
				0,
				0,
				0.05,
				0.1,
				0.25,
				0.30000000000000004,
				0.4,
				0.5,
				0.5,
				0.6000000000000001,
				0.65,
				0.8,
				0.8500000000000001,
				0.9500000000000001,
				1,
				1,
				1,
			},
		},
		{3, 3, 1, 3, 1, {0 ..< 18 = 3}},
	}
	for &c in cases {
		ctx := ui_context_create()
		defer support.arc_release(ctx)
		pass := Widget_Pass {
			value = c.start,
			low   = c.low,
			high  = c.high,
			step  = c.step,
		}
		widget_pass(ctx, &pass, c.scale)
		widget_pass(ctx, &pass, c.scale, Event_Pointer_Moved({100.0, 20.0}))
		testing.expect_value(t, pass.response.rect, Rect{{10.0, 10.0}, {222.0, 30.0}})
		testing.expect_value(t, pass.value, c.start) // The pointer is only over it.
		for x, i in XS {
			before := pass.value
			if i == 0 {
				down, _ := click_events({x, 20.0})
				widget_pass(ctx, &pass, c.scale, Event_Pointer_Moved({x, 20.0}), down)
			} else {
				widget_pass(ctx, &pass, c.scale, Event_Pointer_Moved({x, 20.0}))
			}
			testing.expectf(t, pass.value == c.values[i], "at %v: %v, not %v", x, pass.value, c.values[i])
			testing.expect_value(t, pass.response.changed, pass.value != before)
		}
		_, up := click_events({300.0, 20.0})
		widget_pass(ctx, &pass, c.scale, up)
		testing.expect_value(t, pass.value, c.high)
		widget_pass(ctx, &pass, c.scale, Event_Pointer_Moved({40.0, 20.0}))
		testing.expect_value(t, pass.value, c.high)
		testing.expect(t, !pass.response.changed)

		// A click within a pass moves nothing.
		down, _ := click_events({40.0, 20.0})
		_, up = click_events({40.0, 20.0})
		widget_pass(ctx, &pass, c.scale, down, up)
		testing.expect_value(t, pass.value, c.high)
		widget_pass(ctx, &pass, c.scale)
		testing.expect_value(t, pass.value, c.high)
		widget_pass(ctx, &pass, c.scale, down)
		_, up = click_events({116.0, 20.0})
		widget_pass(ctx, &pass, c.scale, Event_Pointer_Moved({116.0, 20.0}), up)
		testing.expect_value(t, pass.value, c.values[8])
		testing.expect_value(t, pass.response.changed, c.values[8] != c.values[4])
	}
}

@(test)
port__ui__a_text_field_edits_as_eguis_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	ctx := ui_context_create()
	defer support.arc_release(ctx)
	buffer := make([dynamic]u8)
	defer delete(buffer)
	append(&buffer, "río lab")
	pass := Widget_Pass {
		text = &buffer,
	}
	key :: proc(key: Key, modifiers := Modifiers{}) -> Event {
		return Event_Key{key = key, pressed = true, modifiers = modifiers}
	}
	COMMAND :: Modifiers{.Command}
	at_end := [2]f32{200.0, 22.0}
	down, up := click_events(at_end)

	// The answers of egui 0.37.0 on macOS.
	Step :: struct {
		events:  []Event,
		text:    string,
		focused: bool,
		copied:  string, // Empty for nothing.
	}
	steps := []Step {
		{{}, "río lab", false, ""},
		{{Event_Text("x")}, "río lab", false, ""},
		{{Event_Pointer_Moved(at_end), down, up}, "río lab", true, ""},
		{{Event_Text("a"), Event_Text("é"), key(.Arrow_Left), Event_Text("b")}, "río lababé", true, ""},
		{{key(.Backspace)}, "río labaé", true, ""},
		{{key(.Delete)}, "río laba", true, ""},
		{{key(.Arrow_Left, {.Alt}), Event_Text("|")}, "río |laba", true, ""},
		{{key(.Arrow_Left, {.Shift, .Command}), Event_Copy{}}, "río |laba", true, "río |"},
		{{Event_Cut{}}, "laba", true, "río |"},
		{{key(.End), Event_Paste("1\n2")}, "laba1 2", true, ""},
		{{key(.Arrow_Left), key(.Backspace, COMMAND)}, "2", true, ""},
		{{key(.A, COMMAND), Event_Text("new words")}, "new words", true, ""},
		{{key(.Backspace, {.Alt})}, "new ", true, ""},
		{{key(.Home), Event_Text("> ")}, "> new ", true, ""},
		{{key(.Arrow_Right, {.Alt, .Shift}), key(.Backspace)}, ">  ", true, ""},
		{{Event_Copy{}}, ">  ", true, ""},
		{{key(.Escape), Event_Text("lost")}, ">  ", false, ""},
		{{Event_Text("lost")}, ">  ", false, ""},
	}
	for step, i in steps {
		before := strings.clone(string(buffer[:]), context.temp_allocator)
		commands := widget_pass(ctx, &pass, 1.0, ..step.events)
		testing.expectf(t, string(buffer[:]) == step.text, "step %d: %q, not %q", i, string(buffer[:]), step.text)
		testing.expectf(t, ui_context_wants_keyboard_input(ctx) == step.focused, "step %d: the keyboard", i)
		testing.expectf(t, pass.response.changed == (before != step.text), "step %d: the change", i)
		copied: string
		for command in commands {
			copied = string(command.(Output_Command_Copy_Text) or_else "")
		}
		testing.expectf(t, copied == step.copied, "step %d: copied %q, not %q", i, copied, step.copied)
	}
}

// Two boxes in a row, two sliders below, then a text field.
Keyboard_Pass :: struct {
	values:  [2]f64,
	text:    ^[dynamic]u8,
	clicked: string,
	ids:     [5]microui.Id,
}

KEYBOARD_NAMES :: [5]string{"A", "B", "step", "free", "text"}

keyboard_pass :: proc(ctx: ^Ui_Context, pass: ^Keyboard_Pass, events: []Event) {
	input := screen_input()
	for event in events {
		if text, ok := event.(Event_Text); ok {
			append(&input.events, Event_Text(strings.clone(string(text))))
		} else {
			append(&input.events, event)
		}
	}
	pass.clicked = ""
	ui_context_begin_pass(ctx, input, context.temp_allocator)
	{
		ui := area_begin(ctx, area_anchored(ctx, "target", .Left_Top, {10.0, 10.0}, .Foreground))
		defer area_end(ui)
		{
			row := ui_horizontal(ui)
			for name, i in ([2]string{"A", "B"}) {
				_, response := ui_allocate_exact_size(row, {80.0, 36.0}, .Click)
				pass.ids[i] = response.id
				if response.clicked {
					pass.clicked = name
				}
			}
		}
		ui.spacing.slider_width = 212.0
		pass.ids[2] = ui_slider(ui, &pass.values[0], 0.0, 60.0, 1.0).id
		pass.ids[3] = ui_slider(ui, &pass.values[1], 0.25, 8.0, 0.0).id
		response := ui_text_edit_singleline(ui, pass.text, "", 200.0, {8.0, 6.0})
		pass.ids[4] = response.id
		if response.clicked {
			pass.clicked = "text"
		}
	}
	_ = ui_context_end_pass(ctx)
}

// The answers are egui 0.37.0's, by the program `widgets` that
// testdata/README.md names.
@(test)
port__ui__the_keyboard_works_the_widgets_as_eguis_do :: proc(t: ^testing.T) {
	testkit.begin(t)
	key :: proc(key: Key, modifiers := Modifiers{}) -> Event {
		return Event_Key{key = key, pressed = true, modifiers = modifiers}
	}
	Step :: struct {
		events:  []Event,
		focused: string,
		clicked: string,
		values:  [2]f64,
		text:    string,
	}
	elsewhere_down, elsewhere_up := click_events({400.0, 400.0})
	a_down, a_up := click_events({20.0, 20.0})
	right, left, tab, back := key(.Arrow_Right), key(.Arrow_Left), key(.Tab), key(.Tab, {.Shift})
	steps := []Step {
		{{}, "", "", {30.0, 1.0}, ""},
		{{}, "", "", {30.0, 1.0}, ""},
		{{right}, "", "", {30.0, 1.0}, ""},
		{{tab}, "A", "", {30.0, 1.0}, ""},
		{{key(.Space), Event_Text(" ")}, "A", "A", {30.0, 1.0}, ""},
		{{right}, "B", "", {30.0, 1.0}, ""},
		{{key(.Enter)}, "B", "B", {30.0, 1.0}, ""},
		{{key(.Arrow_Down)}, "step", "", {30.0, 1.0}, ""},
		{{right, right}, "step", "", {32.0, 1.0}, ""},
		{{left, key(.Space)}, "step", "", {31.0, 1.0}, ""},
		{{key(.Arrow_Down)}, "free", "", {31.0, 1.0}, ""},
		{{right}, "free", "", {31.0, 1.05}, ""},
		{{right, right, right}, "free", "", {31.0, 1.15}, ""},
		{{left}, "free", "", {31.0, 1.1}, ""},
		{{tab}, "text", "", {31.0, 1.1}, ""},
		{{Event_Text("ab"), left, Event_Text("c")}, "text", "", {31.0, 1.1}, "acb"},
		{{key(.Arrow_Up), Event_Text("d"), key(.Arrow_Down), Event_Text("e")}, "text", "", {31.0, 1.1}, "dacbe"},
		{{back}, "text", "", {31.0, 1.1}, "dacbe"},
		{{}, "free", "", {31.0, 1.1}, "dacbe"},
		{{key(.Arrow_Up)}, "step", "", {31.0, 1.1}, "dacbe"},
		{{key(.Arrow_Up)}, "A", "", {31.0, 1.1}, "dacbe"},
		{{tab}, "B", "", {31.0, 1.1}, "dacbe"},
		{{tab}, "step", "", {31.0, 1.1}, "dacbe"},
		{{tab}, "free", "", {31.0, 1.1}, "dacbe"},
		{{tab}, "text", "", {31.0, 1.1}, "dacbe"},
		{{}, "text", "", {31.0, 1.1}, "dacbe"},
		{{tab}, "", "", {31.0, 1.1}, "dacbe"},
		{{}, "A", "", {31.0, 1.1}, "dacbe"},
		{{key(.Escape), key(.Space)}, "", "", {31.0, 1.1}, "dacbe"},
		{{back}, "text", "", {31.0, 1.1}, "dacbe"},
		{{}, "text", "", {31.0, 1.1}, "dacbe"},
		{{back}, "text", "", {31.0, 1.1}, "dacbe"},
		{{}, "free", "", {31.0, 1.1}, "dacbe"},
		// A press elsewhere can be a drag of the map; a click takes it.
		{{Event_Pointer_Moved({400.0, 400.0}), elsewhere_down}, "free", "", {31.0, 1.1}, "dacbe"},
		{{elsewhere_up}, "", "", {31.0, 1.1}, "dacbe"},
		{{Event_Pointer_Moved({20.0, 20.0}), a_down}, "", "", {31.0, 1.1}, "dacbe"},
		{{a_up}, "", "A", {31.0, 1.1}, "dacbe"},
	}
	ctx := ui_context_create()
	defer support.arc_release(ctx)
	buffer := make([dynamic]u8)
	defer delete(buffer)
	pass := Keyboard_Pass {
		values = {30.0, 1.0},
		text   = &buffer,
	}
	for step, i in steps {
		keyboard_pass(ctx, &pass, step.events)
		focused := "" if ctx.focus.id == 0 else "another"
		for name, n in KEYBOARD_NAMES {
			if ctx.focus.id == pass.ids[n] {
				focused = name
			}
		}
		testing.expectf(t, focused == step.focused, "step %d: %q has it, not %q", i, focused, step.focused)
		wants := ui_context_wants_keyboard_input(ctx)
		testing.expectf(t, wants == (step.focused != ""), "step %d: wants it: %t", i, wants)
		testing.expectf(t, pass.clicked == step.clicked, "step %d: clicked %q", i, pass.clicked)
		testing.expectf(t, pass.values == step.values, "step %d: %v, not %v", i, pass.values, step.values)
		testing.expectf(t, string(buffer[:]) == step.text, "step %d: %q, not %q", i, string(buffer[:]), step.text)
	}
}

// The answers are egui 0.37.0's, by the program `widgets` that
// testdata/README.md names, but for how soon it wants the next pass while
// there is input.
@(test)
port__ui__clicks_in_a_row_select_a_word_and_a_line_as_eguis_do :: proc(t: ^testing.T) {
	testkit.begin(t)
	Step :: struct {
		after:  f64,
		x:      Maybe(f32),
		// Whether the button goes down, or up; nil when it stays.
		button: Maybe(bool),
		// What a copy of the selection gives, or nil without one.
		copied: Maybe(string),
	}
	ALL :: "alpha beta gamma"
	steps := []Step {
		{1.0, nil, nil, nil},
		{1.0, nil, nil, nil},
		{1.0, 30.0, true, nil},
		{0.05, 30.0, false, nil},
		{0.01, nil, nil, ""},
		{0.1, 30.0, true, nil},
		{0.01, nil, nil, "alpha"},
		{0.05, 30.0, false, nil},
		{0.01, nil, nil, "alpha"},
		{0.05, 30.0, true, nil},
		{0.01, nil, nil, ALL},
		{0.05, 30.0, false, nil},
		{0.01, nil, nil, ALL},
		{1.0, 30.0, true, nil},
		{0.05, 30.0, false, nil},
		{0.1, 30.0, true, nil},
		// A drag from the word adds the ones it reaches.
		{0.1, 205.0, nil, nil},
		{0.01, nil, nil, ALL},
		{0.1, 12.0, nil, nil},
		{0.01, nil, nil, "alpha"},
		{0.1, 12.0, false, nil},
		// Too late for a double click.
		{0.4, 30.0, true, nil},
		{0.05, 30.0, false, nil},
		{0.4, 30.0, true, nil},
		{0.05, 30.0, false, nil},
		{0.01, nil, nil, ""},
	}
	ctx := ui_context_create()
	defer support.arc_release(ctx)
	buffer := make([dynamic]u8)
	defer delete(buffer)
	append(&buffer, ALL)
	time_ := 0.0
	run :: proc(ctx: ^Ui_Context, buffer: ^[dynamic]u8, time_: f64, events: ..Event) -> Full_Output {
		input := screen_input()
		input.time = time_
		for event in events {
			if text, ok := event.(Event_Text); ok {
				append(&input.events, Event_Text(strings.clone(string(text))))
			} else {
				append(&input.events, event)
			}
		}
		ui_context_begin_pass(ctx, input, context.temp_allocator)
		{
			ui := area_begin(ctx, area_anchored(ctx, "target", .Left_Top, {10.0, 10.0}, .Foreground))
			defer area_end(ui)
			_ = ui_text_edit_singleline(ui, buffer, "Hint", 200.0, {8.0, 6.0})
		}
		return ui_context_end_pass(ctx)
	}
	for step, i in steps {
		time_ += step.after
		events := make([dynamic]Event, context.temp_allocator)
		x, moves := step.x.?
		if moves {
			append(&events, Event_Pointer_Moved({x, 22.0}))
		}
		if pressed, changes := step.button.?; changes {
			append(&events, Event_Pointer_Button{pos = {x, 22.0}, button = .Primary, pressed = pressed})
		}
		expected, copies := step.copied.?
		if copies {
			append(&events, Event_Copy{})
		}
		output := run(ctx, &buffer, time_, ..events[:])
		copied := ""
		for command in output.platform_output.commands {
			copied = string(command.(Output_Command_Copy_Text) or_else "")
		}
		testing.expectf(t, copied == expected, "step %d: copied %q, not %q", i, copied, expected)
	}

	// Its cursor blinks from the last change, half a second each: whether it
	// shows, and for how long, while the window has the keyboard.
	cursor_shows :: proc(output: Full_Output) -> bool {
		for clipped in output.shapes {
			if rect, ok := clipped.shape.(Shape_Rect); ok && rect_width(rect.rect) == 2.0 {
				return true
			}
		}
		return false
	}
	Blink :: struct {
		after: f64,
		shows: bool,
		again: f64,
	}
	click := time_ - 0.01
	for blink in ([]Blink{{click + 0.41, true, 0.09}, {click + 0.51, false, 0.49}, {click + 0.91, false, 0.09}, {click + 1.11, true, 0.39}, {click + 1.51, false, 0.49}}) {
		output := run(ctx, &buffer, blink.after)
		testing.expectf(t, cursor_shows(output) == blink.shows, "the cursor at %v", blink.after)
		again := time.duration_seconds(output.repaint_delay)
		testing.expectf(
			t,
			abs(again - blink.again) < 1e-6,
			"at %v again in %v, not %v",
			blink.after,
			again,
			blink.again,
		)
	}
	testing.expect(t, cursor_shows(run(ctx, &buffer, click + 1.52, Event_Text("x"))))
	testing.expect(t, cursor_shows(run(ctx, &buffer, click + 1.92)))
	testing.expect(t, !cursor_shows(run(ctx, &buffer, click + 2.12)))

	// It has no cursor in a window without the keyboard, which asks for no pass.
	unfocused := screen_input()
	unfocused.focused = false
	unfocused.time = click + 2.6
	ui_context_begin_pass(ctx, unfocused, context.temp_allocator)
	{
		ui := area_begin(ctx, area_anchored(ctx, "target", .Left_Top, {10.0, 10.0}, .Foreground))
		defer area_end(ui)
		_ = ui_text_edit_singleline(ui, &buffer, "Hint", 200.0, {8.0, 6.0})
	}
	output := ui_context_end_pass(ctx)
	testing.expect(t, !cursor_shows(output))
	testing.expect_value(t, output.repaint_delay, max(time.Duration))
}

// What `port__controls__*` click through: the controls over a lab of temp
// memory, which nothing frees.
// The answers are egui 0.37.0's, by the program `widgets` that
// testdata/README.md names.
@(test)
port__ui__a_tooltip_shows_as_eguis_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	Tip :: struct {
		// From the top of its box to its bottom, where its text starts, and how
		// opaque it is.
		top, bottom, text: f32,
		opacity:           u8,
	}
	Step :: struct {
		time:  f64,
		event: Maybe(Event),
		tip:   Maybe(Tip),
	}
	moved :: proc(x, y: f32) -> Event {
		return Event_Pointer_Moved({x, y})
	}
	OPAQUE :: 255
	FADING :: 201
	down, up := click_events({20.0, 760.0})
	other_down := Event_Pointer_Button {
		pos     = {22.0, 762.0},
		button  = .Secondary,
		pressed = true,
	}
	other_up := Event_Pointer_Button {
		pos    = {22.0, 762.0},
		button = .Secondary,
	}
	steps := []Step {
		{1.0, nil, nil},
		{3.0, moved(20.0, 20.0), nil},
		{3.4, nil, nil},
		{3.6, nil, nil},
		{3.7, nil, Tip{50.0, 79.0, 57.0, FADING}},
		{4.6, nil, Tip{50.0, 79.0, 57.0, OPAQUE}},
		{4.7, moved(22.0, 22.0), Tip{50.0, 79.0, 57.0, OPAQUE}},
		// Soon after another, it needs no rest.
		{4.8, moved(20.0, 70.0), nil},
		{4.9, nil, Tip{100.0, 129.0, 107.0, FADING}},
		{5.0, moved(20.0, 400.0), nil},
		{6.0, moved(20.0, 760.0), nil},
		{6.6, nil, nil},
		// There is no room below.
		{7.6, nil, Tip{717.0, 746.0, 724.0, OPAQUE}},
		{7.7, down, Tip{717.0, 746.0, 724.0, OPAQUE}},
		{7.8, up, nil},
		{9.0, nil, nil},
		{9.1, moved(22.0, 762.0), nil},
		{10.0, nil, nil},
		{11.0, nil, Tip{717.0, 746.0, 724.0, OPAQUE}},
		{11.1, Event_Mouse_Wheel{delta = {0.0, 5.0}}, nil},
		{11.5, nil, nil},
		{11.7, nil, nil},
		{12.7, nil, Tip{717.0, 746.0, 724.0, OPAQUE}},
		{12.8, other_down, Tip{717.0, 746.0, 724.0, OPAQUE}},
		{12.9, other_up, nil},
	}
	ctx := ui_context_create()
	defer support.arc_release(ctx)
	for step in steps {
		input := screen_input()
		input.time = step.time
		if event, happens := step.event.?; happens {
			append(&input.events, event)
		}
		ui_context_begin_pass(ctx, input, context.temp_allocator)
		{
			palette := palette_make(true)
			palette_apply(&palette, ctx, true)
			for name, i in ([]string{"First", "Second", "Third"}) {
				y := [?]f32{10.0, 60.0, 750.0}
				ui := area_begin(ctx, area_anchored(ctx, name, .Left_Top, {10.0, y[i]}, .Foreground))
				defer area_end(ui)
				_, response := ui_allocate_exact_size(ui, {80.0, 36.0}, .Click)
				_ = response_on_hover_text(response, ui, name)
			}
		}
		output := ui_context_end_pass(ctx)

		found: Maybe(Tip)
		tip: Tip
		for clipped in output.shapes {
			#partial switch s in clipped.shape {
			case Shape_Rect:
				if s.blur_width > 0.0 {
					testing.expect_value(t, s.blur_width, 8.0)
					testing.expect_value(t, s.rect.min, [2]f32{16.0, 60.0} if step.time < 4.8 else s.rect.min)
				} else {
					testing.expect_value(t, s.rect.min.x, 10.0)
					testing.expect_value(t, s.stroke.width, 1.0)
					tip.top, tip.bottom, tip.opacity = s.rect.min.y, s.rect.max.y, s.fill.a
				}
			case Shape_Text:
				tip.text = s.glyphs[0].rect.min.y
				found = tip
			}
		}
		testing.expect_value(t, found, step.tip)
	}
}

Desk :: struct {
	ctx:      ^Ui_Context,
	controls: Controls,
	shown:    Shown,
	lab:      mln_example_common.Lab_Snapshot,
	// Of the last pass, in temp memory.
	output:   Full_Output,
	time:     f64,
	window:   [2]f32,
}

desk_init :: proc(self: ^Desk) {
	self^ = {
		ctx      = ui_context_create(),
		controls = controls_default(),
		window   = {1280.0, 800.0},
	}
	styles := make([]mln_example_common.Style_Entry, 4, context.temp_allocator)
	styles[0] = {
		key      = "one",
		name     = "One",
		provider = "Maker",
	}
	styles[1] = {
		key      = "lone",
		name     = "Lone",
		provider = "Lonely",
	}
	styles[2] = {
		name     = "Two",
		provider = "Maker",
	}
	styles[3] = {
		key      = "solo",
		name     = "Solo",
		provider = "Single",
	}
	self.shown = {
		styles                 = styles,
		style                  = &styles[0],
		projection_overridable = true,
		north_direction        = f64(0.0),
		adapter                = "Test GPU",
		frame_report           = "120 fps",
		lab                    = &self.lab,
	}
}

desk_destroy :: proc(self: ^Desk) {
	controls_destroy(&self.controls)
	support.arc_release(self.ctx)
}

// Runs a pass `seconds` after the last. Returns its actions as text, one after
// another, in temp memory.
desk_pass :: proc(self: ^Desk, events: []Event = {}, seconds: f64 = 0.01) -> string {
	self.time += seconds
	input := screen_input()
	input.time = self.time
	input.screen_rect = rect_from_min_size({0.0, 0.0}, self.window)
	append(&input.events, ..events)
	ui_context_begin_pass(self.ctx, input, context.temp_allocator)
	actions := controls_show(&self.controls, self.ctx, &self.shown, context.temp_allocator)
	self.output = ui_context_end_pass(self.ctx)

	text := strings.builder_make(context.temp_allocator)
	for action, i in actions {
		if i > 0 {
			strings.write_string(&text, "; ")
		}
		switch a in action {
		case Action_Zoom_In, Action_Zoom_Out, Action_Reset_North, Action_Clear_Popup, Action_Reset_Cache:
			fmt.sbprint(&text, a)
		case Action_Select_Style:
			fmt.sbprintf(&text, "style %d", a)
		case Action_Set_Projection:
			fmt.sbprintf(&text, "projection %v", a)
		case Action_Select_Probe:
			fmt.sbprintf(&text, "probe %v", a.id.? or_else "none")
		case Action_Set_Probe_Control:
			fmt.sbprintf(&text, "%s = %v", a.id, a.value)
		case Action_Set_Camera_Control:
			fmt.sbprintf(&text, "camera %s = %v", a.id, a.value)
		case Action_Set_Lod_Control:
			fmt.sbprintf(&text, "lod %s = %v", a.id, a.value)
		case Action_Set_Tool:
			fmt.sbprintf(&text, "tool %s %v", a.id, a.on)
		case Action_Set_Network:
			fmt.sbprintf(&text, "network %v", a)
		case Action_Disable_Cache:
			fmt.sbprintf(&text, "bypass cache %v", a)
		case Action_Set_Backend:
			fmt.sbprintf(&text, "backend %v", a)
		}
	}
	return strings.to_string(text)
}

// Clicks at `pos`, after passes that settle the layout. Returns the actions of
// the click.
desk_click_at :: proc(t: ^testing.T, self: ^Desk, pos: [2]f32, loc := #caller_location) -> string {
	down, up := click_events(pos)
	testing.expect_value(t, desk_pass(self, {Event_Pointer_Moved(pos)}), "", loc)
	testing.expect_value(t, desk_pass(self, {down}), "", loc)
	hovered := self.output.platform_output.cursor_icon
	actions := desk_pass(self, {up})
	if actions != "" {
		testing.expect_value(t, hovered, Cursor_Icon.Pointing_Hand, loc)
	}
	return actions
}

// Clicks the `nth` text that reads `label`.
desk_click :: proc(t: ^testing.T, self: ^Desk, label: string, nth := 0, loc := #caller_location) -> string {
	desk_settle(t, self, loc)
	pos, found := desk_find(self, label, nth)
	if !testing.expectf(t, found, "%q isn't shown", label, loc = loc) {
		return "nothing to click"
	}
	return desk_click_at(t, self, pos, loc)
}

desk_settle :: proc(t: ^testing.T, self: ^Desk, loc := #caller_location) {
	for _ in 0 ..< 3 {
		// Long enough to fade in.
		testing.expect_value(t, desk_pass(self, seconds = 0.2), "", loc)
	}
}

// The middle of the `nth` text of the last pass that reads `label`, whose
// characters microui's font has.
desk_find :: proc(self: ^Desk, label: string, nth := 0) -> (center: [2]f32, ok: bool) {
	cells := make([dynamic]microui.Rect, context.temp_allocator)
	for character in label {
		if character != ' ' {
			append(&cells, microui.default_atlas[microui.DEFAULT_ATLAS_FONT + int(character)])
		}
	}
	nth := nth
	shapes: for clipped in self.output.shapes {
		text := clipped.shape.(Shape_Text) or_continue
		if len(text.glyphs) != len(cells) {
			continue
		}
		for glyph, i in text.glyphs {
			cell := cells[i]
			if glyph.src.x != cell.x || glyph.src.w != cell.w || glyph.src.y / 16 != cell.y / 16 {
				continue shapes
			}
		}
		if nth == 0 {
			first, last := text.glyphs[0].rect, text.glyphs[len(text.glyphs) - 1].rect
			return ([2]f32{first.min.x, first.min.y} + last.max) * 0.5, true
		}
		nth -= 1
	}
	return {}, false
}

list_of :: proc(items: ..$T) -> [dynamic]T {
	list := make([dynamic]T, context.temp_allocator)
	append(&list, ..items)
	return list
}

// `items`, in temp memory.
slice_of :: proc(items: ..$T) -> []T {
	return slice.clone(items, context.temp_allocator)
}

Control :: mln_example_common.Control

// A lab with every kind of control, as the oracle of testdata/egui_shapes.txt
// has it, in temp memory.
full_lab :: proc() -> mln_example_common.Lab_Snapshot {
	Item :: mln_example_common.Probe_List_Item
	Slider :: mln_example_common.Control_Kind_Slider
	Search :: mln_example_common.Control_Kind_Search
	Play :: mln_example_common.Control_Kind_Play
	segments := mln_example_common.Control_Kind_Segmented {
		value   = "a",
		options = slice_of(
			mln_example_common.Segment_Option{value = "a", label = "First"},
			mln_example_common.Segment_Option{value = "b", label = "Second"},
		),
	}
	return {
		showcases = list_of(
			Item{id = "a", title = "Alpha", description = "The first"},
			Item{id = "b", title = "Beta", description = "The second"},
		),
		active = mln_example_common.Active_Probe_Snapshot {
			id = "b",
			title = "Beta",
			description = "Its text",
			owns_style = true,
			controls = slice_of(
				Control{"mode", "", segments},
				Control{"named", "Mode", segments},
				Control{"on", "Switch", mln_example_common.Control_Kind_Switch{true}},
				Control {
					"color",
					"Color",
					mln_example_common.Control_Kind_Swatches {
						value = "#ff0000",
						presets = list_of("#FF0000", "#00ff00", "blue"),
					},
				},
				Control {
					"place",
					"Places",
					mln_example_common.Control_Kind_Places {
						items = list_of(
							mln_example_common.Place_Item{id = "p1", name = "Here", subtitle = "Near"},
							mln_example_common.Place_Item{id = "p2", name = "There"},
						),
						active = "p1",
					},
				},
				Control{"play", "", Play{true, "Start", "Pause"}},
				Control{"start", "", Play{false, "Start", "Pause"}},
				Control{"stat", "", mln_example_common.Control_Kind_Stat{"A number"}},
			),
		},
		camera = slice_of(
			Control{"a", "A", Slider{value = 0, max = 60, step = 1}},
			Control{"b", "B", Slider{value = 25, max = 100, step = 1}},
			Control{"c", "C", Slider{value = 80, max = 60, step = 1}},
		),
		lod = slice_of(Control{"d", "", Search{"abc", "Name"}}, Control{"e", "E", Search{"", "Name"}}),
		tools = {inspect = true},
		popup = mln_example_common.Map_Popup {
			screen_x = 700.0,
			screen_y = 300.0,
			title = "Oslo",
			subtitle = "City",
			rows = list_of(
				mln_example_common.Map_Popup_Row{"class", "city"},
				mln_example_common.Map_Popup_Row{"rank", "1"},
			),
		},
	}
}

@(test)
port__controls__each_kind_of_control_sets_its_value :: proc(t: ^testing.T) {
	testkit.begin(t)
	desk: Desk
	desk_init(&desk)
	defer desk_destroy(&desk)
	desk.lab.active = mln_example_common.Active_Probe_Snapshot {
		id          = "probe",
		title       = "Probe",
		description = "Its text.",
		controls    = slice_of(
			Control {
				id = "mode",
				kind = mln_example_common.Control_Kind_Segmented {
					value = "a",
					options = slice_of(
						mln_example_common.Segment_Option{value = "a", label = "First"},
						mln_example_common.Segment_Option{value = "b", label = "Second"},
					),
				},
			},
			Control{id = "on", label = "Switch", kind = mln_example_common.Control_Kind_Switch{true}},
			Control {
				id = "color",
				label = "Color",
				kind = mln_example_common.Control_Kind_Swatches {
					value = "#ff0000",
					presets = list_of("#FF0000", "#00ff00", "blue"),
				},
			},
			Control {
				id = "place",
				label = "Places",
				kind = mln_example_common.Control_Kind_Places {
					items = list_of(
						mln_example_common.Place_Item{id = "p1", name = "Here", subtitle = "Near"},
						mln_example_common.Place_Item{id = "p2", name = "There"},
					),
					active = "p1",
				},
			},
			Control{id = "play", kind = mln_example_common.Control_Kind_Play{true, "Start", "Pause"}},
			Control{id = "stat", kind = mln_example_common.Control_Kind_Stat{"A number"}},
		),
	}
	desk.controls.sheet_open = true
	testing.expect_value(t, desk_click(t, &desk, "First"), "") // It is the one already.
	testing.expect_value(t, desk_click(t, &desk, "Second"), "mode = b")
	testing.expect_value(t, desk_click(t, &desk, "There"), "place = p2")
	testing.expect_value(t, desk_click(t, &desk, "Near"), "place = p1")
	testing.expect(t, testkit.maybe(desk_find(&desk, "Start")) == nil, "it plays")
	testing.expect_value(t, desk_click(t, &desk, "Pause"), "play = Control_Value_Trigger{}")
	testing.expect_value(t, desk_click(t, &desk, "A number"), "")

	desk_settle(t, &desk)
	// The switch is at the right end of its label's row, and the swatches are
	// in a row under theirs.
	label, _ := desk_find(&desk, "Switch")
	testing.expect_value(t, desk_click_at(t, &desk, label), "")
	testing.expect_value(t, desk_click_at(t, &desk, {12.0 + SHEET_WIDTH - 12.0 - 18.0, label.y}), "on = false")
	label, _ = desk_find(&desk, "Color")
	swatch := [2]f32{12.0 + 12.0 + 4.0 + 13.0, label.y + 30.0}
	testing.expect_value(t, desk_click_at(t, &desk, swatch), "color = #FF0000")
	testing.expect_value(t, desk_click_at(t, &desk, swatch + {34.0, 0.0}), "color = #00ff00")
	testing.expect_value(t, desk_click_at(t, &desk, swatch + {68.0, 0.0}), "color = blue")
}

@(test)
port__controls__sliders_and_searches_set_what_they_show :: proc(t: ^testing.T) {
	testkit.begin(t)
	desk: Desk
	desk_init(&desk)
	defer desk_destroy(&desk)
	Slider :: mln_example_common.Control_Kind_Slider
	desk.shown.camera = {
		pitch   = 33.4,
		bearing = 197.6,
		roll    = -5.0,
		fov     = 90.0,
	}
	desk.lab.camera = slice_of(
		Control{"pitch", "Pitch", Slider{value = 1, max = 60, step = 1, unit = " deg", live = .Pitch}},
		Control{"bearing", "Bearing", Slider{value = 1, min = -180, max = 180, step = 0.5, live = .Bearing}},
		Control{"roll", "Roll", Slider{value = 1, max = 10, step = 0.05, live = .Roll}},
		Control{"fov", "Field", Slider{value = 1, max = 60, step = 0.1, live = .Fov}},
	)
	desk.lab.lod = slice_of(
		Control{"scale", "Scale", Slider{value = 2, max = 4, step = 0.5, display = "twice"}},
		Control{"find", "Find", mln_example_common.Control_Kind_Search{value = "abc", placeholder = "Type a name"}},
	)
	desk.controls.camera_open = true
	desk_settle(t, &desk)
	for text in ([]string{"33 deg", "-162.4", "0.00", "60.0"}) {
		testing.expectf(t, testkit.maybe(desk_find(&desk, text)) != nil, "%q isn't shown", text)
	}

	// The middle of the slider under a label, whose left end is that of the
	// popover's contents.
	slider_middle :: proc(desk: ^Desk, label: string) -> [2]f32 {
		rect, _ := ui_context_area_rect(desk.ctx, "camera_popover" if desk.controls.camera_open else "lod_popover")
		pos, _ := desk_find(desk, label)
		return {rect.min.x + 12.0 + (256.0 - 8.0) * 0.5, pos.y + 20.0}
	}
	for c in ([][3]string{{"Pitch", "pitch", "30"}, {"Bearing", "bearing", "0"}, {"Roll", "roll", "5"}}) {
		pos := slider_middle(&desk, c[0])
		down, up := click_events(pos)
		desk_pass(&desk, {Event_Pointer_Moved(pos)})
		testing.expect_value(t, desk_pass(&desk, {down}), fmt.tprintf("camera %s = %s", c[1], c[2]))
		desk_pass(&desk, {up})
	}

	desk.controls.camera_open, desk.controls.lod_open = false, true
	desk_settle(t, &desk)
	testing.expect(t, testkit.maybe(desk_find(&desk, "twice")) != nil, "the slider's own text counts")
	pos := slider_middle(&desk, "Scale")
	down, _ := click_events(pos + {40.0, 0.0})
	testing.expect_value(t, desk_pass(&desk, {down}), "lod scale = 2.5")
	_, up := click_events(pos)
	desk_pass(&desk, {up})

	testing.expect_value(t, desk_click(t, &desk, "abc"), "")
	testing.expect(t, ui_context_wants_keyboard_input(desk.ctx))
	end := Event_Key {
		key     = .End,
		pressed = true,
	}
	backspace := end
	backspace.key = .Backspace
	testing.expect_value(t, desk_pass(&desk, {end, Event_Text(strings.clone("d"))}), "lod find = abcd")
	// The map's answer comes later: the field keeps what was typed.
	testing.expect_value(t, desk_pass(&desk), "")
	testing.expect(t, testkit.maybe(desk_find(&desk, "abcd")) != nil)
	backspace.modifiers = {.Command}
	testing.expect_value(t, desk_pass(&desk, {backspace}), "lod find = ")
	testing.expect_value(t, desk_pass(&desk), "")
	testing.expect(t, testkit.maybe(desk_find(&desk, "Type a name")) != nil, "an empty field shows its hint")
}

@(test)
port__controls__the_dock_opens_and_lists_showcases_and_styles :: proc(t: ^testing.T) {
	testkit.begin(t)
	desk: Desk
	desk_init(&desk)
	defer desk_destroy(&desk)
	Item :: mln_example_common.Probe_List_Item
	desk.lab.showcases = list_of(
		Item{id = "a", title = "Alpha", description = "The first"},
		Item{id = "b", title = "Beta", description = "The second"},
	)
	testing.expect_value(t, desk_click(t, &desk, "One"), "") // The style's name, under the title.
	testing.expect(t, desk.controls.sheet_open)
	testing.expect_value(t, desk.output.platform_output.cursor_icon, Cursor_Icon.Pointing_Hand)
	testing.expect_value(t, desk_click_at(t, &desk, {12.0 + SHEET_WIDTH - 12.0 - 13.0, 36.0}), "") // The chevron.
	testing.expect(t, !desk.controls.sheet_open)
	desk.controls.sheet_open = true
	desk.controls.browsing_list = true
	testing.expect_value(t, desk_click(t, &desk, "The second"), "probe b")
	testing.expect(t, !desk.controls.browsing_list)

	desk.lab.active = mln_example_common.Active_Probe_Snapshot {
		id          = "b",
		title       = "Beta",
		description = "Running",
		owns_style  = true,
	}
	testing.expect_value(t, desk_click(t, &desk, "< All showcases"), "")
	testing.expect(t, desk.controls.browsing_list)
	testing.expect_value(t, desk_click(t, &desk, "Alpha"), "probe a")
	testing.expect_value(t, desk_click(t, &desk, "Stop"), "probe none")
	desk.controls.browsing_list = true
	stop := [2]f32{12.0 + SHEET_WIDTH - 12.0 - 26.0 - 4.0 - 13.0, 36.0} // The cross in the dock.
	testing.expect_value(t, desk_click_at(t, &desk, stop), "probe none")
	testing.expect(t, !desk.controls.browsing_list, "the next showcase opens on its controls")

	desk.controls.browsing_list = true
	testing.expect_value(t, desk_click(t, &desk, "Styles"), "")
	testing.expect_value(t, desk.controls.tab, Sheet_Tab.Styles)
	desk_settle(t, &desk)
	testing.expect(t, testkit.maybe(desk_find(&desk, "Choosing a style ends the current showcase.")) != nil)
	testing.expect(t, testkit.maybe(desk_find(&desk, "Lonely")) == nil, "a provider of one style has no heading")
	testing.expect(t, testkit.maybe(desk_find(&desk, "Other", 1)) == nil, "there is one group of those")
	previous: f32
	for text in ([]string{"Maker", "One", "Two", "Other", "Lone", "Solo"}) {
		pos, found := desk_find(&desk, text)
		testing.expectf(t, found && pos.y > previous, "%s comes next", text)
		previous = pos.y
	}
	testing.expect_value(t, desk_click(t, &desk, "Two"), "style 2")
	testing.expect_value(t, desk_click(t, &desk, "Lone"), "style 1")
	testing.expect_value(t, desk_click(t, &desk, "Solo"), "style 3")
	testing.expect_value(t, desk_click(t, &desk, "Showcases"), "")
	testing.expect_value(t, desk.controls.tab, Sheet_Tab.Showcases)
}

@(test)
port__controls__the_dock_names_the_style_that_shows :: proc(t: ^testing.T) {
	testkit.begin(t)
	desk: Desk
	desk_init(&desk)
	defer desk_destroy(&desk)
	expect_shown :: proc(t: ^testing.T, desk: ^Desk, text: string, count: int, loc := #caller_location) {
		desk_settle(t, desk, loc)
		testing.expectf(t, testkit.maybe(desk_find(desk, text, count - 1)) != nil, "%q isn't shown", text, loc = loc)
		testing.expectf(
			t,
			testkit.maybe(desk_find(desk, text, count)) == nil,
			"%q is shown too often",
			text,
			loc = loc,
		)
	}
	custom: mln_example_common.Style_Entry
	desk.shown.style = &custom
	expect_shown(t, &desk, "Showcases", 1)
	expect_shown(t, &desk, "Custom style", 1)
	desk.shown.style_name = "Loaded"
	expect_shown(t, &desk, "Loaded", 1)
	desk.shown.style = &desk.shown.styles[0]
	expect_shown(t, &desk, "One", 1)

	probe := mln_example_common.Active_Probe_Snapshot {
		id    = "a",
		title = "Alpha",
	}
	desk.lab.active = probe
	expect_shown(t, &desk, "Alpha", 1)
	expect_shown(t, &desk, "One", 1)
	probe.owns_style = true
	desk.lab.active = probe
	expect_shown(t, &desk, "Loaded", 1)

	// A long title breaks where the buttons begin.
	desk.shown.style_name = "a b c d e f g h i j k l m n o p q r s t u v w x y z a b c d e f g h i j k l m n o"
	desk_settle(t, &desk)
	dock, _ := ui_context_area_rect(desk.ctx, "dock_sheet")
	end: f32
	for &clipped in desk.output.shapes {
		if text, ok := clipped.shape.(Shape_Text); ok && rect_contains(dock, text.glyphs[0].rect.min) {
			end = max(end, text.glyphs[len(text.glyphs) - 1].rect.max.x)
		}
	}
	title_end := dock.min.x + 1.0 + SHEET_WIDTH - 12.0 - 60.0 - 8.0
	testing.expectf(t, end <= title_end && end > title_end - 16.0, "the title ends at %v, not %v", end, title_end)
	desk.shown.style_name = ""
	expect_shown(t, &desk, "Alpha", 2)
}

@(test)
port__controls__the_instruments_open_one_popover_at_a_time :: proc(t: ^testing.T) {
	testkit.begin(t)
	desk: Desk
	desk_init(&desk)
	defer desk_destroy(&desk)
	desk_settle(t, &desk)
	rect, _ := ui_context_area_rect(desk.ctx, "instruments")
	x := rect.min.x + rect_width(rect) * 0.5
	// Its three frames, of two, three and three buttons of 36 with rules of a
	// point between those of the later two, 2 apart in a margin of 4.
	flat := rect.min.y + 4.0 + 18.0
	tools := rect.min.y + 4.0 + 36.0 + 2.0 + 36.0 + 4.0 + 8.0 + 4.0 + 18.0
	STEP :: 36.0 + 2.0 + 1.0 + 2.0
	zoom_in := tools + 2.0 * STEP + 18.0 + 4.0 + 8.0 + 4.0 + 18.0

	testing.expect_value(t, desk_click_at(t, &desk, {x, flat}), "projection Flat")
	testing.expect_value(t, desk_click_at(t, &desk, {x, flat + 38.0}), "projection Globe")
	desk.shown.projection = .Globe
	testing.expect_value(t, desk_click_at(t, &desk, {x, flat + 38.0}), "projection Style")
	testing.expect_value(t, desk_click_at(t, &desk, {x, flat}), "projection Flat")
	desk.shown.projection_overridable = false
	testing.expect_value(t, desk_click_at(t, &desk, {x, flat}), "")

	expect_open :: proc(t: ^testing.T, controls: ^Controls, tools, camera, lod: bool, loc := #caller_location) {
		testing.expect_value(t, controls.tools_open, tools, loc)
		testing.expect_value(t, controls.camera_open, camera, loc)
		testing.expect_value(t, controls.lod_open, lod, loc)
	}
	c := &desk.controls
	testing.expect_value(t, desk_click_at(t, &desk, {x, tools}), "")
	expect_open(t, c, true, false, false)
	testing.expect_value(t, desk_click_at(t, &desk, {x, tools + STEP}), "")
	expect_open(t, c, false, true, false)
	testing.expect_value(t, desk_click_at(t, &desk, {x, tools + 2.0 * STEP}), "")
	expect_open(t, c, false, false, true)
	testing.expect_value(t, desk_click_at(t, &desk, {x, tools}), "")
	expect_open(t, c, true, false, false)
	testing.expect_value(t, desk_click_at(t, &desk, {x, tools}), "")
	expect_open(t, c, false, false, false)
	testing.expect_value(t, desk_click_at(t, &desk, {x, tools + 2.0 * STEP}), "")
	testing.expect_value(t, desk_click_at(t, &desk, {x, tools + STEP}), "")
	expect_open(t, c, false, true, false)

	testing.expect_value(t, desk_click_at(t, &desk, {x, zoom_in}), "Action_Zoom_In{}")
	testing.expect_value(t, desk_click_at(t, &desk, {x, zoom_in + STEP}), "Action_Zoom_Out{}")
	testing.expect_value(t, desk_click_at(t, &desk, {x, zoom_in + 2.0 * STEP}), "Action_Reset_North{}")

	// Its tip comes after the pointer rested, and goes with it.
	desk.controls.camera_open = false
	desk_settle(t, &desk)
	desk_pass(&desk, {Event_Pointer_Moved({x + 1.0, zoom_in})})
	testing.expect(t, testkit.maybe(desk_find(&desk, "Zoom in")) == nil)
	testing.expect_value(t, desk.output.repaint_delay, time.Duration(0)) // For the events.
	desk_pass(&desk, seconds = 0.25)
	testing.expect(t, testkit.maybe(desk_find(&desk, "Zoom in")) == nil)
	testing.expect(t, abs(desk.output.repaint_delay - 250 * time.Millisecond) < time.Millisecond)
	desk_pass(&desk, seconds = 0.26)
	desk_pass(&desk)
	testing.expect(t, testkit.maybe(desk_find(&desk, "Zoom in")) != nil, "the pointer rested for half a second")
	desk_pass(&desk, {Event_Pointer_Moved({600.0, 400.0})})
	testing.expect(t, testkit.maybe(desk_find(&desk, "Zoom in")) == nil)
	desk_pass(&desk, {Event_Pointer_Moved({x, zoom_in + 2.0 * STEP})})
	desk_pass(&desk)
	testing.expect(t, testkit.maybe(desk_find(&desk, "Reset north")) != nil, "the next tip follows at once")
	desk.shown.north_direction = mln_style.Pole.North
	desk_pass(&desk)
	testing.expect(t, testkit.maybe(desk_find(&desk, "Reset orientation")) != nil)
}

@(test)
port__controls__each_instrument_says_what_it_is :: proc(t: ^testing.T) {
	testkit.begin(t)
	desk: Desk
	desk_init(&desk)
	defer desk_destroy(&desk)
	desk.shown.attributions = {"Gamma"}
	desk_settle(t, &desk)
	attribution, _ := ui_context_area_rect(desk.ctx, "attribution")
	expect_tip :: proc(t: ^testing.T, desk: ^Desk, pos: [2]f32, tip: string, loc := #caller_location) {
		desk_pass(desk, {Event_Pointer_Moved(pos)})
		desk_settle(t, desk, loc)
		desk_pass(desk)
		testing.expectf(t, testkit.maybe(desk_find(desk, tip)) != nil, "%q isn't shown", tip, loc = loc)
		desk_pass(desk, {Event_Pointer_Gone{}})
		testing.expectf(t, testkit.maybe(desk_find(desk, tip)) == nil, "%q stays", tip, loc = loc)
	}
	expect_tip(t, &desk, {1246.0, 34.0}, "Flat map")
	expect_tip(t, &desk, {1246.0, 72.0}, "Globe")
	expect_tip(t, &desk, {1246.0, 122.0}, "Tools")
	expect_tip(t, &desk, {1246.0, 163.0}, "Camera")
	expect_tip(t, &desk, {1246.0, 204.0}, "Level of detail")
	expect_tip(t, &desk, {1246.0, 254.0}, "Zoom in")
	expect_tip(t, &desk, {1246.0, 336.0}, "Reset north")
	info := attribution.max - {8.0 + 10.0, 5.0 + 10.0}
	expect_tip(t, &desk, info, "Hide attribution")
	desk.controls.attribution_open = false
	desk_settle(t, &desk)
	expect_tip(t, &desk, info, "Show attribution")
	desk.shown.projection_overridable = false
	expect_tip(t, &desk, {1246.0, 34.0}, "This style's projection isn't of the Earth")
}

@(test)
port__controls__the_tools_popover_sets_tools_network_and_cache :: proc(t: ^testing.T) {
	testkit.begin(t)
	desk: Desk
	desk_init(&desk)
	defer desk_destroy(&desk)
	desk.controls.tools_open = true
	testing.expect_value(t, desk_click(t, &desk, "Label boxes"), "tool label-boxes true")
	testing.expect_value(t, desk_click(t, &desk, "Inspect"), "tool inspect true")
	desk.lab.tools = {
		label_boxes = true,
		inspect     = true,
	}
	testing.expect_value(t, desk_click(t, &desk, "Label boxes"), "tool label-boxes false")
	testing.expect_value(t, desk_click(t, &desk, "Inspect"), "tool inspect false")
	testing.expect(t, testkit.maybe(desk_find(&desk, "120 fps")) == nil)
	testing.expect_value(t, desk_click(t, &desk, "Performance"), "")
	testing.expect(t, desk.controls.perf_open)
	desk_settle(t, &desk)
	testing.expect(t, testkit.maybe(desk_find(&desk, "120 fps")) != nil)
	testing.expect(t, testkit.maybe(desk_find(&desk, "Test GPU")) != nil)

	testing.expect_value(t, desk_click(t, &desk, "On"), "")
	testing.expect_value(t, desk_click(t, &desk, "4G"), "network Fast4g")
	testing.expect_value(t, desk_click(t, &desk, "Slow"), "network Slow4g")
	testing.expect_value(t, desk_click(t, &desk, "3G"), "network Three_G")
	testing.expect_value(t, desk_click(t, &desk, "Off"), "network Offline")
	testing.expect_value(t, desk_click(t, &desk, "Clear"), "Action_Reset_Cache{}")
	pos, _ := desk_find(&desk, "Clear")
	testing.expect_value(t, desk_click_at(t, &desk, pos - {54.0, 0.0}), "bypass cache true")
	desk.shown.cache_disabled = true
	testing.expect_value(t, desk_click_at(t, &desk, pos - {54.0, 0.0}), "bypass cache false")
}

@(test)
port__controls__several_backends_are_there_to_choose_from :: proc(t: ^testing.T) {
	testkit.begin(t)
	desk: Desk
	desk_init(&desk)
	defer desk_destroy(&desk)
	desk.controls.tools_open = true
	desk.shown.backend = .Vulkan
	desk.shown.backends = {.Vulkan}
	desk_settle(t, &desk)
	testing.expect(t, testkit.maybe(desk_find(&desk, "Renderer")) == nil, "one is no choice")
	desk.shown.backends = {.Vulkan, .Open_Gl}
	desk_settle(t, &desk)
	testing.expect_value(t, desk_click(t, &desk, "OpenGL ES"), "backend Open_Gl")
}

@(test)
port__controls__escape_closes_the_popup_then_the_popovers_then_the_sheet :: proc(t: ^testing.T) {
	testkit.begin(t)
	desk: Desk
	desk_init(&desk)
	defer desk_destroy(&desk)
	desk.controls.sheet_open = true
	desk.controls.lod_open = true
	desk.lab.popup = mln_example_common.Map_Popup {
		screen_x = 1270.0,
		screen_y = 300.0,
		title    = "Oslo",
		subtitle = "City",
		rows     = list_of(mln_example_common.Map_Popup_Row{"class", "city"}),
	}
	desk_settle(t, &desk)
	popup, _ := ui_context_area_rect(desk.ctx, "map_popup")
	testing.expect_value(t, popup.min, [2]f32{1280.0 - 264.0 - GUTTER, 180.0})
	testing.expect_value(t, rect_width(popup), 266.0) // With the frame's stroke.
	for text in ([]string{"Oslo", "City", "class", "city"}) {
		testing.expectf(t, testkit.maybe(desk_find(&desk, text)) != nil, "%q isn't shown", text)
	}
	close := [2]f32{popup.max.x - 1.0 - 12.0 - 13.0, popup.min.y + 1.0 + 12.0 + 13.0}
	testing.expect_value(t, desk_click_at(t, &desk, close), "Action_Clear_Popup{}")

	escape := []Event{Event_Key{key = .Escape, pressed = true}}
	testing.expect_value(t, desk_pass(&desk, escape), "Action_Clear_Popup{}")
	testing.expect(t, desk.controls.lod_open)
	desk.lab.popup = nil
	testing.expect_value(t, desk_pass(&desk, escape), "")
	testing.expect(t, !desk.controls.lod_open && desk.controls.sheet_open)
	testing.expect_value(t, desk_pass(&desk), "")
	testing.expect(t, desk.controls.sheet_open, "the key went down once")
	testing.expect_value(t, desk_pass(&desk, escape), "")
	testing.expect(t, !desk.controls.sheet_open)
}

@(test)
port__controls__attributions_show_once_and_open_their_links :: proc(t: ^testing.T) {
	testkit.begin(t)
	desk: Desk
	desk_init(&desk)
	defer desk_destroy(&desk)
	desk_settle(t, &desk)
	testing.expect(t, testkit.maybe(ui_context_area_rect(desk.ctx, "attribution")) == nil, "nothing to attribute")
	desk.shown.attributions = {
		`Data <a href="https://a.example/x">Alpha maps</a>`,
		`<b> </b>`,
		`<a href="https://b.example">Alpha maps</a>`, // The first says so.
		`Gamma`,
	}
	testing.expect_value(t, desk_click(t, &desk, "Alpha maps"), "")
	testing.expect(t, testkit.maybe(desk_find(&desk, "Alpha maps", 1)) == nil)
	testing.expect(t, testkit.maybe(desk_find(&desk, "Data")) != nil)
	testing.expect(t, testkit.maybe(desk_find(&desk, "Gamma")) != nil)
	commands := desk.output.platform_output.commands
	if testing.expect_value(t, len(commands), 1) {
		testing.expect_value(t, commands[0].(Output_Command_Open_Url) or_else "", "https://a.example/x")
	}
	testing.expect_value(t, desk_click(t, &desk, "i"), "")
	testing.expect(t, !desk.controls.attribution_open)
	desk_settle(t, &desk)
	testing.expect(t, testkit.maybe(desk_find(&desk, "Gamma")) == nil)
	testing.expect_value(t, desk_click(t, &desk, "i"), "")
	testing.expect(t, desk.controls.attribution_open)
}

@(test)
port__controls__the_wheel_scrolls_a_long_list :: proc(t: ^testing.T) {
	testkit.begin(t)
	desk: Desk
	desk_init(&desk)
	defer desk_destroy(&desk)
	for i in 0 ..< 40 {
		append(
			&desk.lab.showcases,
			mln_example_common.Probe_List_Item {
				id = fmt.tprint("id", i),
				title = fmt.tprint("Item", i),
				description = "Text",
			},
		)
	}
	defer delete(desk.lab.showcases)
	desk.controls.sheet_open = true
	desk_settle(t, &desk)
	sheet, _ := ui_context_area_rect(desk.ctx, "dock_sheet")
	testing.expectf(t, rect_height(sheet) < 800.0 - 2.0 * GUTTER, "the sheet stays in the window: %v", sheet)
	before, _ := desk_find(&desk, "Item 3")
	bar_shows :: proc(desk: ^Desk) -> bool {
		width := f32(desk.ctx.mu.style.scrollbar_size)
		for clipped in desk.output.shapes {
			bar, ok := clipped.shape.(Shape_Rect)
			if ok && rect_width(bar.rect) == width && bar.fill != COLOR32_TRANSPARENT {
				return true
			}
		}
		return false
	}
	testing.expect(t, !bar_shows(&desk), "the pointer isn't over the list")
	desk_pass(&desk, {Event_Pointer_Moved({200.0, 400.0})})
	desk_pass(&desk)
	testing.expect(t, bar_shows(&desk))
	desk_pass(&desk, {Event_Pointer_Moved({200.0, 400.0}), Event_Mouse_Wheel{delta = {0.0, -30.4}}})
	desk_pass(&desk, {Event_Mouse_Wheel{delta = {0.0, -20.6}}})
	desk_settle(t, &desk)
	after, _ := desk_find(&desk, "Item 3")
	testing.expectf(t, abs(before.y - 51.0 - after.y) < 0.01, "from %v to %v", before, after)
	testing.expect_value(t, desk_click(t, &desk, "Item 9"), "probe id 9")
	// It stops at the end, and at the start.
	desk_pass(&desk, {Event_Mouse_Wheel{delta = {0.0, -1e6}}})
	desk_settle(t, &desk)
	last, is_shown := desk_find(&desk, "Item 39")
	testing.expect(t, is_shown && last.y < sheet.max.y && last.y > sheet.max.y - 60.0)
	desk_pass(&desk, {Event_Mouse_Wheel{delta = {0.0, 1e6}}})
	desk_settle(t, &desk)
	testing.expect_value(t, desk_find(&desk, "Item 3") or_else {}, before)
}

@(test)
port__controls__a_box_zoom_is_drawn_behind_the_controls :: proc(t: ^testing.T) {
	testkit.begin(t)
	desk: Desk
	desk_init(&desk)
	defer desk_destroy(&desk)
	desk_settle(t, &desk)
	desk.shown.box_zoom = [2]mln_engine.Screen_Coordinate{{300.0, 40.0}, {100.0, 90.0}}
	desk_pass(&desk)
	box, is_rect := desk.output.shapes[0].shape.(Shape_Rect)
	testing.expect(t, is_rect, "it comes first")
	testing.expect_value(t, box.rect, Rect{{100.0, 40.0}, {300.0, 90.0}})
	testing.expect_value(t, box.stroke.width, 1.5)
	testing.expect(t, !over_controls(desk.ctx, 200.0, 75.0))
}

// The character whose cell of microui's atlas `src` is.
atlas_character :: proc(src: microui.Rect) -> u8 {
	for character in u8('!') ..= '~' {
		cell := microui.default_atlas[microui.DEFAULT_ATLAS_FONT + int(character)]
		if cell.x == src.x && cell.w == src.w && cell.y / 16 == src.y / 16 {
			return character
		}
	}
	return '?'
}

// Adds a line for a shape as testdata/egui_shapes.txt has them, unless it is
// transparent, or not wholly in `area`.
shape_line :: proc(lines: ^[dynamic]string, shape: ^Shape, area: Rect) {
	numbers :: proc(b: ^strings.Builder, points: ..[2]f32) {
		for p in points {
			number(b, p.x)
			number(b, p.y)
		}
	}
	number :: proc(b: ^strings.Builder, x: f32) {
		text := fmt.tprintf(" %.2f", x) // lint: fmt-verb (as the scenes of the testdata)
		strings.write_string(b, " 0.00" if text == " -0.00" else text)
	}
	color :: proc(b: ^strings.Builder, of: Color32) {
		fmt.sbprintf(b, "%02x%02x%02x%02x", of.r, of.g, of.b, of.a)
	}
	stroke_of :: proc(b: ^strings.Builder, stroke: Stroke) -> bool {
		strings.write_string(b, " stroke")
		if stroke.width == 0.0 || stroke.color == COLOR32_TRANSPARENT {
			strings.write_string(b, " -")
			return false
		}
		number(b, stroke.width)
		strings.write_byte(b, ' ')
		color(b, stroke.color)
		return true
	}
	within :: proc(area: Rect, points: ..[2]f32) -> bool {
		for p in points {
			rect_contains(area, p) or_return
		}
		return true
	}

	b := strings.builder_make(context.temp_allocator)
	switch &s in shape {
	case Shape_Noop:
		return
	case Shape_Text:
		first := s.glyphs[0].rect
		if !within(area, first.min, s.glyphs[len(s.glyphs) - 1].rect.max) {
			return
		}
		strings.write_string(&b, "text ")
		for glyph in s.glyphs {
			strings.write_byte(&b, atlas_character(glyph.src))
		}
		strings.write_string(&b, " top")
		number(&b, first.min.y)
		strings.write_string(&b, " size")
		number(&b, rect_height(first) * 12.0 / 14.0)
		strings.write_string(&b, " fill ")
		color(&b, s.color)
	case Shape_Rect:
		if s.fill == COLOR32_TRANSPARENT && s.stroke.width == 0.0 || !within(area, s.rect.min, s.rect.max) {
			return
		}
		if s.corner_radius == 6.0 && rect_height(s.rect) == 20.0 || rect_width(s.rect) == 2.0 {
			return // A button as wide as its text, or a text cursor.
		}
		strings.write_string(&b, "rect")
		numbers(&b, s.rect.min, s.rect.max)
		strings.write_string(&b, " radius")
		number(&b, s.corner_radius)
		strings.write_string(&b, " fill ")
		color(&b, s.fill)
		if stroke_of(&b, s.stroke) {
			fmt.sbprintf(&b, " %v", s.stroke_kind)
		}
		strings.write_string(&b, " blur")
		number(&b, s.blur_width)
	case Shape_Circle:
		if !within(area, s.center) {
			return
		}
		strings.write_string(&b, "circle")
		numbers(&b, s.center)
		strings.write_string(&b, " radius")
		number(&b, s.radius)
		strings.write_string(&b, " fill ")
		color(&b, s.fill)
		stroke_of(&b, s.stroke)
	case Shape_Line_Segment:
		if !within(area, ..s.points[:]) ||
		   abs(s.stroke.width - 1.1 * 16.0 / 12.0) < 1e-4 ||
		   abs(s.stroke.width - 1.1 * 13.0 / 12.0) < 1e-4 {
			return // Those are the minus of the zoom button and the cross of a chip.
		}
		strings.write_string(&b, "line")
		numbers(&b, ..s.points[:])
		stroke_of(&b, s.stroke)
	case Shape_Path:
		if !within(area, ..s.points[:]) {
			return
		}
		strings.write_string(&b, "path")
		numbers(&b, ..s.points[:])
		strings.write_string(&b, " closed fill " if s.closed else " open fill ")
		color(&b, s.fill)
		stroke_of(&b, s.stroke)
	}
	append(lines, strings.to_string(b))
}

// Expects the shapes of `output` in `area` to be those of the scene `name`,
// which are only the ones that `first` lacks, once it has any. It takes the
// first ones.
expect_scene :: proc(
	t: ^testing.T,
	golden: string,
	name: string,
	output: ^Full_Output,
	area: Rect,
	first: ^[]string = nil,
	loc := #caller_location,
) {
	lines := make([dynamic]string, context.temp_allocator)
	for &clipped in output.shapes {
		shape_line(&lines, &clipped.shape, area)
	}
	found := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&found, "scene %s: %d\n", name, len(lines))
	next: for line in lines {
		if first != nil {
			for other in first {
				if line == other {
					continue next
				}
			}
		}
		fmt.sbprintln(&found, line)
	}
	if first != nil && first^ == nil {
		first^ = lines[:]
	}

	start := strings.index(golden, fmt.tprintf("scene %s: ", name))
	if !testing.expectf(t, start >= 0, "no scene %q", name, loc = loc) {
		return
	}
	expected := golden[start:]
	if end := strings.index(expected, "\nscene "); end >= 0 {
		expected = expected[:end + 1]
	}
	text := strings.to_string(found)
	testing.expectf(t, text == expected, "paints\n%s\nnot\n%s", text, expected, loc = loc)
}

@(test)
port__widgets__the_shapes_are_eguis :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden := string(#load("testdata/egui_shapes.txt"))
	EVERYTHING :: Rect{{-10000.0, -10000.0}, {10000.0, 10000.0}}
	Env :: struct {
		palette: Palette,
		dark:    bool,
		paint:   proc(ui: ^Ui, p: ^Palette),
	}
	Scene :: struct {
		name:  string,
		dark:  bool,
		paint: proc(ui: ^Ui, p: ^Palette),
	}
	scenes := []Scene {
		{"hairline", false, proc(ui: ^Ui, p: ^Palette) {hairline(ui, p.rule)}},
		{"chevron up", false, proc(ui: ^Ui, p: ^Palette) {_ = chevron_chip(ui, true, p)}},
		{"chevron down", true, proc(ui: ^Ui, p: ^Palette) {_ = chevron_chip(ui, false, p)}},
		{"chip", false, proc(ui: ^Ui, p: ^Palette) {_ = icon_chip(ui, "i", p, false)}},
		{"chip active", false, proc(ui: ^Ui, p: ^Palette) {_ = icon_chip(ui, "i", p, true)}},
		{"segments first", false, proc(ui: ^Ui, p: ^Palette) {
				_, _ = segmented_bar(ui, {{"a", "A"}, {"b", "B"}, {"c", "C"}}, "a", p)
			}},
		{"segments last", true, proc(ui: ^Ui, p: ^Palette) {
				_, _ = segmented_bar(ui, {{"a", "A"}, {"b", "B"}, {"c", "C"}}, "c", p)
			}},
		{"switch on", false, proc(ui: ^Ui, p: ^Palette) {
				checked := true
				_ = pill_switch(ui, &checked, p)
			}},
		{"switch off", false, proc(ui: ^Ui, p: ^Palette) {
				checked := false
				_ = pill_switch(ui, &checked, p)
			}},
		{"tile", false, proc(ui: ^Ui, p: ^Palette) {_ = tool_tile(ui, "A", false, p)}},
		{"tile active", false, proc(ui: ^Ui, p: ^Palette) {_ = tool_tile(ui, "A", true, p)}},
		{"shell", false, proc(ui: ^Ui, p: ^Palette) {
				shell := palette_shell_frame(p)
				shell.inner_margin = {10.0, 6.0}
				content := frame_begin(ui, shell)
				defer frame_end(content)
				_, _ = ui_allocate_exact_size(content, {50.0, 20.0}, .Hover)
			}},
		{"columns of a frame", false, proc(ui: ^Ui, p: ^Palette) {
				content := frame_begin(ui, {inner_margin = {12.0, 6.0}})
				defer frame_end(content)
				ui_set_width(content, 256.0)
				content.spacing.item_spacing.y = 10.0
				cols := ui_columns_begin(content, 2)
				_ = tool_tile(&cols[0], "A", false, p)
				_ = tool_tile(&cols[1], "B", true, p)
				ui_columns_end(cols)
				hairline(content, p.rule)
				{
					row := ui_horizontal(content)
					_, _ = ui_allocate_exact_size(row, {10.0, 12.0}, .Hover)
					right := ui_with_layout(row, {direction = .Right_To_Left, cross_align = .Center})
					checked := true
					_ = pill_switch(right, &checked, p)
					_ = chevron_chip(right, true, p)
				}
				{
					row := ui_horizontal_wrapped(content)
					row.spacing.item_spacing = {8.0, 8.0}
					for _ in 0 ..< 9 {
						_ = chevron_chip(row, true, p)
					}
				}
				hairline(content, p.rule)
			}},
	}
	for scene in scenes {
		env := Env{palette_make(scene.dark), scene.dark, scene.paint}
		// Four passes a refresh of the display apart are too few to fade in.
		for state in ([]string{"", ", hovered", ", fading in"}) {
			hovered := state == ", hovered"
			ctx := ui_context_create()
			defer support.arc_release(ctx)
			output: Full_Output
			for i in 0 ..< 4 {
				input := screen_input()
				if state != ", fading in" {
					input.time = f64(i)
				}
				if hovered {
					append(&input.events, Event_Pointer_Moved({20.0, 20.0}))
				}
				ui_context_begin_pass(ctx, input, context.temp_allocator)
				{
					palette_apply(&env.palette, ctx, env.dark)
					ui := area_begin(ctx, area_anchored(ctx, "target", .Left_Top, {10.0, 10.0}, .Foreground))
					defer area_end(ui)
					env.paint(ui, &env.palette)
				}
				output = ui_context_end_pass(ctx)
			}
			clickable := scene.name != "hairline" && scene.name != "shell" && scene.name != "columns of a frame"
			testing.expect_value(
				t,
				output.platform_output.cursor_icon,
				Cursor_Icon.Pointing_Hand if hovered && clickable else .Default,
			)
			expect_scene(t, golden, fmt.tprint(scene.name, state, sep = ""), &output, EVERYTHING)
		}
	}
}

@(test)
port__controls__the_instruments_shapes_are_eguis :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden := string(#load("testdata/egui_shapes.txt"))
	Scene :: struct {
		name:    string,
		pointer: Maybe([2]f32),
		edit:    proc(desk: ^Desk),
	}
	scenes := []Scene {
		{"instruments", nil, proc(desk: ^Desk) {}},
		{"instruments dark", nil, proc(desk: ^Desk) {desk.shown.dark = true}},
		{"instruments flat", nil, proc(desk: ^Desk) {desk.shown.projection = .Flat}},
		{"instruments globe at a pole", nil, proc(desk: ^Desk) {
				desk.shown.projection = .Globe
				desk.shown.north_direction = mln_style.Pole.North
			}},
		{"instruments of a floor plan", nil, proc(desk: ^Desk) {
				desk.shown.projection = .Globe
				desk.shown.projection_overridable = false
				desk.shown.north_direction = mln_style.North_Direction_Unavailable{}
				desk.shown.camera.bearing = 40.0
			}},
		{"instruments with tools", nil, proc(desk: ^Desk) {desk.controls.tools_open = true}},
		{"instruments with the camera", nil, proc(desk: ^Desk) {desk.controls.camera_open = true}},
		{"instruments with tiles", nil, proc(desk: ^Desk) {desk.controls.lod_open = true}},
		{"instruments measuring", nil, proc(desk: ^Desk) {desk.controls.perf_open = true}},
		{"instruments offline", nil, proc(desk: ^Desk) {desk.shown.network = .Offline}},
		{"instruments without a cache", nil, proc(desk: ^Desk) {desk.shown.cache_disabled = true}},
		{"instruments inspecting", nil, proc(desk: ^Desk) {desk.lab.tools.inspect = true}},
		{"instruments with label boxes", nil, proc(desk: ^Desk) {desk.lab.tools.label_boxes = true}},
		{"instruments with tile colors", nil, proc(desk: ^Desk) {desk.lab.tools.tile_colors = true}},
		{"instruments with tile borders", nil, proc(desk: ^Desk) {desk.lab.tools.tile_borders = true}},
		{"instruments under the pointer: flat", [2]f32{1246.0, 34.0}, proc(desk: ^Desk) {}},
		{"instruments under the pointer: globe", [2]f32{1246.0, 72.0}, proc(desk: ^Desk) {}},
		{"instruments under the pointer: tools", [2]f32{1246.0, 122.0}, proc(desk: ^Desk) {}},
		{"instruments under the pointer: camera", [2]f32{1246.0, 163.0}, proc(desk: ^Desk) {}},
		{"instruments under the pointer: tiles", [2]f32{1246.0, 204.0}, proc(desk: ^Desk) {}},
		{"instruments under the pointer: zoom", [2]f32{1246.0, 254.0}, proc(desk: ^Desk) {}},
		{"instruments under the pointer: compass", [2]f32{1246.0, 336.0}, proc(desk: ^Desk) {}},
		{"a box zoom", nil, proc(desk: ^Desk) {
				desk.shown.box_zoom = [2]mln_engine.Screen_Coordinate{{1270.0, 700.0}, {1210.5, 610.0}}
			}},
	}
	first: []string
	for scene in scenes {
		desk: Desk
		desk_init(&desk)
		defer desk_destroy(&desk)
		desk.shown.north_direction = f64(30.0)
		scene.edit(&desk)
		pointer, hovered := scene.pointer.?
		desk_settle(t, &desk)
		for _ in 0 ..< 2 {
			desk_pass(&desk, {Event_Pointer_Moved(pointer)} if hovered else {})
		}
		expect_scene(t, golden, scene.name, &desk.output, {{1200.0, 0.0}, {1290.0, 800.0}}, &first)
	}
}

@(test)
port__controls__the_panels_shapes_are_eguis :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden := string(#load("testdata/egui_shapes.txt"))
	DOCK :: Rect{{0.0, 0.0}, {400.0, 760.0}}
	TOOLS :: Rect{{900.0, 0.0}, {1201.0, 284.0}} // But the row whose places the texts decide.
	POPUP :: Rect{{400.0, 0.0}, {980.0, 760.0}}
	SLIDERS :: Rect{{940.0, 0.0}, {1201.0, 760.0}}
	Scene :: struct {
		name:    string,
		area:    Rect,
		pointer: Maybe([2]f32),
		edit:    proc(desk: ^Desk),
	}
	open_camera :: proc(desk: ^Desk) {
		desk.controls.camera_open = true
	}
	open_lod :: proc(desk: ^Desk) {
		desk.controls.lod_open = true
	}
	scenes := []Scene {
		{"dock closed", DOCK, nil, proc(desk: ^Desk) {desk.controls.sheet_open = false}},
		{"dock with a showcase", DOCK, nil, proc(desk: ^Desk) {}},
		{"dock with the showcases", DOCK, nil, proc(desk: ^Desk) {desk.controls.browsing_list = true}},
		{"dock with the showcases, the first hovered", DOCK, [2]f32{100.0, 130.0}, proc(desk: ^Desk) {
				desk.lab.active = nil
			}},
		{"dock with the styles", DOCK, nil, proc(desk: ^Desk) {
				desk.lab.active = nil
				desk.controls.tab = .Styles
			}},
		{"dock with the styles of a showcase", DOCK, nil, proc(desk: ^Desk) {desk.controls.tab = .Styles}},
		// The column is taller than that window.
		{"instruments in a small window", {{120.0, -400.0}, {210.0, 215.0}}, nil, proc(desk: ^Desk) {
				desk.window = {200.0, 200.0}
				desk.lab.active = nil
				desk.controls.sheet_open = false
			}},
		{"tools", TOOLS, nil, proc(desk: ^Desk) {desk.controls.tools_open = true}},
		{"popup", POPUP, nil, proc(desk: ^Desk) {}},
		{"popup without rows", POPUP, nil, proc(desk: ^Desk) {
				popup := &desk.lab.popup.(mln_example_common.Map_Popup)
				popup.rows = nil
			}},
		{"sliders", SLIDERS, nil, open_camera},
		{"sliders, the first hovered", SLIDERS, [2]f32{1000.0, 194.0}, open_camera},
		{"sliders, the first pressed", SLIDERS, [2]f32{1000.0, 194.0}, proc(desk: ^Desk) {
				open_camera(desk)
				desk.shown.dark = true
			}},
		{"searches", SLIDERS, nil, open_lod},
		{"searches, the first hovered", SLIDERS, [2]f32{1150.0, 210.0}, open_lod},
		{"searches, the second clicked", SLIDERS, [2]f32{1150.0, 280.0}, open_lod},
	}
	for scene in scenes {
		desk: Desk
		desk_init(&desk)
		defer desk_destroy(&desk)
		desk.lab = full_lab()
		desk.shown.styles[3].dark = true
		desk.shown.network = .Fast4g
		desk.shown.cache_disabled = true
		desk.controls.sheet_open = true
		scene.edit(&desk)
		desk_settle(t, &desk)
		if pointer, hovered := scene.pointer.?; hovered {
			desk_pass(&desk, {Event_Pointer_Moved(pointer)})
			down, up := click_events(pointer)
			if strings.has_suffix(scene.name, "pressed") {
				desk_pass(&desk, {down})
			} else if strings.has_suffix(scene.name, "clicked") {
				desk_pass(&desk, {down, up})
			}
		}
		desk_pass(&desk)
		expect_scene(t, golden, scene.name, &desk.output, scene.area)
	}
}

// Where Tab and the arrows take the keyboard in the real controls. The title of
// the dock gives it back at once, so Tab alone never gets past it.
@(test)
port__controls__the_keyboard_goes_where_eguis_does :: proc(t: ^testing.T) {
	testkit.begin(t)
	golden := string(#load("testdata/egui_keyboard.txt"))
	desk: Desk
	started := false
	defer if started do desk_destroy(&desk)
	line_number := 0
	for line in strings.split_lines_iterator(&golden) {
		line_number += 1
		if strings.has_prefix(line, "keys ") {
			if started {
				desk_destroy(&desk)
			}
			desk_init(&desk)
			started = true
			desk.lab = full_lab()
			desk.controls.sheet_open = true
			switch line[len("keys "):] {
			case "dock with a showcase":
			case "dock with the showcases":
				desk.controls.browsing_list = true
			case "dock with the styles":
				desk.lab.active = nil
				desk.controls.tab = .Styles
			case "tools":
				desk.controls.tools_open = true
			case "sliders":
				desk.controls.camera_open = true
			case:
				testing.expectf(t, false, "a scene without a desk: %s", line)
			}
			desk_settle(t, &desk)
			continue
		}
		key: Event_Key
		switch line[0] {
		case 't':
			key = {
				key     = .Tab,
				pressed = true,
			}
		case 'T':
			key = {
				key       = .Tab,
				pressed   = true,
				modifiers = {.Shift},
			}
		case 'l':
			key = {
				key     = .Arrow_Left,
				pressed = true,
			}
		case 'r':
			key = {
				key     = .Arrow_Right,
				pressed = true,
			}
		case 'u':
			key = {
				key     = .Arrow_Up,
				pressed = true,
			}
		case 'd':
			key = {
				key     = .Arrow_Down,
				pressed = true,
			}
		}
		events := []Event{key}
		desk_pass(&desk, events[:0] if line[0] == '.' else events, seconds = 0.2)

		focused: Maybe([2]f32)
		for widget in desk.ctx.focus.widgets {
			if widget.id == desk.ctx.focus.id {
				focused = widget.rect.min
			}
		}
		expected: Maybe([2]f32)
		if line[2:] != "-" {
			numbers := strings.fields(line[2:], context.temp_allocator)
			x, _ := strconv.parse_f32(numbers[0])
			y, _ := strconv.parse_f32(numbers[1])
			expected = [2]f32{x, y}
		}
		at, some := focused.?
		egui_at, egui_some := expected.?
		// What is as wide as its text, or beside such a text, is a little off.
		off := linalg.abs(at - egui_at)
		if !testing.expectf(
			t,
			some == egui_some && off.x <= 20.0 && off.y <= 3.0,
			"line %d, %s: the keyboard is at %v",
			line_number,
			line,
			focused,
		) {
			return
		}
	}
	testing.expect(t, line_number > 80)
}
