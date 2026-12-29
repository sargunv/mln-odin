package mln_ffi_c

@(require) import "base:runtime" // feature: plugins
@(require) import "core:encoding/endian" // feature: plugins
@(require) import "core:slice" // feature: plugins
@(require) import mln_engine "mln:engine" // feature: plugins
@(require) import mln_plugin_abi "mln:ffi/plugin_abi" // feature: plugins
@(require) import mln_style "mln:style" // feature: plugins
@(require) import "mln:support" // feature: plugins

// Custom planar CRS projection registration and coordinate conversion
// (`HOST_OP_REGISTER_PROJECTION`, `GUEST_OP_PROJECTION_FORWARD`,
// `GUEST_OP_PROJECTION_INVERSE`).

when FEATURE_PLUGINS {
	// In a box that its vtable's `destroy` frees. Crosses threads.
	@(private = "file")
	Plugin_Projection_Converter :: struct {
		crs_converter:   mln_style.Crs_Converter,
		registration_id: u64,
		target:          ^Shared_Guest_Target, // Strong.
		allocator:       runtime.Allocator, // the box's
	}

	@(private = "file", rodata)
	plugin_projection_converter_vtable := mln_style.Crs_Converter_VTable {
		forward = plugin_projection_converter_forward,
		inverse = plugin_projection_converter_inverse,
		destroy = plugin_projection_converter_destroy,
	}

	// Lets go of the target and frees the box.
	@(private = "file")
	plugin_projection_converter_destroy :: proc(converter: ^mln_style.Crs_Converter) {
		self := container_of(converter, Plugin_Projection_Converter, "crs_converter")
		support.arc_release(self.target)
		free(self, self.allocator)
	}

	@(private = "file")
	plugin_projection_converter_convert_batch :: proc(
		self: ^Plugin_Projection_Converter,
		op: mln_plugin_abi.Guest_Op,
		input: []$In,
		out: []$Out,
		invalid: Out,
		to_pair: proc(item: ^In) -> [2]f64,
		from_pair: proc(a, b: f64) -> Out,
	) {
		Decode :: struct {
			out:       []Out,
			invalid:   Out,
			from_pair: proc(a, b: f64) -> Out,
		}
		len_ := min(len(input), len(out))
		if len_ == 0 {
			return
		}
		if exiting() {
			slice.fill(out[:len_], invalid)
			return
		}
		payload := mln_plugin_abi.scratch_buf_take()
		defer mln_plugin_abi.scratch_buf_destroy(&payload)
		reserve(&payload, len_ * 16)
		for &item in input[:len_] {
			pair := to_pair(&item)
			bytes_: [16]u8
			endian.unchecked_put_u64le(bytes_[:8], transmute(u64)pair[0])
			endian.unchecked_put_u64le(bytes_[8:], transmute(u64)pair[1])
			append(&payload, ..bytes_[:])
		}
		decode := Decode{out[:len_], invalid, from_pair}
		err := guest_target_invoke_isolated_with(
			&self.target.guest_target,
			op,
			self.registration_id,
			nil,
			payload[:],
			proc(_, payload: []u8, decode: ^Decode) -> Error {
				if len(payload) % 16 != 0 {
					return error_invalid_argument("invalid projection payload stride")
				}
				for &dst, i in decode.out {
					if (i + 1) * 16 > len(payload) {
						dst = decode.invalid
						continue
					}
					pair := payload[i * 16:][:16]
					a := transmute(f64)endian.unchecked_get_u64le(pair[:8])
					b := transmute(f64)endian.unchecked_get_u64le(pair[8:])
					dst = decode.from_pair(a, b)
				}
				return nil
			},
			&decode,
		)
		if err != nil {
			slice.fill(out[:len_], invalid)
		}
	}

	@(private = "file")
	plugin_projection_converter_forward :: proc(
		converter: ^mln_style.Crs_Converter,
		coords: []mln_style.Crs_Lat_Lng,
		out: []mln_style.Crs_Point,
	) {
		self := container_of(converter, Plugin_Projection_Converter, "crs_converter")
		plugin_projection_converter_convert_batch(
			self,
			.Projection_Forward,
			coords,
			out,
			mln_style.CRS_POINT_INVALID,
			proc(c_: ^mln_style.Crs_Lat_Lng) -> [2]f64 {return {c_.latitude, c_.longitude}},
			proc(x, y: f64) -> mln_style.Crs_Point {return {x, y}},
		)
	}

	@(private = "file")
	plugin_projection_converter_inverse :: proc(
		converter: ^mln_style.Crs_Converter,
		points: []mln_style.Crs_Point,
		out: []mln_style.Crs_Lat_Lng,
	) {
		self := container_of(converter, Plugin_Projection_Converter, "crs_converter")
		plugin_projection_converter_convert_batch(
			self,
			.Projection_Inverse,
			points,
			out,
			mln_style.CRS_LAT_LNG_INVALID,
			proc(p: ^mln_style.Crs_Point) -> [2]f64 {return {p.x, p.y}},
			proc(latitude, longitude: f64) -> mln_style.Crs_Lat_Lng {return {latitude, longitude}},
		)
	}

	@(private)
	register_projection :: proc(owner: Handle_Owner, req: []u8, payload: []u8) -> (reply: Host_Reply, err: Error) {
		Commit_Env :: struct {
			crs:    mln_style.Crs, // Owned, until the commit stages it.
			target: ^Shared_Guest_Target, // Strong, until the commit stages it.
		}
		check :: proc(builder: ^mln_engine.Registry_Builder, staged: ^Staged_Load, crs: ^mln_style.Crs) -> Error {
			if mln_engine.registry_builder_has_projection(builder, crs.name) ||
			   staged_load_has_projection(staged, crs.name) {
				return error_makef(.Already_Exists, "projection '%s' is already registered", crs.name)
			}
			return nil
		}
		stage :: proc(captures: ^Commit_Env) -> Error {
			builder, staged := registration_scope() or_return
			check(builder, staged, &captures.crs) or_return
			guest_target_accept(&captures.target.guest_target)
			staged_load_stage_projection(staged, captures.crs, captures.target)
			captures^ = {}
			return nil
		}

		allocator := context.allocator
		desc, abi_err := mln_plugin_abi.decode_json(mln_plugin_abi.Projection_Desc_Json, req, allocator)
		defer mln_plugin_abi.projection_desc_json_destroy(&desc, allocator)
		abi_error(abi_err) or_return
		registration_id := next_handle()
		target := parse_registration_target(owner, payload, registration_id, true, allocator) or_return
		defer if err != nil {
			support.arc_release(target)
		}

		tile_matrix_set := mln_style.Tile_Matrix_Set {
			{desc.tile_matrix_set.origin.x, desc.tile_matrix_set.origin.y},
			desc.tile_matrix_set.extent_at_zoom0,
		}
		valid_bounds: mln_style.Crs_Bounds
		if b, ok := desc.valid_bounds.?; ok {
			valid_bounds = {{b.min.x, b.min.y}, {b.max.x, b.max.y}}
		} else {
			valid_bounds = mln_style.tile_matrix_set_full_bounds(&tile_matrix_set)
		}
		distance_metric: mln_style.Distance_Metric
		switch metric in desc.distance_metric {
		case mln_plugin_abi.Distance_Metric_Json_Spherical:
			distance_metric = mln_style.Distance_Metric_Spherical {
				radius_m = metric.radius_m,
			}
		case mln_plugin_abi.Distance_Metric_Json_Planar:
			distance_metric = mln_style.Distance_Metric_Planar{}
		}

		converter := new_clone(
			Plugin_Projection_Converter {
				crs_converter = {vtable = &plugin_projection_converter_vtable},
				registration_id = registration_id,
				target = support.arc_clone(target),
				allocator = allocator,
			},
			allocator,
		)
		crs := mln_style.Crs {
			name            = desc.name,
			converter       = &converter.crs_converter,
			tile_matrix_set = tile_matrix_set,
			valid_bounds    = valid_bounds,
			latitude_range  = desc.latitude_range,
			meters_per_unit = desc.meters_per_unit,
			wraps           = desc.wraps,
			distance_metric = distance_metric,
			name_allocator  = allocator,
		}
		desc.name = ""
		defer if err != nil {
			mln_style.crs_destroy(&crs)
		}
		projection_register_error(mln_style.crs_validate(&crs)) or_return

		builder, staged := registration_scope() or_return
		check(builder, staged, &crs) or_return

		commit := support.task_make(Commit_Env{crs, target}, proc(captures: ^Commit_Env, out: ^Error) {
				out^ = stage(captures)
			}, proc(captures: ^Commit_Env) {
				mln_style.crs_destroy(&captures.crs)
				support.arc_release(captures.target)
			}, allocator)
		id_bytes := mln_plugin_abi.encode_u64(registration_id)
		return {reply = slice.clone_to_dynamic(id_bytes[:], allocator), on_commit = commit}, nil
	}

	// `map_register_error`, with a text of its own for a name that is taken.
	@(private = "file", require_results)
	projection_register_error :: proc(err: mln_style.Register_Error) -> Error {
		if name, ok := err.(mln_style.Register_Error_Duplicate); ok {
			return error_makef(.Already_Exists, "projection '%s' is already registered", string(name))
		}
		return map_register_error(err)
	}
}
