#+test
#+private file
package mln_tools_image_diff

import "core:compress/deflate"
import "core:encoding/endian"
import "core:fmt"
import "core:hash"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support/testkit"
import blazediff "mln:third_party/blazediff"

// The golden file (testdata/README.md), which the oracle wrote

Golden :: struct {
	text:   []byte, // Owned; every string below borrows it.
	images: [dynamic]Golden_Image,
	pairs:  [dynamic]Golden_Pair,
	synths: map[string]Golden_Synth,
	fmas:   [dynamic]Golden_Fma,
}

Golden_Image :: struct {
	path:   string,
	error:  string, // the oracle's decode error; "" when it decoded
	width:  int,
	height: int,
	hash:   u64, // FNV-1a 64 of the straight RGBA8 pixels
	source: string, // the PNG's color type and depth
}

Golden_Pair :: struct {
	kind:      string,
	a, b:      int,
	threshold: f64,
	outcome:   string,
}

Golden_Synth :: struct {
	a_hash, b_hash: u64,
	outcome:        string,
	seen:           bool,
}

Golden_Fma :: struct {
	threshold:      f64,
	a, b:           u32,
	fused, unfused: bool,
}

hex_u64 :: proc(s: string) -> u64 {
	v, _ := strconv.parse_u64_of_base(s, 16)
	return v
}

golden_load :: proc(t: ^testing.T) -> (g: Golden, ok: bool) {
	path := testkit.package_file("testdata/golden.tsv")
	text, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %s", path, os.error_string(err))
		return {}, false
	}
	g.text = text
	g.images = make([dynamic]Golden_Image)
	g.pairs = make([dynamic]Golden_Pair)
	g.synths = make(map[string]Golden_Synth)
	g.fmas = make([dynamic]Golden_Fma)
	rest := string(text)
	for line in strings.split_lines_iterator(&rest) {
		if line == "" || line[0] == '#' {
			continue
		}
		f := strings.split(line, "\t", context.temp_allocator)
		switch f[0] {
		case "image":
			if f[3] == "error" {
				append(&g.images, Golden_Image{path = f[2], error = f[4]})
			} else {
				w, _ := strconv.parse_int(f[3])
				h, _ := strconv.parse_int(f[4])
				append(
					&g.images,
					Golden_Image{path = f[2], width = w, height = h, hash = hex_u64(f[5]), source = f[6]},
				)
			}
		case "pair":
			a, _ := strconv.parse_int(f[2])
			b, _ := strconv.parse_int(f[3])
			append(
				&g.pairs,
				Golden_Pair{kind = f[1], a = a, b = b, threshold = transmute(f64)hex_u64(f[4]), outcome = f[5]},
			)
		case "synth":
			g.synths[f[1]] = Golden_Synth {
				a_hash  = hex_u64(f[2]),
				b_hash  = hex_u64(f[3]),
				outcome = f[4],
			}
		case "fma":
			append(
				&g.fmas,
				Golden_Fma {
					threshold = transmute(f64)hex_u64(f[2]),
					a = u32(hex_u64(f[3])),
					b = u32(hex_u64(f[4])),
					fused = f[5] == "1",
					unfused = f[6] == "1",
				},
			)
		case:
			testing.expectf(t, false, "unknown golden line: %s", line)
		}
	}
	return g, true
}

golden_destroy :: proc(g: ^Golden) {
	delete(g.images)
	delete(g.pairs)
	delete(g.synths)
	delete(g.fmas)
	delete(g.text)
}

// Decoding, as the engine's `decode_image` does

Decoded :: struct {
	width, height: int,
	straight_hash: u64,
	premultiplied: []u8, // Owned.
}

// Decodes the PNG at `path` of mln-rs into straight RGBA8, then
// premultiplies it as the engine does.
decode :: proc(path: string) -> (d: Decoded, err_text: string) {
	full := testkit.crate_file("", path)
	data, read_err := os.read_entire_file(full, context.allocator)
	if read_err != nil {
		return {}, fmt.tprintf("read: %s", os.error_string(read_err))
	}
	defer delete(data)
	rgba: []u8
	d.width, d.height, rgba, err_text = decode_png8(data)
	if err_text != "" {
		return {}, err_text
	}
	d.straight_hash = hash.fnv64a(rgba)
	for i in 0 ..< d.width * d.height {
		a := u32(rgba[i * 4 + 3])
		for c in 0 ..< 3 {
			rgba[i * 4 + c] = u8((u32(rgba[i * 4 + c]) * a + 127) / 255)
		}
	}
	d.premultiplied = rgba
	return d, ""
}

