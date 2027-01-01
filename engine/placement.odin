package mln_engine

// The placement contract: which of the frame's labels and other marks show,
// each where it collides with nothing placed before it, and how they fade
// between placements. A tile-mode placement can record what it placed
// (`Placed_Symbol_Data`).
//
// A layer type whose layers place registers a participant, a `Placement_Type`,
// with `registry_builder_add_placing_layer_type`, which registers its layer
// type too. Each renderer makes one of each type's and calls it for the layers
// of the type that the frame draws.
//
// The engine owns what is the same for every participant: the schedule,
// which decides when to place and keeps the clock that what shows fades
// on; each placement's `Collision_Index`, with its grids, padding, overlap
// rule (`Overlap`), collision groups and the query data of the buckets
// whose shapes it holds; the order the layers place in; committing a
// placement; tile mode's records, and the shapes a placement tested, which
// a frame's layer can ask for (`Tested_Shape`). A participant owns what its type
// places: it turns its layers' features into `Shape`s, decides which
// shows, and keeps what each showed as, which its layers draw. It reads
// the frame's buckets by their `Bucket_Key`s (`Laid_Buckets`), and where
// terrain draws, stands its marks on the ground the frame drew
// (`Terrain_Elevation`).
//
// Each frame, the engine calls every participant (the procs of its
// `Placement_Type`):
//
// 1. `collect`, in the frame's update of each layer of its type, once the
//    layer's own update found its tiles.
// 2. `prepare`, with the layers that place, which brings what the participant
//    keeps up to date with the frame's buckets and says whether its own inputs
//    changed since the current placement.
// 3. When the schedule places: `begin`; in tile mode `place_crossing`; for each
//    layer of every type, topmost first, `place`; and then `commit`. In a
//    continuous map, a type with nothing to place forgets its buckets and its
//    placement instead.
// 4. `update`, which brings its buckets to the current placement.
//
// A still image places every frame, and every type forgets its buckets after
// it. The layers place topmost first, so a layer's shapes give way to those
// of the layers above it, whatever their types, that share a collision
// group with it (`collision_groups` of `mln_style.Style_Layer_Type_Type`).
// Layers that omit the property share the `"default"` group, or without the
// map's cross-source collisions, one per source.
//
// A continuous map places when its schedule is due and placing would show
// something else: the view, the map mode, the style's transitions, the
// layers' collision groups or the ground changed; the sources hold tiles that
// wait for placement to fade them out; what showed was still fading; or a
// participant says so (`Prepared.changed`).

import "base:runtime"
import "core:strings"
import "core:time"
import "mln:support"

// The state of a bucket in the wrap it leaves.
Extract_Departing_States_Result :: struct($S: typeid) {
	wrap:  i16,
	state: S,
}

// Drops inactive `(bucket_id, wrap)` entries from `states`.
//
// When `migrate_wraps` is true (on the globe, where a canonical tile occupies
// one wrap at a time), returns the departing state per `bucket_id` (breaking
// ties deterministically toward wrap 0) so the caller can transfer its
// placement identity to the tile's new wrap.
//
// `destroy_s` destroys a state that neither map keeps; nil when `S` owns
// nothing. The caller owns the result, a map from `allocator` (free it with
// `delete`), and the states in it.
extract_departing_states :: proc(
	states: ^map[Changed_Buckets_Wrapped]$S,
	active: ^map[Changed_Buckets_Wrapped]struct{},
	migrate_wraps: bool,
	destroy_s: proc(state: ^S),
	allocator := context.allocator,
) -> map[Simple_Identity]Extract_Departing_States_Result(S) {
	departing := make(map[Simple_Identity]Extract_Departing_States_Result(S), allocator)
	// The keys come first: a map must not change while it is iterated.
	inactive := make([dynamic]Changed_Buckets_Wrapped, context.temp_allocator)
	for key in states {
		if key not_in active {
			append(&inactive, key)
		}
	}
	if !migrate_wraps {
		for key in inactive {
			_, state := delete_key(states, key)
			if destroy_s != nil {
				destroy_s(&state)
			}
		}
		return departing
	}
	for key in inactive {
		bucket_id, old_wrap := key.bucket, key.wrap
		_, state := delete_key(states, key)
		slot, occupied := &departing[bucket_id]
		if !occupied {
			departing[bucket_id] = {old_wrap, state}
			continue
		}
		existing_wrap := slot.wrap
		if abs(old_wrap) < abs(existing_wrap) || abs(old_wrap) == abs(existing_wrap) && old_wrap < existing_wrap {
			if destroy_s != nil {
				destroy_s(&slot.state)
			}
			slot^ = {old_wrap, state}
		} else if destroy_s != nil {
			destroy_s(&state)
		}
	}
	return departing
}

