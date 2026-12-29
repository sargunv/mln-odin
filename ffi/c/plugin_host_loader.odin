package mln_ffi_c

@(require) import "core:fmt" // feature: plugins
@(require) import "core:strings" // feature: plugins
@(require) import "core:sync" // feature: plugins
@(require) import "core:sys/posix" // feature: plugins
@(require) import mln_plugin_abi "mln:ffi/plugin_abi" // feature: plugins
@(require) import "mln:support" // feature: plugins

// Plugin module loading (`mln_registry_builder_load_plugin`) across all three
// module kinds: `LIBRARY_PATH`, `ENTRY_POINT`, and `WEB_MODULE`.

when FEATURE_PLUGINS {
	@(private = "file")
	loaded_library_state: struct {
		once:             sync.Once,
		mutex:            sync.Mutex,
		// By canonical path. Owned, keys included, from
		// `support.process_allocator()`, never freed.
		loaded_libraries: map[string]posix.Symbol_Table, // guarded by mutex
	}

	// Process-lifetime cache of dynamically opened plugin libraries so
	// registered layer types and shader programs never reference unloaded code,
	// and repeated loads of the same path reuse the same library handle.
	//
	// The first call makes the map.
	@(private = "file")
	loaded_libraries :: proc() -> ^type_of(loaded_library_state) {
		sync.once_do(&loaded_library_state.once, proc() {
			loaded_library_state.loaded_libraries = make(map[string]posix.Symbol_Table, support.process_allocator())
		})
		return &loaded_library_state
	}

	// The text of the `dlopen` or `dlsym` that just failed, in temp memory;
	// `unreported` where the system has none.
	@(private = "file")
	native_loader_last_error :: proc(unreported: string) -> string {
		text := posix.dlerror()
		if text == nil {
			return unreported
		}
		return strings.clone(string(text), context.temp_allocator)
	}

	// The library at `path_`, which stays loaded for the process.
	@(private = "file")
	native_loader_open_library :: proc(path_: string) -> (library: posix.Symbol_Table, err: Error) {
		given := strings.clone_to_cstring(path_, context.temp_allocator)
		key := given
		if resolved := posix.realpath(given); resolved != nil {
			key = strings.clone_to_cstring(string(resolved), context.temp_allocator)
			posix.free(rawptr(resolved))
		}
		cache := loaded_libraries()
		{
			sync.mutex_guard(&cache.mutex)
			if lib, ok := cache.loaded_libraries[string(key)]; ok {
				return lib, nil
			}
		}
		// Open outside the cache's mutex so a library constructor (`DllMain` /
		// `__attribute__((constructor))`) that loads another plugin cannot
		// deadlock on the cache mutex. Open the exact resolved path used as the
		// cache key so a relative filename cannot canonicalize to CWD while the
		// dynamic loader opens a different library from the system search path.
		lib := posix.dlopen(key, posix.RTLD_LOCAL + {.LAZY})
		if lib == nil {
			text := native_loader_last_error("dlopen failed, but system did not report the error")
			// `dlopen` is what failed, so a path that names no file is a missing
			// library too, as one that names nothing is.
			info: posix.stat_t
			missing := posix.stat(key, &info) != .OK || !posix.S_ISREG(info.st_mode)
			if missing {
				return nil, error_makef(.Not_Found, "plugin library '%s' not found: %s", path_, text)
			}
			return nil, error_failedf("failed to load plugin library '%s': %s", path_, text)
		}
		sync.mutex_lock(&cache.mutex)
		if existing, ok := cache.loaded_libraries[string(key)]; ok {
			sync.mutex_unlock(&cache.mutex)
			posix.dlclose(lib)
			return existing, nil
		}
		cache.loaded_libraries[strings.clone(string(key), support.process_allocator())] = lib
		sync.mutex_unlock(&cache.mutex)
		return lib, nil
	}

	// nil without an `err` when the library defines the symbol as null.
	@(private = "file")
	native_loader_resolve_library_entry :: proc(
		path_: string,
		symbol: string,
	) -> (
		entry: mln_plugin_abi.Plugin_Entry_Fn,
		err: Error,
	) {
		if path_ == "" {
			return nil, error_invalid_argument("plugin.library_path.path must not be empty")
		}
		symbol_name := mln_plugin_abi.DEFAULT_SYMBOL if symbol == "" else symbol
		if strings.contains_rune(symbol_name, 0) {
			return nil, error_invalid_argument("plugin.library_path.symbol must not contain NUL bytes")
		}
		c_symbol := strings.clone_to_cstring(symbol_name, context.temp_allocator)
		lib := native_loader_open_library(path_) or_return
		// `dlerror` tells a missing symbol from one whose address is null.
		posix.dlerror()
		sym := posix.dlsym(lib, c_symbol)
		if sym == nil {
			if text := native_loader_last_error(""); text != "" {
				return nil, error_makef(
					.Not_Found,
					"plugin symbol '%s' not found in '%s': %s",
					symbol_name,
					path_,
					text,
				)
			}
		}
		return mln_plugin_abi.Plugin_Entry_Fn(sym), nil
	}

	// Process-lifetime native `mln_plugin_host_call_fn` trampoline.
	@(private = "file")
	native_host_call :: proc "c" (
		host_context: rawptr,
		opcode: u32,
		handle: u64,
		request: mln_plugin_abi.Buffer_View,
		payload: mln_plugin_abi.Buffer_View,
		out_reply: ^mln_plugin_abi.Reply_Writer,
		out_diagnostic: ^mln_plugin_abi.Diagnostic,
	) -> mln_plugin_abi.Status {
		context = entry_context()
		scratch_guard()
		install_logger()
		call :: proc(
			host_context: rawptr,
			opcode: u32,
			handle: u64,
			request: mln_plugin_abi.Buffer_View,
			payload: mln_plugin_abi.Buffer_View,
		) -> (
			reply: Host_Reply,
			err: Error,
		) {
			if request.size != 0 && request.data == nil {
				return {}, error_invalid_argument("request.data is null with nonzero size")
			}
			req_bytes := ([^]u8)(request.data)[:request.size]
			if payload.size != 0 && payload.data == nil {
				return {}, error_invalid_argument("payload.data is null with nonzero size")
			}
			payload_bytes := ([^]u8)(payload.data)[:payload.size]
			owner := Handle_Owner(int(uintptr(host_context)))
			return handle_host_call(owner, opcode, handle, req_bytes, payload_bytes)
		}

		// `mln_plugin_abi.Diagnostic` has identical layout to `mln_diagnostic`.
		diagnostic := (^mln_diagnostic)(out_diagnostic)
		outcome, err := call(host_context, opcode, handle, request, payload)
		if err != nil {
			write(diagnostic, err.message)
			return mln_plugin_abi.Status(error_status(err))
		}
		// Discards an `on_commit` that did not run.
		defer host_reply_destroy(&outcome)
		// Clear diagnostic on success.
		write(diagnostic, "")
		if out_reply != nil {
			if write_fn := out_reply.write; write_fn != nil {
				status_ := write_fn(
					out_reply.context_,
					mln_plugin_abi.buffer_view_from_slice(mln_plugin_abi.reply_bytes_as_slice(&outcome.reply)),
					mln_plugin_abi.buffer_view_from_slice(mln_plugin_abi.reply_bytes_as_slice(&outcome.payload)),
				)
				if status_ != .Ok {
					// Reply delivery failed: drop `on_commit` without accepting
					// callback ownership or mutating staged/host state.
					return status_
				}
			}
		}
		if commit, ok := outcome.on_commit.?; ok {
			outcome.on_commit = nil
			commit_err: Error
			support.task_run(&commit, &commit_err)
			if commit_err != nil {
				write(diagnostic, commit_err.message)
				return mln_plugin_abi.Status(error_status(commit_err))
			}
		}
		return .Ok
	}

	// `entry` is nil for a null function pointer.
	@(private = "file", require_results)
	invoke_native_entry :: proc(
		builder: mln_registry_builder,
		entry: mln_plugin_abi.Plugin_Entry_Fn,
		user_data: rawptr,
		config: []u8,
	) -> Error {
		if entry == nil {
			return error_invalid_argument("plugin entry function pointer must not be null")
		}
		load := builder_load_begin(builder) or_return
		defer builder_load_end(&load)
		staged := staged_load_make(load.builder.allocator)
		owner_id := next_native_owner()
		entry_err: Error
		{
			scope := call_scope_enter_registration(&load.builder, &staged)
			defer call_scope_destroy(&scope)
			host := mln_plugin_abi.Plugin_Host {
				size        = size_of(mln_plugin_abi.Plugin_Host),
				abi_version = mln_plugin_abi.ABI_VERSION,
				// Opaque per-load token identifying this plugin instance on
				// subsequent `native_host_call` invocations (never dereferenced).
				context_    = rawptr(uintptr(owner_id)),
				call        = native_host_call,
			}
			diag := mln_plugin_abi.DIAGNOSTIC_EMPTY
			status_ := entry(&host, user_data, mln_plugin_abi.buffer_view_from_slice(config), &diag)
			if status_ != .Ok {
				msg := diagnostic_text(&diag)
				if msg == "" {
					msg = fmt.tprintf("plugin entry failed with status %d", status_)
				}
				entry_err = status_to_error(status_, msg)
			}
		}
		if entry_err != nil {
			staged_load_destroy(&staged)
			return entry_err
		}
		return staged_load_commit(staged, &load.builder, &load.keep_alive)
	}

	// Implements `mln_registry_builder_load_plugin()`.
	//
	// `plugin` is non-null and points to a readable sized `mln_plugin_module`.
	@(private, require_results)
	load_plugin :: proc(builder: mln_registry_builder, plugin: ^mln_plugin_module) -> Error {
		plugin := read_sized(plugin) or_return
		#partial switch plugin.kind {
		case .LIBRARY_PATH:
			spec := plugin.data.library_path
			path_ := buffer_text(spec.path, "plugin.library_path.path") or_return
			symbol := buffer_text(spec.symbol, "plugin.library_path.symbol") or_return
			config := bytes_(spec.config, "plugin.library_path.config") or_return
			entry := native_loader_resolve_library_entry(path_, symbol) or_return
			return invoke_native_entry(builder, entry, nil, config)
		case .ENTRY_POINT:
			spec := plugin.data.entry_point
			config := bytes_(spec.config, "plugin.entry_point.config") or_return
			if spec.entry == nil {
				return error_invalid_argument("plugin.entry_point.entry must not be null")
			}
			// `mln_plugin_entry_fn` in `registry.h` has identical ABI to `mln_plugin_abi.Plugin_Entry_Fn`.
			raw_entry := cast(mln_plugin_abi.Plugin_Entry_Fn)spec.entry
			return invoke_native_entry(builder, raw_entry, spec.user_data, config)
		case .WEB_MODULE:
			return error_make(.Unsupported, "MLN_PLUGIN_MODULE_KIND_WEB_MODULE is only supported on WebAssembly")
		}
		return error_invalid_argumentf("unknown mln_plugin_module_kind %d", u32(plugin.kind))
	}
}
