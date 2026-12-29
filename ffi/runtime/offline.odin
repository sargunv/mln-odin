package mln_ffi_runtime

// feature: sqlite-cache
@(require) import "base:runtime"
// feature: sqlite-cache
@(require) import "core:strings"

// feature: sqlite-cache
@(require) import mln_engine "mln:engine"
// feature: sqlite-cache
@(require) import mln_style "mln:style"
// feature: sqlite-cache
@(require) import "mln:support"

// The offline regions in a runtime's cache database, delegated to the
// `mln_engine.Database_File_Source` that `mln_engine.context_offline` uses.

when HAS_CACHE_DATABASE {
	// The offline regions in a runtime's cache database, from `runtime_offline`.
	// Each call is a command of the runtime, and the regions download on the
	// database's thread.
	//
	// A call takes ownership of its `reply`, and of what it says it takes, on
	// every path, and returns an error, in temp memory, when the runtime
	// refused the command. A region that a reply gives is freed with
	// `mln_engine.offline_region_destroy`.
	Offline :: struct {
		runtime: ^Runtime, // Borrowed: valid while the caller's handle lives.
	}

	// Creates a region. It doesn't download until `offline_update_region` starts
	// it. Takes ownership of `definition` and `metadata`.
	offline_create_region :: proc(
		self: ^Offline,
		definition: mln_engine.Offline_Region_Definition,
		metadata: mln_engine.Offline_Region_Metadata,
		reply: Reply(mln_engine.Offline_Region),
	) -> mln_style.Error {
		Captures :: struct {
			definition: mln_engine.Offline_Region_Definition, // Owned.
			metadata:   mln_engine.Offline_Region_Metadata, // Owned.
		}
		command := support.task_make(
			Captures{definition, metadata},
			proc(c_: ^Captures, command: Offline_Command_Task(mln_engine.Offline_Region)) {
				mln_engine.database_file_source_create_offline_region(
					command.database,
					&c_.definition,
					c_.metadata[:],
					reply_on(mln_engine.queue_clone(&command.core.queue), command.resolver),
				)
			},
			proc(c_: ^Captures) {
				mln_engine.offline_region_definition_destroy(&c_.definition)
				delete(c_.metadata)
			},
			self.runtime.shared.arc.allocator,
		)
		return runtime_offline_command(self.runtime, reply, command, mln_engine.offline_region_destroy)
	}

	// The region `region_id`, or nil when the database has none.
	offline_region :: proc(
		self: ^Offline,
		region_id: i64,
		reply: Reply(Maybe(mln_engine.Offline_Region)),
	) -> mln_style.Error {
		command := support.task_make(
			region_id,
			proc(region_id: ^i64, command: Offline_Command_Task(Maybe(mln_engine.Offline_Region))) {
				mln_engine.database_file_source_get_offline_region(
					command.database,
					region_id^,
					reply_on(mln_engine.queue_clone(&command.core.queue), command.resolver),
				)
			},
			self.runtime.shared.arc.allocator,
		)
		return runtime_offline_command(self.runtime, reply, command, proc(value: ^Maybe(mln_engine.Offline_Region)) {
			if region, ok := &value.?; ok {
				mln_engine.offline_region_destroy(region)
			}
		})
	}

	// Every region in the database.
	offline_regions :: proc(self: ^Offline, reply: Reply([dynamic]mln_engine.Offline_Region)) -> mln_style.Error {
		command := support.task_from_proc(proc(command: Offline_Command_Task([dynamic]mln_engine.Offline_Region)) {
			mln_engine.database_file_source_list_offline_regions(
				command.database,
				reply_on(mln_engine.queue_clone(&command.core.queue), command.resolver),
			)
		})
		return runtime_offline_command(self.runtime, reply, command, offline_regions_destroy)
	}

	// Copies the regions of another cache database into this one, and gives this
	// database's copy of each. A region that this database has already isn't copied
	// again. The other database only needs to be readable. Copies
	// `side_database_path`.
	//
	// Fails with `mln_style.Error_Kind.Invalid_Argument` when `side_database_path`
	// names no database file that opens for reading. That check opens the file on
	// the calling thread.
	offline_merge_regions :: proc(
		self: ^Offline,
		side_database_path: string,
		reply: Reply([dynamic]mln_engine.Offline_Region),
	) -> mln_style.Error {
		if err := mln_engine.offline_check_side_database(side_database_path); err != nil {
			return reply_refuse(reply, err)
		}
		Captures :: struct {
			side_database_path: string, // Owned.
			allocator:          runtime.Allocator,
		}
		allocator := self.runtime.shared.arc.allocator
		command := support.task_make(
			Captures{strings.clone(side_database_path, allocator), allocator},
			proc(c_: ^Captures, command: Offline_Command_Task([dynamic]mln_engine.Offline_Region)) {
				mln_engine.database_file_source_merge_offline_regions(
					command.database,
					c_.side_database_path,
					reply_on(mln_engine.queue_clone(&command.core.queue), command.resolver),
				)
			},
			proc(c_: ^Captures) {
				delete(c_.side_database_path, c_.allocator)
			},
			allocator,
		)
		return runtime_offline_command(self.runtime, reply, command, offline_regions_destroy)
	}

	// Changes the settings of a region that `update` sets, and gives the region.
	// Fails with `mln_style.Error_Kind.Not_Found`, changing nothing, when the
	// database has no region `region_id`, and with `Invalid_Argument` for observed
	// events with map events. Takes ownership of `update`.
	offline_update_region :: proc(
		self: ^Offline,
		region_id: i64,
		update: Offline_Region_Update,
		reply: Reply(mln_engine.Offline_Region),
	) -> mln_style.Error {
		if events, ok := update.observed_events.?; ok && !(events <= EVENT_MASK_ALL_RUNTIME_EVENTS) {
			update := update
			offline_region_update_destroy(&update)
			return reply_refuse(
				reply,
				mln_style.error_invalid_argument("an offline region reports only runtime events"),
			)
		}
		Captures :: struct {
			region_id: i64,
			update:    Offline_Region_Update, // Owned.
		}
		command := support.task_make(
			Captures{region_id, update},
			proc(c_: ^Captures, command: Offline_Command_Task(mln_engine.Offline_Region)) {
				update := c_.update
				c_.update = {}
				update_region(command.database, command.core, c_.region_id, update, command.resolver)
			},
			proc(c_: ^Captures) {
				offline_region_update_destroy(&c_.update)
			},
			self.runtime.shared.arc.allocator,
		)
		return runtime_offline_command(self.runtime, reply, command, mln_engine.offline_region_destroy)
	}

	// A region's download progress.
	offline_region_status :: proc(
		self: ^Offline,
		region_id: i64,
		reply: Reply(mln_engine.Offline_Region_Status),
	) -> mln_style.Error {
		command := support.task_make(
			region_id,
			proc(region_id: ^i64, command: Offline_Command_Task(mln_engine.Offline_Region_Status)) {
				mln_engine.database_file_source_get_offline_region_status(
					command.database,
					region_id^,
					reply_on(mln_engine.queue_clone(&command.core.queue), command.resolver),
				)
			},
			self.runtime.shared.arc.allocator,
		)
		return runtime_offline_command(self.runtime, reply, command, nil)
	}

	// How long a region's stored resources stay usable. Before
	// `mln_engine.Offline_Region_Expiry.usable_offline_until`, a download refreshes
	// them.
	offline_region_expiry :: proc(
		self: ^Offline,
		region_id: i64,
		reply: Reply(mln_engine.Offline_Region_Expiry),
	) -> mln_style.Error {
		command := support.task_make(
			region_id,
			proc(region_id: ^i64, command: Offline_Command_Task(mln_engine.Offline_Region_Expiry)) {
				mln_engine.database_file_source_get_offline_region_expiry(
					command.database,
					region_id^,
					reply_on(mln_engine.queue_clone(&command.core.queue), command.resolver),
				)
			},
			self.runtime.shared.arc.allocator,
		)
		return runtime_offline_command(self.runtime, reply, command, nil)
	}

	// Makes each resource of a region stale, so maps check it with its server when
	// they next use it, and the region's next download refreshes them all. The
	// region keeps its resources, which stay usable unless their server requires
	// checking them first.
	offline_invalidate_region :: proc(self: ^Offline, region_id: i64, reply: Reply(struct {})) -> mln_style.Error {
		command := support.task_make(region_id, proc(region_id: ^i64, command: Offline_Command_Task(struct {})) {
				mln_engine.database_file_source_invalidate_offline_region(
					command.database,
					region_id^,
					reply_on(mln_engine.queue_clone(&command.core.queue), command.resolver),
				)
			}, self.runtime.shared.arc.allocator)
		return runtime_offline_command(self.runtime, reply, command, nil)
	}

	// Deletes a region, with the resources that no other region uses.
	offline_delete_region :: proc(self: ^Offline, region_id: i64, reply: Reply(struct {})) -> mln_style.Error {
		command := support.task_make(region_id, proc(region_id: ^i64, command: Offline_Command_Task(struct {})) {
				mln_engine.database_file_source_delete_offline_region(
					command.database,
					region_id^,
					reply_on(mln_engine.queue_clone(&command.core.queue), command.resolver),
				)
			}, self.runtime.shared.arc.allocator)
		return runtime_offline_command(self.runtime, reply, command, nil)
	}

	@(private = "file")
	offline_regions_destroy :: proc(regions: ^[dynamic]mln_engine.Offline_Region) {
		support.destroy_list(regions, mln_engine.offline_region_destroy)
	}

	// Makes the changes that `update` holds in one database task, and resolves
	// with the region. A failure, such as a missing region, changes nothing, and
	// updates apply in the order they were sent. Takes ownership of `update` and
	// `resolver`.
	@(private = "file")
	update_region :: proc(
		database: ^mln_engine.Database_File_Source,
		core: ^Runtime_Core,
		region_id: i64,
		update: Offline_Region_Update,
		resolver: Resolver(mln_engine.Offline_Region),
	) {
		queue_ := mln_engine.queue_clone(&core.queue)
		// An observer of no events reports nothing, as no observer would.
		observer: ^mln_engine.Offline_Region_Observer
		if events, ok := update.observed_events.?; ok {
			region_observer := support.arc_create(
				Region_Observer{region_id = region_id, events = events, queue = mln_engine.queue_clone(&queue_)},
				region_observer_destroy,
				core.allocator,
			)
			region_observer.offline_region_observer = {
				owner  = &region_observer.arc,
				vtable = &region_observer_vtable,
			}
			observer = &region_observer.offline_region_observer
		}
		mln_engine.database_file_source_update_offline_region(
			database,
			region_id,
			update.metadata,
			observer,
			update.download_state,
			reply_on(queue_, resolver),
		)
	}

	// Sends an observed region's download events to the runtime's handler, on the
	// runtime's thread. Crosses threads.
	@(private = "file")
	Region_Observer :: struct {
		using arc:               support.Arc,
		offline_region_observer: mln_engine.Offline_Region_Observer,
		region_id:               i64,
		events:                  Event_Mask,
		queue:                   Core_Queue, // Owned.
	}

	@(private = "file", rodata)
	region_observer_vtable := mln_engine.Offline_Region_Observer_VTable {
		status_changed = region_observer_status_changed,
		response_error = region_observer_response_error,
	}

	@(private = "file")
	region_observer_destroy :: proc(self: ^Region_Observer) {
		mln_engine.queue_destroy(&self.queue)
	}

	// Takes ownership of `kind`, whose memory is from the observer's allocator
	// (`arc.allocator`).
	@(private = "file")
	region_observer_send :: proc(self: ^Region_Observer, kind: Runtime_Event_Kind) {
		kind := kind
		allocator := self.arc.allocator
		if runtime_event_kind_event_type(&kind) not_in self.events {
			runtime_event_kind_destroy(&kind, allocator)
			return
		}
		Captures :: struct {
			event:     Runtime_Event, // Owned: from `allocator`.
			allocator: runtime.Allocator,
		}
		event := Runtime_Event {
			source = Event_Source_Runtime{},
			kind   = kind,
		}
		post(&self.queue, support.task_make(Captures{event, allocator}, proc(c_: ^Captures, task: Run_Task) {
					events := make([dynamic]Runtime_Event, 0, 1, c_.allocator)
					append(&events, c_.event)
					c_.event = {}
					runtime_core_send_events(task.core, events, task.outbox)
				}, proc(c_: ^Captures) {
					runtime_event_destroy(&c_.event, c_.allocator)
				}, allocator))
	}

	@(private = "file")
	region_observer_status_changed :: proc(
		self: ^mln_engine.Offline_Region_Observer,
		status: mln_engine.Offline_Region_Status,
	) {
		observer := container_of(self, Region_Observer, "offline_region_observer")
		region_observer_send(
			observer,
			Runtime_Event_Kind_Offline_Region_Status_Changed{region_id = observer.region_id, status = status},
		)
	}

	@(private = "file")
	region_observer_response_error :: proc(
		self: ^mln_engine.Offline_Region_Observer,
		error: mln_engine.Resource_Error,
	) {
		observer := container_of(self, Region_Observer, "offline_region_observer")
		region_observer_send(
			observer,
			Runtime_Event_Kind_Offline_Region_Response_Error {
				region_id = observer.region_id,
				error = mln_engine.resource_error_clone(error, observer.arc.allocator),
			},
		)
	}
}
