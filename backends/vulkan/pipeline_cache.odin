package mln_backends_vulkan

import "base:runtime"
import "core:encoding/endian"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"
import mln_gfx "mln:gfx"
import "mln:support"
import vk "vendor:vulkan"

// What a GPU's pipeline cache held when a device on it last saved it, which seeds
// the pipeline cache of the next one: the renderer of each map makes the same
// pipelines. It is kept in memory for the process, and in gfx's disk cache for the
// next process, which then makes its pipelines without compiling their shaders
// again.
//
// The data is kept for a GPU and driver: its vendor and device IDs, driver version
// and pipeline cache UUID, which the data's own header names too. The driver checks
// that header again when it reads the data, and ignores data of another GPU or
// driver.

// How long after a renderer's last new pipeline the pipeline cache is saved, so that
// a process that ends without destroying its devices, as a mobile app's often does,
// keeps its pipelines.
@(private = "file")
SAVE_DELAY :: time.Second

// Whether a device's `VkPipelineCache` persists across devices or lives only as long
// as the `VkDevice` does.
@(private)
Persistence :: enum {
	// Seed from the process's and the disk cache, and save back on change and at the
	// end.
	Shared,
	// Start empty and keep pipelines only for the lifetime of the `VkDevice`.
	//
	// For MoltenVK, which keeps compressed Metal shader source and compiles every
	// cached shader inside `vkCreatePipelineCache`, a cold start of seconds, while
	// the system's Metal cache keeps compiled shaders already.
	Device_Only,
}

// Whether the pipeline cache holds pipelines that no save wrote.
@(private = "file")
Save_State :: enum u8 {
	Clean,
	Scheduled,
	Dirty,
}

// The `VkPipelineCache` of a device, which its renderers share. It is saved off the
// render thread once pipelines settle, and at the latest when it is destroyed. It
// must not move once it is used. Crosses threads.
@(private)
Device_Pipeline_Cache :: struct {
	save_id:     u64,
	persistence: Persistence,
	mutex:       sync.Mutex,
	cache:       vk.PipelineCache, // Owned; null until first used. guarded by mutex
	state:       Save_State, // atomic
}

@(private = "file")
next_save_id: u64 // atomic

@(private)
@(require_results)
device_pipeline_cache_make :: proc(persistence: Persistence) -> Device_Pipeline_Cache {
	return {save_id = sync.atomic_add_explicit(&next_save_id, 1, .Relaxed), persistence = persistence}
}

// The pipeline cache, created on first use, for `.Shared` from the process's or the
// disk cache's seed. `device` and `properties` are the owner's in each call.
@(private)
@(require_results)
device_pipeline_cache_get :: proc(
	self: ^Device_Pipeline_Cache,
	device: ^Vulkan_Device,
	properties: ^vk.PhysicalDeviceProperties,
) -> (
	cache: vk.PipelineCache,
	result: vk.Result,
) {
	sync.mutex_guard(&self.mutex)
	if self.cache != 0 {
		return self.cache, .SUCCESS
	}
	seed: []u8
	if self.persistence == .Shared {
		seed = pipeline_cache_seed(properties, context.temp_allocator)
	}
	info := vk.PipelineCacheCreateInfo {
		sType           = .PIPELINE_CACHE_CREATE_INFO,
		initialDataSize = len(seed),
		pInitialData    = raw_data(seed),
	}
	result = device.CreatePipelineCache(device.handle, &info, nil, &self.cache)
	return self.cache, result
}

// Marks the cache as holding pipelines created since the last save was scheduled.
@(private)
device_pipeline_cache_mark_dirty :: proc(self: ^Device_Pipeline_Cache) {
	if self.persistence == .Shared {
		sync.atomic_store_explicit(&self.state, .Dirty, .Release)
	}
}

