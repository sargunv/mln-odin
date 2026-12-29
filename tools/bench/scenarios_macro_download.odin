package mln_tools_bench

// An offline region downloaded into a database on disk, its style,
// sprite, glyphs and tiles from a server over the simulated network
// (support_network.odin).

// feature: bench
@(require) import "base:runtime"

// feature: bench
@(require) import "core:fmt"
// feature: bench
@(require) import "core:os"
// feature: bench
@(require) import "core:strings"

// feature: bench
@(require) import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
// feature: bench
@(require) import mln_style "mln:style"
import "mln:support"
// feature: bench
@(require) import mln_bench_workload "mln:tools/bench/workload"
// feature: bench
@(require) import common "mln:tools/common"

@(private, rodata)
download_scenarios := [?]Scenario {
	{
		name = "macro/download/bay-area",
		kind = .Macro,
		question = "What does downloading an offline region of a city and its surroundings, from zoom 0 to 14, cost per tile?",
		run = bay_area,
	},
}

// How many frames the download may take: a minute.
@(private = "file")
FRAME_LIMIT :: u64(3_600)

// The download's last status, as its observer hears it: always behind its
// reference count, which the observer shares.
@(private = "file")
Progress :: struct {
	using arc:               support.Arc,
	offline_region_observer: mln_engine.Offline_Region_Observer,
	status:                  mln_engine.Offline_Region_Status, // Cell: single-thread
}

// Returns memory from `allocator`; release it with `support.arc_release`.
@(private = "file", require_results)
progress_create :: proc(allocator := context.allocator) -> ^Progress {
	progress := support.arc_create(Progress{}, proc(self: ^Progress) {self.offline_region_observer = {}}, allocator)
	progress.offline_region_observer = {
		owner  = &progress.arc,
		vtable = &progress_vtable,
	}
	return progress
}

@(private = "file", rodata)
progress_vtable := mln_engine.Offline_Region_Observer_VTable {
	status_changed = progress_status_changed,
}

// `Offline_Region_Observer_VTable.status_changed` of a `Progress`.
@(private = "file")
progress_status_changed :: proc(
	offline_region_observer: ^mln_engine.Offline_Region_Observer,
	status: mln_engine.Offline_Region_Status,
) {
	container_of(offline_region_observer, Progress, "offline_region_observer").status = status
}

// The question: what does downloading the San Francisco Bay Area for
// offline use cost, Liberty's style and its tiles of zooms 0 to 14, per
// tile: queuing the 5,969 tiles that the region covers, requesting each,
// and storing what comes in a database on disk? The server holds central
// San Francisco's 250 tiles and answers each other tile with a 404, as a
// tile server does a tile it lacks, which the download stores as a tile
// with no content: the fixtures hold too few tiles for a region of
// thousands. Every tile goes through the same queue, request and insert;
// only those with content are compressed and stored with their data. Over
// `LOCAL`, each answer comes the frame after its request, since the question
// is the device's work, not the wait. Each frame is a part, from creating the
// region until it has every resource; the network's work between frames is
// left out. The heap counts are this program's allocator's: SQLite's own
// allocations, its page cache included, aren't counted.
@(private = "file")
bay_area :: proc(bench: ^Bench) {
	when mln_engine.HAS_CACHE_DATABASE && mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		style := macro_value(mln_bench_workload.snapshot_style(&fixtures, .Street))
		server := server_create(&fixtures, style, .Tiles)
		delete(style)
		Env :: struct {
			network:    Network, // Owned.
			database:   mln_engine.Region_Worker_Region_Worker, // Owned.
			definition: mln_engine.Offline_Region_Definition, // Owned.
			progress:   ^Progress, // Strong.
		}
		env: Env
		env.network = network_make(server, LOCAL)
		defer network_destroy(&env.network)
		dir, dir_err := os.make_directory_temp("", ".tmp*", context.allocator)
		if message, failed := common.path_error("a temporary directory", dir_err).?; failed {
			panic(message)
		}
		defer {
			_ = os.remove_all(dir)
			delete(dir)
		}
		path := support.path_join(dir, "offline.db")
		defer delete(path)
		_, ok := support.utf8_validate(transmute([]u8)path)
		ensure(ok, "a UTF-8 path")
		env.database = mln_engine.region_worker_region_worker_make(
			path,
			network_online(&env.network),
			mln_builtins.registry(),
		)
		defer mln_engine.region_worker_region_worker_destroy(&env.database)
		bounds := mln_style.lat_lng_bounds_hull(
			macro_lat_lng(37.2, -123.0, "a point"),
			macro_lat_lng(38.3, -121.5, "a point"),
		)
		definition, definition_err := mln_engine.offline_tile_pyramid_region_definition_make(
			SERVER_STYLE_URL,
			bounds,
			0.0,
			14.0,
			1.0,
			false,
		)
		micro_expect(definition_err, "a region")
		env.definition = definition
		defer mln_engine.offline_region_definition_destroy(&env.definition)

		env.progress = progress_create()
		defer support.arc_release(env.progress)
		bench_measure(
			bench,
			proc(env: ^Env) {
				// What the database leaves in temp memory.
				runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
				observer := support.arc_clone(env.progress)
				err := mln_engine.region_worker_region_worker_download(
					&env.database,
					&env.definition,
					&observer.offline_region_observer,
				)
				if err != nil {
					b := strings.builder_make(context.temp_allocator)
					mln_engine.database_error_format(&b, err)
					fmt.panicf("the download starts: %s", strings.to_string(b))
				}
			},
			&env,
		)
		for frame := u64(1); true; frame += 1 {
			bench_measure(
				bench,
				proc(env: ^Env) {
					for {
						runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
						// Both run in each turn: the second also when the first
						// did something.
						pumped := network_pump(&env.network)
						ran := mln_engine.region_worker_region_worker_run(&env.database)
						if !(pumped || ran) {
							return
						}
					}
				},
				&env,
			)
			network_advance(&env.network)
			if env.progress.status.download_state == .Inactive && network_is_idle(&env.network) {
				break
			}
			fmt.ensuref(frame < FRAME_LIMIT, "the download isn't done after %d frames", FRAME_LIMIT)
		}
		status := env.progress.status
		ensure(mln_engine.offline_region_status_complete(&status), "the download has every resource")
		bench_per(bench, "tile", status.required_tile_count)
		bench_count(bench, "tiles_stored", status.completed_tile_count)
		bench_bytes(bench, "bytes_stored", status.completed_resource_size)
		counts := network_counts(&env.network)
		counts_declare(&counts, bench, {})
	}
}
