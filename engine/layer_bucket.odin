package mln_engine

import "base:runtime"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// Buckets: what a tile's layout makes of a layer group's features for the
// layers' draws, their vertices, indices and paint values. Workers build
// buckets and send them to the render thread, which owns each one once, in
// its tile's contents, as a `Bucket_Stored` bucket behind an
// `^Erased_Bucket`. A layer type's bucket names its data to an `Upload`; the
// engine keeps the rest: the bucket's identity, whether it uploaded, and the
// feature-state rewrites of its paint values.

// The state of each feature of a source layer, by the feature's id. Owned
// keys and values.
Feature_States :: map[string]mln_style.Feature_State

// The state of each feature of each source layer, by source layer and
// feature id. Owned keys and values.
Layer_Feature_States :: map[string]Feature_States

// What a layout makes of a tile for a group of layers: the vertices,
// indices and paint values that their draws read.
//
// The engine moves a bucket from the worker to the render thread and uploads
// it.
//
// One package variable per bucket struct `B`, in the package of its layer type,
// which lives as long as the process.
Bucket_Type :: struct($B: typeid) {
	// Names the bucket's `Geometry_List`s and `Layer_Binders` to `up`: the
	// engine moves them into the context's stores once the bucket reaches
	// the render thread, and rewrites the binders' values where feature
	// state changes.
	upload:        proc(self: ^B, up: ^Upload),
	// The range of vertex heights in meters, including zero, if the
	// geometry has Z. Zero heights still describe raised geometry. nil: none.
	height_range:  proc(self: ^B) -> Maybe(mln_style.Range(f32)),
	// How far above the ground, in meters, the bucket's highest content
	// is raised, for a layer whose content's elevation is an expression.
	// nil: 0.
	max_elevation: proc(self: ^B) -> f32,
	// How far below the ground, in meters (0 or negative), the bucket's
	// lowest data-driven content reaches for `layer_id`. nil: 0.
	min_elevation: proc(self: ^B, layer_id: string) -> f32,
	// The passes that `layer`, one of the layers it was laid out for, draws the
	// bucket in: a bucket can hold visible content that the style alone
	// doesn't tell of. nil: the layer's.
	render_passes: proc(self: ^B, layer: ^Erased_Evaluated_Layer) -> Passes,
	// A copy from `context.allocator`.
	clone:         proc(self: ^B) -> B,
	// Frees what the bucket owns. Runs with the allocator that the bucket is
	// boxed from (`erase`) as `context.allocator`.
	destroy:       proc(self: ^B),
	// What a worker sends of the bucket. `read` makes the bucket from
	// `context.allocator`.
	write:         proc(self: ^B, w: ^mln_wire.Writer),
	read:          proc(r: ^mln_wire.Reader) -> (value: B, ok: bool),
}

// What a bucket names its data to, in its type's `upload`. Stack-built; never
// stored.
Upload :: struct {
	kind: Kind,
}

@(private = "file")
Kind :: union #no_nil {
	// Moves the data into the context's stores.
	Geometry_Upload,
	Kind_Step,
	Kind_Repaint,
	Kind_Feature_State,
}

// Advances the transitions of the layer `layer_id`, and records the most that a
// stream needs.
@(private = "file")
Kind_Step :: struct {
	layer_id: string, // Borrowed: valid until the upload returns.
	paint:    any, // Borrowed: valid until the upload returns.
	step:     Paint_Step,
}

// Prepares all streams of the layer `layer_id` before changing any of them. Icon
// and text rows, for instance, can require different layout resources.
@(private = "file")
Kind_Repaint :: struct {
	layer_id: string, // Borrowed: valid until the upload returns.
	paint:    any, // Borrowed: valid until the upload returns.
	tile:     ^Repaint_Tile, // Borrowed: valid until the upload returns.
	// What replaces the rows of each stream. Owned; in temp memory.
	rows:     [dynamic]support.Task(^Bucket_Geometry),
	// Whether a stream needs a layout.
	failed:   bool,
}

// Rewrites the binders of the layer `layer_id` for `states`, the states of
// `layer`'s features, and records whether any read them.
@(private = "file")
Kind_Feature_State :: struct {
	states:   ^Feature_States, // Borrowed: valid until the upload returns.
	layer:    ^Tile_Layer, // Borrowed: valid until the upload returns.
	layer_id: string, // Borrowed: valid until the upload returns.
	rewrote:  bool,
}

