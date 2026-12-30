#+test
#+private file
package mln_support

import "base:intrinsics"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "mln:support/testkit"

// The inputs below are rebuilt bit for bit from their seeds
// (testdata/README.md); the golden file holds FNV-1a-64 hashes of the oracle's
// results over them.

fnv_float :: proc(h: ^u64, v: $F) {
	when F == f64 {
		fnv_u64(h, 0x7ff8_0000_0000_0000 if v != v else transmute(u64)v)
	} else {
		fnv_u32(h, 0x7fc0_0000 if v != v else transmute(u32)v)
	}
}

seed :: proc(name, ty: string) -> u64 {
	h := FNV_OFFSET
	fnv_bytes(&h, transmute([]u8)ty)
	fnv_bytes(&h, {':'})
	fnv_bytes(&h, transmute([]u8)name)
	return h
}

Golden_Row :: struct {
	count: int,
	hash:  u64,
}

// The golden rows by "<ty> <name>" ("f64 sin", "int cast_f64_i8"), in temp
// memory.
load_golden :: proc(t: ^testing.T) -> (rows: map[string]Golden_Row, ok: bool) {
	path := testkit.package_file("testdata/numeric_libm.golden")
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return
	}
	rows = make(map[string]Golden_Row, context.temp_allocator)
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		if len(line) == 0 || line[0] == '#' {
			continue
		}
		f := strings.split(line, "\t", context.temp_allocator)
		switch f[0] {
		case "fn":
			count, _ := strconv.parse_int(f[3])
			hash, _ := strconv.parse_u64(f[4], 16)
			rows[strings.concatenate({f[1], " ", f[2]}, context.temp_allocator)] = {count, hash}
		case "int":
			count, _ := strconv.parse_int(f[2])
			hash, _ := strconv.parse_u64(f[3], 16)
			rows[strings.concatenate({"int ", f[1]}, context.temp_allocator)] = {count, hash}
		}
	}
	return rows, true
}

expect_row :: proc(
	t: ^testing.T,
	rows: map[string]Golden_Row,
	key: string,
	count: int,
	hash_: u64,
	bits_vary := false, // Whether other systems than macOS give other bits.
	loc := #caller_location,
) {
	row, found := rows[key]
	if !testing.expectf(t, found, "%s: no golden row", key, loc = loc) {
		return
	}
	testing.expectf(t, row.count == count, "%s: %d inputs, golden has %d", key, count, row.count, loc = loc)
	equal := testkit.golden_hash(hash_, row.hash, loc) if bits_vary else hash_ == row.hash
	testing.expectf(t, equal, "%s: results differ from Rust's", key, loc = loc)
}

special_f64_inputs :: proc() -> []f64 {
	@(static, rodata)
	inputs := [?]f64 {
		0.0,
		-0.0,
		1.0,
		-1.0,
		0.5,
		-0.5,
		2.0,
		-2.0,
		3.0,
		math.INF_F64,
		math.NEG_INF_F64,
		0h7ff8_0000_0000_0000, // f64::NAN
		0h0010_0000_0000_0000, // f64::MIN_POSITIVE
		0h0000_0000_0000_0001,
		0h7fef_ffff_ffff_ffff, // f64::MAX
		math.PI,
		math.PI / 2,
		1e-300,
		2.5,
		-2.5,
		0.49999999999999994,
		4503599627370497.0,
	}
	return inputs[:]
}

// Returns temp memory: tests run on several threads, so no shared table.
special_f32_inputs :: proc() -> []f32 {
	f64_inputs := special_f64_inputs()
	inputs := make([]f32, len(f64_inputs), context.temp_allocator)
	for x, i in f64_inputs {
		inputs[i] = f32(x)
	}
	return inputs
}

