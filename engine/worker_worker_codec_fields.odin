package mln_engine

import "core:fmt"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// How the members of the tile workers' messages that the derive can't write
// cross (worker_worker_codec.odin): values behind a vtable, as the types they
// can be, and the values that cross once per worker instance, then by key
// (mln_wire's shared.odin).

// The kind of layers' evaluated values: their type's name, then the values,
// which the reading side reads as the type that the registry in its context has
// by the name. The marker of `shared_evaluated_layer_type`.
@(private)
Shared_Evaluated_Layer :: struct {}

@(private, rodata)
shared_evaluated_layer_type := mln_wire.Kind_Type(Shared_Evaluated_Layer, Erased_Evaluated_Layer) {
	write = shared_evaluated_layer_write,
	read  = shared_evaluated_layer_read,
}

@(private = "file")
shared_evaluated_layer_write :: proc(layer: ^Erased_Evaluated_Layer, w: ^mln_wire.Writer) {
	mln_wire.write_str(w, mln_style.erased_layer_style_type_name(erased_evaluated_layer_style(layer)))
	erased_evaluated_layer_write(layer, w)
}

// A strong reference to the values read, whose layer type the `Registry` in the
// reader's context resolves.
@(private = "file")
shared_evaluated_layer_read :: proc(r: ^mln_wire.Reader) -> (value: ^Erased_Evaluated_Layer, ok: bool) {
	name := mln_wire.read_str(r) or_return
	registry, found := mln_wire.context_part(r.context_, Registry)
	if !found {
		mln_wire.reader_fail(r, "a layer without a registry to resolve its type against")
		return nil, false
	}
	layer_type := registry_layer_type(registry, name)
	if layer_type == nil {
		mln_wire.reader_fail(r, "unknown layer type")
		return nil, false
	}
	defer erased_layer_type_release(layer_type)
	return erased_layer_type_read_evaluated(layer_type, r)
}

// The kind of a source's style: its version, its layers each by key, its global
// state and font faces, and the map's world, by the name of its projection. The
// marker of `shared_source_style_type`.
@(private)
Shared_Source_Style :: struct {}

@(private, rodata)
shared_source_style_type := mln_wire.Kind_Type(Shared_Source_Style, Source_Style) {
	write = shared_source_style_write,
	read  = shared_source_style_read,
}

@(private = "file")
shared_source_style_write :: proc(style: ^Source_Style, w: ^mln_wire.Writer) {
	mln_wire.u64_write(&style.version, w)
	mln_wire.write_varint(w, u64(len(style.layers)))
	for layer in style.layers {
		mln_wire.write(&shared_evaluated_layer_type, layer, w)
	}
	source_transforms_write(style.transforms, w)
	if style.global_state != nil {
		mln_wire.writer_push(w, 1)
		mln_style.sorted_map_write(&style.global_state.global_state_map, w)
	} else {
		mln_wire.writer_push(w, 0)
	}
	if style.font_faces != nil {
		mln_wire.writer_push(w, 1)
		mln_wire.write_varint(w, u64(len(style.font_faces.font_faces)))
		for &face in style.font_faces.font_faces {
			font_face_write(&face, w)
		}
	} else {
		mln_wire.writer_push(w, 0)
	}
	mln_wire.string_write(&style.glyph_url, w)
	mln_style.world_mapping_write(&style.world, w)
}

