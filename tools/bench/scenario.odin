package mln_tools_bench

// What a scenario is, and `Bench`, through which it measures.

import "base:runtime"

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:time"

import mln_style "mln:style"
import "mln:support"

// Whether a scenario runs one pipeline stage as a function over data, or a
// map doing something a user waits for or feels.
// derive(Json)
@(private)
Kind :: enum {
	Micro,
	Macro,
}

// One benchmark scenario, run in a process of its own.
//
// `name` is a path of lowercase segments: the kind, then the pipeline stage
// (micro) or the operation (macro), then the case or workload, and a size
// last where the scenario runs at two:
// `micro/expression/parse/liberty`, `macro/frame/street`,
// `micro/geojson/parse/large`.
// derive(Json)
@(private)
Scenario :: struct {
	name:     string, // A constant.
	kind:     Kind,
	// The one question its numbers answer, as `mln-bench list` and the
	// README show it.
	question: string, // A constant.
	// Sets the scenario up, measures it through the `Bench` and declares
	// its own metrics there. It does the same work on every run and every
	// machine. A failure crashes, which fails the scenario's process.
	run:      proc(bench: ^Bench) `json:"-"`,
}

// Whether a metric counts work, which repeats across runs, or times it,
// which doesn't, or counts what the measured work started from.
// derive(Json)
@(private)
Metric_Kind :: enum {
	Count,
	Time,
	// A count of the state that the scenario's setup left, such as the
	// heap live when measuring began: what the counts start from, which
	// `mln-bench compare` shows beside them and never marks.
	Context,
}

// derive(Json)
@(private)
Unit :: enum {
	// A number of things: instructions, allocations, frames.
	Count,
	Bytes,
	// Milliseconds, the unit of every time.
	Ms,
}

// One number a scenario's run gave. Lower is better for every metric.
// derive(Json)
@(private)
Metric :: struct {
	name:  string, // Owned.
	kind:  Metric_Kind,
	unit:  Unit,
	value: f64,
}

// Frees the name, which came from `allocator`.
@(private)
metric_destroy :: proc(self: ^Metric, allocator := context.allocator) {
	delete(self.name, allocator)
	self^ = {}
}

@(private, require_results)
metric_equal :: proc(a, b: ^Metric) -> bool {
	return a^ == b^
}

// Frees the metrics of a list and the array, all from the array's allocator,
// and leaves nil.
@(private)
metrics_destroy :: proc(list: ^[dynamic]Metric) {
	support.destroy_all(list[:], metric_destroy, list.allocator)
	delete(list^)
	list^ = nil
}

// The metrics every scenario reports, in this order, before its own:
// - `instructions`: retired by every thread of the process, where the
//   system counts them;
// - `allocations` and `allocated`: heap allocations of every thread and
//   the bytes they asked for;
// - `start_heap`: the heap bytes live when measuring began, what the
//   scenario's setup left (a `Metric_Kind.Context`);
// - `peak_heap` and `absolute_peak_heap`: the most heap bytes live at
//   once, above `start_heap` and in all;
// - `retained_heap` and `absolute_end_heap`: the heap bytes live at the
//   end, above `start_heap` and in all;
// - `wall` and `cpu`: wall-clock time, and the CPU time of every thread;
// - `gpu`: the time the GPU spent in the render passes of the frames
//   drawn, where the device times them (`gpu_time`).
//
// Each covers only what runs inside `bench_measure`, on every thread of
// the process while it runs.
@(private)
STANDARD_METRICS :: [11]string {
	"instructions",
	"allocations",
	"allocated",
	"start_heap",
	"peak_heap",
	"absolute_peak_heap",
	"retained_heap",
	"absolute_end_heap",
	"wall",
	"cpu",
	"gpu",
}

// What one measured part counted, and how long it took.
@(private)
Part :: struct {
	instructions: Maybe(u64),
	allocations:  u64,
	allocated:    u64,
	wall:         time.Duration,
	// Nil where no device timed the GPU's work.
	gpu:          Maybe(time.Duration),
}

// What one unit of a scenario's work is, and how many the measured parts did.
@(private)
Bench_Per :: struct {
	unit:  string, // Owned.
	count: u64,
}

