package mln_engine

import "core:slice"

import mln_style "mln:style"
import "mln:support"

// The records the browser build's shaper module (`ffi/web-shaper`) returns
// to the map's instance: fixed-length runs of floats in JavaScript typed
// arrays, one run per glyph.

// A shaped glyph: `[code, x_offset, y_offset, advance, (cluster << 8) | flags]`
// as `f32`. The packed cluster and flags use at most 24 bits, which `f32`
// represents without loss.
Wire_Glyph :: struct {
	code:    u16,
	cluster: u16,
	flags:   Glyph_Flags,
	adjust:  Glyph_Adjust,
}

WIRE_GLYPH_LEN :: 5

@(require_results)
wire_glyph_encode :: proc(self: Wire_Glyph) -> [WIRE_GLYPH_LEN]f32 {
	meta := u32(self.cluster) << 8 | u32(transmute(u8)self.flags)
	return {f32(self.code), self.adjust.x_offset, self.adjust.y_offset, self.adjust.advance, f32(meta)}
}

@(require_results)
wire_glyph_decode :: proc(record: [WIRE_GLYPH_LEN]f32) -> Wire_Glyph {
	meta := support.saturating_cast(u32, record[4])
	return {
		code = support.saturating_cast(u16, record[0]),
		cluster = u16(meta >> 8),
		flags = glyph_flags_from_bits(u8(meta)),
		adjust = {x_offset = record[1], y_offset = record[2], advance = record[3]},
	}
}

// The whole records in `wire`, which they alias; a trailing partial record is
// left out.
@(require_results)
wire_glyph_records :: proc(wire: []f32) -> [][WIRE_GLYPH_LEN]f32 {
	return slice.reinterpret([][WIRE_GLYPH_LEN]f32, wire[:len(wire) / WIRE_GLYPH_LEN * WIRE_GLYPH_LEN])
}

// A rasterized glyph's metrics and its bitmap's size: `[width, height,
// left, top, advance, texels per pixel across, texels per pixel down, color
// planes (`Glyph_Paint`), bitmap width, bitmap height]` as `f64`.
Wire_Metrics :: struct {
	metrics: Glyph_Metrics,
	bitmap:  mln_style.Size,
}

WIRE_METRICS_LEN :: 10

@(require_results)
wire_metrics_encode :: proc(self: ^Wire_Metrics) -> [WIRE_METRICS_LEN]f64 {
	m := &self.metrics
	texture_scale := glyph_metrics_texture_scale(m)
	return {
		f64(m.width),
		f64(m.height),
		f64(m.left),
		f64(m.top),
		f64(m.advance),
		f64(texture_scale.x),
		f64(texture_scale.y),
		f64(m.paint),
		f64(self.bitmap.width),
		f64(self.bitmap.height),
	}
}

@(require_results)
wire_metrics_decode :: proc(record: [WIRE_METRICS_LEN]f64) -> Wire_Metrics {
	return {
		metrics = {
			width = support.saturating_cast(u32, record[0]),
			height = support.saturating_cast(u32, record[1]),
			left = f32(record[2]),
			top = f32(record[3]),
			advance = support.saturating_cast(u32, record[4]),
			texture_scale = {f32(record[5]), f32(record[6])},
			paint = Glyph_Paint(support.saturating_cast(u32, record[7])),
		},
		bitmap = {support.saturating_cast(u32, record[8]), support.saturating_cast(u32, record[9])},
	}
}

// The whole records in `wire`, which they alias; a trailing partial record is
// left out.
@(require_results)
wire_metrics_records :: proc(wire: []f64) -> [][WIRE_METRICS_LEN]f64 {
	return slice.reinterpret([][WIRE_METRICS_LEN]f64, wire[:len(wire) / WIRE_METRICS_LEN * WIRE_METRICS_LEN])
}

// The one record `wire` holds; `ok` is false unless it is exactly
// one record long.
@(require_results)
wire_metrics_decode_one :: proc(wire: []f64) -> (metrics: Wire_Metrics, ok: bool) {
	if len(wire) != WIRE_METRICS_LEN {
		return
	}
	return wire_metrics_decode(wire_metrics_records(wire)[0]), true
}