// A placing layer type's part of placement. Per layer, it turns the
// features of the layer's tiles into `Shape`s, shows those that collide
// with nothing in the placement's `Collision_Index` and inserts them, and
// it keeps what each of its items showed as, which its buckets draw. The
// file's comment says when the engine calls each hook.
//
// The package of the layer type declares one table per participant type and
// passes it to `registry_builder_add_placing_layer_type`.
//
// - `P` is the participant: one value per renderer.
// - `L`, `S`, `I` and `T` are the parameters of the `Layer_Type` of its layers.
Placement_Type :: struct($P, $L, $S, $I, $T: typeid) {
	// The layer type whose layers place. Never nil.
	layer:            ^Layer_Type(L, S, I, T),
	// Makes a participant that keeps nothing yet, whose memory comes from
	// `allocator`. Never nil.
	default:          proc(allocator: runtime.Allocator) -> P,
	// Frees what the participant owns and leaves the zero value. nil when it
	// owns nothing.
	destroy:          proc(self: ^P),
	// Collects what the participant places and draws of `tiles`, the frame's
	// tiles of `layer` in the order the layer draws them, each with what it
	// holds for the layer. Returns whether the layer places: the engine then
	// gives it to `place` by `layer.key`. What the participant collected is the
	// frame's; it forgets the last frame's in `begin_frame`.
	collect:          proc(self: ^P, layer: ^Collect_Cx(S), tiles: []Frame_Tile(I)) -> bool,
	// Drops what the participant collected of the last frame's layers,
	// before the frame's layers update.
	begin_frame:      proc(self: ^P),
	// Readies the frame's placement, before the schedule decides whether
	// to place: brings what the participant keeps of `layers`, those of its
	// layers that place, bottom to top, up to date with the frame's
	// buckets, and says what of its own inputs changed since the current
	// placement.
	prepare:          proc(self: ^P, layers: []Placing_Layer, cx: ^Placement_Prepare_Cx) -> Prepared,
	// Begins a placement: in a continuous map it places against the
	// current one, which it replaces; in a still image against none.
	begin:            proc(self: ^P, cx: ^Place_Cx),
	// Tile mode's first round: places what of `layers`' items crosses the
	// borders of its tile, or a neighbor's, so that the tiles on either
	// side agree on it. `place` then places the rest. nil: places nothing.
	place_crossing:   proc(self: ^P, layers: []Placing_Layer, cx: ^Place_Cx),
	// Places `layer`'s items: each shows where its shapes collide with
	// nothing of the layer's group (`Placing_Layer.group`) in `cx.index`,
	// which it then inserts them in.
	place:            proc(self: ^P, layer: ^Placing_Layer, cx: ^Place_Cx),
	// Ends the placement: it is now the current one. Returns what it
	// changed of what shows.
	commit:           proc(self: ^P, cx: ^Commit_Cx) -> Placed,
	// Brings the buckets of the frame's layers of the type to the current
	// placement, each frame after the schedule placed or didn't.
	update:           proc(self: ^P, cx: ^Placement_Update_Cx),
	// Forgets what the participant keeps of its layers' buckets from frame
	// to frame: the renderer's tiles went, or the frame is a still image's,
	// which keeps none.
	forget_buckets:   proc(self: ^P),
	// Forgets the current placement: the engine dropped it, so what it
	// showed is gone.
	forget_placement: proc(self: ^P),
	// Drops what the participant keeps for tiles that left the frame. What it keeps
	// for the frame's stays. nil: does nothing.
	clear_offscreen:  proc(self: ^P),
	// Shifts wrap-keyed placement state by `wrap_delta` world copies east when
	// the camera's longitude wraps across the antimeridian. nil: does nothing.
	handle_wrap_jump: proc(self: ^P, wrap_delta: i16),
}

// A layer that a `Placement_Type` collects in the frame's update, of the style
// half `S`. Stack-built: valid until the hook returns.
Collect_Cx :: struct($S: typeid) {
	// What the engine gives the layer to `Placement_Type.place` by.
	key:    int,
	// The layer's values of the frame.
	values: ^Evaluated_Layer(S), // Borrowed: valid until the hook returns.
	// The tiles of the layer's source, if it has tiles.
	source: Maybe(Source_Key),
}

// A layer that places in the frame, as the engine gives it to a
// `Placement_Type`.
Placing_Layer :: struct {
	// The layer's `Collect_Cx.key`.
	key:      int,
	// The layer's position among the frame's placing layers of every
	// type, topmost first, which the order of their shapes follows.
	position: int,
	// The layer's collision groups, which its shapes collide in.
	group:    Collision_Group,
}

