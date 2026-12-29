package mln_tools_bench

// feature: bench
@(require) import "base:runtime"

// feature: bench
@(require) import "core:fmt"

// feature: bench
@(require) import mln_builtins "mln:builtins"
import mln_engine "mln:engine"
// feature: bench
@(require) import mln_style "mln:style"
// feature: bench
@(require) import "mln:support"

// The tile worker codec: a tile's layout job and the laid-out tile that
// answers it, each encoded into bytes on one side and decoded on the
// other, as they cross between the map and a worker instance in the
// browser build, where each instance has a memory of its own.
//
// The codec is the renderer's, reached through its `bench` entry points
// (engine/bench.odin).

@(private, rodata)
worker_codec_scenarios := [?]Scenario {
	{
		name = "micro/worker-codec/tile/sparse",
		kind = .Micro,
		question = "What does a sparse tile's job and its laid-out reply cost to cross between the map and a worker instance?",
		run = tile_sparse,
	},
	{
		name = "micro/worker-codec/tile/dense",
		kind = .Micro,
		question = "What does a dense tile's job and its laid-out reply cost to cross between the map and a worker instance?",
		run = tile_dense,
	},
}

// The sparse street tile (`SPARSE`) with all of Liberty's layers: its
// job (the tile's data, and keys of the style's layers, which an earlier
// job of the instance defined) encoded on the map side and decoded on the
// worker's, then the worker's reply (the tile's buckets, their vertices and
// indices as payloads beside the bytes, and its feature index) encoded on
// the worker's side and decoded on the map's. The layout between the two
// isn't measured.
@(private = "file")
tile_sparse :: proc(bench: ^Bench) {
	cross(bench, SPARSE)
}

// `tile_sparse` for the dense tile (`DENSE`).
@(private = "file")
tile_dense :: proc(bench: ^Bench) {
	cross(bench, DENSE)
}

@(private = "file")
cross :: proc(bench: ^Bench, tile: Street_Tile) {
	when mln_engine.FEATURE_BENCH {
		fixtures := fixtures_open(bench)
		defer fixtures_destroy(&fixtures)
		Env :: struct {
			layout: Street_Layout, // Owned.
			codec:  mln_engine.Codec, // Owned.
			reply:  mln_engine.Worker_Reply, // Owned.
		}
		env: Env
		{
			style := loaded_liberty(&fixtures)
			defer mln_style.style_destroy(&style)
			env.layout = street_layout_make(
				&fixtures,
				&style,
				proc(type_name: string) -> bool {return true},
				tile.id.z,
				tile.id.x,
				tile.id.y,
			)
		}
		defer street_layout_destroy(&env.layout)
		{
			registry_ := mln_builtins.registry()
			defer support.arc_release(registry_)
			env.codec = mln_engine.codec_make(registry_)
		}
		defer mln_engine.codec_destroy(&env.codec)
		// The instance's first job defines the style's layers there, once.
		{
			job, err := mln_engine.codec_send(&env.codec, &env.layout.job, street_layout_data(&env.layout))
			micro_ensure(err)
			env.reply = mln_engine.worker_job_run(job)
		}
		defer mln_engine.worker_reply_destroy(&env.reply)
		buckets: int
		{
			laid_out, err := mln_engine.codec_reply(&env.codec, &env.reply)
			micro_ensure(err)
			buckets = mln_engine.laid_out_buckets(&laid_out)
			mln_engine.laid_out_destroy(&laid_out)
		}
		ensure(buckets > 0, "the tile has buckets")

		Job_Result :: struct {
			value: mln_engine.Worker_Job,
			err:   mln_style.Error,
		}
		Laid_Out_Result :: struct {
			value: mln_engine.Laid_Out,
			err:   mln_style.Error,
		}
		for _ in 0 ..< tile.repeats {
			runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
			job := bench_measure(bench, proc(captures: ^Env) -> (result: Job_Result) {
					result.value, result.err = mln_engine.codec_send(
						&captures.codec,
						&captures.layout.job,
						street_layout_data(&captures.layout),
					)
					return
				}, &env)
			micro_ensure(job.err)
			mln_engine.worker_job_destroy(&job.value)
			laid_out := bench_measure(bench, proc(captures: ^Env) -> (result: Laid_Out_Result) {
					result.value, result.err = mln_engine.codec_reply(&captures.codec, &captures.reply)
					return
				}, &env)
			micro_ensure(laid_out.err)
			found := mln_engine.laid_out_buckets(&laid_out.value)
			fmt.ensuref(found == buckets, "%d buckets, not %d", found, buckets)
			mln_engine.laid_out_destroy(&laid_out.value)
		}
		bench_per(bench, "tile", tile.repeats)
	}
}
