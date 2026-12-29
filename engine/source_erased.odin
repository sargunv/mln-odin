package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:strings"
import mln_style "mln:style"
import "mln:support"

// The source type contract erased: the registry holds each source type as an
// `^Erased_Source_Type`, and the tile store holds each source's origin as an
// `^Erased_Origin`.

// A job that describes a source's fetched data, answering through the
// `support.Task(Described(..))` it takes, which it takes ownership of. The
// description it answers with is a strong reference. Crosses threads.
@(private)
Describe_Job :: support.Task(support.Task(Described(mln_style.Erased_Description)))

// A job that describes a source's decoded image. Its argument and its result
// are the fields of the struct it is run with. Crosses threads.
@(private)
Describe_Image_Job :: support.Task(^Describe_Image_Job_Call)

// The argument and the result of a `Describe_Image_Job`:
//
//	call := Describe_Image_Job_Call{image = image}
//	support.task_run(&job, &call) // `call.described` is the result.
@(private)
Describe_Image_Job_Call :: struct {
	// The decoded image. Owned: the job takes ownership of it and leaves it
	// zero.
	image:     mln_style.Premultiplied_Image,
	// What the job found, for the caller to own: a strong reference to the
	// description, and an error in temp memory.
	described: Described(mln_style.Erased_Description),
}

// A source type, whichever it is (static `Source_Type_Type` or runtime
// `Tile_Source_Type`).
//
// An interface whose implementation holds the reference count (`owner`);
// release one with `erased_source_type_release`. Crosses threads.
@(private)
Erased_Source_Type :: struct {
	owner:  ^support.Arc, // the implementation's header
	vtable: ^Erased_Source_Type_VTable,
}

// The methods of `Erased_Source_Type`; what a nil one stands for is beside it.
@(private)
Erased_Source_Type_VTable :: struct {
	style:                   proc(
		self: ^Erased_Source_Type,
		allocator: runtime.Allocator,
	) -> ^mln_style.Erased_Style_Source_Type,
	supply:                  proc(
		self: ^Erased_Source_Type,
		source: ^mln_style.Source,
		allocator: runtime.Allocator,
	) -> Supply,
	// nil: nothing loads.
	plan_load:               proc(
		self: ^Erased_Source_Type,
		source: ^mln_style.Source,
		allocator: runtime.Allocator,
	) -> Source_Loading_Load(mln_style.Erased_Description),
	// nil: false.
	describes_in_background: proc(self: ^Erased_Source_Type) -> bool,
	// nil: false.
	describes_in_world:      proc(self: ^Erased_Source_Type) -> bool,
	// Takes ownership of `data`. nil: a job that fails.
	describe_job:            proc(
		self: ^Erased_Source_Type,
		source: ^mln_style.Source,
		world: ^mln_style.World_Mapping,
		data: Data,
		allocator: runtime.Allocator,
	) -> Describe_Job,
	// nil: a job that fails.
	describe_image_job:      proc(
		self: ^Erased_Source_Type,
		source: ^mln_style.Source,
		allocator: runtime.Allocator,
	) -> Describe_Image_Job,
	// nil: false.
	metadata_changed:        proc(self: ^Erased_Source_Type, previous, source: ^mln_style.Source) -> bool,
	// nil: none.
	attribution:             proc(
		self: ^Erased_Source_Type,
		source: ^mln_style.Source,
		allocator: runtime.Allocator,
	) -> (
		text: string,
		ok: bool,
	),
	// nil: nothing.
	offline:                 proc(
		self: ^Erased_Source_Type,
		source: ^mln_style.Source,
		allocator: runtime.Allocator,
	) -> Offline_Resources,
	// nil: fails.
	offline_tileset:         proc(
		self: ^Erased_Source_Type,
		source: ^mln_style.Source,
		tilejson: []u8,
		allocator: runtime.Allocator,
	) -> (
		tileset: mln_style.Tileset,
		err: Maybe(string),
	),
	// nil: a null value.
	query_feature_extension: proc(
		self: ^Erased_Source_Type,
		source: ^mln_style.Source,
		feature: ^Tile_Feature,
		extension: string,
		field: string,
		args: ^mln_style.Property_Map,
		allocator: runtime.Allocator,
	) -> (
		value: Feature_Extension_Value,
		err: mln_style.Error,
	),
}