// What a `Placement_Type.prepare` reads. Stack-built; its pointers are
// borrowed: valid until the hook returns.
Placement_Prepare_Cx :: struct {
	// The view the frame draws.
	view:    ^View,
	// The map's mode, `.Continuous` for a map whose camera moves.
	mode:    Map_Mode,
	// The ground the frame's marks stand on, where terrain draws; nil
	// elsewhere.
	ground:  ^Terrain_Elevation,
	// The buckets of the frame's tiles.
	buckets: ^Laid_Buckets,
}

// What a `Placement_Type` reads and changes while it places. Stack-built; its
// pointers are borrowed: valid until the hook returns.
Place_Cx :: struct {
	// The placement's shapes so far, which those placed now may not
	// collide with.
	index:   ^Collision_Index,
	// The view placed in.
	view:    ^View,
	// The map's mode: in `Map_Mode.Tile`, the placement has a crossing
	// round (`Placement_Type.place_crossing`) before the rest.
	mode:    Map_Mode,
	// The ground the marks stand on, where terrain draws; nil elsewhere.
	ground:  ^Terrain_Elevation,
	// The buckets of the frame's tiles.
	buckets: ^Laid_Buckets,
	// The records of what a tile-mode placement placed, while the
	// renderer collects them; nil otherwise. The array owns its records, whose
	// strings come from its own allocator.
	records: ^[dynamic]Placed_Symbol_Data,
	// The shapes the placement tests, while a layer of the frame reads
	// them (`Evaluation.reads_collision_shapes`); nil otherwise.
	tested:  ^[dynamic]Tested_Shape,
}

// What a `Placement_Type.commit` reads. Stack-built.
Commit_Cx :: struct {
	// The map's mode: a continuous map fades what shows from the placement
	// before, a still image shows it at once.
	mode:    Map_Mode,
	// How far the fade of the placement this one replaces had come: 0 as
	// it started, 1 and past once it was done.
	fade:    f32,
	// The buckets of the frame's tiles.
	buckets: ^Laid_Buckets, // Borrowed: valid until the hook returns.
}

// What a `Placement_Type.update` reads and changes. Stack-built; its pointers
// are borrowed: valid until the hook returns.
Placement_Update_Cx :: struct {
	// The view the frame draws.
	view:           ^View,
	// The map's mode.
	mode:           Map_Mode,
	// Whether the frame placed, or dropped the placement.
	placed:         bool,
	// The ground the current placement's marks stand on, where terrain
	// draws; nil elsewhere.
	ground:         ^Terrain_Elevation,
	// The current placement's index, whose query data the participant
	// keeps up to date with how its buckets sort their features.
	index:          ^Collision_Index,
	// The buckets of the frame's tiles.
	buckets:        ^Laid_Buckets,
	// The buckets whose vertices changed, which the draws that copied them
	// copy again.
	changed:        ^Changed_Buckets,
	// The images that can change, of those that the placement shows.
	visible_images: ^Image_Names,
}

// What a `Placement_Type.prepare` says of the participant's own inputs: the
// engine compares the rest (the file's comment lists it).
Prepared :: struct {
	// Whether the participant can place items it couldn't before, which in
	// a flat view shortens the wait of a continuous map for its next
	// placement to `PREPARED_SOON`.
	added:   bool,
	// Whether placing now would place from other inputs than the current
	// placement did, which a continuous map places again for.
	changed: bool,
}

// How soon after a placement a flat view places again where a
// participant added items (`Prepared.added`): new items usually come from
// several tiles in a row, which the short wait places together.
@(private)
PREPARED_SOON :: 30 * time.Millisecond

// What a placement changed of what shows, which the schedule of a
// continuous map reads.
//
// One that says nothing changed is `PLACED_DEFAULT`, not the zero value.
Placed :: struct {
	// Whether what shows changed from the placement it replaces, which
	// starts its fade.
	changed: bool,
	// Whether everything that shows or hides was at the end of its fade
	// when the placement was made. A placement that wasn't places again,
	// once due, to bring it there.
	settled: bool,
}

// A placement that changed nothing and is settled.
PLACED_DEFAULT :: Placed {
	settled = true,
}

// The placement of both, in `self`: changed where either changed, settled where
// both are.
placed_bitor_assign :: proc(self: ^Placed, other: Placed) {
	self.changed |= other.changed
	self.settled &= other.settled
}

// A shape that a placement tested for a mark, which a debug overlay draws.
Tested_Shape :: struct {
	// The shape, in pixels from the view's top-left corner
	// (`collision_index_to_viewport`).
	shape:  Shape,
	// Whether the mark placed. A mark that collided, or that hides for
	// another reason, such as a part it waits for, didn't.
	placed: bool,
}

// The shapes a placement tested, which it shares with the frames that read
// them. The placement alone holds it while it places, so it is read-only once
// shared.
@(private)
Shared_Tested_Shapes :: struct {
	using arc:     support.Arc,
	tested_shapes: [dynamic]Tested_Shape, // Owned.
}

