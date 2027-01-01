package mln_engine

import "base:runtime"
import "core:container/queue"
import "core:strings"
import "core:sync"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import geo_types "mln:third_party/geo_types"
import mln_wire "mln:wire"

// The worker contract: a tile's job (`Job_Run`) and its one reply
// (`Job_Reply`), and `run_job`, which every transport runs.
//
// A job carries every input it reads, so a worker keeps nothing between jobs
// but a cache of tile data (web only), whose miss the job answers with
// `Job_Result_Needs_Data`. A layout whose dependencies its job's `Resolved`
// doesn't cover answers `Dependencies` after discovery; the tile resolves them
// and runs the job again, which discovers again and builds. A raster or
// raster-dem tile's job decodes its image.

// A source, as the renderer numbers it. Never reused within a renderer, so
// a late reply can't match a source that was removed and added again.
// derive(Wire)
Source_Key :: distinct u64

@(private)
Job_Tile_Key :: struct {
	source: Source_Key,
	id:     Data_Tile_ID,
}

// Identifies one job on a worker: either a tile job (one generation of a
// tile's inputs, never reused within a source) or a plugin resource decode job.
@(private)
Job_Id :: union #no_nil {
	Job_Id_Tile,
	u64,
}

@(private)
Job_Id_Tile :: struct {
	tile:       Job_Tile_Key,
	generation: u64,
}

// The tile of a tile job; not ok for a resource decode job.
@(private)
job_id_tile :: proc(self: Job_Id) -> (tile: Job_Tile_Key, ok: bool) {
	id := self.(Job_Id_Tile) or_return
	return id.tile, true
}

// Map → worker: the only message. Free one that doesn't run with
// `job_run_destroy`. Crosses threads.
@(private)
Job_Run :: struct {
	id:         Job_Id,
	job:        Job, // Owned.
	// Set once the tile no longer wants the job's result. Natively, a job
	// that hasn't started yet then answers `Job_Result_Failed` without running;
	// it doesn't cross to another instance.
	superseded: ^In_Flight_Superseded, // Strong.
}

// Releases the flag without setting it.
@(private)
job_run_destroy :: proc(self: ^Job_Run) {
	job_destroy(&self.job)
	support.arc_release(self.superseded)
	self^ = {}
}

// Worker → map: exactly one per `Job_Run`. Free it with `job_reply_destroy`.
// Crosses threads.
@(private)
Job_Reply :: struct {
	id:     Job_Id,
	result: Job_Result, // Owned.
}

@(private)
job_reply_destroy :: proc(self: ^Job_Reply) {
	job_result_destroy(&self.result)
	self^ = {}
}

// `wire:"with=resource_layer_type"`: a dynamic layer type crosses as its style
// type's name.
@(private)
resource_layer_type_write :: proc(self: ^^Dynamic_Layer_Type, w: ^mln_wire.Writer) {
	mln_wire.write_str(w, self^.config.style.info.name)
}

// Reads what `resource_layer_type_write` wrote: a reference of its own to the
// dynamic layer type that the `Registry` in the reader's context has by the
// name.
@(private)
resource_layer_type_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	^Dynamic_Layer_Type {
	name := mln_wire.read_str(r) or_return
	registry, found := mln_wire.context_part(r.context_, Registry)
	if !found {
		mln_wire.reader_fail(r, "a resource job without a registry to resolve its layer type against")
		return
	}
	type := registry_layer_type(registry, name)
	defer erased_layer_type_release(type)
	layer_type := erased_layer_type_dynamic(type) if type != nil else nil
	if layer_type == nil {
		mln_wire.reader_fail(r, "unknown dynamic layer type")
		return
	}
	return support.arc_clone(layer_type), true
}

// `wire:"with=source_style_by_key"`: a `Source_Style` crosses once, then by key
// (`shared_source_style_type`, worker_worker_codec_fields.odin).
@(private)
source_style_by_key_write :: proc(self: ^^Source_Style, w: ^mln_wire.Writer) {
	mln_wire.by_key_write(&shared_source_style_type, self^, w)
}

// Returns a strong reference.
@(private)
source_style_by_key_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == ^Source_Style {
	return mln_wire.by_key_read(&shared_source_style_type, r)
}

// `wire:"with=available_images_by_key"`: a set of images crosses once, then by
// key (`shared_available_images_type`, worker_worker_codec_fields.odin).
@(private)
available_images_by_key_write :: proc(self: ^^mln_style.Shared_Sorted_Set(string), w: ^mln_wire.Writer) {
	mln_wire.by_key_write(&shared_available_images_type, self^, w)
}

// Returns a strong reference.
@(private)
available_images_by_key_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	^mln_style.Shared_Sorted_Set(string) {
	return mln_wire.by_key_read(&shared_available_images_type, r)
}

// `wire:"with=shared_resolved"`: a shared `Resolved` crosses as its value.
@(private)
shared_resolved_write :: proc(self: ^^Resolved, w: ^mln_wire.Writer) {
	resolved_write(self^, w)
}

// Returns a new strong reference, from `context.allocator`.
@(private)
shared_resolved_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == ^Resolved {
	resolved := resolved_read(Resolved, r) or_return
	return support.arc_create(resolved, resolved_destroy), true
}

// Free it with `job_destroy`.
// derive(Wire)
@(private)
Job :: union #no_nil {
	Layout_Job,
	Job_Raster,
	Job_Dem,
	// Makes a sprite plugin's image.
	Sprite_Prepare,
	Job_Resource,
}

