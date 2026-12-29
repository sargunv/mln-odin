package mln_third_party_i_overlay

// How an overlay finds the segments that a segment crosses or lies above:
// - `List`: in a list. Best for up to about 10,000 edges.
// - `Tree`: in a tree, which pays off for more.
// - `Frag`: crossings by the columns of a grid, for very many edges.
// - `Auto`: by the number of edges.
Strategy :: enum u8 {
	List,
	Tree,
	Frag,
	Auto,
}

// Represents the precision level used by the solver to determine the
// tolerance for snapping to the nearest edge ends.
//
// The precision determines a squared radius calculated as `2^value`, where
// `value` starts at `start` and increases in increments defined by
// `progression` in each iteration. The exponent is capped at `2 * (32 - 4)`
// for the `i32` integer engine, limiting the linear radius to `2^(32 - 4)`.
// This threshold is compared directly with squared distances; the
// corresponding linear radius is `sqrt(2^value)`.
//
// - `start`: The initial exponent value.
// - `progression`: The step size for incrementing the exponent in each
//   iteration.
Precision :: struct {
	// The initial exponent value for the squared-radius calculation.
	start:       int,
	// The amount by which the exponent increases in each iteration.
	progression: int,
}

// Absolute precision with no progression. (Squared radius remains at
// `2^0 = 1`)
PRECISION_ABSOLUTE :: Precision {
	start       = 0,
	progression = 0,
}

// High precision, with squared radius starting at `2^0 = 1` and doubling
// every loop.
PRECISION_HIGH :: Precision {
	start       = 0,
	progression = 1,
}

// Medium precision, with squared radius starting at `2^0 = 1` and quadrupling
// every loop.
PRECISION_MEDIUM :: Precision {
	start       = 0,
	progression = 2,
}

// Medium-low precision, with squared radius starting at `2^2 = 4` and
// quadrupling every loop.
PRECISION_MEDIUM_LOW :: Precision {
	start       = 2,
	progression = 2,
}

// Low precision, with squared radius starting at `2^2 = 4` and increasing by
// a factor of 8 every loop.
PRECISION_LOW :: Precision {
	start       = 2,
	progression = 3,
}

// Options for sorting on several threads. They change nothing: everything runs
// on the calling thread.
Multithread_Options :: struct {
	par_sort_min_size: int,
}

@(private = "file")
MULTITHREAD_OPTIONS_DEFAULT :: Multithread_Options {
	par_sort_min_size = 32768,
}

// The strategy and precision of an overlay's intersection splitting and fill
// sweep. `solver_auto` is the default.
Solver :: struct {
	strategy:       Strategy,
	precision:      Precision,
	multithreading: Maybe(Multithread_Options),
}

@(rodata)
solver_list := Solver {
	strategy       = .List,
	precision      = PRECISION_HIGH,
	multithreading = MULTITHREAD_OPTIONS_DEFAULT,
}

@(rodata)
solver_tree := Solver {
	strategy       = .Tree,
	precision      = PRECISION_HIGH,
	multithreading = MULTITHREAD_OPTIONS_DEFAULT,
}

@(rodata)
solver_frag := Solver {
	strategy       = .Frag,
	precision      = PRECISION_HIGH,
	multithreading = MULTITHREAD_OPTIONS_DEFAULT,
}

@(rodata)
solver_auto := Solver {
	strategy       = .Auto,
	precision      = PRECISION_HIGH,
	multithreading = MULTITHREAD_OPTIONS_DEFAULT,
}

@(private = "file")
SOLVER_MAX_SPLIT_LIST_COUNT :: 2_000
@(private = "file")
SOLVER_MIN_FRAGMENT_COUNT :: 32_000
@(private = "file")
SOLVER_MAX_FILL_LIST_COUNT :: 8_000

@(private)
solver_with_precision :: proc(precision: Precision) -> Solver {
	return solver_with_strategy_and_precision(.Auto, precision)
}

@(private)
solver_with_strategy_and_precision :: proc(strategy: Strategy, precision: Precision) -> Solver {
	return {strategy = strategy, precision = precision, multithreading = MULTITHREAD_OPTIONS_DEFAULT}
}

// Whether to split intersections with the list solver.
@(private)
solver_is_list_split :: proc(self: ^Solver, segments: []Segment($C)) -> bool {
	switch self.strategy {
	case .List:
		return true
	case .Tree, .Frag:
		return false
	case .Auto:
		return len(segments) < SOLVER_MAX_SPLIT_LIST_COUNT
	}
	return false
}

// Whether to split intersections with the fragment solver.
@(private)
solver_is_fragmentation_required :: proc(self: ^Solver, segments: []Segment($C)) -> bool {
	return len(segments) > SOLVER_MIN_FRAGMENT_COUNT || self.strategy == .Frag
}

// Whether the fill sweep keeps its segments in a list rather than a tree.
@(private)
solver_is_list_fill :: proc(self: ^Solver, segments: []Segment($C)) -> bool {
	switch self.strategy {
	case .List:
		return true
	case .Tree, .Frag:
		return false
	case .Auto:
		return len(segments) < SOLVER_MAX_FILL_LIST_COUNT
	}
	return false
}
