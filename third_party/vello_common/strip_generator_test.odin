#+test
package mln_third_party_vello_common

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"
import kurbo "mln:third_party/kurbo"

// The levels that this system has.
@(private)
test_levels :: proc() -> []Level {
	@(static, rodata)
	both := [2]Level{.Separate, .Fused}
	fused := HAS_FUSED && (LEVEL_IS_FIXED || level_detect() == .Fused)
	return both[0 if HAS_SEPARATE else 1:2 if fused else 1]
}

@(test)
port__strip_generator__tests__reset :: proc(t: ^testing.T) {
	testkit.begin(t)
	path := kurbo.bez_path_make()
	defer kurbo.bez_path_destroy(&path)
	kurbo.bez_path_move_to(&path, {0, 0})
	kurbo.bez_path_line_to(&path, {100, 0})
	kurbo.bez_path_line_to(&path, {100, 100})
	kurbo.bez_path_line_to(&path, {0, 100})
	kurbo.bez_path_close_path(&path)
	generator := strip_generator_make(100, 100, level_detect())
	defer strip_generator_destroy(&generator)
	storage := strip_storage_make()
	defer strip_storage_destroy(&storage)

	strip_generator_generate_filled_path(&generator, path.elements[:], .Non_Zero, kurbo.AFFINE_IDENTITY, &storage)
	testing.expect(t, len(generator.line_buf) > 0)
	testing.expect(t, !strip_storage_is_empty(&storage))

	strip_generator_reset(&generator, 100, 100)
	strip_storage_clear(&storage)
	testing.expect(t, len(generator.line_buf) == 0)
	testing.expect(t, strip_storage_is_empty(&storage))
}

// FNV-1a, 64 bits.
@(private = "file")
Digest :: struct {
	hash: u64,
}

@(private = "file")
DIGEST_EMPTY :: Digest{0xcbf29ce484222325}

@(private = "file")
digest_add :: proc(self: ^Digest, value: $T) {
	bytes := transmute([size_of(T)]u8)value
	digest_add_bytes(self, bytes[:])
}

@(private = "file")
digest_add_bytes :: proc(self: ^Digest, data: []u8) {
	for b in data {
		self.hash = (self.hash ~ u64(b)) * 0x100000001b3
	}
}

@(private = "file")
Fill_Case :: struct {
	width, height: u16,
	rule:          Fill,
	transform:     kurbo.Affine,
	path:          kurbo.Bez_Path,
}

// Fills the path, and returns the number of its lines and the digests of them and
// of the strips with their alphas.
@(private = "file")
run_case :: proc(
	generator: ^Strip_Generator,
	storage: ^Strip_Storage,
	fill: ^Fill_Case,
) -> (
	lines: int,
	lines_digest, strips_digest: u64,
) {
	strip_generator_reset(generator, fill.width, fill.height)
	strip_storage_clear(storage)
	strip_generator_generate_filled_path(generator, fill.path.elements[:], fill.rule, fill.transform, storage)
	digest := DIGEST_EMPTY
	for line in generator.line_buf {
		digest_add(&digest, transmute([4]u32)line)
	}
	lines_digest = digest.hash
	digest = DIGEST_EMPTY
	for strip in storage.strips {
		digest_add(&digest, u64(strip))
	}
	digest_add_bytes(&digest, storage.alphas[:])
	return len(generator.line_buf), lines_digest, digest.hash
}

// The segments inside `bounds` as the golden file writes them. Returns memory from
// the temp allocator.
@(private = "file")
segments_text :: proc(strips: []Strip, bounds: Rect_U16) -> string {
	b := strings.builder_make(context.temp_allocator)
	segments := strip_fill_segments(strips, bounds)
	for s in strip_fill_segments_next(&segments) {
		fmt.sbprintf(&b, " %d:%d-%d", s.tile_y, s.tile_x0, s.tile_x1)
		if alpha_idx, has_alphas := s.alpha_idx.?; has_alphas {
			fmt.sbprintf(&b, "@%d", alpha_idx)
		}
	}
	return strings.trim_left(strings.to_string(b), " ")
}

@(private = "file")
strips_text :: proc(strips: []Strip) -> string {
	b := strings.builder_make(context.temp_allocator)
	for s in strips {
		fmt.sbprintf(&b, " %d,%d,%d,%d", s.x, s.y, s.alpha_idx, int(s.fill_gap))
	}
	return strings.trim_left(strings.to_string(b), " ")
}

@(private = "file")
alphas_text :: proc(alphas: []u8) -> string {
	b := strings.builder_make(context.temp_allocator)
	for a, i in alphas {
		fmt.sbprintf(&b, "%s%02x", " " if i > 0 && i % TILE_ALPHAS == 0 else "", a)
	}
	return strings.to_string(b)
}