// Decodes a raster tile's image, whose encoded bytes a worker in
// another wasm instance hands the browser's decoder as the JS array
// they arrived in: to texels in memory if `pixels`, which a plugin
// layer reads, and otherwise to what the GPU uploads.
@(private)
Job_Raster :: struct {
	data:   mln_wire.Payload `wire:"with=mln_wire.raw"`, // Owned.
	pixels: bool,
}

// Decodes a raster-dem tile's image into its DEM.
@(private)
Job_Dem :: struct {
	data:     mln_wire.Payload `wire:"with=mln_wire.raw"`, // Owned.
	encoding: mln_style.Raster_Encoding,
}

// Decodes a plugin layer resource on a worker, producing wire-native
// layout and draw data.
@(private)
Job_Resource :: struct {
	layer_type: ^Dynamic_Layer_Type `wire:"with=resource_layer_type"`, // Strong.
	kind:       u32,
	url:        string, // Owned.
	bytes:      ^mln_wire.Shared_Bytes `wire:"with=mln_wire.shared_bytes"`, // Strong.
	allocator:  runtime.Allocator, // `url`'s.
}

@(private)
job_destroy :: proc(self: ^Job) {
	switch &job in self {
	case Layout_Job:
		layout_job_destroy(&job)
	case Job_Raster:
		mln_wire.payload_destroy(&job.data)
	case Job_Dem:
		mln_wire.payload_destroy(&job.data)
	case Sprite_Prepare:
		sprite_prepare_destroy(&job)
	case Job_Resource:
		support.arc_release(job.layer_type)
		job.layer_type = nil
		// `job_read` sets the allocator last: a job it couldn't read in full
		// has none yet, and its URL is `context.allocator`'s.
		delete(job.url, job.allocator if job.allocator.procedure != nil else context.allocator)
		support.arc_release(job.bytes)
	}
	self^ = {}
}

// Auxiliary tile data from another source passed into a `Layout_Job` for
// feature transforms. Free it with `aux_tile_input_destroy`.
// derive(Wire)
@(private)
Aux_Tile_Input :: struct {
	source: Source_Key,
	data:   Data_Input, // Owned.
}

@(private)
aux_tile_input_destroy :: proc(self: ^Aux_Tile_Input) {
	data_input_destroy(&self.data)
	self^ = {}
}

// Everything a layout reads. Free it with `layout_job_destroy`.
// derive(Wire)
@(private)
Layout_Job :: struct {
	// The source's style at one version. Crosses once per worker, then by
	// key; unchanged layers keep their keys.
	style:            ^Source_Style `wire:"with=source_style_by_key"`, // Strong.
	// The images that exist, which `image` expressions branch on during
	// discovery. Crosses by key like the style, but isn't part of its
	// version: adding an image lays out only the tiles that name it.
	available_images: ^mln_style.Shared_Sorted_Set(string) `wire:"with=available_images_by_key"`, // Strong.
	data:             Data_Input, // Owned.
	// Auxiliary source tiles read by feature transforms attached to this
	// source's layers.
	aux_tiles:        [dynamic]Aux_Tile_Input, // Owned.
	params:           Layout_Params,
	// Every resolved dependency the layout may use: empty on a first try,
	// the previous layout's on a relayout, the answer to `Dependencies` on a
	// resume.
	resolved:         ^Resolved `wire:"with=shared_resolved"`, // Strong.
}

@(private)
layout_job_destroy :: proc(self: ^Layout_Job) {
	support.arc_release(self.style)
	support.arc_release(self.available_images)
	data_input_destroy(&self.data)
	support.destroy_list(&self.aux_tiles, aux_tile_input_destroy)
	support.arc_release(self.resolved)
	self^ = {}
}

// Free it with `data_input_destroy`.
// derive(Wire)
@(private)
Data_Input :: union #no_nil {
	// The worker should still have this data: a hint, which a worker without it
	// answers with `Job_Result_Needs_Data`.
	Data_Key,
	Data_Input_Full,
}

// The data itself; nil for a tile without data.
@(private)
Data_Input_Full :: struct {
	key:  Data_Key,
	data: Maybe(Tile_Tile_Data), // Owned.
}

@(private)
data_input_destroy :: proc(self: ^Data_Input) {
	switch &input in self {
	case Data_Key:
	case Data_Input_Full:
		if data, ok := &input.data.?; ok {
			tile_tile_data_destroy(data)
		}
	}
	self^ = {}
}

// One load of a source's data for one canonical tile. `load` comes from a
// counter of the source that every load takes a new value from, so two
// loads never share a key.
// derive(Wire)
@(private)
Data_Key :: struct {
	source: Source_Key,
	tile:   mln_style.Canonical_Tile_ID,
	load:   u64,
}

// What a source's layouts read of the style, at one version.
//
// A shared one is a strong `^Source_Style`, made by `support.arc_create(style,
// source_style_destroy, allocator)`. Its layers are one group list
// (`source_style_layer_groups`), whose `sync.Once` must not be copied once
// used. Crosses threads.
@(private)
Source_Style :: struct {
	using arc:          support.Arc, // zero when held by value
	version:            u64,
	// The source's visible layers in style order, for every zoom.
	layers:             [dynamic]^Erased_Evaluated_Layer, // Owned; each Strong.
	// Feature transforms attached to `layers`.
	transforms:         ^Source_Transforms, // Strong.
	global_state:       ^mln_style.Shared_Global_State_Map, // Strong; nil for none.
	font_faces:         ^Shared_Font_Faces, // Strong; nil for none.
	// The style's `glyphs` URL, which the layouts' glyph PBFs come from, or
	// "" without one.
	glyph_url:          string, // Owned.
	// The mapping of the map's world square, which the source's tiles
	// divide and `within` and `distance` take their features to lng/lat
	// through.
	world:              mln_style.World_Mapping, // Owned.
	// The groups of `layers`, made by their first reader under
	// `layer_groups_once`.
	layer_groups_once:  sync.Once,
	layer_groups:       [dynamic]Layer_Group, // Owned; each Strong.
	contents_allocator: runtime.Allocator, // `glyph_url`'s and `layer_groups`'.
}

