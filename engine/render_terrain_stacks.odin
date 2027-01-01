package mln_engine

// The stacks of draped layers: the runs of the frame's layers that drape,
// each drawn into its own drapes and shown by its own surface draw. A layer
// that stands on terrain and draws onto the ground under it draws into the
// drapes of the run it ends.

// How a frame layer that drapes takes part in its stack.
@(private)
Draped :: struct {
	how: Draped_How,
	// The resolved lighting mix of a layer that drapes; 0 where it stands.
	mix: f32,
}

@(private)
Draped_How :: enum u8 {
	// It draws its colors over the layers under it, with the stack's lighting mix.
	Plain,
	// It blends with the layers under it otherwise than by covering them
	// (a layer blend other than `normal`), so they must be in its drapes.
	Blends,
	// Its shading comes from the terrain surface pass, so its drapes hold
	// view-independent data (e.g. slopes) that don't redraw as the map turns.
	Lit,
	// It stands on terrain and draws onto the ground under it
	// (`Evaluation.draws_on_ground`): over the layers under it, in their
	// drapes, whose run it ends as any layer that stands does.
	On_Ground,
}

// A frame's stacks of draped layers: each a run of consecutive frame layers
// that drape, ended by a frame layer that doesn't, with that layer where it
// draws onto the ground (`Draped_How.On_Ground`). A layer that the surface
// shades (`Draped_How.Lit`) has a stack to itself unless a layer in the same
// run blends over it (`Draped_How.Blends`), which needs the layers under it
// in its drapes, in colors. Consecutive plain layers with different lighting
// mixes split into separate stacks above any blending layer so the terrain
// surface pass applies each stack's lighting mix cleanly.
//
// The zero value has no stacks. Made by `drape_stacks_of`; free it with
// `drape_stacks_destroy`.
@(private)
Drape_Stacks :: struct {
	// The draped layers' style indexes, stack after stack, each stack in
	// drawing order.
	layers: [dynamic]u32, // Owned.
	ends:   [dynamic]Drape_Stacks_End, // Owned.
	// How many runs the stacks are of.
	runs:   int,
}

// Where a stack's layers end in `Drape_Stacks.layers`, and how the terrain's
// surface shades it.
@(private)
Drape_Stacks_End :: struct {
	end:         int,
	// Whether its single layer provides custom terrain surface shading.
	lit:         bool,
	// A mixed blend has no single surface mix. Its layers shade before blending.
	surface_mix: Maybe(f32),
	// The run of draped layers that it is of: no layer that doesn't drape draws
	// between the stacks of one.
	run:         int,
}

@(private)
drape_stacks_destroy :: proc(self: ^Drape_Stacks) {
	delete(self.layers)
	delete(self.ends)
	self^ = {}
}

// A frame layer's style index and how it drapes, nil for a layer that doesn't.
@(private)
Drape_Stacks_Of_Layer :: struct {
	style_index: u32,
	draped:      Maybe(Draped),
}

// Splits the frame's layers into stacks from `(style index, how it
// drapes)` in drawing order, with nil for a layer that doesn't drape. Returns
// memory from `allocator`; free it with `drape_stacks_destroy`.
@(private, require_results)
drape_stacks_of :: proc(layers: []Drape_Stacks_Of_Layer, allocator := context.allocator) -> Drape_Stacks {
	stacks := Drape_Stacks {
		layers = make([dynamic]u32, allocator),
		ends   = make([dynamic]Drape_Stacks_End, allocator),
	}
	run := make([dynamic]Drape_Stacks_End_Run_Run, context.temp_allocator)
	for layer in layers {
		draped, drapes := layer.draped.?
		if drapes {
			append(&run, Drape_Stacks_End_Run_Run{layer.style_index, draped})
		}
		if !drapes || draped.how == .On_Ground {
			drape_stacks_end_run(&stacks, &run)
		}
	}
	drape_stacks_end_run(&stacks, &run)
	return stacks
}

// A draped layer's style index and how it drapes.
@(private = "file")
Drape_Stacks_End_Run_Run :: struct {
	style_index: u32,
	draped:      Draped,
}