// Appends the path that `text` writes as an SVG path with a space between any two
// letters and numbers.
@(private = "file")
parse_path :: proc(path: ^kurbo.Bez_Path, text: string) -> bool {
	points :: proc(words: []string) -> (points: [3]kurbo.Point, ok: bool) {
		for word, i in words {
			points[i / 2][i % 2] = support.parse_f64(word) or_return
		}
		return points, true
	}
	words := strings.fields(text, context.temp_allocator)
	for len(words) > 0 {
		n := 0
		switch words[0] {
		case "M", "L":
			n = 2
		case "Q":
			n = 4
		case "C":
			n = 6
		}
		if len(words) <= n {
			return false
		}
		p := points(words[1:][:n]) or_return
		switch words[0] {
		case "M":
			kurbo.bez_path_move_to(path, p[0])
		case "L":
			kurbo.bez_path_line_to(path, p[0])
		case "Q":
			kurbo.bez_path_quad_to(path, p[0], p[1])
		case "C":
			kurbo.bez_path_curve_to(path, p[0], p[1], p[2])
		case "Z":
			kurbo.bez_path_close_path(path)
		case:
			return false
		}
		words = words[n + 1:]
	}
	return true
}

// Every path of testdata/paths.txt has the recorded lines, strips and coverage, at
// each level.
@(test)
port__strip_generator__fills_paths_as_recorded :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, ok := testkit.read_package_file(t, "testdata/paths.txt")
	if !ok {
		return
	}
	defer delete(data)

	generator := strip_generator_make(0, 0, .Separate)
	defer strip_generator_destroy(&generator)
	storage := strip_storage_make()
	defer strip_storage_destroy(&storage)
	fill := Fill_Case {
		path = kurbo.bez_path_make(),
	}
	defer kurbo.bez_path_destroy(&fill.path)
	name: string
	cases, checked := 0, 0

	rest := string(data)
	for line in strings.split_lines_iterator(&rest) {
		if line == "" || line[0] == '#' {
			continue
		}
		key, _, value := strings.partition(line, " ")
		words := strings.fields(value, context.temp_allocator)
		malformed := false
		switch key {
		case "case":
			free_all(context.temp_allocator)
			name = value
			cases += 1
		case "viewport":
			width, ok_width := strconv.parse_uint(words[0], 10)
			height, ok_height := strconv.parse_uint(words[1], 10)
			fill.width, fill.height = u16(width), u16(height)
			malformed = !ok_width || !ok_height
		case "rule":
			fill.rule = .Non_Zero if value == "Non_Zero" else .Even_Odd
		case "transform":
			for word, i in words {
				number, ok_number := support.parse_f64(word)
				fill.transform[i] = number
				malformed ||= !ok_number
			}
		case "path":
			kurbo.bez_path_clear(&fill.path)
			malformed = !parse_path(&fill.path, value)
		case "digests":
			level: Level = .Fused if words[0] == "fused" else .Separate
			has_level := false
			for l in test_levels() {
				has_level ||= l == level
			}
			if !has_level {
				continue
			}
			generator.level = level
			lines, lines_digest, strips_digest := run_case(&generator, &storage, &fill)
			got := fmt.tprintf("%s %d %016x %016x", words[0], lines, lines_digest, strips_digest)
			testing.expectf(t, got == value, "%s: %s, recorded %s", name, got, value)
			checked += 1
		// The lines after the digests have what the last level, Separate, made.
		case "strips":
			got := strips_text(storage.strips[:])
			testing.expectf(t, got == value, "%s: the strips %s, recorded %s", name, got, value)
		case "segments", "clipped":
			bounds := Rect_U16{0, 0, u16((int(fill.width) + 3) / 4), u16((int(fill.height) + 3) / 4)}
			if key == "clipped" {
				bounds = {2, 1, 6, 4}
			}
			got := segments_text(storage.strips[:], bounds)
			testing.expectf(t, got == value, "%s: the %s %s, recorded %s", name, key, got, value)
		case "alphas":
			got := alphas_text(storage.alphas[:])
			testing.expectf(t, got == value, "%s: the alphas %s, recorded %s", name, got, value)
		case:
			malformed = true
		}
		if malformed {
			testing.expectf(t, false, "%s: a malformed line %q", name, line)
			return
		}
	}
	testing.expect_value(t, cases, 110)
	testing.expect_value(t, checked, cases * len(test_levels()))
}

