#+build linux:android
package mln_engine

import "base:runtime"
import "core:sync"
import "core:sys/android"

import "mln:support"
import "mln:sys/jni"

// Android's network reachability, through
// `ConnectivityManager.registerDefaultNetworkCallback`.
//
// Its callback is a Java class, which the library brings along compiled
// (`BRIDGE_DEX`), loads with `dalvik.system.InMemoryDexClassLoader` and binds the
// native methods `onAvailable` and `onLost` of. The app needs no Java code of its
// own, but `android_init` needs to have run.

// `android/NetworkCallbackBridge.java`, compiled.
@(private = "file")
BRIDGE_DEX :: #load("../upstream/crates/core/engine/src/storage/network_monitor/android/network_callback_bridge.dex")

// What the callbacks of one registration share. Crosses threads.
@(private)
Android_Monitor_Entry :: struct {
	using arc:       support.Arc,
	callback:        Monitor_Callback, // Strong.
	mutex:           sync.Mutex, // Held while `callback` runs.
	current_network: Maybe(i64), // guarded by mutex. The handle of a `Network`.
	has_async_event: bool, // guarded by mutex
	stopped:         bool, // guarded by mutex. No callback runs any more.
}

@(private = "file")
entry_destroy :: proc(self: ^Android_Monitor_Entry) {
	support.arc_release(self.callback)
}

// The registrations by the ids that their Java objects hold.
@(private = "file")
monitors: struct {
	mutex:   sync.Mutex,
	entries: map[i64]^Android_Monitor_Entry, // guarded by mutex. Each Strong.
	last_id: i64, // guarded by mutex
}

// Registers an entry for `callback`, which it takes ownership of: its id, and a
// strong reference to it.
@(private, require_results)
android_monitor_register :: proc(callback: Monitor_Callback) -> (id: i64, entry: ^Android_Monitor_Entry) {
	allocator := support.process_allocator()
	entry = support.arc_create(Android_Monitor_Entry{callback = callback}, entry_destroy, allocator)
	sync.guard(&monitors.mutex)
	if monitors.entries == nil {
		monitors.entries = make(map[i64]^Android_Monitor_Entry, allocator)
	}
	monitors.last_id += 1
	monitors.entries[monitors.last_id] = support.arc_clone(entry)
	return monitors.last_id, entry
}

// Forgets the entry, and waits for its callback to return if it runs.
@(private)
android_monitor_unregister :: proc(id: i64) {
	sync.mutex_lock(&monitors.mutex)
	_, entry := delete_key(&monitors.entries, id)
	sync.mutex_unlock(&monitors.mutex)
	if entry == nil {
		return
	}
	sync.mutex_lock(&entry.mutex)
	entry.stopped = true
	sync.mutex_unlock(&entry.mutex)
	support.arc_release(entry)
}

// `NetworkCallbackBridge.onAvailable`.
@(private = "file")
native_on_available :: proc "c" (env: jni.Env, this, network: jni.Object) {
	context = support.thread_context(support.process_allocator())
	handle_network_event(env, this, network, true)
}

// `NetworkCallbackBridge.onLost`.
@(private = "file")
native_on_lost :: proc "c" (env: jni.Env, this, network: jni.Object) {
	context = support.thread_context(support.process_allocator())
	handle_network_event(env, this, network, false)
}