// Leaves the zero value but for `arc`.
@(private)
source_style_destroy :: proc(self: ^Source_Style) {
	for layer in self.layers {
		erased_evaluated_layer_release(layer)
	}
	delete(self.layers)
	support.arc_release(self.transforms)
	support.arc_release(self.global_state)
	support.arc_release(self.font_faces)
	delete(self.glyph_url, self.contents_allocator)
	mln_style.world_mapping_destroy(&self.world)
	for group in self.layer_groups {
		support.arc_release(group)
	}
	delete(self.layer_groups)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// `layers` grouped by their layouts, in group order. A group's layers
// share their zoom range and attached feature transforms. Borrowed: valid while
// `self` lives.
@(private)
source_style_layer_groups :: proc(self: ^Source_Style) -> []Layer_Group {
	sync.once_do(&self.layer_groups_once, proc(data: rawptr) {
			self := (^Source_Style)(data)
			allocator := self.contents_allocator
			group_map := group_layers_with_transforms(self.layers[:], self.transforms, allocator)
			groups := make([dynamic]Layer_Group, 0, len(group_map), allocator)
			for &group in group_map {
				append(
					&groups,
					support.shared_slice_from_dynamic(
						group.layers,
						proc(layer: ^^Erased_Evaluated_Layer) {erased_evaluated_layer_release(layer^)},
						allocator,
					),
				)
				group.layers = nil
			}
			group_map_destroy(&group_map)
			self.layer_groups = groups
		}, self)
	return self.layer_groups[:]
}

// Whether text laid out with `other` gets the glyphs that it gets with
// this style: from the same glyphs URL, and font faces that are equal.
@(private)
source_style_glyphs_as :: proc(self, other: ^Source_Style) -> bool {
	return same_font_faces(self.font_faces, other.font_faces) && self.glyph_url == other.glyph_url
}

// Whether a tile laid out with this style matches one laid out with these
// values.
@(private, require_results)
source_style_same_for_layout :: proc(
	self: ^Source_Style,
	layers: []^Erased_Evaluated_Layer,
	transforms: ^Source_Transforms,
	global_state: ^mln_style.Shared_Global_State_Map,
	font_faces: ^Shared_Font_Faces,
	glyph_url: string,
	world: ^mln_style.World_Mapping,
) -> bool {
	if len(self.layers) != len(layers) {
		return false
	}
	for layer, i in layers {
		if !erased_evaluated_layer_same_for_layout(self.layers[i], layer) {
			return false
		}
	}
	return(
		source_transforms_equal(self.transforms, transforms) &&
		self.global_state == global_state &&
		self.font_faces == font_faces &&
		self.glyph_url == glyph_url &&
		mln_style.world_mapping_equal(self.world, world^) \
	)
}

// The style of these values: `previous`, nil for none, while a tile laid out
// with it matches them, or else its next version, which keeps `previous`'
// reference of each layer that still does, as the worker codec sends a layer
// that a worker has by its key. Returns a new strong reference; release it with
// `support.arc_release`.
@(private, require_results)
source_style_resolve :: proc(
	previous: ^Source_Style,
	layers: []^Erased_Evaluated_Layer,
	transforms: ^Source_Transforms,
	global_state: ^mln_style.Shared_Global_State_Map,
	font_faces: ^Shared_Font_Faces,
	glyph_url: string,
	world: ^mln_style.World_Mapping,
	allocator := context.allocator,
) -> ^Source_Style {
	if previous != nil &&
	   source_style_same_for_layout(previous, layers, transforms, global_state, font_faces, glyph_url, world) {
		return support.arc_clone(previous)
	}
	// The one of `previous` that lays out as `layer`, which is at `index`.
	kept_layer :: proc(
		previous: ^Source_Style,
		layer: ^Erased_Evaluated_Layer,
		index: int,
	) -> ^Erased_Evaluated_Layer {
		if previous == nil {
			return layer
		}
		if index < len(previous.layers) && erased_evaluated_layer_same_for_layout(previous.layers[index], layer) {
			return previous.layers[index]
		}
		id := mln_style.erased_layer_style_base(erased_evaluated_layer_style(layer)).id
		for old in previous.layers {
			if mln_style.erased_layer_style_base(erased_evaluated_layer_style(old)).id == id &&
			   erased_evaluated_layer_same_for_layout(old, layer) {
				return old
			}
		}
		return layer
	}
	kept := make([dynamic]^Erased_Evaluated_Layer, 0, len(layers), allocator)
	for layer, i in layers {
		append(&kept, erased_evaluated_layer_retain(kept_layer(previous, layer, i)))
	}
	return support.arc_create(
		Source_Style {
			version = previous.version + 1 if previous != nil else 0,
			layers = kept,
			transforms = support.arc_create(
				source_transforms_clone(transforms, allocator),
				source_transforms_destroy,
				allocator,
			),
			global_state = support.arc_clone(global_state),
			font_faces = support.arc_clone(font_faces),
			glyph_url = strings.clone(glyph_url, allocator),
			world = mln_style.world_mapping_clone(world),
			contents_allocator = allocator,
		},
		source_style_destroy,
		allocator,
	)
}

// Free it with `job_result_destroy`. Crosses threads.
// derive(Wire)
@(private)
Job_Result :: union #no_nil {
	Layout_Output,
	// The full set this layout needs, of which `resolved` lacked some.
	Dependencies,
	Job_Result_Needs_Data,
	Raster_Image, // Strong. A raster tile's.
	// A raster-dem tile's DEM, with its border filled from its own edges.
	DEM_Data,
	// A decoded plugin layer resource.
	Decoded_Resource,
	// What a sprite plugin made.
	Sprite_Output,
	Job_Result_Failed,
}

