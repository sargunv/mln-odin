package mln_engine

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "core:time"
import mln_style "mln:style"
import "mln:support"
import mln_wire "mln:wire"

// A layer type as the engine holds it, whichever it is: the registry holds
// each `Layer_Type` as an `^Erased_Layer_Type` (`layer_type_entry`).
//
// A layer's values for a frame are an `Evaluated_Layer(S)` of its style
// half `S`, shared as an `^Erased_Evaluated_Layer`. An erased value
// gets back to its type only through `evaluated_layer_recover` and
// `as_evaluated_layer`.

// The values of a layer of the style half `S` (a style layer marker, see
// `mln_style.Style_Layer_Type_Type`) for a frame.
//
// Lives only behind a refcount, as the implementation of its
// `Erased_Evaluated_Layer`: `evaluated_layer_create` and
// `evaluated_layer_with_paint` make one with one strong reference, which its
// maker may change until it shares it, and the last
// `erased_evaluated_layer_release` (or `support.arc_release`) destroys it.
// Crosses threads.
Evaluated_Layer :: struct($S: typeid) {
	using arc:              support.Arc,
	erased_evaluated_layer: Erased_Evaluated_Layer,
	style:                  ^mln_style.Layer_Style(S), // Strong.
	// The evaluated paint properties. Owned, from the block's allocator.
	paint:                  intrinsics.type_field_type(S, "evaluated"),
	// The default (zero) for a type without cross-faded properties.
	crossfade:              mln_style.Crossfade_Parameters,
	// The passes the layer draws in.
	render_passes:          Passes,
	// The layer type whose layer has the values.
	layer_type:             ^Erased_Layer_Type, // Strong.
}

// Whether both are the same values, for the same passes, of one layer style.
@(private, require_results)
evaluated_layer_equal :: proc(a, b: ^Evaluated_Layer($S)) -> bool {
	if a.style != b.style || a.crossfade != b.crossfade || a.render_passes != b.render_passes {
		return false
	}
	equal := a.style.type.paint_set.equal_evaluated
	return equal == nil || equal(&a.paint, &b.paint)
}

// Leaves the `arc` header and the interface untouched.
evaluated_layer_destroy :: proc(self: ^Evaluated_Layer($S)) {
	allocator := self.arc.allocator if self.arc.allocator.procedure != nil else context.allocator
	if self.style != nil {
		// The style's table outlives the style.
		type := self.style.type
		support.arc_release(self.style)
		if type.paint_set.destroy_evaluated != nil {
			type.paint_set.destroy_evaluated(&self.paint, allocator)
		}
	}
	erased_layer_type_release(self.layer_type)
}

// `layer` as a layer's values of the style half `S`, the same allocation, or
// nil for another type's. The result is a new strong reference; release it
// with `support.arc_release`.
@(private)
evaluated_layer_recover :: proc($S: typeid, layer: ^Erased_Evaluated_Layer) -> ^Evaluated_Layer(S) {
	evaluated, _ := as_evaluated_layer(S, layer)
	return support.arc_clone(evaluated)
}

// `layer` as a layer's values of the style half `S`; not ok for another type's.
// Borrowed: valid while `layer` lives.
as_evaluated_layer :: proc($S: typeid, layer: ^Erased_Evaluated_Layer) -> (evaluated: ^Evaluated_Layer(S), ok: bool) {
	if layer == nil || layer.vtable != evaluated_layer_vtable(S) {
		return nil, false
	}
	return container_of(layer, Evaluated_Layer(S), "erased_evaluated_layer"), true
}

// The values of the layer `style` of `layer_type`, before evaluation. Takes
// ownership of one strong reference to each. Returns a new block from
// `allocator` with one strong reference; release it with
// `support.arc_release`.
@(private)
evaluated_layer_create :: proc(
	style: ^mln_style.Layer_Style($S),
	layer_type: ^Erased_Layer_Type,
	allocator := context.allocator,
) -> ^Evaluated_Layer(S) {
	return evaluated_layer_with_paint(
		style,
		intrinsics.type_field_type(Evaluated_Layer(S), "paint"){},
		layer_type,
		allocator,
	)
}

// The values of the layer `style` of `layer_type` with its paint
// properties evaluated to `paint`, without a cross-fade or render
// passes. Takes ownership of one strong reference to `style` and `layer_type`,
// and of `paint`, whose memory must come from `allocator`. Returns a new block
// from `allocator` with one strong reference; release it with
// `support.arc_release`.
//
// `P` is the type of `Evaluated_Layer(S).paint`, which a parameter can't name
// before `S` is known.
evaluated_layer_with_paint :: proc(
	style: ^mln_style.Layer_Style($S),
	paint: $P,
	layer_type: ^Erased_Layer_Type,
	allocator := context.allocator,
) -> ^Evaluated_Layer(S) where P ==
	intrinsics.type_field_type(Evaluated_Layer(S), "paint") {
	self := support.arc_create(
		Evaluated_Layer(S){style = style, paint = paint, render_passes = {}, layer_type = layer_type},
		evaluated_layer_destroy,
		allocator,
	)
	self.erased_evaluated_layer = {
		owner  = &self.arc,
		vtable = evaluated_layer_vtable(S),
	}
	return self
}