// The upload of a bucket whose geometry `geometry` keeps, through `res`:
// what the engine makes as a bucket reaches the render thread, for a
// type's tests of its buckets. Borrows both.
upload_geometry :: proc(geometry: ^Bucket_Geometry, res: ^Resources) -> Upload {
	return {kind = Geometry_Upload{geometry = geometry, context_ = res.context_}}
}

// What the context's device allows, where the upload moves data: a bucket names
// only the vectors its draws read there. nil where the upload rewrites the
// binders' values, and moves nothing. Borrowed: valid
// until the upload returns.
@(require_results)
upload_caps :: proc(self: ^Upload) -> ^mln_gfx.Caps {
	upload, ok := &self.kind.(Geometry_Upload)
	return &upload.context_.caps if ok else nil
}

// Whether the uploaded geometry can be cut to cover missing tiles of a
// sparse source. False when updating feature state.
@(require_results)
upload_sparse :: proc(self: ^Upload) -> bool {
	upload, ok := &self.kind.(Geometry_Upload)
	return ok && upload.geometry.sparse
}

// Names `list`, vertices that the bucket's draws read (`bucket_vertices`).
upload_list :: proc(self: ^Upload, list: ^Geometry_List($V)) {
	if geometry, ok := &self.kind.(Geometry_Upload); ok {
		geometry_upload_move_vertices(geometry, list)
	}
}

// Names `indexes`, which the bucket's draws draw (`bucket_indexes`).
upload_indexes :: proc(self: ^Upload, indexes: ^Geometry_List(u16)) {
	if geometry, ok := &self.kind.(Geometry_Upload); ok {
		geometry_upload_move_indexes(geometry, indexes)
	}
}

// Keeps the vertices that `make_` makes of the vertices of `list`, for
// `derived_vertices`. Before `list` is named. `make_` is called at most once;
// the upload takes ownership of what it returns.
upload_derive :: proc {
	upload_derive_plain,
	upload_derive_data,
}

upload_derive_plain :: proc(self: ^Upload, list: ^Geometry_List($V), make_: proc(vertices: []V) -> [dynamic]$Derived) {
	if geometry, ok := &self.kind.(Geometry_Upload); ok {
		if source, derives := geometry_upload_derives(geometry, list); derives {
			geometry_upload_keep_derived(geometry, list, make_(source))
		}
	}
}

upload_derive_data :: proc(
	self: ^Upload,
	list: ^Geometry_List($V),
	make_: proc(vertices: []V, data: $D) -> [dynamic]$Derived,
	data: D,
) {
	if geometry, ok := &self.kind.(Geometry_Upload); ok {
		if source, derives := geometry_upload_derives(geometry, list); derives {
			geometry_upload_keep_derived(geometry, list, make_(source, data))
		}
	}
}

// Names `binders`, whose values the bucket's draws read (`paint_vertices`).
// Dynamic values stay with the bucket.
upload_binders :: proc(self: ^Upload, binders: ^Layer_Binders($P), binders_type: ^Paint_Binders_Type(P, $V)) {
	for &layer in binders.layers {
		upload_paint(self, layer.id, &layer.binders, binders_type)
	}
}

// Names `binders`, one row per feature, padded to a whole number of RGBA texels,
// which the bucket's draws read (`feature_rows_upload`). Dynamic rows stay with
// the bucket.
upload_rows :: proc(self: ^Upload, binders: ^Layer_Binders($P), binders_type: ^Paint_Binders_Type(P, $V)) {
	for &layer in binders.layers {
		upload_paint_rows(self, layer.id, &layer.binders, binders_type)
	}
}

// Names the rows of a single paint set, such as a symbol layer's icons, as
// `upload_rows` names each layer's.
upload_paint_rows :: proc(self: ^Upload, layer_id: string, binders: ^$P, binders_type: ^Paint_Binders_Type(P, $V)) {
	#partial switch &kind in self.kind {
	case Geometry_Upload:
		if !kind.context_.caps.binds_vertex_buffers {
			geometry_upload_move_rows(
				&kind,
				binders_type.vertices(binders),
				paint_binders_type_is_dynamic(binders_type, binders),
			)
			return
		}
	case Kind_Repaint:
		if layer_id == kind.layer_id && !kind.failed {
			repaint_rows(&kind, binders, binders_type)
		}
		return
	}
	upload_paint(self, layer_id, binders, binders_type)
}

