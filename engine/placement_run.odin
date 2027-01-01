package mln_engine

// A renderer's placements: its participants, the frame's placing layers, and
// the frame's steps, which placement.odin's comment lists.

import "base:runtime"
import "core:time"
import mln_style "mln:style"
import "mln:support"

// A `Placement_Type` of any layer type, as the engine calls it.
//
// Embedded in the implementation's box: `participant`'s, or a
// `Dynamic_Placement`. `erased_placement_destroy` frees that box.
@(private)
Erased_Placement :: struct {
	vtable: ^Erased_Placement_VTable,
}

@(private)
Erased_Placement_VTable :: struct {
	layer_type:       proc(self: ^Erased_Placement) -> string,
	begin_frame:      proc(self: ^Erased_Placement),
	collect:          proc(
		self: ^Erased_Placement,
		key: int,
		layer: ^Render_Layer,
		tiles: Maybe(Frame_Source_Tiles),
		source: Maybe(Source_Key),
	) -> bool,
	prepare:          proc(self: ^Erased_Placement, layers: []Placing_Layer, cx: ^Placement_Prepare_Cx) -> Prepared,
	begin:            proc(self: ^Erased_Placement, cx: ^Place_Cx),
	place_crossing:   proc(self: ^Erased_Placement, layers: []Placing_Layer, cx: ^Place_Cx),
	place:            proc(self: ^Erased_Placement, layer: ^Placing_Layer, cx: ^Place_Cx),
	commit:           proc(self: ^Erased_Placement, cx: ^Commit_Cx) -> Placed,
	update:           proc(self: ^Erased_Placement, cx: ^Placement_Update_Cx),
	forget_buckets:   proc(self: ^Erased_Placement),
	forget_placement: proc(self: ^Erased_Placement),
	// nil: does nothing.
	clear_offscreen:  proc(self: ^Erased_Placement),
	handle_wrap_jump: proc(self: ^Erased_Placement, wrap_delta: i16),
	as_any:           proc(self: ^Erased_Placement) -> any,
	// Destroys the participant and frees its box.
	destroy:          proc(self: ^Erased_Placement),
}

// The name of the participant's layer type. Borrowed: valid while `self` lives.
@(private, require_results)
erased_placement_layer_type :: proc(self: ^Erased_Placement) -> string {
	return self.vtable.layer_type(self)
}

// `Placement_Type.begin_frame`.
@(private)
erased_placement_begin_frame :: proc(self: ^Erased_Placement) {
	self.vtable.begin_frame(self)
}

// `Placement_Type.collect` of `layer`, a layer of the participant's
// type, from the tiles its update found in `tiles`, those of its
// source `source`. Returns whether the layer places.
@(private)
erased_placement_collect :: proc(
	self: ^Erased_Placement,
	key: int,
	layer: ^Render_Layer,
	tiles: Maybe(Frame_Source_Tiles),
	source: Maybe(Source_Key),
) -> bool {
	return self.vtable.collect(self, key, layer, tiles, source)
}

// `Placement_Type.prepare`.
@(private)
erased_placement_prepare :: proc(
	self: ^Erased_Placement,
	layers: []Placing_Layer,
	cx: ^Placement_Prepare_Cx,
) -> Prepared {
	return self.vtable.prepare(self, layers, cx)
}

// `Placement_Type.begin`.
@(private)
erased_placement_begin :: proc(self: ^Erased_Placement, cx: ^Place_Cx) {
	self.vtable.begin(self, cx)
}

// `Placement_Type.place_crossing`.
@(private)
erased_placement_place_crossing :: proc(self: ^Erased_Placement, layers: []Placing_Layer, cx: ^Place_Cx) {
	self.vtable.place_crossing(self, layers, cx)
}

// `Placement_Type.place`.
@(private)
erased_placement_place :: proc(self: ^Erased_Placement, layer: ^Placing_Layer, cx: ^Place_Cx) {
	self.vtable.place(self, layer, cx)
}

// `Placement_Type.commit`.
@(private)
erased_placement_commit :: proc(self: ^Erased_Placement, cx: ^Commit_Cx) -> Placed {
	return self.vtable.commit(self, cx)
}