gen_float :: proc(r: ^Rng, $F: typeid, elo, ehi: i32, signed: bool) -> F {
	when F == f64 {
		if rng_below(r, 8) == 0 {
			return transmute(f64)rng_next(r)
		}
		e := elo + i32(rng_below(r, u64(ehi - elo + 1)))
		mant := rng_next(r) >> 12
		sign := u64(1) << 63 if signed && rng_below(r, 2) == 1 else 0
		return transmute(f64)(sign | (u64(e + 1023) << 52) | mant)
	} else {
		if rng_below(r, 8) == 0 {
			return transmute(f32)u32(rng_next(r) >> 32)
		}
		e := elo + i32(rng_below(r, u64(ehi - elo + 1)))
		mant := u32(rng_next(r) >> 41)
		sign := u32(1) << 31 if signed && rng_below(r, 2) == 1 else 0
		return transmute(f32)(sign | (u32(e + 127) << 23) | mant)
	}
}

Unary :: struct {
	name:     string,
	elo, ehi: i32,
	signed:   bool,
}

unary := [?]Unary {
	{"sin", -30, 30, true},
	{"cos", -30, 30, true},
	{"tan", -30, 30, true},
	{"asin", -30, -1, true},
	{"acos", -30, -1, true},
	{"atan", -30, 60, true},
	{"sinh", -30, 9, true},
	{"cosh", -30, 9, true},
	{"tanh", -30, 9, true},
	{"asinh", -30, 30, true},
	{"acosh", 0, 30, false},
	{"atanh", -30, -1, true},
	{"ln", -126, 127, false},
	{"log2", -126, 127, false},
	{"log10", -126, 127, false},
	{"exp", -30, 6, true},
	{"exp2", -30, 6, true},
	{"exp_m1", -30, 6, true},
	{"ln_1p", -30, 10, true},
	{"sqrt", -126, 127, false},
	{"cbrt", -126, 127, true},
	{"floor", -10, 30, true},
	{"ceil", -10, 30, true},
	{"trunc", -10, 30, true},
	{"round", -10, 30, true},
	{"fract", -10, 30, true},
	{"abs", -126, 127, true},
	{"signum", -126, 127, true},
	{"to_degrees", -30, 30, true},
	{"to_radians", -30, 30, true},
	{"next_up", -126, 127, true},
	{"next_down", -126, 127, true},
}

Binary :: struct {
	name:               string,
	xlo, xhi, ylo, yhi: i32,
}

binary := [?]Binary {
	{"atan2", -30, 30, -30, 30},
	{"powf", -10, 10, -5, 6},
	{"hypot", -60, 60, -60, 60},
	{"copysign", -30, 30, -30, 30},
	{"max", -3, 3, -3, 3},
	{"min", -3, 3, -3, 3},
	{"rem", -10, 60, -10, 30},
	{"rem_euclid", -10, 60, -10, 30},
	{"div_euclid", -10, 60, -10, 30},
	{"midpoint", -126, 127, -126, 127},
	{"log", -126, 127, -5, 5},
}

// What numeric.odin says to call for each f64 function.
port_unary_f64 :: proc(name: string, x: f64) -> f64 {
	switch name {
	case "sin":
		return math.sin(x)
	case "cos":
		return math.cos(x)
	case "tan":
		return tan(x)
	case "asin":
		return asin(x)
	case "acos":
		return acos(x)
	case "atan":
		return atan(x)
	case "sinh":
		return sinh(x)
	case "cosh":
		return cosh(x)
	case "tanh":
		return tanh(x)
	case "asinh":
		return asinh(x)
	case "acosh":
		return acosh(x)
	case "atanh":
		return 0.5 * log1p((2.0 * x) / (1.0 - x))
	case "ln":
		return ln(x)
	case "log2":
		return log2(x)
	case "log10":
		return log10(x)
	case "exp":
		return math.exp(x)
	case "exp2":
		return exp2(x)
	case "exp_m1":
		return expm1(x)
	case "ln_1p":
		return log1p(x)
	case "sqrt":
		return math.sqrt(x)
	case "cbrt":
		return cbrt(x)
	case "floor":
		return floor(x)
	case "ceil":
		return ceil(x)
	case "trunc":
		return trunc(x)
	case "round":
		return round(x)
	case "fract":
		return x - trunc(x)
	case "abs":
		return abs(x)
	case "signum":
		return signum(x)
	case "to_degrees":
		return math.to_degrees(x)
	case "to_radians":
		return math.to_radians(x)
	case "next_up":
		return next_up(x)
	case "next_down":
		return next_down(x)
	}
	return 0
}