when ODIN_TEST {
	// `evaluated_layer_create`, of the layer type of the style half `S` that
	// the tests register. Takes ownership of one strong reference to `style`.
	@(private)
	evaluated_layer_registered :: proc(
		style: ^mln_style.Layer_Style($S),
		allocator := context.allocator,
	) -> ^Evaluated_Layer(S) {
		registry_ := registry()
		layer_type := evaluated_layer_type_of(style.type, registry_)
		support.arc_release(registry_)
		return evaluated_layer_create(style, layer_type, allocator)
	}
}

// Writes `EvaluatedLayer { type: "<name>", id: "<id>", render_passes:
// Passes(<bits>), .. }`.
evaluated_layer_debug_format :: proc(b: ^strings.Builder, self: ^Evaluated_Layer($S)) {
	strings.write_string(b, "EvaluatedLayer { type: ")
	support.write_rust_debug_str(b, self.style.type.INFO.name)
	strings.write_string(b, ", id: ")
	support.write_rust_debug_str(b, self.style.id)
	strings.write_string(b, ", render_passes: Passes(")
	strings.write_uint(b, uint(transmute(u8)self.render_passes))
	strings.write_string(b, "), .. }")
}

// A layer's values for a frame, whichever its type.
//
// An interface whose implementation holds the refcount (`owner`): share it with
// `erased_evaluated_layer_retain` and release it with
// `erased_evaluated_layer_release`. `as_evaluated_layer` gets back to the
// implementation. Crosses threads.
Erased_Evaluated_Layer :: struct {
	owner:  ^support.Arc, // the implementation's header
	vtable: ^Erased_Evaluated_Layer_VTable,
}

@(private)
Erased_Evaluated_Layer_VTable :: struct {
	entry:                                proc(self: ^Erased_Evaluated_Layer) -> ^Erased_Layer_Type,
	style:                                proc(self: ^Erased_Evaluated_Layer) -> ^mln_style.Erased_Layer_Style,
	shared_style:                         proc(self: ^Erased_Evaluated_Layer) -> ^mln_style.Erased_Layer_Style,
	constants_mask:                       proc(self: ^Erased_Evaluated_Layer) -> u64,
	// nil: false.
	has_feature_transition:               proc(self: ^Erased_Evaluated_Layer) -> bool,
	// nil: none.
	paint:                                proc(self: ^Erased_Evaluated_Layer) -> any,
	// nil: compares the constants masks.
	has_same_constants:                   proc(self, other: ^Erased_Evaluated_Layer) -> bool,
	// nil: only the same values.
	same_for_layout:                      proc(self, other: ^Erased_Evaluated_Layer) -> bool,
	// nil: 0.
	evaluated_content_elevation:          proc(self: ^Erased_Evaluated_Layer) -> f32,
	evaluated_dependencies:               proc(self: ^Erased_Evaluated_Layer) -> mln_style.Dependencies,
	collect_evaluated_global_state_refs:  proc(self: ^Erased_Evaluated_Layer, refs: ^mln_style.Sorted_Set(string)),
	// nil: adds nothing.
	collect_evaluated_host_function_refs: proc(self: ^Erased_Evaluated_Layer, refs: ^mln_style.Sorted_Set(string)),
	write:                                proc(self: ^Erased_Evaluated_Layer, w: ^mln_wire.Writer),
}

// Another strong reference to `self`. Nil is allowed.
@(private)
erased_evaluated_layer_retain :: proc(self: ^Erased_Evaluated_Layer) -> ^Erased_Evaluated_Layer {
	return support.arc_clone(self)
}

// Releases one strong reference; the last destroys the values. Nil is allowed.
@(private)
erased_evaluated_layer_release :: proc(self: ^Erased_Evaluated_Layer) {
	if self != nil {
		support.arc_release(self.owner)
	}
}

// The layer type whose layer has the values. Borrowed: valid while `self`
// lives.
@(private)
erased_evaluated_layer_entry :: proc(self: ^Erased_Evaluated_Layer) -> ^Erased_Layer_Type {
	return self.vtable.entry(self)
}

// The layer's style. Borrowed: valid while `self` lives.
@(private)
erased_evaluated_layer_style :: proc(self: ^Erased_Evaluated_Layer) -> ^mln_style.Erased_Layer_Style {
	return self.vtable.style(self)
}

// The layer's style: a new strong reference; release it with
// `mln_style.erased_layer_style_release`.
@(private)
erased_evaluated_layer_shared_style :: proc(self: ^Erased_Evaluated_Layer) -> ^mln_style.Erased_Layer_Style {
	return self.vtable.shared_style(self)
}

// Bit i is set when the i-th data-driven paint property is the same for
// every feature.
@(private)
erased_evaluated_layer_constants_mask :: proc(self: ^Erased_Evaluated_Layer) -> u64 {
	return self.vtable.constants_mask(self)
}

// Whether any paint property blends the features' values on its way to another
// value.
@(private, require_results)
erased_evaluated_layer_has_feature_transition :: proc(self: ^Erased_Evaluated_Layer) -> bool {
	return self.vtable.has_feature_transition != nil && self.vtable.has_feature_transition(self)
}