// `Placement_Type.update`.
@(private)
erased_placement_update :: proc(self: ^Erased_Placement, cx: ^Placement_Update_Cx) {
	self.vtable.update(self, cx)
}

// `Placement_Type.forget_buckets`.
@(private)
erased_placement_forget_buckets :: proc(self: ^Erased_Placement) {
	self.vtable.forget_buckets(self)
}

// `Placement_Type.forget_placement`.
@(private)
erased_placement_forget_placement :: proc(self: ^Erased_Placement) {
	self.vtable.forget_placement(self)
}

// `Placement_Type.clear_offscreen`.
@(private)
erased_placement_clear_offscreen :: proc(self: ^Erased_Placement) {
	if self.vtable.clear_offscreen != nil {
		self.vtable.clear_offscreen(self)
	}
}

// `Placement_Type.handle_wrap_jump`.
@(private)
erased_placement_handle_wrap_jump :: proc(self: ^Erased_Placement, wrap_delta: i16) {
	self.vtable.handle_wrap_jump(self, wrap_delta)
}

// The participant: the `P` of its `Placement_Type`, or the `Dynamic_Placement`.
// Borrowed: valid while `self` lives.
@(private, require_results)
erased_placement_as_any :: proc(self: ^Erased_Placement) -> any {
	return self.vtable.as_any(self)
}

// Destroys the participant and frees its box. Nil is allowed.
@(private)
erased_placement_destroy :: proc(self: ^Erased_Placement) {
	if self != nil {
		self.vtable.destroy(self)
	}
}

// A participant with its table, which the engine calls through
// `&x.erased_placement`. `participant` boxes one that owns its placement;
// `participant_of` lends one that the caller owns.
@(private)
Participant :: struct($P, $L, $S, $I, $T: typeid) {
	erased_placement: Erased_Placement,
	type:             ^Placement_Type(P, L, S, I, T), // Borrowed: the participant type's constant table.
	placement:        ^P, // Owned in a box of `participant`; else Borrowed: valid while its owner keeps it.
	allocator:        runtime.Allocator,
}

// A new participant of the type `type`, as the engine calls it: an owned box
// from `allocator`; free it with `erased_placement_destroy`. `type` must live
// as long as the box.
@(private, require_results)
participant :: proc(type: ^Placement_Type($P, $L, $S, $I, $T), allocator := context.allocator) -> ^Erased_Placement {
	box := new_clone(participant_of(type, new_clone(type.default(allocator), allocator)), allocator)
	box.allocator = allocator
	return &box.erased_placement
}

// `placement`, a participant of the type `type`, as the engine calls it, for
// the benchmarks. Stack-built: it borrows both, owns nothing and is not
// destroyed.
@(private, require_results)
participant_of :: proc(type: ^Placement_Type($P, $L, $S, $I, $T), placement: ^P) -> Participant(P, L, S, I, T) {
	return Participant(P, L, S, I, T) {
		erased_placement = {vtable = participant_vtable(P, L, S, I, T)},
		type = type,
		placement = placement,
	}
}

