package mln_engine

import "base:runtime"
import "core:container/priority_queue"
import "core:slice"
import "core:strings"
import mln_gfx "mln:gfx"
import mln_style "mln:style"
import "mln:support"

// Shared targets: textures declared by the style, which layers can
// draw into instead of the map and other layers can read
// (`render_layer_prepare_cx_read_target`).
//
// Each frame draws a pass into each shared target that a layer draws into
// or reads, cleared to transparent, with the draws of every layer routed
// into it in the layers' order. The passes draw before the frame's: a
// target's after the passes of the targets that its layers read and after
// its layers' own targets (`draws_target`),
// and before the layers that read it, so that a layer reads a target as
// every layer routed into it draws it in the frame, wherever they are among
// the layers. Layers read the targets for their draws over the map, in the
// map's frame, not in a drape.
//
// A route that doesn't fit is refused, with a warning, and the layer draws
// on the map: a route into a target the frame doesn't have, of a layer
// whose type doesn't route (`Layer_Type.ROUTES`) or whose blend reads what is
// behind it, or one that would make a target read what it draws. Over
// terrain, a routed layer that drapes draws flat into its target instead,
// since a drape draws into the terrain tiles' textures, and one that stands
// on the ground stands on it in its target as on the map.

// Computes a shared target's pixel size from the frame's device pixel
// `frame_size`, `pixel_ratio`, and optional `max_scale` cap (texels per
// logical pixel).
//
// nil (or a non-positive/non-finite cap) uses the full device framebuffer
// size; a positive cap clamps the effective scale to the lesser of
// `pixel_ratio` and the cap and clamps width and height to at least `1`.
@(private, require_results)
resolve_target_size :: proc(frame_size: mln_gfx.Size, pixel_ratio: f32, max_scale: Maybe(f32)) -> mln_gfx.Size {
	full := mln_gfx.Size{max(frame_size.width, 1), max(frame_size.height, 1)}
	cap_, ok := max_scale.?
	if !ok || !support.is_finite(cap_) || !(cap_ > 0.0) {
		return full
	}
	ratio := pixel_ratio if support.is_finite(pixel_ratio) && pixel_ratio > 0.0 else f32(1.0)
	effective := support.min_num(ratio, cap_)
	rel := effective / ratio
	if abs(rel - 1.0) <= 1e-6 {
		return full
	}
	w := max(support.saturating_cast(u32, support.round(f32(frame_size.width) * rel)), 1)
	h := max(support.saturating_cast(u32, support.round(f32(frame_size.height) * rel)), 1)
	return {w, h}
}

// The destinations declared by a style, by layer index.
//
// The zero value has no targets and no routes. Free it with `routing_destroy`.
@(private)
Routing :: struct {
	targets: [dynamic]Routing_Target, // Owned.
	// Each routed layer's index, with its target's index, or the name of a
	// target the style didn't declare, in index order.
	routes:  [dynamic]Routing_Route, // Owned.
}

// A declared target's name, channel type and cap.
@(private)
Routing_Target :: struct {
	name:         ^support.Shared_String, // Strong.
	channel_type: mln_gfx.Texture_Channel_Data_Type,
	cap:          Maybe(f32),
}

// A routed layer's index, and where it routes to.
@(private)
Routing_Route :: struct {
	layer_index: int,
	result:      Routing_Route_Result,
}

// The index of the target in `Routing.targets`, or, with a non-nil `err`, the
// name of a target that the style didn't declare.
@(private)
Routing_Route_Result :: struct {
	value: int,
	err:   ^support.Shared_String, // Strong. nil where `value` is a target.
}

@(private)
routing_destroy :: proc(self: ^Routing) {
	for target in self.targets {
		support.arc_release(target.name)
	}
	delete(self.targets)
	for route in self.routes {
		support.arc_release(route.result.err)
	}
	delete(self.routes)
	self^ = {}
}

