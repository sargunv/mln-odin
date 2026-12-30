package mln_engine

// feature: bench
@(require) import "base:runtime"
// feature: bench
@(require) import "core:strings"
// feature: bench
@(require) import "core:sync"
// feature: bench
@(require) import mln_style "mln:style"
// feature: bench
@(require) import "mln:support"
// feature: bench
@(require) import buffa "mln:third_party/buffa"
// feature: bench
@(require) import glam "mln:third_party/glam"

// Entry points to the renderer's internal stages, as procs over data, for the
// benchmarks (tools/bench) to measure. Built only with the `bench` feature, and
// hidden from the documentation: they aren't API.
//
// Each entry point takes and returns public types only, so that the stages'
// internals can change without changing what the benchmarks call.

when FEATURE_BENCH {
	// A vector tile's layout job, as a tile worker runs it once the tile has
	// every glyph and image it needs: the selection of each layer's features,
	// and the buckets and feature index built from them. Free it with
	// `tile_layout_destroy`.
	Tile_Layout :: struct {
		id:               Overscaled_Tile_ID,
		style:            ^Source_Style, // Strong.
		available_images: ^mln_style.Shared_Sorted_Set(string), // Strong.
		params:           Layout_Params,
		resolved:         ^Resolved, // Strong.
	}

	tile_layout_destroy :: proc(self: ^Tile_Layout) {
		support.arc_release(self.style)
		support.arc_release(self.available_images)
		support.arc_release(self.resolved)
		self^ = {}
	}

	// The layout of tile `z`/`x`/`y` of `source` in `style`, by those of
	// the style's visible layers on `source` whose type `include` accepts,
	// evaluated at the tile's zoom as the renderer evaluates them, for a
	// continuous map at pixel ratio 1.
	//
	// It lays `data` out once to find what the layout needs, and resolves
	// that as the renderer would: glyph ranges from the style's glyph URL,
	// whose bytes `load` gives, and images from the style's images, packed
	// into an atlas. Fails for a style without the source, a layer the
	// renderer has no type for, or a layout that fails.
	//
	// `load` gives its bytes from the allocator it is given, or nil for none.
	// Returns memory from `allocator`; free it with `tile_layout_destroy`. The
	// error lives in temp memory.
	tile_layout_make :: proc(
		registry: ^Registry,
		style: ^mln_style.Style,
		source: string,
		include: proc(type_name: string) -> bool,
		z: u8,
		x, y: u32,
		data: ^Tile_Tile_Data,
		load: proc(url: string, allocator: runtime.Allocator, load_data: ^$D) -> (pbf: [dynamic]u8, ok: bool),
		load_data: ^D,
		allocator := context.allocator,
	) -> (
		layout: Tile_Layout,
		err: mln_style.Error,
	) {
		return tile_layout_overscaled(registry, style, source, include, z, x, y, z, data, load, load_data, allocator)
	}

	// `tile_layout_make` for the tile shown at `overscaled_z`, a zoom
	// at or above its own, as a map shows the tiles of its source's highest
	// zoom when it zooms in further: the layers evaluated at that zoom, and
	// the tile's features scaled to it.
	tile_layout_overscaled :: proc(
		registry: ^Registry,
		style: ^mln_style.Style,
		source: string,
		include: proc(type_name: string) -> bool,
		z: u8,
		x, y: u32,
		overscaled_z: u8,
		data: ^Tile_Tile_Data,
		load: proc(url: string, allocator: runtime.Allocator, load_data: ^$D) -> (pbf: [dynamic]u8, ok: bool),
		load_data: ^D,
		allocator := context.allocator,
	) -> (
		layout: Tile_Layout,
		err: mln_style.Error,
	) {
		return tile_layout_overscaled_rawptr(
			registry,
			style,
			source,
			include,
			z,
			x,
			y,
			overscaled_z,
			data,
			(proc(url: string, allocator: runtime.Allocator, load_data: rawptr) -> (pbf: [dynamic]u8, ok: bool))(load),
			load_data,
			allocator,
		)
	}

	@(private)
	tile_layout_overscaled_rawptr :: proc(
		registry: ^Registry,
		style: ^mln_style.Style,
		source: string,
		include: proc(type_name: string) -> bool,
		z: u8,
		x, y: u32,
		overscaled_z: u8,
		data: ^Tile_Tile_Data,
		load: proc(url: string, allocator: runtime.Allocator, load_data: rawptr) -> (pbf: [dynamic]u8, ok: bool),
		load_data: rawptr,
		allocator := context.allocator,
	) -> (
		layout: Tile_Layout,
		err: mln_style.Error,
	) {
		layout = tile_layout_prepare(registry, style, source, include, z, x, y, overscaled_z, allocator) or_return
		result := tile_layout_job(&layout, tile_tile_data_clone(data), allocator)
		defer job_result_destroy(&result)
		switch &answer in result {
		case Dependencies:
			resolved, resolve_err := resolve(&answer, style, load, load_data, allocator)
			if resolve_err != nil {
				err = resolve_err
				break
			}
			support.arc_release(layout.resolved)
			layout.resolved = support.arc_create(resolved, resolved_destroy, allocator)
		case Layout_Output:
		case Job_Result_Failed:
			err = mln_style.error_clone(answer.error, context.temp_allocator)
		case Job_Result_Needs_Data, Raster_Image, DEM_Data, Decoded_Resource:
			err = mln_style.error_failed("a layout job answered as no layout does")
		}
		if err != nil {
			tile_layout_destroy(&layout)
			return {}, err
		}
		return layout, nil
	}

	// The glyphs and texts that `data`, the tile `z`/`x`/`y` of `source`, needs
	// for the layout of the layers `include` takes. Returns memory from
	// `allocator`; free it with `glyph_dependencies_destroy`. The error lives in
	// temp memory.
	tile_layout_discover :: proc(
		registry: ^Registry,
		style: ^mln_style.Style,
		source: string,
		include: proc(type_name: string) -> bool,
		z: u8,
		x, y: u32,
		data: ^Tile_Tile_Data,
		allocator := context.allocator,
	) -> (
		dependencies: Glyph_Dependencies,
		err: mln_style.Error,
	) {
		layout := tile_layout_prepare(registry, style, source, include, z, x, y, z, allocator) or_return
		defer tile_layout_destroy(&layout)
		result := tile_layout_job(&layout, tile_tile_data_clone(data), allocator)
		defer job_result_destroy(&result)
		switch &answer in result {
		case Dependencies:
			dependencies = answer.glyphs
			answer.glyphs = {} // Moved out.
		case Layout_Output:
			dependencies = glyph_dependencies_clone(&answer.deps.glyphs, allocator)
		case Job_Result_Failed:
			err = mln_style.error_clone(answer.error, context.temp_allocator)
		case Job_Result_Needs_Data, Raster_Image, DEM_Data, Decoded_Resource:
			err = mln_style.error_failed("a layout job answered as no layout does")
		}
		return dependencies, err
	}

	// The layout of the layers of `source` that `include` takes, for the tile
	// `z`/`x`/`y` shown at `overscaled_z`, with nothing resolved. Returns memory
	// from `allocator`; free it with `tile_layout_destroy`. The error lives in
	// temp memory.
	@(private = "file")
	tile_layout_prepare :: proc(
		registry: ^Registry,
		style: ^mln_style.Style,
		source: string,
		include: proc(type_name: string) -> bool,
		z: u8,
		x, y: u32,
		overscaled_z: u8,
		allocator := context.allocator,
	) -> (
		layout: Tile_Layout,
		err: mln_style.Error,
	) {
		if mln_style.style_source(style, source) == nil {
			return {}, mln_style.error_invalid_argumentf("the style has no source %s", source)
		}
		if overscaled_z < z {
			return {}, mln_style.error_invalid_argumentf("tile %d/%d/%d shown at zoom %d", z, x, y, overscaled_z)
		}
		parameters := mln_style.property_evaluation_parameters_make(f64(overscaled_z))
		layers := make([dynamic]^Erased_Evaluated_Layer, allocator)
		it := mln_style.style_layers(style)
		for layer in mln_style.style_layers_next(&it) {
			layer_style := layer.style
			base := mln_style.erased_layer_style_base(layer_style)
			type_name := mln_style.erased_layer_style_type_name(layer_style)
			if base.source != source || base.visibility == .None || !include(type_name) {
				continue
			}
			render_layer: ^Render_Layer
			if layer_type := registry_layer_type(registry, type_name); layer_type != nil {
				render_layer = erased_layer_type_create_render_layer(layer_type, layer_style, allocator)
				erased_layer_type_release(layer_type)
			}
			if render_layer == nil {
				for evaluated in layers {
					erased_evaluated_layer_release(evaluated)
				}
				delete(layers)
				return {}, mln_style.error_invalid_argumentf("no render layer for %s", mln_style.layer_id(layer))
			}
			render_layer_evaluate(render_layer, &parameters)
			append(&layers, erased_evaluated_layer_retain(render_layer_base(render_layer).evaluated_properties))
			render_layer_destroy(render_layer)
		}

		font_faces := style.font_faces
		images := mln_style.sorted_set_make(string, mln_style.value_object_destroy_key, allocator = allocator)
		for image in style.images.image_list {
			mln_style.sorted_set_insert(&images, strings.clone(image.id, allocator))
		}
		layout = Tile_Layout {
			id = overscaled_tile_id_make(overscaled_z, 0, mln_style.canonical_tile_id_make(z, x, y)),
			style = support.arc_create(
				Source_Style {
					version = 0,
					layers = layers,
					transforms = support.arc_create(
						source_transforms_default(allocator),
						source_transforms_destroy,
						allocator,
					),
					global_state = support.arc_clone(style.global_state),
					font_faces = style_font_faces(
						&font_faces.font_faces if font_faces != nil else nil,
						nil,
						allocator,
					),
					glyph_url = strings.clone(mln_style.style_glyph_url(style), allocator),
					world = mln_style.style_world(style),
					contents_allocator = allocator,
				},
				source_style_destroy,
				allocator,
			),
			available_images = support.arc_create(
				mln_style.Shared_Sorted_Set(string){sorted_set = images},
				mln_style.shared_sorted_set_destroy,
				allocator,
			),
			params = Layout_Params {
				mode = .Continuous,
				pixel_ratio = 1.0,
				subdivision_granularity = mln_style.projection_subdivision_granularity(style.projection),
				first_load = true,
			},
			resolved = support.arc_create(resolved_default(allocator), resolved_destroy, allocator),
		}
		return layout, nil
	}

	// Lays `data` out, as the job that a tile worker runs once its glyphs
	// and images are resolved: the result holds the tile's buckets. Takes
	// ownership of `data`. Returns memory from `allocator`; free it with
	// `laid_out_destroy`. The error lives in temp memory.
	tile_layout_run :: proc(
		self: ^Tile_Layout,
		data: Tile_Tile_Data,
		allocator := context.allocator,
	) -> (
		laid_out: Laid_Out,
		err: mln_style.Error,
	) {
		result := tile_layout_job(self, data, allocator)
		defer job_result_destroy(&result)
		switch &answer in result {
		case Layout_Output:
			laid_out = {
				id     = self.id,
				result = answer.result,
			}
			answer.result = {} // Moved out.
		case Job_Result_Failed:
			err = mln_style.error_clone(answer.error, context.temp_allocator)
		case Dependencies, Job_Result_Needs_Data, Raster_Image, DEM_Data, Decoded_Resource:
			err = mln_style.error_failed("the layout needs what it didn't need before")
		}
		return laid_out, err
	}

	// Sets the feature state of `laid_out`'s buckets, a layout of this
	// tile, to `states`, as a tile does when a map's feature state
	// changes: each bucket whose paint depends on feature state evaluates
	// that paint again for the features that have a state.
	tile_layout_set_feature_state :: proc(self: ^Tile_Layout, laid_out: ^Laid_Out, states: ^Layer_Feature_States) {
		delete(layout_result_set_feature_state(&laid_out.result, states), context.allocator)
	}

	// Takes ownership of `data`. Returns memory from `allocator`; free it with
	// `job_result_destroy`.
	@(private = "file", require_results)
	tile_layout_job :: proc(self: ^Tile_Layout, data: Tile_Tile_Data, allocator := context.allocator) -> Job_Result {
		return inline_workers_run(tile_layout_run_of(self, data, 1, allocator), allocator).result
	}

	// The job of `data`'s layout, as the tile's `generation`th. Takes ownership of
	// `data`. Returns memory from `allocator`; free it with `job_run_destroy`.
	@(private = "file", require_results)
	tile_layout_run_of :: proc(
		self: ^Tile_Layout,
		data: Tile_Tile_Data,
		generation: u64,
		allocator := context.allocator,
	) -> Job_Run {
		tile := Job_Tile_Key {
			source = Source_Key(1),
			id     = overscaled_tile_id_data_id(self.id),
		}
		key := Data_Key {
			source = Source_Key(1),
			tile   = self.id.canonical,
			load   = generation,
		}
		job := Layout_Job {
			style = support.arc_clone(self.style),
			available_images = support.arc_clone(self.available_images),
			data = Data_Input_Full{key = key, data = data},
			aux_tiles = make([dynamic]Aux_Tile_Input, allocator),
			params = self.params,
			resolved = support.arc_clone(self.resolved),
		}
		return Job_Run {
			id = Job_Id_Tile{tile = tile, generation = generation},
			job = job,
			superseded = support.arc_create(In_Flight_Superseded{}, allocator),
		}
	}

	// A tile's buckets and feature index, as its layout made them. Free it with
	// `laid_out_destroy`.
	Laid_Out :: struct {
		id:     Overscaled_Tile_ID, // The tile laid out.
		result: Layout_Result, // Owned.
	}

	laid_out_destroy :: proc(self: ^Laid_Out) {
		layout_result_destroy(&self.result)
		self^ = {}
	}

	// The number of layers that got a bucket.
	@(require_results)
	laid_out_buckets :: proc(self: ^Laid_Out) -> int {
		return layout_buckets_len(&self.result.layer_render_data)
	}

	// The bucket of the layer `layer_id`, as a `B`; nil for a layer
	// without a bucket or with one of another type. Borrowed: valid while `self`
	// lives.
	@(require_results)
	laid_out_bucket :: proc(self: ^Laid_Out, $B: typeid, layer_id: string) -> ^B {
		laid, ok := layout_buckets_get(&self.result.layer_render_data, layer_id)
		if !ok {
			return nil
		}
		return erased_bucket_downcast_ref(B, laid.bucket)
	}

	// The ground of a frame that drew `tile` alone over the DEM of `dem_id`,
	// the tile or one of its ancestors, the image `dem` in `encoding`, raised
	// by `exaggeration`: what the layers that stand on terrain stand on. Fails
	// for a DEM image that isn't square.
	//
	// A strong reference from `allocator`; release it with `support.arc_release`.
	// The error lives in temp memory.
	bench_ground :: proc(
		tile: Overscaled_Tile_ID,
		dem_id: Overscaled_Tile_ID,
		dem: ^mln_style.Premultiplied_Image,
		encoding: mln_style.Raster_Encoding,
		exaggeration: f32,
		allocator := context.allocator,
	) -> (
		ground: ^Terrain_Elevation,
		err: Maybe(string),
	) {
		dem_data, dem_err := dem_data_make(dem, encoding, allocator)
		if dem_err != nil {
			return nil, dem_err
		}
		defer dem_data_destroy(&dem_data)
		return terrain_elevation_of_tile(tile, dem_id, &dem_data, exaggeration, allocator), nil
	}

	// A layer that `bench_placing_layers` takes: its key and its style.
	Bench_Placing_Layers_Layer :: struct {
		key:   int,
		style: ^mln_style.Erased_Layer_Style, // Borrowed: valid until the call returns.
	}

	// The placing layers of `layers`, bottom to top, each by its key and its
	// style, as a participant alone gets them, at `update`. Returns memory from
	// `allocator`; free it with `placing_layers_destroy`.
	@(require_results)
	bench_placing_layers :: proc(
		layers: []Bench_Placing_Layers_Layer,
		update: ^Update_Parameters,
		allocator := context.allocator,
	) -> Placing_Layers {
		return run_placing_layers(layers, update, allocator)
	}

	// A placement of `layers`, bottom to top, the placing layers of
	// `participant` alone, which it prepared from `buckets`, in a continuous
	// map after one that placed nothing, at `update`. `type` is the table of
	// the participant's type.
	bench_place_alone :: proc(
		type: ^Placement_Type($P, $L, $S, $I, $T),
		participant: ^P,
		layers: ^Placing_Layers,
		update: ^Update_Parameters,
		buckets: ^Held_Buckets,
	) {
		lent := participant_of(type, participant)
		run_place_alone(&lent.erased_placement, layers, update, &buckets.laid_buckets)
	}

	// The render tiles of `ids` in `view`, each with its matrices for the view,
	// as a renderer finds them. Returns memory from `allocator`; free each tile
	// with `render_tile_destroy`.
	@(require_results)
	render_tiles :: proc(ids: []Overscaled_Tile_ID, view: ^View, allocator := context.allocator) -> []Render_Tile {
		transform := transform_parameters_make(view, allocator)
		defer transform_parameters_destroy(&transform)
		tiles := make([dynamic]Render_Tile, 0, len(ids), allocator)
		for id in ids {
			render_tile := render_tile_of_tile_id(overscaled_tile_id_to_unwrapped(id), id, false)
			render_tile_set_projection(&render_tile, &transform)
			append(&tiles, render_tile)
		}
		return tiles[:]
	}

	// The values of a layer `style` of the type `type` at `parameters`, as the
	// renderer evaluates them. Takes ownership of one strong reference to
	// `style`. A new strong reference from `allocator`; release it with
	// `support.arc_release`.
	@(require_results)
	bench_evaluate :: proc(
		type: ^Layer_Type($L, $S, $I, $T),
		style: ^mln_style.Layer_Style(S),
		parameters: ^mln_style.Property_Evaluation_Parameters,
		allocator := context.allocator,
	) -> ^Evaluated_Layer(S) {
		hosted := hosted_make(type, style, allocator)
		defer hosted_destroy(&hosted)
		render_layer_evaluate(&hosted.render_layer, parameters)
		_, values := hosted_layer(&hosted)
		return support.arc_clone(values.evaluated)
	}

	// The copies of buckets that benchmarks' layers place, kept where a tile
	// store would keep the buckets, by their index, which is their keys'
	// `bucket`. The benchmarks' entry points pass no store, so the copies are
	// the thread's, and what places one frees it (`held_buckets_release`).
	//
	// The list and the copies come from `support.process_allocator()`, since
	// they are the thread's. Get one with `held_buckets_take`; give it back
	// with `held_buckets_restore`.
	Held_Buckets :: struct {
		laid_buckets: Laid_Buckets,
		copies:       [dynamic]^Erased_Bucket, // Owned, with the buckets.
	}

	@(private = "file", thread_local)
	thread_buckets: struct {
		buckets:    [dynamic]^Erased_Bucket, // Owned, with the buckets.
		// Whether this thread has registered the list's destructor.
		registered: bool,
	}

	// The calling thread's buckets. They live on `support.process_allocator()`;
	// the first use on a thread registers their destructor
	// (`support.thread_destructor_register`).
	// Cell: single-thread.
	@(private = "file")
	held_buckets :: proc() -> ^[dynamic]^Erased_Bucket {
		if !thread_buckets.registered {
			thread_buckets.registered = true
			support.thread_destructor_register({run = thread_buckets_destroy})
		}
		if thread_buckets.buckets.allocator.procedure == nil {
			thread_buckets.buckets = make([dynamic]^Erased_Bucket, support.process_allocator())
		}
		return &thread_buckets.buckets
	}

	// Frees the buckets of the thread that ends, and clears the registration.
	@(private = "file")
	thread_buckets_destroy :: proc(data: rawptr) {
		buckets_free(&thread_buckets.buckets)
		thread_buckets.registered = false
	}

	// Frees each bucket, then their list, and leaves the zero value.
	@(private = "file")
	buckets_free :: proc(buckets: ^[dynamic]^Erased_Bucket) {
		for bucket in buckets {
			erased_bucket_destroy(bucket)
		}
		delete(buckets^)
		buckets^ = {}
	}

	// Keeps a copy of the bucket of the layer `layer_id` of `laid_out`, if
	// it has one and it is a `B`, and returns its key as `tile`, the
	// tile's render tile, shows it.
	held_buckets_hold :: proc(
		self: ^Held_Buckets,
		$B: typeid,
		laid_out: ^Laid_Out,
		layer_id: string,
		tile: ^Render_Tile,
	) -> (
		key: Bucket_Key,
		ok: bool,
	) {
		laid := layout_buckets_get(&laid_out.result.layer_render_data, layer_id) or_return
		if erased_bucket_downcast_ref(B, laid.bucket) == nil {
			return {}, false
		}
		append(&self.copies, erased_bucket_clone_bucket(laid.bucket, support.process_allocator()))
		bucket := len(self.copies) - 1
		return Bucket_Key{bucket = bucket, slot = tile.slot, tile = render_tile_data_id(tile), source = Source_Key(0)},
			true
	}

	// Frees the bucket of `key`, one of the calling thread's. The indexes start
	// again once no bucket is held.
	held_buckets_release :: proc(key: ^Bucket_Key) {
		buckets := held_buckets_take()
		if key.bucket >= 0 && key.bucket < len(buckets.copies) {
			erased_bucket_destroy(buckets.copies[key.bucket])
			buckets.copies[key.bucket] = nil
		}
		held := false
		for bucket in buckets.copies {
			held ||= bucket != nil
		}
		if !held {
			clear(&buckets.copies)
		}
		held_buckets_restore(buckets)
	}

	// The calling thread's buckets, lent until `held_buckets_restore`: the caller
	// owns them, and the thread has none meanwhile.
	@(require_results)
	held_buckets_take :: proc() -> Held_Buckets {
		static := held_buckets()
		buckets := static^
		static^ = {}
		return Held_Buckets{laid_buckets = {vtable = &held_buckets_vtable}, copies = buckets}
	}

	// Gives the buckets back to the calling thread, in place of those it has.
	// Takes ownership of `self`.
	held_buckets_restore :: proc(self: Held_Buckets) {
		static := held_buckets()
		buckets_free(static)
		static^ = self.copies
	}

	@(private = "file", rodata)
	held_buckets_vtable := Laid_Buckets_VTable {
		id     = held_buckets_id,
		bucket = held_buckets_bucket,
	}

	@(private = "file")
	held_buckets_id :: proc(self: ^Laid_Buckets, key: ^Bucket_Key) -> (id: Simple_Identity, ok: bool) {
		bucket := held_buckets_bucket(self, key)
		if bucket == nil {
			return
		}
		return erased_bucket_id(bucket), true
	}

	@(private = "file")
	held_buckets_bucket :: proc(self: ^Laid_Buckets, key: ^Bucket_Key) -> ^Erased_Bucket {
		buckets := container_of(self, Held_Buckets, "laid_buckets")
		if key.bucket < 0 || key.bucket >= len(buckets.copies) {
			return nil
		}
		return buckets.copies[key.bucket]
	}

	// A worker instance's codec and the map side's, between which a tile's
	// job and its reply cross as frames of bytes
	// (worker_worker_codec.odin), as in the browser build. Free it with
	// `codec_destroy`.
	Codec :: struct {
		map_:       Map_Codec `debug:"map"`, // Owned.
		worker:     Worker_Codec, // Owned.
		generation: u64,
	}

	codec_destroy :: proc(self: ^Codec) {
		map_codec_destroy(&self.map_)
		worker_codec_destroy(&self.worker)
		self^ = {}
	}

	// A tile's job as the worker instance decoded it. `worker_job_run` uses it up;
	// free one that doesn't run with `worker_job_destroy`.
	Worker_Job :: distinct Job_Run // Owned.

	// Destroys a job that isn't run.
	worker_job_destroy :: proc(self: ^Worker_Job) {
		job_run_destroy((^Job_Run)(self))
	}

	// A worker instance's reply to a job, before it crosses back. Free it with
	// `worker_reply_destroy`.
	Worker_Reply :: distinct Job_Reply // Owned.

	worker_reply_destroy :: proc(self: ^Worker_Reply) {
		job_reply_destroy((^Job_Reply)(self))
	}

	// The two sides of a new worker instance of `registry`'s types, each of which
	// keeps a reference of its own to it. Returns memory from `allocator`; free it
	// with `codec_destroy`.
	@(require_results)
	codec_make :: proc(registry: ^Registry, allocator := context.allocator) -> Codec {
		return Codec {
			map_ = map_codec_make(support.arc_clone(registry), allocator),
			worker = worker_codec_make(support.arc_clone(registry), allocator),
			generation = 0,
		}
	}

	// Sends `layout`'s job for `data` to the worker: the map side encodes
	// it, defining the style's values that the worker lacks, and the worker
	// decodes it. Takes ownership of `data`. Returns memory from `allocator`. The
	// error lives in temp memory.
	codec_send :: proc(
		self: ^Codec,
		layout: ^Tile_Layout,
		data: Tile_Tile_Data,
		allocator := context.allocator,
	) -> (
		job: Worker_Job,
		err: mln_style.Error,
	) {
		self.generation += 1
		run := tile_layout_run_of(layout, data, self.generation, allocator)
		frame, encode_err := map_codec_encode_run(&self.map_, &run, allocator)
		job_run_destroy(&run)
		if message, failed := encode_err.?; failed {
			return {}, mln_style.error_failed(message)
		}
		defer encoded_destroy(&frame)
		id, body, ok := read_job_id(frame.bytes[:])
		if !ok {
			return {}, mln_style.error_failed("a job frame without its id")
		}
		payloads := frame.payloads
		frame.payloads = nil
		decoded, decode_err := worker_codec_decode_job(&self.worker, body, payloads, allocator)
		if message, failed := decode_err.?; failed {
			return {}, mln_style.error_failed(message)
		}
		return {id = id, job = decoded, superseded = support.arc_create(In_Flight_Superseded{}, allocator)}, nil
	}

	// Sends `reply` back: the worker encodes it, its arrays as payloads,
	// and the map side decodes it. Returns memory from `allocator`; free it with
	// `laid_out_destroy`. The error lives in temp memory.
	codec_reply :: proc(
		self: ^Codec,
		reply: ^Worker_Reply,
		allocator := context.allocator,
	) -> (
		laid_out: Laid_Out,
		err: mln_style.Error,
	) {
		times: Job_Times
		encoded := worker_codec_encode_reply(&self.worker, (^Job_Reply)(reply), &times, allocator)
		defer encoded_destroy(&encoded)
		_, _, body, ok := read_reply_header(encoded.bytes[:])
		if !ok {
			return {}, mln_style.error_failed("a reply frame without its header")
		}
		payloads := encoded.payloads
		encoded.payloads = nil
		result := map_codec_decode_result(&self.map_, body, payloads, allocator)
		defer job_result_destroy(&result)
		switch &answer in result {
		case Layout_Output:
			tile, is_tile := job_id_tile(reply.id)
			if !is_tile {
				err = mln_style.error_failed("the reply isn't a tile job")
				break
			}
			laid_out = {
				id     = data_tile_id_unwrap_to(tile.id, 0),
				result = answer.result,
			}
			answer.result = {} // Moved out.
		case Job_Result_Failed:
			err = mln_style.error_clone(answer.error, context.temp_allocator)
		case Dependencies, Job_Result_Needs_Data, Raster_Image, DEM_Data, Decoded_Resource:
			err = mln_style.error_failed("the reply isn't a layout")
		}
		return laid_out, err
	}

	// Runs the job, as the worker instance does. Takes ownership of `self`.
	// Returns memory from `allocator`; free it with `worker_reply_destroy`.
	@(require_results)
	worker_job_run :: proc(self: Worker_Job, allocator := context.allocator) -> Worker_Reply {
		return Worker_Reply(inline_workers_run(Job_Run(self), allocator))
	}
}

