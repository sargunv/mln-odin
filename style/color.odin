package mln_style

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:strings"
import "mln:support"

// A color stores straight, unclipped extended-sRGB channels (`r`, `g`, `b` in
// `0..=1` inside sRGB and outside it for wide-gamut colors) plus `a` in `0..=1`.
// `color_to_premultiplied` clips to sRGB and premultiplies for GPU rendering;
// `color_to_array` / `color_stringify` clip to sRGB `0..=255` as the style spec's
// `to-rgba` and `to-string` require; `color_serialize` / `color_serialize_string`
// preserve wide-gamut channels as `color(display-p3 ...)` so JSON round-trips keep
// interpolation intact.

// The space a color interpolation runs in: RGB, LAB and HCL blend the
// straight color, OKLCH the premultiplied lightness
// and chroma, and OKLAB the premultiplied lightness, a and b.
// derive(Debug, Wire)
Color_Space :: enum {
	Rgb,
	Lab,
	Hcl,
	Oklch,
	Oklab,
}

// A straight, unclipped extended-sRGB color: `r`, `g` and `b` are in `0..=1`
// inside sRGB and outside it for wide-gamut colors, and `a` is in `0..=1`.
//
// Build a color with `color_rgba`, which leaves no channel a negative zero.
// derive(Wire)
Color :: struct {
	r: f32,
	g: f32,
	b: f32,
	a: f32,
}

// Below these chromas a hue is missing: for HCL, a chroma that rounds to 0
// at four decimals, and CSS Color 4's for OKLCH
// (https://drafts.csswg.org/css-color-4/#powerless). The conversions give
// grays a tiny chroma and some hue.
@(private = "file")
HCL_POWERLESS_CHROMA :: f64(0.000_05)
@(private = "file")
OKLCH_POWERLESS_CHROMA :: f64(0.000_004)

// Conversions between sRGB, Oklab and Display P3: CSS Color 4's matrices
// (https://drafts.csswg.org/css-color-4/#color-conversion-code) in f64, and
// sRGB's transfer function odd about 0, so a color outside sRGB converts
// with its channels outside 0..1, and back.

@(private)
Vector3 :: [3]f64
@(private = "file")
Matrix3 :: [3]Vector3