// The destinations that `style` declares. `render_index` (borrowed) gives a
// render layer's index from its style layer's, nil for a layer without one.
// Returns memory from `allocator`; free it with `routing_destroy`.
@(private, require_results)
routing_of :: proc(
	style: ^mln_style.Style,
	render_index: proc(style_index: int, data: $D) -> (index: int, ok: bool),
	data: D,
	allocator := context.allocator,
) -> Routing {
	routing := Routing {
		targets = make([dynamic]Routing_Target, allocator),
		routes  = make([dynamic]Routing_Route, allocator),
	}
	if declared := mln_style.members_get(style.members, &mln_style.targets); declared != nil {
		for t in declared {
			kind := mln_gfx.Texture_Channel_Data_Type.Half_Float if t.high_precision else .Unsigned_Byte
			append(&routing.targets, Routing_Target{support.shared_string_create(t.id, allocator), kind, t.max_scale})
		}
	}
	// In the style's order, which is the render layers'.
	style_index := 0
	layers := mln_style.style_layers(style)
	for layer in mln_style.style_layers_next(&layers) {
		index := style_index
		style_index += 1
		to := mln_style.members_get(mln_style.layer_members(layer), &mln_style.destination)
		if to == nil {
			continue
		}
		layer_index := render_index(index, data) or_continue
		target: Routing_Route_Result
		found := false
		for declared, at in routing.targets {
			if declared.name.text == to^ {
				target.value = at
				found = true
				break
			}
		}
		if !found {
			target.err = support.shared_string_create(to^, allocator)
		}
		append(&routing.routes, Routing_Route{layer_index, target})
	}
	return routing
}

// Whether the style has no routes or targets.
@(private, require_results)
routing_is_empty :: proc(self: ^Routing) -> bool {
	return len(self.targets) == 0 && len(self.routes) == 0
}

// The route of the layer at `index`, nil without one. Borrowed: valid while
// `self` is.
@(private = "file", require_results)
routing_route :: proc(self: ^Routing, index: int) -> ^Routing_Route_Result {
	at, found := slice.binary_search_by(
		self.routes[:],
		index,
		proc(route: Routing_Route, index: int) -> slice.Ordering {
			return slice.cmp(route.layer_index, index)
		},
	)
	if !found {
		return nil
	}
	return &self.routes[at].result
}

// Whether the style routes the layer at `index`.
@(private, require_results)
routing_routes :: proc(self: ^Routing, index: int) -> bool {
	return routing_route(self, index) != nil
}

// The format of the depth and stencil that the shared targets' passes draw
// with, which the routed layers' tile clipping and depth tests read as they
// would the frame's.
@(private = "file")
DEPTH_STENCIL :: mln_gfx.Texture_Format.Depth24_Plus_Stencil8

// Why a layer draws otherwise than its routes say.
@(private)
Warning :: enum {
	Undeclared,
	Unroutable,
	Backdrop,
	Cycle,
	Undeclared_Read,
}

@(private = "file")
warning_log :: proc(self: Warning, id, name: string) {
	switch self {
	case .Undeclared:
		support.log_event(
			.Warn,
			LOG_TARGET_RENDER,
			"Layer draws on the map: its shared target isn't declared",
			{"layer_id", support.Str(id)},
			{"shared_target", support.Str(name)},
		)
	case .Unroutable:
		support.log_event(
			.Warn,
			LOG_TARGET_RENDER,
			"Layer draws on the map: its type draws on the map alone",
			{"layer_id", support.Str(id)},
		)
	case .Backdrop:
		support.log_event(
			.Warn,
			LOG_TARGET_RENDER,
			"Layer draws on the map: its blend reads what is behind it, which needs the map",
			{"layer_id", support.Str(id)},
		)
	case .Cycle:
		support.log_event(
			.Warn,
			LOG_TARGET_RENDER,
			"Layer draws on the map: drawing into its shared target would make it read what it draws",
			{"layer_id", support.Str(id)},
			{"shared_target", support.Str(name)},
		)
	case .Undeclared_Read:
		support.log_event(
			.Warn,
			LOG_TARGET_RENDER,
			"Layer reads nothing: its shared target isn't declared",
			{"layer_id", support.Str(id)},
			{"shared_target", support.Str(name)},
		)
	}
}