// The `Erased_Placement` vtable of `Participant(P, L, S, I, T)`: a constant one
// for each participant type.
@(private = "file")
participant_vtable :: proc($P, $L, $S, $I, $T: typeid) -> ^Erased_Placement_VTable {
	Self :: Participant(P, L, S, I, T)

	@(static, rodata)
	vtable := Erased_Placement_VTable {
		layer_type = proc(self: ^Erased_Placement) -> string {
			self := container_of(self, Self, "erased_placement")
			return self.type.layer.style.INFO.name
		},
		begin_frame = proc(self: ^Erased_Placement) {
			self := container_of(self, Self, "erased_placement")
			self.type.begin_frame(self.placement)
		},
		collect = proc(
			self: ^Erased_Placement,
			key: int,
			layer: ^Render_Layer,
			tiles: Maybe(Frame_Source_Tiles),
			source: Maybe(Source_Key),
		) -> bool {
			self := container_of(self, Self, "erased_placement")
			base := render_layer_base(layer)
			values, ok := as_evaluated_layer(S, base.evaluated_properties)
			assert(ok, "a layer of another type than its participant's")
			if !ok {
				return false
			}
			found: []Frame_Tile(I)
			if tiles, has_tiles := tiles.?; has_tiles {
				found = frame_source_tiles_at(
					tiles,
					I,
					frame_source_tiles_found(tiles, base.found),
					mln_style.erased_layer_style_base(base.style).id,
				)
			}
			cx := Collect_Cx(S) {
				key    = key,
				values = values,
				source = source,
			}
			return self.type.collect(self.placement, &cx, found)
		},
		prepare = proc(self: ^Erased_Placement, layers: []Placing_Layer, cx: ^Placement_Prepare_Cx) -> Prepared {
			self := container_of(self, Self, "erased_placement")
			return self.type.prepare(self.placement, layers, cx)
		},
		begin = proc(self: ^Erased_Placement, cx: ^Place_Cx) {
			self := container_of(self, Self, "erased_placement")
			self.type.begin(self.placement, cx)
		},
		place_crossing = proc(self: ^Erased_Placement, layers: []Placing_Layer, cx: ^Place_Cx) {
			self := container_of(self, Self, "erased_placement")
			if self.type.place_crossing != nil {
				self.type.place_crossing(self.placement, layers, cx)
			}
		},
		place = proc(self: ^Erased_Placement, layer: ^Placing_Layer, cx: ^Place_Cx) {
			self := container_of(self, Self, "erased_placement")
			self.type.place(self.placement, layer, cx)
		},
		commit = proc(self: ^Erased_Placement, cx: ^Commit_Cx) -> Placed {
			self := container_of(self, Self, "erased_placement")
			return self.type.commit(self.placement, cx)
		},
		update = proc(self: ^Erased_Placement, cx: ^Placement_Update_Cx) {
			self := container_of(self, Self, "erased_placement")
			self.type.update(self.placement, cx)
		},
		forget_buckets = proc(self: ^Erased_Placement) {
			self := container_of(self, Self, "erased_placement")
			self.type.forget_buckets(self.placement)
		},
		forget_placement = proc(self: ^Erased_Placement) {
			self := container_of(self, Self, "erased_placement")
			self.type.forget_placement(self.placement)
		},
		clear_offscreen = proc(self: ^Erased_Placement) {
			self := container_of(self, Self, "erased_placement")
			if self.type.clear_offscreen != nil {
				self.type.clear_offscreen(self.placement)
			}
		},
		handle_wrap_jump = proc(self: ^Erased_Placement, wrap_delta: i16) {
			self := container_of(self, Self, "erased_placement")
			if self.type.handle_wrap_jump != nil {
				self.type.handle_wrap_jump(self.placement, wrap_delta)
			}
		},
		as_any = proc(self: ^Erased_Placement) -> any {
			self := container_of(self, Self, "erased_placement")
			return any{self.placement, typeid_of(P)}
		},
		destroy = proc(self: ^Erased_Placement) {
			box := container_of(self, Self, "erased_placement")
			if box.type.destroy != nil {
				box.type.destroy(box.placement)
			}
			free(box.placement, box.allocator)
			free(box, box.allocator)
		},
	}
	return &vtable
}

// A layer that places in the frame.
@(private = "file")
Frame_Layer :: struct {
	// The layer's participant, by its index.
	participant: int,
	// What the participant collected the layer by.
	key:         int,
	// The layer's style, which says what collision groups it is in.
	style:       ^mln_style.Erased_Layer_Style, // Strong.
}

@(private = "file")
frame_layer_destroy :: proc(self: ^Frame_Layer) {
	mln_style.erased_layer_style_release(self.style)
	self^ = {}
}

// What a frame's placement step did.
@(private)
Placed_Frame :: struct {
	// Whether the frame placed, or dropped the placement.
	changed:    bool,
	// How far what shows has faded, which the frame's shaders fade on by.
	fade:       f32,
	// When the frame should draw again for a placement the schedule held
	// back.
	repaint_at: Maybe(time.Tick),
}