@(private = "file")
handle_network_event :: proc(env: jni.Env, this, network: jni.Object, available: bool) {
	read :: proc(env: jni.Env, this, network: jni.Object) -> (id: i64, handle: Maybe(i64), err: jni.Error) {
		field := env->GetFieldID(env->GetObjectClass(this), "id", "J")
		if field == nil {
			return 0, nil, .Exception
		}
		id = env->GetLongField(this, field)
		if network != nil {
			handle = network_handle(env, network) or_return
		}
		return id, handle, nil
	}

	// The thread is Java's, and nothing frees its own temp memory when it ends.
	temp := runtime.Arena {
		backing_allocator  = support.process_allocator(),
		minimum_block_size = 4096,
	}
	defer runtime.arena_destroy(&temp)
	context.temp_allocator = runtime.arena_allocator(&temp)

	id, handle, err := read(env, this, network)
	if err != nil {
		env->ExceptionClear()
		return
	}
	entry: ^Android_Monitor_Entry
	{
		sync.guard(&monitors.mutex)
		if found, ok := monitors.entries[id]; ok {
			entry = support.arc_clone(found)
		}
	}
	if entry == nil {
		return
	}
	defer support.arc_release(entry)

	callback := entry.callback.closure
	sync.guard(&entry.mutex)
	if entry.stopped {
		return
	}
	entry.has_async_event = true
	if available {
		changed := handle != nil && entry.current_network != handle
		if handle != nil {
			entry.current_network = handle
		}
		callback.call(callback.env, .Online, changed)
		return
	}
	current, has_current := entry.current_network.?
	if lost, names_one := handle.?; has_current && names_one && current != lost {
		return
	}
	entry.current_network = nil
	callback.call(callback.env, .Offline, true)
}

@(private = "file", require_results)
network_handle :: proc(env: jni.Env, network: jni.Object) -> (handle: i64, err: jni.Error) {
	return jni.call_long(env, network, "getNetworkHandle", "()J")
}

@(private = "file")
bridge: struct {
	once:  sync.Once,
	// A global reference; nil when it can't be loaded. Never released.
	class: jni.Object,
}

// `NetworkCallbackBridge`, whose native methods are bound, or nil when it can't
// be loaded, which the first call logs. Borrowed: a global reference, valid for
// the process.
@(private, require_results)
android_monitor_bridge_class :: proc(env: jni.Env, parent_loader: jni.Object) -> jni.Object {
	Captures :: struct {
		env:           jni.Env,
		parent_loader: jni.Object,
	}
	captures := Captures{env, parent_loader}
	sync.once_do(&bridge.once, proc(captures: rawptr) {
			env := (^Captures)(captures).env
			err: jni.Error
			bridge.class, err = load_bridge_class(env, (^Captures)(captures).parent_loader)
			if err != nil {
				support.log_event(
					.Warn,
					LOG_TARGET_GENERAL,
					"Could not load Android NetworkCallback bridge class",
					{"error", jni.error_text(env, err)},
				)
			}
		}, &captures)
	return bridge.class
}

// The class as a global reference.
@(private = "file", require_results)
load_bridge_class :: proc(env: jni.Env, parent_loader: jni.Object) -> (class: jni.Object, err: jni.Error) {
	dex := BRIDGE_DEX
	length := android.jsize(len(dex))
	bytes_ := env->NewByteArray(length)
	if bytes_ == nil {
		return nil, .Exception
	}
	env->SetByteArrayRegion(bytes_, 0, length, (^android.jbyte)(raw_data(dex)))
	buffer := jni.call_static(env, "java/nio/ByteBuffer", "wrap", "([B)Ljava/nio/ByteBuffer;", {l = bytes_}) or_return
	loader := jni.new_object(
		env,
		"dalvik/system/InMemoryDexClassLoader",
		"(Ljava/nio/ByteBuffer;Ljava/lang/ClassLoader;)V",
		{l = buffer},
		{l = parent_loader},
	) or_return
	name := jni.new_string(env, "org.maplibre.mln.NetworkCallbackBridge") or_return
	loaded := jni.call_object(env, loader, "loadClass", "(Ljava/lang/String;)Ljava/lang/Class;", {l = name}) or_return
	methods := [?]android.JNINativeMethod {
		{"onAvailable", "(Landroid/net/Network;)V", rawptr(native_on_available)},
		{"onLost", "(Landroid/net/Network;)V", rawptr(native_on_lost)},
	}
	if env->RegisterNatives(loaded, &methods[0], len(methods)) != android.JNI_OK {
		return nil, .Exception
	}
	return jni.retain(env, loaded)
}

// The registration of a callback. Crosses threads.
@(private = "file")
Android_Monitor :: struct {
	platform_monitor: Platform_Monitor,
	id:               i64,
	manager:          jni.Object, // Owned: a global reference.
	bridge:           jni.Object, // Owned: a global reference.
	allocator:        runtime.Allocator,
}

