package mln_style

import "base:runtime"
import "core:strings"
import "core:time"
import "mln:support"

// The values a property holds on its way from the style to the screen.
//
// `Transitionable_Value` is a value as the style sets it,
// `Transitioning_Value` is one moving from an earlier value, and `Evaluated`
// is one evaluated at a zoom. A property set's struct holds these through
// property_stage.odin's stage tables, and `derive(PropertySet)` writes the
// code that moves it between them.
//
// The values `V` here are style values, `Property_Value(T)` and
// `Color_Ramp_Property_Value`, reached through the `style_value_*` groups.

// A value, and the values it transitions from.
//
// The zero value has no transition. Free it with `transitioning_value_destroy`.
Transitioning_Value :: struct($V: typeid) {
	value: V, // Owned.
	// Only a property in transition needs its previous value and timing.
	prior: ^Prior(V), // Owned. Nil for none.
}

// The value a transition starts from.
@(private = "file")
Prior :: struct($V: typeid) {
	value:     Transitioning_Value(V), // Owned.
	timing:    Timing,
	// Whether an evaluation has looked for something to ease and kept the
	// transition, so that those after it don't look again.
	eases:     bool,
	// Of the block, and of what `value` owns.
	allocator: runtime.Allocator,
}

@(private = "file")
Timing :: struct {
	// When the transition was set up; without a clock it has already ended.
	start:    Maybe(time.Tick),
	delay:    time.Duration,
	duration: time.Duration,
	easing:   Unit_Bezier,
}

// Where a transition stands at a time.
@(private = "file")
Stage :: union #no_nil {
	// Its delay hasn't passed yet.
	Stage_Delayed,
	// Running: it is this share of the way from the prior value, in [0, 1).
	f64,
	Stage_Ended,
}

// Its delay hasn't passed yet.
@(private = "file")
Stage_Delayed :: struct {}

@(private = "file")
Stage_Ended :: struct {}

@(private = "file")
@(require_results)
timing_for_transition :: proc(
	transition: ^Property_Transition,
	easing: Maybe(Cubic_Bezier_Interpolator),
	now: Maybe(time.Tick),
) -> Maybe(Timing) {
	if !property_transition_is_defined(transition) {
		return nil
	}
	bezier: Unit_Bezier
	if interpolator, ok := easing.?; ok {
		bezier = interpolator.bezier
	} else {
		ease := DEFAULT_STYLE_TRANSITION_EASE
		bezier = unit_bezier_make(ease[0], ease[1], ease[2], ease[3])
	}
	return Timing {
		start = now,
		delay = transition.delay.? or_else 0,
		duration = transition.duration.? or_else 0,
		easing = bezier,
	}
}

@(private = "file")
@(require_results)
timing_for_merged :: proc(options: ^Property_Transition, params: ^Transition_Parameters) -> Maybe(Timing) {
	transition := property_transition_merged(options, &params.transition)
	return timing_for_transition(&transition, params.easing, params.now)
}

@(private = "file")
@(require_results)
timing_stage :: proc(self: ^Timing, now: Maybe(time.Tick)) -> Stage {
	now_, has_now := now.?
	start, has_start := self.start.?
	if !has_now || !has_start {
		return Stage_Ended{}
	}
	// A start after now counts as no time passed.
	running := max(time.tick_diff(start, now_), 0) - self.delay
	if running < 0 {
		return Stage_Delayed{}
	}
	if running < self.duration {
		return f64(running) / f64(self.duration)
	}
	return Stage_Ended{}
}

@(private = "file")
@(require_results)
timing_solve :: proc(self: ^Timing, t: f64) -> f64 {
	return unit_bezier_solve(&self.easing, t, 1e-6)
}

// `host_function_refs` and `global_state_refs` are borrowed; nil for none.
@(private = "file")
@(require_results)
needs_reevaluation :: proc(
	parameters: ^Property_Evaluation_Parameters,
	has_transition: bool,
	dependencies: Dependencies,
	host_function_refs: ^Sorted_Set(string),
	global_state_refs: ^Sorted_Set(string),
) -> bool {
	invalidated_host_functions: ^Sorted_Set(string)
	if parameters.invalidated_host_functions != nil {
		invalidated_host_functions = &parameters.invalidated_host_functions.sorted_set
	}
	changed_global_state_keys: ^Sorted_Set(string)
	if parameters.changed_global_state_keys != nil {
		changed_global_state_keys = &parameters.changed_global_state_keys.sorted_set
	}
	return(
		parameters.layer_changed ||
		parameters.has_crossfade ||
		has_transition ||
		(parameters.zoom_changed && .Zoom in dependencies) ||
		(parameters.camera_changed && .Camera in dependencies) ||
		(parameters.host_changed &&
				.Host in dependencies &&
				host_function_refs_intersect(host_function_refs, invalidated_host_functions)) ||
		(parameters.global_state_changed &&
				.Global_State in dependencies &&
				global_state_refs_intersect(global_state_refs, changed_global_state_keys)) \
	)
}