// A renderer's placements: one participant of each placing layer type in
// its registry, the schedule, and the frame's placing layers. Free it with
// `placements_destroy`.
@(private)
Placements :: struct {
	controller:      Placement_Controller, // Owned.
	participants:    [dynamic]^Erased_Placement, // Owned; each an owned box.
	// The frame's placing layers, bottom to top.
	layers:          [dynamic]Frame_Layer, // Owned.
	// The frame's placing layers in the order they place, topmost first,
	// each with its participant.
	order:           [dynamic]Placements_Order, // Owned.
	// The frame's placing layers as each participant gets them, by
	// participant, bottom to top.
	placing:         [dynamic][dynamic]Placing_Layer, // Owned.
	// Which of the collision groups of the frame's placing layers collide.
	collisions:      Collisions, // Owned.
	// The collision groups of the layers the current placement placed, in
	// the order they placed.
	placed_groups:   [dynamic]Collision_Group, // Owned.
	// Whether tile-mode placements record what they place.
	collect_records: bool,
	// Whether placements record the shapes they test.
	record_tested:   bool,
	allocator:       runtime.Allocator,
}

// A placing layer with its participant, by its index.
@(private)
Placements_Order :: struct {
	participant: int,
	layer:       Placing_Layer,
}

@(private)
placements_destroy :: proc(self: ^Placements) {
	placement_controller_destroy(&self.controller)
	for participant_ in self.participants {
		erased_placement_destroy(participant_)
	}
	delete(self.participants)
	support.destroy_list(&self.layers, frame_layer_destroy)
	delete(self.order)
	for layers in self.placing {
		delete(layers)
	}
	delete(self.placing)
	collisions_destroy(&self.collisions)
	delete(self.placed_groups)
	self^ = {}
}

// The placements of a renderer of `registry`. Returns memory from `allocator`;
// free it with `placements_destroy`.
@(private, require_results)
placements_make :: proc(registry: ^Registry, allocator := context.allocator) -> Placements {
	participants := make([dynamic]^Erased_Placement, allocator)
	for &placing in mln_style.sorted_map_values(&registry.placing_types) {
		factory := placement_factory_clone(&placing, allocator)
		append(&participants, placement_factory_create_placement(factory, allocator))
	}
	return placements_with_participants(participants, allocator)
}

// Takes ownership of `participants` and of each box in it. Returns memory from
// `allocator`; free it with `placements_destroy`.
@(private = "file", require_results)
placements_with_participants :: proc(
	participants: [dynamic]^Erased_Placement,
	allocator := context.allocator,
) -> Placements {
	placing := make([dynamic][dynamic]Placing_Layer, 0, len(participants), allocator)
	for _ in participants {
		append(&placing, make([dynamic]Placing_Layer, allocator))
	}
	return Placements {
		controller = placement_controller_make(allocator),
		placing = placing,
		participants = participants,
		layers = make([dynamic]Frame_Layer, allocator),
		order = make([dynamic]Placements_Order, allocator),
		collisions = collisions_default(allocator),
		placed_groups = make([dynamic]Collision_Group, allocator),
		allocator = allocator,
	}
}

// Begins a frame: no layer places yet.
@(private)
placements_begin_frame :: proc(self: ^Placements) {
	support.destroy_all(self.layers[:], frame_layer_destroy)
	clear(&self.layers)
	for participant_ in self.participants {
		erased_placement_begin_frame(participant_)
	}
}

// Collects `layer`, the frame's layer at `key`, into the participant at
// `participant`, once its update found its tiles in `tiles`, those of its
// source `source`.
@(private)
placements_collect_for :: proc(
	self: ^Placements,
	participant: int,
	key: int,
	layer: ^Render_Layer,
	tiles: Maybe(Frame_Source_Tiles),
	source: Maybe(Source_Key),
) {
	if erased_placement_collect(self.participants[participant], key, layer, tiles, source) {
		style := mln_style.erased_layer_style_retain(render_layer_base(layer).style)
		append(&self.layers, Frame_Layer{participant = participant, key = key, style = style})
	}
}