// The warnings of the layers that draw otherwise than their routes say: a
// layer's warning logs once while it draws so in consecutive frames.
//
// Make it with `warnings_default`; free it with `warnings_destroy`.
@(private)
Warnings :: struct {
	// What the last frame warned of.
	last:      [dynamic]Warnings_Last, // Owned, as are the ids.
	// What this frame warned of so far.
	this:      [dynamic]Warnings_Last, // Owned, as are the ids.
	allocator: runtime.Allocator, // Of both lists and their ids.
}

// A layer's id and what it was warned of.
@(private)
Warnings_Last :: struct {
	layer_id: string, // Owned, from the allocator of the `Warnings`.
	warning:  Warning,
}

// Nothing warned of yet. Returns memory from `allocator`; free it with
// `warnings_destroy`.
@(private, require_results)
warnings_default :: proc(allocator := context.allocator) -> Warnings {
	return {
		last = make([dynamic]Warnings_Last, allocator),
		this = make([dynamic]Warnings_Last, allocator),
		allocator = allocator,
	}
}

@(private)
warnings_destroy :: proc(self: ^Warnings) {
	for held in self.last {
		delete(held.layer_id, self.allocator)
	}
	delete(self.last)
	for held in self.this {
		delete(held.layer_id, self.allocator)
	}
	delete(self.this)
	self^ = {}
}

// Warns that the layer `id` draws otherwise, for `warning` about the
// target `name`, unless the last frame or this one did. Returns whether
// it logged.
@(private)
warnings_warn :: proc(self: ^Warnings, id: string, warning: Warning, name: string) -> bool {
	find :: proc(list: []Warnings_Last, id: string, warning: Warning) -> (index: int, ok: bool) {
		for held, at in list {
			if held.layer_id == id && held.warning == warning {
				return at, true
			}
		}
		return 0, false
	}
	if _, warned := find(self.this[:], id, warning); warned {
		return false
	}
	if index, warned := find(self.last[:], id, warning); warned {
		held := self.last[index]
		unordered_remove(&self.last, index)
		append(&self.this, held)
		return false
	}
	append(&self.this, Warnings_Last{strings.clone(id, self.allocator), warning})
	warning_log(warning, id, name)
	return true
}

// Ends a frame's warnings.
@(private)
warnings_end_frame :: proc(self: ^Warnings) {
	self.last, self.this = self.this, self.last
	for held in self.this {
		delete(held.layer_id, self.allocator)
	}
	clear(&self.this)
}

// One of what the frame draws before its passes.
@(private)
Shared_Targets_Run :: union #no_nil {
	Shared_Targets_Run_Own,
	Shared_Targets_Run_Shared,
}

// The draws of the layer at this index into its own targets, and what
// it does with the frame's commands before the passes.
@(private)
Shared_Targets_Run_Own :: distinct int

// The pass into the shared target at this index.
@(private)
Shared_Targets_Run_Shared :: distinct int

// A layer of the frame, among those the shared targets order.
@(private = "file")
Frame_Layer :: struct {
	index: int,
	// The target it draws into, if its route stands.
	route: Maybe(int),
}

// Free it with `shared_target_entry_destroy`.
@(private)
Shared_Target_Entry :: struct {
	name:            ^support.Shared_String, // Strong.
	kind:            mln_gfx.Texture_Channel_Data_Type,
	max_scale:       Maybe(f32),
	size:            mln_gfx.Size,
	target:          Target, // Owned.
	// What composites the target's draws where its size differs from the
	// frame's. Targets of one size have one each, whose uniforms a frame
	// writes once.
	layer_composite: Maybe(Layer_Composite), // Owned.
}

@(private)
shared_target_entry_destroy :: proc(self: ^Shared_Target_Entry) {
	support.arc_release(self.name)
	target_destroy(&self.target)
	shared_target_entry_drop_composite(self)
	self^ = {}
}

@(private = "file")
shared_target_entry_drop_composite :: proc(self: ^Shared_Target_Entry) {
	if layer_composite, ok := &self.layer_composite.?; ok {
		layer_composite_destroy(layer_composite)
		self.layer_composite = nil
	}
}

