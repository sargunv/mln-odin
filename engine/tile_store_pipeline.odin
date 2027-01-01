package mln_engine

import "base:runtime"
import "core:sync"
import mln_style "mln:style"
import "mln:support"

// How a tile's data becomes its contents: a geometry tile lays it out, a
// raster or raster-dem tile decodes its image. Each has at most one job in
// flight, for one generation of its inputs; `Tile_Update` drives them.
//
// The work of a pipeline is a union whose variants own what they hold. To move
// a variant out, a proc copies it, overwrites the union, and destroys what it
// doesn't pass on.

// One resolved auxiliary tile input for a target tile's layout job. Free it
// with `resolved_aux_tile_destroy`.
@(private)
Resolved_Aux_Tile :: struct {
	source:      Source_Key,
	data:        Maybe(Loaded_Geometry), // Owned.
	known_empty: bool,
}

@(private)
resolved_aux_tile_destroy :: proc(self: ^Resolved_Aux_Tile) {
	if data, ok := &self.data.?; ok {
		loaded_geometry_destroy(data)
	}
	self^ = {}
}

// Snapshot of one auxiliary source's data state when a layout last ran.
@(private)
Aux_Snapshot :: struct {
	source:      Source_Key,
	data_key:    Maybe(Data_Key),
	known_empty: bool,
}

// Free it with `pipeline_destroy`.
@(private)
Pipeline :: union #no_nil {
	// From the layout's `allocator`.
	^Layout, // Owned.
	Decode,
}

@(private)
pipeline_destroy :: proc(self: ^Pipeline) {
	switch &variant in self {
	case ^Layout:
		if variant != nil {
			allocator := variant.allocator
			layout_destroy(variant)
			free(variant, allocator)
		}
	case Decode:
		decode_destroy(&variant)
	}
	self^ = {}
}

@(private)
Layout :: struct {
	// A resume shares its first try's generation.
	generation: u64,
	// The last load's geometry data, kept for relayouts and lost lanes.
	// nil before data arrives, or when the tile is empty, missing, or reset.
	data:       Maybe(Loaded_Geometry), // Owned.
	style:      ^Source_Style, // Strong. Nil for none.
	// `first_load` is set as each job starts.
	params:     Layout_Params,
	// External auxiliary tile snapshots used by the latest layout attempt.
	last_aux:   [dynamic]Aux_Snapshot, // Owned.
	work:       Layout_Work, // Owned.
	// The allocator of `last_aux` and of the block a `Pipeline` holds.
	allocator:  runtime.Allocator,
}

// Destroys what the fields own; `pipeline_destroy` frees the block itself.
@(private)
layout_destroy :: proc(self: ^Layout) {
	if data, ok := &self.data.?; ok {
		loaded_geometry_destroy(data)
	}
	support.arc_release(self.style)
	delete(self.last_aux)
	layout_work_destroy(&self.work)
	self^ = {}
}

// Free it with `loaded_geometry_destroy`.
@(private)
Loaded_Geometry :: struct {
	key:  Data_Key,
	data: Tile_Tile_Data, // Owned.
}

// The copy shares the data.
@(private)
loaded_geometry_clone :: proc(self: ^Loaded_Geometry) -> Loaded_Geometry {
	return {key = self.key, data = tile_tile_data_clone(&self.data)}
}

@(private)
loaded_geometry_destroy :: proc(self: ^Loaded_Geometry) {
	tile_tile_data_destroy(&self.data)
	self^ = {}
}

// Free it with `layout_work_destroy`.
@(private)
Layout_Work :: union #no_nil {
	// No work needed for the current generation.
	Layout_Work_Idle,
	// Needs a first-try layout once the layout has data and a style.
	Layout_Work_Queued,
	// Current generation job in flight.
	Running,
	// Stale job in flight; when its reply drops, transitions to `Queued` if
	// `requeue` else `Idle`.
	Layout_Work_Superseded,
	// A first try answered `Dependencies`; resolving dependencies on the render
	// thread.
	Waiting,
	// Dependencies resolved; resume waiting for a lane.
	Resume,
}

@(private)
Layout_Work_Idle :: struct {}

@(private)
Layout_Work_Queued :: struct {}

@(private)
Layout_Work_Superseded :: struct {
	job:     In_Flight, // Owned.
	requeue: bool,
}