// The frame's placement step, at `update_parameters`, on `ground`
// where terrain draws (nil elsewhere; borrowed, and a placement takes a
// reference of its own): places when the schedule says so, of the
// buckets of `buckets`, whose sources hold tiles that wait for
// placement to fade them out where `fading_tiles`.
@(private)
placements_place :: proc(
	self: ^Placements,
	update_parameters: ^Update_Parameters,
	ground: ^Terrain_Elevation,
	buckets: ^Laid_Buckets,
	fading_tiles: bool,
) -> Placed_Frame {
	placements_order_layers(self, update_parameters)
	view := &update_parameters.view
	prepared: Prepared
	for participant_, i in self.participants {
		cx := Placement_Prepare_Cx {
			view    = view,
			mode    = update_parameters.mode,
			ground  = ground,
			buckets = buckets,
		}
		own := erased_placement_prepare(participant_, self.placing[i][:], &cx)
		prepared.added |= own.added
		prepared.changed |= own.changed
	}

	time_ := update_parameters.time_point
	inputs := placement_inputs_make(update_parameters, ground)
	defer placement_inputs_destroy(&inputs)
	placed := Placed_Frame {
		fade = 1.0,
	}
	if update_parameters.mode == .Continuous {
		for participant_, i in self.participants {
			if len(self.placing[i]) == 0 {
				erased_placement_forget_buckets(participant_)
				erased_placement_forget_placement(participant_)
			}
		}
		if len(self.layers) == 0 {
			// Nothing places: drop the placement and its query data.
			placed.changed = placement_controller_reset(&self.controller)
			return placed
		}
		// Placement runs again, at most once per update period, when it
		// would place differently, and while the sources hold tiles that
		// wait for placements to fade them out. Until it may, the frame
		// says when, rather than asking for frames that would show the
		// same. In a flat view, new items show soon; a tilted view
		// places less often, for speed: its new items are mostly far
		// away.
		period_override: Maybe(time.Duration)
		if prepared.added && view_pitch(view) == 0.0 {
			period_override = PREPARED_SOON
		}
		// A placement that didn't record the shapes it tested places
		// again for a layer that reads them.
		unrecorded := self.record_tested && self.controller.placement.tested == nil
		stale :=
			placement_controller_is_stale(&self.controller, &inputs) ||
			prepared.changed ||
			fading_tiles ||
			unrecorded ||
			placements_regrouped(self)
		next_placement_at := placement_controller_next_placement_at(&self.controller, &inputs, period_override)
		due := true
		at, waits := next_placement_at.?
		now, timed := time_.?
		if waits && timed {
			due = !tick_before(now, at)
		}
		placed.changed = stale && due
		if placed.changed {
			prev := placement_controller_take_placement(&self.controller)
			placement := placement_state_begin(placement_inputs_clone(&inputs), time_, prev, self.allocator)
			placement_state_record_tested(&placement, self.record_tested)
			placement = placements_run(self, placement, buckets)
			placement_controller_set_placement(&self.controller, placement)
			// A placement whose symbols haven't reached the end of their
			// fade places again once due, so the frame says when.
			if placement_controller_is_stale(&self.controller, &inputs) {
				placed.repaint_at = placement_controller_next_placement_at(&self.controller, &inputs, nil)
			}
		} else if stale {
			placed.repaint_at = next_placement_at
		}
		placed.fade = placement_state_fade(&self.controller.placement, time_)
	} else {
		if len(self.layers) == 0 {
			// Nothing to place: drop the earlier image's placement, so
			// queries don't find what it placed.
			placed.changed = placement_controller_reset(&self.controller)
			for participant_ in self.participants {
				erased_placement_forget_placement(participant_)
			}
		} else {
			placement := placement_state_begin(inputs, time_, nil, self.allocator)
			inputs = {}
			placement_state_collect_records(&placement, self.collect_records)
			placement_state_record_tested(&placement, self.record_tested)
			placement = placements_run(self, placement, buckets)
			placement_controller_set_placement(&self.controller, placement)
			placed.changed = true
		}
		for participant_ in self.participants {
			erased_placement_forget_buckets(participant_)
		}
	}
	return placed
}