// The evaluated paint set for a bucket's row binders; nil without one. Borrowed:
// valid while `self` lives.
@(private, require_results)
erased_evaluated_layer_paint :: proc(self: ^Erased_Evaluated_Layer) -> any {
	return self.vtable.paint(self) if self.vtable.paint != nil else nil
}

// Whether `self` and `other` have the same constant vs. per-feature paint
// properties, including per-key constancy for dynamic map properties.
@(private)
erased_evaluated_layer_has_same_constants :: proc(self, other: ^Erased_Evaluated_Layer) -> bool {
	if self.vtable.has_same_constants == nil {
		return erased_evaluated_layer_constants_mask(self) == erased_evaluated_layer_constants_mask(other)
	}
	return self.vtable.has_same_constants(self, other)
}

// Whether a tile laid out with `self` matches `other`, so that the tile workers
// can keep `self` where only values that no layout reads changed.
@(private, require_results)
erased_evaluated_layer_same_for_layout :: proc(self, other: ^Erased_Evaluated_Layer) -> bool {
	return self == other || self.vtable.same_for_layout != nil && self.vtable.same_for_layout(self, other)
}

// The highest elevation of the layer's content, in meters, that its paint
// values of the frame give for every feature.
@(private, require_results)
erased_evaluated_layer_evaluated_content_elevation :: proc(self: ^Erased_Evaluated_Layer) -> f32 {
	if self.vtable.evaluated_content_elevation == nil {
		return 0.0
	}
	return self.vtable.evaluated_content_elevation(self)
}

// The combined dependencies of the evaluated paint properties that still
// differ by feature.
@(private)
erased_evaluated_layer_evaluated_dependencies :: proc(self: ^Erased_Evaluated_Layer) -> mln_style.Dependencies {
	return self.vtable.evaluated_dependencies(self)
}

// Adds the global-state keys that the evaluated paint properties still
// read to `refs`, as copies from its allocator.
@(private)
erased_evaluated_layer_collect_evaluated_global_state_refs :: proc(
	self: ^Erased_Evaluated_Layer,
	refs: ^mln_style.Sorted_Set(string),
) {
	self.vtable.collect_evaluated_global_state_refs(self, refs)
}

// Adds the host-dependent expression function names that the evaluated
// paint properties still call to `refs`, as copies from its allocator.
@(private)
erased_evaluated_layer_collect_evaluated_host_function_refs :: proc(
	self: ^Erased_Evaluated_Layer,
	refs: ^mln_style.Sorted_Set(string),
) {
	if self.vtable.collect_evaluated_host_function_refs != nil {
		self.vtable.collect_evaluated_host_function_refs(self, refs)
	}
}

// Writes the values for their type's `erased_layer_type_read_evaluated`.
@(private)
erased_evaluated_layer_write :: proc(self: ^Erased_Evaluated_Layer, w: ^mln_wire.Writer) {
	self.vtable.write(self, w)
}

// The `Erased_Evaluated_Layer` vtable of `Evaluated_Layer(S)`, one per `S`:
// `as_evaluated_layer` tells the types apart by its address.
@(private = "file")
evaluated_layer_vtable :: proc($S: typeid) -> ^Erased_Evaluated_Layer_VTable {
	self_of :: proc(s: ^Erased_Evaluated_Layer) -> ^Evaluated_Layer(S) {
		return container_of(s, Evaluated_Layer(S), "erased_evaluated_layer")
	}
	@(static, rodata)
	vtable := Erased_Evaluated_Layer_VTable {
		entry = proc(s: ^Erased_Evaluated_Layer) -> ^Erased_Layer_Type {
			return self_of(s).layer_type
		},
		style = proc(s: ^Erased_Evaluated_Layer) -> ^mln_style.Erased_Layer_Style {
			return &self_of(s).style.erased_layer_style
		},
		shared_style = proc(s: ^Erased_Evaluated_Layer) -> ^mln_style.Erased_Layer_Style {
			return mln_style.erased_layer_style_retain(&self_of(s).style.erased_layer_style)
		},
		constants_mask = proc(s: ^Erased_Evaluated_Layer) -> u64 {
			return evaluated_layer_constants_mask(self_of(s))
		},
		has_feature_transition = proc(s: ^Erased_Evaluated_Layer) -> bool {
			self := self_of(s)
			has_feature_transition := self.style.type.paint_set.has_feature_transition
			return has_feature_transition != nil && has_feature_transition(&self.paint)
		},
		paint = proc(s: ^Erased_Evaluated_Layer) -> any {
			paint := &self_of(s).paint
			return any{paint, typeid_of(type_of(paint^))}
		},
		has_same_constants = proc(s, o: ^Erased_Evaluated_Layer) -> bool {
			if s.vtable != o.vtable {
				return false
			}
			self, other := self_of(s), self_of(o)
			if has_same_constants := self.style.type.paint_set.has_same_constants; has_same_constants != nil {
				return has_same_constants(&self.paint, &other.paint)
			}
			return evaluated_layer_constants_mask(self) == evaluated_layer_constants_mask(other)
		},
		same_for_layout = proc(s, o: ^Erased_Evaluated_Layer) -> bool {
			return s.vtable == o.vtable && evaluated_layer_same_for_layout(self_of(s), self_of(o))
		},
		evaluated_content_elevation = proc(s: ^Erased_Evaluated_Layer) -> f32 {
			self := self_of(s)
			elevation := self.style.type.evaluated_content_elevation
			return elevation(&self.paint) if elevation != nil else 0.0
		},
		evaluated_dependencies = proc(s: ^Erased_Evaluated_Layer) -> mln_style.Dependencies {
			return evaluated_layer_evaluated_dependencies(self_of(s))
		},
		collect_evaluated_global_state_refs = proc(s: ^Erased_Evaluated_Layer, refs: ^mln_style.Sorted_Set(string)) {
			evaluated_layer_collect_evaluated_global_state_refs(self_of(s), refs)
		},
		collect_evaluated_host_function_refs = proc(s: ^Erased_Evaluated_Layer, refs: ^mln_style.Sorted_Set(string)) {
			evaluated_layer_collect_evaluated_host_function_refs(self_of(s), refs)
		},
		write = proc(s: ^Erased_Evaluated_Layer, w: ^mln_wire.Writer) {
			evaluated_layer_write(self_of(s), w)
		},
	}
	return &vtable
}

