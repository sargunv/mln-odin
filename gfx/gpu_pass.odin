package mln_gfx

// Per-pass draw state tracking shared by GPU backends.
//
// Each backend records draws into an open render pass and skips redundant
// pipeline, bindings, geometry, and dynamic-state commands when consecutive
// draws share them. `Pass_State` owns that diffing and clamps scissors to
// the pass target's size.

// The dynamic state fields that changed between two draws in a pass.
Dynamic_Changes :: struct {
	depth_range:       Maybe(Depth_Range),
	// The new scissor, clamped to the pass target's size.
	scissor:           Maybe(Scissor),
	stencil_reference: Maybe(u8),
	blend_constant:    Maybe(Rgba),
	line_width:        Maybe(f32),
}

// What the draws in an open render pass have bound and set so far.
//
// `G` is the geometry key the backend caches: `Geometry_Id` on backends that
// bind raw vertex/index buffers directly, or a tuple including emulated draw
// offsets on backends that shift vertex buffer bindings per draw.
Pass_State :: struct($G: typeid) {
	target:       Pass_Target,
	pipeline:     Maybe(Pipeline_Id),
	bindings:     Maybe(Bindings_Id),
	global_index: Maybe(u32),
	geometry:     Maybe(G),
	dynamic_:     Maybe(Dynamic_State) `debug:"dynamic"`,
}

// A fresh pass whose graphics API initializes dynamic state to `dynamic_`
// (such as WebGPU's render-pass defaults), so the first draw skips
// dynamic state that already matches.
@(require_results)
pass_state_with_dynamic :: proc($G: typeid, target: Pass_Target, dynamic_: Dynamic_State) -> Pass_State(G) {
	clamped := dynamic_
	clamped.scissor = scissor_clamp(dynamic_.scissor, target.size)
	return Pass_State(G){target = target, dynamic_ = clamped}
}

// Forgets everything the draws set, as after lending the pass to a custom
// layer.
pass_state_forget :: proc(self: ^Pass_State($G)) {
	self.pipeline = nil
	self.bindings = nil
	self.global_index = nil
	self.geometry = nil
	self.dynamic_ = nil
}

// Updates the bound pipeline and returns `true` if it changed.
pass_state_set_pipeline :: proc(self: ^Pass_State($G), pipeline: Pipeline_Id) -> bool {
	return update(&self.pipeline, pipeline)
}

// Updates the bound bindings and returns `true` if they changed.
pass_state_set_bindings :: proc(self: ^Pass_State($G), bindings: Bindings_Id) -> bool {
	return update(&self.bindings, bindings)
}

// Updates the bound global index and returns `true` if it changed.
pass_state_set_global_index :: proc(self: ^Pass_State($G), global_index: u32) -> bool {
	return update(&self.global_index, global_index)
}

// Updates the bound geometry key and returns `true` if it changed.
pass_state_set_geometry :: proc(self: ^Pass_State($G), geometry: G) -> bool {
	return update(&self.geometry, geometry)
}

// Compares `dynamic_` against the last draw's state (clamping the scissor
// to `self.target.size`) without recording it yet. When `force` is true,
// every field is reported as changed.
@(require_results)
pass_state_diff_dynamic :: proc(self: ^Pass_State($G), dynamic_: Dynamic_State, force: bool) -> Dynamic_Changes {
	scissor := scissor_clamp(dynamic_.scissor, self.target.size)
	last: Maybe(Dynamic_State) = nil if force else self.dynamic_
	l, has_last := last.?
	changes: Dynamic_Changes
	if !has_last || l.depth_range != dynamic_.depth_range {
		changes.depth_range = dynamic_.depth_range
	}
	if !has_last || l.scissor != scissor {
		changes.scissor = scissor
	}
	if !has_last || l.stencil_reference != dynamic_.stencil_reference {
		changes.stencil_reference = dynamic_.stencil_reference
	}
	if !has_last || l.blend_constant != dynamic_.blend_constant {
		changes.blend_constant = dynamic_.blend_constant
	}
	if !has_last || l.line_width != dynamic_.line_width {
		changes.line_width = dynamic_.line_width
	}
	return changes
}

// Records `dynamic_` (with its scissor clamped to `self.target.size`) as
// the pass's current dynamic state.
pass_state_record_dynamic :: proc(self: ^Pass_State($G), dynamic_: Dynamic_State) {
	recorded := dynamic_
	recorded.scissor = scissor_clamp(dynamic_.scissor, self.target.size)
	self.dynamic_ = recorded
}

// Records `dynamic_` (with its scissor clamped to `self.target.size`) and
// returns the fields that changed since the last draw.
pass_state_update_dynamic :: proc(self: ^Pass_State($G), dynamic_: Dynamic_State) -> Dynamic_Changes {
	changes := pass_state_diff_dynamic(self, dynamic_, false)
	pass_state_record_dynamic(self, dynamic_)
	return changes
}

@(private = "file")
update :: proc(slot: ^Maybe($T), value: T) -> bool {
	if current, ok := slot.?; ok && current == value {
		return false
	}
	slot^ = value
	return true
}