// No shapes yet. A strong reference from `allocator`; release it with
// `support.arc_release`.
@(private, require_results)
shared_tested_shapes_default :: proc(allocator := context.allocator) -> ^Shared_Tested_Shapes {
	return support.arc_create(
		Shared_Tested_Shapes{tested_shapes = make([dynamic]Tested_Shape, allocator)},
		shared_tested_shapes_destroy,
		allocator,
	)
}

@(private = "file")
shared_tested_shapes_destroy :: proc(self: ^Shared_Tested_Shapes) {
	delete(self.tested_shapes)
}

// What a tile-mode placement placed of a symbol, which a tool reads to
// check that neighboring tiles agree.
//
// It holds no allocator: `placed_symbol_data_clone` and
// `placed_symbol_data_destroy` take that of its strings, for a record in an
// array the array's own.
Placed_Symbol_Data :: struct {
	// The label's text.
	key:                    string, // Owned.
	// The text's collision box in viewport coordinates, if the symbol has text.
	text_collision_box:     Maybe(Grid_Aabb),
	// The icon's collision box in viewport coordinates, if the symbol has an
	// icon.
	icon_collision_box:     Maybe(Grid_Aabb),
	// Whether the text was placed.
	text_placed:            bool,
	// Whether the icon was placed.
	icon_placed:            bool,
	// Whether the text's or the icon's collision box crosses the tile's
	// borders.
	intersects_tile_border: bool,
	// The viewport padding, which is where the tile's top-left corner is,
	// in x and in y.
	viewport_padding:       f32,
	// The id of the layer that leads the symbol's layout group.
	layer:                  string, // Owned.
}

// Returns memory from `allocator`; free it with `placed_symbol_data_destroy`.
@(require_results)
placed_symbol_data_clone :: proc(self: ^Placed_Symbol_Data, allocator := context.allocator) -> Placed_Symbol_Data {
	clone := self^
	clone.key = strings.clone(self.key, allocator)
	clone.layer = strings.clone(self.layer, allocator)
	return clone
}

// The strings came from `allocator`.
placed_symbol_data_destroy :: proc(self: ^Placed_Symbol_Data, allocator := context.allocator) {
	delete(self.key, allocator)
	delete(self.layer, allocator)
	self^ = {}
}

@(require_results)
placed_symbol_data_equal :: proc(a, b: ^Placed_Symbol_Data) -> bool {
	// Compares copies: behind one pointer, a NaN would equal itself.
	x, y := a^, b^
	return(
		x.key == y.key &&
		x.text_collision_box == y.text_collision_box &&
		x.icon_collision_box == y.icon_collision_box &&
		x.text_placed == y.text_placed &&
		x.icon_placed == y.icon_placed &&
		x.intersects_tile_border == y.intersects_tile_border &&
		x.viewport_padding == y.viewport_padding &&
		x.layer == y.layer \
	)
}

// Where a canonical bucket is in the tile store: its source, its canonical
// tile (`Data_Tile_ID`), its slot hint, and its index among the tile's buckets.
Bucket_Key :: struct {
	bucket: int,
	slot:   Maybe(int),
	tile:   Data_Tile_ID,
	source: Source_Key,
}

// The buckets of the frame's tiles, by key.
//
// An interface: the implementation embeds it as `laid_buckets` and lends
// `&x.laid_buckets`.
Laid_Buckets :: struct {
	vtable: ^Laid_Buckets_VTable,
}

Laid_Buckets_VTable :: struct {
	id:     proc(self: ^Laid_Buckets, key: ^Bucket_Key) -> (id: Simple_Identity, ok: bool),
	bucket: proc(self: ^Laid_Buckets, key: ^Bucket_Key) -> ^Erased_Bucket,
}

// The identity of the bucket at `key`, which its draws' changes name.
@(require_results)
laid_buckets_id :: proc(self: ^Laid_Buckets, key: ^Bucket_Key) -> (id: Simple_Identity, ok: bool) {
	return self.vtable.id(self, key)
}

// The bucket at `key`, or nil. Borrowed: valid until the tiles change.
@(require_results)
laid_buckets_bucket :: proc(self: ^Laid_Buckets, key: ^Bucket_Key) -> ^Erased_Bucket {
	return self.vtable.bucket(self, key)
}

// The bucket at `key`, if it is there and is a `B`; nil otherwise. Borrowed:
// valid until the tiles change.
@(require_results)
laid_buckets_get :: proc(self: ^Laid_Buckets, $B: typeid, key: ^Bucket_Key) -> ^B {
	bucket := laid_buckets_bucket(self, key)
	if bucket == nil {
		return nil
	}
	return erased_bucket_downcast_ref(B, bucket)
}