// Orders the frame's placing layers: their positions, topmost first,
// and their collision groups.
@(private = "file")
placements_order_layers :: proc(self: ^Placements, update_parameters: ^Update_Parameters) {
	order_layers(self.layers[:], update_parameters, &self.order, &self.collisions)
	for &layers in self.placing {
		clear(&layers)
	}
	#reverse for entry in self.order {
		append(&self.placing[entry.participant], entry.layer)
	}
}

// Whether the frame's placing layers are in other collision groups
// than the current placement placed them in, or the groups collide
// otherwise.
@(private = "file", require_results)
placements_regrouped :: proc(self: ^Placements) -> bool {
	placed := &self.controller.placement.collision_index
	if !collisions_equal(&self.collisions, &placed.collisions) {
		return true
	}
	if len(self.order) != len(self.placed_groups) {
		return true
	}
	for entry, i in self.order {
		if entry.layer.group != self.placed_groups[i] {
			return true
		}
	}
	return false
}

// `run` of the renderer's participants.
@(private = "file", require_results)
placements_run :: proc(self: ^Placements, placement: Placement_State, buckets: ^Laid_Buckets) -> Placement_State {
	clear(&self.placed_groups)
	for entry in self.order {
		append(&self.placed_groups, entry.layer.group)
	}
	return run(placement, self.participants[:], self.order[:], self.placing[:], &self.collisions, buckets)
}

// Brings the buckets of the frame's layers to the current placement:
// the frame `placed` or dropped it, if it did. The buckets whose
// vertices changed go in `changed`, and the images that can change and that the
// placement shows in `visible_images`.
@(private)
placements_update :: proc(
	self: ^Placements,
	view: ^View,
	mode: Map_Mode,
	placed: bool,
	buckets: ^Laid_Buckets,
	changed: ^Changed_Buckets,
	visible_images: ^Image_Names,
) {
	index, ground := placement_state_index_and_ground(&self.controller.placement)
	for participant_ in self.participants {
		cx := Placement_Update_Cx {
			view           = view,
			mode           = mode,
			placed         = placed,
			ground         = ground,
			index          = index,
			buckets        = buckets,
			changed        = changed,
			visible_images = visible_images,
		}
		erased_placement_update(participant_, &cx)
	}
}

// Drops what the participants keep for tiles that left the frame.
@(private)
placements_clear_offscreen :: proc(self: ^Placements) {
	for participant_ in self.participants {
		erased_placement_clear_offscreen(participant_)
	}
}

// Shifts wrap-keyed placement state across all participants when the
// camera's longitude wraps across the antimeridian.
@(private)
placements_handle_wrap_jump :: proc(self: ^Placements, wrap_delta: i16) {
	for participant_ in self.participants {
		erased_placement_handle_wrap_jump(participant_, wrap_delta)
	}
}

// Returns the participant of type `P` (the struct of a `Placement_Type`), if
// registered; nil otherwise. Borrowed: valid while `self` lives.
@(private, require_results)
placements_get :: proc(self: ^Placements, $P: typeid) -> ^P {
	for participant_ in self.participants {
		if placement, ok := &erased_placement_as_any(participant_).(P); ok {
			return placement
		}
	}
	return nil
}

// Returns the participant registered for `layer_type`, if any; `any{}`
// otherwise. Borrowed: valid while `self` lives.
@(private, require_results)
placements_get_by_layer_type :: proc(self: ^Placements, layer_type: string) -> any {
	index, places := placements_participant_of(self, layer_type)
	return erased_placement_as_any(self.participants[index]) if places else {}
}

// The index of the participant that places the layers of type `layer_type`.
@(private, require_results)
placements_participant_of :: proc(self: ^Placements, layer_type: string) -> (index: int, found: bool) {
	for participant_, i in self.participants {
		if erased_placement_layer_type(participant_) == layer_type {
			return i, true
		}
	}
	return 0, false
}

