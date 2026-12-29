package mln_third_party_mlt_core

// What a client pays for a layer: fetching its bytes, and the work it does on them before drawing.

import "base:intrinsics"
import "core:slice"
import "core:time"

// What a layer costs a client, in time on a Ryzen 9 3900 core, and its stored bytes to break a tie.
@(private)
Cost :: struct {
	time:  time.Duration,
	bytes: int,
}

// Orders by time, then by bytes.
@(private, require_results)
cost_cmp :: proc(a, b: Cost) -> slice.Ordering {
	if a.time != b.time {
		return .Less if a.time < b.time else .Greater
	}
	if a.bytes != b.bytes {
		return .Less if a.bytes < b.bytes else .Greater
	}
	return .Equal
}

// Prices layer encodings for a client that fetches them over a `Network`.
@(private)
Client_Cost :: struct {
	client:   Client,
	layout:   Triangle_Layout,
	// Transfer time per byte, divided by the client's slowdown.
	per_byte: time.Duration,
}

@(private, require_results)
client_cost_make :: proc(client: Client, network: Network, cfg: Encoder_Config) -> Client_Cost {
	// How long 8 bits take to arrive at each network's rate.
	@(static, rodata)
	transfer := [Network]time.Duration {
		.Offline     = 0,
		.Cellular3_G = 4 * time.Microsecond,
		.Cellular4_G = 400 * time.Nanosecond,
		.Cellular5_G = 40 * time.Nanosecond,
	}
	return Client_Cost {
		client = client,
		layout = triangle_layout_of(cfg),
		per_byte = transfer[network] / time.Duration(client_slowdown(client)),
	}
}

// The price of a layer on which the client does `work` (a `Geometry_Values`
// or an `Earcut`).
@(private, require_results)
client_cost_price :: proc(self: Client_Cost, work: ^$W) -> Price {
	return Price{per_byte = self.per_byte, work = client_work_client_time(work, self)}
}

// How long the client takes to decode a layer's `triangles`.
@(private = "file", require_results)
client_cost_decode_triangles :: proc(self: Client_Cost, triangles: u64) -> time.Duration {
	// Fitted per layer on five tilesets, in hundredths of a nanosecond.
	switch self.layout {
	case .Index_Buffer:
		switch self.client {
		case .Gl_Js:
			// `263 + 52.8 * min(t, 200) + 12.2 * max(t - 200, 0)` ns, the TypeScript decoder in Node.
			centi_ns := 26_300 + 5_280 * min(triangles, 200) + 1_220 * intrinsics.saturating_sub(triangles, 200)
			return time.Duration(centi_ns / 100)
		case .Native:
			// `143 + 3.98 * t` ns, the C++ decoder.
			return time.Duration((14_300 + 398 * triangles) / 100)
		}
	}
	return 0
}

// How a layer stores its triangles.
@(private)
Triangle_Layout :: enum u8 {
	// v1: three vertex indices per triangle.
	Index_Buffer,
}

@(private = "file", require_results)
triangle_layout_of :: proc(cfg: Encoder_Config) -> Triangle_Layout {
	return .Index_Buffer
}

// How many times slower than a Ryzen 9 3900 core the client runs.
@(private = "file", require_results)
client_slowdown :: proc(self: Client) -> u32 {
	switch self {
	case .Gl_Js, .Native:
		// A mid-range phone, or for Native a car head unit.
		return 2
	}
	return 0
}

// How long the priced client takes for this work on a Ryzen 9 3900 core:
// decoding the stored triangles of the polygons.
//
// impl(ClientWork)
@(private)
geometry_values_client_time :: proc(self: ^Geometry_Values, client: Client_Cost) -> time.Duration {
	indices := len(self.index_buffer.? or_else {})
	return client_cost_decode_triangles(client, u64(indices / 3))
}

// Cutting every polygon of a layer into triangles on the client, which no feature order changes.
//
// `n` is a polygon's vertex count, closing points included.
@(private)
Earcut :: struct {
	polygons:      u64,
	// The sum of `n`.
	vertices:      u64,
	// The sum of `n * min(n, 80)`.
	quadratic:     u64,
	// The sum of `n * holes`.
	hole_vertices: u64,
}

@(private, require_results)
earcut_of :: proc(source: ^$S) -> Earcut {
	work: Earcut
	for feature in 0 ..< layer_source_feature_count(source) {
		for rings in layer_source_polygons(source, feature) {
			vertices, ring_count := 0, 0
			for ring in rings {
				vertices += stored_len(ring)
				ring_count += 1
			}
			n := u64(vertices + ring_count)
			holes := u64(max(ring_count - 1, 0))
			work.polygons += 1
			work.vertices += n
			work.quadratic += n * min(n, 80)
			work.hole_vertices += n * holes
		}
	}
	return work
}

@(private, require_results)
earcut_is_empty :: proc(self: Earcut) -> bool {
	return self.polygons == 0
}

// How long the priced client takes for this work on a Ryzen 9 3900 core.
//
// impl(ClientWork)
@(private)
earcut_client_time :: proc(self: ^Earcut, client: Client_Cost) -> time.Duration {
	// Fitted per polygon on five tilesets, in hundredths of a nanosecond.
	switch client.client {
	case .Gl_Js:
		// `126 + n * (3.46 * min(n, 80) + 22.2) + 3.6 * n * holes` ns, `earcut` 3.2.4 in Chromium.
		centi_ns := 12_600 * self.polygons + 346 * self.quadratic + 2_220 * self.vertices + 360 * self.hole_vertices
		return time.Duration(centi_ns / 100)
	case .Native:
		// `135 + n * (2.04 * min(n, 80) - 15.7) + 6.9 * n * holes` ns, `mapbox::earcut`.
		centi_ns := 13_500 * self.polygons + 204 * self.quadratic + 690 * self.hole_vertices - 1_570 * self.vertices
		return time.Duration(centi_ns / 100)
	}
	return 0
}

// What one layer costs a client per stored byte, on top of the work it does on them.
@(private)
Price :: struct {
	per_byte: time.Duration,
	work:     time.Duration,
}

// The cost of the layer stored in `size` bytes.
//
// A layer past `max(u32)` bytes gets a price too; `encoder_into_layer_bytes` is
// what refuses it.
@(private, require_results)
price_at :: proc(self: Price, size: int) -> Cost {
	return Cost{time = self.per_byte * time.Duration(size) + self.work, bytes = size}
}
