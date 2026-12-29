#+test
#+private file
package mln_third_party_ab_glyph_rasterizer

import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

import "mln:support"
import "mln:support/testkit"

// One case of testdata/lines.tsv: the lines drawn on a `width` x `height`
// grid, and the oracle's alpha bits for each pixel in order.
Golden_Case :: struct {
	name:   string,
	width:  int,
	height: int,
	reset:  bool, // drawn on the shared rasterizer after a reset, else on a new one
	lines:  [dynamic][2]Point,
	cov:    [dynamic]u32,
}

// The cases of testdata/lines.tsv whose names start with `prefix`, in file
// order, in temp memory; nil after failing the test.
read_cases :: proc(t: ^testing.T, prefix: string) -> []Golden_Case {
	path := testkit.package_file("testdata/lines.tsv")
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err != nil {
		testing.expectf(t, false, "could not read %s: %v", path, os.error_string(err))
		return nil
	}
	cases := make([dynamic]Golden_Case, context.temp_allocator)
	current: ^Golden_Case
	text := string(data)
	line_no := 0
	for row in strings.split_lines_iterator(&text) {
		line_no += 1
		if row == "" || row[0] == '#' {
			continue
		}
		fields := strings.split(row, "\t", context.temp_allocator)
		bad := false
		switch fields[0] {
		case "case":
			if len(fields) != 5 {
				bad = true
				break
			}
			current = nil
			if !strings.has_prefix(fields[1], prefix) {
				continue
			}
			width, w_ok := strconv.parse_int(fields[2], 10)
			height, h_ok := strconv.parse_int(fields[3], 10)
			bad = !w_ok || !h_ok || (fields[4] != "new" && fields[4] != "reset")
			append(
				&cases,
				Golden_Case {
					name = fields[1],
					width = width,
					height = height,
					reset = fields[4] == "reset",
					lines = make([dynamic][2]Point, context.temp_allocator),
					cov = make([dynamic]u32, context.temp_allocator),
				},
			)
			current = &cases[len(cases) - 1]
		case "line":
			if current == nil {
				continue
			}
			if len(fields) != 5 {
				bad = true
				break
			}
			v: [4]f32
			for i in 0 ..< 4 {
				bits, ok := strconv.parse_u64_of_base(fields[i + 1], 16)
				bad ||= !ok
				v[i] = transmute(f32)u32(bits)
			}
			append(&current.lines, [2]Point{{v[0], v[1]}, {v[2], v[3]}})
		case "cov":
			if current == nil {
				continue
			}
			for field in fields[1:] {
				if strings.has_prefix(field, "z") {
					n, ok := strconv.parse_int(field[1:], 10)
					bad ||= !ok
					for _ in 0 ..< n {
						append(&current.cov, 0)
					}
				} else {
					bits, ok := strconv.parse_u64_of_base(field, 16)
					bad ||= !ok
					append(&current.cov, u32(bits))
				}
			}
		case:
			bad = true
		}
		if bad {
			testing.expectf(t, false, "%s:%d: malformed row", path, line_no)
			return nil
		}
	}
	testing.expectf(t, len(cases) > 0, "no %s cases in %s", prefix, path)
	return cases[:]
}

Pixel :: struct {
	x, y:  u32,
	alpha: f32,
}

Indexed :: struct {
	index: int,
	alpha: f32,
}