port_unary_f32 :: proc(name: string, x: f32) -> f32 {
	switch name {
	case "sin":
		return math.sin(x)
	case "cos":
		return math.cos(x)
	case "tan":
		return tan(x)
	case "asin":
		return asin(x)
	case "acos":
		return acos(x)
	case "atan":
		return atan(x)
	case "sinh":
		return sinh(x)
	case "cosh":
		return cosh(x)
	case "tanh":
		return tanh(x)
	case "asinh":
		return asinh(x)
	case "acosh":
		return acosh(x)
	case "atanh":
		return 0.5 * log1p((2.0 * x) / (1.0 - x))
	case "ln":
		return ln(x)
	case "log2":
		return log2(x)
	case "log10":
		return log10(x)
	case "exp":
		return math.exp(x)
	case "exp2":
		return exp2(x)
	case "exp_m1":
		return expm1(x)
	case "ln_1p":
		return log1p(x)
	case "sqrt":
		return math.sqrt(x)
	case "cbrt":
		return cbrt(x)
	case "floor":
		return floor(x)
	case "ceil":
		return ceil(x)
	case "trunc":
		return trunc(x)
	case "round":
		return round(x)
	case "fract":
		return x - trunc(x)
	case "abs":
		return abs(x)
	case "signum":
		return signum(x)
	case "to_degrees":
		return math.to_degrees(x)
	case "to_radians":
		return math.to_radians(x)
	case "next_up":
		return next_up(x)
	case "next_down":
		return next_down(x)
	}
	return 0
}

port_binary :: proc(name: string, x, y: $F) -> F {
	switch name {
	case "atan2":
		return atan2(x, y)
	case "powf":
		return math.pow(x, y)
	case "hypot":
		return hypot(x, y)
	case "copysign":
		return math.copy_sign(x, y)
	case "max":
		return max_num(x, y)
	case "min":
		return min_num(x, y)
	case "rem":
		return math.mod(x, y)
	case "rem_euclid":
		return rem_euclid(x, y)
	case "div_euclid":
		return div_euclid(x, y)
	case "midpoint":
		return midpoint(x, y)
	case "log":
		return ln(x) / ln(y)
	}
	return 0
}

// Hashes `name` over the oracle's inputs; with `core_math`, core:math's form of
// a function that math.odin has.
float_method_hash :: proc($F: typeid, name: string, core_math := false) -> (count: int, hash_: u64) {
	ty := "f64" when F == f64 else "f32"
	hash_ = FNV_OFFSET
	specials: []F
	when F == f64 {
		specials = special_f64_inputs()
	} else {
		specials = special_f32_inputs()
	}
	r := Rng{seed(name, ty)}
	for u in unary {
		if u.name != name {
			continue
		}
		lo, hi := u.elo, u.ehi
		when F == f32 {
			lo, hi = clamp(lo, -126, 127), clamp(hi, -126, 127)
		}
		apply :: proc(name: string, x: F, core_math: bool) -> F {
			if core_math {
				return core_math_unary(name, x)
			}
			when F == f64 {return port_unary_f64(name, x)} else {return port_unary_f32(name, x)}
		}
		for x in specials {
			fnv_float(&hash_, apply(name, x, core_math))
			count += 1
		}
		for _ in 0 ..< 20_000 {
			fnv_float(&hash_, apply(name, gen_float(&r, F, lo, hi, u.signed), core_math))
			count += 1
		}
		return
	}
	for b in binary {
		if b.name != name {
			continue
		}
		for x in specials {
			for y in specials {
				fnv_float(&hash_, port_binary(name, x, y))
				count += 1
			}
		}
		for _ in 0 ..< 20_000 {
			x := gen_float(&r, F, b.xlo, b.xhi, true)
			y := gen_float(&r, F, b.ylo, b.yhi, true)
			// lint: core-math (the test shows that this form gives other bits)
			fnv_float(&hash_, math.atan2(x, y) if core_math else port_binary(name, x, y))
			count += 1
		}
		return
	}
	switch name {
	case "powi":
		exps := [?]i32{0, 1, -1, 2, -2, 3, 31, -31, max(i32), min(i32)}
		for x in specials {
			for e in exps {
				fnv_float(&hash_, powi(x, e))
				count += 1
			}
		}
		for _ in 0 ..< 20_000 {
			x := gen_float(&r, F, -10, 10, true)
			e := i32(rng_below(&r, 81)) - 40
			fnv_float(&hash_, powi(x, e))
			count += 1
		}
	case "mul_add":
		for x in specials {
			for y in specials {
				fnv_float(&hash_, intrinsics.fused_mul_add(x, y, 1))
				count += 1
			}
		}
		for _ in 0 ..< 20_000 {
			x := gen_float(&r, F, -30, 30, true)
			a := gen_float(&r, F, -30, 30, true)
			b := gen_float(&r, F, -30, 30, true)
			fnv_float(&hash_, intrinsics.fused_mul_add(x, a, b))
			count += 1
		}
	case "clamp":
		for x in specials {
			fnv_float(&hash_, clamp_nan(x, -0.0, 0.0))
			fnv_float(&hash_, clamp_nan(x, 0.0, 1.0))
			count += 2
		}
		for _ in 0 ..< 20_000 {
			x := gen_float(&r, F, -3, 3, true)
			lo := gen_float(&r, F, -3, 3, true)
			hi := gen_float(&r, F, -3, 3, true)
			if lo != lo || hi != hi {
				lo, hi = -1, 1
			}
			if lo > hi {
				lo, hi = hi, lo
			}
			fnv_float(&hash_, clamp_nan(x, lo, hi))
			count += 1
		}
	}
	return
}