// Prepares the rows of `binders` for `kind.paint`.
@(private = "file")
repaint_rows :: proc(kind: ^Kind_Repaint, binders: ^$P, binders_type: ^Paint_Binders_Type(P, $V)) {
	Replacement :: struct {
		binders: ^P, // Borrowed: valid until the repaint ends.
		next:    P, // Owned.
		type:    ^Paint_Binders_Type(P, V), // Borrowed: the table lives as long as the process.
	}
	next: P
	ok: bool
	if binders_type.repaint != nil && kind.paint.id == typeid_of(V) {
		next, ok = binders_type.repaint(binders, (^V)(kind.paint.data), kind.tile)
	}
	if !ok {
		kind.failed = true
		return
	}
	append(
		&kind.rows,
		support.task_make(
			Replacement{binders, next, binders_type},
			proc(replacement: ^Replacement, geometry: ^Bucket_Geometry) {
				bucket_geometry_release_paint(geometry, replacement.type.vertices(replacement.binders))
				replacement.type.replace_rows(replacement.binders, replacement.next)
				replacement.type = nil
			},
			proc(replacement: ^Replacement) {
				if replacement.type != nil {
					replacement.type.destroy(&replacement.next)
				}
			},
			context.temp_allocator,
		),
	)
}

// Names `binders`, the layer `layer_id`'s, as `upload_binders` names each
// layer's, for a bucket that keeps a layer's binders its own way.
upload_paint :: proc(self: ^Upload, layer_id: string, binders: ^$P, binders_type: ^Paint_Binders_Type(P, $V)) {
	switch &kind in self.kind {
	case Geometry_Upload:
		if binders_type.visit_vertices != nil {
			binders_type.visit_vertices(binders, {
				call = proc(env: rawptr, vertices: ^Interleaved_Vertex_Buffer, dynamic_: bool) {
					geometry_upload_move_paint((^Geometry_Upload)(env), vertices, dynamic_)
				},
				env = &kind,
			})
		} else {
			geometry_upload_move_paint(
				&kind,
				binders_type.vertices(binders),
				paint_binders_type_is_dynamic(binders_type, binders),
			)
		}
	case Kind_Step:
		if layer_id == kind.layer_id && kind.paint.id == typeid_of(V) && binders_type.step != nil {
			kind.step = max(kind.step, binders_type.step(binders, (^V)(kind.paint.data)))
		}
	case Kind_Repaint:
	case Kind_Feature_State:
		if layer_id == kind.layer_id && binders_type.depends_on_feature_state(binders) {
			binders_type.feature_state(binders, kind.states, kind.layer)
			kind.rewrote = true
		}
	}
}

// A bucket with what the engine keeps of it: its identity, which tells
// apart what the tile's layers made of it, and whether its data is in its
// tile's stores as it is. A copy keeps the identity: its draws are the
// same. The worker codec writes the bucket alone, so a bucket read from a
// worker is new to the side that reads it.
//
// The implementation of the `Erased_Bucket` embedded in it. Free it with
// `bucket_stored_destroy`.
@(private)
Bucket_Stored :: struct($B: typeid) {
	erased_bucket: Erased_Bucket,
	type:          ^Bucket_Type(B), // Borrowed: the bucket type's table.
	bucket:        B, // Owned.
	id:            Simple_Identity,
	uploaded:      bool,
	allocator:     runtime.Allocator, // the box's, where the value is boxed
}

// A copy of the bucket, through its type, that keeps the identity. Returns
// memory from `allocator`; free it with `bucket_stored_destroy`.
@(private, require_results)
bucket_stored_clone :: proc(self: ^Bucket_Stored($B), allocator := context.allocator) -> Bucket_Stored(B) {
	context.allocator = allocator // the table's `clone`'s
	return {
		erased_bucket = self.erased_bucket,
		type = self.type,
		bucket = self.type.clone(&self.bucket),
		id = self.id,
		uploaded = self.uploaded,
		allocator = allocator,
	}
}

