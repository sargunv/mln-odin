package mln_engine

import "base:runtime"
import "core:strings"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// What a map reports to its owner: camera changes, loading, frames, and
// the activity of its style, glyphs and tiles. The map queues the events,
// and its owner drains them with `map_drain_events`.

Camera_Change_Mode :: enum u32 {
	Immediate,
	Animated,
}

// What moved the camera, as the C API's
// `mln_camera_change_source` reports it.
// derive(Debug)
Camera_Change_Source :: enum u32 {
	// A camera command outside a gesture, or the map itself, as when a
	// resize keeps the camera within its bounds.
	Command,
	// A camera command with a `Gesture_Phase` other than `None`.
	Gesture,
	// The momentum, and the snaps, that a gesture's end started.
	Momentum,
}

// The parts of the camera that a gesture, or its momentum, moves, as
// `Gesture_Options` names them. A part that a limit holds, such as the zoom
// at its maximum, still reports that the gesture moves it. A zoom, a rotation
// or a tilt about an anchor also moves the center to keep the anchor in
// place, but reports only its own part.
Camera_Parts :: struct {
	// The center moves with the map's content, as a drag does.
	pan:     bool,
	zoom:    bool,
	bearing: bool,
	pitch:   bool,
}

@(require_results)
camera_parts_is_empty :: proc(self: Camera_Parts) -> bool {
	return self == Camera_Parts{}
}

// The parts that either names.
@(require_results)
camera_parts_bitor :: proc(self, other: Camera_Parts) -> Camera_Parts {
	return {
		pan = self.pan || other.pan,
		zoom = self.zoom || other.zoom,
		bearing = self.bearing || other.bearing,
		pitch = self.pitch || other.pitch,
	}
}

// Whether a gesture or camera transition is running.
Camera_Motion_State :: struct {
	// Whether a gesture, or the glide, spring or snap after it, is in
	// progress.
	gesture_in_progress:    bool,
	// Whether any camera command is still animating.
	transition_in_progress: bool,
}

// A camera change: whether it jumps or animates, what made it, for a gesture
// or a momentum what it moves, and the camera's motion state as of the event.
//
// `Map_Event_Camera_Will_Change` reports the command that starts. Each
// `Map_Event_Camera_Did_Change` ends one command and reports that command's
// source, so a frame that ends a command started by a gesture reports
// `Gesture` even while a momentum keeps moving the camera.
Camera_Change :: struct {
	mode:                   Camera_Change_Mode,
	source:                 Camera_Change_Source,
	// Empty for `Camera_Change_Source.Command`.
	parts:                  Camera_Parts,
	// Whether a gesture, or its momentum, is in progress as of this event.
	gesture_in_progress:    bool,
	// Whether any camera command is still animating as of this event.
	transition_in_progress: bool,
}

// What a frame drew, and whether another follows. Free it with
// `render_frame_status_destroy`.
Render_Frame_Status :: struct {
	mode:              Render_Mode,
	// In continuous mode, the map changes after this frame without new
	// commands: a transition runs, or the symbols wait for a placement
	// (`Map.repaint_at`).
	needs_repaint:     bool,
	placement_changed: bool,
	// The render context's counters after this frame: per-frame ones such
	// as `num_draw_calls` count this frame, running ones such as
	// `total_draw_calls` and `num_frames` count every frame so far.
	rendering_stats:   ^mln_gfx.Shared_Rendering_Stats, // Strong.
}

// A copy that shares the counters. Free it with `render_frame_status_destroy`.
@(require_results)
render_frame_status_clone :: proc(self: ^Render_Frame_Status) -> Render_Frame_Status {
	clone := self^
	clone.rendering_stats = support.arc_clone(self.rendering_stats)
	return clone
}

render_frame_status_destroy :: proc(self: ^Render_Frame_Status) {
	support.arc_release(self.rendering_stats)
	self^ = {}
}

// The counters compare by value.
@(require_results)
render_frame_status_equal :: proc(a, b: ^Render_Frame_Status) -> bool {
	if a.mode != b.mode || a.needs_repaint != b.needs_repaint || a.placement_changed != b.placement_changed {
		return false
	}
	if a.rendering_stats == nil || b.rendering_stats == nil {
		return a.rendering_stats == b.rendering_stats
	}
	// Copies, so that a NaN differs from itself also where both share the
	// counters.
	x, y := a.rendering_stats.rendering_stats, b.rendering_stats.rendering_stats
	return x == y
}