// The straight pixels, widened to RGBA, of a PNG of 8-bit RGB or RGBA without
// interlacing, which every expected image is; any other PNG is an error. This package can't import the
// engine, whose `decode_png` reads the others too. The caller frees `rgba` with
// `delete`.
decode_png8 :: proc(data: []u8) -> (width, height: int, rgba: []u8, err_text: string) {
	SIGNATURE :: "\x89PNG\r\n\x1a\n"
	// A chunk's length, its type and its CRC.
	CHUNK_OVERHEAD :: 12
	if !strings.has_prefix(string(data), SIGNATURE) {
		return 0, 0, nil, "no PNG signature"
	}
	channels := 4
	zlib := make([dynamic]u8)
	defer delete(zlib)
	rest := data[len(SIGNATURE):]
	for ended := false; !ended; {
		if len(rest) < CHUNK_OVERHEAD {
			return 0, 0, nil, "a PNG without its end"
		}
		size := int(endian.unchecked_get_u32be(rest))
		if size > len(rest) - CHUNK_OVERHEAD {
			return 0, 0, nil, "a PNG chunk past the end"
		}
		// The CRC is of the type and the body.
		checked := rest[4:][:4 + size]
		if hash.crc32(checked) != endian.unchecked_get_u32be(rest[8 + size:]) {
			return 0, 0, nil, "a PNG chunk with another CRC"
		}
		body := checked[4:]
		switch string(checked[:4]) {
		case "IHDR":
			if size != 13 {
				return 0, 0, nil, "a PNG header of another size"
			}
			switch {
			case slice.equal(body[8:], []u8{8, 6, 0, 0, 0}):
			case slice.equal(body[8:], []u8{8, 2, 0, 0, 0}):
				channels = 3
			case:
				return 0, 0, nil, "not a PNG of 8-bit RGB or RGBA without interlacing"
			}
			width = int(endian.unchecked_get_u32be(body))
			height = int(endian.unchecked_get_u32be(body[4:]))
		case "IDAT":
			append(&zlib, ..body)
		case "IEND":
			ended = true
		}
		rest = rest[CHUNK_OVERHEAD + size:]
	}
	if width == 0 || height == 0 {
		return 0, 0, nil, "a PNG without pixels"
	}
	stride := width * channels
	// Each row follows the number of its filter.
	filtered := make([dynamic]u8)
	defer delete(filtered)
	if err := deflate.decompress_zlib_from_bytes(&filtered, zlib[:], (1 + stride) * height); err != nil {
		return 0, 0, nil, fmt.tprintf("the PNG's pixels: %v", err)
	}
	pixels := make([]u8, stride * height)
	for y in 0 ..< height {
		source := filtered[y * (1 + stride):][:1 + stride]
		row := pixels[y * stride:][:stride]
		for x in 0 ..< stride {
			left := int(row[x - channels]) if x >= channels else 0
			up := int(pixels[(y - 1) * stride + x]) if y > 0 else 0
			up_left := int(pixels[(y - 1) * stride + x - channels]) if y > 0 && x >= channels else 0
			predicted: int
			switch source[0] {
			case 0:
			case 1:
				predicted = left
			case 2:
				predicted = up
			case 3:
				predicted = (left + up) / 2
			case 4:
				predicted = paeth(left, up, up_left)
			case:
				delete(pixels)
				return 0, 0, nil, "a PNG row of an unknown filter"
			}
			row[x] = source[1 + x] + u8(predicted)
		}
	}
	if channels == 4 {
		return width, height, pixels, ""
	}
	defer delete(pixels)
	rgba = make([]u8, width * height * 4)
	for i in 0 ..< width * height {
		copy(rgba[i * 4:], pixels[i * 3:][:3])
		rgba[i * 4 + 3] = 255
	}
	return width, height, rgba, ""
}

// The neighbor nearest to `left + up - up_left`, the first of the nearest.
paeth :: proc(left, up, up_left: int) -> int {
	estimate := left + up - up_left
	to_left, to_up, to_up_left := abs(estimate - left), abs(estimate - up), abs(estimate - up_left)
	if to_left <= to_up && to_left <= to_up_left {
		return left
	}
	return up if to_up <= to_up_left else up_left
}