@(private = "file", require_results)
evaluated_layer_same_for_layout :: proc(self, other: ^Evaluated_Layer($S)) -> bool {
	if self.style != other.style {
		return false
	}
	paint_set := &self.style.type.paint_set
	if paint_set.same_for_layout != nil {
		return paint_set.same_for_layout(&self.paint, &other.paint)
	}
	transitions := paint_set.has_feature_transition
	return(
		evaluated_layer_constants_mask(self) == evaluated_layer_constants_mask(other) &&
		(transitions == nil || !transitions(&self.paint) && !transitions(&other.paint)) \
	)
}

@(private = "file")
evaluated_layer_constants_mask :: proc(self: ^Evaluated_Layer($S)) -> u64 {
	constants_mask := self.style.type.paint_set.constants_mask
	return constants_mask(&self.paint) if constants_mask != nil else 0
}

@(private = "file")
evaluated_layer_evaluated_dependencies :: proc(self: ^Evaluated_Layer($S)) -> mln_style.Dependencies {
	evaluated_dependencies := self.style.type.paint_set.evaluated_dependencies
	return evaluated_dependencies(&self.paint) if evaluated_dependencies != nil else {}
}

// Inserts copies of `others` from `refs`'s allocator.
@(private = "file")
extend_refs :: proc(refs, others: ^mln_style.Sorted_Set(string)) {
	allocator := refs.allocator if refs.allocator.procedure != nil else context.allocator
	for other in mln_style.sorted_set_iter(others) {
		mln_style.sorted_set_insert(refs, strings.clone(other, allocator))
	}
}

@(private = "file")
evaluated_layer_collect_evaluated_global_state_refs :: proc(
	self: ^Evaluated_Layer($S),
	refs: ^mln_style.Sorted_Set(string),
) {
	collect := self.style.type.paint_set.collect_evaluated_global_state_refs
	if collect == nil {
		return
	}
	// The set's proc adds the strings its expressions own, not copies.
	paint := mln_style.sorted_set_make(string, nil, allocator = context.temp_allocator)
	collect(&self.paint, &paint)
	extend_refs(refs, &paint)
}

@(private = "file")
evaluated_layer_collect_evaluated_host_function_refs :: proc(
	self: ^Evaluated_Layer($S),
	refs: ^mln_style.Sorted_Set(string),
) {
	collect := self.style.type.paint_set.collect_evaluated_host_function_refs
	if collect == nil {
		return
	}
	// The set's proc adds the strings its expressions own, not copies.
	paint := mln_style.sorted_set_make(string, nil, allocator = context.temp_allocator)
	collect(&self.paint, &paint)
	extend_refs(refs, &paint)
}

// Writes the style through `mln_style.shared_layer_type`, the paint, the
// cross-fade and the render passes.
@(private = "file")
evaluated_layer_write :: proc(self: ^Evaluated_Layer($S), w: ^mln_wire.Writer) {
	mln_wire.write(&mln_style.shared_layer_type, &self.style.erased_layer_style, w)
	if self.style.type.paint_set.write_evaluated != nil {
		self.style.type.paint_set.write_evaluated(&self.paint, w)
	}
	mln_style.crossfade_parameters_write(&self.crossfade, w)
	passes_write(&self.render_passes, w)
}

// A layer type that the renderer draws, whichever it is.
//
// An interface whose implementation holds the refcount (`owner`): share it with
// `erased_layer_type_retain` and release it with `erased_layer_type_release`.
// Crosses threads.
@(private)
Erased_Layer_Type :: struct {
	owner:  ^support.Arc, // the implementation's header
	vtable: ^Erased_Layer_Type_VTable,
}