@(private = "file")
LINEAR_SRGB_TO_XYZ :: Matrix3 {
	{506_752.0 / 1_228_815.0, 87_881.0 / 245_763.0, 12_673.0 / 70_218.0},
	{87_098.0 / 409_605.0, 175_762.0 / 245_763.0, 12_673.0 / 175_545.0},
	{7_918.0 / 409_605.0, 87_881.0 / 737_289.0, 1_001_167.0 / 1_053_270.0},
}
@(private = "file")
XYZ_TO_LINEAR_SRGB :: Matrix3 {
	{12_831.0 / 3_959.0, -329.0 / 214.0, -1_974.0 / 3_959.0},
	{-851_781.0 / 878_810.0, 1_648_619.0 / 878_810.0, 36_519.0 / 878_810.0},
	{705.0 / 12_673.0, -2_585.0 / 12_673.0, 705.0 / 667.0},
}
@(private = "file")
XYZ_TO_LMS :: Matrix3 {
	{0.819_022_437_996_703, 0.361_906_260_052_890_4, -0.128_873_781_520_987_9},
	{0.032_983_653_932_388_5, 0.929_286_861_586_343_4, 0.036_144_666_350_642_4},
	{0.048_177_189_359_624_2, 0.264_239_531_752_730_8, 0.633_547_828_469_430_9},
}
@(private = "file")
LMS_TO_OKLAB :: Matrix3 {
	{0.210_454_268_309_314, 0.793_617_774_702_305_4, -0.004_072_043_011_619_3},
	{1.977_998_532_431_168_4, -2.428_592_242_048_58, 0.450_593_709_617_411},
	{0.025_904_042_465_547_8, 0.782_771_712_457_529_6, -0.808_675_754_923_077_4},
}
@(private = "file")
OKLAB_TO_LMS :: Matrix3 {
	{1.0, 0.396_337_777_376_174_9, 0.215_803_757_309_913_6},
	{1.0, -0.105_561_345_815_658_6, -0.063_854_172_825_813_3},
	{1.0, -0.089_484_177_529_811_9, -1.291_485_548_019_409_2},
}
@(private = "file")
LMS_TO_XYZ :: Matrix3 {
	{1.226_879_875_845_924_3, -0.557_814_994_460_217_1, 0.281_391_045_665_964_7},
	{-0.040_575_745_214_800_8, 1.112_286_803_280_317, -0.071_711_058_065_516_4},
	{-0.076_372_936_674_660_1, -0.421_493_332_402_243_2, 1.586_924_019_836_781_6},
}
@(private = "file")
LINEAR_DISPLAY_P3_TO_XYZ :: Matrix3 {
	{608_311.0 / 1_250_200.0, 189_793.0 / 714_400.0, 198_249.0 / 1_000_160.0},
	{35_783.0 / 156_275.0, 247_089.0 / 357_200.0, 198_249.0 / 2_500_400.0},
	{0.0, 32_229.0 / 714_400.0, 5_220_557.0 / 5_000_800.0},
}
@(private = "file")
XYZ_TO_LINEAR_DISPLAY_P3 :: Matrix3 {
	{446_124.0 / 178_915.0, -333_277.0 / 357_830.0, -72_051.0 / 178_915.0},
	{-14_852.0 / 17_905.0, 63_121.0 / 35_810.0, 423.0 / 17_905.0},
	{11_844.0 / 330_415.0, -50_337.0 / 660_830.0, 316_169.0 / 330_415.0},
}

// Past this chroma an Oklch color clips to the same sRGB color: the style
// spec's bound, which keeps the conversion finite.
@(private = "file")
MAX_CHROMA :: f64(1e6)
// The same bound on a Display P3 component.
@(private = "file")
MAX_DISPLAY_P3_COMPONENT :: f64(1e6)

@(private = "file")
multiply :: proc(m: Matrix3, v: Vector3) -> Vector3 {
	return {linalg.dot(m[0], v), linalg.dot(m[1], v), linalg.dot(m[2], v)}
}

// sRGB's (and Display P3's) transfer function, to linear light.
@(private = "file")
srgb_to_linear :: proc(x: f64) -> f64 {
	magnitude := abs(x)
	return x / 12.92 if magnitude <= 0.040_45 else math.copy_sign(math.pow((magnitude + 0.055) / 1.055, 2.4), x)
}

@(private = "file")
linear_to_srgb :: proc(x: f64) -> f64 {
	magnitude := abs(x)
	return(
		math.copy_sign(1.055 * math.pow(magnitude, f64(1.0) / f64(2.4)) - 0.055, x) if magnitude > 0.003_130_8 else 12.92 * x \
	)
}

@(private = "file")
srgb_to_oklab :: proc(rgb: Vector3) -> Vector3 {
	linear := Vector3{srgb_to_linear(rgb[0]), srgb_to_linear(rgb[1]), srgb_to_linear(rgb[2])}
	lms := multiply(XYZ_TO_LMS, multiply(LINEAR_SRGB_TO_XYZ, linear))
	return multiply(LMS_TO_OKLAB, {support.cbrt(lms[0]), support.cbrt(lms[1]), support.cbrt(lms[2])})
}

@(private = "file")
oklab_to_srgb :: proc(lab: Vector3) -> Vector3 {
	lms := multiply(OKLAB_TO_LMS, lab)
	linear := multiply(XYZ_TO_LINEAR_SRGB, multiply(LMS_TO_XYZ, lms * lms * lms))
	return {linear_to_srgb(linear[0]), linear_to_srgb(linear[1]), linear_to_srgb(linear[2])}
}