// The renderer's shared targets, and the routes and reads of the frame's
// layers.
//
// Make it with `shared_targets_default`; free it with `shared_targets_destroy`.
@(private)
Shared_Targets :: struct {
	// The targets the routing declares, each with its texture and resolved
	// pixel dimensions.
	targets:        [dynamic]Shared_Target_Entry, // Owned.
	// Depth and stencil attachments cached by target pixel size, pruned each
	// frame to active target sizes so mixed-scale targets don't thrash.
	depth_stencils: [dynamic]Shared_Targets_Depth_Stencil, // Owned.
	warnings:       Warnings, // Owned.
	// Whether the frame has targets or routes; without, the frame orders
	// nothing.
	active:         bool,
	// The frame's layers that draw, in the layers' order.
	layers:         [dynamic]Frame_Layer, // Owned.
	// The targets that the layer whose draws the frame makes read, while
	// it makes them.
	reading:        Maybe([dynamic]int), // Owned.
	// Each target that a layer read, with the layer's place in `layers`.
	reads:          [dynamic][2]int, // Owned.
	// Each target that a routed layer read, with the target it draws into.
	chains:         [dynamic][2]int, // Owned.
	// What the frame draws before its passes; empty where no layer draws
	// into a shared target or reads one.
	order:          [dynamic]Shared_Targets_Run, // Owned.
	allocator:      runtime.Allocator, // Of the lists above.
}

// A target size and its depth and stencil.
@(private)
Shared_Targets_Depth_Stencil :: struct {
	size:    mln_gfx.Size,
	texture: Gpu_Texture, // Owned.
}

// No targets, and a frame that orders nothing. Returns memory from `allocator`;
// free it with `shared_targets_destroy`.
@(private, require_results)
shared_targets_default :: proc(allocator := context.allocator) -> Shared_Targets {
	return {
		targets = make([dynamic]Shared_Target_Entry, allocator),
		depth_stencils = make([dynamic]Shared_Targets_Depth_Stencil, allocator),
		warnings = warnings_default(allocator),
		layers = make([dynamic]Frame_Layer, allocator),
		reads = make([dynamic][2]int, allocator),
		chains = make([dynamic][2]int, allocator),
		order = make([dynamic]Shared_Targets_Run, allocator),
		allocator = allocator,
	}
}

@(private)
shared_targets_destroy :: proc(self: ^Shared_Targets) {
	shared_targets_lose(self)
	delete(self.targets)
	delete(self.depth_stencils)
	warnings_destroy(&self.warnings)
	delete(self.layers)
	if reading, ok := self.reading.?; ok {
		delete(reading)
	}
	delete(self.reads)
	delete(self.chains)
	delete(self.order)
	self^ = {}
}

// Begins the frame's routes of `routing`, with the frame's device pixel
// `size` and `pixel_ratio`. A target of a name and channel type that the
// last frame had keeps its texture.
@(private)
shared_targets_begin_frame :: proc(
	self: ^Shared_Targets,
	res: ^Resources,
	routing: ^Routing,
	size: mln_gfx.Size,
	pixel_ratio: f32,
) {
	warnings_end_frame(&self.warnings)
	clear(&self.layers)
	clear(&self.reads)
	clear(&self.chains)
	clear(&self.order)
	self.active = !routing_is_empty(routing)
	same := len(self.targets) == len(routing.targets)
	if same {
		for entry, i in self.targets {
			declared := routing.targets[i]
			if entry.name.text != declared.name.text ||
			   entry.kind != declared.channel_type ||
			   entry.max_scale != declared.cap {
				same = false
				break
			}
		}
	}
	if !same {
		kept := take_all(&self.targets)
		for declared in routing.targets {
			target_size := resolve_target_size(size, pixel_ratio, declared.cap)
			target: Target
			layer_composite: Maybe(Layer_Composite)
			found := false
			for entry, index in kept {
				if entry.name.text == declared.name.text && entry.kind == declared.channel_type {
					target = entry.target
					layer_composite = entry.layer_composite
					support.arc_release(entry.name)
					unordered_remove(&kept, index)
					found = true
					break
				}
			}
			if !found {
				target = resources_target(res, target_size, declared.channel_type, mln_gfx.RGBA_TRANSPARENT)
			}
			append(
				&self.targets,
				Shared_Target_Entry {
					name = support.arc_clone(declared.name),
					kind = declared.channel_type,
					max_scale = declared.cap,
					size = target_size,
					target = target,
					layer_composite = layer_composite,
				},
			)
		}
		support.destroy_list(&kept, shared_target_entry_destroy)
	}
	for &entry in self.targets {
		target_size := resolve_target_size(size, pixel_ratio, entry.max_scale)
		entry.size = target_size
		target_set_size(&entry.target, res, target_size)
		if target_size == size {
			shared_target_entry_drop_composite(&entry)
		}
	}
	retained := 0
	for i in 0 ..< len(self.depth_stencils) {
		made := self.depth_stencils[i]
		used := false
		for entry in self.targets {
			if entry.size == made.size {
				used = true
				break
			}
		}
		if used {
			self.depth_stencils[retained] = made
			retained += 1
		} else {
			gpu_texture_destroy(&made.texture)
		}
	}
	resize(&self.depth_stencils, retained)
}

