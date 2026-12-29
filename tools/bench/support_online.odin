package mln_tools_bench

// feature: bench
@(require) import "core:fmt"
// feature: bench
@(require) import "core:math"

import mln_engine "mln:engine"
// feature: bench
@(require) import "mln:support"

// A map that loads over the simulated network (support_network.odin), and
// what a user sees of it frame by frame: how much of the view each frame
// shows, from the renderer's covers (`mln_engine.Coverage`).

when mln_engine.HAS_CACHE_DATABASE && mln_engine.FEATURE_BENCH {
	// How many frames `online_map_settle` may draw.
	@(private = "file")
	SETTLE_LIMIT :: 3_600

	// What a run's frames showed: the view's area that nothing drew and that a
	// stand-in drew, summed over the frames, and when the view was first drawn
	// and first complete.
	@(private)
	Sight :: struct {
		frames:      u64,
		// Thousandths of the view, summed over the frames.
		blank:       u64,
		stand_in:    u64,
		first_paint: Maybe(u64),
		// The frame from which `frames_to_complete` counts.
		rest:        u64,
		complete:    Maybe(u64),
	}

	// Counts a frame whose coverage is `coverage`, and which had loaded
	// everything it needed if `full`. A frame without a coverage, before
	// the style and its sources loaded, shows nothing.
	@(private)
	sight_observe :: proc(self: ^Sight, full: bool, coverage: Maybe(mln_engine.Coverage)) {
		self.frames += 1
		thousandths :: proc(share: f64) -> u64 {
			return support.saturating_cast(u64, math.round(share * 1000.0))
		}
		shown, whole: bool
		blank, stand_in: u64
		if shares, ok := coverage.?; ok {
			shown = shares.ideal + shares.stand_in > 0.0
			whole = shares.blank == 0.0 && shares.stand_in == 0.0
			blank = thousandths(shares.blank)
			stand_in = thousandths(shares.stand_in)
		} else {
			blank = 1000
		}
		self.blank += blank
		self.stand_in += stand_in
		if shown && self.first_paint == nil {
			self.first_paint = self.frames
		}
		// A tile whose load failed counts as loaded, so a frame can be
		// `Full` with a parent standing in for it, however small.
		complete := full && shown && whole
		if complete && self.frames > self.rest && self.complete == nil {
			self.complete = self.frames - self.rest
		}
	}

	// Counts `frames_to_complete` from the next frame: the camera has
	// come to rest.
	@(private)
	sight_rest :: proc(self: ^Sight) {
		self.rest = self.frames
		self.complete = nil
	}

	// Whether a frame since the camera came to rest was complete.
	@(private, require_results)
	sight_is_complete :: proc(self: ^Sight) -> bool {
		return self.complete != nil
	}

	// Declares in `bench`:
	// - `blank_area_frames` and `stand_in_area_frames`: the share of the
	//   view that nothing drew, and that a parent or children of a tile
	//   that hadn't loaded drew, summed over the frames, in thousandths of
	//   the view: a wholly blank frame adds 1000;
	// - `frames_to_first_paint`, with `first_paint`: the frames until one
	//   drew a tile;
	// - `frames_to_complete`, with `complete`: the frames from the
	//   camera's rest until one showed everything the view needs: each
	//   tile it wants drawn at its own zoom, and everything else loaded
	//   (`mln_engine.Render_Mode.Full`), or all the frames since, if none did.
	@(private)
	sight_declare :: proc(self: ^Sight, bench: ^Bench, first_paint, complete: bool) {
		bench_count(bench, "blank_area_frames", self.blank)
		bench_count(bench, "stand_in_area_frames", self.stand_in)
		if first_paint {
			bench_count(bench, "frames_to_first_paint", self.first_paint.? or_else self.frames)
		}
		if complete {
			bench_count(bench, "frames_to_complete", self.complete.? or_else self.frames - self.rest)
		}
	}

	// A continuous map over a `Network`, and a `Disk_Cache` if it has one,
	// on a frontend of its own. Each frame runs the work between frames, draws
	// the frame and starts the transfers it asked for, all at one time of the
	// network's clock, which then moves a frame on.
	//
	// A movable value; free it with `online_map_destroy`.
	@(private)
	Online_Map :: struct {
		// The map before the network, whose file source it holds.
		map_:    Headless_Map `debug:"map"`, // Owned.
		network: Network, // Owned.
		sight:   Sight,
	}

	// A map on `frontend` at `camera`, whose style loads from the server over
	// `network`, through `cache` unless it is nil.
	//
	// Takes ownership of `frontend`, `network` and `cache`, a strong reference.
	// Returns memory from `allocator`; free it with `online_map_destroy`.
	@(private, require_results)
	online_map_make :: proc(
		frontend: Frontend,
		network: Network,
		cache: ^Disk_Cache,
		camera: ^mln_engine.Camera_Options,
		allocator := context.allocator,
	) -> Online_Map {
		frontend, network := frontend, network
		mln_engine.measure_coverage()
		file_source := network_file_source(&network, &frontend.pool, &cache.cache if cache != nil else nil, allocator)
		map_ := headless_map_make(frontend, .Continuous, file_source, allocator)
		headless_map_jump(&map_, camera)
		headless_map_load_style_url(&map_, SERVER_STYLE_URL)
		return {map_ = map_, network = network}
	}

	@(private)
	online_map_destroy :: proc(self: ^Online_Map) {
		headless_map_destroy(&self.map_)
		network_destroy(&self.network)
		self^ = {}
	}

	// Draws a frame as one measured part of `bench`, and counts what it
	// showed. The network's clock moves on outside the part.
	@(private)
	online_map_frame :: proc(self: ^Online_Map, bench: ^Bench) -> Frame_Status {
		status := bench_measure(bench, online_map_step, self)
		sight_observe(&self.sight, status.mode == .Full, mln_engine.take_coverage())
		network_advance(&self.network)
		return status
	}

	// Draws frames, unmeasured and uncounted, until one shows the view
	// complete with nothing left to animate and nothing in flight.
	@(private)
	online_map_settle :: proc(self: ^Online_Map) {
		for _ in 0 ..< SETTLE_LIMIT {
			status := online_map_step(self)
			_ = mln_engine.take_coverage()
			network_advance(&self.network)
			if status.mode == .Full && !status.needs_repaint && network_is_idle(&self.network) {
				return
			}
		}
		fmt.panicf("the view isn't settled after %d frames", SETTLE_LIMIT)
	}

	// The work between frames, the frame, and the transfers it asked for.
	@(private = "file")
	online_map_step :: proc(self: ^Online_Map) -> Frame_Status {
		online_map_work(self)
		status := headless_map_draw_frame(&self.map_)
		online_map_work(self)
		return status
	}

	// Runs the network's answers and the online file source, and the
	// map's background work, until neither has anything to do.
	@(private = "file")
	online_map_work :: proc(self: ^Online_Map) {
		for {
			any_ := network_pump(&self.network)
			// Both run, whatever the first says.
			worked := headless_map_wait_for_workers(&self.map_)
			if !(any_ || worked) {
				return
			}
		}
	}
}