@(private = "file", rodata)
android_monitor_vtable := Platform_Monitor_VTable {
	destroy = android_monitor_destroy,
}

@(private = "file")
android_monitor_destroy :: proc(monitor: ^Platform_Monitor) {
	self := container_of(monitor, Android_Monitor, "platform_monitor")
	android_monitor_unregister(self.id)
	if env, err := jni.begin(); err == nil {
		// `end` clears an exception, such as for a callback that is gone.
		_ = jni.call_void(
			env,
			self.manager,
			"unregisterNetworkCallback",
			"(Landroid/net/ConnectivityManager$NetworkCallback;)V",
			{l = self.bridge},
		)
		jni.end(env)
	}
	jni.release(self.manager)
	jni.release(self.bridge)
	free(self, self.allocator)
}

// Watches the default network, or returns nil when it can't, before
// `android_init` or without the permission `ACCESS_NETWORK_STATE`, and the caller
// then assumes `Status.Online`. Takes ownership of `callback` on every path. The
// monitor is from `allocator`; free it with `platform_monitor_destroy`.
@(private)
network_monitor_start :: proc(callback: Monitor_Callback, allocator: runtime.Allocator) -> ^Platform_Monitor {
	app := application_context()
	env, attach_err := jni.begin()
	if attach_err != nil || app == nil {
		if attach_err == nil {
			jni.end(env)
		}
		support.arc_release(callback)
		return nil
	}
	defer jni.end(env)
	id, entry := android_monitor_register(callback)
	defer support.arc_release(entry)
	monitor, initial, err := register_callback(env, app, id)
	if monitor == {} {
		android_monitor_unregister(id)
		if err != nil {
			support.log_event(
				.Warn,
				LOG_TARGET_GENERAL,
				"Could not register Android default network callback (check ACCESS_NETWORK_STATE permission)",
				{"error", jni.error_text(env, err)},
			)
		}
		return nil
	}

	// Serialize the synchronous `getActiveNetwork()` snapshot with async callbacks
	// so a stale snapshot can never overwrite an `onAvailable` or `onLost`
	// observation that already arrived.
	sync.mutex_lock(&entry.mutex)
	if !entry.has_async_event {
		entry.current_network = initial
		callback.closure.call(callback.closure.env, .Online if initial != nil else .Offline, false)
	}
	sync.mutex_unlock(&entry.mutex)

	self := new(Android_Monitor, allocator)
	self^ = monitor
	self.allocator = allocator
	return &self.platform_monitor
}

// Registers a `NetworkCallbackBridge` of `id` with the app's
// `ConnectivityManager`: the monitor, zero when there is none, and the handle of
// the active network.
@(private = "file", require_results)
register_callback :: proc(
	env: jni.Env,
	app: jni.Object,
	id: i64,
) -> (
	monitor: Android_Monitor,
	initial: Maybe(i64),
	err: jni.Error,
) {
	parent_loader := jni.call_object(env, app, "getClassLoader", "()Ljava/lang/ClassLoader;") or_return
	class := android_monitor_bridge_class(env, parent_loader)
	if class == nil {
		return
	}
	name := jni.new_string(env, "connectivity") or_return
	manager := jni.call_object(
		env,
		app,
		"getSystemService",
		"(Ljava/lang/String;)Ljava/lang/Object;",
		{l = name},
	) or_return
	if manager == nil {
		return
	}
	object := jni.new_object_of_class(env, class, "(J)V", {j = id}) or_return
	jni.call_void(
		env,
		manager,
		"registerDefaultNetworkCallback",
		"(Landroid/net/ConnectivityManager$NetworkCallback;)V",
		{l = object},
	) or_return
	active := jni.call_object(env, manager, "getActiveNetwork", "()Landroid/net/Network;") or_return
	if active != nil {
		initial = network_handle(env, active) or_return
	}
	retained := jni.retain(env, manager) or_return
	retained_object, object_err := jni.retain(env, object)
	if object_err != nil {
		jni.release(retained)
		return {}, nil, object_err
	}
	return {
			platform_monitor = {vtable = &android_monitor_vtable},
			id = id,
			manager = retained,
			bridge = retained_object,
		},
		initial,
		nil
}