// Drops the targets' textures, which go with the renderer's GPU
// context: the next frame makes them again.
@(private)
shared_targets_lose :: proc(self: ^Shared_Targets) {
	support.destroy_all(self.targets[:], shared_target_entry_destroy)
	clear(&self.targets)
	for &made in self.depth_stencils {
		gpu_texture_destroy(&made.texture)
	}
	clear(&self.depth_stencils)
}

// The shared target at `target`'s own layer composite. Borrowed: valid until
// the next frame begins.
@(private, require_results)
shared_targets_layer_composite :: proc(self: ^Shared_Targets, target: int) -> ^Layer_Composite {
	entry := &self.targets[target]
	if entry.layer_composite == nil {
		entry.layer_composite = layer_composite_default(self.allocator)
	}
	layer_composite, _ := &entry.layer_composite.? // made above
	return layer_composite
}

// The resolved pixel dimensions of the shared target at `target`.
@(private, require_results)
shared_targets_size :: proc(self: ^Shared_Targets, target: int) -> mln_gfx.Size {
	// The caller has the index from a route.
	return self.targets[target].size
}

// The resolved pixel dimensions and channel precision of the shared target
// `name`, without recording a read dependency; `ok` is false for a name the
// frame has no target of.
@(private, require_results)
shared_targets_info :: proc(
	self: ^Shared_Targets,
	name: string,
) -> (
	size: mln_gfx.Size,
	kind: mln_gfx.Texture_Channel_Data_Type,
	ok: bool,
) {
	index := shared_targets_index(self, name) or_return
	return shared_targets_info_at(self, index)
}

// `shared_targets_info` of the target at `index`; `ok` is false past the last.
@(private, require_results)
shared_targets_info_at :: proc(
	self: ^Shared_Targets,
	index: int,
) -> (
	size: mln_gfx.Size,
	kind: mln_gfx.Texture_Channel_Data_Type,
	ok: bool,
) {
	if index < 0 || index >= len(self.targets) {
		return
	}
	entry := &self.targets[index]
	return entry.size, entry.kind, true
}

// The target the frame's layer at `index`, `layer`, draws into, as
// `routing` routes it, if the route stands: a route of a type that
// doesn't route, of a layer whose blend reads its backdrop or into a
// target the routing doesn't declare draws on the map, with a warning.
@(private, require_results)
shared_targets_route :: proc(
	self: ^Shared_Targets,
	routing: ^Routing,
	index: int,
	layer: ^Render_Layer,
) -> Maybe(int) {
	route := routing_route(routing, index)
	if route == nil {
		return nil
	}
	refused: Maybe(Warning)
	name := ""
	switch {
	case route.err != nil:
		refused = .Undeclared
		name = route.err.text
	case !render_layer_routes(layer):
		refused = .Unroutable
	case render_layer_reads_backdrop(layer):
		refused = .Backdrop
	}
	if warning, ok := refused.?; ok {
		warnings_warn(&self.warnings, render_layer_id(layer), warning, name)
		return nil
	}
	return route.value
}