// Forgets what the participants keep of the renderer's buckets, which
// went.
@(private)
placements_forget_buckets :: proc(self: ^Placements) {
	for participant_ in self.participants {
		erased_placement_forget_buckets(participant_)
		erased_placement_forget_placement(participant_)
	}
}

// Whether what shows still fades at `now`.
@(private, require_results)
placements_has_transitions :: proc(self: ^Placements, now: Maybe(time.Tick)) -> bool {
	return placement_controller_has_transitions(&self.controller, now)
}

// Has tile-mode placements record what they place, or stop.
@(private)
placements_collect_placed_symbol_data :: proc(self: ^Placements, enable: bool) {
	self.collect_records = enable
}

// What the current tile-mode placement placed, while placements
// record it. Borrowed: valid until the next placement.
@(private, require_results)
placements_placed_symbols_data :: proc(self: ^Placements) -> []Placed_Symbol_Data {
	return placement_state_records(&self.controller.placement)
}

// Has placements record the shapes they test, or stop.
@(private)
placements_record_tested :: proc(self: ^Placements, enable: bool) {
	self.record_tested = enable
}

// The shapes the current placement tested, while placements record
// them; nil otherwise. A new strong reference; release it with
// `support.arc_release`.
@(private, require_results)
placements_tested :: proc(self: ^Placements) -> ^Shared_Tested_Shapes {
	if !self.record_tested {
		return nil
	}
	return support.arc_clone(self.controller.placement.tested)
}

// Resolves a layer's `collision_groups` property at `context_`, borrowing
// constants without allocating and falling back to nil (the default group)
// when undefined or when expression evaluation fails.
//
// A constant's names are borrowed from `value`, evaluated ones live in memory
// from `allocator`. An empty list isn't nil: the layer is in no group.
@(private = "file", require_results)
resolve_collision_groups :: proc(
	value: ^mln_style.Property_Value([dynamic]string),
	context_: ^mln_style.Evaluation_Context,
	allocator := context.temp_allocator,
) -> Maybe([]string) {
	if value == nil {
		return nil
	}
	switch &v in value {
	case mln_style.Property_Value_Undefined:
		return nil
	case [dynamic]string:
		return v[:]
	case mln_style.Property_Expression([dynamic]string):
		if evaluated, ok := mln_style.property_expression_try_evaluate(&v, context_, allocator); ok {
			return evaluated[:]
		}
	}
	return nil
}

// Puts `layers`, a frame's placing layers bottom to top, each by its
// participant, its key and its style (borrowed), in `order` in the order they
// place, topmost first, each with its participant, its position and its
// collision groups, and writes which of those collide to `collisions`.
@(private = "file")
order_layers :: proc(
	layers: []Frame_Layer,
	update_parameters: ^Update_Parameters,
	order: ^[dynamic]Placements_Order,
	collisions: ^Collisions,
) {
	clear(order)
	context_ := mln_style.Evaluation_Context {
		zoom         = view_zoom(&update_parameters.view),
		global_state = &update_parameters.style.style.global_state.global_state_map,
	}
	groups := collision_groups_make(update_parameters.cross_source_collisions, context.temp_allocator)
	defer collision_groups_destroy(&groups)
	position := 0
	#reverse for layer in layers {
		// The names it evaluates outlive `groups`: they are in temp memory.
		named := resolve_collision_groups(mln_style.erased_layer_style_collision_groups(layer.style), &context_)
		group := collision_groups_get(&groups, mln_style.erased_layer_style_base(layer.style).source, named)
		append(
			order,
			Placements_Order {
				participant = layer.participant,
				layer = Placing_Layer{key = layer.key, position = position, group = group},
			},
		)
		position += 1
	}
	collision_groups_collisions(&groups, collisions)
}