// The `Data_Key` of a `Data_Input` missed: the worker evicted the data or never
// had it.
@(private)
Job_Result_Needs_Data :: struct {}

// The error is a copy of its own, since a result crosses threads: make one with
// `job_result_failed`.
@(private)
Job_Result_Failed :: struct {
	error:     mln_style.Error, // Owned.
	allocator: runtime.Allocator, // The error's.
}

// Copies `error` into `allocator`.
@(private)
job_result_failed :: proc(error: mln_style.Error, allocator := context.allocator) -> Job_Result {
	return Job_Result_Failed{error = mln_style.error_clone(error, allocator), allocator = allocator}
}

// Nil is allowed: the zero `Reply_Body` holds a nil result.
@(private)
job_result_destroy :: proc(self: ^Job_Result) {
	if self == nil {
		return
	}
	switch &result in self {
	case Layout_Output:
		layout_output_destroy(&result)
	case Dependencies:
		dependencies_destroy(&result)
	case Job_Result_Needs_Data:
	case Raster_Image:
		raster_image_destroy(&result)
	case DEM_Data:
		dem_data_destroy(&result)
	case Decoded_Resource:
		decoded_resource_destroy(&result)
	case Sprite_Output:
		sprite_output_destroy(&result)
	case Job_Result_Failed:
		mln_style.error_destroy(&result.error, result.allocator)
	}
	self^ = {}
}

// Free it with `layout_output_destroy`.
// derive(Wire)
@(private)
Layout_Output :: struct {
	// The buckets and the feature index, which crosses without its tile
	// data: the tile attaches its own.
	result: Layout_Result, // Owned.
	// What the layout used and asked for, unavailable images included, so
	// that the tile knows which glyph or image changes lay it out again.
	deps:   Dependencies, // Owned.
}

@(private)
layout_output_destroy :: proc(self: ^Layout_Output) {
	layout_result_destroy(&self.result)
	dependencies_destroy(&self.deps)
	self^ = {}
}

// How long a job spent in each stage of its layout.
@(private)
Job_Times :: struct {
	discover: time.Duration,
	build:    time.Duration,
}

// What `run_job` calls its `done` with: the call owns the reply.
@(private)
Run_Job_Done :: struct {
	reply: Job_Reply, // Owned.
	times: Job_Times,
}

// Runs `run` and calls `done` with its reply exactly once: before returning, or
// later on this thread for an image the platform's decoder answers later (the
// browser's). `cache` is the worker's tile data cache: nil natively, where the
// data always comes with the job. `memo`, which may be nil, keeps what a job
// that answered `Dependencies` discovered, for its resume.
//
// Takes ownership of `run` and `done`. The reply's memory comes from
// `allocator`.
@(private)
run_job :: proc(
	run: Job_Run,
	cache: ^Data_Cache,
	memo: ^Discovery_Memo,
	done: support.Task(Run_Job_Done),
	allocator := context.allocator,
) {
	context.allocator = allocator
	Captures :: struct {
		guard:     Reply_Guard, // Owned; zero once it finished.
		allocator: runtime.Allocator,
	}
	Dem_Captures :: struct {
		using captures: Captures,
		encoding:       mln_style.Raster_Encoding,
	}
	run := run
	defer job_run_destroy(&run)
	guard := Reply_Guard {
		id   = run.id,
		done = done,
	}
	switch &job in run.job {
	case Layout_Job:
		layout_job := job
		job = {}
		result, times := layout(run.id, layout_job, cache, memo, allocator)
		reply_guard_finish(guard, result, times)
	// The guard goes with the decode, which replies when it answers.
	case Job_Raster:
		decode_raster(
			&job.data,
			job.pixels,
			support.task_make(Captures{guard, allocator}, proc(captured: ^Captures, image: Raster_Image_Result) {
					result: Job_Result
					if image.err == nil {
						result = image.value
					} else {
						result = job_result_failed(image.err, captured.allocator)
					}
					finished := captured.guard
					captured.guard = {}
					reply_guard_finish(finished, result, {})
				}, proc(captured: ^Captures) {reply_guard_destroy(&captured.guard, captured.allocator)}, allocator),
			allocator,
		)
	case Job_Dem:
		decode_payload(
			&job.data,
			support.task_make(
				Dem_Captures{{guard, allocator}, job.encoding},
				proc(captured: ^Dem_Captures, image: Decode_Result) {
					result: Job_Result
					if image.err == nil {
						image := image
						dem, err := dem_data_make(&image.value, captured.encoding, captured.allocator)
						mln_style.bitmap_image_destroy(&image.value)
						if message, failed := err.?; failed {
							result = job_result_failed(mln_style.error_failed(message), captured.allocator)
						} else {
							result = dem
						}
					} else {
						result = job_result_failed(image.err, captured.allocator)
					}
					finished := captured.guard
					captured.guard = {}
					reply_guard_finish(finished, result, {})
				},
				proc(captured: ^Dem_Captures) {reply_guard_destroy(&captured.guard, captured.allocator)},
				allocator,
			),
			allocator,
		)
	case Sprite_Prepare:
		result: Job_Result
		if output, err := sprite_prepare_run(&job, allocator); err == nil {
			result = output
		} else {
			result = Job_Result_Failed{err, allocator}
		}
		reply_guard_finish(guard, result, {})
	case Job_Resource:
		decode_resource_job(job.layer_type, job.kind, job.url, job.bytes.bytes[:], guard, allocator)
	}
}