// An event of a map. The variants match the C API's
// `mln_runtime_event_type` values for maps.
//
// The render events come in continuous mode only. A static map reports
// its still images through the callback of `map_render_still`.
//
// An event owns its strings, errors, font stacks and sprites, all from one
// allocator, which `map_event_clone` and `map_event_destroy` take.
Map_Event :: union #no_nil {
	// A camera command starts.
	Map_Event_Camera_Will_Change,
	// An animated camera command moved the camera.
	Map_Event_Camera_Is_Changing,
	// A camera command ended.
	Map_Event_Camera_Did_Change,
	// A gesture or its momentum reached a feedback point.
	Camera_Notch,
	// Whether a gesture or animated camera transition is in progress changed.
	Map_Event_Camera_Motion_Changed,
	// The style loaded and the map applied its default camera, unless a
	// camera command came first.
	Map_Event_Style_Loaded,
	// The map started loading a new style.
	Map_Event_Loading_Started,
	// The map rendered everything that the style it started loading needs.
	Map_Event_Loading_Finished,
	// The style failed to load.
	Map_Event_Loading_Failed,
	// A complete frame of the map's last update drew: everything has
	// loaded, no transition runs, and no frame follows until something
	// changes the map.
	Map_Event_Idle,
	// A frame failed on the GPU, and lacks what failed. The still image it
	// was drawn for fails with the error. A continuous map reports a run of
	// failed frames once, and soon draws again, in case the failure passes.
	Map_Event_Render_Error,
	Map_Event_Render_Frame_Started,
	// The renderer finished a frame.
	Render_Frame_Status,
	// The renderer is about to draw the first frame of the map.
	Map_Event_Render_Map_Started,
	// The renderer drew a frame with everything loaded, the first since the map
	// started loading its style.
	Render_Mode,
	// A layer uses an image that the style lacks. Adding it to the style
	// lays out the layer again.
	Map_Event_Style_Image_Missing,
	// A tile of the source `source_id` went through `op`.
	Map_Event_Tile_Action,
	// A style source changed its description, as when its TileJSON
	// arrives or its GeoJSON data is replaced. The map's style already
	// holds the change.
	Map_Event_Source_Changed,
	Map_Event_Glyphs_Requested,
	Map_Event_Glyphs_Loaded,
	// A glyph range of a font stack failed to load or parse.
	Map_Event_Glyphs_Error,
	// The style requested a sprite. nil stands for a style without one.
	Map_Event_Sprite_Requested,
	// A sprite's image and JSON loaded and parsed. nil stands for a
	// style without a sprite.
	Map_Event_Sprite_Loaded,
	// A sprite's image or JSON failed to load, or the sprite failed to
	// parse. nil stands for a sprite URL that no file source serves.
	Map_Event_Sprite_Error,
}

Map_Event_Camera_Will_Change :: distinct Camera_Change

Map_Event_Camera_Is_Changing :: distinct Camera_Motion_State

Map_Event_Camera_Did_Change :: distinct Camera_Change

Map_Event_Camera_Motion_Changed :: distinct Camera_Motion_State

Map_Event_Style_Loaded :: struct {}

Map_Event_Loading_Started :: struct {}

Map_Event_Loading_Finished :: struct {}

Map_Event_Loading_Failed :: struct {
	error: mln_style.Style_Load_Error, // Owned.
}

Map_Event_Idle :: struct {}

// Owned.
Map_Event_Render_Error :: distinct mln_style.Error

Map_Event_Render_Frame_Started :: struct {}

Map_Event_Render_Map_Started :: struct {}

Map_Event_Style_Image_Missing :: struct {
	id: string, // Owned.
}

Map_Event_Tile_Action :: struct {
	op:        Tile_Operation,
	id:        Data_Tile_ID,
	source_id: string, // Owned.
}

Map_Event_Source_Changed :: struct {
	source_id: string, // Owned.
}

Map_Event_Glyphs_Requested :: struct {
	font_stack: Font_Stack, // Owned.
	range:      Glyph_Range,
}

Map_Event_Glyphs_Loaded :: struct {
	font_stack: Font_Stack, // Owned.
	range:      Glyph_Range,
}

Map_Event_Glyphs_Error :: struct {
	font_stack: Font_Stack, // Owned.
	range:      Glyph_Range,
	error:      mln_style.Error, // Owned.
}

Map_Event_Sprite_Requested :: struct {
	sprite: Maybe(mln_style.Sprite), // Owned.
}

Map_Event_Sprite_Loaded :: struct {
	sprite: Maybe(mln_style.Sprite), // Owned.
}

Map_Event_Sprite_Error :: struct {
	sprite: Maybe(mln_style.Sprite), // Owned.
	error:  mln_style.Error, // Owned.
}