// Begins the frame's draws of its layer at `index`, which draws into
// the target `route`, if any, in a frame that `Shared_Targets.active`.
@(private)
shared_targets_begin_layer :: proc(self: ^Shared_Targets, index: int, route: Maybe(int)) {
	append(&self.layers, Frame_Layer{index, route})
	if reading, ok := self.reading.?; ok {
		delete(reading)
	}
	self.reading = make([dynamic]int, self.allocator)
}

// Ends the frame's draws of the layer that `shared_targets_begin_layer`
// began, `id`, and returns whether its route stands: one that would make
// its target read what it draws is refused, with a warning, and the
// layer draws on the map.
@(private)
shared_targets_end_layer :: proc(self: ^Shared_Targets, id: string) -> bool {
	read, ok := self.reading.?
	if !ok {
		return true
	}
	self.reading = nil
	defer delete(read)
	place := len(self.layers) - 1
	for target in read {
		append(&self.reads, [2]int{target, place})
	}
	to, routed := self.layers[place].route.?
	if !routed {
		return true
	}
	if slice.contains(read[:], to) || shared_targets_reaches(self, to, read[:]) {
		warnings_warn(&self.warnings, id, .Cycle, self.targets[to].name.text)
		self.layers[place].route = nil
		return false
	}
	for from in read {
		append(&self.chains, [2]int{from, to})
	}
	return true
}

// Whether what draws into the target `from` reaches one of `targets`.
@(private = "file", require_results)
shared_targets_reaches :: proc(self: ^Shared_Targets, from: int, targets: []int) -> bool {
	seen := make([]bool, len(self.targets), context.temp_allocator)
	next := make([dynamic]int, context.temp_allocator)
	append(&next, from)
	for len(next) != 0 {
		target := pop(&next)
		for chain in self.chains {
			if chain[0] != target {
				continue
			}
			to := chain[1]
			if slice.contains(targets, to) {
				return true
			}
			if !seen[to] {
				seen[to] = true
				append(&next, to)
			}
		}
	}
	return false
}

// The texture of the target `name`, a new reference, which the layer `id` reads
// in the map's frame: for the layer whose draws the frame makes, which orders
// the target's pass before them. `ok` is false, with a warning, for a name the
// frame has no target of.
@(private)
shared_targets_read :: proc(self: ^Shared_Targets, id, name: string) -> (texture: Texture, ok: bool) {
	index, found := shared_targets_index(self, name)
	if !found {
		warnings_warn(&self.warnings, id, .Undeclared_Read, name)
		return {}, false
	}
	if read, reading := &self.reading.?; reading && !slice.contains(read[:], index) {
		append(read, index)
	}
	return store_shared_clone(&self.targets[index].target.texture), true
}

@(private = "file", require_results)
shared_targets_index :: proc(self: ^Shared_Targets, name: string) -> (index: int, ok: bool) {
	for entry, i in self.targets {
		if entry.name.text == name {
			return i, true
		}
	}
	return
}