// One boxed with `erase` is freed with `erased_bucket_destroy` instead.
@(private)
bucket_stored_destroy :: proc(self: ^Bucket_Stored($B)) {
	allocator := self.allocator if self.allocator.procedure != nil else context.allocator
	if self.type != nil && self.type.destroy != nil {
		support.destroy_with(&self.bucket, self.type.destroy, allocator)
	}
	self^ = {}
}

// `bucket` as the stored bucket of a `B`, or false for one of another type.
// Borrowed: valid while `bucket` lives.
@(private, require_results)
as_bucket_stored :: proc($B: typeid, bucket: ^Erased_Bucket) -> (stored: ^Bucket_Stored(B), ok: bool) {
	if bucket == nil || bucket.vtable != bucket_stored_vtable(B) {
		return nil, false
	}
	return container_of(bucket, Bucket_Stored(B), "erased_bucket"), true
}

// Takes ownership of `bucket`, whose memory is its own. `allocator` is what
// the value is boxed from, if it is (`erase`).
@(private, require_results)
bucket_stored_make :: proc(
	bucket: $B,
	bucket_type: ^Bucket_Type(B),
	allocator := context.allocator,
) -> Bucket_Stored(B) {
	return {
		erased_bucket = {vtable = bucket_stored_vtable(B)},
		type = bucket_type,
		bucket = bucket,
		id = simple_identity_make(),
		allocator = allocator,
	}
}

// Wraps a typed bucket into a boxed `Erased_Bucket` with a fresh
// `Simple_Identity`. Takes ownership of `bucket`. Returns memory from
// `allocator`; free it with `erased_bucket_destroy`.
@(require_results)
erase :: proc(bucket: $B, bucket_type: ^Bucket_Type(B), allocator := context.allocator) -> ^Erased_Bucket {
	stored := new_clone(bucket_stored_make(bucket, bucket_type, allocator), allocator)
	return &stored.erased_bucket
}

// The dynamic layer bucket that `bucket` is, or nil if it isn't one.
// Borrowed: valid while `bucket` lives.
@(private)
dynamic_bucket :: proc(bucket: ^Erased_Bucket) -> ^Dynamic_Bucket {
	return erased_bucket_downcast_ref(Dynamic_Bucket, bucket)
}

// What the engine does with a bucket, whatever its type.
//
// An interface, boxed with its implementation: free it with
// `erased_bucket_destroy`. Its `vtable` tells the bucket's type
// (`erased_bucket_downcast_ref`). Crosses threads.
Erased_Bucket :: struct {
	vtable: ^Erased_Bucket_VTable,
}

when FEATURE_BENCH {
	@(private = "file")
	Erased_Bucket_Clone_Bucket :: proc(self: ^Erased_Bucket, allocator: runtime.Allocator) -> ^Erased_Bucket
} else {
	@(private = "file")
	Erased_Bucket_Clone_Bucket :: struct {}
}

Erased_Bucket_VTable :: struct {
	id:                proc(self: ^Erased_Bucket) -> Simple_Identity,
	needs_upload:      proc(self: ^Erased_Bucket) -> bool,
	upload:            proc(self: ^Erased_Bucket, geometry: ^Bucket_Geometry, context_: ^Draw_Context),
	set_feature_state: proc(
		self: ^Erased_Bucket,
		states: ^Feature_States,
		layer: ^Tile_Layer,
		layer_id: string,
	) -> bool,
	step:              proc(self: ^Erased_Bucket, layer_id: string, paint: any) -> Paint_Step,
	repaint:           proc(
		self: ^Erased_Bucket,
		layer_id: string,
		paint: any,
		tile: ^Repaint_Tile,
		geometry: ^Bucket_Geometry,
	) -> bool,
	height_range:      proc(self: ^Erased_Bucket) -> Maybe(mln_style.Range(f32)),
	max_elevation:     proc(self: ^Erased_Bucket) -> f32,
	min_elevation:     proc(self: ^Erased_Bucket, layer_id: string) -> f32,
	clone_bucket:      Erased_Bucket_Clone_Bucket, // feature: bench
	write_wire:        proc(self: ^Erased_Bucket, w: ^mln_wire.Writer),
	// Destroys the bucket and frees its box.
	destroy:           proc(self: ^Erased_Bucket),
}