// What a scenario measures through: the measured parts of its run, its own
// metrics, and what the environment adds that the runner can't see.
//
// It owns what it holds, from its `allocator`. Use it up with `bench_finish`, or
// free it with `bench_destroy`.
@(private)
Bench :: struct {
	// Live heap bytes when the first measured part began.
	start_heap:   Maybe(i64),
	measuring:    bool,
	// Nil once a part ran where the counters couldn't be read.
	instructions: Maybe(u64),
	// What each measured part counted, in order.
	parts:        [dynamic]Part, // Owned.
	// Whether each measured part is one unit of the scenario's work
	// (`bench_per_part`).
	per_part:     bool,
	allocations:  u64,
	allocated:    u64,
	// The most live heap bytes at once during any measured part, and those
	// live at the end of the last.
	peak_heap:    i64,
	end_heap:     i64,
	wall:         time.Duration,
	cpu:          time.Duration,
	own:          [dynamic]Metric, // Owned.
	// What one unit of the scenario's work is, and how many the measured
	// parts did (`bench_per`).
	per:          Maybe(Bench_Per), // Owned.
	gpu:          Maybe(Gpu), // Owned.
	// The hash of the fixture manifest the scenario read, which
	// `fixtures_open` sets.
	fixtures:     Maybe(string), // Owned.
	// Where the scenario writes the last image it drew as a PNG, when
	// `mln-bench run --images` asks for it.
	image:        Maybe(string), // Borrowed: valid for the process.
	allocator:    runtime.Allocator,
}

// Returns memory from `allocator`; use it up with `bench_finish`, or free it
// with `bench_destroy`.
@(private, require_results)
bench_make :: proc(allocator := context.allocator) -> Bench {
	return {
		instructions = u64(0),
		parts = make([dynamic]Part, allocator),
		own = make([dynamic]Metric, allocator),
		allocator = allocator,
	}
}

@(private)
bench_destroy :: proc(self: ^Bench) {
	delete(self.parts)
	metrics_destroy(&self.own)
	if per, ok := self.per.?; ok {
		delete(per.unit, self.allocator)
	}
	if gpu, ok := &self.gpu.?; ok {
		gpu_destroy(gpu, self.allocator)
	}
	delete(self.fixtures.? or_else "", self.allocator)
	self^ = {}
}

// Runs `work` as a measured part of the scenario: the standard metrics
// add up over every part. Setup stays outside, and so does anything a
// scenario does between parts, such as reading back an image. The heap
// metrics count the live bytes when the first part began, the most live
// at once during any part and those live at the end of the last, so
// that what a scenario allocates in its setup shows apart from what its
// parts do.
//
// `work` runs once, with `data`; its result, if any, is the caller's.
@(private)
bench_measure :: proc {
	bench_measure_value,
	bench_measure_value_data,
	bench_measure_plain,
	bench_measure_plain_data,
}

@(private)
bench_measure_value :: proc(self: ^Bench, work: proc() -> $R) -> R {
	work := work
	return bench_measure_value_data(self, proc(work: ^proc() -> R) -> R {return work^()}, &work)
}

@(private)
bench_measure_plain :: proc(self: ^Bench, work: proc()) {
	work := work
	bench_measure_plain_data(self, proc(work: ^proc()) {work^()}, &work)
}

@(private)
bench_measure_value_data :: #force_inline proc(self: ^Bench, work: proc(data: ^$D) -> $R, data: ^D) -> R {
	// A `^D` and a `rawptr` are passed alike. The one body for every `D` calls
	// `work` through a pointer, so that no part is inlined into its
	// measurement.
	return bench_measure_value_work(self, transmute(proc(data: rawptr) -> R)work, data)
}

@(private)
bench_measure_plain_data :: #force_inline proc(self: ^Bench, work: proc(data: ^$D), data: ^D) {
	bench_measure_plain_work(self, transmute(proc(data: rawptr))work, data)
}

@(private = "file")
bench_measure_value_work :: proc(self: ^Bench, work: proc(data: rawptr) -> $R, data: rawptr) -> R {
	start := bench_part_begin(self)
	result := work(data)
	bench_part_end(self, start)
	return result
}

@(private = "file")
bench_measure_plain_work :: proc(self: ^Bench, work: proc(data: rawptr), data: rawptr) {
	start := bench_part_begin(self)
	work(data)
	bench_part_end(self, start)
}

// What the counters said when a part began.
@(private = "file")
Part_Start :: struct {
	heap:         Heap,
	gpu:          Maybe(time.Duration),
	instructions: Maybe(u64),
	cpu:          time.Duration,
	wall:         time.Tick,
}

