#+test
#+private file
package mln_engine

import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import "mln:support/testkit"

@(test)
render__events__tests__merge_takes_now_over_the_earlier_instant_over_idle :: proc(t: ^testing.T) {
	testkit.begin(t)
	early := mln_style.clock_now(nil)
	late := time.tick_add(early, time.Second)

	testing.expect_value(t, repaint_merge(Repaint_Idle{}, Repaint_Idle{}), Repaint_Idle{})
	testing.expect_value(t, repaint_merge(Repaint_Idle{}, Repaint_At(late)), Repaint_At(late))
	testing.expect_value(t, repaint_merge(Repaint_At(late), Repaint_Idle{}), Repaint_At(late))
	testing.expect_value(t, repaint_merge(Repaint_At(late), Repaint_At(early)), Repaint_At(early))
	testing.expect_value(t, repaint_merge(Repaint_At(early), Repaint_At(late)), Repaint_At(early))
	testing.expect_value(t, repaint_merge(Repaint_At(early), Repaint_Now{}), Repaint_Now{})
	testing.expect_value(t, repaint_merge(Repaint_Now{}, Repaint_At(early)), Repaint_Now{})
	testing.expect_value(t, repaint_merge(Repaint_Now{}, Repaint_Idle{}), Repaint_Now{})
}

@(test)
port__render__events__a_plugins_request_is_now_over_its_deadline :: proc(t: ^testing.T) {
	testkit.begin(t)
	at := mln_style.clock_now(nil)
	testing.expect_value(t, repaint_from_plugin(true, at), Repaint_Now{})
	testing.expect_value(t, repaint_from_plugin(false, at), Repaint_At(at))
	testing.expect_value(t, repaint_from_plugin(false, nil), Repaint_Idle{})
}

// The text of `event`, the addresses of what it shares included.
event_text :: proc(event: ^Renderer_Event) -> string {
	b := strings.builder_make(context.temp_allocator)
	switch &v in event {
	case Renderer_Event_Invalidate,
	     Renderer_Event_Render_Map_Started,
	     Renderer_Event_Render_Frame_Started,
	     Renderer_Event_Render_Map_Finished:
		fmt.sbprintf(&b, "%v", v)
	case Renderer_Event_Resource_Error:
		mln_style.error_format(&b, mln_style.Error(v))
	case Renderer_Event_Still_Image_Failed:
		fmt.sbprintf(&b, "%d ", v.request)
		mln_style.error_format(&b, v.error)
	case Renderer_Event_Render_Frame_Finished:
		fmt.sbprintf(&b, "%v %v %v ", v.mode, v.repaint, v.placement_changed)
		fmt.sbprintf(&b, "%d %d %p ", v.still_image, v.update_id, v.stats)
		mln_style.error_format(&b, v.error)
	case Renderer_Event_Terrain_Elevation:
		fmt.sbprintf(&b, "%p", (^Elevation)(v))
	case string:
		strings.write_string(&b, v)
	case [dynamic]string:
		fmt.sbprintf(&b, "%v", v)
	case Renderer_Event_Glyphs_Requested:
		fmt.sbprintf(&b, "requested %v %v", v.font_stack, v.range)
	case Renderer_Event_Glyphs_Loaded:
		fmt.sbprintf(&b, "loaded %v %v", v.font_stack, v.range)
	case Renderer_Event_Glyphs_Error:
		fmt.sbprintf(&b, "%v %v ", v.font_stack, v.range)
		mln_style.error_format(&b, v.error)
	case Renderer_Event_Tile_Action:
		fmt.sbprintf(&b, "%v %v %s", v.op, v.id, v.source_id)
	}
	return strings.to_string(b)
}

// A copy of an event is the same event, lives on after it, and shares the
// counters and the ground.
@(test)
port__render__events__a_copied_event_owns_what_it_holds :: proc(t: ^testing.T) {
	testkit.begin(t)
	allocator := support.process_allocator()
	Ground :: struct {
		using arc: support.Arc,
		elevation: Elevation,
	}
	ground := support.arc_create(Ground{})
	defer support.arc_release(ground)
	ground.elevation.owner = &ground.arc
	stats := mln_gfx.shared_rendering_stats_create({})
	defer support.arc_release(stats)

	failed :: proc(message: string) -> mln_style.Error {
		return mln_style.error_clone(mln_style.error_failed(message), support.process_allocator())
	}
	names :: proc(names: ..string) -> [dynamic]string {
		list := make([dynamic]string, support.process_allocator())
		for name in names {
			append(&list, strings.clone(name, support.process_allocator()))
		}
		return list
	}
	range := Glyph_Range {
		first  = 0,
		second = 255,
		font   = 1,
	}
	events := [?]Renderer_Event {
		Renderer_Event_Invalidate{},
		Renderer_Event_Resource_Error(failed("a")),
		Renderer_Event_Still_Image_Failed{3, failed("b")},
		Renderer_Event_Render_Map_Started{},
		Renderer_Event_Render_Frame_Started{},
		Renderer_Event_Render_Frame_Finished {
			mode = .Full,
			repaint = Repaint_Now{},
			placement_changed = true,
			still_image = 4,
			update_id = 5,
			stats = support.arc_clone(stats),
			error = failed("c"),
		},
		Renderer_Event_Render_Frame_Finished{},
		Renderer_Event_Terrain_Elevation(elevation_retain(&ground.elevation)),
		Renderer_Event_Terrain_Elevation(nil),
		Renderer_Event_Render_Map_Finished{},
		strings.clone("d", allocator),
		names("e", "f"),
		Renderer_Event_Glyphs_Requested{names("g", "h"), range},
		Renderer_Event_Glyphs_Loaded{names("i"), range},
		Renderer_Event_Glyphs_Error{names("j"), range, failed("k")},
		Renderer_Event_Tile_Action {
			op = .Load_From_Cache,
			id = {overscaled_z = 1, canonical = {z = 1, x = 1}},
			source_id = strings.clone("l", allocator),
		},
	}
	for &event, i in events {
		copied := renderer_event_clone(&event)
		text := event_text(&event)
		if _, ok := event.(Renderer_Event_Terrain_Elevation); ok && i == 7 {
			testing.expect_value(t, support.arc_strong_count(ground), 3)
		}
		if _, ok := event.(Renderer_Event_Render_Frame_Finished); ok && i == 5 {
			testing.expect_value(t, support.arc_strong_count(stats), 3)
		}
		renderer_event_destroy(&event)
		_, is_zero := event.(Renderer_Event_Invalidate)
		testing.expect(t, is_zero)
		testing.expect_value(t, event_text(&copied), text)
		renderer_event_destroy(&copied)
	}
	testing.expect_value(t, support.arc_strong_count(ground), 1)
	testing.expect_value(t, support.arc_strong_count(stats), 1)
}