// Draws every case and compares what `rasterizer_for_each_pixel_2d` and
// `rasterizer_for_each_pixel` report with the oracle's coverage, bit for bit.
// Cases marked `reset` share one rasterizer.
check_cases :: proc(t: ^testing.T, cases: []Golden_Case) {
	shared := rasterizer_make(0, 0)
	defer rasterizer_destroy(&shared)
	for &c in cases {
		fresh: Rasterizer
		r := &shared
		if c.reset {
			rasterizer_reset(&shared, c.width, c.height)
		} else {
			fresh = rasterizer_make(c.width, c.height)
			r = &fresh
		}
		for line in c.lines {
			rasterizer_draw_line(r, line[0], line[1])
		}

		pixels := make([dynamic]Pixel, context.temp_allocator)
		rasterizer_for_each_pixel_2d(r, proc(x, y: u32, alpha: f32, env: ^[dynamic]Pixel) {
				append(env, Pixel{x, y, alpha})
			}, &pixels)
		indexed := make([dynamic]Indexed, context.temp_allocator)
		rasterizer_for_each_pixel(r, proc(index: int, alpha: f32, env: ^[dynamic]Indexed) {
				append(env, Indexed{index, alpha})
			}, &indexed)
		rasterizer_destroy(&fresh)

		if !testing.expectf(t, len(pixels) == len(c.cov), "%s: %d pixels, want %d", c.name, len(pixels), len(c.cov)) {
			continue
		}
		testing.expectf(
			t,
			len(indexed) == len(c.cov),
			"%s: %d indexed pixels, want %d",
			c.name,
			len(indexed),
			len(c.cov),
		)
		for want, i in c.cov {
			px := pixels[i]
			got := transmute(u32)px.alpha
			if !testing.expectf(
				t,
				int(px.y) * c.width + int(px.x) == i && got == want,
				"%s: pixel %d is (%d, %d) with alpha bits %08x, want (%d, %d) with %08x",
				c.name,
				i,
				px.x,
				px.y,
				got,
				i % c.width,
				i / c.width,
				want,
			) {
				break
			}
			if i < len(indexed) {
				ix := indexed[i]
				if !testing.expectf(
					t,
					ix.index == i && transmute(u32)ix.alpha == want,
					"%s: indexed pixel %d is %d with alpha bits %08x, want %08x",
					c.name,
					i,
					ix.index,
					transmute(u32)ix.alpha,
					want,
				) {
					break
				}
			}
		}
	}
}

@(test)
port__raster__glyph_outlines_cover_as_ab_glyph_rasterizer :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_cases(t, read_cases(t, "glyph/"))
}

@(test)
port__raster__edge_case_lines_cover_as_ab_glyph_rasterizer :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_cases(t, read_cases(t, "edge/"))
}

@(test)
port__raster__random_lines_cover_as_ab_glyph_rasterizer :: proc(t: ^testing.T) {
	testkit.begin(t)
	check_cases(t, read_cases(t, "random/"))
}

@(test)
port__raster__rasterizer__reset :: proc(t: ^testing.T) {
	testkit.begin(t)
	rasterizer := rasterizer_make(14, 38)
	defer rasterizer_destroy(&rasterizer)
	rasterizer_reset(&rasterizer, 12, 24)
	testing.expect_value(t, [2]int{rasterizer.width, rasterizer.height}, [2]int{12, 24})
}

@(test)
port__raster__rasterizer__for_each_pixel :: proc(t: ^testing.T) {
	testkit.begin(t)
	width, height := 1, 1
	rasterizer := rasterizer_make(width, height)
	defer rasterizer_destroy(&rasterizer)
	pixels := make([]u8, width * height)
	defer delete(pixels)
	rasterizer_for_each_pixel(&rasterizer, proc(index: int, alpha: f32, pixels: ^[]u8) {
			pixels[index] = support.saturating_cast(u8, alpha * 255.0)
		}, &pixels)
}

@(test)
port__raster__rasterizer__for_each_pixel_2d :: proc(t: ^testing.T) {
	testkit.begin(t)
	rasterizer := rasterizer_make(1, 1)
	defer rasterizer_destroy(&rasterizer)
	Img :: struct {}
	img_set_pixel :: proc(img: ^Img, x, y: u32, a: u8) {}
	image := Img{}
	rasterizer_for_each_pixel_2d(&rasterizer, proc(x, y: u32, alpha: f32, env: ^Img) {
			img_set_pixel(env, x, y, support.saturating_cast(u8, alpha * 255.0))
		}, &image)
}

@(test)
port__geometry__point__sub :: proc(t: ^testing.T) {
	testkit.begin(t)
	p1 := Point{1.0, 2.0} - Point{2.0, 1.5}

	testing.expect(t, abs(p1.x - -1.0) <= math.F32_EPSILON)
	testing.expect(t, abs(p1.y - 0.5) <= math.F32_EPSILON)
}

@(test)
port__geometry__point__add :: proc(t: ^testing.T) {
	testkit.begin(t)
	p1 := Point{1.0, 2.0} + Point{2.0, 1.5}

	testing.expect(t, abs(p1.x - 3.0) <= math.F32_EPSILON)
	testing.expect(t, abs(p1.y - 3.5) <= math.F32_EPSILON)
}