// The decoded images a test needs, the last few kept.
Cache :: struct {
	entries: map[int]Decoded,
	order:   [dynamic]int,
}

CACHE_SIZE :: 24

cache_get :: proc(c_: ^Cache, g: ^Golden, index: int) -> (d: Decoded, ok: bool) {
	if d, ok = c_.entries[index]; ok {
		return
	}
	text: string
	d, text = decode(g.images[index].path)
	if text != "" {
		return {}, false
	}
	if len(c_.order) == CACHE_SIZE {
		oldest := c_.order[0]
		ordered_remove(&c_.order, 0)
		delete(c_.entries[oldest].premultiplied)
		delete_key(&c_.entries, oldest)
	}
	c_.entries[index] = d
	append(&c_.order, index)
	return d, true
}

cache_destroy :: proc(c_: ^Cache) {
	for _, d in c_.entries {
		delete(d.premultiplied)
	}
	delete(c_.entries)
	delete(c_.order)
}

// Calls, as the oracle prints them

// `differing_pixels` with a diff output: "count <n> <hash>", or "panic" for an
// error.
call_image_diff :: proc(a, b: []u8, width, height: u32, threshold: f64, diff_len := -1) -> string {
	diff := make([]u8, diff_len if diff_len >= 0 else int(width) * int(height) * 4)
	defer delete(diff)
	count, err := differing_pixels(a, b, width, height, threshold, diff)
	if err != nil {
		return "panic"
	}
	return fmt.tprintf("count %d %016x", count, hash.fnv64a(diff))
}

Raw_Options :: struct {
	label:        string,
	threshold:    f64,
	antialiasing: bool,
	transparent:  bool,
	alt:          Maybe([3]u8),
	output:       bool,
}

// `blazediff.diff`, with `b` nil for `a` passed twice.
call_raw :: proc(a: ^blazediff.Image, b: ^blazediff.Image, options: Raw_Options, output: Maybe([2]u32)) -> string {
	diff_options := blazediff.DIFF_OPTIONS_DEFAULT
	diff_options.threshold = options.threshold
	diff_options.antialiasing = options.antialiasing
	if options.transparent {
		diff_options.render.background = .Transparent
	}
	diff_options.render.diff_color_alt = options.alt
	out: blazediff.Image
	out_ptr: ^blazediff.Image
	if size, ok := output.?; ok {
		out = blazediff.image_make(size[0], size[1])
		out_ptr = &out
	}
	defer blazediff.image_destroy(&out)
	result, err := blazediff.diff(a, b if b != nil else a, out_ptr, &diff_options)
	if e, ok := err.(blazediff.Diff_Error_Invalid_Data_Size); ok {
		return fmt.tprintf("error %d %d", e.expected, e.actual)
	}
	switch r in result {
	case blazediff.Diff_Result_Compared:
		if out_ptr == nil {
			return fmt.tprintf("count %d -", r.count)
		}
		return fmt.tprintf("count %d %016x", r.count, hash.fnv64a(out.data[:]))
	case blazediff.Diff_Result_Dimension_Mismatch:
		return fmt.tprintf("mismatch %d %d %d %d", r.a.width, r.a.height, r.b.width, r.b.height)
	}
	return ""
}

image_of :: proc(data: []u8, width, height: u32) -> blazediff.Image {
	img := blazediff.Image {
		data   = make([dynamic]u8, len(data)),
		width  = width,
		height = height,
	}
	copy(img.data[:], data)
	return img
}

// The render suite's expected images

@(test)
port__corpus__expected_images_decode_as_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	g, ok := golden_load(t)
	if !ok {
		return
	}
	defer golden_destroy(&g)
	differ := 0
	for img in g.images {
		d, text := decode(img.path)
		defer delete(d.premultiplied)
		if img.error != "" || text != "" {
			if (img.error != "") != (text != "") {
				differ += 1
				testing.expectf(t, false, "%s: Rust %q, this package %q", img.path, img.error, text)
			}
			continue
		}
		if d.width != img.width || d.height != img.height || d.straight_hash != img.hash {
			differ += 1
			testing.expectf(
				t,
				false,
				"%s (%s) decodes to %dx%d %016x, Rust's png to %dx%d %016x",
				img.path,
				img.source,
				d.width,
				d.height,
				d.straight_hash,
				img.width,
				img.height,
				img.hash,
			)
		}
	}
	testing.expectf(t, len(g.images) > 2000, "only %d expected images in the golden", len(g.images))
	testing.expect_value(t, differ, 0)
}

