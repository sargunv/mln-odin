package mln_engine

import "base:intrinsics"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// Monotonic invalidation counters for host-dependent expression functions
// (`mln_style.Dependency.Host`), tracked globally (`all`) and per function name.
//
// Made by `host_expression_epochs_default`; free one with
// `host_expression_epochs_destroy`. `arc` is zero when it is held by value.
Host_Expression_Epochs :: struct {
	using arc: support.Arc,
	all:       u64,
	by_name:   mln_style.Sorted_Map(string, u64), // Owned, as are its keys.
}

// No function invalidated yet. The names inserted into `by_name` come from
// `allocator`, as its memory does; free it with
// `host_expression_epochs_destroy`.
@(require_results)
host_expression_epochs_default :: proc(allocator := context.allocator) -> Host_Expression_Epochs {
	return {
		by_name = mln_style.sorted_map_make(
			string,
			u64,
			mln_style.value_object_destroy_key,
			nil,
			allocator = allocator,
		),
	}
}

// A copy held by value. Returns memory from `allocator`; free it with
// `host_expression_epochs_destroy`.
@(require_results)
host_expression_epochs_clone :: proc(
	self: ^Host_Expression_Epochs,
	allocator := context.allocator,
) -> Host_Expression_Epochs {
	return {
		all = self.all,
		by_name = mln_style.sorted_map_clone(&self.by_name, mln_style.value_object_clone_key, nil, allocator),
	}
}

// Leaves the zero value but for `arc`.
host_expression_epochs_destroy :: proc(self: ^Host_Expression_Epochs) {
	mln_style.sorted_map_destroy(&self.by_name)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// Whether both have the same counters, for the same names.
@(require_results)
host_expression_epochs_equal :: proc(a, b: ^Host_Expression_Epochs) -> bool {
	return a.all == b.all && mln_style.sorted_map_equal(&a.by_name, &b.by_name)
}

// Identifies a still image request among its map's, which number them from 1
// in the order they're made: each new one retries the resources that failed
// to load.
//
// Never 0, which stands for no request.
Still_Image_Id :: distinct u64

// The request after `last`, or the first for 0.
@(private)
still_image_id_after :: proc(last: Still_Image_Id) -> Still_Image_Id {
	if last == 0 {
		return Still_Image_Id(1)
	}
	return intrinsics.saturating_add(last, 1)
}

// Identifies an update among its map's, which number them from 1 in the
// order they're made. The default, the zero value, is the 0 before the first.
Update_Id :: distinct u64

// The update after this one.
@(private)
update_id_next :: proc(self: Update_Id) -> Update_Id {
	return self + 1
}

// What the map hands its renderer to draw. The map and a renderer on another
// thread share an update. `arc` is zero when it is held by value.
//
// Copy one with `update_parameters_clone`; free one with
// `update_parameters_destroy`. Crosses threads.
Update_Parameters :: struct {
	using arc:                 support.Arc,
	style_loaded:              bool,
	mode:                      Map_Mode,
	pixel_ratio:               f32,
	// The frame's time; nil in still modes, which have no clock and show
	// every transition and fade as ended.
	time_point:                Maybe(time.Tick),
	// The view the frame shows.
	view:                      View, // Owned.
	// The map's zoom range, which the sources load tiles within.
	min_zoom:                  f64,
	max_zoom:                  f64,
	// Whether a gesture or an animation moves the camera, which the frame
	// draws for speed rather than crispness.
	camera_moving:             bool,

	// The version of the style to draw. A renderer compares it with the
	// version it drew last (`mln_style.Style_Diff`).
	style:                     ^mln_style.Shared_Style, // Strong.
	// Latest published content of the dynamic images in this style.
	image_frames:              ^Shared_Image_Frames, // Strong.
	// Latest published frames of dynamic image sources in this style.
	image_source_frames:       ^Shared_Image_Frames, // Strong.
	// The faces that the style's text draws with: the style's own `font-faces`,
	// then the app's fallback faces (`style_font_faces`). May be nil.
	font_faces:                ^Shared_Font_Faces, // Strong.
	sprite_loaded:             bool,
	// The map's feature state. Each render source takes its own, in place
	// of what it held.
	feature_states:            ^Shared_Feature_States_By_Source, // Strong.
	// May be nil.
	file_source:               ^File_Source, // Strong.
	prefetch_zoom_delta:       u8,

	// The still image request that the update renders for, or 0.
	still_image:               Still_Image_Id,
	// Identifies the update among its map's. A frame's report names the
	// update it drew (`Renderer_Event_Render_Frame_Finished`).
	update_id:                 Update_Id,
	cross_source_collisions:   bool,
	// The map's `Map_Options.fade_duration`.
	fade_duration:             Maybe(time.Duration),
	// Whether symbols and patterns fade: once the map went idle, so what
	// it shows first doesn't fade in.
	fades:                     bool,
	// How the map draws its terrain.
	terrain:                   Terrain_Options,
	// The terrain's ground that `view` stands on: the snapshot of it that the
	// renderer last reported (`Renderer_Event_Terrain_Elevation`) and the map
	// applied, or nil. A frame is complete only when this is the renderer's
	// current snapshot, the same pointer, or both are nil. A still image draws
	// no other.
	elevation:                 ^Elevation, // Strong.
	tile_lod_zoom_tolerance:   f64,
	tile_lod_zoom_shift:       f64,

	// How finely tiles are subdivided: the style projection's granularity
	// while `view` shows any of the sphere, none while it draws plain
	// Mercator.
	subdivision_granularity:   mln_style.Subdivision_Granularity_Setting,
	// Invalidation epochs for `mln_style.Dependency.Host` expression functions.
	host_expression_epochs:    ^Host_Expression_Epochs, // Strong.
	// The color the main render pass clears to before drawing sky and layers.
	clear_color:               mln_style.Color,
	// The samples per pixel asked for the main render pass, 1 without
	// multisample antialiasing.
	antialiasing_sample_count: u32,
}

// A copy held by value, whose references are new strong ones. Free it with
// `update_parameters_destroy`.
@(require_results)
update_parameters_clone :: proc(self: ^Update_Parameters) -> Update_Parameters {
	clone := self^
	clone.arc = {}
	clone.view = view_clone(&self.view)
	clone.style = support.arc_clone(self.style)
	clone.image_frames = support.arc_clone(self.image_frames)
	clone.image_source_frames = support.arc_clone(self.image_source_frames)
	clone.font_faces = support.arc_clone(self.font_faces)
	clone.feature_states = support.arc_clone(self.feature_states)
	clone.file_source = file_source_retain(self.file_source)
	clone.elevation = elevation_retain(self.elevation)
	clone.host_expression_epochs = support.arc_clone(self.host_expression_epochs)
	return clone
}

// Leaves the zero value but for `arc`.
update_parameters_destroy :: proc(self: ^Update_Parameters) {
	view_destroy(&self.view)
	support.arc_release(self.style)
	support.arc_release(self.image_frames)
	support.arc_release(self.image_source_frames)
	support.arc_release(self.font_faces)
	support.arc_release(self.feature_states)
	file_source_release(self.file_source)
	elevation_release(self.elevation)
	support.arc_release(self.host_expression_epochs)
	arc := self.arc
	self^ = {}
	self.arc = arc
}