// Returns memory from `allocator`; free it with `map_event_destroy`.
@(require_results)
map_event_clone :: proc(self: ^Map_Event, allocator := context.allocator) -> Map_Event {
	switch &event in self {
	case Map_Event_Camera_Will_Change,
	     Map_Event_Camera_Is_Changing,
	     Map_Event_Camera_Did_Change,
	     Camera_Notch,
	     Map_Event_Camera_Motion_Changed,
	     Map_Event_Style_Loaded,
	     Map_Event_Loading_Started,
	     Map_Event_Loading_Finished,
	     Map_Event_Idle,
	     Map_Event_Render_Frame_Started,
	     Map_Event_Render_Map_Started,
	     Render_Mode:
		return self^
	case Map_Event_Loading_Failed:
		return Map_Event_Loading_Failed{mln_style.style_load_error_clone(event.error, allocator)}
	case Map_Event_Render_Error:
		return Map_Event_Render_Error(mln_style.error_clone(mln_style.Error(event), allocator))
	case Render_Frame_Status:
		return render_frame_status_clone(&event)
	case Map_Event_Style_Image_Missing:
		return Map_Event_Style_Image_Missing{strings.clone(event.id, allocator)}
	case Map_Event_Tile_Action:
		return Map_Event_Tile_Action{event.op, event.id, strings.clone(event.source_id, allocator)}
	case Map_Event_Source_Changed:
		return Map_Event_Source_Changed{strings.clone(event.source_id, allocator)}
	case Map_Event_Glyphs_Requested:
		return Map_Event_Glyphs_Requested{font_stack_clone(&event.font_stack, allocator), event.range}
	case Map_Event_Glyphs_Loaded:
		return Map_Event_Glyphs_Loaded{font_stack_clone(&event.font_stack, allocator), event.range}
	case Map_Event_Glyphs_Error:
		return Map_Event_Glyphs_Error {
			font_stack_clone(&event.font_stack, allocator),
			event.range,
			mln_style.error_clone(event.error, allocator),
		}
	case Map_Event_Sprite_Requested:
		return Map_Event_Sprite_Requested{maybe_sprite_clone(&event.sprite, allocator)}
	case Map_Event_Sprite_Loaded:
		return Map_Event_Sprite_Loaded{maybe_sprite_clone(&event.sprite, allocator)}
	case Map_Event_Sprite_Error:
		return Map_Event_Sprite_Error {
			maybe_sprite_clone(&event.sprite, allocator),
			mln_style.error_clone(event.error, allocator),
		}
	}
	return {}
}

// `allocator` is the one that the event's memory came from.
map_event_destroy :: proc(self: ^Map_Event, allocator := context.allocator) {
	switch &event in self {
	case Map_Event_Camera_Will_Change,
	     Map_Event_Camera_Is_Changing,
	     Map_Event_Camera_Did_Change,
	     Camera_Notch,
	     Map_Event_Camera_Motion_Changed,
	     Map_Event_Style_Loaded,
	     Map_Event_Loading_Started,
	     Map_Event_Loading_Finished,
	     Map_Event_Idle,
	     Map_Event_Render_Frame_Started,
	     Map_Event_Render_Map_Started,
	     Render_Mode:
	case Map_Event_Loading_Failed:
		mln_style.style_load_error_destroy(&event.error, allocator)
	case Map_Event_Render_Error:
		mln_style.error_destroy((^mln_style.Error)(&event), allocator)
	case Render_Frame_Status:
		render_frame_status_destroy(&event)
	case Map_Event_Style_Image_Missing:
		delete(event.id, allocator)
	case Map_Event_Tile_Action:
		delete(event.source_id, allocator)
	case Map_Event_Source_Changed:
		delete(event.source_id, allocator)
	case Map_Event_Glyphs_Requested:
		font_stack_destroy(&event.font_stack)
	case Map_Event_Glyphs_Loaded:
		font_stack_destroy(&event.font_stack)
	case Map_Event_Glyphs_Error:
		font_stack_destroy(&event.font_stack)
		mln_style.error_destroy(&event.error, allocator)
	case Map_Event_Sprite_Requested:
		maybe_sprite_destroy(&event.sprite, allocator)
	case Map_Event_Sprite_Loaded:
		maybe_sprite_destroy(&event.sprite, allocator)
	case Map_Event_Sprite_Error:
		maybe_sprite_destroy(&event.sprite, allocator)
		mln_style.error_destroy(&event.error, allocator)
	}
	self^ = {}
}

// Returns memory from `allocator`; free it with `maybe_sprite_destroy`.
@(private)
@(require_results)
maybe_sprite_clone :: proc(self: ^Maybe(mln_style.Sprite), allocator: runtime.Allocator) -> Maybe(mln_style.Sprite) {
	sprite, ok := &self.?
	if !ok {
		return nil
	}
	return mln_style.sprite_clone(sprite, allocator)
}

// Frees the strings, which came from `allocator`, and leaves nil.
@(private)
maybe_sprite_destroy :: proc(self: ^Maybe(mln_style.Sprite), allocator: runtime.Allocator) {
	if sprite, ok := &self.?; ok {
		mln_style.sprite_destroy(sprite, allocator)
	}
	self^ = nil
}