// Every pair of the golden: each expected image against itself, against
// each other expected image of its test, and against its nearest sibling's.
// Four tests share the pairs, a quarter each in golden order, so they run in
// parallel.
@(test)
port__corpus__render_suite_pairs_count_as_rusts__quarter_1 :: proc(t: ^testing.T) {
	testkit.begin(t)
	render_suite_pairs_count_as_rusts(t, 0)
}

@(test)
port__corpus__render_suite_pairs_count_as_rusts__quarter_2 :: proc(t: ^testing.T) {
	testkit.begin(t)
	render_suite_pairs_count_as_rusts(t, 1)
}

@(test)
port__corpus__render_suite_pairs_count_as_rusts__quarter_3 :: proc(t: ^testing.T) {
	testkit.begin(t)
	render_suite_pairs_count_as_rusts(t, 2)
}

@(test)
port__corpus__render_suite_pairs_count_as_rusts__quarter_4 :: proc(t: ^testing.T) {
	testkit.begin(t)
	render_suite_pairs_count_as_rusts(t, 3)
}

render_suite_pairs_count_as_rusts :: proc(t: ^testing.T, quarter: int) {
	g, ok := golden_load(t)
	if !ok {
		return
	}
	defer golden_destroy(&g)
	cache: Cache
	cache.entries = make(map[int]Decoded)
	cache.order = make([dynamic]int)
	defer cache_destroy(&cache)
	testing.expectf(t, len(g.pairs) > 8000, "only %d pairs in the golden", len(g.pairs))
	differ := 0
	from, to := len(g.pairs) * quarter / 4, len(g.pairs) * (quarter + 1) / 4
	for pair in g.pairs[from:to] {
		a, a_ok := cache_get(&cache, &g, pair.a)
		b, b_ok := cache_get(&cache, &g, pair.b)
		if !a_ok || !b_ok {
			differ += 1
			testing.expectf(t, false, "%s or %s does not decode", g.images[pair.a].path, g.images[pair.b].path)
			continue
		}
		outcome := call_image_diff(a.premultiplied, b.premultiplied, u32(a.width), u32(a.height), pair.threshold)
		if outcome != pair.outcome {
			differ += 1
			testing.expectf(
				t,
				false,
				"%s %s vs %s at threshold bits %016x: Odin %s, Rust %s",
				pair.kind,
				g.images[pair.a].path,
				g.images[pair.b].path,
				transmute(u64)pair.threshold,
				outcome,
				pair.outcome,
			)
		}
		free_all(context.temp_allocator)
	}
	testing.expect_value(t, differ, 0)
}

// Synthetic pairs (the oracle's `synthetic`, in the same order)

Rng :: struct {
	state: u64,
}

// splitmix64.
rng_next :: proc(r: ^Rng) -> u64 {
	r.state += 0x9e3779b97f4a7c15
	z := r.state
	z = (z ~ (z >> 30)) * 0xbf58476d1ce4e5b9
	z = (z ~ (z >> 27)) * 0x94d049bb133111eb
	return z ~ (z >> 31)
}

rng_below :: proc(r: ^Rng, n: u64) -> u64 {
	return rng_next(r) % n
}

WHITE :: [4]u8{255, 255, 255, 255}
CLEAR :: [4]u8{0, 0, 0, 0}

Shape :: union {
	Disc,
	Line,
}
Disc :: struct {
	cx, cy, r: i64,
}
Line :: struct {
	x0, y0, x1, y1, hw: i64,
}

inside :: proc(shape: Shape, sx, sy: i64) -> bool {
	switch s in shape {
	case Disc:
		return (sx - s.cx) * (sx - s.cx) + (sy - s.cy) * (sy - s.cy) <= s.r * s.r
	case Line:
		dx, dy := s.x1 - s.x0, s.y1 - s.y0
		cross := (sx - s.x0) * dy - (sy - s.y0) * dx
		return cross * cross <= s.hw * s.hw * (dx * dx + dy * dy)
	}
	return false
}