@(private)
layout_work_destroy :: proc(self: ^Layout_Work) {
	switch &work in self {
	case Layout_Work_Idle, Layout_Work_Queued:
	case Running:
		running_destroy(&work)
	case Layout_Work_Superseded:
		in_flight_destroy(&work.job)
	case Waiting:
		waiting_destroy(&work)
	case Resume:
		resume_destroy(&work)
	}
	self^ = {}
}

// A flag that a tile's `In_Flight` and its job's `Job_Run` share, set once the
// tile no longer wants the job's result. Crosses threads.
@(private)
In_Flight_Superseded :: struct {
	using arc:  support.Arc,
	superseded: bool, // atomic
}

// Free it with `in_flight_destroy`.
@(private)
In_Flight :: struct {
	id:         Job_Id,
	lane:       Tile_Workers_Lane,
	superseded: ^In_Flight_Superseded, // Strong.
}

// Releases the flag, without setting it.
@(private)
in_flight_destroy :: proc(self: ^In_Flight) {
	support.arc_release(self.superseded)
	self^ = {}
}

// Free it with `running_destroy`.
@(private)
Running :: struct {
	job:      In_Flight, // Owned.
	// Set for a resume, whose `answer` resolves it.
	known:    Maybe(Dependencies), // Owned.
	answer:   Answer, // Owned.
	// The images that existed as the job started.
	images:   ^mln_style.Shared_Sorted_Set(string), // Strong.
	// Auxiliary data keys sent with this job (forgotten on `NeedsData`).
	aux_keys: [dynamic]Data_Key, // Owned.
}

@(private)
running_destroy :: proc(self: ^Running) {
	in_flight_destroy(&self.job)
	if known, ok := &self.known.?; ok {
		dependencies_destroy(known)
	}
	answer_destroy(&self.answer)
	support.arc_release(self.images)
	delete(self.aux_keys)
	self^ = {}
}

// Make it with `dependency_wait_default`, and free it with
// `dependency_wait_destroy`.
@(private)
Dependency_Wait :: struct {
	glyphs:          Glyph_Wait, // Owned.
	images:          Image_Wait, // Owned.
	layer_resources: Layer_Resource_Wait, // Owned.
	// The stores' revisions (glyphs, images, layer resources) at the last
	// try: only new ones can change it.
	revisions:       Maybe([3]u64),
}

// Returns memory from `allocator`; free it with `dependency_wait_destroy`.
@(private)
dependency_wait_default :: proc(allocator := context.allocator) -> Dependency_Wait {
	return {glyphs = glyph_wait_default(allocator), layer_resources = layer_resource_wait_default(allocator)}
}

@(private)
dependency_wait_destroy :: proc(self: ^Dependency_Wait) {
	glyph_wait_destroy(&self.glyphs)
	image_wait_destroy(&self.images)
	layer_resource_wait_destroy(&self.layer_resources)
	self^ = {}
}

// A first try that answered `NeedsDeps`. Free it with `waiting_destroy`.
@(private)
Waiting :: struct {
	needs:  Dependencies, // Owned.
	wait:   Dependency_Wait, // Owned.
	images: ^mln_style.Shared_Sorted_Set(string), // Strong.
}

@(private)
waiting_destroy :: proc(self: ^Waiting) {
	dependencies_destroy(&self.needs)
	dependency_wait_destroy(&self.wait)
	support.arc_release(self.images)
	self^ = {}
}

// Free it with `resume_destroy`.
@(private)
Resume :: struct {
	known:  Dependencies, // Owned.
	answer: Answer, // Owned.
	images: ^mln_style.Shared_Sorted_Set(string), // Strong.
}

@(private)
resume_destroy :: proc(self: ^Resume) {
	dependencies_destroy(&self.known)
	answer_destroy(&self.answer)
	support.arc_release(self.images)
	self^ = {}
}

// Free it with `decode_destroy`.
@(private)
Decode :: struct {
	generation: u64,
	// The DEM's encoding; nil for a raster image.
	dem:        Maybe(mln_style.Raster_Encoding),
	work:       Decode_Work, // Owned.
}

@(private)
decode_destroy :: proc(self: ^Decode) {
	decode_work_destroy(&self.work)
	self^ = {}
}

// A decode holds an image only while it is queued or in flight. Free it with
// `decode_work_destroy`.
@(private)
Decode_Work :: union #no_nil {
	Decode_Work_Idle,
	Decode_Work_Queued,
	Decode_Work_Running,
	Decode_Work_Superseded,
}

