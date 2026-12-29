package mln_engine

import "core:strings"
import "core:time"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// What a renderer reports to the map it renders: frames, resource errors,
// missing images, glyph and tile activity. The renderer pushes the events
// into the map's `Renderer_Events` queue, and the map handles them when it
// drains the queue.

// derive(Debug)
Render_Mode :: enum u32 {
	Partial,
	Full,
}

// When the map next changes without a new command.
//
// The zero value is `Repaint_Idle`.
Repaint :: union #no_nil {
	Repaint_Idle,
	Repaint_Now,
	Repaint_At,
}

// Nothing changes until a command or an arriving resource asks for a frame.
Repaint_Idle :: struct {}

// Transitions or animations still run: the next frame follows at once.
Repaint_Now :: struct {}

// The map changes next on its own at this instant: a layer's deadline, a
// drape's settle or pool cleanup, or a symbol placement.
Repaint_At :: distinct time.Tick

// The request of a plugin's evaluation: `Repaint_Now` when it needs a
// repaint, else `Repaint_At` its deadline if it has one.
@(require_results)
repaint_from_plugin :: proc(needs_repaint: bool, at: Maybe(time.Tick)) -> Repaint {
	if needs_repaint {
		return Repaint_Now{}
	}
	if deadline, ok := at.?; ok {
		return Repaint_At(deadline)
	}
	return Repaint_Idle{}
}

// The request that is due first: `Repaint_Now` over any instant, the earlier
// of two instants, and `Repaint_Idle` for neither.
@(require_results)
repaint_merge :: proc(self, other: Repaint) -> Repaint {
	switch a in self {
	case Repaint_Now:
		return a
	case Repaint_At:
		switch b in other {
		case Repaint_Now:
			return b
		case Repaint_At:
			return b if tick_before(time.Tick(b), time.Tick(a)) else a
		case Repaint_Idle:
			return a
		}
	case Repaint_Idle:
	}
	return other
}

// An event of a renderer.
//
// A renderer on another thread than its map sends it the events, so what an
// event owns comes from `support.process_allocator()`. Copy one with
// `renderer_event_clone` and free it with `renderer_event_destroy`. Crosses
// threads.
Renderer_Event :: union #no_nil {
	Renderer_Event_Invalidate,
	Renderer_Event_Resource_Error,
	Renderer_Event_Still_Image_Failed,
	Renderer_Event_Render_Map_Started,
	Renderer_Event_Render_Frame_Started,
	Renderer_Event_Render_Frame_Finished,
	Renderer_Event_Terrain_Elevation,
	Renderer_Event_Render_Map_Finished,
	// A missing image: a layer uses an image that the style lacks. The renderer
	// lays out without it until an update adds it. Owned.
	string,
	// Unused images: these were requested before, and no layer uses them
	// anymore. Owned, as is each id.
	[dynamic]string,
	Renderer_Event_Glyphs_Requested,
	Renderer_Event_Glyphs_Loaded,
	Renderer_Event_Glyphs_Error,
	Renderer_Event_Tile_Action,
}

// The renderer needs a new frame, as when a tile arrived.
Renderer_Event_Invalidate :: struct {}

// A resource failed to load or parse. Owned.
Renderer_Event_Resource_Error :: distinct mln_style.Error

// The session failed while this still image was waiting for a frame.
Renderer_Event_Still_Image_Failed :: struct {
	request: Still_Image_Id,
	error:   mln_style.Error, // Owned.
}

// The renderer is about to draw its first frame.
Renderer_Event_Render_Map_Started :: struct {}

// The renderer is about to draw a frame.
Renderer_Event_Render_Frame_Started :: struct {}

// The renderer drew a frame.
Renderer_Event_Render_Frame_Finished :: struct {
	// `.Full` when everything the frame shows has loaded and its camera stood
	// as it would on the terrain's current ground
	// (`Update_Parameters.elevation`), though some of it may have failed to
	// draw (`error`).
	mode:              Render_Mode,
	// What the map does next without a command: `Repaint_Now` while
	// transitions still run, `Repaint_At` when it changes next on its own: a
	// layer's deadline, a drape's settle or pool cleanup, or placement.
	repaint:           Repaint,
	placement_changed: bool,
	// The still image request of the update that the frame drew, or 0 when the
	// update requested none. Only a frame of the request's own updates
	// completes it, not one of an earlier update that a renderer on another
	// thread drew late.
	still_image:       Still_Image_Id,
	// The `update_id` of the update that the frame drew
	// (`Update_Parameters.update_id`).
	update_id:         Update_Id,
	// The context's counters after the frame.
	stats:             ^mln_gfx.Shared_Rendering_Stats, // Strong.
	// Why the frame failed on the GPU, if it did (`Drawn_Frame.error`): its
	// image lacks what failed.
	error:             mln_style.Error, // Owned.
}