// Each pixel covered by the shape on a 4×4 grid of samples, the colors
// blended by coverage. Coordinates are in sixteenths of a pixel.
coverage :: proc(width, height: u32, fg, bg: [4]u8, shape: Shape) -> []u8 {
	data := make([]u8, int(width) * int(height) * 4)
	at := 0
	for y in 0 ..< i64(height) {
		for x in 0 ..< i64(width) {
			cov: i64 = 0
			for j in i64(0) ..< 4 {
				for i in i64(0) ..< 4 {
					if inside(shape, x * 16 + 2 + 4 * i, y * 16 + 2 + 4 * j) {
						cov += 1
					}
				}
			}
			for c in 0 ..< 4 {
				data[at] = u8((i64(bg[c]) * (16 - cov) + i64(fg[c]) * cov + 8) / 16)
				at += 1
			}
		}
	}
	return data
}

disc :: proc(width, height: u32, cx, cy, r: i64, fg, bg: [4]u8) -> []u8 {
	return coverage(width, height, fg, bg, Disc{cx, cy, r})
}

line :: proc(width, height: u32, x0, y0, x1, y1, hw: i64, fg, bg: [4]u8) -> []u8 {
	return coverage(width, height, fg, bg, Line{x0, y0, x1, y1, hw})
}

Alpha :: enum {
	Opaque,
	Random,
	// One pixel in 16 has a random alpha below 255.
	Sparse,
}

noise :: proc(width, height: u32, seed: u64, alpha: Alpha) -> []u8 {
	rng := Rng{seed}
	data := make([]u8, int(width) * int(height) * 4)
	for i in 0 ..< int(width) * int(height) {
		data[i * 4] = u8(rng_below(&rng, 256))
		data[i * 4 + 1] = u8(rng_below(&rng, 256))
		data[i * 4 + 2] = u8(rng_below(&rng, 256))
		a: u8 = 255
		switch alpha {
		case .Opaque:
		case .Random:
			a = u8(rng_below(&rng, 256))
		case .Sparse:
			if rng_below(&rng, 16) == 0 {
				a = u8(rng_below(&rng, 255))
			}
		}
		data[i * 4 + 3] = a
	}
	return data
}

// A copy of `data` with one pixel in `every` moved by up to `max_` per
// channel, alpha too if `alpha`.
perturb :: proc(data: []u8, seed: u64, every: u64, max_: i64, alpha: bool) -> []u8 {
	rng := Rng{seed}
	out := make([]u8, len(data))
	copy(out, data)
	for p := 0; p + 4 <= len(out); p += 4 {
		if rng_below(&rng, every) != 0 {
			continue
		}
		channels := 4 if alpha else 3
		for c in 0 ..< channels {
			delta := i64(rng_below(&rng, u64(2 * max_ + 1))) - max_
			out[p + c] = u8(clamp(i64(out[p + c]) + delta, 0, 255))
		}
	}
	return out
}

premultiply :: proc(data: []u8) -> []u8 {
	for p := 0; p + 4 <= len(data); p += 4 {
		a := u32(data[p + 3])
		for c in 0 ..< 3 {
			data[p + c] = u8((u32(data[p + c]) * a + 127) / 255)
		}
	}
	return data
}

constant :: proc(width, height: u32, pixel: [4]u8) -> []u8 {
	pixel := pixel
	data := make([]u8, int(width) * int(height) * 4)
	for p := 0; p < len(data); p += 4 {
		copy(data[p:], pixel[:])
	}
	return data
}

set :: proc(data: []u8, width, x, y: u32, pixel: [4]u8) {
	pixel := pixel
	at := (int(y) * int(width) + int(x)) * 4
	copy(data[at:at + 4], pixel[:])
}

Threshold :: struct {
	label: string,
	value: f64,
}

THRESHOLDS :: [4]Threshold{{"0.1285", 0.1285}, {"0.1", 0.1}, {"0.05", 0.05}, {"0", 0.0}}

RAW_OPTIONS :: [6]Raw_Options {
	{label = "default", threshold = 0.1, antialiasing = true, output = true},
	{label = "count-aa", threshold = 0.1, antialiasing = false, output = true},
	{label = "strict", threshold = 0.0, antialiasing = true, output = true},
	{label = "transparent", threshold = 0.1, antialiasing = true, transparent = true, output = true},
	{label = "alt", threshold = 0.05, antialiasing = false, alt = [3]u8{0, 255, 0}, output = true},
	{label = "no-output", threshold = 0.1, antialiasing = true, output = false},
}