@(private)
Decode_Work_Idle :: struct {}

// The image that waits for a lane. Strong: `Data(queued)` is the reference.
@(private)
Decode_Work_Queued :: distinct Data

@(private)
Decode_Work_Running :: struct {
	job:   In_Flight, // Owned.
	image: Data, // Strong.
}

@(private)
Decode_Work_Superseded :: struct {
	job:  In_Flight, // Owned.
	next: Data, // Strong. Nil for none.
}

@(private)
decode_work_destroy :: proc(self: ^Decode_Work) {
	switch &work in self {
	case Decode_Work_Idle:
	case Decode_Work_Queued:
		support.arc_release(Data(work))
	case Decode_Work_Running:
		in_flight_destroy(&work.job)
		support.arc_release(work.image)
	case Decode_Work_Superseded:
		in_flight_destroy(&work.job)
		support.arc_release(work.next)
	}
	self^ = {}
}

// Whether `result`, of a job that got the images `then`, branched on one
// that came or went by `now`.
@(private)
outdated_by :: proc(result: ^Job_Result, then, now: ^mln_style.Sorted_Set(string)) -> bool {
	deps: ^Dependencies
	switch &variant in result {
	case Layout_Output:
		deps = &variant.deps
	case Dependencies:
		deps = &variant
	case Job_Result_Needs_Data, Raster_Image, DEM_Data, Job_Result_Failed, Decoded_Resource, Sprite_Output:
		return false
	}
	for id in mln_style.sorted_set_iter(&deps.unavailable_images) {
		if mln_style.sorted_set_contains(now, id) {
			return true
		}
	}
	for id in deps.images {
		if mln_style.sorted_set_contains(then, id) && !mln_style.sorted_set_contains(now, id) {
			return true
		}
	}
	return false
}

// The pipeline of a tile of a source of `kind`, whose elevations, for
// a raster-dem source, are of `encoding`. Returns memory from `allocator`; free
// it with `pipeline_destroy`.
@(private)
pipeline_make :: proc(
	kind: Tile_Kind,
	encoding: mln_style.Raster_Encoding,
	generation: u64,
	params: Layout_Params,
	allocator := context.allocator,
) -> Pipeline {
	switch kind {
	case .Geometry:
		return new_clone(
			Layout {
				generation = generation,
				params = params,
				last_aux = make([dynamic]Aux_Snapshot, allocator),
				work = Layout_Work_Idle{},
				allocator = allocator,
			},
			allocator,
		)
	case .Raster:
		return Decode{generation = generation, work = Decode_Work_Idle{}}
	case .Dem:
		return Decode{generation = generation, dem = encoding, work = Decode_Work_Idle{}}
	}
	return {}
}

// The layout of a geometry tile's pipeline; nil for a decode. Borrowed: valid
// while the pipeline lives.
@(private)
pipeline_layout :: proc(self: ^Pipeline) -> ^Layout {
	layout, _ := self.(^Layout)
	return layout
}

@(private)
pipeline_generation :: proc(self: ^Pipeline) -> u64 {
	switch &variant in self {
	case ^Layout:
		return variant.generation
	case Decode:
		return variant.generation
	}
	return 0
}

// Whether work for the current generation is queued, in flight, waiting
// on dependencies, or ready to resume.
@(private)
pipeline_is_active :: proc(self: ^Pipeline) -> bool {
	switch &variant in self {
	case ^Layout:
		switch &work in variant.work {
		case Layout_Work_Idle:
			return false
		case Layout_Work_Superseded:
			return work.requeue
		case Layout_Work_Queued, Running, Waiting, Resume:
			return true
		}
	case Decode:
		switch &work in variant.work {
		case Decode_Work_Idle:
			return false
		case Decode_Work_Superseded:
			return work.next != nil
		case Decode_Work_Queued, Decode_Work_Running:
			return true
		}
	}
	return false
}

// Whether there is a job to submit, or dependencies to resolve.
@(private)
pipeline_has_work :: proc(self: ^Pipeline) -> bool {
	switch &variant in self {
	case ^Layout:
		switch _ in variant.work {
		case Waiting, Resume:
			return true
		case Layout_Work_Queued:
			return variant.data != nil && variant.style != nil
		case Layout_Work_Idle, Running, Layout_Work_Superseded:
			return false
		}
	case Decode:
		_, queued := variant.work.(Decode_Work_Queued)
		return queued
	}
	return false
}