@(private = "file")
bench_part_begin :: #force_inline proc(self: ^Bench) -> (start: Part_Start) {
	ensure(!self.measuring, "measure() inside measure()")
	self.measuring = true
	start.heap = heap()
	if self.start_heap == nil {
		self.start_heap = start.heap.live
	}
	reset_peak()
	// The clocks last at the start and first at the end, so that they
	// leave out reading the counters. Reading the GPU's time takes what
	// it finished before the part, which the part leaves out.
	if elapsed, timed := gpu_time(); timed {
		start.gpu = elapsed
	}
	if count, counted := instructions(); counted {
		start.instructions = count
	}
	start.cpu = process_cpu()
	start.wall = mln_style.clock_now(nil)
	return start
}

@(private = "file")
bench_part_end :: #force_inline proc(self: ^Bench, start: Part_Start) {
	wall := time.tick_diff(start.wall, mln_style.clock_now(nil))
	cpu_ := max(process_cpu() - start.cpu, 0)
	part: Part
	if instructions_end, counted := instructions(); counted {
		if before, ok := start.instructions.?; ok {
			part.instructions = instructions_end - before
		}
	}
	// A device made during the part starts timing at zero.
	if gpu_end, timed := gpu_time(); timed {
		part.gpu = max(gpu_end - (start.gpu.? or_else 0), 0)
	}
	end := heap()

	total, counted := self.instructions.?
	of_part, part_counted := part.instructions.?
	self.instructions = nil
	if counted && part_counted {
		self.instructions = total + of_part
	}
	part.allocations = end.allocations - start.heap.allocations
	part.allocated = end.allocated - start.heap.allocated
	part.wall = wall
	append(&self.parts, part)
	self.allocations += part.allocations
	self.allocated += part.allocated
	self.peak_heap = max(self.peak_heap, peak())
	self.end_heap = end.live
	self.wall += wall
	self.cpu += cpu_
	self.measuring = false
}

// Declares a count of the scenario's own, such as frames drawn.
@(private)
bench_count :: proc(self: ^Bench, name: string, value: u64) {
	bench_add(self, name, .Count, .Count, f64(value))
}

// Declares a count of bytes of the scenario's own, such as GPU buffers.
@(private)
bench_bytes :: proc(self: ^Bench, name: string, value: u64) {
	bench_add(self, name, .Count, .Bytes, f64(value))
}

// Declares that the measured parts did `n` units of the scenario's
// work, such as frames or tiles, called `unit`: the run reports
// `instructions`, `allocations` and `allocated` per unit too, as
// `<metric>_per_<unit>`.
@(private)
bench_per :: proc(self: ^Bench, unit: string, n: u64) {
	ensure(self.per == nil, "per() twice")
	fmt.ensuref(n > 0, "%s: no units", unit)
	self.per = Bench_Per{strings.clone(unit, self.allocator), n}
}

// Declares that each measured part was one unit of the scenario's
// work, such as a frame, a tile or an edit, called `unit`: as
// `bench_per` does, and the run reports how the units' counts
// and times spread too, as `<metric>_per_<unit>_p50`, `_p90` and `_max`
// (nearest rank). The costliest units, such as a frame that crosses the
// antimeridian or the one where a tile arrives, show there however few
// they are among the rest.
@(private)
bench_per_part :: proc(self: ^Bench, unit: string) {
	parts := u64(len(self.parts))
	fmt.ensuref(parts >= 2, "%s: per_part needs two measured parts or more", unit)
	bench_per(self, unit, parts)
	self.per_part = true
}

@(private = "file")
bench_add :: proc(self: ^Bench, name: string, kind: Metric_Kind, unit: Unit, value: f64) {
	declared := false
	for standard in STANDARD_METRICS {
		declared ||= standard == name
	}
	for metric in self.own {
		declared ||= metric.name == name
	}
	fmt.ensuref(!declared, "metric %s declared twice", name)
	metrics_append(&self.own, name, kind, unit, value)
}

// Appends a metric of a copy of `name`, from the list's allocator.
@(private = "file")
metrics_append :: proc(metrics: ^[dynamic]Metric, name: string, kind: Metric_Kind, unit: Unit, value: f64) {
	append(metrics, Metric{name = strings.clone(name, metrics.allocator), kind = kind, unit = unit, value = value})
}