raw_count :: proc(label: string, threshold: f64) -> Raw_Options {
	return {label = label, threshold = threshold, antialiasing = false, output = true}
}

DEFAULT_THRESHOLD :: 0.1285

Synth :: struct {
	t:      ^testing.T,
	golden: ^Golden,
	cases:  int,
}

synth_image_diff :: proc(s: ^Synth, name: string, a, b: []u8, width, height: u32) {
	for threshold in THRESHOLDS {
		synth_image_diff_at(s, fmt.tprintf("%s/%s", name, threshold.label), a, b, width, height, threshold.value)
	}
}

synth_image_diff_at :: proc(s: ^Synth, name: string, a, b: []u8, width, height: u32, threshold: f64) {
	synth_check(s, name, a, b, call_image_diff(a, b, width, height, threshold))
}

synth_raw :: proc(s: ^Synth, name: string, a, b: []u8, width, height: u32, options: []Raw_Options) {
	for options in options {
		image_a := image_of(a, width, height)
		defer blazediff.image_destroy(&image_a)
		image_b := image_of(b, width, height)
		defer blazediff.image_destroy(&image_b)
		output: Maybe([2]u32)
		if options.output {
			output = [2]u32{width, height}
		}
		outcome := call_raw(&image_a, &image_b, options, output)
		synth_check(s, fmt.tprintf("%s/raw-%s", name, options.label), a, b, outcome)
	}
}

synth_check :: proc(s: ^Synth, name: string, a, b: []u8, outcome: string) {
	s.cases += 1
	golden, ok := &s.golden.synths[name]
	if !ok {
		testing.expectf(s.t, false, "%s: not in the golden", name)
		return
	}
	golden.seen = true
	a_hash, b_hash := hash.fnv64a(a), hash.fnv64a(b)
	if a_hash != golden.a_hash || b_hash != golden.b_hash {
		testing.expectf(s.t, false, "%s: the images are not the oracle's", name)
		return
	}
	testing.expectf(s.t, outcome == golden.outcome, "%s: Odin %s, Rust %s", name, outcome, golden.outcome)
}