// Takes ownership of `guard`; the reply's memory comes from `allocator`.
@(private = "file")
decode_resource_job :: proc(
	layer_type: ^Dynamic_Layer_Type,
	kind: u32,
	url: string,
	bytes_: []u8,
	guard: Reply_Guard,
	allocator := context.allocator,
) {
	context.allocator = allocator // what the builder keeps
	Captures :: struct {
		state:         ^Pending_Images_State, // Strong.
		index:         int,
		premultiplied: bool,
	}
	out: Resource_Decode_Builder
	defer resource_decode_builder_destroy(&out)
	if err := dynamic_layer_handler_decode_resource(layer_type.handler, kind, url, bytes_, &out); err != nil {
		reply_guard_finish(guard, job_result_failed(err, allocator), {})
		return
	}
	decoded, pending_images := resource_decode_builder_into_parts(out)
	out = {}
	defer {
		support.destroy_list(&pending_images, pending_image_destroy)
	}
	if len(pending_images) == 0 {
		reply_guard_finish(guard, decoded, {})
		return
	}

	count := len(pending_images)
	state := support.arc_create(
		Pending_Images_State {
			remaining = count,
			decoded = decoded,
			images = make([dynamic]Maybe(Decoded_Image), count, allocator),
			guard = guard,
			contents_allocator = allocator,
		},
		pending_images_state_destroy,
		allocator,
	)
	defer support.arc_release(state)

	for &pending, index in pending_images {
		decode_rgba(
			pending.bytes[:],
			pending.premultiplied,
			support.task_make(
				Captures{support.arc_clone(state), index, pending.premultiplied},
				proc(captured: ^Captures, result: Decode_Rgba_Done_Result) {
					state := captured.state
					guard: Maybe(Reply_Guard)
					outcome: Job_Result
					{
						sync.guard(&state.mutex)
						if result.err == nil {
							size := result.value.size
							state.images[captured.index] = Decoded_Image {
								width         = size.width,
								height        = size.height,
								premultiplied = captured.premultiplied,
								pixels        = result.value.pixels,
							}
						} else if state.error == nil {
							state.error = mln_style.error_clone(result.err, state.contents_allocator)
						}
						state.remaining -= 1
						if state.remaining == 0 {
							guard = state.guard
							state.guard = nil
							if state.error != nil {
								outcome = Job_Result_Failed {
									error     = state.error,
									allocator = state.contents_allocator,
								}
								state.error = nil
							} else {
								decoded := state.decoded.? or_else {}
								state.decoded = nil
								decoded.images = make(
									[dynamic]Decoded_Image,
									0,
									len(state.images),
									state.contents_allocator,
								)
								for &slot in state.images {
									if image, ok := slot.?; ok {
										append(&decoded.images, image)
										slot = nil
									}
								}
								outcome = decoded
							}
						}
					}
					if finished, ok := guard.?; ok {
						reply_guard_finish(finished, outcome, {})
					}
				},
				proc(captured: ^Captures) {support.arc_release(captured.state)},
				allocator,
			),
			allocator,
		)
		pending_image_destroy(&pending)
	}
}

// The images of a resource that are still decoding. The callback of each
// `decode_rgba` holds a strong reference to it.
@(private = "file")
Pending_Images_State :: struct {
	using arc:          support.Arc,
	mutex:              sync.Mutex,
	remaining:          int, // guarded by mutex
	decoded:            Maybe(Decoded_Resource), // guarded by mutex. Owned.
	images:             [dynamic]Maybe(Decoded_Image), // guarded by mutex. Owned.
	error:              mln_style.Error, // guarded by mutex. Owned. May be nil.
	guard:              Maybe(Reply_Guard), // guarded by mutex. Owned.
	contents_allocator: runtime.Allocator, // `error`'s.
}

@(private = "file")
pending_images_state_destroy :: proc(self: ^Pending_Images_State) {
	if decoded, ok := &self.decoded.?; ok {
		decoded_resource_destroy(decoded)
	}
	for &slot in self.images {
		if image, ok := &slot.?; ok {
			decoded_image_destroy(image)
		}
	}
	delete(self.images)
	mln_style.error_destroy(&self.error, self.contents_allocator)
	if guard, ok := &self.guard.?; ok {
		reply_guard_destroy(guard, self.contents_allocator)
	}
}

// Replies `Job_Result_Failed` if it is destroyed before `reply_guard_finish`,
// so that a job always replies and the transport's count of jobs in flight
// stays right.
@(private = "file")
Reply_Guard :: struct {
	id:   Job_Id,
	// The zero value once it replied.
	done: support.Task(Run_Job_Done), // Owned.
}

// Replies with `result`. Takes ownership of `self` and `result`.
@(private = "file")
reply_guard_finish :: proc(self: Reply_Guard, result: Job_Result, times: Job_Times) {
	guard, result := self, result
	if guard.done.run == nil {
		job_result_destroy(&result)
		return
	}
	support.task_run(&guard.done, Run_Job_Done{{id = guard.id, result = result}, times})
}

// Replies `Job_Result_Failed` from `allocator` unless it finished.
@(private = "file")
reply_guard_destroy :: proc(self: ^Reply_Guard, allocator := context.allocator) {
	if self.done.run != nil {
		result := job_result_failed(mln_style.error_failed("the tile's job panicked"), allocator)
		support.task_run(&self.done, Run_Job_Done{{id = self.id, result = result}, {}})
	}
	self^ = {}
}

