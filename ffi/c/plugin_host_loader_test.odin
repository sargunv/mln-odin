#+test
#+private file
package mln_ffi_c

// Tests of plugin_host.odin, plugin_host_loader.odin, plugin_host_dispatch.odin
// and plugin_host_program.odin.

@(require) import "base:runtime" // feature: plugins
@(require) import "core:fmt" // feature: plugins
@(require) import "core:os" // feature: plugins
@(require) import "core:strconv" // feature: plugins
@(require) import "core:strings" // feature: plugins
@(require) import "core:sync" // feature: plugins
@(require) import "core:sys/posix" // feature: plugins
@(require) import "core:testing" // feature: plugins
@(require) import mln_engine "mln:engine" // feature: plugins
@(require) import mln_plugin_abi "mln:ffi/plugin_abi" // feature: plugins
@(require) import mln_gfx "mln:gfx" // feature: plugins
@(require) import mln_plugin "mln:plugin_sdk" // feature: plugins
@(require) import "mln:support" // feature: plugins
@(require) import "mln:support/testkit" // feature: plugins

when FEATURE_PLUGINS {
	// Borrows `text`.
	lent_view :: proc(text: string) -> mln_buffer_view {
		return mln_buffer_view{data = raw_data(text) if text != "" else nil, size = uint(len(text))}
	}

	// The message of `diagnostic`, in temp memory.
	message_text :: proc(diagnostic: ^mln_diagnostic) -> string {
		return strings.clone(string(cstring(&diagnostic.message[0])), context.temp_allocator)
	}

	EMPTY_DIAGNOSTIC :: mln_diagnostic {
		size = size_of(mln_diagnostic),
	}

	// The golden's cases in order, each a name and an answer, in temp memory.
	Case :: struct {
		name:   string,
		answer: string,
	}

	// The cases about loading `modules`, or those about the calls that an
	// entry makes.
	read_cases :: proc(t: ^testing.T, modules: bool) -> []Case {
		path := testkit.package_file("testdata/plugin_host/calls.txt")
		golden, err := os.read_entire_file(path, context.temp_allocator)
		testing.expectf(t, err == nil, "could not read %s: %v", path, err)
		cases := make([dynamic]Case, context.temp_allocator)
		for line in strings.split_lines(string(golden), context.temp_allocator) {
			if line == "" {
				continue
			}
			name, _, answer := strings.partition(line, "\t")
			kind, _, _ := strings.partition(name, " ")
			if (kind == "entry" || kind == "library" || kind == "kind") == modules {
				append(&cases, Case{name, answer})
			}
		}
		testing.expect(t, len(cases) > 0)
		return cases[:]
	}

	// Whether `got` is `expected`, whose `*` stands for any text.
	matches :: proc(got: string, expected: string) -> bool {
		before, star, after := strings.partition(expected, "*")
		if star == "" {
			return got == expected
		}
		return(
			len(got) >= len(before) + len(after) &&
			strings.has_prefix(got, before) &&
			strings.has_suffix(got, after) \
		)
	}

	expect_answer :: proc(t: ^testing.T, name: string, got: string, expected: string) {
		same := matches(strings.trim_right_space(got), strings.trim_right_space(expected))
		testing.expectf(t, same, "%s: got %s, expected %s", name, got, expected)
	}

	// What a writer took, in temp memory.
	Answer :: struct {
		reply:   string, // Hexadecimal.
		payload: string, // Hexadecimal.
		handle:  u64, // The reply, when it is one handle.
		ctx:     runtime.Context,
	}

	take_answer :: proc "c" (
		context_: rawptr,
		reply: mln_plugin_abi.Buffer_View,
		payload: mln_plugin_abi.Buffer_View,
	) -> mln_plugin_abi.Status {
		self := (^Answer)(context_)
		context = self.ctx
		hex :: proc(bytes_: mln_plugin_abi.Buffer_View) -> string {
			b := strings.builder_make(context.temp_allocator)
			for byte_ in ([^]u8)(bytes_.data)[:bytes_.size] {
				fmt.sbprintf(&b, "%02x", byte_)
			}
			return strings.to_string(b)
		}
		self.reply, self.payload = hex(reply), hex(payload)
		if reply.size == 8 {
			for byte_, i in ([^]u8)(reply.data)[:8] {
				self.handle |= u64(byte_) << uint(8 * i)
			}
		}
		return .Ok
	}

	bytes_view :: proc(bytes_: []u8) -> mln_plugin_abi.Buffer_View {
		return mln_plugin_abi.buffer_view_from_slice(bytes_)
	}

	// A call and its answer as the golden writes one.
	call :: proc(
		host: ^mln_plugin_abi.Plugin_Host,
		opcode: u32,
		handle: u64,
		request: []u8,
		payload: []u8,
	) -> (
		text: string,
		result: u64,
	) {
		answer := Answer {
			ctx = context,
		}
		writer := mln_plugin_abi.Reply_Writer {
			context_ = &answer,
			write    = take_answer,
		}
		diagnostic := mln_plugin_abi.DIAGNOSTIC_EMPTY
		status_ := host.call(
			host.context_,
			opcode,
			handle,
			bytes_view(request),
			bytes_view(payload),
			&writer,
			&diagnostic,
		)
		if status_ != .Ok {
			return fmt.tprintf("%d %s", status_, message_text((^mln_diagnostic)(&diagnostic))), 0
		}
		return fmt.tprintf("0 %s %s", answer.reply, answer.payload), answer.handle
	}

	Guest :: struct {
		t:     ^testing.T,
		cases: []Case,
		ctx:   runtime.Context,
		seen:  int,
	}

	// Makes the calls of every case.
	calling_entry :: proc "c" (
		host_: ^mln_plugin_host,
		user_data: rawptr,
		config: mln_buffer_view,
		out_diagnostic: ^mln_diagnostic,
	) -> mln_status {
		guest := (^Guest)(user_data)
		context = guest.ctx
		host := (^mln_plugin_abi.Plugin_Host)(host_)
		CREATE :: u32(mln_plugin_abi.Host_Op.Program_Create)
		BUFFER_ID :: u32(mln_plugin_abi.Host_Op.Program_Buffer_Id)
		TEXTURE_SLOT :: u32(mln_plugin_abi.Host_Op.Program_Texture_Slot)
		RELEASE :: u32(mln_plugin_abi.Host_Op.Program_Release)
		zeros: [256]u8
		ones: [16]u8 = 0xFF
		program: u64
		created: string // The descriptor of the last program that was made.
		for c in guest.cases {
			guest.seen += 1
			kind, _, rest := strings.partition(c.name, " ")
			got: string
			switch kind {
			case "call":
				words := strings.fields(rest, context.temp_allocator)
				opcode, _ := strconv.parse_u64(words[0])
				request, _, payload := strings.partition(words[2], "+")
				sent: []u8
				switch request {
				case "empty":
				case "zeros8":
					sent = zeros[:8]
				case "zeros256":
					sent = zeros[:]
				case "ones16":
					sent = ones[:]
				case:
					testing.expectf(guest.t, false, "%s: unknown request", c.name)
				}
				extra, _ := strconv.parse_int(payload)
				got, _ = call(host, u32(opcode), 0, sent, zeros[:extra])
			case "program":
				handle: u64
				got, handle = call(host, CREATE, 0, transmute([]u8)rest, nil)
				if handle != 0 {
					program, created = handle, rest
					got = "0"
				}
			case "PROGRAM_BUFFER_ID", "PROGRAM_TEXTURE_SLOT":
				request := make([]u8, len(rest) + 1, context.temp_allocator)
				request[0] = u8(len(rest))
				copy(request[1:], rest)
				handle := 0 if strings.contains(c.answer, "handle must not be 0") else program
				opcode := BUFFER_ID if kind == "PROGRAM_BUFFER_ID" else TEXTURE_SLOT
				got, _ = call(host, opcode, handle, request, nil)
			case "live":
				opcode, _ := strconv.parse_u64(rest)
				request := "" if u32(opcode) == RELEASE else "abc"
				got, _ = call(host, u32(opcode), program, transmute([]u8)request, nil)
			case "released":
				request := "abc"
				got, _ = call(host, BUFFER_ID, program, transmute([]u8)request, nil)
				expected, _ := strings.replace(c.answer, "*", fmt.tprint(program), 1, context.temp_allocator)
				testing.expect_value(guest.t, got, expected)
			case "raw":
				none := mln_plugin_abi.Buffer_View {
					size = 1,
				}
				request := bytes_view(transmute([]u8)created)
				payload: mln_plugin_abi.Buffer_View
				writer: mln_plugin_abi.Reply_Writer
				out_reply: ^mln_plugin_abi.Reply_Writer
				switch rest {
				case "null request":
					request, payload = none, none
				case "null payload":
					payload = none
				case "no writer":
				case "null write":
					out_reply = &writer
				case "failing writer":
					writer.write = proc "c" (_: rawptr, _, _: mln_plugin_abi.Buffer_View) -> mln_plugin_abi.Status {
						return .Busy
					}
					out_reply = &writer
				case:
					testing.expectf(guest.t, false, "%s: unknown case", c.name)
				}
				diagnostic := mln_plugin_abi.DIAGNOSTIC_EMPTY
				copy(diagnostic.message[:], "before")
				status_ := host.call(host.context_, CREATE, 0, request, payload, out_reply, &diagnostic)
				got = fmt.tprintf("%d %s", status_, message_text((^mln_diagnostic)(&diagnostic)))
			case:
				testing.expectf(guest.t, false, "%s: unknown case", c.name)
			}
			expect_answer(guest.t, c.name, got, c.answer)
		}
		return .OK
	}

	// Every opcode's route, its request's errors, and the programs that a
	// descriptor makes, against what the oracle answered.
	@(test)
	port__plugin_host_dispatch__answers_as_the_rust_host :: proc(t: ^testing.T) {
		testkit.begin(t)
		guest := Guest {
			t     = t,
			cases = read_cases(t, false),
			ctx   = context,
		}
		builder: mln_registry_builder
		testing.expect_value(t, _export_mln_registry_builder_create(true, &builder, nil), mln_status.OK)
		defer tests_dispose(builder)
		module := mln_plugin_module {
			size = size_of(mln_plugin_module),
			kind = .ENTRY_POINT,
			data = {entry_point = {entry = calling_entry, user_data = &guest}},
		}
		diagnostic := EMPTY_DIAGNOSTIC
		status_ := _export_mln_registry_builder_load_plugin(builder, &module, &diagnostic)
		testing.expectf(t, status_ == .OK, "%v: %s", status_, message_text(&diagnostic))
		testing.expect_value(t, guest.seen, len(guest.cases))
	}

	Failure :: struct {
		status: i32,
		said:   bool,
	}

	// The file of this system that stands for one of the oracle's.
	file_here :: proc(oracle_file: string) -> string {
		when ODIN_OS == .Windows {
			switch oracle_file {
			case "/usr/lib":
				return "C:/Windows/System32"
			case "/etc/hosts":
				return "C:/Windows/System32/drivers/etc/hosts"
			case "/usr/lib/libSystem.B.dylib":
				return "C:/Windows/System32/kernel32.dll"
			case "/usr/lib/../lib/libSystem.B.dylib":
				return "C:/Windows/../Windows/System32/kernel32.dll"
			}
		}
		return oracle_file
	}

	// Entries that fail, and modules that don't load, against what the oracle
	// answered.
	@(test)
	port__plugin_host_loader__refuses_as_the_rust_host :: proc(t: ^testing.T) {
		testkit.begin(t)
		builder: mln_registry_builder
		testing.expect_value(t, _export_mln_registry_builder_create(true, &builder, nil), mln_status.OK)
		defer tests_dispose(builder)
		no_bytes := mln_buffer_view {
			size = 1,
		}
		for c in read_cases(t, true) {
			when ODIN_OS != .Darwin && ODIN_OS != .Windows {
				// The oracle's system library.
				if strings.has_prefix(c.name, "library no ") {
					continue
				}
			}
			kind, _, rest := strings.partition(c.name, " ")
			failure: Failure
			module := mln_plugin_module {
				size = size_of(mln_plugin_module),
			}
			switch kind {
			case "entry":
				number, _, said := strings.partition(rest, " ")
				value, ok := strconv.parse_int(number)
				testing.expect(t, ok, c.name)
				failure = {i32(value), said != ""}
				module.kind = .ENTRY_POINT
				module.data.entry_point.user_data = &failure
				module.data.entry_point.entry = proc "c" (
					host: ^mln_plugin_host,
					user_data: rawptr,
					config: mln_buffer_view,
					out_diagnostic: ^mln_diagnostic,
				) -> mln_status {
					failure := (^Failure)(user_data)
					if failure.said {
						for byte_, i in transmute([]u8)string("said\x00") {
							out_diagnostic.message[i] = byte_
						}
					}
					return mln_status(failure.status)
				}
			case "kind":
				value, ok := strconv.parse_uint(rest)
				testing.expect(t, ok, c.name)
				module.kind = mln_plugin_module_kind(value)
			case "library":
				module.kind = .LIBRARY_PATH
				path, symbol, config: mln_buffer_view
				switch rest {
				case "null path":
					path = no_bytes
				case "null symbol":
					path, symbol = lent_view("/x"), no_bytes
				case "null config":
					path, config = lent_view("/x"), no_bytes
				case "path before symbol":
					path, symbol = no_bytes, no_bytes
				case "empty path":
				case "nul in path":
					path = lent_view("/x\x00y")
				case "nul in symbol":
					path, symbol = lent_view("/x"), lent_view("a\x00b")
				case "utf-8 path":
					path = lent_view("/\xff")
				case "empty path before nul in symbol":
					symbol = lent_view("a\x00b")
				case "missing":
					path = lent_view("/nonexistent/a.dylib")
				case "directory":
					path = lent_view(file_here("/usr/lib"))
				case "not a library":
					path = lent_view(file_here("/etc/hosts"))
				case "no default symbol":
					path = lent_view(file_here("/usr/lib/libSystem.B.dylib"))
				case "no symbol":
					path, symbol = lent_view(file_here("/usr/lib/libSystem.B.dylib")), lent_view("nope")
				case "no symbol again":
					path = lent_view(file_here("/usr/lib/../lib/libSystem.B.dylib"))
					symbol = lent_view("nope")
				case:
					testing.expectf(t, false, "%s: unknown case", c.name)
				}
				module.data.library_path = {
					path   = path,
					symbol = symbol,
					config = config,
				}
			}
			diagnostic := EMPTY_DIAGNOSTIC
			status_ := _export_mln_registry_builder_load_plugin(builder, &module, &diagnostic)
			expected := c.answer
			if _, from, found := support.split_once(c.answer, "'/"); found {
				oracle_file, _, _ := support.split_once(from, "'")
				oracle_file = strings.concatenate({"/", oracle_file}, context.temp_allocator)
				expected, _ = strings.replace(expected, oracle_file, file_here(oracle_file), 1, context.temp_allocator)
			}
			expect_answer(t, c.name, fmt.tprintf("%d %s", i32(status_), message_text(&diagnostic)), expected)
		}
	}

	// The program that the descriptor `description` makes. It lives for the process.
	program_of :: proc(t: ^testing.T, description: string) -> ^mln_gfx.Program {
		owner := Handle_Owner(next_native_owner())
		reply, err := create_program(owner, transmute([]u8)description)
		defer host_reply_destroy(&reply)
		if !testing.expectf(t, err == nil, "%s, of %s", err.message if err != nil else "", description) {
			return nil
		}
		handle: u64
		for byte_, i in mln_plugin_abi.reply_bytes_as_slice(&reply.reply) {
			handle |= u64(byte_) << uint(8 * i)
		}
		program, resolve_err := program_resolve(owner, handle)
		testing.expect(t, resolve_err == nil)
		released := release_program(owner, handle)
		host_reply_destroy(&released)
		return program
	}

	// No call of the ABI reads back a program's formats, stages, members and
	// sources.
	@(test)
	port__plugin_host_program__a_program_keeps_its_description :: proc(t: ^testing.T) {
		testkit.begin(t)
		attribute_names := [mln_gfx.Attribute_Data_Type]string {
			.Byte               = "byte",
			.Byte2              = "byte2",
			.Byte3              = "byte3",
			.Byte4              = "byte4",
			.U_Byte             = "u_byte",
			.U_Byte2            = "u_byte2",
			.U_Byte3            = "u_byte3",
			.U_Byte4            = "u_byte4",
			.Short              = "short",
			.Short2             = "short2",
			.Short3             = "short3",
			.Short4             = "short4",
			.U_Short            = "u_short",
			.U_Short2           = "u_short2",
			.U_Short3           = "u_short3",
			.U_Short4           = "u_short4",
			.Int                = "int",
			.Int2               = "int2",
			.Int3               = "int3",
			.Int4               = "int4",
			.U_Int              = "u_int",
			.U_Int2             = "u_int2",
			.U_Int3             = "u_int3",
			.U_Int4             = "u_int4",
			.Float              = "float",
			.Float2             = "float2",
			.Float3             = "float3",
			.Float4             = "float4",
			.U_Byte4_Normalized = "u_byte4_normalized",
		}
		for name, format in attribute_names {
			program := program_of(
				t,
				fmt.tprintf(
					`{{"name":"kept","attributes":[{{"name":"a","format":"%s"}}],"instance_attributes":[{{"name":"i","format":"%s","variants":"standing"}}],"textures":[{{"name":"t","read":"filtered","stages":"fragment"}}],"msl":{{"vertex_main_function":"v","fragment_main_function":"f","source":"s"}}}}`,
					name,
					name,
				),
			)
			if program == nil {
				continue
			}
			testing.expect_value(t, program.attributes[0], mln_gfx.Attribute{"a", format, mln_gfx.Variants_All{}})
			testing.expect_value(
				t,
				program.instance_attributes[0],
				mln_gfx.Attribute{"i", format, mln_gfx.Variants_Standing{}},
			)
			testing.expect_value(
				t,
				program.textures[0],
				mln_gfx.Program_Texture{"t", .Filtered, .Fragment, mln_gfx.Variants_All{}},
			)
		}
		for wire in mln_plugin_abi.Wire_Attribute_Format {
			testing.expect_value(t, fmt.tprint(wire_to_attribute_format(wire)), fmt.tprint(wire))
		}

		program := program_of(
			t,
			`{"name":"kept","projection":"own","paint_params":"fragment","properties":["one","two"],` +
			`"buffers":[{"name":"b","kind":"uniform","slot":1,"stages":"both","variants":"per_vertex",` +
			`"block":{"name":"B","byte_size":160,"members":[{"name":"m0","ty":"float","offset":0},` +
			`{"name":"m1","ty":"int","offset":4},{"name":"m2","ty":"vec2","offset":8},` +
			`{"name":"m3","ty":"vec3","offset":16},{"name":"m4","ty":"uint","offset":28},` +
			`{"name":"m5","ty":"vec4","offset":32},{"name":"m6","ty":"mat4","offset":48},` +
			`{"name":"m7","ty":{"vec4_array":3},"offset":112}]}},` +
			`{"name":"u","kind":"vertices_uint","slot":0,"stages":"vertex"},` +
			`{"name":"f","kind":"vertices_float","slot":1,"stages":"vertex","variants":{"defined":"X"}}],` +
			`"textures":[` +
			`{"name":"t1","read":"unfiltered","stages":"vertex"},{"name":"t2","read":"texels","stages":"both"},` +
			`{"name":"t3","read":"depth_compare","stages":"fragment","variants":"standing"}],` +
			`"msl":{"vertex_main_function":"v","fragment_main_function":"f","source":"s","fast_math":false}}`,
		)
		if program == nil {
			return
		}
		testing.expect_value(t, program.projection, mln_gfx.Projection.Own)
		testing.expect_value(t, program.paint_params, mln_gfx.Stages.Fragment)
		testing.expect_value(t, len(program.properties), 2)
		testing.expect_value(t, program.properties[1], "two")
		block := program.buffers[0].kind.(mln_gfx.Buffer_Kind_Uniform)
		testing.expect_value(t, program.buffers[0].stages, mln_gfx.Stages.Both)
		testing.expect_value(t, program.buffers[0].variants, mln_gfx.Variants_Per_Vertex{})
		testing.expect_value(t, block.name, "B")
		testing.expect_value(t, block.size, 160)
		members := [?]mln_gfx.Member {
			{"m0", mln_gfx.Member_Type_Float{}, 0},
			{"m1", mln_gfx.Member_Type_Int{}, 4},
			{"m2", mln_gfx.Member_Type_Vec2{}, 8},
			{"m3", mln_gfx.Member_Type_Vec3{}, 16},
			{"m4", mln_gfx.Member_Type_Uint{}, 28},
			{"m5", mln_gfx.Member_Type_Vec4{}, 32},
			{"m6", mln_gfx.Member_Type_Mat4{}, 48},
			{"m7", 3, 112},
		}
		testing.expect_value(t, len(block.members), len(members))
		for member, i in members {
			testing.expect_value(t, block.members[i], member)
		}
		testing.expect_value(t, program.buffers[1].kind, mln_gfx.Vertex_Word.Uint)
		testing.expect_value(t, program.buffers[2].kind, mln_gfx.Vertex_Word.Float)
		testing.expect_value(t, program.buffers[2].variants, "X")
		textures := [?]mln_gfx.Program_Texture {
			{"t1", .Unfiltered, .Vertex, mln_gfx.Variants_All{}},
			{"t2", .Texels, .Both, mln_gfx.Variants_All{}},
			{"t3", .Depth_Compare, .Fragment, mln_gfx.Variants_Standing{}},
		}
		for texture, i in textures {
			testing.expect_value(t, program.textures[i], texture)
		}
		when mln_gfx.SOURCES_MSL_ENABLED {
			testing.expect_value(t, program.sources.msl^, mln_gfx.Msl_Source{"v", "f", "s", false})
		}
	}

	// A status keeps its meaning from a guest or the SDK to an error and back.
	@(test)
	port__plugin_host__a_status_keeps_its_meaning :: proc(t: ^testing.T) {
		testkit.begin(t)
		Row :: struct {
			status: mln_plugin_abi.Status,
			sdk:    mln_plugin.Status,
		}
		rows := [?]Row {
			{.Invalid_Argument, .Invalid_Argument},
			{.Invalid_State, .Invalid_State},
			{.Wrong_Thread, .Wrong_Thread},
			{.Unsupported, .Unsupported},
			{.Native_Error, .Native_Error},
			{.Cancelled, .Cancelled},
			{.Busy, .Busy},
			{.Target_Lost, .Target_Lost},
			{.Not_Found, .Not_Found},
			{.Already_Exists, .Already_Exists},
		}
		for row in rows {
			from_guest := status_to_error(row.status, "said")
			testing.expect_value(t, mln_plugin_abi.Status(error_status(from_guest)), row.status)
			testing.expect_value(t, from_guest.message, "said")
			from_sdk := plugin_error(mln_plugin.error_make(row.sdk, "said"))
			testing.expect_value(t, mln_plugin_abi.Status(error_status(from_sdk)), row.status)
			testing.expect_value(t, from_sdk.message, "said")
		}
		unknown := status_to_error(mln_plugin_abi.Status(-99), "said")
		testing.expect_value(t, mln_plugin_abi.Status(error_status(unknown)), mln_plugin_abi.Status.Native_Error)
		unknown = plugin_error(mln_plugin.error_make(mln_plugin.Status(-99), "said"))
		testing.expect_value(t, mln_plugin_abi.Status(error_status(unknown)), mln_plugin_abi.Status.Native_Error)
	}

	// The enums, tiles and colors that the host converts for the wire.
	@(test)
	port__plugin_host__wire_values_keep_their_meaning :: proc(t: ^testing.T) {
		testkit.begin(t)
		variants := [mln_gfx.Projection_Variant]mln_plugin_abi.Wire_Projection_Variant {
			.Mercator      = .Mercator,
			.Globe         = .Globe,
			.Terrain       = .Mercator_Standing,
			.Globe_Terrain = .Globe_Standing,
		}
		for wire, variant in variants {
			testing.expect_value(t, to_projection_variant_wire(wire), variant)
			testing.expect_value(t, fmt.tprint(from_projection_variant_pod(variant)), fmt.tprint(wire))
		}
		for alignment in mln_plugin_abi.Wire_Alignment {
			testing.expect_value(t, fmt.tprint(to_translate_anchor_wire(alignment)), fmt.tprint(alignment))
			testing.expect_value(t, fmt.tprint(plugin_alignment_from_wire(alignment)), fmt.tprint(alignment))
		}
		for alignment in mln_plugin_abi.Alignment_Pod {
			testing.expect_value(t, fmt.tprint(to_translate_anchor_pod(alignment)), fmt.tprint(alignment))
		}
		for mode in mln_plugin.Map_Mode {
			testing.expect_value(t, fmt.tprint(wire_map_mode_from_plugin(mode)), fmt.tprint(mode))
		}
		for type in mln_plugin.Feature_Type {
			testing.expect_value(t, fmt.tprint(wire_feature_type_from_plugin(type)), fmt.tprint(type))
		}
		testing.expect_value(t, wire_feature_id_from_plugin(u64(7)), u64(7))
		testing.expect_value(t, wire_feature_id_from_plugin(i64(-7)), i64(-7))
		testing.expect_value(t, wire_feature_id_from_plugin("id"), "id")
		testing.expect_value(
			t,
			wire_color_from_plugin({r = 0.125, g = 0.25, b = 0.5, a = 0.75}),
			mln_plugin_abi.Wire_Color{r = 0.125, g = 0.25, b = 0.5, a = 0.75},
		)
		testing.expect_value(t, wire_vec2_from_plugin({1, 2}), mln_plugin_abi.Wire_Vec2{x = 1, y = 2})
		testing.expect_value(
			t,
			wire_lat_lng_from_plugin({latitude = 1, longitude = 2}),
			mln_plugin_abi.Wire_Lat_Lng{latitude = 1, longitude = 2},
		)

		wire_tile := mln_plugin_abi.Wire_Tile_Id {
			overscaled_z = 9,
			wrap         = -2,
			canonical_z  = 4,
			canonical_x  = 5,
			canonical_y  = 6,
		}
		testing.expect_value(
			t,
			wire_tile_id_from_plugin({overscaled_z = 9, wrap = -2, canonical_z = 4, canonical_x = 5, canonical_y = 6}),
			wire_tile,
		)
		tile, tile_err := overscaled_tile_id(wire_tile)
		testing.expect(t, tile_err == nil)
		testing.expect_value(t, from_overscaled_tile_id(tile), wire_tile)
		unwrapped, unwrapped_err := unwrapped_tile_id(wire_tile)
		testing.expect(t, unwrapped_err == nil)
		testing.expect_value(t, unwrapped.wrap, -2)
		testing.expect_value(t, unwrapped.canonical, tile.canonical)

		color_, color_err := to_color({r = 0.125, g = 0.25, b = 0.5, a = 1})
		testing.expect(t, color_err == nil)
		testing.expect_value(t, from_color(color_), mln_plugin_abi.Wire_Color{r = 0.125, g = 0.25, b = 0.5, a = 1})
	}

	// Each opcode that releases a handle ends a handle of its own kind, for its
	// owner alone. The handles name empty values.
	@(test)
	port__plugin_host_dispatch__a_release_drops_its_own_kind :: proc(t: ^testing.T) {
		testkit.begin(t)
		expect_release :: proc(t: ^testing.T, op: mln_plugin_abi.Host_Op, table: ^Owned_Handle_Map($T)) {
			OWNER :: Handle_Owner(0x7E60)
			STRANGER :: Handle_Owner(0x7E61)
			// Whether `table` holds `id`.
			holds :: proc(table: ^Owned_Handle_Map(T), id: u64) -> bool {
				sync.mutex_guard(&global_handles().mutex)
				return owned_handle_map_contains_key(table, id)
			}
			release :: proc(t: ^testing.T, op: mln_plugin_abi.Host_Op, owner: Handle_Owner, id: u64) {
				reply, err := handle_host_call(owner, u32(op), id, nil, nil)
				host_reply_destroy(&reply)
				testing.expectf(t, err == nil, "%v", op)
			}

			id := next_handle()
			{
				sync.mutex_guard(&global_handles().mutex)
				value: T
				owned_handle_map_insert(table, OWNER, id, value)
			}
			release(t, op, STRANGER, id)
			testing.expectf(t, holds(table, id), "%v: another plugin released the handle", op)
			release(t, op, OWNER, id)
			testing.expectf(t, !holds(table, id), "%v: the handle is still held", op)
		}

		global := &global_handles().global_handle_tables
		expect_release(t, .Program_Release, &global.programs)
		expect_release(t, .Loaded_Resource_Release, &global.loaded_resources)
		expect_release(t, .Weak_Resource_Release, &global.weak_resources)
		expect_release(t, .Compiled_Expr_Release, &global.compiled_exprs)
		expect_release(t, .After_Gpu_Release, &global.after_gpus)
		render := render_handles()
		expect_release(t, .Vertex_Buffer_Release, &render.vertex_buffers)
		expect_release(t, .Index_Buffer_Release, &render.index_buffers)
		expect_release(t, .Texture_Release, &render.textures)
		expect_release(t, .Target_Release, &render.targets)
		expect_release(t, .Paint_Attributes_Release, &render.paint_attributes)
		expect_release(t, .Mesh_Release, &render.meshes)
		expect_release(t, .Ground_Heights_Release, &render.ground_heights)
	}

	// Darwin's `malloc_statistics_t`: the C heap, which `support.heap_allocator()`
	// allocates from and core:testing's leak check doesn't see.
	Malloc_Statistics :: struct {
		blocks_in_use:   u32,
		size_in_use:     uint,
		max_size_in_use: uint,
		size_allocated:  uint,
	}

	when ODIN_OS == .Darwin {
		foreign import libsystem "system:System"

		@(default_calling_convention = "c")
		foreign libsystem {
			// A nil `zone` sums every zone.
			malloc_zone_statistics :: proc(zone: rawptr, stats: ^Malloc_Statistics) ---
		}
	}

	// A host's thread that ran plugin calls and ends lets go of the render
	// handles that it held and frees its call stack. The test counts the blocks
	// of a process of its own, as other tests allocate too.
	@(test)
	port__plugin_host__a_host_thread_that_ends_leaves_no_handles :: proc(t: ^testing.T) {
		testkit.begin(t)
		when ODIN_OS == .Darwin {
			if !testkit.in_child_run() {
				run, ok := testkit.child_run(t, {#procedure})
				if !ok do return
				testing.expectf(t, run.exited && run.exit_code == 0, "%s", run.output)
				return
			}
			@(static) dropped: int // atomic
			host_thread :: proc "c" (_: rawptr) -> rawptr {
				context = library_context()
				scope := call_scope_enter()
				defer call_scope_destroy(&scope)
				_ = call_scope_register(&scope, {})
				tables := render_handles()
				tables.ground_heights.destroy_t = proc(value: ^mln_engine.Ground_Heights) {
					sync.atomic_add_explicit(&dropped, 1, .Relaxed)
				}
				owned_handle_map_insert(&tables.ground_heights, Handle_Owner(1), next_handle(), {})
				return nil
			}
			run_threads :: proc(count: int) {
				for _ in 0 ..< count {
					// Not `core:thread`'s, which could free what a host's thread doesn't.
					thread_: posix.pthread_t
					created := posix.pthread_create(&thread_, nil, host_thread, nil)
					fmt.assertf(created == .NONE, "pthread_create(): %v", created)
					posix.pthread_join(thread_, nil)
				}
			}
			ROUNDS :: 200
			run_threads(1)
			before, after: Malloc_Statistics
			malloc_zone_statistics(nil, &before)
			run_threads(ROUNDS)
			malloc_zone_statistics(nil, &after)
			testing.expect_value(t, sync.atomic_load_explicit(&dropped, .Relaxed), ROUNDS + 1)
			// A leak is at least one block a thread.
			growth := int(after.blocks_in_use) - int(before.blocks_in_use)
			testing.expectf(t, growth < ROUNDS / 2, "%d blocks leaked by %d threads", growth, ROUNDS)
		}
	}
}