// `value`, in transition from `prior` with `timing`, or with no transition
// (dropping `prior`) for none. Takes ownership of `value` and `prior`, which
// came from `allocator`; the prior's block comes from it too.
@(private = "file")
@(require_results)
transitioning_value_with_timing :: proc(
	value: $V,
	prior: Transitioning_Value(V),
	timing: Maybe(Timing),
	allocator := context.allocator,
) -> Transitioning_Value(V) {
	prior := prior
	timing_, ok := timing.?
	if !ok {
		transitioning_value_destroy(&prior, allocator)
		return Transitioning_Value(V){value = value}
	}
	boxed := new(Prior(V), allocator)
	boxed^ = Prior(V) {
		value     = prior,
		timing    = timing_,
		allocator = allocator,
	}
	return Transitioning_Value(V){value = value, prior = boxed}
}

when ODIN_TEST {
	// A transition from `prior` that starts at `now`, or one that has
	// already ended for nil, eased by `easing` or
	// `DEFAULT_STYLE_TRANSITION_EASE`. Takes ownership of `value` and
	// `prior`; the prior's block comes from `allocator`.
	@(private)
	@(require_results)
	transitioning_value_with_prior :: proc(
		value: $V,
		prior: Transitioning_Value(V),
		transition: ^Property_Transition,
		easing: Maybe(Cubic_Bezier_Interpolator),
		now: Maybe(time.Tick),
		allocator := context.allocator,
	) -> Transitioning_Value(V) {
		return transitioning_value_with_timing(value, prior, timing_for_transition(transition, easing, now), allocator)
	}
}

// The value at `parameters.now`, as `evaluation` says, with `default` for
// an undefined value. A transition drops the value it came from when it ends or
// starts with nothing to ease.
//
// Takes ownership of `default`, which came from `allocator`. Returns memory
// from `allocator`; free it with `evaluated_destroy`.
@(require_results)
transitioning_value_evaluate :: proc(
	self: ^Transitioning_Value($V),
	evaluation: Evaluation,
	parameters: ^Property_Evaluation_Parameters,
	default: $T,
	allocator := context.allocator,
) -> Evaluated(T) {
	prior := self.prior
	if prior == nil {
		// Only a transition evaluates `default` again, so only one clones it.
		return style_value_evaluate(&self.value, evaluation, parameters, default, allocator)
	}
	default := default
	borrowed_default := Evaluated(T)(default)
	cloned_default, _ := evaluated_constant(&borrowed_default, allocator)
	final_value := style_value_evaluate(&self.value, evaluation, parameters, cloned_default, allocator)
	stage := timing_stage(&prior.timing, parameters.now)
	_, ended := stage.(Stage_Ended)
	if ended || (style_value_is_data_driven(&self.value) && !interpolates_per_feature(T)) {
		prior_destroy(prior)
		self.prior = nil
		converted_value_destroy(&default, allocator)
		return final_value
	}
	prior_value := transitioning_value_evaluate(&prior.value, evaluation, parameters, default, allocator)
	t, running := stage.(f64)
	if !running {
		if !evaluated_is_constant(&prior_value) || !evaluated_is_constant(&final_value) {
			// Tiles prepare the rows during the delay, which show the prior
			// value.
			return evaluated_transition_to(prior_value, final_value, 0.0, parameters.z, allocator)
		}
		evaluated_destroy(&final_value, allocator)
		return prior_value
	}
	if !prior.eases {
		// Values that read nothing but the style evaluate the same for
		// as long as the transition runs. Between two of them, a
		// transition whose first step is its final value shows nothing
		// else: they are equal, or one is no value, which nothing
		// blends with.
		fixed :=
			!transitioning_value_has_transition(&prior.value) &&
			style_value_dependencies(&prior.value.value) == {} &&
			style_value_dependencies(&self.value) == {}
		if fixed {
			first := evaluated_interpolate(prior_value, final_value, 0.0, allocator)
			defer evaluated_destroy(&first, allocator)
			if evaluated_equal(&first, &final_value) {
				evaluated_destroy(&prior_value, allocator)
				prior_destroy(prior)
				self.prior = nil
				return final_value
			}
		}
		prior.eases = true
	}
	eased := timing_solve(&prior.timing, t)
	return evaluated_transition_to(prior_value, final_value, eased, parameters.z, allocator)
}