// Takes ownership of `job`; borrows `cache` and `memo`, each may be nil. The
// result's memory comes from `allocator`.
@(private = "file")
layout :: proc(
	id: Job_Id,
	job: Layout_Job,
	cache: ^Data_Cache,
	memo: ^Discovery_Memo,
	allocator := context.allocator,
) -> (
	result: Job_Result,
	times: Job_Times,
) {
	// The data that `input` names or carries, which it takes ownership of; not
	// ok for data that the cache lacks.
	resolve_data :: proc(input: Data_Input, cache: ^Data_Cache) -> (resolved: Maybe(Tile_Tile_Data), ok: bool) {
		switch input in input {
		case Data_Input_Full:
			resolved = input.data
			if data, has_data := &resolved.?; has_data && cache != nil {
				data_cache_insert(cache, input.key, tile_tile_data_clone(data))
			}
			return resolved, true
		case Data_Key:
			if cache != nil {
				key := input
				return data_cache_get(cache, &key) or_return, true
			}
		}
		return
	}
	// Whether a build found an image that it has no answer for at the scale that it
	// draws it at.
	needs_image :: proc(name: string, scale: u8, resolved: ^Resolved) -> bool {
		if icon, ok := resolved.icons[name]; ok {
			return icon.max_scale < scale
		}
		return !mln_style.sorted_set_contains(&resolved.missing_images, name)
	}
	// Whether an expression of a build asked for an image that neither exists nor
	// has an answer.
	is_missing_image :: proc(name: string, job: ^Layout_Job) -> bool {
		return(
			!mln_style.sorted_set_contains(&job.available_images.sorted_set, name) &&
			name not_in job.resolved.icons &&
			!mln_style.sorted_set_contains(&job.resolved.missing_images, name) \
		)
	}

	job := job
	defer layout_job_destroy(&job)
	job_data := job.data
	job.data = {}
	data, data_ok := resolve_data(job_data, cache)
	if !data_ok {
		return Job_Result_Needs_Data{}, times
	}
	defer if owned, ok := &data.?; ok {
		tile_tile_data_destroy(owned)
	}
	resolved_aux := make([dynamic]Transform_Chain_Input_Aux_Tile, 0, len(job.aux_tiles), allocator)
	defer {
		for &aux in resolved_aux {
			if owned, ok := &aux.tile_data.?; ok {
				tile_tile_data_destroy(owned)
			}
		}
		delete(resolved_aux)
	}
	for &aux in job.aux_tiles {
		input := aux.data
		aux.data = {}
		aux_data, aux_ok := resolve_data(input, cache)
		if !aux_ok {
			return Job_Result_Needs_Data{}, times
		}
		append(&resolved_aux, Transform_Chain_Input_Aux_Tile{aux.source, aux_data})
	}

	tile_key, is_tile := job_id_tile(id)
	if !is_tile {
		return job_result_failed(mln_style.error_failed("layout job without a tile id"), allocator), times
	}
	tile_id := data_tile_id_unwrap_to(tile_key.id, 0)
	input := Layout_Input {
		id               = tile_id,
		primary_source   = tile_key.source,
		groups           = source_style_layer_groups(job.style),
		transforms       = job.style.transforms,
		aux_tiles        = resolved_aux[:],
		global_state     = job.style.global_state,
		font_faces       = job.style.font_faces,
		glyph_pbfs       = job.style.glyph_url != "",
		world            = &job.style.world,
		available_images = &job.available_images.sorted_set,
		params           = job.params,
	}
	if owned, ok := &data.?; ok {
		input.layers = tile_layers_make(owned, allocator)
	}
	defer layout_input_destroy(&input)

	// A resume of the same generation discovers what its first try did.
	discovered: Discovered
	defer discovered_destroy(&discovered)
	deps: Dependencies
	defer dependencies_destroy(&deps)
	memoized := false
	if memo != nil {
		id := id
		discovered, deps, memoized = discovery_memo_take(memo, &id, job.style, job.available_images)
	}
	if !memoized {
		start := mln_style.clock_now(nil)
		err: mln_style.Error
		discovered, err = discover(&input, allocator)
		times.discover = time.tick_diff(start, mln_style.clock_now(nil))
		if err != nil {
			return job_result_failed(err, allocator), times
		}
		// The build reads no dependencies of `discovered`.
		deps = discovered.dependencies
		discovered.dependencies = {}
	}
	if !dependencies_satisfied_by(&deps, job.resolved) {
		if memo != nil {
			discovery_memo_keep(
				memo,
				id,
				Memoized {
					style = job.style,
					available_images = job.available_images,
					discovered = discovered,
					deps = dependencies_clone(&deps, allocator),
				},
			)
			job.style, job.available_images = nil, nil
			discovered = {}
		}
		result = deps
		deps = {}
		return result, times
	}

	start := mln_style.clock_now(nil)
	to_build := discovered
	discovered = {}
	built, err := tile_layout_build(to_build, &input, job.resolved, allocator)
	times.build = time.tick_diff(start, mln_style.clock_now(nil))
	if err != nil {
		return job_result_failed(err, allocator), times
	}
	defer built_destroy(&built)
	missing_build_image := false
	for name, want in built.image_dependencies {
		if needs_image(name, want.scale, job.resolved) {
			missing_build_image = true
		}
		image_dependencies_need(&deps.images, name, want)
	}
	unavailable_images := built.unavailable_images.ids.items
	built.unavailable_images = {}
	defer delete(unavailable_images)
	for name in unavailable_images {
		if is_missing_image(name, &job) {
			missing_build_image = true
		}
		image_dependencies_add_icon(&deps.images, name)
		mln_style.sorted_set_insert(&deps.unavailable_images, name)
	}
	if missing_build_image {
		result = deps
	} else {
		feature_index := support.arc_create(
			feature_index_feature_index_builder_finish(built.feature_index),
			query_feature_index_destroy,
			allocator,
		)
		built.feature_index = {}
		result = Layout_Output {
			result = Layout_Result{layer_render_data = built.buckets, feature_index = feature_index},
			deps = deps,
		}
		built.buckets = {}
	}
	deps = {}
	return result, times
}