// Releases one strong reference; the last frees the type. Nil is allowed.
@(private)
erased_source_type_release :: proc(self: ^Erased_Source_Type) {
	if self != nil {
		support.arc_release(self.owner)
	}
}

// The style half, which a style parses against: a new strong reference from
// `allocator`; release it with `mln_style.erased_style_source_type_release`.
@(private, require_results)
erased_source_type_style :: proc(
	self: ^Erased_Source_Type,
	allocator := context.allocator,
) -> ^mln_style.Erased_Style_Source_Type {
	return self.vtable.style(self, allocator)
}

// See `Source_Type_Type.supply`. Returns memory from `allocator`; free it with
// `supply_destroy`.
@(private, require_results)
erased_source_type_supply :: proc(
	self: ^Erased_Source_Type,
	source: ^mln_style.Source,
	allocator := context.allocator,
) -> Supply {
	return self.vtable.supply(self, source, allocator)
}

// See `Source_Type_Type.load`; a description is a strong reference. Returns
// memory from `allocator`; free it with `source_loading_load_destroy`.
@(private, require_results)
erased_source_type_plan_load :: proc(
	self: ^Erased_Source_Type,
	source: ^mln_style.Source,
	allocator := context.allocator,
) -> Source_Loading_Load(mln_style.Erased_Description) {
	if self.vtable.plan_load == nil {
		return Source_Loading_Load_Done{}
	}
	return self.vtable.plan_load(self, source, allocator)
}

// See `Source_Type_Type.DESCRIBES_IN_BACKGROUND`.
@(private, require_results)
erased_source_type_describes_in_background :: proc(self: ^Erased_Source_Type) -> bool {
	return self.vtable.describes_in_background != nil && self.vtable.describes_in_background(self)
}

// See `Source_Type_Type.DESCRIBES_IN_WORLD`.
@(private, require_results)
erased_source_type_describes_in_world :: proc(self: ^Erased_Source_Type) -> bool {
	return self.vtable.describes_in_world != nil && self.vtable.describes_in_world(self)
}

// The job that describes `data`, which was fetched for `source` or is nil, in
// `world` (`Source_Type_Type.describe`), which keeps copies of the source's
// options and of `world`. Takes ownership of `data`, a strong reference.
// Returns memory from `allocator`, which any thread can free from: run or
// discard the job once.
@(private, require_results)
erased_source_type_describe_job :: proc(
	self: ^Erased_Source_Type,
	source: ^mln_style.Source,
	world: ^mln_style.World_Mapping,
	data: Data,
	allocator := context.allocator,
) -> Describe_Job {
	if self.vtable.describe_job != nil {
		return self.vtable.describe_job(self, source, world, data, allocator)
	}
	support.arc_release(data)
	return support.task_make(
		job_name_make(source, allocator),
		proc(name: ^Job_Name, respond: support.Task(Described(mln_style.Erased_Description))) {
			respond := respond
			err := mln_style.error_failedf("a %s source fetches nothing", name.name)
			support.task_run(&respond, Described(mln_style.Erased_Description){err = err})
		},
		job_name_destroy,
		allocator,
	)
}

// The job that describes the decoded image fetched for `source`
// (`Source_Type_Type.describe_image`), which keeps a copy of the source's
// options. Returns memory from `allocator`, which any thread can free from: run
// or discard the job once.
@(private, require_results)
erased_source_type_describe_image_job :: proc(
	self: ^Erased_Source_Type,
	source: ^mln_style.Source,
	allocator := context.allocator,
) -> Describe_Image_Job {
	if self.vtable.describe_image_job != nil {
		return self.vtable.describe_image_job(self, source, allocator)
	}
	return support.task_make(job_name_make(source, allocator), proc(name: ^Job_Name, call: ^Describe_Image_Job_Call) {
			mln_style.bitmap_image_destroy(&call.image)
			call.described = {
				err = mln_style.error_failedf("a %s source fetches no image", name.name),
			}
		}, job_name_destroy, allocator)
}

// See `Source_Type_Type.metadata_changed`.
@(private, require_results)
erased_source_type_metadata_changed :: proc(self: ^Erased_Source_Type, previous, source: ^mln_style.Source) -> bool {
	return self.vtable.metadata_changed != nil && self.vtable.metadata_changed(self, previous, source)
}