// A strong reference to a new style, from `context.allocator`.
@(private = "file")
shared_source_style_read :: proc(r: ^mln_wire.Reader) -> (value: ^Source_Style, ok: bool) {
	// A new strong reference, or nil.
	global_state_read :: proc(r: ^mln_wire.Reader) -> (value: ^mln_style.Shared_Global_State_Map, ok: bool) {
		switch mln_wire.reader_byte(r) or_return {
		case 0:
			return nil, true
		case 1:
			global_state := mln_style.sorted_map_read(mln_style.Global_State_Map, r) or_return
			// The wire's map frees nothing; the state owns what is in it.
			global_state.destroy_k = mln_style.value_object_destroy_key
			global_state.destroy_v = mln_style.value_object_destroy_value
			shared := mln_style.Shared_Global_State_Map {
				global_state_map = global_state,
			}
			return support.arc_create(shared, mln_style.shared_global_state_map_destroy), true
		case:
			mln_wire.reader_fail(r, "invalid option")
		}
		return nil, false
	}
	// A new strong reference, or nil.
	style_font_faces_read :: proc(r: ^mln_wire.Reader) -> (value: ^Shared_Font_Faces, ok: bool) {
		switch mln_wire.reader_byte(r) or_return {
		case 0:
			return nil, true
		case 1:
			len_ := mln_wire.reader_length_of(r, Font_Face) or_return
			faces := make(Font_Faces, 0, len_)
			defer if !ok {
				font_faces_destroy(&faces)
			}
			for _ in 0 ..< len_ {
				append(&faces, font_face_read(Font_Face, r) or_return)
			}
			return shared_font_faces_create(faces), true
		case:
			mln_wire.reader_fail(r, "invalid option")
		}
		return nil, false
	}

	style := Source_Style {
		contents_allocator = context.allocator,
	}
	defer if !ok {
		source_style_destroy(&style)
	}
	style.version = mln_wire.u64_read(u64, r) or_return
	len_ := mln_wire.reader_length(r) or_return
	style.layers = make([dynamic]^Erased_Evaluated_Layer, 0, len_)
	for _ in 0 ..< len_ {
		append(&style.layers, mln_wire.read(&shared_evaluated_layer_type, r) or_return)
	}
	transforms := source_transforms_read(Source_Transforms, r) or_return
	style.transforms = support.arc_create(transforms, source_transforms_destroy)
	style.global_state = global_state_read(r) or_return
	style.font_faces = style_font_faces_read(r) or_return
	style.glyph_url = mln_wire.string_read(string, r) or_return
	style.world = mln_style.world_mapping_read(mln_style.World_Mapping, r) or_return
	return support.arc_create(style, source_style_destroy), true
}

// The kind of the sets of images that exist. The marker of
// `shared_available_images_type`.
@(private)
Shared_Available_Images :: struct {}

@(private, rodata)
shared_available_images_type := mln_wire.Kind_Type(Shared_Available_Images, mln_style.Shared_Sorted_Set(string)) {
	write = shared_available_images_write,
	read  = shared_available_images_read,
}

@(private = "file")
shared_available_images_write :: proc(images: ^mln_style.Shared_Sorted_Set(string), w: ^mln_wire.Writer) {
	mln_style.sorted_set_write(&images.sorted_set, w)
}

// A strong reference to a new set, from `context.allocator`.
@(private = "file")
shared_available_images_read :: proc(r: ^mln_wire.Reader) -> (value: ^mln_style.Shared_Sorted_Set(string), ok: bool) {
	images := mln_style.Shared_Sorted_Set(string) {
		sorted_set = mln_style.sorted_set_read(mln_style.Sorted_Set(string), r) or_return,
	}
	// The wire's set frees nothing; this one owns its ids.
	images.sorted_set.destroy_t = mln_style.value_object_destroy_key
	return support.arc_create(images, mln_style.shared_sorted_set_destroy), true
}

// The kind of the compact layout data produced by `Job_Resource`, sent once per
// worker instance and shared across every tile layout that names the resource.
// The marker of `shared_layout_resource_type`.
@(private)
Shared_Layout_Resource :: struct {}

@(private, rodata)
shared_layout_resource_type := mln_wire.Kind_Type(Shared_Layout_Resource, Layout_Resource) {
	write = shared_layout_resource_write,
	read  = shared_layout_resource_read,
}

@(private = "file")
shared_layout_resource_write :: proc(resource: ^Layout_Resource, w: ^mln_wire.Writer) {
	layout_resource_write(resource, w)
}

// A strong reference to a new resource, from `context.allocator`.
@(private = "file")
shared_layout_resource_read :: proc(r: ^mln_wire.Reader) -> (value: ^Layout_Resource, ok: bool) {
	resource := layout_resource_read(Layout_Resource, r) or_return
	return support.arc_create(resource, layout_resource_destroy), true
}

// One side's tables of the values that cross once per worker instance,
// one per kind. Free it with `tables_destroy`. It may move, but not while a
// message is written or read in it (`frame_parts`).
@(private)
Tables :: struct {
	source_styles:    mln_wire.Table(Shared_Source_Style, Source_Style), // Owned.
	available_images: mln_wire.Table(Shared_Available_Images, mln_style.Shared_Sorted_Set(string)), // Owned.
	layers:           mln_wire.Table(mln_style.Shared_Layer, mln_style.Erased_Layer_Style), // Owned.
	evaluated_layers: mln_wire.Table(Shared_Evaluated_Layer, Erased_Evaluated_Layer), // Owned.
	expressions:      mln_wire.Table(mln_style.Shared_Expression, mln_style.Shared_Expr), // Owned.
	layer_resources:  mln_wire.Table(Shared_Layout_Resource, Layout_Resource), // Owned.
	ancestors:        mln_wire.Table(Shared_Ancestor, Ancestor), // Owned.
}