// What a job that answered `Dependencies` discovered, kept for its resume: a
// cache, whose miss discovers again. A resume is a job of the same
// generation, so of the same inputs but `resolved`. It keeps one entry per
// tile, which the tile's next job takes, resume or not.
//
// Share it as `support.arc_create(discovery_memo_make(capacity, allocator),
// discovery_memo_destroy, allocator)`; free one held by value with
// `discovery_memo_destroy`. Crosses threads.
@(private)
Discovery_Memo :: struct {
	using arc:     support.Arc, // zero when held by value
	capacity:      int,
	entries_mutex: sync.Mutex,
	// Oldest first.
	entries:       queue.Queue(Discovery_Memo_Entry), // guarded by entries_mutex. Owned.
}

@(private)
Discovery_Memo_Entry :: struct {
	id:       Job_Id,
	memoized: Memoized, // Owned.
}

// Free it with `memoized_destroy`.
@(private)
Memoized :: struct {
	// The inputs whose addresses `discovered` keys its filter groups by,
	// kept alive so that no other value takes their place.
	style:            ^Source_Style, // Strong.
	available_images: ^mln_style.Shared_Sorted_Set(string), // Strong.
	discovered:       Discovered, // Owned.
	deps:             Dependencies, // Owned.
}

@(private)
memoized_destroy :: proc(self: ^Memoized) {
	support.arc_release(self.style)
	support.arc_release(self.available_images)
	discovered_destroy(&self.discovered)
	dependencies_destroy(&self.deps)
	self^ = {}
}

// A memo of the last `capacity` jobs that answered `Dependencies`. It holds a
// mutex: share it through `support.arc_create`, or free it with
// `discovery_memo_destroy`. Returns memory from `allocator`.
@(private, require_results)
discovery_memo_make :: proc(capacity: int, allocator := context.allocator) -> Discovery_Memo {
	memo := Discovery_Memo {
		capacity = capacity,
	}
	_ = queue.init(&memo.entries, 0, allocator)
	return memo
}