// See `Source_Type_Type.attribution`. Returns memory from `allocator`; free it
// with `delete`.
@(private, require_results)
erased_source_type_attribution :: proc(
	self: ^Erased_Source_Type,
	source: ^mln_style.Source,
	allocator := context.allocator,
) -> (
	text: string,
	ok: bool,
) {
	if self.vtable.attribution == nil {
		return
	}
	return self.vtable.attribution(self, source, allocator)
}

// See `Source_Type_Type.offline`. Only offline downloads ask. Returns memory
// from `allocator`; free it with `offline_resources_destroy`.
@(private, require_results)
erased_source_type_offline :: proc(
	self: ^Erased_Source_Type,
	source: ^mln_style.Source,
	allocator := context.allocator,
) -> Offline_Resources {
	if self.vtable.offline == nil {
		return Offline_Resources_None{}
	}
	return self.vtable.offline(self, source, allocator)
}

// See `Source_Type_Type.offline_tileset`. Only offline downloads ask. Returns
// memory from `allocator`; free it with `mln_style.tileset_destroy`. The error
// lives in temp memory.
@(private, require_results)
erased_source_type_offline_tileset :: proc(
	self: ^Erased_Source_Type,
	source: ^mln_style.Source,
	tilejson: []u8,
	allocator := context.allocator,
) -> (
	tileset: mln_style.Tileset,
	err: Maybe(string),
) {
	if self.vtable.offline_tileset == nil {
		info := mln_style.source_info(source)
		return {}, fmt.tprintf("a %s source has no TileJSON", info.name)
	}
	return self.vtable.offline_tileset(self, source, tilejson, allocator)
}

// See `Source_Type_Type.query_feature_extension`; `args` can be nil. Returns
// memory from `allocator`; free it with `feature_extension_value_destroy`. The
// error lives in temp memory.
@(private, require_results)
erased_source_type_query_feature_extension :: proc(
	self: ^Erased_Source_Type,
	source: ^mln_style.Source,
	feature: ^Tile_Feature,
	extension: string,
	field: string,
	args: ^mln_style.Property_Map,
	allocator := context.allocator,
) -> (
	value: Feature_Extension_Value,
	err: mln_style.Error,
) {
	if self.vtable.query_feature_extension == nil {
		return {}, nil
	}
	return self.vtable.query_feature_extension(self, source, feature, extension, field, args, allocator)
}

// What a default job captures: the name of the source's type. Crosses threads.
@(private = "file")
Job_Name :: struct {
	name:      string, // Owned.
	allocator: runtime.Allocator,
}

@(private = "file")
job_name_make :: proc(source: ^mln_style.Source, allocator: runtime.Allocator) -> Job_Name {
	info := mln_style.source_info(source)
	return {name = strings.clone(info.name, allocator), allocator = allocator}
}

@(private = "file")
job_name_destroy :: proc(self: ^Job_Name) {
	delete(self.name, self.allocator)
	self^ = {}
}

// The `Erased_Source_Type` of the compile-time source type `type`, which
// `erased_entry` returns. Lives behind a refcount. Crosses threads.
@(private = "file")
Entry :: struct($S, $D: typeid) {
	using arc:          support.Arc,
	erased_source_type: Erased_Source_Type,
	type:               ^Source_Type_Type(S, D), // Borrowed: the type's constant table.
}

// Takes ownership of `description`, which `destroy_description` (nil when `D`
// owns nothing) destroys with the last reference. Returns memory from
// `allocator` with one strong reference; release it with `support.arc_release`.
@(private = "file", require_results)
erase :: proc(
	description: $D,
	destroy_description: proc(description: ^D),
	allocator := context.allocator,
) -> mln_style.Erased_Description {
	return support.arc_erased_create(support.erased_make(description, destroy_description, allocator), allocator)
}

// Erases the description, which it takes ownership of, and passes the error on.
@(private = "file", require_results)
described_erase :: proc(
	described: Described($D),
	destroy_description: proc(description: ^D),
	allocator: runtime.Allocator,
) -> Described(mln_style.Erased_Description) {
	result := Described(mln_style.Erased_Description) {
		err = described.err,
	}
	if value, ok := described.value.?; ok {
		result.value = erase(value, destroy_description, allocator)
	}
	return result
}