@(private)
Erased_Layer_Type_VTable :: struct {
	// The type's style half: a new strong reference from `allocator`; release it
	// with `mln_style.erased_style_layer_type_release`.
	style:               proc(
		self: ^Erased_Layer_Type,
		allocator: runtime.Allocator,
	) -> ^mln_style.Erased_Style_Layer_Type,
	fades_tiles:         proc(self: ^Erased_Layer_Type) -> bool,
	places:              proc(self: ^Erased_Layer_Type) -> bool,
	// nil: false.
	draws_heights:       proc(self: ^Erased_Layer_Type) -> bool,
	tile_fade:           proc(self: ^Erased_Layer_Type, layer: ^Erased_Evaluated_Layer) -> time.Duration,
	create_render_layer: proc(
		self: ^Erased_Layer_Type,
		style: ^mln_style.Erased_Layer_Style,
		allocator: runtime.Allocator,
	) -> ^Render_Layer,
	needs_resources:     proc(self: ^Erased_Layer_Type, group: []^Erased_Evaluated_Layer) -> bool,
	create_layout:       proc(
		self: ^Erased_Layer_Type,
		group: []^Erased_Evaluated_Layer,
		parameters: Layout_Parameters,
		allocator: runtime.Allocator,
	) -> (
		layout: ^Erased_Layout,
		err: mln_style.Error,
	),
	query_radius:        proc(
		self: ^Erased_Layer_Type,
		contents: ^Geometry_Contents,
		layer: ^Erased_Evaluated_Layer,
	) -> f32,
	read_evaluated:      proc(
		self: ^Erased_Layer_Type,
		r: ^mln_wire.Reader,
	) -> (
		layer: ^Erased_Evaluated_Layer,
		ok: bool,
	),
	// Reads a bucket of the type, which `erased_bucket_write_wire` wrote: a box from
	// `context.allocator`; free it with `erased_bucket_destroy`.
	read_bucket:         proc(self: ^Erased_Layer_Type, r: ^mln_wire.Reader) -> (bucket: ^Erased_Bucket, ok: bool),
	// nil: the type isn't dynamic.
	dynamic_:            proc(self: ^Erased_Layer_Type) -> ^Dynamic_Layer_Type `debug:"dynamic"`,
}

// Another strong reference to `self`. Nil is allowed.
@(private)
erased_layer_type_retain :: proc(self: ^Erased_Layer_Type) -> ^Erased_Layer_Type {
	return support.arc_clone(self)
}

// Releases one strong reference; the last frees the type. Nil is allowed.
erased_layer_type_release :: proc(self: ^Erased_Layer_Type) {
	if self != nil {
		support.arc_release(self.owner)
	}
}

// See `Layer_Type.FADES_TILES`.
@(private)
erased_layer_type_fades_tiles :: proc(self: ^Erased_Layer_Type) -> bool {
	return self.vtable.fades_tiles(self)
}

// See `Layer_Type.PLACES`.
@(private)
erased_layer_type_places :: proc(self: ^Erased_Layer_Type) -> bool {
	return self.vtable.places(self)
}

// Whether the type draws its source geometry at its vertex heights
// (`Layer_Type.DRAWS_HEIGHTS`).
@(private)
erased_layer_type_draws_heights :: proc(self: ^Erased_Layer_Type) -> bool {
	return self.vtable.draws_heights != nil && self.vtable.draws_heights(self)
}

// `Layer_Type.tile_fade` of `layer`; zero for a layer of another type.
@(private)
erased_layer_type_tile_fade :: proc(self: ^Erased_Layer_Type, layer: ^Erased_Evaluated_Layer) -> time.Duration {
	return self.vtable.tile_fade(self, layer)
}

// The render layer that draws the layer `style`, or nil if `style` is another
// type's. Returns a box from `allocator`; free it with `render_layer_destroy`.
erased_layer_type_create_render_layer :: proc(
	self: ^Erased_Layer_Type,
	style: ^mln_style.Erased_Layer_Style,
	allocator := context.allocator,
) -> ^Render_Layer {
	return self.vtable.create_render_layer(self, style, allocator)
}

// `Layout_Type.needs_resources` of the type's layout; false for a layer
// of another type or a type that doesn't lay out.
@(private)
erased_layer_type_needs_resources :: proc(self: ^Erased_Layer_Type, group: []^Erased_Evaluated_Layer) -> bool {
	return self.vtable.needs_resources(self, group)
}

// The type's layout of `group`, layers of the same layout on a layer of the
// tile, with the dependencies it records in `parameters`; nil for a type that
// doesn't lay out. Fails for a layer of another type; the error lives in temp
// memory. Returns a box from `allocator`, which `erased_layout_build` uses up
// or `erased_layout_destroy` frees.
@(private)
erased_layer_type_create_layout :: proc(
	self: ^Erased_Layer_Type,
	group: []^Erased_Evaluated_Layer,
	parameters: Layout_Parameters,
	allocator := context.allocator,
) -> (
	layout: ^Erased_Layout,
	err: mln_style.Error,
) {
	return self.vtable.create_layout(self, group, parameters, allocator)
}