@(test)
port__corpus__synthetic_pairs_count_as_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	g, ok := golden_load(t)
	if !ok {
		return
	}
	defer golden_destroy(&g)
	s := Synth {
		t      = t,
		golden = &g,
	}
	// Every image below is scratch of this test.
	context.allocator = context.temp_allocator
	blue := [4]u8{30, 90, 200, 255}

	// Antialiased edges.
	for size in ([2][2]u32{{64, 48}, {67, 45}}) {
		w, h := size[0], size[1]
		cx, cy := i64(w) * 8, i64(h) * 8
		a := disc(w, h, cx, cy, 15 * 16, blue, WHITE)
		b := disc(w, h, cx + 5, cy + 3, 15 * 16, blue, WHITE)
		synth_image_diff(&s, fmt.tprintf("disc-shift-%dx%d", w, h), a, b, w, h)
	}
	{
		a := disc(64, 48, 512, 384, 240, blue, WHITE)
		b := disc(64, 48, 512, 384, 240, {200, 90, 30, 255}, WHITE)
		synth_image_diff(&s, "disc-recolor", a, b, 64, 48)
	}
	{
		a := line(97, 61, 5 * 16, 7 * 16, 90 * 16, 50 * 16, 12, {20, 20, 20, 255}, WHITE)
		b := line(97, 61, 5 * 16, 7 * 16 + 8, 90 * 16, 50 * 16 + 8, 12, {20, 20, 20, 255}, WHITE)
		synth_image_diff(&s, "line-shift", a, b, 97, 61)
		wide := line(97, 61, 5 * 16, 7 * 16, 90 * 16, 50 * 16, 16, {20, 20, 20, 255}, WHITE)
		synth_image_diff(&s, "line-widen", a, wide, 97, 61)
		raw_options := RAW_OPTIONS
		synth_raw(&s, "line-widen-raw", a, wide, 97, 61, raw_options[:])
	}

	// Premultiplied alpha, composited over white by image_diff.
	{
		a := premultiply(disc(64, 48, 512, 384, 240, {200, 40, 40, 128}, CLEAR))
		b := premultiply(disc(64, 48, 512, 384, 240, {200, 40, 40, 140}, CLEAR))
		synth_image_diff(&s, "alpha-disc-fade", a, b, 64, 48)
		shifted := premultiply(disc(64, 48, 517, 381, 240, {200, 40, 40, 128}, CLEAR))
		synth_image_diff(&s, "alpha-disc-shift", a, shifted, 64, 48)
	}
	{
		// Colors brighter than their alpha saturate over white.
		a := noise(33, 17, 11, .Random)
		b := perturb(a, 12, 3, 25, true)
		synth_image_diff(&s, "alpha-bright", a, b, 33, 17)
	}

	// Straight alpha through blazediff itself: the f64 checkerboard kernel.
	{
		raw_options := RAW_OPTIONS
		a := noise(61, 37, 21, .Random)
		b := perturb(a, 22, 10, 40, true)
		synth_raw(&s, "raw-translucent", a, b, 61, 37, raw_options[:])
		mixed := noise(67, 29, 31, .Sparse)
		mixed_b := perturb(mixed, 32, 4, 30, false)
		synth_raw(&s, "raw-mixed", mixed, mixed_b, 67, 29, raw_options[:])
		disc_a := premultiply(disc(64, 48, 512, 384, 240, {200, 40, 40, 128}, CLEAR))
		disc_b := premultiply(disc(64, 48, 517, 381, 240, {200, 40, 40, 128}, CLEAR))
		synth_raw(&s, "raw-alpha-disc-shift", disc_a, disc_b, 64, 48, raw_options[:])
	}

	// Every pixel a little off, around each threshold.
	{
		a := noise(131, 67, 41, .Opaque)
		b := perturb(a, 42, 1, 30, false)
		sweep := [?]Raw_Options {
			raw_count("0", 0.0),
			raw_count("0.02", 0.02),
			raw_count("0.05", 0.05),
			raw_count("0.1", 0.1),
			raw_count("0.1285", 0.1285),
			raw_count("0.2", 0.2),
			raw_count("1", 1.0),
			raw_count("1000", 1000.0),
			raw_count("nan", transmute(f64)u64(0x7ff8000000000000)),
			raw_count("-0.1", -0.1),
		}
		synth_raw(&s, "sweep", a, b, 131, 67, sweep[:])
		synth_image_diff(&s, "sweep", a, b, 131, 67)
	}

	// Small and odd sizes.
	for size, i in ([6][2]u32{{0, 0}, {1, 1}, {1, 7}, {7, 1}, {5, 3}, {3, 3}}) {
		w, h := size[0], size[1]
		a := noise(w, h, 51 + u64(i), .Opaque)
		b := noise(w, h, 61 + u64(i), .Opaque)
		same := make([]u8, len(a))
		copy(same, a)
		synth_image_diff_at(&s, fmt.tprintf("size-%dx%d/same", w, h), a, same, w, h, DEFAULT_THRESHOLD)
		synth_image_diff_at(&s, fmt.tprintf("size-%dx%d/other", w, h), a, b, w, h, DEFAULT_THRESHOLD)
		raw_options := RAW_OPTIONS
		synth_raw(&s, fmt.tprintf("size-%dx%d", w, h), a, b, w, h, raw_options[:2])
	}

	// Wide rows: the cold pass's skips and runs of blocks.
	{
		a := constant(1100, 9, {200, 200, 200, 255})
		b := make([]u8, len(a))
		copy(b, a)
		set(b, 1100, 1030, 4, {0, 0, 0, 255})
		set(b, 1100, 5, 2, {0, 0, 0, 255})
		set(b, 1100, 700, 8, {255, 0, 0, 255})
		set(b, 1100, 1099, 0, {10, 10, 10, 255})
		set(b, 1100, 64, 3, {195, 200, 200, 255})
		synth_image_diff(&s, "wide", a, b, 1100, 9)
		strict := [1]Raw_Options{raw_count("0", 0.0)}
		synth_raw(&s, "wide", a, b, 1100, 9, strict[:])
		noisy := noise(300, 20, 71, .Opaque)
		noisy_b := perturb(noisy, 72, 97, 60, false)
		synth_image_diff(&s, "wide-noise", noisy, noisy_b, 300, 20)
	}

	// A large image: 64-pixel blocks.
	{
		a := disc(1024, 768, 512 * 16, 384 * 16, 300 * 16, {90, 160, 60, 255}, {240, 240, 250, 255})
		b := disc(1024, 768, 512 * 16 + 7, 384 * 16 + 2, 300 * 16, {90, 160, 60, 255}, {240, 240, 250, 255})
		synth_image_diff(&s, "large-disc-shift", a, b, 1024, 768)
	}

	// One buffer passed twice.
	{
		a := noise(40, 30, 81, .Opaque)
		image := image_of(a, 40, 30)
		defer blazediff.image_destroy(&image)
		synth_check(&s, "raw-same-buffer", a, a, call_raw(&image, nil, RAW_OPTIONS[0], [2]u32{40, 30}))
	}

	// Sizes that don't match.
	{
		a := noise(8, 8, 91, .Opaque)
		b := noise(8, 9, 92, .Opaque)
		image_a := image_of(a, 8, 8)
		defer blazediff.image_destroy(&image_a)
		image_b9 := image_of(b, 8, 9)
		defer blazediff.image_destroy(&image_b9)
		image_b8 := image_of(b, 8, 8)
		defer blazediff.image_destroy(&image_b8)
		image_a2 := image_of(a, 8, 8)
		defer blazediff.image_destroy(&image_a2)
		synth_check(&s, "mismatch/raw-dimensions", a, b, call_raw(&image_a, &image_b9, RAW_OPTIONS[0], [2]u32{8, 8}))
		synth_check(&s, "mismatch/raw-data-size", a, b, call_raw(&image_a, &image_b8, RAW_OPTIONS[0], nil))
		synth_check(&s, "mismatch/raw-output-size", a, a, call_raw(&image_a, &image_a2, RAW_OPTIONS[0], [2]u32{4, 4}))
		synth_check(&s, "mismatch/image-diff-data-size", a, b, call_image_diff(a, b, 8, 8, DEFAULT_THRESHOLD))
		synth_check(&s, "mismatch/image-diff-output-size", a, a, call_image_diff(a, a, 8, 8, DEFAULT_THRESHOLD, 100))
		synth_check(
			&s,
			"mismatch/image-diff-partial-pixel",
			a[:255],
			a,
			call_image_diff(a[:255], a, 8, 8, DEFAULT_THRESHOLD),
		)
	}

	unseen := 0
	for name, golden in g.synths {
		if !golden.seen && !strings.has_prefix(name, "fma/") {
			unseen += 1
			testing.expectf(t, false, "%s: in the golden, not run", name)
		}
	}
	testing.expect_value(t, unseen, 0)
	testing.expectf(t, s.cases > 100, "only %d synthetic cases", s.cases)
}