// Copies the options of a source of the style half `S`. Returns memory from
// `allocator`; free it with `options_destroy`.
@(private = "file", require_results)
options_clone :: proc(
	$S: typeid,
	options: ^$O,
	allocator: runtime.Allocator,
) -> O where O ==
	intrinsics.type_field_type(S, "options") {
	vtable := mln_style.style_source_type_vtable(S)
	return vtable.clone_options(options, allocator) if vtable.clone_options != nil else options^
}

// For the options of a source of the style half `S`.
@(private = "file")
options_destroy :: proc($S: typeid, options: ^$O) where O == intrinsics.type_field_type(S, "options") {
	vtable := mln_style.style_source_type_vtable(S)
	if vtable.destroy_options != nil {
		vtable.destroy_options(options)
	}
}

// The description of `source`, a source of the style half `S`, as a `D`; nil
// until it loads or for another type's. Borrowed: valid while `source` lives.
@(private = "file", require_results)
description :: proc($S: typeid, source: ^mln_style.Source, $D: typeid) -> ^D {
	typed_data := mln_style.source_data_recover(S, source)
	if typed_data == nil {
		return nil
	}
	return mln_style.source_data_description(typed_data, D)
}

// What the job of `describe_job` captures. Crosses threads.
@(private = "file")
Describe_Job_Captures :: struct($S, $D: typeid) {
	type:      ^Source_Type_Type(S, D), // Borrowed: the type's constant table.
	options:   intrinsics.type_field_type(S, "options"), // Owned.
	typed:     bool, // Whether the source is of the style half `S`; only then is `options` set.
	world:     mln_style.World_Mapping, // Owned.
	data:      Data, // Strong; may be nil.
	allocator: runtime.Allocator,
}

// What the `respond` that the type's `describe` gets captures. Crosses
// threads.
@(private = "file")
Describe_Respond_Captures :: struct($S, $D: typeid) {
	respond:   support.Task(Described(mln_style.Erased_Description)), // Owned.
	type:      ^Source_Type_Type(S, D), // Borrowed: the type's constant table.
	allocator: runtime.Allocator,
}

// What the job of `describe_image_job` captures. Crosses threads.
@(private = "file")
Describe_Image_Job_Captures :: struct($S, $D: typeid) {
	type:      ^Source_Type_Type(S, D), // Borrowed: the type's constant table.
	options:   intrinsics.type_field_type(S, "options"), // Owned.
	typed:     bool, // Whether the source is of the style half `S`; only then is `options` set.
	allocator: runtime.Allocator,
}