// core:math's own forms of the functions that math.odin has.
// lint: core-math (the test shows that these forms give other bits)
core_math_unary :: proc(name: string, x: $F) -> F {
	switch name {
	case "tan":
		return math.tan(x)
	case "asin":
		return math.asin(x)
	case "acos":
		return math.acos(x)
	case "atan":
		return math.atan(x)
	case "sinh":
		return math.sinh(x)
	case "cosh":
		return math.cosh(x)
	case "tanh":
		return math.tanh(x)
	case "asinh":
		return math.asinh(x)
	case "acosh":
		return math.acosh(x)
	case "atanh":
		return math.atanh(x)
	case "ln":
		return math.ln(x)
	case "log2":
		return math.log2(x)
	case "log10":
		return math.log10(x)
	case "ln_1p":
		return math.log1p(x)
	case "cbrt":
		return math.cbrt(x)
	}
	return 0
}

float_methods := [?]string {
	"sin",
	"cos",
	"tan",
	"asin",
	"acos",
	"atan",
	"sinh",
	"cosh",
	"tanh",
	"asinh",
	"acosh",
	"atanh",
	"ln",
	"log2",
	"log10",
	"exp",
	"exp2",
	"exp_m1",
	"ln_1p",
	"sqrt",
	"cbrt",
	"floor",
	"ceil",
	"trunc",
	"round",
	"fract",
	"abs",
	"signum",
	"to_degrees",
	"to_radians",
	"next_up",
	"next_down",
	"atan2",
	"powf",
	"hypot",
	"copysign",
	"max",
	"min",
	"rem",
	"rem_euclid",
	"div_euclid",
	"midpoint",
	"log",
	"powi",
	"mul_add",
	"clamp",
}

// Those of them whose bits other systems don't share: what the C library computes,
// and the greater and the lesser of two zeros.
@(rodata)
varying_methods := [?]string {
	"sin",
	"cos",
	"tan",
	"asin",
	"acos",
	"atan",
	"sinh",
	"cosh",
	"tanh",
	"asinh",
	"acosh",
	"atanh",
	"ln",
	"log2",
	"log10",
	"exp",
	"exp2",
	"exp_m1",
	"ln_1p",
	"cbrt",
	"atan2",
	"powf",
	"hypot",
	"log",
	"max",
	"min",
}