// Returns memory from `allocator`; free it with `tables_destroy`.
@(private, require_results)
tables_make :: proc(role: mln_wire.Role, allocator := context.allocator) -> Tables {
	return {
		source_styles = mln_wire.table_make(Shared_Source_Style, Source_Style, role, allocator),
		available_images = mln_wire.table_make(
			Shared_Available_Images,
			mln_style.Shared_Sorted_Set(string),
			role,
			allocator,
		),
		layers = mln_wire.table_make(mln_style.Shared_Layer, mln_style.Erased_Layer_Style, role, allocator),
		evaluated_layers = mln_wire.table_make(Shared_Evaluated_Layer, Erased_Evaluated_Layer, role, allocator),
		expressions = mln_wire.table_make(mln_style.Shared_Expression, mln_style.Shared_Expr, role, allocator),
		layer_resources = mln_wire.table_make(Shared_Layout_Resource, Layout_Resource, role, allocator),
		ancestors = mln_wire.table_make(Shared_Ancestor, Ancestor, role, allocator),
	}
}

@(private)
tables_destroy :: proc(self: ^Tables) {
	mln_wire.table_destroy(&self.source_styles)
	mln_wire.table_destroy(&self.available_images)
	mln_wire.table_destroy(&self.layers)
	mln_wire.table_destroy(&self.evaluated_layers)
	mln_wire.table_destroy(&self.expressions)
	mln_wire.table_destroy(&self.layer_resources)
	mln_wire.table_destroy(&self.ancestors)
	self^ = {}
}

// The tables, in the order the lists of keys to forget are in. Borrowed: valid
// while `self` stays where it is.
@(private = "file")
tables_all :: proc(self: ^Tables) -> [7]^mln_wire.Erased_Table {
	return {
		&self.source_styles.erased_table,
		&self.available_images.erased_table,
		&self.layers.erased_table,
		&self.evaluated_layers.erased_table,
		&self.expressions.erased_table,
		&self.layer_resources.erased_table,
		&self.ancestors.erased_table,
	}
}

// Keeps the keys given while writing a message if it was `sent`, and
// takes them back otherwise, so that a message that wasn't sent
// defines nothing.
@(private)
tables_settle :: proc(self: ^Tables, sent: bool) {
	for table in tables_all(self) {
		if sent {
			mln_wire.erased_table_commit(table)
		} else {
			mln_wire.erased_table_rollback(table)
		}
	}
}

// The keys of the values that died on this side, by table, for the
// other side to forget. Returns memory from `allocator`, each list included.
@(private, require_results)
tables_forget_dead :: proc(self: ^Tables, allocator := context.allocator) -> [][]u64 {
	tables := tables_all(self)
	dead := make([][]u64, len(tables), allocator)
	for table, i in tables {
		dead[i] = mln_wire.erased_table_forget_dead(table, allocator)
	}
	return dead
}

// Releases the copies of the values the other side lists as dead
// (`tables_forget_dead`).
@(private)
tables_forget :: proc(self: ^Tables, dead: [][]u64) {
	for table, i in tables_all(self) {
		if i >= len(dead) {
			break
		}
		mln_wire.erased_table_forget(table, dead[i])
	}
}

// The parts of the context that a frame is written or read in: its payloads,
// this side's tables and, to read, the registry that names resolve against.
// `payloads` and `registry` may be nil. Borrowed: they must stay where they are
// while the frame is written or read.
@(private, require_results)
frame_parts :: proc(payloads: ^mln_wire.Payloads, tables: ^Tables, registry: ^Registry) -> (parts: [11]any) {
	if payloads != nil {
		parts[0] = payloads^
	}
	parts[1] = tables.source_styles
	parts[2] = tables.available_images
	parts[3] = tables.layers
	parts[4] = tables.evaluated_layers
	parts[5] = tables.expressions
	parts[6] = tables.layer_resources
	parts[7] = tables.ancestors
	if registry != nil {
		resolvers := registry_parts(registry)
		copy(parts[8:], resolvers[:])
	}
	return parts
}

// A bucket and the ids of the layers that render it with the properties
// they were laid out with.
@(private = "file")
Rendered_Bucket :: struct {
	bucket: ^Erased_Bucket, // Borrowed: valid while the `Layout_Result` is unchanged.
	layers: [dynamic]Rendered_Layer, // Owned.
}

// A layer of a `Rendered_Bucket`: its id, and its properties.
@(private = "file")
Rendered_Layer :: struct {
	id:    string, // Borrowed: valid while the `Layout_Result` is unchanged.
	layer: ^Erased_Evaluated_Layer, // Borrowed: valid while the `Layout_Result` is unchanged.
}

