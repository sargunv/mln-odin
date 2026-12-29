package mln_style

import "core:strings"
import "mln:support"
import mln_wire "mln:wire"

// Maximum UTF-8 byte length of a projection name (excluding NUL terminator).
MAX_PROJECTION_NAME_LEN :: 127

@(private = "file")
MERCATOR_NAME :: "mercator"
@(private = "file")
VERTICAL_PERSPECTIVE_NAME :: "vertical-perspective"
@(private = "file")
GLOBE_NAME :: "globe"
@(private = "file")
IDENTITY_NAME :: "identity"

// The name of a map projection (or the style spec's `globe` preset).
//
// Built-in names (`mercator`, `vertical-perspective`, `globe`, `identity`)
// borrow static strings with zero allocation; custom namespaced names share a
// `^support.Shared_String`, so cloning is O(1).
//
// Names are equal by their text (`projection_name_equal`). Free one with
// `projection_name_destroy`.
//
// The zero value is the empty static name, which no projection has.
Projection_Name :: union #no_nil {
	Projection_Name_Static,
	Projection_Name_Shared, // Owned.
}

@(private = "file")
Projection_Name_Static :: distinct string
@(private = "file")
Projection_Name_Shared :: distinct ^support.Shared_String // Strong.

// The built-in names own nothing. Each is a constant of the union's variant, as
// Odin has no constants of a union: write `Projection_Name(PROJECTION_NAME_MERCATOR)`
// where nothing else says the type.

// Built-in Web Mercator projection (`"mercator"`).
PROJECTION_NAME_MERCATOR :: Projection_Name_Static(MERCATOR_NAME)
// Built-in spherical vertical perspective projection (`"vertical-perspective"`).
PROJECTION_NAME_VERTICAL_PERSPECTIVE :: Projection_Name_Static(VERTICAL_PERSPECTIVE_NAME)
// Style-spec globe preset (`"globe"`), which expands to
// `vertical-perspective` handing over to `mercator` between zoom 11 and 12.
PROJECTION_NAME_GLOBE :: Projection_Name_Static(GLOBE_NAME)
// Built-in identity planar projection (`"identity"`).
PROJECTION_NAME_IDENTITY :: Projection_Name_Static(IDENTITY_NAME)

// The name, borrowed from `self`.
@(require_results)
projection_name_as_str :: proc(self: ^Projection_Name) -> string {
	switch s in self {
	case Projection_Name_Static:
		return string(s)
	case Projection_Name_Shared:
		return support.shared_string_text((^support.Shared_String)(s))
	}
	return ""
}

// The name in quotes, escaped.
projection_name_debug_format :: proc(b: ^strings.Builder, self: ^Projection_Name) {
	support.write_rust_debug_str(b, projection_name_as_str(self))
}

projection_name_format :: proc(b: ^strings.Builder, self: ^Projection_Name) {
	strings.write_string(b, projection_name_as_str(self))
}

// Whether the names' texts are equal, static or shared.
@(require_results)
projection_name_equal :: proc(a, b: ^Projection_Name) -> bool {
	return projection_name_as_str(a) == projection_name_as_str(b)
}

// A built-in name as its static string; any other as a new shared copy of
// `name` from `allocator`. Free it with `projection_name_destroy`.
@(require_results)
projection_name_from_string :: proc(name: string, allocator := context.allocator) -> Projection_Name {
	switch name {
	case MERCATOR_NAME:
		return PROJECTION_NAME_MERCATOR
	case VERTICAL_PERSPECTIVE_NAME:
		return PROJECTION_NAME_VERTICAL_PERSPECTIVE
	case GLOBE_NAME:
		return PROJECTION_NAME_GLOBE
	case IDENTITY_NAME:
		return PROJECTION_NAME_IDENTITY
	}
	return Projection_Name_Shared(support.shared_string_create(name, allocator))
}

// The name as a string.
// impl(Wire)
projection_name_write :: proc(self: ^Projection_Name, w: ^mln_wire.Writer) {
	mln_wire.write_str(w, projection_name_as_str(self))
}

// A shared name's copy is from `context.allocator`.
// impl(Wire)
projection_name_read :: proc($T: typeid, r: ^mln_wire.Reader) -> (value: T, ok: bool) where T == Projection_Name {
	name := mln_wire.read_str(r) or_return
	return projection_name_from_string(name), true
}

// A static name as it is, a shared one with one more strong reference. Free it
// with `projection_name_destroy`.
@(require_results)
projection_name_clone :: proc(self: ^Projection_Name) -> Projection_Name {
	switch name in self {
	case Projection_Name_Static:
		return name
	case Projection_Name_Shared:
		return Projection_Name_Shared(support.arc_clone((^support.Shared_String)(name)))
	}
	return {}
}