// Has the cache saved in the background once no pipeline is added for a while, if
// one was since the last call. `device_pipeline_cache_destroy` waits for it.
@(private)
device_pipeline_cache_schedule_save :: proc(
	self: ^Device_Pipeline_Cache,
	device: ^Vulkan_Device,
	properties: ^vk.PhysicalDeviceProperties,
) {
	if self.persistence != .Shared {
		return
	}
	_, was_dirty := sync.atomic_compare_exchange_strong_explicit(
		&self.state,
		Save_State.Dirty,
		Save_State.Scheduled,
		.Acq_Rel,
		.Relaxed,
	)
	if !was_dirty {
		return
	}
	saver := pipeline_cache_saver()
	if saver == nil {
		// Saved when it is destroyed.
		sync.atomic_store_explicit(&self.state, .Dirty, .Release)
		return
	}
	// The pointers are Borrowed: valid until `device_pipeline_cache_destroy`, which
	// cancels the job, or waits for it, before it goes on.
	Save :: struct {
		cache:      ^Device_Pipeline_Cache,
		device:     ^Vulkan_Device,
		properties: ^vk.PhysicalDeviceProperties,
	}
	saver_schedule(
		saver,
		self.save_id,
		SAVE_DELAY,
		support.job_make(
			Save{self, device, properties},
			proc(save: ^Save) {
				cache := save.cache
				// Before the cache is read, so that a pipeline created meanwhile leaves
				// `.Dirty` as it is.
				sync.atomic_compare_exchange_strong_explicit(
					&cache.state,
					Save_State.Scheduled,
					Save_State.Clean,
					.Acq_Rel,
					.Relaxed,
				)
				sync.mutex_lock(&cache.mutex)
				handle := cache.cache
				sync.mutex_unlock(&cache.mutex)
				// Vulkan allows reading a pipeline cache while another thread creates
				// pipelines through it.
				data, result := pipeline_cache_data(save.device, handle, context.allocator)
				defer delete(data)
				if result == .SUCCESS {
					pipeline_cache_save(save.properties, data)
				} else {
					support.log_event(
						.Debug,
						LOG_TARGET_RENDER,
						"the pipeline cache's data is unavailable",
						{"error", result_string(result)},
					)
				}
			},
			support.process_allocator(),
		),
	)
}

// Cancels a pending save, waits for a running one, saves what wasn't, and destroys
// the cache, through which no thread creates pipelines any more.
@(private)
device_pipeline_cache_destroy :: proc(
	self: ^Device_Pipeline_Cache,
	device: ^Vulkan_Device,
	properties: ^vk.PhysicalDeviceProperties,
) {
	pending := false
	if self.persistence == .Shared {
		if saver := pipeline_cache_saver(); saver != nil {
			pending = saver_cancel(saver, self.save_id)
		}
	}
	if self.cache == 0 {
		return
	}
	dirty := sync.atomic_exchange_explicit(&self.state, .Clean, .Acq_Rel) != .Clean
	if pending || dirty {
		data, result := pipeline_cache_data(device, self.cache, context.allocator)
		defer delete(data)
		if result == .SUCCESS {
			pipeline_cache_save(properties, data)
		}
	}
	device.DestroyPipelineCache(device.handle, self.cache, nil)
	self.cache = 0
}

// What `cache` holds, for the next one. Returns memory from `allocator`, on failure
// too; free it with `delete`.
@(private = "file")
pipeline_cache_data :: proc(
	device: ^Vulkan_Device,
	cache: vk.PipelineCache,
	allocator: runtime.Allocator,
) -> (
	data: []u8,
	result: vk.Result,
) {
	for {
		size: int
		if result = device.GetPipelineCacheData(device.handle, cache, &size, nil); result != .SUCCESS {
			return
		}
		data = make([]u8, size, allocator)
		result = device.GetPipelineCacheData(device.handle, cache, &size, raw_data(data))
		if result == .SUCCESS && size < len(data) {
			shorter := slice.clone(data[:size], allocator)
			delete(data, allocator)
			data = shorter
		}
		if result != .INCOMPLETE {
			return
		}
		// Another thread added a pipeline since the size was asked for.
		delete(data, allocator)
		data = nil
	}
}

// A GPU and driver whose pipeline cache data is kept: its vendor ID, device ID,
// driver version and pipeline cache UUID.
@(private)
Pipeline_Cache_Key :: distinct [12 + vk.UUID_SIZE]u8

// A GPU's pipeline cache data.
@(private)
Saved_Pipelines :: struct {
	// The data last saved or loaded.
	data:             []u8, // Owned.
	// The directory of the disk cache that holds data of `persisted_len` bytes: where
	// it was last written to or read from. "" for none.
	persisted_in:     string, // Owned.
	persisted_length: int,
}

// The data of each GPU's pipeline cache, in `support.process_allocator()`.
@(private)
saved_pipelines: struct {
	mutex: sync.Mutex,
	gpus:  map[Pipeline_Cache_Key]Saved_Pipelines, // guarded by mutex
}

@(private = "file")
saver_once: sync.Once
@(private = "file")
saver_value: ^Saver // Strong; written once, under saver_once

// The saver of every device's pipeline cache, or nil if its thread can't start.
// Borrowed: valid for the life of the process.
@(private = "file")
pipeline_cache_saver :: proc() -> ^Saver {
	sync.once_do(&saver_once, proc() {
		saver_value, _ = saver_create(support.process_allocator())
	})
	return saver_value
}