// Places `placement`: each of `participants` begins it, places its
// layers' items, topmost layer first by `order`, after the crossing round
// in tile mode with its layers of `placing`, and commits it. The layers'
// collision groups collide as `collisions` says.
//
// Takes ownership of `placement` and returns it.
@(private = "file", require_results)
run :: proc(
	placement: Placement_State,
	participants: []^Erased_Placement,
	order: []Placements_Order,
	placing: [][dynamic]Placing_Layer,
	collisions: ^Collisions,
	buckets: ^Laid_Buckets,
) -> Placement_State {
	placement := placement
	state := placement_state_placing(&placement)
	inputs := state.inputs
	if inputs == nil {
		return placement
	}
	collision_index_set_collisions(state.index, collisions)
	mode := inputs.mode
	view := &inputs.view
	{
		cx := Place_Cx {
			index   = state.index,
			view    = view,
			mode    = mode,
			ground  = inputs.ground,
			buckets = buckets,
			records = state.records,
			tested  = state.tested,
		}
		for participant_ in participants {
			erased_placement_begin(participant_, &cx)
		}
		if mode == .Tile {
			for participant_, i in participants {
				if len(placing[i]) != 0 {
					erased_placement_place_crossing(participant_, placing[i][:], &cx)
				}
			}
		}
		for &entry in order {
			erased_placement_place(participants[entry.participant], &entry.layer, &cx)
		}
	}

	fade := placement_state_commit_fade(&placement)
	placed := PLACED_DEFAULT
	for participant_ in participants {
		cx := Commit_Cx {
			mode    = mode,
			fade    = fade,
			buckets = buckets,
		}
		placed_bitor_assign(&placed, erased_placement_commit(participant_, &cx))
	}
	placement_state_end_commit(&placement, placed)
	return placement
}

when FEATURE_BENCH {
	// A frame's placing layers, bottom to top, as a participant alone gets
	// them, and which of their collision groups collide. Free it with
	// `placing_layers_destroy`.
	Placing_Layers :: struct {
		layers:     [dynamic]Placing_Layer, // Owned.
		collisions: Collisions, // Owned.
	}

	placing_layers_destroy :: proc(self: ^Placing_Layers) {
		delete(self.layers)
		collisions_destroy(&self.collisions)
		self^ = {}
	}

	// The placing layers of `layers`, bottom to top, each by its key and its
	// style (borrowed), at `update_parameters`. Returns memory from
	// `allocator`; free it with `placing_layers_destroy`.
	@(private, require_results)
	run_placing_layers :: proc(
		layers: []Bench_Placing_Layers_Layer,
		update_parameters: ^Update_Parameters,
		allocator := context.allocator,
	) -> Placing_Layers {
		order := make([dynamic]Placements_Order, context.temp_allocator)
		collisions := collisions_default(allocator)
		frame_layers := make([dynamic]Frame_Layer, 0, len(layers), context.temp_allocator)
		for layer in layers {
			append(&frame_layers, Frame_Layer{key = layer.key, style = layer.style}) // `style` is lent.
		}
		order_layers(frame_layers[:], update_parameters, &order, &collisions)
		placing := make([dynamic]Placing_Layer, 0, len(order), allocator)
		#reverse for entry in order {
			append(&placing, entry.layer)
		}
		return Placing_Layers{layers = placing, collisions = collisions}
	}

	// A placement of `layers`, the placing layers of `participant` alone,
	// prepared from `buckets`, in a continuous map after one that placed
	// nothing. Borrows `participant`, the `erased_placement` of what
	// `participant_of` lends.
	@(private)
	run_place_alone :: proc(
		participant: ^Erased_Placement,
		layers: ^Placing_Layers,
		update_parameters: ^Update_Parameters,
		buckets: ^Laid_Buckets,
	) {
		order := make([dynamic]Placements_Order, 0, len(layers.layers), context.temp_allocator)
		#reverse for layer in layers.layers {
			append(&order, Placements_Order{participant = 0, layer = layer})
		}
		inputs := placement_inputs_make(update_parameters, nil)
		prev := placement_state_default()
		placement := placement_state_begin(inputs, update_parameters.time_point, prev)
		participants := [1]^Erased_Placement{participant}
		placing := [1][dynamic]Placing_Layer{layers.layers} // Lent.
		placement = run(placement, participants[:], order[:], placing[:], &layers.collisions, buckets)
		placement_state_destroy(&placement)
	}
}