// The job currently in flight on a worker, whether current or superseded; nil
// without one. Borrowed: valid until the work changes.
@(private)
pipeline_in_flight :: proc(self: ^Pipeline) -> ^In_Flight {
	switch &variant in self {
	case ^Layout:
		switch &work in variant.work {
		case Running:
			return &work.job
		case Layout_Work_Superseded:
			return &work.job
		case Layout_Work_Idle, Layout_Work_Queued, Waiting, Resume:
			return nil
		}
	case Decode:
		switch &work in variant.work {
		case Decode_Work_Running:
			return &work.job
		case Decode_Work_Superseded:
			return &work.job
		case Decode_Work_Idle, Decode_Work_Queued:
			return nil
		}
	}
	return nil
}

// Advances to `generation` and queues a new first-try layout, superseding
// any job in flight.
@(private)
layout_queue :: proc(self: ^Layout, generation: u64) {
	self.generation = generation
	switch &work in self.work {
	case Running:
		sync.atomic_store_explicit(&work.job.superseded.superseded, true, .Relaxed)
		job := work.job
		work.job = {}
		layout_work_destroy(&self.work)
		self.work = Layout_Work_Superseded {
			job     = job,
			requeue = true,
		}
	case Layout_Work_Superseded:
		work.requeue = true
	case Layout_Work_Idle, Layout_Work_Queued, Waiting, Resume:
		layout_work_destroy(&self.work)
		self.work = Layout_Work_Queued{}
	}
}

// Advances to `generation` and drops queued/waiting work, marking any job
// in flight superseded without requeuing.
@(private)
layout_clear_work :: proc(self: ^Layout, generation: u64) {
	self.generation = generation
	switch &work in self.work {
	case Running:
		sync.atomic_store_explicit(&work.job.superseded.superseded, true, .Relaxed)
		job := work.job
		work.job = {}
		layout_work_destroy(&self.work)
		self.work = Layout_Work_Superseded {
			job = job,
		}
	case Layout_Work_Superseded:
		work.requeue = false
	case Layout_Work_Idle, Layout_Work_Queued, Waiting, Resume:
		layout_work_destroy(&self.work)
		self.work = Layout_Work_Idle{}
	}
}

// The dependencies the work names, apart from what the tile shows; nil for work
// that names none. Borrowed: valid until the work changes.
@(private)
layout_dependencies :: proc(self: ^Layout) -> ^Dependencies {
	switch &work in self.work {
	case Running:
		known, _ := &work.known.?
		return known
	case Resume:
		return &work.known
	case Waiting:
		return &work.needs
	case Layout_Work_Idle, Layout_Work_Queued, Layout_Work_Superseded:
		return nil
	}
	return nil
}

// Moves the job in flight out of the work, for the two procs below. Leaves
// `Decode_Work_Idle`, and releases the images the work held. The caller owns
// `job`.
@(private = "file")
decode_take_job :: proc(work: ^Decode_Work) -> (job: In_Flight, in_flight: bool) {
	switch &variant in work {
	case Decode_Work_Running:
		job, in_flight = variant.job, true
		variant.job = {}
	case Decode_Work_Superseded:
		job, in_flight = variant.job, true
		variant.job = {}
	case Decode_Work_Idle, Decode_Work_Queued:
	}
	decode_work_destroy(work)
	return job, in_flight
}

// Advances to `generation` and queues `image`, superseding any decode in
// flight. Takes ownership of `image`, a strong reference.
@(private)
decode_queue :: proc(self: ^Decode, generation: u64, image: Data) {
	self.generation = generation
	if job, in_flight := decode_take_job(&self.work); in_flight {
		sync.atomic_store_explicit(&job.superseded.superseded, true, .Relaxed)
		self.work = Decode_Work_Superseded {
			job  = job,
			next = image,
		}
	} else {
		self.work = Decode_Work_Queued(image)
	}
}

// Advances to `generation` and clears queued work, marking any decode in
// flight superseded with nothing to decode next.
@(private)
decode_clear_work :: proc(self: ^Decode, generation: u64) {
	self.generation = generation
	if job, in_flight := decode_take_job(&self.work); in_flight {
		sync.atomic_store_explicit(&job.superseded.superseded, true, .Relaxed)
		self.work = Decode_Work_Superseded {
			job = job,
		}
	} else {
		self.work = Decode_Work_Idle{}
	}
}
