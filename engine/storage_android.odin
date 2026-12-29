#+build linux:android
package mln_engine

import "base:runtime"
import "core:fmt"
import "core:io"
import "core:strings"
import "core:sync"
import "core:sys/android"

import mln_style "mln:style"
import "mln:support"
import "mln:sys/jni"
import "mln:sys/platform"

// What the file sources need of the Android app that they run in: HTTP goes
// through `HttpURLConnection` in the app's Java VM, and `asset://` URLs load the
// app's assets, from its `AssetManager`.

// The asset path whose files are the app's assets, which is the default on
// Android: `asset://style.json` loads the app's `assets/style.json`, as does
// `file:///android_asset/style.json`.
@(private)
APP_ASSETS :: "/android_asset"

// The name in the app's `assets` directory of the file at `path`, when `path` is
// under `APP_ASSETS`. It borrows `path`.
@(private, require_results)
app_asset_name :: proc(path: string) -> (name: string, ok: bool) {
	name = support.strip_prefix(path, APP_ASSETS) or_return
	name = support.strip_prefix(name, "/") or_return
	// `asset:///style.json` names `style.json` too.
	return support.trim_start_matches(name, "/"), true
}

// What `android_init` keeps of the app. Never released.
@(private = "file")
app: struct {
	mutex:       sync.Mutex, // Held while they are set.
	// atomic. Any thread may use it. The Java object that it comes from, of which
	// a global reference is left, keeps it alive.
	assets:      ^android.AAssetManager,
	// atomic. A global reference to the application `Context`.
	application: jni.Object,
}

// The application `Context` that `android_init` retained, or nil before it.
// Borrowed: a global reference, valid for the process.
@(private, require_results)
application_context :: proc() -> jni.Object {
	return sync.atomic_load_explicit(&app.application, .Acquire)
}

// Gives the file sources the Java VM of `jni_env`, the calling thread's
// `JNIEnv*`, and the app's `context_`, a live reference to an Android `Context`,
// such as the application. Call it before the first HTTP request or app asset; a
// later call changes nothing. Without it, app assets fail, and HTTP requests fail
// unless the process has a Java VM of its own.
//
// Fails when JNI fails, such as for a `context_` that is no `Context`, and leaves
// no Java exception pending. The error text lives in temp memory.
@(require_results)
android_init :: proc(jni_env: rawptr, context_: rawptr) -> mln_style.Error {
	env := jni.Env(jni_env)
	if err := retain_app(env, jni.Object(context_)); err != nil {
		return mln_style.error_failedf("Android initialization failed: %s", jni.error_text(env, err))
	}
	network_controller_refresh_monitor(network_controller_global())
	return nil
}

@(private = "file", require_results)
retain_app :: proc(env: jni.Env, context_: jni.Object) -> jni.Error {
	jni.frame_begin(env) or_return
	defer jni.frame_end(env)
	sync.guard(&app.mutex)
	if app.assets == nil {
		object := jni.call_object(env, context_, "getAssets", "()Landroid/content/res/AssetManager;") or_return
		retained := jni.retain(env, object) or_return
		manager := android.AAssetManager_fromJava(env, retained)
		if manager == nil {
			jni.release(retained)
			return .Null
		}
		sync.atomic_store_explicit(&app.assets, manager, .Release)
	}
	if app.application == nil {
		application := jni.call_object(env, context_, "getApplicationContext", "()Landroid/content/Context;") or_return
		// None is attached to the context yet.
		retained := jni.retain(env, application if application != nil else context_) or_return
		sync.atomic_store_explicit(&app.application, retained, .Release)
	}
	vm: ^android.JavaVM
	if env->GetJavaVM(&vm) != android.JNI_OK {
		return .No_VM
	}
	android.jni_set_vm(vm)
	return nil
}

// An open asset, which reads and seeks as a file does. Borrows `asset`.
@(private = "file", require_results)
asset_stream :: proc(asset: ^android.AAsset) -> platform.File_Stream {
	return {
		procedure = proc(
			data: rawptr,
			mode: platform.File_Stream_Mode,
			bytes_: []u8,
			offset: i64,
			whence: io.Seek_From,
			allocator: runtime.Allocator,
		) -> (
			n: i64,
			err: platform.Error,
		) {
			seek :: proc(asset: ^android.AAsset, offset: i64, whence: io.Seek_From) -> (at: i64, err: platform.Error) {
				// SEEK_SET, SEEK_CUR and SEEK_END, by their values.
				at = android.AAsset_seek64(asset, offset, i32(whence))
				return at, nil if at >= 0 else .Invalid_Offset
			}
			asset := (^android.AAsset)(data)
			#partial switch mode {
			case .Read:
				read := android.AAsset_read(asset, raw_data(bytes_), len(bytes_))
				if read < 0 {
					return 0, .Unknown
				}
				return i64(read), nil
			case .Seek:
				return seek(asset, offset, whence)
			case .Size:
				at := seek(asset, 0, .Current) or_return
				size := seek(asset, 0, .End) or_return
				_ = seek(asset, at, .Start) or_return
				return size, nil
			}
			return 0, .Unsupported
		},
		data = asset,
	}
}

// The app's asset `name`, a path in its `assets` directory, or `data_range`'s
// bytes of it, as `local_file_response` reads a file. Returns memory from
// `allocator`; free it with `response_destroy`.
@(private, require_results)
app_asset_response :: proc(name: string, data_range: Maybe([2]u64), allocator := context.allocator) -> Response {
	display := support.string_from_utf8_lossy(transmute([]u8)name)
	manager := sync.atomic_load_explicit(&app.assets, .Acquire)
	if manager == nil {
		message := "the app's assets are unknown before Android initialization"
		return response_error(resource_error_make(.Other, message), allocator)
	}
	asset: ^android.AAsset
	// A C string would end at the NUL and name another asset.
	if strings.index_byte(name, 0) < 0 {
		c_name := strings.clone_to_cstring(name, context.temp_allocator)
		asset = android.AAssetManager_open(manager, c_name, .RANDOM)
	}
	if asset == nil {
		return response_error(resource_error_make(.Not_Found, fmt.tprintf("Cannot find asset %s", display)), allocator)
	}
	defer android.AAsset_close(asset)
	return range_response(asset_stream(asset), data_range, fmt.tprintf("Cannot read asset %s", display), allocator)
}