// Every float function, called as numeric.odin says, gives the oracle's bits on
// 20K inputs plus edge cases each.
@(test)
port__numeric__float_methods_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows, ok := load_golden(t)
	if !ok {
		return
	}
	for name in float_methods {
		bits_vary := slice.contains(varying_methods[:], name)
		count, hash := float_method_hash(f64, name)
		expect_row(t, rows, strings.concatenate({"f64 ", name}, context.temp_allocator), count, hash, bits_vary)
		count, hash = float_method_hash(f32, name)
		expect_row(t, rows, strings.concatenate({"f32 ", name}, context.temp_allocator), count, hash, bits_vary)
	}
}

// Why math.odin has these functions: core:math's give other bits on some of the same inputs.
@(test)
port__numeric__banned_core_math_forms_differ_from_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows, ok := load_golden(t)
	if !ok {
		return
	}
	banned := [?]string {
		"tan",
		"asin",
		"acos",
		"atan",
		"atan2",
		"sinh",
		"cosh",
		"tanh",
		"ln",
		"log2",
		"log10",
		"ln_1p",
		"cbrt",
	}
	for name in banned {
		_, hash := float_method_hash(f64, name, core_math = true)
		row := rows[strings.concatenate({"f64 ", name}, context.temp_allocator)]
		testing.expectf(t, hash != row.hash, "core:math's %s now matches Rust's f64::%s", name, name)
	}
}

int_row_hash :: proc(
	t: ^testing.T,
	rows: map[string]Golden_Row,
	name: string,
	count: int,
	hash_: u64,
	loc := #caller_location,
) {
	expect_row(t, rows, strings.concatenate({"int ", name}, context.temp_allocator), count, hash_, loc = loc)
}

cast_hash :: proc($T: typeid, $F: typeid, name: string) -> (count: int, hash_: u64) {
	hash_ = FNV_OFFSET
	r := Rng{seed(name, "f64" when F == f64 else "f32")}
	specials: []F
	when F == f64 {
		specials = special_f64_inputs()
	} else {
		specials = special_f32_inputs()
	}
	for x in specials {
		fnv_u64(&hash_, u64(saturating_cast(T, x)))
		count += 1
	}
	for _ in 0 ..< 20_000 {
		fnv_u64(&hash_, u64(saturating_cast(T, gen_float(&r, F, -5, 70, true))))
		count += 1
	}
	return
}

// `saturating_cast` from f64 and f32 to every integer type.
@(test)
port__numeric__saturating_cast_matches_rust_as :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows, ok := load_golden(t)
	if !ok {
		return
	}
	check :: proc(t: ^testing.T, rows: map[string]Golden_Row, $T: typeid, suffix: string) {
		count, hash := cast_hash(T, f64, strings.concatenate({"cast_", suffix}, context.temp_allocator))
		int_row_hash(t, rows, strings.concatenate({"cast_f64_", suffix}, context.temp_allocator), count, hash)
		count, hash = cast_hash(T, f32, strings.concatenate({"cast_", suffix}, context.temp_allocator))
		int_row_hash(t, rows, strings.concatenate({"cast_f32_", suffix}, context.temp_allocator), count, hash)
	}
	check(t, rows, i8, "i8")
	check(t, rows, i16, "i16")
	check(t, rows, i32, "i32")
	check(t, rows, i64, "i64")
	check(t, rows, u8, "u8")
	check(t, rows, u16, "u16")
	check(t, rows, u32, "u32")
	check(t, rows, u64, "u64")

	testing.expect_value(t, saturating_cast(i16, f64(40000)), max(i16))
	testing.expect_value(t, saturating_cast(i64, math.nan_f64()), 0)
	testing.expect_value(t, saturating_cast(u8, f64(-3.5)), 0)
	testing.expect_value(t, saturating_cast(i32, f32(-2.9)), -2)
	testing.expect_value(t, saturating_cast(u64, f64(1e30)), max(u64))
}

// A random u64, reinterpreted and shifted right by 0..63, so every magnitude
// and sign occurs.
random_int :: proc(r: ^Rng, $S: typeid) -> S {
	raw := rng_next(r)
	shift := rng_below(r, 64)
	return S(i64(raw) >> shift)
}