// Orders what the frame draws before its passes, once its layers'
// draws are made: a target's pass after the runs that draw what its
// layers read, and the runs of a layer that reads a target after its
// pass; otherwise in the layers' order, the layers' own targets first.
@(private)
shared_targets_finish_frame :: proc(self: ^Shared_Targets) {
	clear(&self.order)
	any_routed := false
	for layer in self.layers {
		if layer.route != nil {
			any_routed = true
			break
		}
	}
	if len(self.reads) == 0 && !any_routed {
		return
	}
	// The nodes are the layers' own runs, by place, then the targets'.
	// A layer reads each target once, and draws into one at most.
	layers := len(self.layers)
	edges := make([dynamic][2]int, context.temp_allocator)
	for read in self.reads {
		append(&edges, [2]int{layers + read[0], read[1]})
	}
	for layer, place in self.layers {
		if target, routed := layer.route.?; routed {
			append(&edges, [2]int{place, layers + target})
		}
	}
	used := make([]bool, len(self.targets), context.temp_allocator)
	used_count := 0
	for edge in edges {
		target := max(edge[0], edge[1]) - layers
		if !used[target] {
			used[target] = true
			used_count += 1
		}
	}
	waits := make([]int, layers + len(self.targets), context.temp_allocator)
	for edge in edges {
		waits[edge[1]] += 1
	}
	// The least node first. A node enters once, so there are no ties.
	ready: priority_queue.Priority_Queue(int)
	_ = priority_queue.init(
		&ready,
		proc(a, b: int) -> bool {return a < b},
		priority_queue.default_swap_proc(int),
		len(waits),
		context.temp_allocator,
	)
	for wait, node in waits {
		present := node < layers || used[node - layers]
		if present && wait == 0 {
			_ = priority_queue.push(&ready, node)
		}
	}
	for priority_queue.len(ready) != 0 {
		node := priority_queue.pop(&ready)
		if node < layers {
			append(&self.order, Shared_Targets_Run_Own(self.layers[node].index))
		} else {
			append(&self.order, Shared_Targets_Run_Shared(node - layers))
		}
		for edge in edges {
			if edge[0] != node {
				continue
			}
			to := edge[1]
			waits[to] -= 1
			if waits[to] == 0 {
				_ = priority_queue.push(&ready, to)
			}
		}
	}
	// `shared_targets_end_layer` refuses the routes that would close a cycle.
	assert(len(self.order) == layers + used_count, "a cycle among the frame's routes")
}

// The cursor of `shared_targets_writers`: the places in `layers` that are left,
// `front` up to `back`.
@(private)
Shared_Targets_Writers_Iter :: struct {
	shared: ^Shared_Targets, // Borrowed: valid while the frame's layers are unchanged.
	target: int,
	front:  int,
	back:   int,
}

// The indexes of the frame's layers routed into the target at `target`, in the
// layers' order. Loop with `for index in shared_targets_writers_next(&it)`, or
// with `shared_targets_writers_next_back` from the top.
@(private, require_results)
shared_targets_writers :: proc(self: ^Shared_Targets, target: int) -> Shared_Targets_Writers_Iter {
	return {shared = self, target = target, back = len(self.layers)}
}

// The next layer's index, bottom first.
@(private)
shared_targets_writers_next :: proc(it: ^Shared_Targets_Writers_Iter) -> (index: int, ok: bool) {
	for it.front < it.back {
		layer := it.shared.layers[it.front]
		it.front += 1
		if layer.route == it.target {
			return layer.index, true
		}
	}
	return 0, false
}

// The next layer's index, top first.
@(private)
shared_targets_writers_next_back :: proc(it: ^Shared_Targets_Writers_Iter) -> (index: int, ok: bool) {
	for it.front < it.back {
		it.back -= 1
		layer := it.shared.layers[it.back]
		if layer.route == it.target {
			return layer.index, true
		}
	}
	return 0, false
}

// The pass into the target at `target`, cleared to transparent, with a
// depth and stencil of the targets' own, cleared, made through `gpu`,
// the context's.
@(private)
shared_targets_pass :: proc(
	self: ^Shared_Targets,
	gpu: ^mln_gfx.Gpu,
	context_: ^Draw_Context,
	target: int,
) -> (
	pass: Open_Pass,
	err: mln_gfx.Gpu_Error,
) {
	color, format, size := target_color_attachment(&self.targets[target].target, gpu, context_) or_return
	depth_stencil: mln_gfx.Texture_Id
	found := false
	for &made in self.depth_stencils {
		if made.size == size {
			depth_stencil = made.texture.id
			found = true
			break
		}
	}
	if !found {
		own := resources_device_attachment(
			&context_.device,
			gpu,
			"shared targets' depth and stencil",
			size,
			DEPTH_STENCIL,
		) or_return
		depth_stencil = own.id
		append(&self.depth_stencils, Shared_Targets_Depth_Stencil{size, own})
	}
	pass = {
		label = "shared target",
		color = color,
		depth_stencil = mln_gfx.depth_stencil_attachment_cleared(depth_stencil, .Discard),
		size = size,
		targets = {color = format, depth_stencil = DEPTH_STENCIL, sample_count = 1},
	}
	return pass, nil
}