// `Layer_Type.query_radius` of the bucket that `contents` laid out
// for `layer`; 0 where they laid out none of the type's.
@(private)
erased_layer_type_query_radius :: proc(
	self: ^Erased_Layer_Type,
	contents: ^Geometry_Contents,
	layer: ^Erased_Evaluated_Layer,
) -> f32 {
	return self.vtable.query_radius(self, contents, layer)
}

// Reads the values that `erased_evaluated_layer_write` wrote for a
// layer of the type: a strong reference to a new block from
// `context.allocator`.
@(private)
erased_layer_type_read_evaluated :: proc(
	self: ^Erased_Layer_Type,
	r: ^mln_wire.Reader,
) -> (
	layer: ^Erased_Evaluated_Layer,
	ok: bool,
) {
	return self.vtable.read_evaluated(self, r)
}

// This layer type if it is a runtime-defined dynamic layer type, else nil.
// Borrowed: valid while `self` lives.
@(private)
erased_layer_type_dynamic :: proc(self: ^Erased_Layer_Type) -> ^Dynamic_Layer_Type {
	return self.vtable.dynamic_(self) if self.vtable.dynamic_ != nil else nil
}

// The `Erased_Layer_Type` of the layer type `type`, which `layer_type_entry`
// returns. Lives behind a refcount. Crosses threads.
@(private = "file")
Layer_Entry :: struct($L, $S, $I, $T: typeid) {
	using arc:         support.Arc,
	erased_layer_type: Erased_Layer_Type,
	type:              ^Layer_Type(L, S, I, T), // Borrowed: the type's constant table.
}

// The `Erased_Layer_Type` vtable of `Layer_Entry(L, S, I, T)`.
@(private = "file")
layer_entry_vtable :: proc($L, $S, $I, $T: typeid) -> ^Erased_Layer_Type_VTable {
	self_of :: proc(s: ^Erased_Layer_Type) -> ^Layer_Entry(L, S, I, T) {
		return container_of(s, Layer_Entry(L, S, I, T), "erased_layer_type")
	}
	@(static, rodata)
	vtable := Erased_Layer_Type_VTable {
		style = proc(s: ^Erased_Layer_Type, allocator: runtime.Allocator) -> ^mln_style.Erased_Style_Layer_Type {
			return mln_style.style_entry(self_of(s).type.style, allocator)
		},
		fades_tiles = proc(s: ^Erased_Layer_Type) -> bool {
			return self_of(s).type.FADES_TILES
		},
		places = proc(s: ^Erased_Layer_Type) -> bool {
			return self_of(s).type.PLACES
		},
		draws_heights = proc(s: ^Erased_Layer_Type) -> bool {
			return self_of(s).type.DRAWS_HEIGHTS
		},
		tile_fade = proc(s: ^Erased_Layer_Type, layer: ^Erased_Evaluated_Layer) -> time.Duration {
			self := self_of(s)
			evaluated, ok := as_evaluated_layer(S, layer)
			if !ok || self.type.tile_fade == nil {
				return 0
			}
			return self.type.tile_fade(evaluated)
		},
		create_render_layer = proc(
			s: ^Erased_Layer_Type,
			style: ^mln_style.Erased_Layer_Style,
			allocator: runtime.Allocator,
		) -> ^Render_Layer {
			recovered := mln_style.layer_style_recover(S, style)
			if recovered == nil {
				return nil
			}
			return hosted_create(self_of(s).type, recovered, allocator)
		},
		needs_resources = proc(s: ^Erased_Layer_Type, group: []^Erased_Evaluated_Layer) -> bool {
			return input_find_needs_resources(I, self_of(s).type.layout, group)
		},
		create_layout = proc(
			s: ^Erased_Layer_Type,
			group: []^Erased_Evaluated_Layer,
			parameters: Layout_Parameters,
			allocator: runtime.Allocator,
		) -> (
			layout: ^Erased_Layout,
			err: mln_style.Error,
		) {
			return input_find_create_layout(I, self_of(s).type.layout, group, parameters, allocator)
		},
		query_radius = proc(
			s: ^Erased_Layer_Type,
			contents: ^Geometry_Contents,
			layer: ^Erased_Evaluated_Layer,
		) -> f32 {
			self := self_of(s)
			evaluated, recovered := as_evaluated_layer(S, layer)
			if !recovered {
				return 0.0
			}
			data, laid := input_find_laid(I, contents, evaluated.style.id)
			if !laid || self.type.query_radius == nil {
				return 0.0
			}
			return self.type.query_radius(data, evaluated)
		},
		// Fails with "the evaluated values of a layer of another type" for a style
		// that isn't an `S` layer's.
		read_evaluated = proc(
			s: ^Erased_Layer_Type,
			r: ^mln_wire.Reader,
		) -> (
			layer: ^Erased_Evaluated_Layer,
			ok: bool,
		) {
			self := self_of(s)
			erased := mln_wire.read(&mln_style.shared_layer_type, r) or_return
			defer if !ok {
				mln_style.erased_layer_style_release(erased)
			}
			style := mln_style.layer_style_recover_ref(S, erased)
			if style == nil {
				mln_wire.reader_fail(r, "the evaluated values of a layer of another type")
				return nil, false
			}
			paint: intrinsics.type_field_type(Evaluated_Layer(S), "paint")
			paint_set := &self.type.style.paint_set
			defer if !ok && paint_set.destroy_evaluated != nil {
				paint_set.destroy_evaluated(&paint)
			}
			if paint_set.read_evaluated != nil {
				paint = paint_set.read_evaluated(r) or_return
			}
			crossfade := mln_style.crossfade_parameters_read(mln_style.Crossfade_Parameters, r) or_return
			render_passes := passes_read(Passes, r) or_return
			evaluated := evaluated_layer_with_paint(style, paint, layer_type_entry(self.type))
			evaluated.crossfade = crossfade
			evaluated.render_passes = render_passes
			return &evaluated.erased_evaluated_layer, true
		},
		read_bucket = proc(s: ^Erased_Layer_Type, r: ^mln_wire.Reader) -> (bucket: ^Erased_Bucket, ok: bool) {
			return input_find_read_bucket(I, self_of(s).type.layout, r)
		},
	}
	return &vtable
}