// Oklch with its hue in radians, a missing (NaN) hue converting as 0.
@(private)
oklch_to_srgb :: proc(l, c_, h: f64) -> Vector3 {
	hue := 0.0 if math.is_nan(h) else h
	chroma := support.min_num(c_, MAX_CHROMA)
	sin, cos := support.sin_cos(hue)
	return oklab_to_srgb({l, chroma * cos, chroma * sin})
}

// Oklab through its polar form, as the style spec converts it, which bounds
// the chroma.
@(private)
oklab_via_oklch_to_srgb :: proc(l, a, b: f64) -> Vector3 {
	return oklch_to_srgb(l, support.hypot(a, b), support.atan2(b, a))
}

@(private)
display_p3_to_srgb :: proc(rgb: Vector3) -> Vector3 {
	linear: Vector3
	for c, i in rgb {
		linear[i] = srgb_to_linear(support.clamp_nan(c, -MAX_DISPLAY_P3_COMPONENT, MAX_DISPLAY_P3_COMPONENT))
	}
	srgb := multiply(XYZ_TO_LINEAR_SRGB, multiply(LINEAR_DISPLAY_P3_TO_XYZ, linear))
	return {linear_to_srgb(srgb[0]), linear_to_srgb(srgb[1]), linear_to_srgb(srgb[2])}
}

@(private = "file")
srgb_to_display_p3 :: proc(rgb: Vector3) -> Vector3 {
	linear := Vector3{srgb_to_linear(rgb[0]), srgb_to_linear(rgb[1]), srgb_to_linear(rgb[2])}
	xyz := multiply(LINEAR_SRGB_TO_XYZ, linear)
	p3 := multiply(XYZ_TO_LINEAR_DISPLAY_P3, xyz)
	return {linear_to_srgb(p3[0]), linear_to_srgb(p3[1]), linear_to_srgb(p3[2])}
}

// CIE Lab (D50) and its polar form, HCL, as the style spec converts them
// (https://observablehq.com/@mbostock/lab-and-rgb), with sRGB's transfer
// function odd about 0 both ways.
@(private = "file")
LAB_XN :: f64(0.964_22)
@(private = "file")
LAB_YN :: f64(1.0)
@(private = "file")
LAB_ZN :: f64(0.825_21)
@(private = "file")
LAB_T0 :: f64(4.0 / 29.0)
@(private = "file")
LAB_T1 :: f64(6.0 / 29.0)
@(private = "file")
LAB_T2 :: f64(3.0 * LAB_T1 * LAB_T1)
@(private = "file")
LAB_T3 :: f64(LAB_T1 * LAB_T1 * LAB_T1)

@(private = "file")
xyz_to_lab :: proc(t: f64) -> f64 {
	return math.pow(t, f64(1.0) / f64(3.0)) if t > LAB_T3 else t / LAB_T2 + LAB_T0
}

@(private = "file")
lab_to_xyz :: proc(t: f64) -> f64 {
	return t * t * t if t > LAB_T1 else LAB_T2 * (t - LAB_T0)
}

// The style spec's own encoding back to sRGB, whose linear part ends at
// 0.00304.
@(private = "file")
xyz_to_srgb :: proc(x: f64) -> f64 {
	magnitude := abs(x)
	return(
		12.92 * x if magnitude <= 0.003_04 else math.copy_sign(1.055 * math.pow(magnitude, f64(1.0) / f64(2.4)) - 0.055, x) \
	)
}

@(private = "file")
srgb_to_lab :: proc(rgb: Vector3) -> Vector3 {
	r, g, b := srgb_to_linear(rgb[0]), srgb_to_linear(rgb[1]), srgb_to_linear(rgb[2])
	y := xyz_to_lab((0.222_504_5 * r + 0.716_878_6 * g + 0.060_616_9 * b) / LAB_YN)
	x, z := y, y
	if !(r == g && g == b) {
		x = xyz_to_lab((0.436_074_7 * r + 0.385_064_9 * g + 0.143_080_4 * b) / LAB_XN)
		z = xyz_to_lab((0.013_932_2 * r + 0.097_104_5 * g + 0.714_173_3 * b) / LAB_ZN)
	}
	return {116.0 * y - 16.0, 500.0 * (x - y), 200.0 * (y - z)}
}