FMA_WIDTH :: u32(67)

// Pixel pairs whose fused (NEON chunk) and unfused (scalar remainder) YIQ
// deltas fall on either side of a threshold: the count depends on the column.
@(test)
port__corpus__fused_kernel_verdicts_are_rusts :: proc(t: ^testing.T) {
	testkit.begin(t)
	g, ok := golden_load(t)
	if !ok {
		return
	}
	defer golden_destroy(&g)
	s := Synth {
		t      = t,
		golden = &g,
	}
	context.allocator = context.temp_allocator
	for fma, k in g.fmas {
		testing.expect(t, fma.fused != fma.unfused)
		row_a := make([]u32, FMA_WIDTH)
		for &p in row_a {
			p = fma.a
		}
		img_a := slice.to_bytes(row_a)
		places := [2]struct {
			name:   string,
			column: int,
		}{{"body", 1}, {"remainder", 65}}
		for place in places {
			row_b := make([]u32, FMA_WIDTH)
			copy(row_b, row_a)
			row_b[place.column] = fma.b
			img_b := slice.to_bytes(row_b)
			image_a := image_of(img_a, FMA_WIDTH, 1)
			image_b := image_of(img_b, FMA_WIDTH, 1)
			outcome := call_raw(&image_a, &image_b, raw_count("", fma.threshold), [2]u32{FMA_WIDTH, 1})
			synth_check(&s, fmt.tprintf("fma/%d/%s", k, place.name), img_a, img_b, outcome)
		}
	}
	testing.expect_value(t, s.cases, 2 * len(g.fmas))
	testing.expectf(t, len(g.fmas) >= 16, "only %d fused-kernel pairs in the golden", len(g.fmas))
}