try_hash :: proc($S, $T: typeid, name: string) -> u64 {
	r := Rng{seed(name, "int")}
	hash := FNV_OFFSET
	for _ in 0 ..< 20_000 {
		x := random_int(&r, S)
		if v, ok := try_int_cast(T, x); ok {
			fnv_bytes(&hash, {1})
			fnv_u64(&hash, u64(v))
		} else {
			fnv_bytes(&hash, {0})
			fnv_u64(&hash, 0)
		}
	}
	return hash
}

// `try_int_cast` between integer types.
@(test)
port__numeric__try_int_cast_matches_rust_try_from :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows, ok := load_golden(t)
	if !ok {
		return
	}
	int_row_hash(t, rows, "try_i64_u8", 20_000, try_hash(i64, u8, "try_i64_u8"))
	int_row_hash(t, rows, "try_i64_i8", 20_000, try_hash(i64, i8, "try_i64_i8"))
	int_row_hash(t, rows, "try_i64_i16", 20_000, try_hash(i64, i16, "try_i64_i16"))
	int_row_hash(t, rows, "try_i64_u16", 20_000, try_hash(i64, u16, "try_i64_u16"))
	int_row_hash(t, rows, "try_i64_i32", 20_000, try_hash(i64, i32, "try_i64_i32"))
	int_row_hash(t, rows, "try_i64_u32", 20_000, try_hash(i64, u32, "try_i64_u32"))
	int_row_hash(t, rows, "try_i64_u64", 20_000, try_hash(i64, u64, "try_i64_u64"))
	int_row_hash(t, rows, "try_u64_i64", 20_000, try_hash(u64, i64, "try_u64_i64"))
	int_row_hash(t, rows, "try_u64_u8", 20_000, try_hash(u64, u8, "try_u64_u8"))
	int_row_hash(t, rows, "try_u64_i32", 20_000, try_hash(u64, i32, "try_u64_i32"))
	int_row_hash(t, rows, "try_u64_u32", 20_000, try_hash(u64, u32, "try_u64_u32"))
	int_row_hash(t, rows, "try_i32_u16", 20_000, try_hash(i32, u16, "try_i32_u16"))
	int_row_hash(t, rows, "try_i32_u64", 20_000, try_hash(i32, u64, "try_i32_u64"))
	int_row_hash(t, rows, "try_u32_i32", 20_000, try_hash(u32, i32, "try_u32_i32"))
	int_row_hash(t, rows, "try_u32_u16", 20_000, try_hash(u32, u16, "try_u32_u16"))
	int_row_hash(t, rows, "try_i16_u8", 20_000, try_hash(i16, u8, "try_i16_u8"))
	int_row_hash(t, rows, "try_u8_i8", 20_000, try_hash(u8, i8, "try_u8_i8"))

	v, in_range := try_int_cast(u8, -1)
	testing.expect(t, !in_range && v == 0)
	v, in_range = try_int_cast(u8, 200)
	testing.expect(t, in_range && v == 200)
	_, in_range = try_int_cast(i8, u64(200))
	testing.expect(t, !in_range)
	_, in_range = try_int_cast(i64, max(u64))
	testing.expect(t, !in_range)
}

sat_mul_hash :: proc($T: typeid, name: string) -> u64 {
	r := Rng{seed(name, "int")}
	hash := FNV_OFFSET
	for _ in 0 ..< 20_000 {
		a := random_int(&r, T)
		b := random_int(&r, T)
		fnv_u64(&hash, u64(saturating_mul(a, b)))
	}
	return hash
}

euclid_hash :: proc($T: typeid, name: string) -> u64 {
	r := Rng{seed(name, "int")}
	hash := FNV_OFFSET
	for _ in 0 ..< 20_000 {
		a := random_int(&r, T)
		b := random_int(&r, T)
		if b == 0 || (b == -1 && a == min(T)) {
			b = 7
		}
		fnv_u64(&hash, u64(rem_euclid(a, b)))
		fnv_u64(&hash, u64(div_euclid(a, b)))
	}
	return hash
}

