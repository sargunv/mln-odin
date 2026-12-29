#+test
#+private file
package mln_style

import "base:runtime"
import "core:math"
import "core:strings"
import "core:testing"
import "mln:support"
import "mln:support/testkit"
import mln_wire "mln:wire"

@(test)
types__rotation__tests__angles_wrap_into_0_to_360 :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, rotation_make(370.0).angle, 10.0)
	testing.expect_value(t, rotation_make(-10.0).angle, 350.0)
	testing.expect_value(t, rotation_make(360.0).angle, 0.0)
}

@(test)
types__rotation__tests__interpolates_the_short_way :: proc(t: ^testing.T) {
	testkit.begin(t)
	for pair in ([?][2]f64{{350.0, 10.0}, {10.0, 350.0}, {42.0, -42.0}}) {
		from, to := pair[0], pair[1]
		r := rotation_interpolate(rotation_make(from), rotation_make(to), 0.5)
		testing.expectf(t, r.angle == 0.0, "%v to %v", from, to)
	}
}

// Differential tests. The oracle that wrote the hashes and the texts is not in
// this tree; it takes the sine and the cosine of an angle together, since each
// alone can round differently.

FNV_OFFSET :: u64(0xcbf29ce484222325)

fnv_u64 :: proc(hash_: ^u64, value: u64) {
	bytes_ := transmute([8]u8)u64le(value)
	for b in bytes_ {
		hash_^ = (hash_^ ~ u64(b)) * 0x100000001b3
	}
}

SEED :: u64(0x9e3779b97f4a7c15)

// The oracle's xorshift64.
rng_next :: proc(state: ^u64) -> u64 {
	state^ ~= state^ << 13
	state^ ~= state^ >> 7
	state^ ~= state^ << 17
	return state^
}

// Hashes the bits, every NaN as one.
fnv_f64 :: proc(hash_: ^u64, value: f64) {
	fnv_u64(hash_, 0x7ff8000000000000 if math.is_nan(value) else transmute(u64)value)
}

// In [0, 1).
rng_unit :: proc(state: ^u64) -> f64 {
	return f64(rng_next(state) >> 11) / 9_007_199_254_740_992.0
}

@(test)
port__types__rotation__random_rotations_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	state := SEED
	hash_ := FNV_OFFSET
	scales := [3]f64{360.0, 1e4, 1e18}
	for i in 0 ..< 100_000 {
		scale := scales[i % 3]
		a := rotation_make((rng_unit(&state) - 0.5) * scale)
		b := rotation_from_f64((rng_unit(&state) - 0.5) * scale)
		fnv_f64(&hash_, a.angle)
		fnv_f64(&hash_, rotation_interpolate(a, b, rng_unit(&state) * 1.5 - 0.25).angle)
	}
	testing.expect_value(t, hash_, 0xbd8b361d36228869)
}

// Tests of types_projection_definition.odin.

fnv_string :: proc(hash_: ^u64, s: string) {
	for i in 0 ..< len(s) {
		hash_^ = (hash_^ ~ u64(s[i])) * 0x100000001b3
	}
	hash_^ = (hash_^ ~ 0xff) * 0x100000001b3
}

// Hashes the definition and frees it.
fnv_definition :: proc(hash_: ^u64, p: Projection_Definition) {
	p := p
	fnv_string(hash_, projection_name_as_str(&p.from))
	fnv_string(hash_, projection_name_as_str(&p.to))
	fnv_f64(hash_, p.transition)
	projection_definition_destroy(&p)
}

// Every pair of names, a shared one included, at transitions in and out of
// range: at zooms around the preset's, their share of the sphere, their JSON
// form and their blends.
@(test)
port__types__projection_definition__definitions_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	names := [?]string{"mercator", "vertical-perspective", "globe", "identity", "EPSG:3413"}
	transitions := [?]f64{0.0, 0.25, 0.75, 1.0, -0.5, 1.5, math.nan_f64()}
	zooms := [?]f64{0.0, 11.0, 11.25, 11.5, 12.0, 20.0, math.nan_f64()}
	all: [dynamic]Projection_Definition
	defer {
		support.destroy_list(&all, projection_definition_destroy)
	}
	append(&all, projection_definition_default())
	for from in names {
		append(&all, projection_definition_make(from))
		for to in names {
			for transition in transitions {
				append(&all, projection_definition_between(from, to, transition))
			}
		}
	}
	testing.expect_value(t, len(all), 181)
	hash_ := FNV_OFFSET
	for &p in all {
		fnv_definition(&hash_, projection_definition_clone(&p))
		fnv_f64(&hash_, projection_definition_transition_state(&p))
		for zoom in zooms {
			fnv_definition(&hash_, projection_definition_at_zoom(&p, zoom))
		}
		// The oracle's shape of the JSON.
		value := projection_definition_serialize(&p, context.temp_allocator)
		if items, ok := value.([dynamic]Feature_Value); ok {
			from, from_ok := items[0].(string)
			to, to_ok := items[1].(string)
			_, transition_ok := items[2].(f64)
			testing.expect(t, len(items) == 3 && from_ok && to_ok && transition_ok)
			testing.expect(t, from == projection_name_as_str(&p.from) && to == projection_name_as_str(&p.to))
			fnv_string(&hash_, "([(((")
		} else {
			name, is_string := value.(string)
			testing.expect(t, is_string && name == projection_name_as_str(&p.from))
			fnv_string(&hash_, "(")
		}
		for &q in all {
			fnv_definition(&hash_, projection_definition_interpolate(p, q, 0.375))
		}
	}
	testing.expect_value(t, hash_, 0x38838d9e5ef1e05c)
}