// The ground of the terrain changed: the tiles that draw it, or the DEM data
// they read; or it comes again for an update that carried a ground that differs
// from it at the view's center. nil once terrain stops drawing, and for an
// update that carries a ground while terrain doesn't draw. It comes before the
// frame of its update finishes. The map's camera stands on it, and the map
// answers it with an update that carries it (`Update_Parameters.elevation`),
// which a still image waits for. Strong.
Renderer_Event_Terrain_Elevation :: distinct ^Elevation

// The renderer drew its first frame with everything loaded.
Renderer_Event_Render_Map_Finished :: struct {}

Renderer_Event_Glyphs_Requested :: struct {
	font_stack: Font_Stack, // Owned.
	range:      Glyph_Range,
}

Renderer_Event_Glyphs_Loaded :: struct {
	font_stack: Font_Stack, // Owned.
	range:      Glyph_Range,
}

// A glyph range of a font stack failed to load or parse.
Renderer_Event_Glyphs_Error :: struct {
	font_stack: Font_Stack, // Owned.
	range:      Glyph_Range,
	error:      mln_style.Error, // Owned.
}

// A tile of the source `source_id` went through `op`: a request, a response,
// the start or end of its parse, an error or a cancel.
Renderer_Event_Tile_Action :: struct {
	op:        Tile_Operation,
	id:        Data_Tile_ID,
	source_id: string, // Owned.
}

// Copies the strings and errors, and shares the counters and the ground.
// Returns memory from `support.process_allocator()`; free it with
// `renderer_event_destroy`.
@(require_results)
renderer_event_clone :: proc(self: ^Renderer_Event) -> Renderer_Event {
	allocator := support.process_allocator()
	switch &event in self {
	case Renderer_Event_Invalidate,
	     Renderer_Event_Render_Map_Started,
	     Renderer_Event_Render_Frame_Started,
	     Renderer_Event_Render_Map_Finished:
	case Renderer_Event_Resource_Error:
		return Renderer_Event_Resource_Error(mln_style.error_clone(mln_style.Error(event), allocator))
	case Renderer_Event_Still_Image_Failed:
		return Renderer_Event_Still_Image_Failed {
			request = event.request,
			error = mln_style.error_clone(event.error, allocator),
		}
	case Renderer_Event_Render_Frame_Finished:
		finished := event
		finished.stats = support.arc_clone(event.stats)
		finished.error = mln_style.error_clone(event.error, allocator)
		return finished
	case Renderer_Event_Terrain_Elevation:
		return Renderer_Event_Terrain_Elevation(elevation_retain((^Elevation)(event)))
	case string:
		return strings.clone(event, allocator)
	case [dynamic]string:
		return font_stack_clone(&event, allocator) // A `Font_Stack` is a list of strings too.
	case Renderer_Event_Glyphs_Requested:
		return Renderer_Event_Glyphs_Requested {
			font_stack = font_stack_clone(&event.font_stack, allocator),
			range = event.range,
		}
	case Renderer_Event_Glyphs_Loaded:
		return Renderer_Event_Glyphs_Loaded {
			font_stack = font_stack_clone(&event.font_stack, allocator),
			range = event.range,
		}
	case Renderer_Event_Glyphs_Error:
		return Renderer_Event_Glyphs_Error {
			font_stack = font_stack_clone(&event.font_stack, allocator),
			range = event.range,
			error = mln_style.error_clone(event.error, allocator),
		}
	case Renderer_Event_Tile_Action:
		return Renderer_Event_Tile_Action {
			op = event.op,
			id = event.id,
			source_id = strings.clone(event.source_id, allocator),
		}
	}
	return self^
}

// Frees what the event owns, which came from `support.process_allocator()`.
renderer_event_destroy :: proc(self: ^Renderer_Event) {
	allocator := support.process_allocator()
	switch &event in self {
	case Renderer_Event_Invalidate,
	     Renderer_Event_Render_Map_Started,
	     Renderer_Event_Render_Frame_Started,
	     Renderer_Event_Render_Map_Finished:
	case Renderer_Event_Resource_Error:
		err := mln_style.Error(event)
		mln_style.error_destroy(&err, allocator)
	case Renderer_Event_Still_Image_Failed:
		mln_style.error_destroy(&event.error, allocator)
	case Renderer_Event_Render_Frame_Finished:
		support.arc_release(event.stats)
		mln_style.error_destroy(&event.error, allocator)
	case Renderer_Event_Terrain_Elevation:
		elevation_release((^Elevation)(event))
	case string:
		delete(event, allocator)
	case [dynamic]string:
		font_stack_destroy(&event) // A `Font_Stack` is a list of strings too.
	case Renderer_Event_Glyphs_Requested:
		font_stack_destroy(&event.font_stack)
	case Renderer_Event_Glyphs_Loaded:
		font_stack_destroy(&event.font_stack)
	case Renderer_Event_Glyphs_Error:
		font_stack_destroy(&event.font_stack)
		mln_style.error_destroy(&event.error, allocator)
	case Renderer_Event_Tile_Action:
		delete(event.source_id, allocator)
	}
	self^ = {}
}

// The queue a renderer pushes its events to. Its `destroy_t` is
// `renderer_event_destroy`.
Renderer_Events :: Event_Queue(Renderer_Event)