// Adds the stacks of `run`, a run of draped layers, and empties it.
@(private = "file")
drape_stacks_end_run :: proc(self: ^Drape_Stacks, run: ^[dynamic]Drape_Stacks_End_Run_Run) {
	if len(run) == 0 {
		return
	}
	// The layers under the last that blends are in its drapes.
	blended := 0
	#reverse for layer, at in run {
		if layer.draped.how == .Blends {
			blended = at + 1
			break
		}
	}
	// The mix of the stack in progress, or 0 before its first layer with one,
	// and nil where its layers' mixes differ.
	surface_mix :: proc(current: Maybe(f32), mixed: bool) -> Maybe(f32) {
		return nil if mixed else current.? or_else 0.0
	}
	current: Maybe(f32)
	mixed := false
	for layer, at in run {
		if layer.draped.how == .On_Ground {
			append(&self.layers, layer.style_index)
			continue
		}
		mix := layer.draped.mix
		previous, has_previous := current.?
		differs := has_previous && transmute(u32)previous != transmute(u32)mix
		if at < blended {
			mixed ||= differs
		} else {
			lit := layer.draped.how == .Lit
			if mixed || differs || lit {
				drape_stacks_end_stack(self, false, surface_mix(current, mixed))
				mixed = false
			}
			if lit {
				append(&self.layers, layer.style_index)
				drape_stacks_end_stack(self, true, mix)
				current = nil
				continue
			}
		}
		current = mix
		append(&self.layers, layer.style_index)
	}
	clear(run)
	drape_stacks_end_stack(self, false, surface_mix(current, mixed))
	self.runs += 1
}

// Ends the stack in progress, if it has layers.
@(private = "file")
drape_stacks_end_stack :: proc(self: ^Drape_Stacks, lit: bool, surface_mix: Maybe(f32)) {
	last := self.ends[len(self.ends) - 1].end if len(self.ends) > 0 else 0
	if last < len(self.layers) {
		append(&self.ends, Drape_Stacks_End{len(self.layers), lit, surface_mix, self.runs})
	}
}

// Whether the stacks `a` and `b` are of the same run: no layer that doesn't drape
// draws between them.
@(private, require_results)
drape_stacks_same_run :: proc(self: ^Drape_Stacks, a, b: int) -> bool {
	return self.ends[a].run == self.ends[b].run
}

// Whether the layers of `stack` shade before they blend, each with its own
// lighting mix.
@(private, require_results)
drape_stacks_lights_before_blending :: proc(self: ^Drape_Stacks, stack: int) -> bool {
	return self.ends[stack].surface_mix == nil
}

// The resolved lighting mix in `[0, 1]` applied to `stack` on the terrain
// surface pass.
@(private, require_results)
drape_stacks_lighting_mix :: proc(self: ^Drape_Stacks, stack: int) -> f32 {
	return self.ends[stack].surface_mix.? or_else 0.0
}

// How many stacks the frame has.
@(private, require_results)
drape_stacks_len :: proc(self: ^Drape_Stacks) -> int {
	return len(self.ends)
}

// Whether the frame has no stacks.
@(private, require_results)
drape_stacks_is_empty :: proc(self: ^Drape_Stacks) -> bool {
	return len(self.ends) == 0
}

// The style indexes of the layers of `stack`, in drawing order. Borrowed:
// valid while `self` doesn't change. `stack` is one of the frame's
// (`drape_stacks_len`).
@(private, require_results)
drape_stacks_layers :: proc(self: ^Drape_Stacks, stack: int) -> []u32 {
	start := self.ends[stack - 1].end if stack > 0 else 0
	return self.layers[start:self.ends[stack].end]
}

// The style index of the first layer of `stack`, where its surface draws.
@(private, require_results)
drape_stacks_start :: proc(self: ^Drape_Stacks, stack: int) -> u32 {
	return drape_stacks_layers(self, stack)[0]
}

// The style index of the single layer that applies custom surface shading
// to `stack`, or nil for a stack whose drapes hold its layers' final
// colors.
@(private, require_results)
drape_stacks_lit_layer :: proc(self: ^Drape_Stacks, stack: int) -> Maybe(int) {
	if !self.ends[stack].lit {
		return nil
	}
	return int(drape_stacks_start(self, stack))
}