// Releases a shared name's reference.
projection_name_destroy :: proc(self: ^Projection_Name) {
	if name, shared := self.(Projection_Name_Shared); shared {
		support.arc_release((^support.Shared_String)(name))
	}
	self^ = {}
}

// Whether `name` is one of the style-spec projection names allowed inside
// transitions and expressions (`mercator`, `vertical-perspective`, or the
// `globe` preset).
@(private, require_results)
is_interpolable_projection_name :: proc(name: string) -> bool {
	return name == MERCATOR_NAME || name == VERTICAL_PERSPECTIVE_NAME || name == GLOBE_NAME
}

// Whether `name` is a valid custom namespaced projection name: non-empty,
// at most `MAX_PROJECTION_NAME_LEN` UTF-8 bytes, free of NUL bytes, and
// containing a colon (such as `EPSG:3413`) or a dot (such as
// `org.maplibre.mlnrs.plugin.planar`).
@(private, require_results)
is_namespaced_projection_name :: proc(name: string) -> bool {
	return(
		len(name) != 0 &&
		len(name) <= MAX_PROJECTION_NAME_LEN &&
		strings.index_byte(name, 0) < 0 &&
		(strings.index_byte(name, ':') >= 0 || strings.index_byte(name, '.') >= 0) \
	)
}

// Whether `name` is allowed only as a plain constant `projection.type`
// (never inside an expression or transition): built-in `identity` or a
// custom namespaced name.
@(private, require_results)
is_plain_only_projection_name :: proc(name: string) -> bool {
	return name == IDENTITY_NAME || is_namespaced_projection_name(name)
}

// Whether `name` is any syntactically valid style-spec `projection.type`
// string.
@(private, require_results)
is_valid_projection_name :: proc(name: string) -> bool {
	return is_interpolable_projection_name(name) || is_plain_only_projection_name(name)
}

// The value of the style's `projection.type`: a single projection (`from ==
// to`), or a transition between two, matching the style spec's
// `[from, to, transition]: [string, string, number]`.
//
// Free it with `projection_definition_destroy`.
// derive(Wire)
Projection_Definition :: struct {
	from:       Projection_Name, // Owned.
	to:         Projection_Name, // Owned.
	transition: f64,
}

// `mercator` to `mercator`, transition 1.
@(require_results)
projection_definition_default :: proc() -> Projection_Definition { 	// lint: static-getter (the generated read starts from it)
	return {from = PROJECTION_NAME_MERCATOR, to = PROJECTION_NAME_MERCATOR, transition = 1.0}
}

// `name` to itself. Takes ownership of a `Projection_Name`; a string is copied
// as `projection_name_from_string` copies it, from `allocator`. Free it with
// `projection_definition_destroy`.
@(require_results)
projection_definition_make :: proc(
	name: $N,
	allocator := context.allocator,
) -> Projection_Definition where N == string ||
	N == Projection_Name {
	when N == string {
		name_ := projection_name_from_string(name, allocator)
	} else {
		name_ := name
	}
	return {from = projection_name_clone(&name_), to = name_, transition = 1.0}
}

// Takes ownership of a `Projection_Name`; a string is copied as
// `projection_name_from_string` copies it, from `allocator`. Free it with
// `projection_definition_destroy`.
@(require_results)
projection_definition_between :: proc(
	from: $F,
	to: $U,
	transition: f64,
	allocator := context.allocator,
) -> Projection_Definition where (F == string || F == Projection_Name) &&
	(U == string || U == Projection_Name) {
	when F == string {
		from_ := projection_name_from_string(from, allocator)
	} else {
		from_ := from
	}
	when U == string {
		to_ := projection_name_from_string(to, allocator)
	} else {
		to_ := to
	}
	return {from = from_, to = to_, transition = transition}
}