// The `Erased_Source_Type` vtable of `Entry(S, D)`, whose slots cast the
// interface back to its `Entry`.
@(private = "file")
entry_vtable :: proc($S, $D: typeid) -> ^Erased_Source_Type_VTable {
	@(static, rodata)
	vtable := Erased_Source_Type_VTable {
		style = proc(self: ^Erased_Source_Type, allocator: runtime.Allocator) -> ^mln_style.Erased_Style_Source_Type {
			return mln_style.style_source_entry(S, allocator)
		},
		supply = proc(self: ^Erased_Source_Type, source: ^mln_style.Source, allocator: runtime.Allocator) -> Supply {
			return container_of(self, Entry(S, D), "erased_source_type").type.supply(source, allocator)
		},
		plan_load = proc(
			self: ^Erased_Source_Type,
			source: ^mln_style.Source,
			allocator: runtime.Allocator,
		) -> Source_Loading_Load(mln_style.Erased_Description) {
			self := container_of(self, Entry(S, D), "erased_source_type")
			typed_data := mln_style.source_data_recover(S, source)
			if typed_data == nil || self.type.load == nil {
				return Source_Loading_Load_Done{}
			}
			switch load in self.type.load(typed_data, allocator) {
			case Source_Loading_Load_Done:
				return load
			case D:
				return erase(load, self.type.destroy_description, allocator)
			case Source_Loading_Load_Describe:
				return load
			case Fetch:
				return load
			}
			return {}
		},
		describes_in_background = proc(self: ^Erased_Source_Type) -> bool {
			return container_of(self, Entry(S, D), "erased_source_type").type.DESCRIBES_IN_BACKGROUND
		},
		describes_in_world = proc(self: ^Erased_Source_Type) -> bool {
			return container_of(self, Entry(S, D), "erased_source_type").type.DESCRIBES_IN_WORLD
		},
		// Takes ownership of `data`. The job fails with "a source of another type" for
		// a `source` that isn't of the style half `S`.
		describe_job = proc(
			self: ^Erased_Source_Type,
			source: ^mln_style.Source,
			world: ^mln_style.World_Mapping,
			data: Data,
			allocator: runtime.Allocator,
		) -> Describe_Job {
			self := container_of(self, Entry(S, D), "erased_source_type")
			captures := Describe_Job_Captures(S, D) {
				type      = self.type,
				world     = mln_style.world_mapping_clone(world),
				data      = data,
				allocator = allocator,
			}
			// `data<S>(source)` of the file, which the parameter hides here.
			if typed_data := mln_style.source_data_recover(S, source); typed_data != nil {
				captures.options = options_clone(S, &typed_data.options, allocator)
				captures.typed = true
			}
			return support.task_make(
				captures,
				proc(
					captured: ^Describe_Job_Captures(S, D),
					respond: support.Task(Described(mln_style.Erased_Description)),
				) {
					respond := respond
					if !captured.typed {
						err := mln_style.error_failed("a source of another type")
						support.task_run(&respond, Described(mln_style.Erased_Description){err = err})
						return
					}
					if captured.type.describe == nil {
						info := mln_style.style_source_type_vtable(S).info
						err := mln_style.error_failedf("a %s source fetches nothing", info.name)
						support.task_run(&respond, Described(mln_style.Erased_Description){err = err})
						return
					}
					data := captured.data
					captured.data = nil
					captured.type.describe(
						&captured.options,
						&captured.world,
						data,
						support.task_make(
							Describe_Respond_Captures(S, D){respond, captured.type, captured.allocator},
							proc(captured: ^Describe_Respond_Captures(S, D), described: Described(D)) {
								support.task_run(
									&captured.respond,
									described_erase(described, captured.type.destroy_description, captured.allocator),
								)
							},
							proc(captured: ^Describe_Respond_Captures(S, D)) {support.task_discard(&captured.respond)},
							captured.allocator,
						),
					)
				},
				proc(captured: ^Describe_Job_Captures(S, D)) {
					if captured.typed {
						options_destroy(S, &captured.options)
					}
					mln_style.world_mapping_destroy(&captured.world)
					support.arc_release(captured.data)
					captured^ = {}
				},
				allocator,
			)
		},
		// The job fails with "a source of another type" for a `source` that isn't of
		// the style half `S`.
		describe_image_job = proc(
			self: ^Erased_Source_Type,
			source: ^mln_style.Source,
			allocator: runtime.Allocator,
		) -> Describe_Image_Job {
			self := container_of(self, Entry(S, D), "erased_source_type")
			captures := Describe_Image_Job_Captures(S, D) {
				type      = self.type,
				allocator = allocator,
			}
			if typed_data := mln_style.source_data_recover(S, source); typed_data != nil {
				captures.options = options_clone(S, &typed_data.options, allocator)
				captures.typed = true
			}
			return support.task_make(
				captures,
				proc(captured: ^Describe_Image_Job_Captures(S, D), call: ^Describe_Image_Job_Call) {
					image := call.image
					call.image = {}
					if !captured.typed {
						mln_style.bitmap_image_destroy(&image)
						call.described = {
							err = mln_style.error_failed("a source of another type"),
						}
						return
					}
					if captured.type.describe_image == nil {
						mln_style.bitmap_image_destroy(&image)
						info := mln_style.style_source_type_vtable(S).info
						call.described = {
							err = mln_style.error_failedf("a %s source fetches no image", info.name),
						}
						return
					}
					call.described = described_erase(
						captured.type.describe_image(&captured.options, image, captured.allocator),
						captured.type.destroy_description,
						captured.allocator,
					)
				},
				proc(captured: ^Describe_Image_Job_Captures(S, D)) {
					if captured.typed {
						options_destroy(S, &captured.options)
					}
					captured^ = {}
				},
				allocator,
			)
		},
		metadata_changed = proc(self: ^Erased_Source_Type, previous, source: ^mln_style.Source) -> bool {
			self := container_of(self, Entry(S, D), "erased_source_type")
			return(
				mln_style.source_data_recover(S, previous) != nil &&
				mln_style.source_data_recover(S, source) != nil &&
				self.type.metadata_changed != nil &&
				self.type.metadata_changed(description(S, previous, D), description(S, source, D)) \
			)
		},
		attribution = proc(
			self: ^Erased_Source_Type,
			source: ^mln_style.Source,
			allocator: runtime.Allocator,
		) -> (
			text: string,
			ok: bool,
		) {
			self := container_of(self, Entry(S, D), "erased_source_type")
			typed_data := mln_style.source_data_recover(S, source)
			if typed_data == nil || self.type.attribution == nil {
				return
			}
			return self.type.attribution(typed_data, allocator)
		},
		offline = proc(
			self: ^Erased_Source_Type,
			source: ^mln_style.Source,
			allocator: runtime.Allocator,
		) -> Offline_Resources {
			self := container_of(self, Entry(S, D), "erased_source_type")
			typed_data := mln_style.source_data_recover(S, source)
			if typed_data == nil || self.type.offline == nil {
				return Offline_Resources_None{}
			}
			return self.type.offline(typed_data, allocator)
		},
		// Fails with "a source of another type" for a `source` that isn't of the style
		// half `S`.
		offline_tileset = proc(
			self: ^Erased_Source_Type,
			source: ^mln_style.Source,
			tilejson: []u8,
			allocator: runtime.Allocator,
		) -> (
			tileset: mln_style.Tileset,
			err: Maybe(string),
		) {
			self := container_of(self, Entry(S, D), "erased_source_type")
			typed_data := mln_style.source_data_recover(S, source)
			if typed_data == nil {
				return {}, "a source of another type"
			}
			if self.type.offline_tileset == nil {
				info := mln_style.style_source_type_vtable(S).info
				return {}, fmt.tprintf("a %s source has no TileJSON", info.name)
			}
			return self.type.offline_tileset(typed_data, tilejson, allocator)
		},
		query_feature_extension = proc(
			self: ^Erased_Source_Type,
			source: ^mln_style.Source,
			feature: ^Tile_Feature,
			extension: string,
			field: string,
			args: ^mln_style.Property_Map,
			allocator: runtime.Allocator,
		) -> (
			value: Feature_Extension_Value,
			err: mln_style.Error,
		) {
			self := container_of(self, Entry(S, D), "erased_source_type")
			if self.type.query_feature_extension == nil {
				return {}, nil
			}
			return self.type.query_feature_extension(source, feature, extension, field, args, allocator)
		},
	}
	return &vtable
}