@(require_results)
transitioning_value_has_transition :: proc(self: ^Transitioning_Value($V)) -> bool {
	return self.prior != nil
}

@(require_results)
transitioning_value_is_undefined :: proc(self: ^Transitioning_Value($V)) -> bool {
	return style_value_is_undefined(&self.value)
}

// Keeps every step that reads a key changed by `change` on the state from
// before it, so that a new transition starts from what this one shows.
@(private)
transitioning_value_retain_prior_global_state :: proc(self: ^Transitioning_Value($V), change: ^Global_State_Change) {
	style_value_retain_prior_global_state(&self.value, change)
	if self.prior != nil {
		transitioning_value_retain_prior_global_state(&self.prior.value, change)
	}
}

// Evaluates the value if it may have changed since `previous`, or copies
// `previous`.
//
// Takes ownership of `default`, which came from `allocator`. Returns memory
// from `allocator`; free it with `evaluated_destroy`.
@(require_results)
transitioning_value_evaluate_with_previous :: proc(
	self: ^Transitioning_Value($V),
	evaluation: Evaluation,
	parameters: ^Property_Evaluation_Parameters,
	default: $T,
	previous: ^Evaluated(T),
	allocator := context.allocator,
) -> Evaluated(T) {
	if needs_reevaluation(
		parameters,
		transitioning_value_has_transition(self),
		style_value_dependencies(&self.value),
		style_value_host_function_refs(&self.value),
		style_value_global_state_refs(&self.value),
	) {
		return transitioning_value_evaluate(self, evaluation, parameters, default, allocator)
	}
	default := default
	converted_value_destroy(&default, allocator)
	return evaluated_clone(previous, allocator)
}

// A deep copy, its prior chain included. Returns memory from `allocator`; free
// it with `transitioning_value_destroy`.
@(require_results)
transitioning_value_clone :: proc(
	self: ^Transitioning_Value($V),
	allocator := context.allocator,
) -> Transitioning_Value(V) {
	return Transitioning_Value(V) {
		value = style_value_clone(&self.value, allocator),
		prior = prior_clone(self.prior, allocator),
	}
}

// Writes `TransitioningValue { value: .., prior: .. }`, the prior chain
// included.
@(private)
transitioning_value_debug_format :: proc(b: ^strings.Builder, self: ^Transitioning_Value($V)) {
	strings.write_string(b, "TransitioningValue { value: ")
	style_value_debug_format(b, &self.value)
	strings.write_string(b, ", prior: ")
	if self.prior == nil {
		strings.write_string(b, "None }")
		return
	}
	strings.write_string(b, "Some(Prior { value: ")
	transitioning_value_debug_format(b, &self.prior.value)
	strings.write_string(b, ", timing: ")
	timing_debug_format(b, &self.prior.timing)
	strings.write_string(b, ", eases: ")
	strings.write_string(b, "true" if self.prior.eases else "false")
	strings.write_string(b, " }) }")
}

// The seconds of the start count from the origin of the system's clock.
@(private = "file")
timing_debug_format :: proc(b: ^strings.Builder, self: ^Timing) {
	strings.write_string(b, "Timing { start: ")
	support.write_rust_debug_maybe(b, self.start, proc(b: ^strings.Builder, start: time.Tick) {
		strings.write_string(b, "Instant { tv_sec: ")
		strings.write_i64(b, start._nsec / i64(time.Second))
		strings.write_string(b, ", tv_nsec: ")
		strings.write_i64(b, start._nsec % i64(time.Second))
		strings.write_string(b, " }")
	})
	strings.write_string(b, ", delay: ")
	support.write_rust_debug_duration(b, self.delay)
	strings.write_string(b, ", duration: ")
	support.write_rust_debug_duration(b, self.duration)
	strings.write_string(b, ", easing: UnitBezier { cx: ")
	support.write_rust_debug_f64(b, self.easing.cx)
	strings.write_string(b, ", bx: ")
	support.write_rust_debug_f64(b, self.easing.bx)
	strings.write_string(b, ", ax: ")
	support.write_rust_debug_f64(b, self.easing.ax)
	strings.write_string(b, ", cy: ")
	support.write_rust_debug_f64(b, self.easing.cy)
	strings.write_string(b, ", by: ")
	support.write_rust_debug_f64(b, self.easing.by)
	strings.write_string(b, ", ay: ")
	support.write_rust_debug_f64(b, self.easing.ay)
	strings.write_string(b, " } }")
}