// Each bucket with the layers that render it, in layer id order. Returns memory
// from `allocator`, each bucket's list included.
@(private = "file")
layout_result_buckets :: proc(self: ^Layout_Result, allocator := context.temp_allocator) -> []Rendered_Bucket {
	Laid :: struct {
		id:           string, // Borrowed from the layout's buckets.
		bucket_index: int,
		layer:        ^Erased_Evaluated_Layer, // Borrowed from the layout's buckets.
	}
	laid := &self.layer_render_data
	// Where each of the layout's buckets is among `buckets`.
	positions := make([]Maybe(int), len(laid.buckets), context.temp_allocator)
	buckets := make([dynamic]Rendered_Bucket, allocator)
	layers := make([dynamic]Laid, context.temp_allocator)
	for entry in laid.laid {
		append(&layers, Laid{entry.id, entry.bucket, entry.layer})
	}
	mln_style.sort_by_key(layers[:], proc(item: ^Laid) -> string {
		return item.id
	})
	for item in layers {
		bucket := layout_buckets_bucket(laid, item.bucket_index)
		if bucket == nil {
			continue
		}
		position, known := positions[item.bucket_index].?
		if !known {
			append(&buckets, Rendered_Bucket{bucket = bucket, layers = make([dynamic]Rendered_Layer, allocator)})
			position = len(buckets) - 1
			positions[item.bucket_index] = position
		}
		append(&buckets[position].layers, Rendered_Layer{item.id, item.layer})
	}
	return buckets[:]
}

@(private = "file")
layout_result_write_buckets :: proc(self: ^Layout_Result, w: ^mln_wire.Writer) {
	buckets := layout_result_buckets(self)
	mln_wire.write_varint(w, u64(len(buckets)))
	for bucket in buckets {
		mln_wire.write_varint(w, u64(len(bucket.layers)))
		for layer in bucket.layers {
			mln_wire.write_str(w, layer.id)
			// The layers that render a bucket cross back by key: the map
			// side gets the properties it sent.
			mln_wire.write(&shared_evaluated_layer_type, layer.layer, w)
		}
		// The reader reads the bucket as its layers' type's.
		erased_bucket_write_wire(bucket.bucket, w)
	}
}

when ODIN_TEST {
	// The encoding of a layout's buckets with the layers that render them, as
	// `layout_result_write` writes them without the tables in the context. Returns
	// memory from `allocator`.
	@(private, require_results)
	encode_buckets :: proc(result: ^Layout_Result, allocator := context.allocator) -> []u8 {
		w := mln_wire.writer_make(allocator)
		layout_result_write_buckets(result, &w)
		bytes_, err := mln_wire.writer_finish(w)
		fmt.assertf(err == nil, "the buckets can't be encoded: %v", err)
		return bytes_[:]
	}
}

// A `Layout_Result` crosses as each bucket once, after the layers that
// render it (the layers of a layout group share their bucket, and their type is
// the bucket's), and the feature index without its data.
// impl(Wire)
@(private)
layout_result_write :: proc(self: ^Layout_Result, w: ^mln_wire.Writer) {
	layout_result_write_buckets(self, w)
	query_feature_index_write(self.feature_index, w)
}

// impl(Wire)
@(private)
layout_result_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Layout_Result {
	layer_render_data := layout_buckets_with_capacity(0)
	defer if !ok {
		layout_buckets_destroy(&layer_render_data)
	}
	buckets := mln_wire.reader_length(r) or_return
	for _ in 0 ..< buckets {
		len_ := mln_wire.reader_length(r) or_return
		// `layout_buckets_add` copies the ids and retains the values.
		layers := make([dynamic]Layout_Buckets_Add_Layer, 0, len_)
		defer {
			for layer in layers {
				erased_evaluated_layer_release(layer.layer)
			}
			delete(layers)
		}
		for _ in 0 ..< len_ {
			id := mln_wire.read_str(r) or_return
			layer := mln_wire.read(&shared_evaluated_layer_type, r) or_return
			append(&layers, Layout_Buckets_Add_Layer{id, layer})
		}
		if len(layers) == 0 {
			mln_wire.reader_fail(r, "a bucket that no layer renders")
			return
		}
		leader := erased_evaluated_layer_entry(layers[0].layer)
		bucket := leader.vtable.read_bucket(leader, r) or_return
		layout_buckets_add(&layer_render_data, bucket, layers[:])
	}
	feature_index := query_feature_index_read(Query_Feature_Index, r) or_return
	index := support.arc_create(feature_index, query_feature_index_destroy)
	return {layer_render_data = layer_render_data, feature_index = index}, true
}