@(private = "file")
lab_to_srgb :: proc(lab: Vector3) -> Vector3 {
	l, a, b := expand_values(lab)
	y := (l + 16.0) / 116.0
	x := y if math.is_nan(a) else y + a / 500.0
	z := y if math.is_nan(b) else y - b / 200.0
	x, y, z = LAB_XN * lab_to_xyz(x), LAB_YN * lab_to_xyz(y), LAB_ZN * lab_to_xyz(z)
	return {
		xyz_to_srgb(3.133_856_1 * x - 1.616_866_7 * y - 0.490_614_6 * z),
		xyz_to_srgb(-0.978_768_4 * x + 1.916_141_5 * y + 0.033_454 * z),
		xyz_to_srgb(0.071_945_3 * x - 0.228_991_4 * y + 1.405_242_7 * z),
	}
}

// HCL with its hue in radians, a missing (NaN) hue converting as 0.
@(private = "file")
hcl_to_srgb :: proc(l, c_, h: f64) -> Vector3 {
	hue := 0.0 if math.is_nan(h) else h
	sin, cos := support.sin_cos(hue)
	return lab_to_srgb({l, cos * c_, sin * c_})
}

@(private = "file")
lerp :: proc(a, b, t: f64) -> f64 {
	return a * (1.0 - t) + b * t
}

// How far `to` is from `from` the shorter way around, in radians.
@(private = "file")
hue_difference :: proc(from, to: f64) -> f64 {
	difference := to - from
	switch {
	case difference > math.PI:
		return difference - math.TAU
	case difference < -math.PI:
		return difference + math.TAU
	}
	return difference
}

// The straight red, green and blue, and the alpha.
@(private = "file")
color_channels :: proc(color: Color) -> (rgb: Vector3, alpha: f64) {
	return {f64(color.r), f64(color.g), f64(color.b)}, f64(color.a)
}

// `[l, c, h, alpha]` in the polar form of CIE Lab, the hue in radians, NaN
// when it's missing. A color darker than black keeps its lightness below 0.
@(private = "file")
to_hcl :: proc(color: Color) -> [4]f64 {
	rgb, alpha := color_channels(color)
	lab := srgb_to_lab(rgb)
	l, a, b := expand_values(lab)
	c := math.sqrt(a * a + b * b)
	return {l, c, math.nan_f64() if c < HCL_POWERLESS_CHROMA else support.atan2(b, a), alpha}
}

// The style spec's LAB interpolation: lightness, a, b and alpha, straight.
@(private = "file")
interpolate_lab :: proc(from, to: Color, t: f64) -> Color {
	rgb1, alpha1 := color_channels(from)
	rgb2, alpha2 := color_channels(to)
	lab1, lab2 := srgb_to_lab(rgb1), srgb_to_lab(rgb2)
	mix :: proc(a, b: $T, t: f64) -> T {
		return a + t * (b - a)
	}
	rgb := lab_to_srgb(mix(lab1, lab2, t))
	return color_from_straight(rgb, mix(alpha1, alpha2, t))
}

// `[l, a, b, alpha]` in Oklab.
@(private = "file")
to_oklab :: proc(color: Color) -> [4]f64 {
	rgb, alpha := color_channels(color)
	lab := srgb_to_oklab(rgb)
	return {lab[0], lab[1], lab[2], alpha}
}

