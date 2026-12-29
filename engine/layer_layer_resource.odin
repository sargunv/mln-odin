package mln_engine

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// Files that a dynamic layer type loads and decodes on tile workers.
//
// A tile's bucket names the files its features draw with
// (`Draw_Resource_Ref`), and once the tile is on the render thread it holds a
// `Layer_Resource` for each: one decoded value per layer type, plugin-defined
// `kind`, and URL, which every tile that names the file shares.
//
// The tile store fetches each URL once through the map's `File_Source` and
// decodes it once on `Tile_Workers`, which run on worker threads natively and
// on Web Workers in the browser. A decoder produces wire-native output
// (`Decoded_Resource`): optional small layout bytes, transferable byte buffers,
// and host-decoded RGBA8 images (using `createImageBitmap` on Web Workers in
// the browser).
//
// A resource lives while a tile (or layer) holds it, so its decoded value
// drops with the last holder.

// Whether `url` names a local file or bundled asset.
@(private)
reads_local_files :: proc(url: string) -> bool {
	for scheme in ([?]string{ASSET_PROTOCOL, FILE_PROTOCOL, MBTILES_PROTOCOL, PMTILES_PROTOCOL}) {
		if len(url) >= len(scheme) && support.eq_ignore_ascii_case(url[:len(scheme)], scheme) {
			return true
		}
	}
	return false
}

// One transferable binary buffer produced by a resource decoder.
//
// Free it with `decoded_buffer_destroy`.
// derive(Wire)
Decoded_Buffer :: struct {
	bytes: [dynamic]u8 `wire:"with=mln_wire.bytes"`, // Owned.
}

// Returns memory from `allocator`; free it with `decoded_buffer_destroy`.
@(require_results)
decoded_buffer_clone :: proc(self: ^Decoded_Buffer, allocator := context.allocator) -> Decoded_Buffer {
	return {bytes = slice.clone_to_dynamic(self.bytes[:], allocator)}
}

decoded_buffer_destroy :: proc(self: ^Decoded_Buffer) {
	delete(self.bytes)
	self^ = {}
}

@(require_results)
decoded_buffer_equal :: proc(a, b: ^Decoded_Buffer) -> bool {
	return slice.equal(a.bytes[:], b.bytes[:])
}

// One host-decoded RGBA8 image produced by a resource decoder.
//
// Free it with `decoded_image_destroy`.
// derive(Wire)
Decoded_Image :: struct {
	width:         u32,
	height:        u32,
	// `true` for premultiplied alpha, `false` for straight alpha.
	premultiplied: bool,
	pixels:        [dynamic]u8 `wire:"with=mln_wire.bytes"`, // Owned.
}

// Returns memory from `allocator`; free it with `decoded_image_destroy`.
@(require_results)
decoded_image_clone :: proc(self: ^Decoded_Image, allocator := context.allocator) -> Decoded_Image {
	return {
		width = self.width,
		height = self.height,
		premultiplied = self.premultiplied,
		pixels = slice.clone_to_dynamic(self.pixels[:], allocator),
	}
}

decoded_image_destroy :: proc(self: ^Decoded_Image) {
	delete(self.pixels)
	self^ = {}
}

@(require_results)
decoded_image_equal :: proc(a, b: ^Decoded_Image) -> bool {
	return(
		a.width == b.width &&
		a.height == b.height &&
		a.premultiplied == b.premultiplied &&
		slice.equal(a.pixels[:], b.pixels[:]) \
	)
}

// Wire-native decoded output of a plugin resource, produced once on a worker.
//
// Share one with `support.arc_create(decoded, decoded_resource_destroy,
// allocator)`; free one held by value with `decoded_resource_destroy`. Crosses
// threads.
// derive(Wire)
Decoded_Resource :: struct {
	using arc: support.Arc `wire:"skip"`, // zero when held by value
	// Optional small layout-only bytes read by tile layouts on workers.
	layout:    [dynamic]u8 `wire:"with=mln_wire.bytes"`, // Owned.
	// Transferable draw buffers (e.g. vertex, index, or custom binary blobs).
	buffers:   [dynamic]Decoded_Buffer, // Owned.
	// Host-decoded RGBA8 images (e.g. textures decoded via `createImageBitmap` on web).
	images:    [dynamic]Decoded_Image, // Owned.
}