// The source type `type` as an `^Erased_Source_Type`: a new strong reference
// from `allocator`; release it with `erased_source_type_release`. `type` must
// live as long as the process.
@(private, require_results)
erased_entry :: proc(type: ^Source_Type_Type($S, $D), allocator := context.allocator) -> ^Erased_Source_Type {
	entry := support.arc_create(Entry(S, D){type = type}, allocator)
	entry.erased_source_type = {
		owner  = &entry.arc,
		vtable = entry_vtable(S, D),
	}
	return &entry.erased_source_type
}

// What an origin's update takes in, whatever its type. Stack-built; never
// stored.
@(private)
Update_Parts :: struct {
	source:         ^mln_style.Source, // Borrowed: valid for the update.
	tiles:          ^Source_Tiles, // Borrowed: valid for the update.
	ctx:            ^Store_Context, // Borrowed: valid for the update.
	map_:           ^Source_Map_Settings `debug:"map"`, // Borrowed: valid for the update.
	needs_relayout: bool,
}

// A tile origin, whichever its type.
//
// An interface, embedded in the box that `erased_origin_create` makes, an owned
// `^Erased_Origin` that `erased_origin_destroy` frees. A tile's state is a
// `support.Erased` that the tile owns and lends as an `any`.
@(private)
Erased_Origin :: struct {
	vtable: ^Erased_Origin_VTable,
}