// Leaves the zero value but for `arc`.
@(private)
discovery_memo_destroy :: proc(self: ^Discovery_Memo) {
	for i in 0 ..< queue.len(self.entries) {
		memoized_destroy(&queue.get_ptr(&self.entries, i).memoized)
	}
	queue.destroy(&self.entries)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// Takes the entry of job `id`'s tile: what the job of the same
// generation discovered, for a resume with the same style and images, which are
// borrowed and compared by address. Another generation's entry goes, since no
// job will take it. The caller owns both results.
@(private)
discovery_memo_take :: proc(
	self: ^Discovery_Memo,
	id: ^Job_Id,
	style: ^Source_Style,
	available_images: ^mln_style.Shared_Sorted_Set(string),
) -> (
	discovered: Discovered,
	deps: Dependencies,
	ok: bool,
) {
	// Takes out the oldest entry of the tile.
	remove :: proc(self: ^Discovery_Memo, id: Job_Id) -> (entry: Discovery_Memo_Entry, ok: bool) {
		sync.guard(&self.entries_mutex)
		tile, is_tile := job_id_tile(id)
		count := queue.len(self.entries)
		for index in 0 ..< count {
			entry_tile, entry_is_tile := job_id_tile(queue.get_ptr(&self.entries, index).id)
			if entry_is_tile != is_tile || entry_tile != tile {
				continue
			}
			entry = queue.get(&self.entries, index)
			for next in index + 1 ..< count {
				queue.set(&self.entries, next - 1, queue.get(&self.entries, next))
			}
			queue.pop_back(&self.entries)
			return entry, true
		}
		return {}, false
	}
	entry := remove(self, id^) or_return
	memoized := &entry.memoized
	same := entry.id == id^ && memoized.style == style && memoized.available_images == available_images
	if same {
		discovered, deps = memoized.discovered, memoized.deps
		memoized.discovered, memoized.deps = {}, {}
	}
	memoized_destroy(memoized)
	return discovered, deps, same
}

// Takes ownership of `memoized`. Destroys the entries past the capacity after
// unlocking.
@(private)
discovery_memo_keep :: proc(self: ^Discovery_Memo, id: Job_Id, memoized: Memoized) {
	evicted := make([dynamic]Discovery_Memo_Entry, context.temp_allocator)
	{
		sync.guard(&self.entries_mutex)
		_, _ = queue.push_back(&self.entries, Discovery_Memo_Entry{id, memoized})
		for queue.len(self.entries) > self.capacity {
			append(&evicted, queue.pop_front(&self.entries))
		}
	}
	// Freed outside the lock.
	for &entry in evicted {
		memoized_destroy(&entry.memoized)
	}
}

// What a worker's data cache keeps by default.
@(private)
DEFAULT_DATA_CACHE_BYTES :: 32 << 20

// A worker's tile data, by `Data_Key`, up to a budget of bytes: the least
// recently used goes first. A tile without data has nothing to keep: its
// jobs always say so. Free it with `data_cache_destroy`.
@(private)
Data_Cache :: struct {
	budget:   int,
	retained: int,
	entries:  map[Data_Key]Cached_Data, // Owned.
	// Counts the uses, for the recency of each entry.
	clock:    u64,
}

@(private = "file")
Cached_Data :: struct {
	data:  Tile_Tile_Data, // Owned.
	bytes: int,
	used:  u64,
}

@(private = "file")
cached_data_destroy :: proc(self: ^Cached_Data) {
	tile_tile_data_destroy(&self.data)
	self^ = {}
}

// Returns memory from `allocator`; free it with `data_cache_destroy`.
@(private, require_results)
data_cache_make :: proc(budget: int, allocator := context.allocator) -> Data_Cache {
	return {budget = budget, entries = make(map[Data_Key]Cached_Data, allocator)}
}

@(private)
data_cache_destroy :: proc(self: ^Data_Cache) {
	for _, &entry in self.entries {
		cached_data_destroy(&entry)
	}
	delete(self.entries)
	self^ = {}
}

// The data of `key`, which counts as a use: another reference to it, which the
// caller owns.
@(private = "file")
data_cache_get :: proc(self: ^Data_Cache, key: ^Data_Key) -> (data: Tile_Tile_Data, ok: bool) {
	self.clock += 1
	entry := (&self.entries[key^]) or_return
	entry.used = self.clock
	return tile_tile_data_clone(&entry.data), true
}

// Keeps `data`, then evicts until the cache fits its budget again; it
// keeps the data just added even if that alone is over. Takes ownership of
// `data`.
@(private = "file")
data_cache_insert :: proc(self: ^Data_Cache, key: Data_Key, data: Tile_Tile_Data) {
	data := data
	self.clock += 1
	bytes_ := data_bytes(&data)
	if previous, found := &self.entries[key]; found {
		self.retained -= previous.bytes
		cached_data_destroy(previous)
	}
	self.entries[key] = Cached_Data {
		data  = data,
		bytes = bytes_,
		used  = self.clock,
	}
	self.retained += bytes_
	data_cache_evict(self, key)
}

@(private = "file")
data_cache_evict :: proc(self: ^Data_Cache, keep: Data_Key) {
	for self.retained > self.budget {
		oldest: Data_Key
		oldest_used: u64
		found := false
		for key, entry in self.entries {
			if key != keep && (!found || entry.used < oldest_used) {
				oldest, oldest_used, found = key, entry.used, true
			}
		}
		if !found {
			break
		}
		_, entry := delete_key(&self.entries, oldest)
		self.retained -= entry.bytes
		cached_data_destroy(&entry)
	}
}

// About how many bytes `data` takes: its encoded bytes, or for features
// their structs and coordinates.
@(private = "file")
data_bytes :: proc(data: ^Tile_Tile_Data) -> int {
	switch &data in data {
	case ^Mvt_Tile:
		when FEATURE_MVT {
			return len(data.bytes.bytes)
		}
	case ^Mlt_Tile:
		when FEATURE_MLT {
			return len(data.bytes.bytes)
		}
	case ^Shared_Geo_Json_Features:
		return features_bytes(data.geo_json_features[:] if data != nil else nil)
	case ^Feature_Parts:
		bytes_ := features_bytes(data.features.geo_json_features[:] if data.features != nil else nil)
		for &whole in data.whole_polygons {
			bytes_ += polygon_coordinate_count(&whole.polygon) * 4
		}
		for &heights in data.heights {
			bytes_ += size_of(mln_style.Heights) + len(heights.meters) * size_of(f32)
		}
		return bytes_
	case ^Cut_Data:
		// The ancestor stays while the map side holds it, whatever the
		// cache keeps: a cut tile's own data is about its share of it.
		shift := 2 * uint(data.cut.dz)
		whole := data_bytes(&data.ancestor.data)
		return whole >> shift if shift < 8 * size_of(int) else 0
	}
	return 0
}

// About how many bytes `features` take: their structs and coordinates.
@(private = "file")
features_bytes :: proc(features: []Geo_Json_Feature) -> int {
	bytes_ := 0
	for &feature in features {
		coordinates := 0
		if geometry, ok := &feature.geometry.?; ok {
			coordinates = coordinate_count(geometry)
		}
		properties := 0
		if feature.properties != nil {
			properties = mln_style.sorted_map_len(&feature.properties.property_map)
		}
		bytes_ += size_of(Geo_Json_Feature) + coordinates * 4 + properties * 64
	}
	return bytes_
}

@(private = "file")
polygon_coordinate_count :: proc(polygon: ^geo_types.Polygon(i16)) -> int {
	count := len(polygon.exterior.coords)
	for &ring in polygon.interiors {
		count += len(ring.coords)
	}
	return count
}

@(private = "file")
coordinate_count :: proc(geometry: ^geo_types.Geometry(i16)) -> int {
	count := 0
	switch &shape in geometry {
	case geo_types.Point(i16):
		return 1
	case geo_types.Line(i16):
		return 2
	case geo_types.Line_String(i16):
		return len(shape.coords)
	case geo_types.Polygon(i16):
		return polygon_coordinate_count(&shape)
	case geo_types.Multi_Point(i16):
		return len(shape.points)
	case geo_types.Multi_Line_String(i16):
		for &line in shape.lines {
			count += len(line.coords)
		}
	case geo_types.Multi_Polygon(i16):
		for &polygon in shape.polygons {
			count += polygon_coordinate_count(&polygon)
		}
	case geo_types.Geometry_Collection(i16):
		for &member in shape.geometries {
			count += coordinate_count(&member)
		}
	case geo_types.Rect(i16), geo_types.Triangle(i16):
		return 4
	}
	return count
}