@(private)
@(require_results)
pipeline_cache_key :: proc(properties: ^vk.PhysicalDeviceProperties) -> (key: Pipeline_Cache_Key) {
	endian.unchecked_put_u32le(key[0:], properties.vendorID)
	endian.unchecked_put_u32le(key[4:], properties.deviceID)
	endian.unchecked_put_u32le(key[8:], properties.driverVersion)
	copy(key[12:], properties.pipelineCacheUUID[:])
	return
}

// The disk cache's entry of `key`. Temp-allocated.
@(private)
@(require_results)
pipeline_cache_entry_name :: proc(key: Pipeline_Cache_Key) -> string {
	key := key
	return mln_gfx.entry_name("pipelines", key[:], context.temp_allocator)
}

// The data a new pipeline cache on the GPU of `properties` starts from: what was
// last saved in this process, or else in the disk cache. Empty without either.
// Returns memory from `allocator`; free it with `delete`.
@(private = "file")
pipeline_cache_seed :: proc(properties: ^vk.PhysicalDeviceProperties, allocator: runtime.Allocator) -> []u8 {
	disk, on := mln_gfx.disk_cache_open("vulkan", context.temp_allocator)
	return pipeline_cache_seed_from(properties, &disk if on else nil, allocator)
}

// Saves `data` of a pipeline cache on the GPU of `properties` for the next pipeline
// cache on it, and writes it to the disk cache unless the disk cache holds data of
// its length already. Copies `data`.
@(private)
pipeline_cache_save :: proc(properties: ^vk.PhysicalDeviceProperties, data: []u8) {
	disk, on := mln_gfx.disk_cache_open("vulkan", context.temp_allocator)
	pipeline_cache_save_to(properties, data, &disk if on else nil)
}

// `pipeline_cache_seed` from the disk cache `disk`, nil for none.
@(private)
@(require_results)
pipeline_cache_seed_from :: proc(
	properties: ^vk.PhysicalDeviceProperties,
	disk: ^mln_gfx.Disk_Cache,
	allocator := context.allocator,
) -> []u8 {
	key := pipeline_cache_key(properties)
	sync.mutex_guard(&saved_pipelines.mutex)
	if saved, found := saved_pipelines.gpus[key]; found {
		return slice.clone(saved.data, allocator)
	}
	if disk == nil {
		return nil
	}
	process := support.process_allocator()
	data, loaded := mln_gfx.disk_cache_load(disk, pipeline_cache_entry_name(key), key[:], process)
	if !loaded {
		return nil
	}
	support.log_event(.Debug, LOG_TARGET_RENDER, "pipeline cache loaded from disk", {"len", u64(len(data))})
	saved_pipelines_entry(key)^ = {
		data             = data,
		persisted_in     = strings.clone(disk.directory, process),
		persisted_length = len(data),
	}
	return slice.clone(data, allocator)
}

// `pipeline_cache_save` to the disk cache `disk`, nil for none.
@(private)
pipeline_cache_save_to :: proc(properties: ^vk.PhysicalDeviceProperties, data: []u8, disk: ^mln_gfx.Disk_Cache) {
	key := pipeline_cache_key(properties)
	process := support.process_allocator()
	sync.mutex_guard(&saved_pipelines.mutex)
	saved := saved_pipelines_entry(key)
	// The data grows with each pipeline added. Some drivers write the same pipelines
	// in another order each time, so data of the length on disk is taken to hold the
	// same pipelines. Written holding the lock, so that the file ends with the data
	// saved last.
	if disk != nil && (saved.persisted_in != disk.directory || saved.persisted_length != len(data)) {
		if mln_gfx.disk_cache_store(disk, pipeline_cache_entry_name(key), key[:], data) {
			delete(saved.persisted_in, process)
			saved.persisted_in = strings.clone(disk.directory, process)
			saved.persisted_length = len(data)
		}
	}
	delete(saved.data, process)
	saved.data = slice.clone(data, process)
}

// The entry of `key`, a new one if there is none. Under `saved_pipelines.mutex`.
@(private = "file")
saved_pipelines_entry :: proc(key: Pipeline_Cache_Key) -> ^Saved_Pipelines {
	gpus := &saved_pipelines.gpus
	if gpus.allocator.procedure == nil {
		gpus^ = make(map[Pipeline_Cache_Key]Saved_Pipelines, support.process_allocator())
	}
	_, saved, _, _ := map_entry(gpus, key)
	return saved
}