@(private)
Erased_Origin_VTable :: struct {
	kind:           proc(self: ^Erased_Origin) -> Tile_Kind,
	source_version: proc(self: ^Erased_Origin) -> u64,
	update:         proc(self: ^Erased_Origin, parts: Update_Parts) -> Maybe(Cover),
	start:          proc(self: ^Erased_Origin, tile: ^Tile_Update) -> support.Erased,
	// Takes ownership of `reply`.
	receive:        proc(self: ^Erased_Origin, state: any, reply: support.Erased, tile: ^Tile_Update),
	set_necessity:  proc(self: ^Erased_Origin, state: any, previous: Maybe(Tile_Necessity), tile: ^Tile_Update),
	refresh:        proc(self: ^Erased_Origin, state: any, tile: ^Tile_Update) -> bool,
	retry:          proc(self: ^Erased_Origin, state: any, tile: ^Tile_Update),
	failed:         proc(self: ^Erased_Origin, state: any, tile: ^Tile_Update),
	// Destroys the origin and frees its box.
	destroy:        proc(self: ^Erased_Origin),
}

// Takes ownership of `origin`, an implementation of `type`, which must live as
// long as the origin. Returns a box from `allocator`; free it with
// `erased_origin_destroy`.
@(private, require_results)
erased_origin_create :: proc(
	origin: $O,
	type: ^Tile_Origin_Type(O, $T, $R),
	allocator := context.allocator,
) -> ^Erased_Origin {
	box := new(Origin_Box(O, T, R), allocator)
	box^ = {
		erased_origin = {vtable = erased_origin_vtable(O, T, R)},
		type = type,
		origin = origin,
		allocator = allocator,
	}
	return &box.erased_origin
}

// Destroys the origin and frees its box. Nil is allowed.
@(private)
erased_origin_destroy :: proc(self: ^Erased_Origin) {
	if self != nil {
		self.vtable.destroy(self)
	}
}

// See `Tile_Origin_Type.kind`.
@(private, require_results)
erased_origin_kind :: proc(self: ^Erased_Origin) -> Tile_Kind {
	return self.vtable.kind(self)
}

// See `Tile_Origin_Type.source_version`.
@(private, require_results)
erased_origin_source_version :: proc(self: ^Erased_Origin) -> u64 {
	return self.vtable.source_version(self)
}

// See `Tile_Origin_Type.update`.
@(private, require_results)
erased_origin_update :: proc(self: ^Erased_Origin, parts: Update_Parts) -> Maybe(Cover) {
	return self.vtable.update(self, parts)
}

// Starts a new tile and returns the origin's state of it, a box from the
// allocator of the origin's own; free it with `support.erased_destroy`.
@(private, require_results)
erased_origin_start :: proc(self: ^Erased_Origin, tile: ^Tile_Update) -> support.Erased {
	return self.vtable.start(self, tile)
}

// Takes in `reply`, which came for the tile's latest load; one of another type
// is destroyed unread. Takes ownership of `reply`; borrows `state`, the
// origin's of the tile, as the hooks below do.
@(private)
erased_origin_receive :: proc(self: ^Erased_Origin, state: any, reply: support.Erased, tile: ^Tile_Update) {
	self.vtable.receive(self, state, reply, tile)
}

// See `Tile_Origin_Type.set_necessity`.
@(private)
erased_origin_set_necessity :: proc(
	self: ^Erased_Origin,
	state: any,
	previous: Maybe(Tile_Necessity),
	tile: ^Tile_Update,
) {
	self.vtable.set_necessity(self, state, previous, tile)
}

// See `Tile_Origin_Type.refresh`; true for a state of another type.
@(private, require_results)
erased_origin_refresh :: proc(self: ^Erased_Origin, state: any, tile: ^Tile_Update) -> bool {
	return self.vtable.refresh(self, state, tile)
}

// See `Tile_Origin_Type.retry`.
@(private)
erased_origin_retry :: proc(self: ^Erased_Origin, state: any, tile: ^Tile_Update) {
	self.vtable.retry(self, state, tile)
}

// See `Tile_Origin_Type.failed`.
@(private)
erased_origin_failed :: proc(self: ^Erased_Origin, state: any, tile: ^Tile_Update) {
	self.vtable.failed(self, state, tile)
}

// `state` as a tile's state `T`, the tile type of the origin, which every tile
// of a source has; asserts that it is one, and is nil otherwise. Borrowed:
// valid while the tile's state lives.
@(private, require_results)
typed :: proc($T: typeid, state: any) -> ^T {
	value, ok := &state.(T)
	assert(ok, "a tile's state is of its source's origin") // The store mixed up its sources' tiles.
	return value
}