// `saturating_mul`, and `rem_euclid` and `div_euclid` of integers.
@(test)
port__numeric__integer_helpers_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows, ok := load_golden(t)
	if !ok {
		return
	}
	int_row_hash(t, rows, "saturating_mul_i8", 20_000, sat_mul_hash(i8, "saturating_mul_i8"))
	int_row_hash(t, rows, "saturating_mul_i16", 20_000, sat_mul_hash(i16, "saturating_mul_i16"))
	int_row_hash(t, rows, "saturating_mul_i32", 20_000, sat_mul_hash(i32, "saturating_mul_i32"))
	int_row_hash(t, rows, "saturating_mul_i64", 20_000, sat_mul_hash(i64, "saturating_mul_i64"))
	int_row_hash(t, rows, "saturating_mul_u8", 20_000, sat_mul_hash(u8, "saturating_mul_u8"))
	int_row_hash(t, rows, "saturating_mul_u16", 20_000, sat_mul_hash(u16, "saturating_mul_u16"))
	int_row_hash(t, rows, "saturating_mul_u32", 20_000, sat_mul_hash(u32, "saturating_mul_u32"))
	int_row_hash(t, rows, "saturating_mul_u64", 20_000, sat_mul_hash(u64, "saturating_mul_u64"))
	int_row_hash(t, rows, "euclid_i32", 20_000, euclid_hash(i32, "euclid_i32"))
	int_row_hash(t, rows, "euclid_i64", 20_000, euclid_hash(i64, "euclid_i64"))

	testing.expect_value(t, saturating_mul(i32(-70000), i32(70000)), min(i32))
	testing.expect_value(t, saturating_mul(u8(16), u8(16)), max(u8))
	testing.expect_value(t, rem_euclid(-7, 3), 2)
	testing.expect_value(t, div_euclid(-7, 3), -3)
	testing.expect_value(t, rem_euclid(-7, -3), 2)
	testing.expect_value(t, div_euclid(-7, -3), 3)
	testing.expect_value(t, rem_euclid(u32(7), 3), 1)
	testing.expect_value(t, div_euclid(u32(7), 3), 2)
	testing.expect_value(t, rem_euclid(-1.0, 3.0), 2.0)
	testing.expect_value(t, div_euclid(-1.0, 3.0), -1.0)
}

total_cmp_hash :: proc($F: typeid) -> (count: int, hash_: u64) {
	hash_ = FNV_OFFSET
	ty := "f64" when F == f64 else "f32"
	specials: []F
	when F == f64 {
		specials = special_f64_inputs()
	} else {
		specials = special_f32_inputs()
	}
	ordering_byte :: proc(o: slice.Ordering) -> u8 {
		switch o {
		case .Less:
			return 0xff
		case .Equal:
			return 0
		case .Greater:
			return 1
		}
		return 0
	}
	for x in specials {
		for y in specials {
			fnv_bytes(&hash_, {ordering_byte(total_cmp(x, y))})
			count += 1
		}
	}
	r := Rng{seed("total_cmp", ty)}
	for _ in 0 ..< 20_000 {
		x := gen_float(&r, F, -3, 3, true)
		y := -x if rng_below(&r, 4) == 0 else gen_float(&r, F, -3, 3, true)
		fnv_bytes(&hash_, {ordering_byte(total_cmp(x, y))})
		count += 1
	}
	return
}

@(test)
port__numeric__total_cmp_matches_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	rows, ok := load_golden(t)
	if !ok {
		return
	}
	count, hash := total_cmp_hash(f64)
	int_row_hash(t, rows, "total_cmp_f64", count, hash)
	count, hash = total_cmp_hash(f32)
	int_row_hash(t, rows, "total_cmp_f32", count, hash)

	testing.expect_value(t, total_cmp(-0.0, 0.0), slice.Ordering.Less)
	testing.expect_value(t, total_cmp(math.nan_f64(), math.inf_f64(1)), slice.Ordering.Greater)
	testing.expect_value(t, total_cmp(f32(1), f32(1)), slice.Ordering.Equal)
	_ = intrinsics.type_is_float(f64)
}