// splitmix64.
@(private = "file")
random_below :: proc(state: ^u64, n: u64) -> u64 {
	state^ += 0x9E3779B97F4A7C15
	z := state^
	z = (z ~ (z >> 30)) * 0xBF58476D1CE4E5B9
	z = (z ~ (z >> 27)) * 0x94D049BB133111EB
	return (z ~ (z >> 31)) % n
}

// A coordinate in the viewport's size or up to 40 pixels outside it: a whole
// number, a multiple of 1/4, or of 1/997.
@(private = "file")
random_coord :: proc(state: ^u64, size: u16) -> f64 {
	steps := [3]u64{1, 4, 997}
	n := steps[random_below(state, 3)]
	return f64(random_below(state, (u64(size) + 80) * n)) / f64(n) - 40.0
}

@(private = "file")
random_case :: proc(state: ^u64, fill: ^Fill_Case) {
	point :: proc(state: ^u64, fill: ^Fill_Case) -> kurbo.Point {
		x := random_coord(state, fill.width)
		y := random_coord(state, fill.height)
		return {x, y}
	}
	fill.width = u16(1 + random_below(state, 160))
	fill.height = u16(1 + random_below(state, 300))
	kurbo.bez_path_clear(&fill.path)
	subpaths := 1 + random_below(state, 3)
	for _ in 0 ..< subpaths {
		last := point(state, fill)
		kurbo.bez_path_move_to(&fill.path, last)
		segments := 1 + random_below(state, 7)
		for _ in 0 ..< segments {
			switch random_below(state, 4) {
			case 0:
				last = point(state, fill)
				kurbo.bez_path_line_to(&fill.path, last)
			case 1:
				p1 := point(state, fill)
				last = point(state, fill)
				kurbo.bez_path_quad_to(&fill.path, p1, last)
			case 2:
				p1 := point(state, fill)
				p2 := point(state, fill)
				last = point(state, fill)
				kurbo.bez_path_curve_to(&fill.path, p1, p2, last)
			case:
				// Horizontal or vertical.
				p := point(state, fill)
				last = {p.x, last.y} if random_below(state, 2) == 0 else {last.x, p.y}
				kurbo.bez_path_line_to(&fill.path, last)
			}
		}
		if random_below(state, 2) == 0 {
			kurbo.bez_path_close_path(&fill.path)
		}
	}
	fill.rule = .Non_Zero if random_below(state, 2) == 0 else .Even_Odd
	fill.transform = kurbo.AFFINE_IDENTITY
	if random_below(state, 2) != 0 {
		for i in 0 ..< 4 {
			fill.transform[i] = f64(random_below(state, 4096)) / 1024.0 - 2.0
		}
		fill.transform[4] = random_coord(state, fill.width)
		fill.transform[5] = random_coord(state, fill.height)
	}
}

// 10000 random paths have the recorded lines and strips, at each level
// (testdata/random.txt).
@(test)
port__strip_generator__fills_random_paths_as_recorded :: proc(t: ^testing.T) {
	testkit.begin(t)
	data, ok := testkit.read_package_file(t, "testdata/random.txt")
	if !ok {
		return
	}
	defer delete(data)
	storage := strip_storage_make()
	defer strip_storage_destroy(&storage)
	fill := Fill_Case {
		path = kurbo.bez_path_make(),
	}
	defer kurbo.bez_path_destroy(&fill.path)

	seeds := 0
	rest := string(data)
	for line in strings.split_lines_iterator(&rest) {
		if line == "" || line[0] == '#' {
			continue
		}
		free_all(context.temp_allocator)
		words := strings.fields(line, context.temp_allocator)
		seed, ok_seed := strconv.parse_u64(words[0], 10)
		testing.expect(t, ok_seed && len(words) == 7)
		seeds += 1
		for level in test_levels() {
			generator := strip_generator_make(1, 1, level)
			defer strip_generator_destroy(&generator)
			state := seed
			lines := 0
			lines_digest, strips_digest := DIGEST_EMPTY, DIGEST_EMPTY
			for _ in 0 ..< 50 {
				random_case(&state, &fill)
				n, of_lines, of_strips := run_case(&generator, &storage, &fill)
				lines += n
				digest_add(&lines_digest, of_lines)
				digest_add(&strips_digest, of_strips)
			}
			recorded := words[1:4] if level == .Fused else words[4:7]
			got := fmt.tprintf("%d %016x %016x", lines, lines_digest.hash, strips_digest.hash)
			want := strings.join(recorded, " ", context.temp_allocator)
			testing.expectf(t, got == want, "the paths of the seed %d: %s, recorded %s", seed, got, want)
		}
	}
	testing.expect_value(t, seeds, 200)
}