// `Layout_Type.needs_resources` of `layout_type`, a layout of the style half
// `S`, for `group`; false if a layer of it is another type's.
@(private)
needs_resources :: proc(layout_type: ^Layout_Type($L, $S, $B), group: []^Erased_Evaluated_Layer) -> bool {
	layers, err := recover_group(layout_type.style, group, context.temp_allocator)
	if err != nil {
		return false
	}
	defer evaluated_layers_release(&layers)
	return layout_type.needs_resources != nil && layout_type.needs_resources(layers[:])
}

// The layout `layout_type` of `group`, layers of the style half `S` of the
// same layout on a layer of the tile, with the dependencies it records in
// `parameters`. Fails for a layer of another type; the error lives in temp
// memory. Returns a box from `allocator`, which `erased_layout_build` uses up
// or `erased_layout_destroy` frees.
@(private)
create_layout :: proc(
	layout_type: ^Layout_Type($L, $S, $B),
	group: []^Erased_Evaluated_Layer,
	parameters: Layout_Parameters,
	allocator := context.allocator,
) -> (
	layout: ^Erased_Layout,
	err: mln_style.Error,
) {
	context.allocator = allocator
	layers := recover_group(layout_type.style, group) or_return
	assert(len(layers) != 0)
	needs_resources_ := layout_type.needs_resources != nil && layout_type.needs_resources(layers[:])
	cx := Layout_Cx(S) {
		layers     = layers[:],
		parameters = parameters,
	}
	made, made_err := layout_type.new(&cx)
	if made_err != nil {
		evaluated_layers_release(&layers)
		return nil, made_err
	}
	typed := new(Typed_Layout(L, S, B))
	typed^ = {
		erased_layout = {vtable = typed_layout_vtable(L, S, B)},
		type = layout_type,
		layout = made,
		layers = layers,
		needs_resources = needs_resources_,
		allocator = allocator,
	}
	return &typed.erased_layout, nil
}

// `group`'s layers as values of the style half of `type`; fails if one is
// another type's. Returns an array from `allocator`, each item a new strong
// reference; the error lives in temp memory.
@(private = "file")
recover_group :: proc(
	type: ^mln_style.Style_Layer_Type_Type($S),
	group: []^Erased_Evaluated_Layer,
	allocator := context.allocator,
) -> (
	layers: [dynamic]^Evaluated_Layer(S),
	err: mln_style.Error,
) {
	layers = make([dynamic]^Evaluated_Layer(S), 0, len(group), allocator)
	for layer in group {
		evaluated := evaluated_layer_recover(S, layer)
		if evaluated == nil {
			evaluated_layers_release(&layers)
			return nil, mln_style.error_failedf(
				"a %s layer in a group of %s layers",
				mln_style.erased_layer_style_type_name(erased_evaluated_layer_style(layer)),
				type.INFO.name,
			)
		}
		append(&layers, evaluated)
	}
	return layers, nil
}

// Releases each of `layers`, what `recover_group` returned, frees the array and
// leaves nil.
@(private = "file")
evaluated_layers_release :: proc(layers: ^[dynamic]^Evaluated_Layer($S)) {
	for layer in layers {
		support.arc_release(layer)
	}
	delete(layers^)
	layers^ = nil
}

// A layout, whichever its layer type.
//
// An interface, embedded in the implementation's box, which
// `erased_layout_build` uses up and `erased_layout_destroy` frees. Crosses
// threads.
@(private)
Erased_Layout :: struct {
	vtable: ^Erased_Layout_VTable,
}

@(private)
Erased_Layout_VTable :: struct {
	needs_resources: proc(self: ^Erased_Layout) -> bool,
	// Frees the box, on every path.
	build:           proc(
		self: ^Erased_Layout,
		resolved: ^Resolved,
		tile_layers: ^Tile_Layers,
		built: ^Built,
		parameters: ^Bucket_Parameters,
		available_images: ^mln_style.Sorted_Set(string),
		first_load: bool,
	) -> mln_style.Error,
	// Destroys the implementation and frees its box.
	destroy:         proc(self: ^Erased_Layout),
}