@(test)
port__types__projection_definition__names_share_or_borrow_their_text :: proc(t: ^testing.T) {
	testkit.begin(t)
	// Built-in names allocate nothing, and a clone of a custom one shares it.
	{
		context.allocator = runtime.panic_allocator()
		for name in ([]string{"mercator", "vertical-perspective", "globe", "identity"}) {
			built_in := projection_name_from_string(name)
			testing.expect_value(t, projection_name_as_str(&built_in), name)
			projection_name_destroy(&built_in)
		}
	}
	custom := projection_name_from_string("a:b")
	clone := projection_name_clone(&custom)
	testing.expect(t, raw_data(projection_name_as_str(&clone)) == raw_data(projection_name_as_str(&custom)))
	projection_name_destroy(&custom)
	testing.expect_value(t, projection_name_as_str(&clone), "a:b")
	b := strings.builder_make(context.temp_allocator)
	projection_name_debug_format(&b, &clone)
	projection_name_format(&b, &clone)
	testing.expect_value(t, strings.to_string(b), `"a:b"a:b`)
	default_ := Projection_Name(PROJECTION_NAME_MERCATOR)
	testing.expect(t, !projection_name_equal(&clone, &default_))

	definition := projection_definition_between(clone, "globe", 0.5) // takes `clone`
	defer projection_definition_destroy(&definition)
	w := mln_wire.writer_make()
	defer mln_wire.writer_destroy(&w)
	wire_write(&definition, &w)
	r := mln_wire.Reader {
		bytes = w.bytes[:],
	}
	read, ok := wire_read(Projection_Definition, &r)
	defer projection_definition_destroy(&read)
	testing.expect(t, ok && projection_definition_equal(&read, &definition))
	other := read
	other.transition = 0.25
	testing.expect(t, !projection_definition_equal(&other, &definition))
	other = read
	other.to = PROJECTION_NAME_MERCATOR
	testing.expect(t, !projection_definition_equal(&other, &definition))
	other = read
	other.from = PROJECTION_NAME_MERCATOR
	testing.expect(t, !projection_definition_equal(&other, &definition))
}

@(test)
port__types__projection_definition__which_names_are_valid :: proc(t: ^testing.T) {
	testkit.begin(t)
	dots := strings.repeat(".", MAX_PROJECTION_NAME_LEN + 1, context.temp_allocator)
	cases := [?]struct {
		name:                     string,
		interpolable, namespaced: bool,
		plain_only, valid:        bool,
	} {
		{"mercator", true, false, false, true},
		{"vertical-perspective", true, false, false, true},
		{"globe", true, false, false, true},
		{"identity", false, false, true, true},
		{"EPSG:3413", false, true, true, true},
		{"org.maplibre", false, true, true, true},
		{"", false, false, false, false},
		{"albers", false, false, false, false},
		{"a:\x00", false, false, false, false},
		{dots[:MAX_PROJECTION_NAME_LEN], false, true, true, true},
		{dots, false, false, false, false},
	}
	testing.expect_value(t, MAX_PROJECTION_NAME_LEN, 127)
	for c in cases {
		testing.expectf(t, is_interpolable_projection_name(c.name) == c.interpolable, "%q", c.name)
		testing.expectf(t, is_namespaced_projection_name(c.name) == c.namespaced, "%q", c.name)
		testing.expectf(t, is_plain_only_projection_name(c.name) == c.plain_only, "%q", c.name)
		testing.expectf(t, is_valid_projection_name(c.name) == c.valid, "%q", c.name)
	}
}