// The helpers' edge cases, spelled out.
@(test)
port__numeric__float_helpers_follow_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, math.is_nan(clamp_nan(math.nan_f64(), 0, 1)))
	testing.expect_value(t, transmute(u64)clamp_nan(-0.0, 0.0, 1.0), transmute(u64)f64(-0.0))
	testing.expect_value(t, clamp_nan(f32(2), 0, 1), 1)
	testing.expect_value(t, signum(-0.0), -1.0)
	testing.expect_value(t, signum(f32(0)), 1)
	testing.expect_value(t, powi(2.0, -2), 0.25)
	testing.expect_value(t, powi(f32(3), 3), 27)
	testing.expect_value(t, midpoint(max(f64), max(f64)), max(f64))
	testing.expect_value(t, midpoint(f32(1), f32(2)), 1.5)
	testing.expect_value(t, next_up(0.0), 0h0000_0000_0000_0001)
	testing.expect_value(t, next_down(f32(0)), transmute(f32)u32(0x8000_0001))
	testing.expect_value(t, next_up(1.0), 1.0000000000000002)
	testing.expect(t, math.is_inf(next_up(math.inf_f64(1)), 1))
	signaling := transmute(f64)u64(0x7ff0_0000_0000_0001)
	testing.expect_value(t, max_num(signaling, 1.0), 1.0)
	testing.expect_value(t, min_num(1.0, signaling), 1.0)
	when ODIN_ARCH == .arm64 {
		testing.expect_value(t, transmute(u64)max_num(-0.0, 0.0), 0)
	}
	testing.expect_value(t, max_num(-0.0, 0.0), 0)
	testing.expect_value(t, max_num(math.nan_f64(), 2.0), 2.0)
}

@(test)
port__numeric__div_ceil_and_next_multiple_of_match_rust :: proc(t: ^testing.T) {
	testkit.begin(t)
	for c in ([][4]u32{{0, 4, 0, 0}, {1, 4, 1, 4}, {4, 4, 1, 4}, {5, 4, 2, 8}, {7, 1, 7, 7}, {max(u32), max(u32), 1, max(u32)}}) {
		testing.expect_value(t, div_ceil(c[0], c[1]), c[2])
		testing.expect_value(t, next_multiple_of(c[0], c[1]), c[3])
		testing.expect_value(t, div_ceil(int(c[0]), int(c[1])), int(c[2]))
		testing.expect_value(t, next_multiple_of(int(c[0]), int(c[1])), int(c[3]))
	}
	testing.expect_value(t, div_ceil(max(u32), 2), 2147483648)
}

@(test)
port__numeric__is_finite_refuses_nan_and_infinities_in_any_component :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect(t, is_finite(f32(1)) && is_finite(max(f32)) && is_finite(math.F32_MIN))
	testing.expect(t, is_finite(f64(-0.0)) && is_finite(max(f64)) && is_finite(math.F64_MIN))
	for bad in ([3]f64{math.nan_f64(), math.inf_f64(1), math.inf_f64(-1)}) {
		testing.expect(t, !is_finite(bad) && !is_finite(f32(bad)))
		testing.expect(t, !is_finite([2]f64{bad, 0}) && !is_finite([4]f32{0, 0, 0, f32(bad)}))
	}
	testing.expect(t, is_finite([3]f64{1, 2, 3}) && is_finite([2]f32{1, 2}))
}

@(test)
port__numeric__round_ties_even_takes_the_even_neighbor_of_a_half :: proc(t: ^testing.T) {
	testkit.begin(t)
	testing.expect_value(t, round_ties_even(0.5), 0.0)
	testing.expect_value(t, round_ties_even(1.5), 2.0)
	testing.expect_value(t, round_ties_even(2.5), 2.0)
	testing.expect_value(t, round_ties_even(-1.5), -2.0)
	testing.expect_value(t, round_ties_even(-2.5), -2.0)
	testing.expect_value(t, round_ties_even(0.49999999999999994), 0.0)
	testing.expect_value(t, round_ties_even(2.6), 3.0)
	testing.expect_value(t, round_ties_even(-0.75), -1.0)
	testing.expect_value(t, round_ties_even(4503599627370497.0), 4503599627370497.0)
	testing.expect(t, math.is_nan(round_ties_even(math.nan_f64())))
}