// The box of an origin with its table.
@(private = "file")
Origin_Box :: struct($O, $T, $R: typeid) {
	erased_origin: Erased_Origin,
	type:          ^Tile_Origin_Type(O, T, R), // Borrowed: the origin's constant table.
	origin:        O, // Owned.
	allocator:     runtime.Allocator,
}

// The `Erased_Origin` vtable of `Origin_Box(O, T, R)`, whose slots cast the
// interface back to its `Origin_Box` and call the table's procs with the
// `Origin_Update` or `Load_Context` they build, or do what a nil one stands
// for.
@(private = "file")
erased_origin_vtable :: proc($O, $T, $R: typeid) -> ^Erased_Origin_VTable {
	@(static, rodata)
	vtable := Erased_Origin_VTable {
		kind = proc(self: ^Erased_Origin) -> Tile_Kind {
			box := container_of(self, Origin_Box(O, T, R), "erased_origin")
			return box.type.kind(&box.origin)
		},
		source_version = proc(self: ^Erased_Origin) -> u64 {
			box := container_of(self, Origin_Box(O, T, R), "erased_origin")
			return box.type.source_version(&box.origin) if box.type.source_version != nil else 0
		},
		update = proc(self: ^Erased_Origin, parts: Update_Parts) -> Maybe(Cover) {
			box := container_of(self, Origin_Box(O, T, R), "erased_origin")
			update := Origin_Update{parts}
			return box.type.update(&box.origin, &update)
		},
		start = proc(self: ^Erased_Origin, tile: ^Tile_Update) -> support.Erased {
			box := container_of(self, Origin_Box(O, T, R), "erased_origin")
			cx := Load_Context {
				tile = tile,
			}
			return support.erased_make(box.type.start(&box.origin, &cx), box.type.destroy_tile, box.allocator)
		},
		receive = proc(self: ^Erased_Origin, state: any, reply: support.Erased, tile: ^Tile_Update) {
			box := container_of(self, Origin_Box(O, T, R), "erased_origin")
			reply := reply
			if typed_state := typed(T, state); typed_state != nil {
				if boxed, ok := support.erased_get(reply, R); ok {
					// The reply moves out of its box, which then owns the zero value.
					value := boxed^
					boxed^ = {}
					cx := Load_Context {
						tile = tile,
					}
					box.type.receive(&box.origin, typed_state, value, &cx)
				}
			}
			support.erased_destroy(&reply)
		},
		set_necessity = proc(self: ^Erased_Origin, state: any, previous: Maybe(Tile_Necessity), tile: ^Tile_Update) {
			box := container_of(self, Origin_Box(O, T, R), "erased_origin")
			if typed_state := typed(T, state); typed_state != nil && box.type.set_necessity != nil {
				cx := Load_Context {
					tile = tile,
				}
				box.type.set_necessity(&box.origin, typed_state, previous, &cx)
			}
		},
		refresh = proc(self: ^Erased_Origin, state: any, tile: ^Tile_Update) -> bool {
			box := container_of(self, Origin_Box(O, T, R), "erased_origin")
			typed_state := typed(T, state)
			if typed_state == nil || box.type.refresh == nil {
				return true
			}
			cx := Load_Context {
				tile = tile,
			}
			return box.type.refresh(&box.origin, typed_state, &cx)
		},
		retry = proc(self: ^Erased_Origin, state: any, tile: ^Tile_Update) {
			box := container_of(self, Origin_Box(O, T, R), "erased_origin")
			if typed_state := typed(T, state); typed_state != nil && box.type.retry != nil {
				cx := Load_Context {
					tile = tile,
				}
				box.type.retry(&box.origin, typed_state, &cx)
			}
		},
		failed = proc(self: ^Erased_Origin, state: any, tile: ^Tile_Update) {
			box := container_of(self, Origin_Box(O, T, R), "erased_origin")
			if typed_state := typed(T, state); typed_state != nil && box.type.failed != nil {
				cx := Load_Context {
					tile = tile,
				}
				box.type.failed(&box.origin, typed_state, &cx)
			}
		},
		destroy = proc(self: ^Erased_Origin) {
			box := container_of(self, Origin_Box(O, T, R), "erased_origin")
			if box.type.destroy != nil {
				box.type.destroy(&box.origin)
			}
			free(box, box.allocator)
		},
	}
	return &vtable
}