// `[l, c, h, alpha]` in Oklch, the hue in radians: NaN, with no chroma, when
// it's missing.
@(private = "file")
to_oklch :: proc(color: Color) -> [4]f64 {
	rgb, alpha := color_channels(color)
	lab := srgb_to_oklab(rgb)
	l, a, b := expand_values(lab)
	c := math.sqrt(a * a + b * b)
	if c <= OKLCH_POWERLESS_CHROMA {
		return {l, 0.0, math.nan_f64(), alpha}
	}
	return {l, c, support.atan2(b, a), alpha}
}

// In HCL, a missing hue takes the other color's, and so does the chroma when
// the color missing it is black or white.
@(private = "file")
interpolate_hcl :: proc(from, to: Color, t: f64) -> Color {
	l1, c1, h1, alpha1 := expand_values(to_hcl(from))
	l2, c2, h2, alpha2 := expand_values(to_hcl(to))
	chroma := lerp(c1, c2, t)
	hue: f64
	switch {
	case !math.is_nan(h1) && !math.is_nan(h2):
		hue = h1 + t * hue_difference(h1, h2)
	case !math.is_nan(h1):
		if l2 == 1.0 || l2 == 0.0 {
			chroma = c1
		}
		hue = h1
	case !math.is_nan(h2):
		if l1 == 1.0 || l1 == 0.0 {
			chroma = c2
		}
		hue = h2
	case:
		hue = math.nan_f64()
	}
	rgb := hcl_to_srgb(lerp(l1, l2, t), chroma, hue)
	return color_from_straight(rgb, lerp(alpha1, alpha2, t))
}

// https://drafts.csswg.org/css-color-4/#interpolation: a missing hue takes the
// other's, and lightness and chroma are premultiplied.
@(private = "file")
interpolate_oklch :: proc(from, to: Color, t: f64) -> Color {
	l1, c1, h1, alpha1 := expand_values(to_oklch(from))
	l2, c2, h2, alpha2 := expand_values(to_oklch(to))
	h1, h2 = h2 if math.is_nan(h1) else h1, h1 if math.is_nan(h2) else h2
	alpha := lerp(alpha1, alpha2, t)
	divisor := 1.0 if alpha == 0.0 else alpha
	rgb := oklch_to_srgb(
		lerp(l1 * alpha1, l2 * alpha2, t) / divisor,
		lerp(c1 * alpha1, c2 * alpha2, t) / divisor,
		h1 + t * hue_difference(h1, h2),
	)
	return color_from_straight(rgb, alpha)
}

// https://drafts.csswg.org/css-color-4/#interpolation: lightness, a and b
// are premultiplied, and there is no hue to fix up.
@(private = "file")
interpolate_oklab :: proc(from, to: Color, t: f64) -> Color {
	l1, a1, b1, alpha1 := expand_values(to_oklab(from))
	l2, a2, b2, alpha2 := expand_values(to_oklab(to))
	alpha := lerp(alpha1, alpha2, t)
	divisor := 1.0 if alpha == 0.0 else alpha
	rgb := oklab_via_oklch_to_srgb(
		lerp(l1 * alpha1, l2 * alpha2, t) / divisor,
		lerp(a1 * alpha1, a2 * alpha2, t) / divisor,
		lerp(b1 * alpha1, b2 * alpha2, t) / divisor,
	)
	return color_from_straight(rgb, alpha)
}

// The style spec's RGB interpolation: red, green, blue and alpha, straight.
@(private = "file")
interpolate_rgb :: proc(from, to: Color, t: f64) -> Color {
	rgb1, alpha1 := color_channels(from)
	rgb2, alpha2 := color_channels(to)
	return color_from_straight(array_interpolate(rgb1, rgb2, t), f64_interpolate(alpha1, alpha2, t))
}

@(private = "file")
normalize_zero :: proc(v: f32) -> f32 {
	return 0.0 if v == 0.0 else v
}