// The standard metrics, then the scenario's own.
//
// Takes ownership of `self`: the caller's copy is dead. Returns memory from the
// bench's allocator; free it with `metrics_destroy`.
@(private, require_results)
bench_finish :: proc(self: Bench) -> [dynamic]Metric {
	self := self
	defer bench_destroy(&self)
	start_heap, measured := self.start_heap.?
	ensure(measured, "the scenario measured nothing")
	metrics := make([dynamic]Metric, self.allocator)
	if instructions, ok := self.instructions.?; ok {
		metrics_append(&metrics, "instructions", .Count, .Count, f64(instructions))
	}
	metrics_append(&metrics, "allocations", .Count, .Count, f64(self.allocations))
	metrics_append(&metrics, "allocated", .Count, .Bytes, f64(self.allocated))
	metrics_append(&metrics, "start_heap", .Context, .Bytes, f64(start_heap))
	metrics_append(&metrics, "peak_heap", .Count, .Bytes, f64(self.peak_heap - start_heap))
	metrics_append(&metrics, "absolute_peak_heap", .Count, .Bytes, f64(self.peak_heap))
	metrics_append(&metrics, "retained_heap", .Count, .Bytes, f64(self.end_heap - start_heap))
	metrics_append(&metrics, "absolute_end_heap", .Count, .Bytes, f64(self.end_heap))
	metrics_append(&metrics, "wall", .Time, .Ms, ms(self.wall))
	metrics_append(&metrics, "cpu", .Time, .Ms, ms(self.cpu))
	// A part without a time after a timed one ran once the GPU's time
	// became unknown.
	gpu: Maybe(time.Duration)
	for part in self.parts {
		of_part, timed := part.gpu.?
		if timed {
			gpu = (gpu.? or_else 0) + of_part
		} else if gpu != nil {
			gpu = nil
			break
		}
	}
	if gpu_, ok := gpu.?; ok {
		metrics_append(&metrics, "gpu", .Time, .Ms, ms(gpu_))
	}
	if per, ok := self.per.?; ok {
		unit, n := per.unit, f64(per.count)
		totals := len(metrics)
		for i in 0 ..< totals {
			metric := metrics[i]
			switch metric.name {
			case "instructions", "allocations", "allocated":
				name := fmt.tprintf("%s_per_%s", metric.name, unit)
				metrics_append(&metrics, name, .Count, metric.unit, metric.value / n)
			}
		}
		if self.per_part {
			spread := spread_of_parts(self.parts[:], unit, self.allocator)
			append(&metrics, ..spread[:])
			delete(spread)
		}
	}
	append(&metrics, ..self.own[:])
	// Their names are `metrics`' now.
	clear(&self.own)
	return metrics
}

// The 50th and 90th percentiles and the largest of each part's
// instructions, allocations, bytes allocated, wall time, and GPU time
// where every part has one.
//
// Returns memory from `allocator`; free it with `metrics_destroy`.
@(private, require_results)
spread_of_parts :: proc(parts: []Part, unit: string, allocator := context.allocator) -> [dynamic]Metric {
	add :: proc(metrics: ^[dynamic]Metric, unit, name: string, kind: Metric_Kind, metric_unit: Unit, values: []f64) {
		slice.sort_by_cmp(values, f64_total_cmp)
		Suffix :: struct {
			name:    string,
			percent: int,
		}
		for suffix in ([]Suffix{{"p50", 50}, {"p90", 90}, {"max", 100}}) {
			index := max(support.div_ceil(len(values) * suffix.percent, 100), 1) - 1
			name_ := fmt.tprintf("%s_per_%s_%s", name, unit, suffix.name)
			metrics_append(metrics, name_, kind, metric_unit, values[index])
		}
	}
	metrics := make([dynamic]Metric, allocator)
	values := make([]f64, len(parts), context.temp_allocator)
	counted := true
	for part, i in parts {
		n, ok := part.instructions.?
		counted &&= ok
		values[i] = f64(n)
	}
	if counted {
		add(&metrics, unit, "instructions", .Count, .Count, values)
	}
	for part, i in parts {
		values[i] = f64(part.allocations)
	}
	add(&metrics, unit, "allocations", .Count, .Count, values)
	for part, i in parts {
		values[i] = f64(part.allocated)
	}
	add(&metrics, unit, "allocated", .Count, .Bytes, values)
	for part, i in parts {
		values[i] = ms(part.wall)
	}
	add(&metrics, unit, "wall", .Time, .Ms, values)
	timed := true
	for part, i in parts {
		gpu, ok := part.gpu.?
		timed &&= ok
		values[i] = ms(gpu)
	}
	if timed {
		add(&metrics, unit, "gpu", .Time, .Ms, values)
	}
	return metrics
}

@(private = "file", require_results)
ms :: proc(duration: time.Duration) -> f64 {
	return time.duration_seconds(duration) * 1000.0
}