// Destroys the bucket and frees its box. Nil is allowed.
erased_bucket_destroy :: proc(self: ^Erased_Bucket) {
	if self == nil {
		return
	}
	self.vtable.destroy(self)
}

// The bucket's identity.
erased_bucket_id :: proc(self: ^Erased_Bucket) -> Simple_Identity {
	return self.vtable.id(self)
}

// Whether the bucket has data its tile's stores don't have yet.
erased_bucket_needs_upload :: proc(self: ^Erased_Bucket) -> bool {
	return self.vtable.needs_upload(self)
}

// Moves the bucket's data into `geometry`'s stores in `context_`.
erased_bucket_upload :: proc(self: ^Erased_Bucket, geometry: ^Bucket_Geometry, context_: ^Draw_Context) {
	self.vtable.upload(self, geometry, context_)
}

// Rewrites the values of the layer `layer_id` that read feature state
// for `states`, the states of `layer`'s features. Returns whether the
// bucket has any.
erased_bucket_set_feature_state :: proc(
	self: ^Erased_Bucket,
	states: ^Feature_States,
	layer: ^Tile_Layer,
	layer_id: string,
) -> bool {
	return self.vtable.set_feature_state(self, states, layer, layer_id)
}

// Advances the transitions of the layer `layer_id` that use the current rows to
// `paint`, the layer's evaluated paint set.
@(private, require_results)
erased_bucket_step :: proc(self: ^Erased_Bucket, layer_id: string, paint: any) -> Paint_Step {
	return self.vtable.step(self, layer_id, paint)
}

// Rebuilds the paint of the layer `layer_id` from its indexed features for
// `paint`, the layer's evaluated paint set. False, without a change, where the
// tile needs a layout for that.
@(private, require_results)
erased_bucket_repaint :: proc(
	self: ^Erased_Bucket,
	layer_id: string,
	paint: any,
	tile: ^Repaint_Tile,
	geometry: ^Bucket_Geometry,
) -> bool {
	return self.vtable.repaint(self, layer_id, paint, tile, geometry)
}

// `height_range` of the bucket's type.
@(private, require_results)
erased_bucket_height_range :: proc(self: ^Erased_Bucket) -> Maybe(mln_style.Range(f32)) {
	return self.vtable.height_range(self)
}

// `max_elevation` of the bucket's type.
erased_bucket_max_elevation :: proc(self: ^Erased_Bucket) -> f32 {
	return self.vtable.max_elevation(self)
}

// `min_elevation` of the bucket's type.
erased_bucket_min_elevation :: proc(self: ^Erased_Bucket, layer_id: string) -> f32 {
	return self.vtable.min_elevation(self, layer_id)
}

when FEATURE_BENCH {
	// Clones the bucket for benchmark fixture replay. Returns memory from
	// `allocator`; free it with `erased_bucket_destroy`.
	erased_bucket_clone_bucket :: proc(self: ^Erased_Bucket, allocator := context.allocator) -> ^Erased_Bucket {
		return self.vtable.clone_bucket(self, allocator)
	}
}

// Writes the bucket for its layer type's `read_bucket`.
erased_bucket_write_wire :: proc(self: ^Erased_Bucket, w: ^mln_wire.Writer) {
	self.vtable.write_wire(self, w)
}