// A copy held by value. Returns memory from `allocator`; free it with
// `decoded_resource_destroy`.
@(require_results)
decoded_resource_clone :: proc(self: ^Decoded_Resource, allocator := context.allocator) -> Decoded_Resource {
	clone := Decoded_Resource {
		layout  = slice.clone_to_dynamic(self.layout[:], allocator),
		buffers = make([dynamic]Decoded_Buffer, 0, len(self.buffers), allocator),
		images  = make([dynamic]Decoded_Image, 0, len(self.images), allocator),
	}
	for &buffer_ in self.buffers {
		append(&clone.buffers, decoded_buffer_clone(&buffer_, allocator))
	}
	for &image in self.images {
		append(&clone.images, decoded_image_clone(&image, allocator))
	}
	return clone
}

// Leaves the zero value but for `arc`.
decoded_resource_destroy :: proc(self: ^Decoded_Resource) {
	delete(self.layout)
	support.destroy_list(&self.buffers, decoded_buffer_destroy)
	support.destroy_list(&self.images, decoded_image_destroy)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

@(require_results)
decoded_resource_equal :: proc(a, b: ^Decoded_Resource) -> bool {
	if !slice.equal(a.layout[:], b.layout[:]) || len(a.buffers) != len(b.buffers) || len(a.images) != len(b.images) {
		return false
	}
	for &buffer_, i in a.buffers {
		decoded_buffer_equal(&buffer_, &b.buffers[i]) or_return
	}
	for &image, i in a.images {
		decoded_image_equal(&image, &b.images[i]) or_return
	}
	return true
}

// One encoded image queued by a resource decoder for the host's image decoder.
//
// Free it with `pending_image_destroy`.
@(private)
Pending_Image :: struct {
	bytes:         [dynamic]u8, // Owned.
	premultiplied: bool,
}

@(private)
pending_image_destroy :: proc(self: ^Pending_Image) {
	delete(self.bytes)
	self^ = {}
}

// Builder filled by a dynamic layer handler's `decode_resource`
// (`Dynamic_Layer_Handler`) on a worker.
//
// The arrays of the zero value grow in memory from `context.allocator`. Free it
// with `resource_decode_builder_destroy`, unless
// `resource_decode_builder_into_parts` takes it.
Resource_Decode_Builder :: struct {
	layout:         [dynamic]u8, // Owned.
	buffers:        [dynamic]Decoded_Buffer, // Owned.
	pending_images: [dynamic]Pending_Image, // Owned.
}

resource_decode_builder_destroy :: proc(self: ^Resource_Decode_Builder) {
	delete(self.layout)
	support.destroy_list(&self.buffers, decoded_buffer_destroy)
	support.destroy_list(&self.pending_images, pending_image_destroy)
	self^ = {}
}

// Sets the small layout-only bytes delivered to tile layout workers. Copies
// `bytes_`.
resource_decode_builder_set_layout :: proc(self: ^Resource_Decode_Builder, bytes_: []u8) {
	clear(&self.layout)
	append(&self.layout, ..bytes_)
}

// Appends a transferable draw buffer and returns its 0-based index. Copies
// `bytes_`.
resource_decode_builder_add_buffer :: proc(self: ^Resource_Decode_Builder, bytes_: []u8) -> int {
	index := len(self.buffers)
	append(&self.buffers, Decoded_Buffer{bytes = slice.clone_to_dynamic(bytes_)})
	return index
}

// Queues an encoded PNG, JPEG, or WebP image for host decoding (using
// `createImageBitmap` on Web Workers in the browser) and returns its
// 0-based image index. Copies `bytes_`.
resource_decode_builder_add_encoded_image :: proc(
	self: ^Resource_Decode_Builder,
	bytes_: []u8,
	premultiplied: bool,
) -> int {
	index := len(self.pending_images)
	append(&self.pending_images, Pending_Image{bytes = slice.clone_to_dynamic(bytes_), premultiplied = premultiplied})
	return index
}

// The decoded output, without images, and the images to decode. Takes ownership
// of `self`; the caller owns both results (`decoded_resource_destroy`; each
// image's `pending_image_destroy`, then `delete`).
@(private, require_results)
resource_decode_builder_into_parts :: proc(
	self: Resource_Decode_Builder,
) -> (
	decoded: Decoded_Resource,
	pending_images: [dynamic]Pending_Image,
) {
	return {layout = self.layout, buffers = self.buffers}, self.pending_images
}

// One decoded resource of one layer type and format `kind`, shared by every
// tile (or layer) that uses it.
//
// Share one with `support.arc_create(layer_resource_make(..),
// layer_resource_destroy, allocator)`. Crosses threads.
Layer_Resource :: struct {
	using arc:          support.Arc, // zero when held by value
	layer_type:         ^Dynamic_Layer_Type, // Strong.
	kind:               u32,
	url:                string, // Owned.
	mutex:              sync.Mutex,
	state:              Resource_State, // guarded by mutex. Owned.
	// The store's revision at the resource's last change, which tells a
	// tile's draws to remake what they made of it.
	revision:           u64, // atomic
	// The latest still-image request epoch that already received this
	// resource's permanent failure event.
	reported_still:     u64, // atomic
	contents_allocator: runtime.Allocator, // `url`'s and the state's error's
}

// Compact wire-native layout data of a decoded plugin resource, shared
// across tile layouts and sent once per worker instance.
//
// Share one with `support.arc_create(resource, layout_resource_destroy,
// allocator)`; free one held by value with `layout_resource_destroy`. Crosses
// threads.
// derive(Wire)
Layout_Resource :: struct {
	using arc: support.Arc `wire:"skip"`, // zero when held by value
	id:        u64,
	bytes:     [dynamic]u8, // Owned.
}

// Leaves the zero value but for `arc`.
layout_resource_destroy :: proc(self: ^Layout_Resource) {
	delete(self.bytes)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

@(require_results)
layout_resource_equal :: proc(a, b: ^Layout_Resource) -> bool {
	return a.id == b.id && slice.equal(a.bytes[:], b.bytes[:])
}

// Identifies one layout resource dependency: a layer type name, format `kind`,
// URL, and whether tile data named a local file (which is refused). Remote
// URLs always have `refused = false` so style-authored and tile-derived
// remote references share one key and one lookup.
//
// Its strings come from one allocator, which `layout_resource_key_destroy`
// takes. `layout_resource_key_cmp` orders the keys of a `Sorted_Map` or
// `Sorted_Set`.
// derive(Wire)
Layout_Resource_Key :: struct {
	layer_type: string, // Owned.
	kind:       u32,
	url:        string, // Owned.
	refused:    bool,
}

// Returns memory from `allocator`; free it with `layout_resource_key_destroy`.
@(require_results)
layout_resource_key_clone :: proc(self: ^Layout_Resource_Key, allocator := context.allocator) -> Layout_Resource_Key {
	return {
		layer_type = strings.clone(self.layer_type, allocator),
		kind = self.kind,
		url = strings.clone(self.url, allocator),
		refused = self.refused,
	}
}

// Frees the layer type's name and the URL, which came from `allocator`.
layout_resource_key_destroy :: proc(self: ^Layout_Resource_Key, allocator := context.allocator) {
	delete(self.layer_type, allocator)
	delete(self.url, allocator)
	self^ = {}
}

@(require_results)
layout_resource_key_equal :: proc(a, b: ^Layout_Resource_Key) -> bool {
	return a.layer_type == b.layer_type && a.kind == b.kind && a.url == b.url && a.refused == b.refused
}

// By layer type, kind, URL and `refused`, in that order.
@(require_results)
layout_resource_key_cmp :: proc(a, b: Layout_Resource_Key) -> slice.Ordering {
	if order := slice.cmp(a.layer_type, b.layer_type); order != .Equal {
		return order
	}
	if order := slice.cmp(a.kind, b.kind); order != .Equal {
		return order
	}
	if order := slice.cmp(a.url, b.url); order != .Equal {
		return order
	}
	return slice.cmp(u8(a.refused), u8(b.refused))
}

layout_resource_key_hash :: proc(self: ^Layout_Resource_Key, h: ^support.Hasher) {
	support.hasher_write_string(h, self.layer_type)
	support.hasher_write_u32(h, self.kind)
	support.hasher_write_string(h, self.url)
	support.hasher_write_u8(h, u8(self.refused))
}

// Copies `layer_type` and `url`. Returns memory from `allocator`; free it with
// `layout_resource_key_destroy`.
@(require_results)
layout_resource_key_make :: proc(
	layer_type: string,
	kind: u32,
	url: string,
	origin: mln_style.Url_Origin,
	allocator := context.allocator,
) -> Layout_Resource_Key {
	refused := origin == .Tile_Data && reads_local_files(url)
	return {
		layer_type = strings.clone(layer_type, allocator),
		kind = kind,
		url = strings.clone(url, allocator),
		refused = refused,
	}
}

// The draw resource to load for this key. Its origin is
// `Url_Origin.Tile_Data` for a refused key and `Url_Origin.Style` for
// every other key, including a remote URL that came from tile data, so it
// is for loading and not for deciding trust. Returns memory from `allocator`;
// free it with `draw_resource_ref_destroy`.
@(private, require_results)
layout_resource_key_draw_resource_ref :: proc(
	self: ^Layout_Resource_Key,
	allocator := context.allocator,
) -> Draw_Resource_Ref {
	return {
		kind = self.kind,
		url = strings.clone(self.url, allocator),
		origin = .Tile_Data if self.refused else .Style,
	}
}

// Wire codec for `Resolved`'s `layer_resources` (`wire:"with=resolved_wire"`):
// sends each `^Layout_Resource` once per worker instance via
// `shared_layout_resource_type`. A value may be nil.
@(private)
resolved_wire_write :: proc(map_: ^mln_style.Sorted_Map(Layout_Resource_Key, ^Layout_Resource), w: ^mln_wire.Writer) {
	len_ := mln_style.sorted_map_len(map_)
	mln_wire.int_write(&len_, w)
	it := mln_style.sorted_map_iter(map_)
	for key, value in mln_style.sorted_map_iter_next(&it) {
		key := key
		layout_resource_key_write(&key, w)
		present := value^ != nil
		mln_wire.bool_write(&present, w)
		if present {
			mln_wire.write(&shared_layout_resource_type, value^, w)
		}
	}
}

// Reads what `resolved_wire_write` wrote, into a map from `context.allocator`,
// ordered by `layout_resource_key_cmp`, that owns its keys and a strong
// reference to each value. Free it with `mln_style.sorted_map_destroy`.
@(private)
resolved_wire_read :: proc(
	$T: typeid,
	r: ^mln_wire.Reader,
) -> (
	value: T,
	ok: bool,
) where T ==
	mln_style.Sorted_Map(Layout_Resource_Key, ^Layout_Resource) {
	len_ := mln_wire.int_read(int, r) or_return
	map_ := mln_style.sorted_map_make(
		Layout_Resource_Key,
		^Layout_Resource,
		proc(key: ^Layout_Resource_Key) {layout_resource_key_destroy(key)},
		proc(value: ^^Layout_Resource) {support.arc_release(value^)},
		layout_resource_key_cmp,
	)
	defer if !ok {
		mln_style.sorted_map_destroy(&map_)
	}
	for _ in 0 ..< len_ {
		key := layout_resource_key_read(Layout_Resource_Key, r) or_return
		item, item_ok := resolved_wire_read_value(r)
		if !item_ok {
			layout_resource_key_destroy(&key)
			return {}, false
		}
		old, _ := mln_style.sorted_map_insert(&map_, key, item)
		support.arc_release(old)
	}
	return map_, true
}

// Reads one value of `resolved_wire_write`'s: a new strong reference, or nil if
// nil was written.
@(private = "file")
resolved_wire_read_value :: proc(r: ^mln_wire.Reader) -> (value: ^Layout_Resource, ok: bool) {
	if !(mln_wire.bool_read(bool, r) or_return) {
		return nil, true
	}
	return mln_wire.read(&shared_layout_resource_type, r)
}

// Where a `Layer_Resource` stands.
//
// Free it with `resource_state_destroy`.
Resource_State :: union #no_nil {
	Resource_State_Loading,
	// Loaded and decoded. `id` names this load: a file loaded again after a
	// failure gets a new one.
	Resource_State_Loaded,
	// The file failed to load or decode. `retry` is set when loading it
	// again may work, as after a connection error.
	Resource_State_Failed,
}

Resource_State_Loading :: struct {}

Resource_State_Loaded :: struct {
	id:     u64,
	value:  ^Decoded_Resource, // Strong.
	layout: ^Layout_Resource, // Strong.
}

Resource_State_Failed :: struct {
	retry: bool,
	error: mln_style.Error, // Owned.
}

// New strong references, or a copy of the error from `allocator`. Free it with
// `resource_state_destroy`.
@(require_results)
resource_state_clone :: proc(self: ^Resource_State, allocator := context.allocator) -> Resource_State {
	switch state in self {
	case Resource_State_Loading:
		return state
	case Resource_State_Loaded:
		return Resource_State_Loaded {
			id = state.id,
			value = support.arc_clone(state.value),
			layout = support.arc_clone(state.layout),
		}
	case Resource_State_Failed:
		return Resource_State_Failed{retry = state.retry, error = mln_style.error_clone(state.error, allocator)}
	}
	return {}
}

// Releases the value and the layout, or frees the error, which came from
// `allocator`.
resource_state_destroy :: proc(self: ^Resource_State, allocator := context.allocator) {
	switch &state in self {
	case Resource_State_Loading:
	case Resource_State_Loaded:
		support.arc_release(state.value)
		support.arc_release(state.layout)
	case Resource_State_Failed:
		mln_style.error_destroy(&state.error, allocator)
	}
	self^ = Resource_State_Loading{}
}

// Writes `LayerResource { kind: <kind>, url: "<url>", .. }`.
layer_resource_debug_format :: proc(b: ^strings.Builder, self: ^Layer_Resource) {
	fmt.sbprintf(b, "LayerResource {{ kind: %d, url: ", self.kind)
	support.write_rust_debug_str(b, self.url)
	strings.write_string(b, ", .. }")
}

// A resource that is loading. Takes ownership of `layer_type`, a reference, and
// of `url`, a string from `allocator`. It holds a mutex: share it through
// `support.arc_create`, or free it with `layer_resource_destroy`.
@(private, require_results)
layer_resource_make :: proc(
	layer_type: ^Dynamic_Layer_Type,
	kind: u32,
	url: string,
	allocator := context.allocator,
) -> Layer_Resource {
	return {
		layer_type = layer_type,
		kind = kind,
		url = url,
		state = Resource_State_Loading{},
		contents_allocator = allocator,
	}
}

// Leaves the zero value but for `arc`.
layer_resource_destroy :: proc(self: ^Layer_Resource) {
	support.arc_release(self.layer_type)
	delete(self.url, self.contents_allocator)
	resource_state_destroy(&self.state, self.contents_allocator)
	arc := self.arc
	self^ = {}
	self.arc = arc
}

// A copy of the state, whose error comes from `allocator`; free it with
// `resource_state_destroy`.
@(require_results)
layer_resource_state :: proc(self: ^Layer_Resource, allocator := context.allocator) -> Resource_State {
	sync.mutex_guard(&self.mutex)
	return resource_state_clone(&self.state, allocator)
}

// The load's id and decoded value, a new strong reference, once the file has
// loaded.
@(require_results)
layer_resource_loaded :: proc(self: ^Layer_Resource) -> (id: u64, value: ^Decoded_Resource, ok: bool) {
	sync.mutex_guard(&self.mutex)
	loaded := self.state.(Resource_State_Loaded) or_return
	return loaded.id, support.arc_clone(loaded.value), true
}

// The compact layout data, a new strong reference, once the file has loaded;
// else nil.
@(require_results)
layer_resource_layout_resource :: proc(self: ^Layer_Resource) -> ^Layout_Resource {
	sync.mutex_guard(&self.mutex)
	loaded, _ := self.state.(Resource_State_Loaded)
	return support.arc_clone(loaded.layout)
}

// Whether the resource has loaded or failed.
@(require_results)
layer_resource_is_settled :: proc(self: ^Layer_Resource) -> bool {
	sync.mutex_guard(&self.mutex)
	_, loading := self.state.(Resource_State_Loading)
	return !loading
}

@(private)
layer_resource_revision :: proc(self: ^Layer_Resource) -> u64 {
	return sync.atomic_load_explicit(&self.revision, .Relaxed)
}

@(private)
layer_resource_reported_still :: proc(self: ^Layer_Resource) -> u64 {
	return sync.atomic_load_explicit(&self.reported_still, .Relaxed)
}

@(private)
layer_resource_set_reported_still :: proc(self: ^Layer_Resource, epoch: u64) {
	sync.atomic_store_explicit(&self.reported_still, epoch, .Relaxed)
}

// Takes ownership of `state`, whose error comes from the resource's
// `contents_allocator`; destroys the state it replaces after unlocking.
@(private)
layer_resource_set_state :: proc(self: ^Layer_Resource, state: Resource_State, revision: u64) {
	previous: Resource_State
	if sync.mutex_guard(&self.mutex) {
		previous = self.state
		self.state = state
	}
	resource_state_destroy(&previous, self.contents_allocator)
	sync.atomic_store_explicit(&self.revision, revision, .Relaxed)
}

// A file that a bucket's features draw with.
//
// Free it with `draw_resource_ref_destroy`, passing the URL's allocator.
// derive(Wire)
Draw_Resource_Ref :: struct {
	kind:   u32,
	url:    string, // Owned.
	// Where the URL comes from.
	origin: mln_style.Url_Origin,
}

// Returns memory from `allocator`; free it with `draw_resource_ref_destroy`.
@(require_results)
draw_resource_ref_clone :: proc(self: ^Draw_Resource_Ref, allocator := context.allocator) -> Draw_Resource_Ref {
	return {kind = self.kind, url = strings.clone(self.url, allocator), origin = self.origin}
}

// Frees the URL, which came from `allocator`.
draw_resource_ref_destroy :: proc(self: ^Draw_Resource_Ref, allocator := context.allocator) {
	delete(self.url, allocator)
	self^ = {}
}

@(require_results)
draw_resource_ref_equal :: proc(a, b: ^Draw_Resource_Ref) -> bool {
	return a.kind == b.kind && a.url == b.url && a.origin == b.origin
}

// The resources of a dynamic bucket's `draw_resources` (`Dynamic_Bucket`),
// at the same indexes, once its tile is on the render thread.
//
// Free it with `held_resources_destroy`.
Held_Resources :: distinct [dynamic]^Layer_Resource // Owned; each Strong.

// A list of new strong references. Returns memory from `allocator`; free it
// with `held_resources_destroy`.
@(require_results)
held_resources_clone :: proc(self: ^Held_Resources, allocator := context.allocator) -> Held_Resources {
	clone := make(Held_Resources, 0, len(self^), allocator)
	for resource in self^ {
		append(&clone, support.arc_clone(resource))
	}
	return clone
}

held_resources_destroy :: proc(self: ^Held_Resources) {
	for resource in self^ {
		support.arc_release(resource)
	}
	delete(self^)
	self^ = {}
}

@(require_results)
held_resources_is_empty :: proc(self: ^Held_Resources) -> bool {
	return len(self^) == 0
}

// The resource at `index` of the bucket's draw resources, or nil. Borrowed:
// valid while `self` holds it.
@(require_results)
held_resources_get :: proc(self: ^Held_Resources, index: int) -> ^Layer_Resource {
	return self^[index] if index >= 0 && index < len(self^) else nil
}

// Whether every resource has loaded or failed.
@(require_results)
held_resources_are_settled :: proc(self: ^Held_Resources) -> bool {
	for resource in self^ {
		layer_resource_is_settled(resource) or_return
	}
	return true
}

// The latest revision of any of the resources: it changes whenever one
// of them loads or fails.
@(require_results)
held_resources_revision :: proc(self: ^Held_Resources) -> u64 {
	revision: u64
	for resource in self^ {
		revision = max(revision, layer_resource_revision(resource))
	}
	return revision
}

// The paint resources held by a render layer for its declarative paint
// resource properties (keyed by paint slot).
//
// Free it with `paint_resources_destroy`.
Paint_Resources :: struct {
	// The paint slots that name a file, at the indexes of their refs and
	// resources.
	slots:      [dynamic]u32, // Owned.
	paint_refs: [dynamic]Draw_Resource_Ref, // Owned; each URL from the array's allocator.
	paint_held: Held_Resources, // Owned.
	// Counts the changes of the files the layer holds.
	changes:    u64,
}

paint_resources_destroy :: proc(self: ^Paint_Resources) {
	delete(self.slots)
	paint_refs_destroy(&self.paint_refs)
	held_resources_destroy(&self.paint_held)
	self^ = {}
}

// Frees the refs, whose URLs come from the array's allocator, and leaves the
// array nil.
@(private = "file")
paint_refs_destroy :: proc(refs: ^[dynamic]Draw_Resource_Ref) {
	support.destroy_all(refs[:], draw_resource_ref_destroy, refs.allocator)
	delete(refs^)
	refs^ = nil
}

@(private = "file")
paint_refs_equal :: proc(a, b: []Draw_Resource_Ref) -> bool {
	if len(a) != len(b) {
		return false
	}
	for &ref, i in a {
		draw_resource_ref_equal(&ref, &b[i]) or_return
	}
	return true
}

// The resource of the file that the paint property at `slot` names, or nil.
// Borrowed: valid while `self` holds it.
@(require_results)
paint_resources_get :: proc(self: ^Paint_Resources, slot: u32) -> ^Layer_Resource {
	index := slice.linear_search(self.slots[:], slot) or_else -1
	return held_resources_get(&self.paint_held, index)
}

// A paint slot and the file it names.
@(private)
Paint_Resources_Update_Paint_Wanted :: struct {
	slot: u32,
	ref:  Draw_Resource_Ref, // Owned.
}

// Holds the files `wanted` names, by paint slot, through `hold`, unless
// they are those it holds already (and `retry` is false).
//
// Takes ownership of `wanted`, whose URLs come from its own allocator, which
// `self` keeps the slots and refs in. `hold` is called at most once; it borrows `refs`, and `self` takes
// ownership of what it returns.
@(private)
paint_resources_update_paint :: proc(
	self: ^Paint_Resources,
	wanted: [dynamic]Paint_Resources_Update_Paint_Wanted,
	retry: bool,
	hold: proc(refs: []Draw_Resource_Ref, data: $D) -> Held_Resources,
	data: D,
) {
	slots := make([dynamic]u32, 0, len(wanted), wanted.allocator)
	refs := make([dynamic]Draw_Resource_Ref, 0, len(wanted), wanted.allocator)
	for entry in wanted {
		append(&slots, entry.slot)
		append(&refs, entry.ref)
	}
	delete(wanted)
	same := slice.equal(slots[:], self.slots[:]) && paint_refs_equal(refs[:], self.paint_refs[:])
	if same && !retry {
		delete(slots)
		paint_refs_destroy(&refs)
		return
	}
	held := hold(refs[:], data) if len(refs) != 0 else {}
	held_resources_destroy(&self.paint_held)
	self.paint_held = held
	if same {
		delete(slots)
		paint_refs_destroy(&refs)
		return
	}
	delete(self.slots)
	self.slots = slots
	paint_refs_destroy(&self.paint_refs)
	self.paint_refs = refs
	self.changes += 1
}

// Releases every paint resource held for a hidden layer.
@(private)
paint_resources_clear :: proc(self: ^Paint_Resources) {
	if len(self.slots) == 0 {
		return
	}
	clear(&self.slots)
	support.destroy_all(self.paint_refs[:], draw_resource_ref_destroy, self.paint_refs.allocator)
	clear(&self.paint_refs)
	held_resources_destroy(&self.paint_held)
	self.changes += 1
}

// Whether every declarative paint resource property has loaded or failed.
@(require_results)
paint_resources_paint_settled :: proc(self: ^Paint_Resources) -> bool {
	return held_resources_are_settled(&self.paint_held)
}

// Changes whenever the files change, or one of them loads or fails: the count of
// changes, then the held resources' revision.
@(require_results)
paint_resources_revision :: proc(self: ^Paint_Resources) -> [2]u64 {
	return {self.changes, held_resources_revision(&self.paint_held)}
}
