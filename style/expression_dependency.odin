package mln_style

import "core:strings"
import "mln:support"

// What an expression reads: its inputs (`Dependencies`), the global state
// it names, and the feature properties it reads.

// An input that an expression can read.
Dependency :: enum {
	// The feature: its properties, id, geometry or state.
	Feature,
	// An image of the style.
	Image,
	// The zoom level.
	Zoom,
	// Binds a variable ("let").
	Bind,
	// Reads a bound variable ("var").
	Var,
	// Overrides a property for a section of formatted text.
	Override,
	// The elevation that a DEM tile gives.
	Elevation,
	// The style's global state ("global-state").
	Global_State,
	// Feature state ("feature-state"). Always set along with `.Feature`.
	Feature_State,
	// Inputs that only some properties provide while they evaluate:
	// "heatmap-density", "line-progress" and "accumulated".
	Property_Input,
	// Camera and viewport state (pitch, bearing, center, scale, etc.).
	Camera,
	// Host-owned external state (e.g. platform font scale) invalidated via
	// the map API.
	Host,
	// The canonical tile ID.
	Tile,
	// The symbol whose placement a symbol layer's filter decides
	// ("distance-from-camera"), which no other expression has. Always set
	// along with `.Camera`.
	Symbol,
}

// The inputs an expression depends on.
Dependencies :: distinct bit_set[Dependency;u32]

// The dependencies that an external dynamic expression function may declare.
DEPENDENCIES_DYNAMIC_CAPABILITIES :: Dependencies{.Camera, .Host, .Tile, .Feature}

// Writes `None`, or the inputs' names joined by `|` (`Feature|Zoom`).
dependencies_format :: proc(b: ^strings.Builder, self: Dependencies) {
	@(static, rodata)
	names := [Dependency]string {
		.Feature        = "Feature",
		.Image          = "Image",
		.Zoom           = "Zoom",
		.Bind           = "Bind",
		.Var            = "Var",
		.Override       = "Override",
		.Elevation      = "Elevation",
		.Global_State   = "GlobalState",
		.Feature_State  = "FeatureState",
		.Property_Input = "PropertyInput",
		.Camera         = "Camera",
		.Host           = "Host",
		.Tile           = "Tile",
		.Symbol         = "Symbol",
	}
	if self == {} {
		strings.write_string(b, "None")
		return
	}
	first := true
	for dependency in self {
		if !first {
			strings.write_byte(b, '|')
		}
		strings.write_string(b, names[dependency])
		first = false
	}
}

// The string a call's first argument is, if it is a literal string. Borrows
// `compound`.
@(private = "file")
first_literal_string :: proc(compound: ^Compound_Expression) -> (s: string, ok: bool) {
	args := compound.args
	if len(args) == 0 {
		return
	}
	value := expr_literal_value(&args[0])
	if value == nil {
		return
	}
	return value.(string)
}

// Inserts a copy of `name`, from `refs`'s allocator, which for a zero set is
// `context.allocator`, as its items' array is.
@(private = "file")
insert_ref :: proc(refs: ^Sorted_Set(string), name: string) {
	allocator := refs.allocator if refs.allocator.procedure != nil else context.allocator
	sorted_set_insert(refs, strings.clone(name, allocator))
}

// Collects the names of the global-state properties that "global-state"
// expressions in the given expression tree read. Inserts copies from `refs`'s
// allocator.
collect_global_state_refs :: proc(expression: ^Expr, refs: ^Sorted_Set(string)) {
	if !expr_has(expression, .Global_State) {
		return
	}
	compound := expr_as_compound(expression)
	if compound != nil && compound.overload.role == .Global_State {
		// The property name argument is enforced to be a string literal
		// at parse time.
		if s, ok := first_literal_string(compound); ok {
			insert_ref(refs, s)
		}
		return
	}
	children := expr_children(expression)
	for child in expr_children_next(&children) {
		collect_global_state_refs(child, refs)
	}
}

// Whether any of the global-state keys referenced by an expression is among
// the changed keys. A null set on either side means "unknown" and is
// conservatively treated as a match.
@(require_results)
global_state_refs_intersect :: proc(refs, changed_keys: ^Sorted_Set(string)) -> bool {
	if refs == nil || changed_keys == nil {
		return true
	}
	for key in sorted_set_iter(refs) {
		if sorted_set_contains(changed_keys, key) {
			return true
		}
	}
	return false
}

// Collects the names of the host-dependent expression functions that the given
// expression tree calls. Inserts copies from `refs`'s allocator.
collect_host_function_refs :: proc(expression: ^Expr, refs: ^Sorted_Set(string)) {
	if !expr_has(expression, .Host) {
		return
	}
	compound := expr_as_compound(expression)
	if compound != nil && .Host in compound.overload.dependencies {
		insert_ref(refs, overload_name(compound.overload))
	}
	children := expr_children(expression)
	for child in expr_children_next(&children) {
		collect_host_function_refs(child, refs)
	}
}

// Whether any of the host-dependent function names referenced by an expression
// is among the invalidated names. nil on either side means "all/unknown"
// and conservatively matches.
@(require_results)
host_function_refs_intersect :: proc(refs, invalidated_names: ^Sorted_Set(string)) -> bool {
	if refs == nil || invalidated_names == nil {
		return true
	}
	for name in sorted_set_iter(refs) {
		if sorted_set_contains(invalidated_names, name) {
			return true
		}
	}
	return false
}

// The property keys `expression` reads, sorted and without
// duplicates, if they and the geometry type are all it reads of a feature:
// not its id, its geometry, its feature state, all its properties or a key
// it computes. The expression then gives features with the same geometry
// type and the same values under those keys the same result.
//
// Returns memory from `allocator`: the slice and its strings.
@(require_results)
feature_property_keys :: proc(expression: ^Expr, allocator := context.allocator) -> (keys: []string, ok: bool) {
	found := make([dynamic]string, allocator)
	if !collect_feature_property_keys(expression, &found) {
		for key in found {
			delete(key, allocator)
		}
		delete(found)
		return {}, false
	}
	support.sort_unstable(found[:])
	// Frees the repeated keys.
	kept := 0
	for key in found {
		if kept > 0 && found[kept - 1] == key {
			delete(key, allocator)
			continue
		}
		found[kept] = key
		kept += 1
	}
	resize(&found, kept)
	shrink(&found)
	return found[:], true
}

// Appends the keys `expression` reads to `keys` (copies from its
// allocator); false when the expression reads more of a feature than its
// properties' values and its geometry type.
@(private = "file")
collect_feature_property_keys :: proc(expression: ^Expr, keys: ^[dynamic]string) -> bool {
	#partial switch e in &expression.node {
	case ^Within, ^Distance, ^Format_Section_Override:
		return false
	case ^Compound_Expression:
		overload := e.overload
		if .Feature in overload.dependencies {
			#partial switch overload.role {
			case .Feature_Property:
				key := first_literal_string(e) or_return
				append(keys, strings.clone(key, keys.allocator))
			case .Geometry_Type:
			case:
				return false
			}
		}
	}
	children := expr_children(expression)
	for child in expr_children_next(&children) {
		collect_feature_property_keys(child, keys) or_return
	}
	return true
}