// Scales a straight sRGB channel in `0..=1` to `0..=255`, returning the exact
// integer when `c` is its `f32` representation.
@(private = "file")
channel_255 :: proc(c_: f32) -> f64 {
	scaled := f64(c_) * 255.0
	rounded := support.round(scaled)
	return rounded if f32(rounded / 255.0) == c_ else scaled
}

// The default of a color property that has no color until a style gives
// it one, where another color stands in for it, as the walls' does for
// a roof's. No color a style gives is equal to it, and an expression
// that gives a feature no color gives it this.
COLOR_NONE :: Color {
	r = min(f32),
	g = 0.0,
	b = 0.0,
	a = 0.0,
}

// A straight extended-sRGB color with alpha in `0..=1`.
@(require_results)
color_rgba :: proc(r, g, b, a: f32) -> Color {
	assert(a >= 0.0 && a <= 1.0)
	return {r = normalize_zero(r), g = normalize_zero(g), b = normalize_zero(b), a = normalize_zero(a)}
}

// A straight extended-sRGB color from `f64` channels, its alpha
// clamped to `0..=1`, as a blend past either end leaves it.
@(private, require_results)
color_from_straight :: proc(rgb: [3]f64, alpha: f64) -> Color {
	return color_rgba(f32(rgb[0]), f32(rgb[1]), f32(rgb[2]), f32(clamp_f64(alpha, 0.0, 1.0)))
}

// The straight color, unclipped (the style spec's `unclippedRgb`).
@(require_results)
color_straight_rgba :: proc(self: Color) -> [4]f32 {
	return {self.r, self.g, self.b, self.a}
}

// The straight color, clipped channel by channel to sRGB (`0..=1`).
@(require_results)
color_to_srgb :: proc(self: Color) -> [4]f32 {
	return {
		support.clamp_nan(self.r, 0.0, 1.0),
		support.clamp_nan(self.g, 0.0, 1.0),
		support.clamp_nan(self.b, 0.0, 1.0),
		self.a,
	}
}

// Premultiplied sRGB `[r*a, g*a, b*a, a]`, clipped to `0..=1`.
@(require_results)
color_to_premultiplied :: proc(self: Color) -> [4]f32 {
	c := color_to_srgb(self)
	return {c[0] * c[3], c[1] * c[3], c[2] * c[3], c[3]}
}

// Premultiplied linear sRGB, clipped to the sRGB gamut before the conversion.
@(require_results)
color_to_linear_premultiplied :: proc(self: Color) -> [4]f32 {
	c := color_to_srgb(self)
	for i in 0 ..< 3 {
		c[i] = f32(srgb_to_linear(f64(c[i]))) * c[3]
	}
	return c
}

// Whether every RGB channel lies within the sRGB gamut (`0..=1`).
@(private = "file")
color_is_in_srgb :: proc(self: Color) -> bool {
	for c in ([3]f32{self.r, self.g, self.b}) {
		if !(c >= 0.0 && c <= 1.0) {
			return false
		}
	}
	return true
}

COLOR_BLACK :: Color{0.0, 0.0, 0.0, 1.0}
COLOR_WHITE :: Color{1.0, 1.0, 1.0, 1.0}
COLOR_RED :: Color{1.0, 0.0, 0.0, 1.0}
COLOR_GREEN :: Color{0.0, 1.0, 0.0, 1.0}
COLOR_BLUE :: Color{0.0, 0.0, 1.0, 1.0}

// Parse a CSS color string as the style spec does, keeping straight
// extended-sRGB channel precision rather than rounding to 8 bits.
@(require_results)
color_parse :: proc(s: string) -> (color: Color, ok: bool) {
	rgb, alpha := css_parse(s) or_return
	return color_from_straight(rgb, alpha), true
}

// The straight `[r, g, b, a]` of a CSS color string, as the style spec
// parses it: red, green and blue are 0..1 inside sRGB and unclipped
// outside it.
@(require_results)
color_parse_straight :: proc(s: string) -> (rgba: [4]f64, ok: bool) {
	rgb, alpha := css_parse(s) or_return
	return {rgb[0], rgb[1], rgb[2], alpha}, true
}

