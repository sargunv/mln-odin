package mln_builtins

// The terrain's height rule on the GPU, against engine's tile_dem.odin on the
// CPU.

@(require) import "core:encoding/endian" // feature: gpu-conformance
@(require) import "core:fmt" // feature: gpu-conformance
@(require) import "core:math" // feature: gpu-conformance
@(require) import "core:mem" // feature: gpu-conformance
@(require) import "core:slice" // feature: gpu-conformance
@(require) import "core:strings" // feature: gpu-conformance

@(require) import mln_engine "mln:engine" // feature: gpu-conformance
@(require) import mln_gfx "mln:gfx" // feature: gpu-conformance
@(require) import mln_style "mln:style" // feature: gpu-conformance
@(require) import "mln:support" // feature: gpu-conformance

when FEATURE_GPU_CONFORMANCE {
	// The most probes a frame draws: one per texel of a one-row target that
	// fits every backend's textures.
	@(private = "file")
	MAX_PROBES :: 1024

	// A DEM the probes read. Free it with `dem_destroy`.
	@(private = "file")
	Dem :: struct {
		unpack:       mln_engine.Dem_Unpack,
		exaggeration: f32,
		// Its width in pixels, 0 for flat ground.
		dim:          u32,
		// RGBA rows from the top, `dim + 4` texels a side (1 for flat ground).
		texels:       [dynamic]u8, // Owned.
	}

	@(private = "file")
	dem_destroy :: proc(self: ^Dem) {
		delete(self.texels)
		self^ = {}
	}

	// A DEM of `dim` pixels whose texels `ordinary` makes from random numbers,
	// but for `encoding`'s lowest and highest heights in the corners, side by
	// side in the middle, and in the border. Returns memory from `allocator`;
	// free with `dem_destroy`.
	@(private = "file")
	dem_make :: proc(
		encoding: mln_style.Raster_Encoding,
		exaggeration: f32,
		dim: u32,
		ordinary: proc(random: u32) -> [3]u8,
		allocator := context.allocator,
	) -> Dem {
		side := dim + 4
		// xorshift32, so that every backend's case reads the same texels.
		state := u32(0x2545_f491) ~ dim
		texels := make([dynamic]u8, 0, int(side * side * 4), allocator)
		for _ in 0 ..< side * side {
			state ~= state << 13
			state ~= state >> 17
			state ~= state << 5
			rgb := ordinary(state)
			append(&texels, rgb.r, rgb.g, rgb.b, 255)
		}
		Placed :: struct {
			x, y: u32,
			rgb:  [3]u8,
		}
		low, high := [3]u8{0, 0, 0}, [3]u8{255, 255, 255}
		half := dim / 2 + 1
		placed := [6]Placed {
			{2, 2, high},
			{dim + 1, dim + 1, low},
			{half, half, low},
			{half + 1, half, high},
			{1, half, high},
			{dim + 2, 1, low},
		}
		for &p in placed {
			i := int((p.y * side + p.x) * 4)
			copy(texels[i:i + 3], p.rgb[:])
		}
		return {unpack = mln_engine.dem_unpack_of(encoding), exaggeration = exaggeration, dim = dim, texels = texels}
	}

	// Flat ground, as a terrain tile without a DEM reads: one texel that no
	// height reads. Returns memory from `allocator`; free with `dem_destroy`.
	@(private = "file")
	dem_flat :: proc(allocator := context.allocator) -> Dem {
		unpack := mln_engine.dem_unpack_of(mln_style.Raster_Encoding_Mapbox{})
		texels := slice.clone_to_dynamic([]u8{255, 255, 255, 255}, allocator)
		return {unpack = unpack, exaggeration = 1.0, texels = texels}
	}

	@(private = "file")
	dem_side :: proc(self: ^Dem) -> u32 {
		return 1 if self.dim == 0 else self.dim + 4
	}

	// The bordered texel at `x`, `y`.
	@(private = "file")
	dem_texel :: proc(self: ^Dem, x: u32, y: u32) -> [4]u8 {
		i := int((y * dem_side(self) + x) * 4)
		return {self.texels[i], self.texels[i + 1], self.texels[i + 2], self.texels[i + 3]}
	}

	// The largest intermediate of decoding `texel`, in meters: its weighted
	// sum, before or after the base.
	@(private = "file")
	dem_widest :: proc(self: ^Dem, texel: [4]u8) -> f32 {
		r, g, b := f32(texel.r), f32(texel.g), f32(texel.b)
		w := mln_engine.dem_unpack_weights_and_base(&self.unpack)
		sum := r * w[0] + g * w[1] + b * w[2]
		return support.max_num(abs(sum), abs(sum + w[3])) * self.unpack.scale
	}

	// What `dem_sample`'s texel proc captures.
	@(private = "file")
	Dem_Sample_Env :: struct {
		dem:    ^Dem, // Borrowed: valid for the call.
		// The largest decode intermediate of the texels read so far.
		widest: f32,
	}

	// The texel proc of `dem_sample`: the height of the texel at `x`, `y`.
	@(private = "file")
	dem_sample_texel :: proc(x, y: u32, env: ^Dem_Sample_Env) -> f32 {
		texel := dem_texel(env.dem, x, y)
		env.widest = support.max_num(env.widest, dem_widest(env.dem, texel))
		return mln_engine.dem_unpack_decode(&env.dem.unpack, texel)
	}

	// The CPU's height at `pos`, in tile units, through `coords`, and the
	// largest decode intermediate of the texels it interpolates, both
	// exaggerated.
	@(private = "file")
	dem_sample :: proc(self: ^Dem, coords: mln_engine.Dem_Coords, pos: [2]f32) -> (height: f32, widest: f32) {
		env := Dem_Sample_Env {
			dem = self,
		}
		height = mln_engine.sample(self.dim, coords, pos / EXTENT, dem_sample_texel, &env)
		return height * self.exaggeration, env.widest * self.exaggeration
	}

	// Where the probes read along one axis, in tile units, of a tile that reads
	// a DEM of `dim` pixels at `scale` and `offset`: the tile's edges and the
	// texels next to them, mesh vertices, and the centres and edges of the DEM
	// pixels at the tile's ends and middle. Returns memory from `allocator`;
	// free with `delete`.
	@(private = "file")
	axis :: proc(dim: u32, scale: f32, offset: f32, allocator := context.allocator) -> []f32 {
		axis := slice.clone_to_dynamic([]f32{0.0, 1.0, 64.0, 4096.0, 4160.0, 8128.0, 8191.0, 8192.0}, allocator)
		if dim > 0 {
			dim, scale, offset := f64(dim), f64(scale), f64(offset)
			// The tile at DEM uv `u`.
			at :: proc(u: f64, scale: f64, offset: f64) -> f32 {
				return f32((u - offset) / scale * f64(EXTENT))
			}
			first := support.floor(offset * dim)
			last := support.ceil((offset + scale) * dim) - 1.0
			middle := support.floor(support.midpoint(first, last))
			for pixel in ([3]f64{first, middle, last}) {
				append(&axis, at((pixel + 0.5) / dim, scale, offset))
			}
			for edge in ([3]f64{first + 1.0, middle + 1.0, last}) {
				append(&axis, at(edge / dim, scale, offset))
			}
		}
		kept := 0
		for pos in axis {
			if 0.0 <= pos && pos <= EXTENT {
				axis[kept] = pos
				kept += 1
			}
		}
		places := axis[:kept]
		slice.sort_by_cmp(places, proc(a, b: f32) -> slice.Ordering {return support.total_cmp(a, b)})
		return slice.unique(places)
	}

	// Writes a height that disagrees, on a line of its own: the probe, then the
	// GPU's height and the CPU's.
	@(private = "file")
	write_failure :: proc(b: ^strings.Builder, dim: u32, at: Probe_Probe, height: f32, expected: f32) {
		pair :: proc(b: ^strings.Builder, value: [2]f32) {
			strings.write_string(b, "[")
			support.write_rust_debug_f32(b, value[0])
			strings.write_string(b, ", ")
			support.write_rust_debug_f32(b, value[1])
			strings.write_string(b, "]")
		}
		fmt.sbprintf(b, "\ndim %d at ", dim)
		pair(b, at.point)
		strings.write_string(b, " through DemCoords { scale: ")
		support.write_rust_debug_f32(b, at.dem_coords.scale)
		strings.write_string(b, ", offset: ")
		pair(b, at.dem_coords.offset)
		strings.write_string(b, " }: ")
		support.write_rust_display_f32(b, height)
		strings.write_string(b, " on the GPU, ")
		support.write_rust_display_f32(b, expected)
		strings.write_string(b, " on the CPU")
	}

	// Checks that `gpu` reads the heights of engine's tile_dem.odin's rule, to
	// within 1 mm and 4 ulp of the decode's largest intermediate: a shader
	// compiler may interpolate the texels' weighted sums and add the base
	// after.
	//
	// Probes Mapbox, Terrarium and custom DEMs and flat ground, each through
	// its own tile, a quadrant of it, and a sub-rect of an ancestor, at the
	// places of `axis`. Returns the error of a call that should succeed, or a
	// `Gpu_Error_Invalid` with the heights that don't agree.
	terrain_heights :: proc(gpu: ^mln_gfx.Gpu) -> mln_gfx.Gpu_Error {
		mapbox :: proc(random: u32) -> [3]u8 {return {1, u8(random), u8(random >> 8)}}
		terrarium :: proc(random: u32) -> [3]u8 {return {120 + u8(random % 16), u8(random >> 8), u8(random >> 16)}}
		custom := mln_style.Raster_Encoding_Custom {
			red_factor   = 256.0,
			green_factor = 1.0,
			blue_factor  = 1.0 / 256.0,
			base_shift   = 32768.0,
		}
		dems := [4]Dem {
			dem_make(mln_style.Raster_Encoding_Mapbox{}, 1.0, 256, mapbox),
			dem_make(mln_style.Raster_Encoding_Terrarium{}, 2.0, 16, terrarium),
			dem_make(custom, 1.5, 16, terrarium),
			dem_flat(),
		}
		defer for &dem in dems {
			dem_destroy(&dem)
		}
		key := mln_gfx.Shader_Key {
			program = &programs_terrain_probe,
		}
		shader := mln_gfx.gpu_create_shader(gpu, &key) or_return
		coords := [3]mln_engine.Dem_Coords {
			mln_engine.DEM_COORDS_OWN,
			{scale = 0.5, offset = {0.5, 0.0}},
			{scale = 0.25, offset = {0.25, 0.75}},
		}
		// How many heights disagree, and the lines of the first ten.
		failures := 0
		lines := strings.builder_make(context.temp_allocator)
		probed := 0
		for &dem in dems {
			probes := make([dynamic]Probe_Probe)
			defer delete(probes)
			for tile in coords[:1 if dem.dim == 0 else len(coords)] {
				ys := axis(dem.dim, tile.scale, tile.offset[1])
				defer delete(ys, context.allocator)
				xs := axis(dem.dim, tile.scale, tile.offset[0])
				defer delete(xs, context.allocator)
				for x in xs {
					for y in ys {
						append(&probes, Probe_Probe{tile, {x, y}})
					}
				}
			}
			rest := probes[:]
			for len(rest) > 0 {
				chunk := rest[:min(len(rest), MAX_PROBES)]
				rest = rest[len(chunk):]
				heights := probe(gpu, shader, &dem, chunk) or_return
				defer delete(heights)
				for i in 0 ..< min(len(chunk), len(heights)) {
					at, height := chunk[i], heights[i]
					expected, widest := dem_sample(&dem, at.dem_coords, at.point)
					ulp := transmute(f32)(transmute(u32)widest + 1) - widest
					tolerance := 1e-3 + 4.0 * f64(ulp)
					off := abs(f64(height) - f64(expected))
					if math.is_nan(off) || off > tolerance {
						if failures < 10 {
							write_failure(&lines, dem.dim, at, height, expected)
						}
						failures += 1
					}
				}
				probed += len(chunk)
			}
		}
		if failures > 0 {
			return mln_gfx.Gpu_Error_Invalid(
				fmt.tprintf("%d of %d heights disagree, such as:%s", failures, probed, strings.to_string(lines)),
			)
		}
		return nil
	}

	// A probe of `probe`: a tile's DEM coords and a place in tile units.
	@(private = "file")
	Probe_Probe :: struct {
		dem_coords: mln_engine.Dem_Coords,
		point:      [2]f32,
	}

	// The heights that the probe shader reads from `dem` at `probes`, each a
	// tile's DEM coords and a place in tile units. A probe is a quad over one
	// texel of a one-row target, which holds the height's bits, least
	// significant byte first. Returns memory from `allocator`; free with
	// `delete`.
	@(private = "file")
	probe :: proc(
		gpu: ^mln_gfx.Gpu,
		shader: mln_gfx.Shader_Id,
		dem: ^Dem,
		probes: []Probe_Probe,
		allocator := context.allocator,
	) -> (
		heights: [dynamic]f32,
		err: mln_gfx.Gpu_Error,
	) {
		size := mln_gfx.Size {
			width  = u32(len(probes)),
			height = 1,
		}
		target := mln_gfx.gpu_create_texture(
			gpu,
			&{
				label = "terrain probes",
				size = size,
				format = .Rgba8_Unorm,
				usage = {render_target = true, copy_src = true},
				sample_count = 1,
			},
		) or_return
		side := dem_side(dem)
		dem_size := mln_gfx.Size {
			width  = side,
			height = side,
		}
		texture := mln_gfx.gpu_create_texture(
			gpu,
			&{label = "dem", size = dem_size, format = .Rgba8_Unorm, usage = {sampled = true}, sample_count = 1},
		) or_return
		mln_gfx.gpu_write_texture(gpu, texture, mln_gfx.texture_region_whole(dem_size), dem.texels[:]) or_return
		sampler := mln_gfx.gpu_create_sampler(gpu, mln_gfx.SAMPLER_STATE_DEFAULT) or_return
		props_ubo := mln_engine.Terrain_Surface_UBO {
			unpack       = mln_engine.dem_unpack_weights_and_base(&dem.unpack),
			unpack_scale = dem.unpack.scale,
			exaggeration = dem.exaggeration,
		}
		props := mem.ptr_to_bytes(&props_ubo)
		props_buffer := buffer(gpu, .Uniform, props) or_return
		// GL's shaders declare the projection block, which must be bound though
		// the probe doesn't read it.
		projection_ubo: [1]mln_gfx.Projection_UBO
		projection := slice.reinterpret([]u8, projection_ubo[:])
		projection_buffer := buffer(gpu, .Storage, projection) or_return
		ground_dem, has_ground_dem := mln_gfx.program_texture_slot(&programs_terrain_probe, "ground_dem")
		terrain, has_terrain := mln_gfx.program_buffer_id(&programs_terrain_probe, "terrain")
		if !has_ground_dem || !has_terrain {
			return nil, mln_gfx.Gpu_Error_Invalid("TerrainProbeShader lacks ground_dem or terrain")
		}
		bindings := mln_gfx.gpu_create_bindings(
			gpu,
			&{
				label = "terrain probes",
				shader = shader,
				entries = {
					mln_gfx.Bind_Group_Entry_Texture{slot = ground_dem, texture = texture, sampler = sampler},
					whole(terrain, props_buffer, props),
					whole(mln_gfx.PROJECTION_ID, projection_buffer, projection),
				},
			},
		) or_return

		// Each vertex is its clip position and the place it reads, then the DEM
		// coords.
		width := f32(len(probes))
		corners := make([dynamic][8]f32, 0, len(probes) * 4)
		defer delete(corners)
		triangles := make([dynamic]u16, 0, len(probes) * 6)
		defer delete(triangles)
		for at, column in probes {
			first := u16(len(corners))
			for i in ([6]u16{0, 1, 2, 1, 2, 3}) {
				append(&triangles, first + i)
			}
			left, right := 2.0 * f32(column) / width - 1.0, 2.0 * f32(column + 1) / width - 1.0
			for clip in ([4][2]f32{{left, -1.0}, {right, -1.0}, {left, 1.0}, {right, 1.0}}) {
				d := at.dem_coords.offset
				append(
					&corners,
					[8]f32{clip.x, clip.y, at.point.x, at.point.y, at.dem_coords.scale, d.x, d.y, f32(dem.dim)},
				)
			}
		}
		vertices := buffer(gpu, .Vertex, slice.reinterpret([]u8, corners[:])) or_return
		index_count := u32(len(triangles))
		indices := buffer(gpu, .Index, slice.reinterpret([]u8, triangles[:])) or_return
		attribute :: proc(name: string, offset: u32) -> mln_gfx.Vertex_Attribute {
			return {location = location(&programs_terrain_probe, name), format = .Float4, offset = offset}
		}
		attributes := []mln_gfx.Vertex_Attribute{attribute("pos", 0), attribute("dem_coords", 16)}
		layouts := [1]mln_gfx.Vertex_Buffer_Layout {
			{stride = 32, step = .Vertex, attributes = slice.clone_to_dynamic(attributes, context.temp_allocator)},
		}
		geometry := mln_gfx.gpu_create_geometry(
			gpu,
			&{shader = shader, vertex_buffers = {vertex_buffer(&layouts[0], vertices, 0)}, index_buffer = indices},
		) or_return
		stencil := mln_gfx.STENCIL_MODE_DISABLED
		pipeline := mln_gfx.gpu_create_pipeline(
			gpu,
			&{
				shader = shader,
				vertex_buffers = layouts[:],
				state = fixed(mln_gfx.COLOR_MODE_UNBLENDED, mln_gfx.stencil_state_from_stencil_mode(&stencil)),
				targets = {color = .Rgba8_Unorm, sample_count = 1},
			},
		) or_return
		mln_gfx.gpu_begin_pass(
			gpu,
			&{
				label = "terrain probes",
				color = mln_gfx.Color_Attachment{texture = target, load = mln_gfx.Rgba{0.0, 0.0, 0.0, 1.0}},
			},
		) or_return
		quads := draw(pipeline, bindings, geometry, index_count)
		quads.dynamic_.scissor = {
			x      = 0,
			y      = 0,
			width  = size.width,
			height = size.height,
		}
		mln_gfx.gpu_draw(gpu, &quads) or_return
		mln_gfx.gpu_end_pass(gpu) or_return
		texels := mln_gfx.read_texels(gpu, target, mln_gfx.texture_region_whole(size)) or_return
		defer delete(texels)
		heights = make([dynamic]f32, 0, len(texels) / 4, allocator)
		for &texel in slice.reinterpret([][4]u8, texels[:]) {
			append(&heights, transmute(f32)endian.unchecked_get_u32le(texel[:]))
		}
		return heights, nil
	}
}