when FEATURE_BENCH && HAS_CACHE_DATABASE {
	// An offline database and its regions' downloads, as
	// `database_file_source_with_offline` makes them, whose worker runs on
	// the caller's thread: what they're sent, a response from the network
	// included, waits for `region_worker_region_worker_run`. Free it with
	// `region_worker_region_worker_destroy`.
	Region_Worker_Region_Worker :: struct {
		queue:  Database_Queue, // Owned.
		worker: Database_Worker, // Owned.
	}

	region_worker_region_worker_destroy :: proc(self: ^Region_Worker_Region_Worker) {
		queue_destroy(&self.queue)
		database_worker_destroy(&self.worker)
		self^ = {}
	}

	// A database at `cache_path` whose regions download through `network`
	// and read their styles against `registry`. Takes ownership of `network` and
	// `registry`, a strong reference each. Returns memory from `allocator`; free
	// it with `region_worker_region_worker_destroy`.
	@(require_results)
	region_worker_region_worker_make :: proc(
		cache_path: string,
		network: ^File_Source,
		registry: ^Registry,
		allocator := context.allocator,
	) -> Region_Worker_Region_Worker {
		queue, worker := database_file_source_region_worker(cache_path, network, registry, allocator)
		return Region_Worker_Region_Worker{queue = queue, worker = worker}
	}

	// Creates a region of `definition` and starts its download, which
	// reports to `observer`. Takes ownership of `observer`, a strong reference, on
	// every path. The error lives in temp memory.
	region_worker_region_worker_download :: proc(
		self: ^Region_Worker_Region_Worker,
		definition: ^Offline_Region_Definition,
		observer: ^Offline_Region_Observer,
	) -> (
		err: Database_Error,
	) {
		observer := observer
		defer offline_region_observer_release(observer)
		db := &self.worker.db
		downloads, ok := &self.worker.downloads.?
		if !ok {
			return Database_Error_Failed("Offline downloads unavailable.")
		}
		region := offline_database_create_region(db, definition, nil) or_return
		defer offline_region_destroy(&region)
		download := downloads_download(downloads, db, region.id) or_return
		offline_download_set_observer(download, observer)
		observer = nil // Moved.
		offline_download_set_state(download, .Active)
		return nil
	}

	// Runs what the database and its downloads have to do now, until none
	// is left. Returns whether there was any.
	region_worker_region_worker_run :: proc(self: ^Region_Worker_Region_Worker) -> bool {
		return queue_run_once(&self.queue, &self.worker)
	}
}