@(require_results)
color_interpolate :: proc(from, to: Color, t: f64, space: Color_Space) -> Color {
	switch space {
	case .Rgb:
		return interpolate_rgb(from, to, t)
	case .Lab:
		return interpolate_lab(from, to, t)
	case .Hcl:
		return interpolate_hcl(from, to, t)
	case .Oklch:
		return interpolate_oklch(from, to, t)
	case .Oklab:
		return interpolate_oklab(from, to, t)
	}
	return {}
}

// Straight `[r*255, g*255, b*255, a]`, clipped to sRGB (`0..=255`).
@(require_results)
color_to_array :: proc(self: Color) -> [4]f64 {
	c := color_to_srgb(self)
	return {channel_255(c[0]), channel_255(c[1]), channel_255(c[2]), f64(c[3])}
}

// Returns memory from `allocator`.
@(require_results)
color_stringify :: proc(self: Color, allocator := context.allocator) -> string {
	// The style spec's `rgba(r,g,b,a)`: whole sRGB channels, alpha as is.
	array := color_to_array(self)
	channel :: proc(value: f64) -> string {
		return to_string_double(support.floor(value + 0.5), context.temp_allocator)
	}
	return fmt.aprintf(
		"rgba(%s,%s,%s,%s)",
		channel(array[0]),
		channel(array[1]),
		channel(array[2]),
		to_string_double(array[3], context.temp_allocator),
		allocator = allocator,
	)
}

// A CSS color string that `color_parse` recovers with full channel
// precision: `rgba(r,g,b,a)` inside sRGB and `color(display-p3 ...)`
// outside it. Returns memory from `allocator`.
@(private, require_results)
color_serialize_string :: proc(self: Color, allocator := context.allocator) -> string {
	if color_is_in_srgb(self) {
		c := color_to_array(self)
		return fmt.aprintf(
			"rgba(%s,%s,%s,%s)",
			to_string_double(c[0], context.temp_allocator),
			to_string_double(c[1], context.temp_allocator),
			to_string_double(c[2], context.temp_allocator),
			to_string_double(c[3], context.temp_allocator),
			allocator = allocator,
		)
	}
	p3 := srgb_to_display_p3({f64(self.r), f64(self.g), f64(self.b)})
	r := to_string_double(p3[0], context.temp_allocator)
	g := to_string_double(p3[1], context.temp_allocator)
	b := to_string_double(p3[2], context.temp_allocator)
	if self.a == 1.0 {
		return fmt.aprintf("color(display-p3 %s %s %s)", r, g, b, allocator = allocator)
	}
	a := to_string_double(f64(self.a), context.temp_allocator)
	return fmt.aprintf("color(display-p3 %s %s %s / %s)", r, g, b, a, allocator = allocator)
}

// Emit as a color-typed expression for expression serialization:
// `["rgba", r, g, b, a]` inside sRGB, or `["to-color", "color(display-p3 ...)"]`
// outside sRGB so unclipped channels survive JSON round-trips. Returns memory
// from `allocator`; free it with `feature_value_destroy`.
@(require_results)
color_serialize :: proc(self: Color, allocator := context.allocator) -> Feature_Value {
	if color_is_in_srgb(self) {
		c := color_to_array(self)
		return slice.clone_to_dynamic(
			[]Feature_Value{strings.clone("rgba", allocator), c[0], c[1], c[2], c[3]},
			allocator,
		)
	}
	return slice.clone_to_dynamic(
		[]Feature_Value{strings.clone("to-color", allocator), color_serialize_string(self, allocator)},
		allocator,
	)
}

// The color with its alpha multiplied by `alpha`, which can be over 1, as a
// style's `background-opacity` can.
color_mul :: proc(self: Color, alpha: f32) -> Color {
	color := self
	color.a = normalize_zero(self.a * alpha)
	return color
}