// The definition that draws this one at `zoom`, with the `globe` preset
// resolved: `globe` is `vertical-perspective` up to zoom 11 and `mercator`
// from zoom 12, blended in between. Free it with
// `projection_definition_destroy`.
@(require_results)
projection_definition_at_zoom :: proc(self: ^Projection_Definition, zoom: f64) -> Projection_Definition {
	GLOBE_TO_MERCATOR_START_ZOOM :: f64(11.0)
	GLOBE_TO_MERCATOR_END_ZOOM :: f64(12.0)
	if projection_name_as_str(&self.from) != GLOBE_NAME && projection_name_as_str(&self.to) != GLOBE_NAME {
		return projection_definition_clone(self)
	}
	globe_share :=
		1.0 -
		support.clamp_nan(
			(zoom - GLOBE_TO_MERCATOR_START_ZOOM) / (GLOBE_TO_MERCATOR_END_ZOOM - GLOBE_TO_MERCATOR_START_ZOOM),
			0.0,
			1.0,
		)
	share :: proc(end: ^Projection_Name, globe_share: f64) -> f64 {
		switch projection_name_as_str(end) {
		case GLOBE_NAME:
			return globe_share
		case VERTICAL_PERSPECTIVE_NAME:
			return 1.0
		}
		return 0.0
	}
	globe: f64
	if projection_name_equal(&self.from, &self.to) {
		globe = share(&self.from, globe_share)
	} else {
		globe = f64_interpolate(
			share(&self.from, globe_share),
			share(&self.to, globe_share),
			support.clamp_nan(self.transition, 0.0, 1.0),
		)
	}
	if globe >= 1.0 {
		return projection_definition_make(Projection_Name(PROJECTION_NAME_VERTICAL_PERSPECTIVE))
	}
	if globe <= 0.0 {
		return projection_definition_make(Projection_Name(PROJECTION_NAME_MERCATOR))
	}
	return projection_definition_between(
		Projection_Name(PROJECTION_NAME_VERTICAL_PERSPECTIVE),
		Projection_Name(PROJECTION_NAME_MERCATOR),
		1.0 - globe,
	)
}

// How far the definition is toward the sphere: 0 is flat, 1 is the sphere.
@(require_results)
projection_definition_transition_state :: proc(self: ^Projection_Definition) -> f64 {
	is_sphere :: proc(name: ^Projection_Name) -> bool {
		text := projection_name_as_str(name)
		return text == VERTICAL_PERSPECTIVE_NAME || text == GLOBE_NAME
	}
	if projection_name_equal(&self.from, &self.to) {
		return 1.0 if is_sphere(&self.from) else 0.0
	}
	// A transition past either end, from a literal or an overshooting
	// curve, holds at that end's projection.
	share := support.clamp_nan(self.transition, 0.0, 1.0)
	from_sphere, to_sphere := is_sphere(&self.from), is_sphere(&self.to)
	switch {
	case from_sphere && !to_sphere:
		return 1.0 - share
	case !from_sphere && to_sphere:
		return share
	case from_sphere && to_sphere:
		return 1.0
	}
	return 0.0
}

// The name for a single projection with transition 1, else
// `[from, to, transition]`. Returns memory from `allocator`; free it with
// `feature_value_destroy`.
@(require_results)
projection_definition_serialize :: proc(
	self: ^Projection_Definition,
	allocator := context.allocator,
) -> Feature_Value {
	if projection_name_equal(&self.from, &self.to) && self.transition == 1.0 {
		return strings.clone(projection_name_as_str(&self.from), allocator)
	}
	values := make([dynamic]Feature_Value, 0, 3, allocator)
	append(
		&values,
		strings.clone(projection_name_as_str(&self.from), allocator),
		strings.clone(projection_name_as_str(&self.to), allocator),
		self.transition,
	)
	return values
}

// Between two single projections, `self.from` to `to.to` at `t`; else from
// `mercator` to `vertical-perspective` at the stops' interpolated share of
// the globe. Free it with `projection_definition_destroy`.
// impl(Interpolate)
@(require_results)
projection_definition_interpolate :: proc(self, to: Projection_Definition, t: f64) -> Projection_Definition {
	self, to := self, to
	if projection_name_equal(&self.from, &self.to) && projection_name_equal(&to.from, &to.to) {
		return projection_definition_between(projection_name_clone(&self.from), projection_name_clone(&to.to), t)
	}
	// A stop that is already between two projections keeps its share of
	// the globe.
	return projection_definition_between(
		Projection_Name(PROJECTION_NAME_MERCATOR),
		Projection_Name(PROJECTION_NAME_VERTICAL_PERSPECTIVE),
		f64_interpolate(projection_definition_transition_state(&self), projection_definition_transition_state(&to), t),
	)
}

// Free it with `projection_definition_destroy`.
@(require_results)
projection_definition_clone :: proc(self: ^Projection_Definition) -> Projection_Definition {
	return {
		from = projection_name_clone(&self.from),
		to = projection_name_clone(&self.to),
		transition = self.transition,
	}
}

projection_definition_destroy :: proc(self: ^Projection_Definition) {
	projection_name_destroy(&self.from)
	projection_name_destroy(&self.to)
	self^ = {}
}

@(require_results)
projection_definition_equal :: proc(a, b: ^Projection_Definition) -> bool {
	return(
		projection_name_equal(&a.from, &b.from) &&
		projection_name_equal(&a.to, &b.to) &&
		a.transition == b.transition \
	)
}