when FEATURE_BENCH {
	// What `dependencies` resolve to: the glyphs of the ranges that `load`
	// gives for the style's glyph URL, and the style's images, packed into an
	// atlas as the renderer packs them. Returns memory from `allocator`; free it
	// with `resolved_destroy`. The error lives in temp memory.
	@(private = "file")
	resolve :: proc(
		dependencies: ^Dependencies,
		style: ^mln_style.Style,
		load: proc(url: string, allocator: runtime.Allocator, load_data: rawptr) -> (pbf: [dynamic]u8, ok: bool),
		load_data: rawptr,
		allocator := context.allocator,
	) -> (
		resolved: Resolved,
		err: mln_style.Error,
	) {
		glyphs := glyph_map_default(allocator)
		defer mln_style.sorted_map_destroy(&glyphs)
		for stack, i in dependencies.glyphs.glyphs.keys {
			request := &dependencies.glyphs.glyphs.values[i]
			ids := &request.ids
			font_glyphs := mln_style.entry_or_insert(
				mln_style.sorted_map_entry(&glyphs, stack),
				glyphs_default(allocator),
			)
			ranges := mln_style.sorted_set_make(Glyph_Range, nil, glyph_range_cmp, context.temp_allocator)
			for id in ids.keys {
				mln_style.sorted_set_insert(&ranges, glyph_range(id))
			}
			for range in ranges.items {
				url :=
					resource_glyphs(mln_style.style_glyph_url(style), &request.fonts, {range.first, range.second}, context.temp_allocator).url
				bytes_, loaded := load(url, allocator, load_data)
				if !loaded {
					continue
				}
				defer delete(bytes_)
				parsed, parse_err := parse_glyph_pbf(range, bytes_[:], allocator)
				if parse_err != nil {
					b := strings.builder_make(context.temp_allocator)
					strings.write_string(&b, url)
					strings.write_string(&b, ": ")
					buffa.decode_error_format(&b, parse_err)
					return {}, mln_style.error_failed(strings.to_string(b))
				}
				defer delete(parsed) // Its glyphs move out below.
				for glyph in parsed {
					previous, _ := mln_style.sorted_map_insert(
						font_glyphs,
						glyph.id,
						support.arc_create(glyph, glyph_destroy, allocator),
					)
					support.arc_release(previous)
				}
			}
			for id in ids.keys {
				mln_style.entry_or_insert(mln_style.sorted_map_entry(font_glyphs, id), nil)
			}
		}

		icons, patterns := image_map_make(allocator), image_map_make(allocator)
		defer mln_style.sorted_map_destroy(&icons)
		defer mln_style.sorted_map_destroy(&patterns)
		for id, kind in dependencies.images {
			if image := mln_style.style_image(style, id); image != nil {
				previous, _ := mln_style.sorted_map_insert(
					&icons if kind == .Icon else &patterns,
					strings.clone(id, allocator),
					support.arc_clone(image),
				)
				support.arc_release(previous)
			}
		}

		resolved = resolved_default(allocator)
		for id in dependencies.images {
			if !mln_style.sorted_map_contains_key(&icons, id) && !mln_style.sorted_map_contains_key(&patterns, id) {
				mln_style.sorted_set_insert(&resolved.missing_images, strings.clone(id, allocator))
			}
		}

		atlas := dynamic_texture_atlas_default(allocator)
		defer dynamic_texture_atlas_destroy(&atlas)
		color_glyphs := color_glyph_map_default(allocator)
		defer mln_style.sorted_map_destroy(&color_glyphs)
		glyph_page, image_page := dynamic_texture_atlas_pack_tile(
			&atlas,
			&glyphs,
			&color_glyphs,
			&icons,
			&patterns,
			allocator,
		)
		defer glyph_page_destroy(&glyph_page)
		defer image_page_destroy(&image_page)
		// The positions move into `resolved`, whose empty ones the pages free.
		glyph_page.positions, resolved.glyphs = resolved.glyphs, glyph_page.positions
		image_page.icons, resolved.icons = resolved.icons, image_page.icons
		image_page.patterns, resolved.patterns = resolved.patterns, image_page.patterns
		return resolved, nil
	}

	// What a frame showed of the view, as shares of the view's area: the
	// area of the tiles that the view wants (its ideal cover, inside each
	// source's bounds), split by what drew there. Each tile counts by its area
	// on the screen, so a tilted view's far tiles count little. A view on the
	// globe isn't measured.
	Coverage :: struct {
		// Drawn by the tiles the view wants.
		ideal:    f64,
		// Drawn by a parent or children of a tile that hasn't loaded.
		stand_in: f64,
		// Where nothing drew.
		blank:    f64,
	}

	// Whether `measure_coverage` was called.
	@(private = "file")
	measuring_coverage: bool // atomic

	// The coverage of the last update.
	@(private = "file")
	measured_coverage: struct {
		mutex:    sync.Mutex,
		coverage: Maybe(Coverage), // guarded by mutex
	}

	// Measures each update's `Coverage` from now on, for `take_coverage`.
	measure_coverage :: proc() {
		sync.atomic_store_explicit(&measuring_coverage, true, .Relaxed)
	}

	// The `Coverage` of the renderer's last update since the last call, the
	// average of the sources that had a cover, or nil when none had: the
	// style or its sources hadn't loaded, or the view is on the globe.
	take_coverage :: proc() -> Maybe(Coverage) {
		static := &measured_coverage
		sync.mutex_guard(&static.mutex)
		coverage := static.coverage
		static.coverage = nil
		return coverage
	}

	// Records the coverage of the sources' covers after an update in `view`
	// (`render_orchestrator_update`).
	@(private)
	observe_cover :: proc(view: ^View, store: ^Tile_Store) {
		if !sync.atomic_load_explicit(&measuring_coverage, .Relaxed) {
			return
		}
		coverage: Maybe(Coverage)
		if !view_is_globe(view) {
			Area :: struct {
				view:       ^View,
				projection: matrix[4, 4]f64,
			}
			area := Area {
				view       = view,
				projection = view_projection_matrix(view),
			}
			sum: Coverage
			sources := u32(0)
			for key in store.order {
				source := (&store.sources[key]) or_continue
				if len(source.ideal) == 0 {
					continue
				}
				rendered := make([dynamic]Cover_Coverage_Rendered, context.temp_allocator)
				tiles := source_tiles_rendered(source)
				for tile in source_tiles_rendered_next(&tiles) {
					if !tile.hold_for_fade {
						append(&rendered, Cover_Coverage_Rendered{tile.id, tile.tile.id})
					}
				}
				source_coverage := cover_coverage(
					source.ideal[:],
					rendered[:],
					proc(id: Unwrapped_Tile_ID, self: ^Area) -> f64 {
						matrix_ := glam.d_mat4_mul_mat4(self.projection, view_tile_matrix(self.view, id))
						return screen_share(&matrix_)
					},
					&area,
				)
				sum.ideal += source_coverage.ideal
				sum.stand_in += source_coverage.stand_in
				sum.blank += source_coverage.blank
				sources += 1
			}
			if sources > 0 {
				count := f64(sources)
				coverage = Coverage {
					ideal    = sum.ideal / count,
					stand_in = sum.stand_in / count,
					blank    = sum.blank / count,
				}
			}
		}
		static := &measured_coverage
		sync.mutex_guard(&static.mutex)
		static.coverage = coverage
	}

	// A tile that `cover_coverage`'s source draws: where it draws, and which tile
	// it is.
	@(private)
	Cover_Coverage_Rendered :: struct {
		tile_id: Unwrapped_Tile_ID,
		data_id: Data_Tile_ID,
	}

	// The coverage of a source whose ideal cover is `ideal` and which draws
	// `rendered` (each tile where it draws, and which tile it is), where `area`
	// gives a tile's share of the view.
	@(private)
	cover_coverage :: proc(
		ideal: []Overscaled_Tile_ID,
		rendered: []Cover_Coverage_Rendered,
		area: proc(id: Unwrapped_Tile_ID, data: $D) -> f64,
		data: D,
	) -> Coverage {
		coverage: Coverage
		for wanted in ideal {
			at := overscaled_tile_id_to_unwrapped(wanted)
			share := area(at, data)
			key: Data_Tile_ID
			found := false
			for tile in rendered {
				if tile.tile_id == at {
					key, found = tile.data_id, true
					break
				}
			}
			if found {
				if key.overscaled_z == wanted.overscaled_z {
					coverage.ideal += share
				} else {
					coverage.stand_in += share
				}
				continue
			}
			parent := false
			for tile in rendered {
				if tile.tile_id.canonical.z < at.canonical.z && unwrapped_tile_id_is_child_of(at, tile.tile_id) {
					parent = true
					break
				}
			}
			if parent {
				coverage.stand_in += share
				continue
			}
			children: f64
			for tile in rendered {
				if tile.tile_id.canonical.z > at.canonical.z && unwrapped_tile_id_is_child_of(tile.tile_id, at) {
					children += area(tile.tile_id, data)
				}
			}
			children = support.min_num(children, share)
			coverage.stand_in += children
			coverage.blank += share - children
		}
		return coverage
	}

	// The share of the view that a tile covers, drawn with `matrix_` (from the
	// tile's units to clip space): its square clipped to the view, and to the
	// near side of the camera.
	@(private)
	screen_share :: proc(matrix_: ^matrix[4, 4]f64) -> f64 {
		extent := f64(mln_style.EXTENT)
		polygon: Polygon
		for corner in ([4][2]f64{{0.0, 0.0}, {extent, 0.0}, {extent, extent}, {0.0, extent}}) {
			polygon_push(&polygon, glam.d_mat4_mul_vec4(matrix_^, [4]f64{corner.x, corner.y, 0.0, 1.0}))
		}
		// In front of the camera, then inside each edge of the view: w > 0 and
		// -w <= x, y <= w.
		planes := [5]proc(p: [4]f64) -> f64 {
			proc(p: [4]f64) -> f64 {return p.w - 1e-9},
			proc(p: [4]f64) -> f64 {return p.w - p.x},
			proc(p: [4]f64) -> f64 {return p.w + p.x},
			proc(p: [4]f64) -> f64 {return p.w - p.y},
			proc(p: [4]f64) -> f64 {return p.w + p.y},
		}
		for plane in planes {
			polygon = polygon_clip(&polygon, plane)
			if len(polygon_points(&polygon)) == 0 {
				return 0.0
			}
		}
		points := polygon_points(&polygon)
		twice: f64
		for a, i in points {
			b := points[(i + 1) % len(points)]
			twice += (a.x / a.w) * (b.y / b.w) - (b.x / b.w) * (a.y / a.w)
		}
		// The view is 2 by 2 in normalized device coordinates.
		return support.min_num(abs(twice) / 2.0 / 4.0, 1.0)
	}

	// A convex polygon of a tile's square clipped by the view's five planes:
	// each clip adds at most one point to the square's four.
	@(private = "file")
	Polygon :: struct {
		points: [9][4]f64,
		len_:   int `debug:"len"`,
	}

	// Borrowed: valid while `self` is unchanged.
	@(private = "file")
	polygon_points :: proc(self: ^Polygon) -> [][4]f64 {
		return self.points[:self.len_]
	}

	@(private = "file")
	polygon_push :: proc(self: ^Polygon, point: [4]f64) {
		self.points[self.len_] = point // A square clipped five times has at most 9 points.
		self.len_ += 1
	}

	// The part where `inside` isn't negative (Sutherland-Hodgman).
	@(private = "file")
	polygon_clip :: proc(self: ^Polygon, inside: proc(p: [4]f64) -> f64) -> Polygon {
		points := polygon_points(self)
		clipped: Polygon
		for point, i in points {
			previous := points[(i + len(points) - 1) % len(points)]
			d0, d1 := inside(previous), inside(point)
			if (d0 >= 0.0) != (d1 >= 0.0) {
				polygon_push(&clipped, previous + (point - previous) * (d0 / (d0 - d1)))
			}
			if d1 >= 0.0 {
				polygon_push(&clipped, point)
			}
		}
		return clipped
	}
}