// The `Erased_Bucket` vtable of `Bucket_Stored(B)`, one per `B`. Its address
// tells `B` apart from other bucket types.
@(private = "file")
bucket_stored_vtable :: proc($B: typeid) -> ^Erased_Bucket_VTable {
	when FEATURE_BENCH {
		clone_bucket :: proc(self: ^Erased_Bucket, allocator: runtime.Allocator) -> ^Erased_Bucket {
			return bucket_stored_clone_bucket(container_of(self, Bucket_Stored(B), "erased_bucket"), allocator)
		}
	} else {
		clone_bucket :: Erased_Bucket_Clone_Bucket{}
	}
	@(static, rodata)
	vtable := Erased_Bucket_VTable {
		id = proc(self: ^Erased_Bucket) -> Simple_Identity {
			return container_of(self, Bucket_Stored(B), "erased_bucket").id
		},
		needs_upload = proc(self: ^Erased_Bucket) -> bool {
			self := container_of(self, Bucket_Stored(B), "erased_bucket")
			return !self.uploaded
		},
		upload = proc(self: ^Erased_Bucket, geometry: ^Bucket_Geometry, context_: ^Draw_Context) {
			self := container_of(self, Bucket_Stored(B), "erased_bucket")
			upload := Upload {
				kind = Geometry_Upload{geometry = geometry, context_ = context_},
			}
			self.type.upload(&self.bucket, &upload)
			self.uploaded = true
		},
		set_feature_state = proc(
			self: ^Erased_Bucket,
			states: ^Feature_States,
			layer: ^Tile_Layer,
			layer_id: string,
		) -> bool {
			self := container_of(self, Bucket_Stored(B), "erased_bucket")
			upload := Upload {
				kind = Kind_Feature_State{states = states, layer = layer, layer_id = layer_id},
			}
			self.type.upload(&self.bucket, &upload)
			state, ok := upload.kind.(Kind_Feature_State)
			return ok && state.rewrote
		},
		step = proc(self: ^Erased_Bucket, layer_id: string, paint: any) -> Paint_Step {
			self := container_of(self, Bucket_Stored(B), "erased_bucket")
			upload := Upload {
				kind = Kind_Step{layer_id = layer_id, paint = paint},
			}
			self.type.upload(&self.bucket, &upload)
			step, ok := upload.kind.(Kind_Step)
			return step.step if ok else .Unchanged
		},
		repaint = proc(
			self: ^Erased_Bucket,
			layer_id: string,
			paint: any,
			tile: ^Repaint_Tile,
			geometry: ^Bucket_Geometry,
		) -> bool {
			self := container_of(self, Bucket_Stored(B), "erased_bucket")
			context.allocator = self.allocator // the binders' tables'
			upload := Upload {
				kind = Kind_Repaint {
					layer_id = layer_id,
					paint = paint,
					tile = tile,
					rows = make([dynamic]support.Task(^Bucket_Geometry), context.temp_allocator),
				},
			}
			self.type.upload(&self.bucket, &upload)
			repaint, ok := &upload.kind.(Kind_Repaint)
			if !ok {
				return false
			}
			if repaint.failed {
				for &rows in repaint.rows {
					support.task_discard(&rows)
				}
				return false
			}
			if len(repaint.rows) == 0 {
				return false
			}
			for &rows in repaint.rows {
				support.task_run(&rows, geometry)
			}
			self.id = simple_identity_make()
			self.uploaded = false
			return true
		},
		height_range = proc(self: ^Erased_Bucket) -> Maybe(mln_style.Range(f32)) {
			self := container_of(self, Bucket_Stored(B), "erased_bucket")
			return self.type.height_range(&self.bucket) if self.type.height_range != nil else nil
		},
		max_elevation = proc(self: ^Erased_Bucket) -> f32 {
			self := container_of(self, Bucket_Stored(B), "erased_bucket")
			return self.type.max_elevation(&self.bucket) if self.type.max_elevation != nil else 0.0
		},
		min_elevation = proc(self: ^Erased_Bucket, layer_id: string) -> f32 {
			self := container_of(self, Bucket_Stored(B), "erased_bucket")
			return self.type.min_elevation(&self.bucket, layer_id) if self.type.min_elevation != nil else 0.0
		},
		clone_bucket = clone_bucket,
		write_wire = proc(self: ^Erased_Bucket, w: ^mln_wire.Writer) {
			self := container_of(self, Bucket_Stored(B), "erased_bucket")
			self.type.write(&self.bucket, w)
		},
		destroy = proc(self: ^Erased_Bucket) {
			stored := container_of(self, Bucket_Stored(B), "erased_bucket")
			allocator := stored.allocator
			bucket_stored_destroy(stored)
			free(stored, allocator)
		},
	}
	return &vtable
}

when FEATURE_BENCH {
	@(private = "file")
	bucket_stored_clone_bucket :: proc(self: ^Bucket_Stored($B), allocator: runtime.Allocator) -> ^Erased_Bucket {
		stored := new_clone(bucket_stored_clone(self, allocator), allocator)
		return &stored.erased_bucket
	}
}

// The bucket as a `B`; nil for one of another type. Borrowed: valid while
// `self` lives.
@(private)
erased_bucket_downcast_ref :: proc($B: typeid, self: ^Erased_Bucket) -> ^B {
	stored, ok := as_bucket_stored(B, self)
	return &stored.bucket if ok else nil
}