// Destroys a layout that wasn't built and frees its box. Nil is allowed.
@(private)
erased_layout_destroy :: proc(self: ^Erased_Layout) {
	if self != nil {
		self.vtable.destroy(self)
	}
}

// `Layout_Type.needs_resources` of the layout's group: whether its
// bucket waits for the glyphs and images it asked for.
@(private)
erased_layout_needs_resources :: proc(self: ^Erased_Layout) -> bool {
	return self.vtable.needs_resources(self)
}

// Makes the bucket (`Layout_Type.build`) of the tile `parameters` describe,
// whose layers are `tile_layers`, and, if there is one, adds it to `built` for
// each of its layers that has none yet. `resolved` is what the dependencies
// resolved to, for a layout that waited for them, else nil. Takes ownership of
// `self` on every path. The error lives in temp memory.
@(private)
erased_layout_build :: proc(
	self: ^Erased_Layout,
	resolved: ^Resolved,
	tile_layers: ^Tile_Layers,
	built: ^Built,
	parameters: ^Bucket_Parameters,
	available_images: ^mln_style.Sorted_Set(string),
	first_load: bool,
) -> (
	err: mln_style.Error,
) {
	return self.vtable.build(self, resolved, tile_layers, built, parameters, available_images, first_load)
}

// A layout with the group it lays out.
@(private = "file")
Typed_Layout :: struct($L, $S, $B: typeid) {
	erased_layout:   Erased_Layout,
	type:            ^Layout_Type(L, S, B), // Borrowed: the layout's constant table.
	layout:          L, // Owned.
	layers:          [dynamic]^Evaluated_Layer(S), // Owned; each Strong.
	needs_resources: bool,
	allocator:       runtime.Allocator,
}

// The box is the vtable's `destroy` slot's to free.
@(private = "file")
typed_layout_destroy :: proc(self: ^Typed_Layout($L, $S, $B)) {
	allocator := self.allocator if self.allocator.procedure != nil else context.allocator
	if self.type != nil && self.type.destroy != nil {
		support.destroy_with(&self.layout, self.type.destroy, allocator)
	}
	evaluated_layers_release(&self.layers)
	self^ = {}
}

// The `Erased_Layout` vtable of `Typed_Layout(L, S, B)`.
@(private = "file")
typed_layout_vtable :: proc($L, $S, $B: typeid) -> ^Erased_Layout_VTable {
	self_of :: proc(s: ^Erased_Layout) -> ^Typed_Layout(L, S, B) {
		return container_of(s, Typed_Layout(L, S, B), "erased_layout")
	}
	@(static, rodata)
	vtable := Erased_Layout_VTable {
		needs_resources = proc(s: ^Erased_Layout) -> bool {
			return self_of(s).needs_resources
		},
		// Takes ownership of `self`, whose box it frees on every path.
		build = proc(
			s: ^Erased_Layout,
			resolved: ^Resolved,
			tile_layers: ^Tile_Layers,
			built: ^Built,
			parameters: ^Bucket_Parameters,
			available_images: ^mln_style.Sorted_Set(string),
			first_load: bool,
		) -> mln_style.Error {
			context.allocator = self_of(s).allocator // the type's `build`'s
			self := self_of(s)
			type, layout, layers := self.type, self.layout, self.layers
			free(self)
			defer evaluated_layers_release(&layers)
			cx := Build_Cx(S) {
				layers             = layers[:],
				parameters         = parameters,
				first_load         = first_load,
				tile_layers        = tile_layers,
				resolved           = resolved,
				feature_index      = &built.feature_index,
				image_dependencies = &built.image_dependencies,
			}
			bucket, ok := type.build(layout, &cx) or_return
			if !ok {
				return nil
			}
			by_id := layers_by_id(layers[:])
			defer mln_style.sorted_map_destroy(&by_id)
			added := make(
				[dynamic]Layout_Buckets_Add_Layer,
				0,
				mln_style.sorted_map_len(&by_id),
				context.temp_allocator,
			)
			it := mln_style.sorted_map_iter(&by_id)
			for id, layer in mln_style.sorted_map_iter_next(&it) {
				append(&added, Layout_Buckets_Add_Layer{id = id, layer = &layer^.erased_evaluated_layer})
			}
			layout_buckets_add(&built.buckets, erase(bucket, type.bucket_type), added[:])
			return nil
		},
		destroy = proc(s: ^Erased_Layout) {
			self := self_of(s)
			allocator := self.allocator
			typed_layout_destroy(self)
			free(self, allocator)
		},
	}
	return &vtable
}

// The layer type `type` as an `^Erased_Layer_Type`: a new strong reference from
// `allocator`; release it with `erased_layer_type_release`.
@(private)
layer_type_entry :: proc(type: ^Layer_Type($L, $S, $I, $T), allocator := context.allocator) -> ^Erased_Layer_Type {
	entry := support.arc_create(Layer_Entry(L, S, I, T){type = type}, allocator)
	entry.erased_layer_type = {
		owner  = &entry.arc,
		vtable = layer_entry_vtable(L, S, I, T),
	}
	return &entry.erased_layer_type
}