// Frees the value, which came from `allocator`, and the prior chain, with its
// blocks' own allocator.
transitioning_value_destroy :: proc(self: ^Transitioning_Value($V), allocator := context.allocator) {
	style_value_destroy(&self.value, allocator)
	prior_destroy(self.prior)
	self^ = {}
}

// Returns a new block from `allocator`, or nil for nil.
@(private = "file")
@(require_results)
prior_clone :: proc(self: ^Prior($V), allocator := context.allocator) -> ^Prior(V) {
	if self == nil {
		return nil
	}
	clone := new(Prior(V), allocator)
	clone^ = Prior(V) {
		value     = transitioning_value_clone(&self.value, allocator),
		timing    = self.timing,
		eases     = self.eases,
		allocator = allocator,
	}
	return clone
}

// Frees the prior value and the block, both from the block's allocator. Nil is
// allowed.
@(private = "file")
prior_destroy :: proc(self: ^Prior($V)) {
	if self == nil {
		return
	}
	transitioning_value_destroy(&self.value, self.allocator)
	free(self, self.allocator)
}

// A value as the style sets it, and how it transitions.
//
// Free it with `transitionable_value_destroy`.
// derive(Wire)
Transitionable_Value :: struct($V: typeid) {
	value:   V, // Owned.
	options: Property_Transition,
}

// Type-erased access to the value and its transition options, for the code that
// `derive(PropertySet)` generates. Both borrow `self`.
@(require_results)
transitionable_value_as_property_field :: proc(
	self: ^Transitionable_Value($V),
) -> (
	Style_Value_Field,
	^Property_Transition,
) {
	return as_style_value_field(&self.value), &self.options
}

// The value, in transition from `prior` as `params` and the value's own
// options say. A value that `prior` already has, and that reads no changed
// global state, has nothing to transition to: it stays as `prior`, in the
// transition that is under way, if one is.
//
// Takes ownership of `prior`, which came from `allocator`. Returns memory
// from `allocator`; free it with `transitioning_value_destroy`.
@(require_results)
transitionable_value_transition :: proc(
	self: ^Transitionable_Value($V),
	params: ^Transition_Parameters,
	prior: Transitioning_Value(V),
	allocator := context.allocator,
) -> Transitioning_Value(V) {
	prior := prior
	state_only, reads_changed_state: bool
	if change, ok := &params.global_state_change.?; ok {
		transitioning_value_retain_prior_global_state(&prior, change)
		state_only = change.state_only
		reads_changed_state = style_value_transitions_on_global_state_change(
			&self.value,
			&change.changed_keys.sorted_set,
		)
	}
	if !reads_changed_state && (state_only || style_value_equal(&prior.value, &self.value)) {
		return prior
	}
	return transitioning_value_with_timing(
		style_value_clone(&self.value, allocator),
		prior,
		timing_for_merged(&self.options, params),
		allocator,
	)
}

// Returns memory from `allocator`; free it with `transitionable_value_destroy`.
@(require_results)
transitionable_value_clone :: proc(
	self: ^Transitionable_Value($V),
	allocator := context.allocator,
) -> Transitionable_Value(V) {
	return Transitionable_Value(V){value = style_value_clone(&self.value, allocator), options = self.options}
}

@(require_results)
transitionable_value_equal :: proc(a, b: ^Transitionable_Value($V)) -> bool {
	return style_value_equal(&a.value, &b.value) && a.options == b.options
}

// Writes `TransitionableValue { value: .., options: .. }`.
@(private)
transitionable_value_debug_format :: proc(b: ^strings.Builder, self: ^Transitionable_Value($V)) {
	strings.write_string(b, "TransitionableValue { value: ")
	style_value_debug_format(b, &self.value)
	strings.write_string(b, ", options: ")
	property_transition_debug_format(b, &self.options)
	strings.write_string(b, " }")
}

// Frees the value, which came from `allocator`.
transitionable_value_destroy :: proc(self: ^Transitionable_Value($V), allocator := context.allocator) {
	style_value_destroy(&self.value, allocator)
	self^ = {}
}

// What an overridable property's override reads: whether a formatted section
// sets a text color.
@(require_results)
formatted_section_has_text_color :: proc(self: ^Formatted_Section) -> bool {
	return self.text_color != nil
}

@(require_results)
format_expression_section_has_text_color :: proc(self: ^Format_Expression_Section) -> bool {
	return self.text_color != nil
}
