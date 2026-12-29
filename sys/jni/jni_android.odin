#+build linux:android
package mln_sys_jni

import "core:strings"
import "core:sys/android"
import "core:unicode/utf16"

import "mln:sys/platform"

// The calling thread's JNI functions. Borrowed: valid on this thread alone.
Env :: ^android.JNIEnv

// A reference to a Java object, an array or a class, a local one unless a
// comment says that it is global; nil is Java's null.
Object :: android.jobject

// An argument of a Java call: `{l = object}`, `{i = 1}`, `{z = android.JNI_TRUE}`.
Value :: android.jvalue

// Why a call into Java failed.
Error :: enum {
	None,
	// The process has no Java VM, or the thread couldn't attach to it.
	No_VM,
	// Java threw an exception, which is pending.
	Exception,
	// Java gave null for what has to be an object.
	Null,
}

// The Java VM: the one that `android.jni_set_vm` recorded, as Android
// initialization does, or else the process's own, from API level 31, such as an
// app's that didn't initialize the library. nil in a process without one.
@(require_results)
java_vm :: proc() -> ^android.JavaVM {
	if vm := android.jni_vm(); vm != nil {
		return vm
	}
	vm := process_java_vm()
	if vm != nil {
		android.jni_set_vm(vm)
	}
	return vm
}

// The process's Java VM, through `JNI_GetCreatedJavaVMs`, which libnativehelper
// has for apps from API level 31. Before that, a process without a Java VM can
// still have loaded libnativehelper, whose `JNI_GetCreatedJavaVMs` then aborts
// the process instead of finding none.
@(private = "file", require_results)
process_java_vm :: proc() -> ^android.JavaVM {
	Get_Created_Java_VMs :: #type proc "c" (
		vms: [^]^android.JavaVM,
		capacity: android.jsize,
		count: ^android.jsize,
	) -> android.jint

	if android.android_get_device_api_level() < 31 {
		return nil
	}
	library, _ := platform.library_open("libnativehelper.so")
	if library == nil {
		return nil
	}
	// It stays loaded: its VM lives as long as the process.
	address, _ := platform.library_symbol(library, "JNI_GetCreatedJavaVMs")
	if address == nil {
		return nil
	}
	vm: [1]^android.JavaVM
	count: android.jsize
	status := Get_Created_Java_VMs(address)(raw_data(vm[:]), 1, &count)
	return vm[0] if status == android.JNI_OK && count == 1 else nil
}

// Attaches the calling thread to the Java VM, if it isn't, until the thread
// ends, and opens a frame of local references, which `end` closes.
@(require_results)
begin :: proc() -> (env: Env, err: Error) {
	if java_vm() == nil {
		return nil, .No_VM
	}
	env = android.jni_env()
	if env == nil {
		return nil, .No_VM
	}
	if err = frame_begin(env); err != nil {
		env->ExceptionClear()
		return nil, err
	}
	return env, nil
}

// Clears the exception that is pending, if any, and ends the local references
// made since `begin`.
end :: proc(env: Env) {
	env->ExceptionClear()
	env->PopLocalFrame(nil)
}

// Opens another frame of local references, for a loop's turn. Close it with
// `frame_end`.
@(require_results)
frame_begin :: proc(env: Env) -> Error {
	// How many references surely have room. More of them can be made.
	CAPACITY :: 16
	return nil if env->PushLocalFrame(CAPACITY) == android.JNI_OK else .Exception
}

// Ends the local references made since `frame_begin`. An exception stays pending.
frame_end :: proc(env: Env) {
	env->PopLocalFrame(nil)
}

// The arguments as JNI takes them.
@(private = "file", require_results)
arguments :: proc "contextless" (args: []Value) -> ^Value {
	return raw_data(args)
}

// `.Exception` if one is pending.
@(private = "file", require_results)
pending :: proc(env: Env) -> Error {
	return .Exception if env->ExceptionCheck() != android.JNI_FALSE else nil
}

// The class named as in a signature, `java/net/URL`.
@(require_results)
find_class :: proc(env: Env, name: cstring) -> (class: Object, err: Error) {
	class = env->FindClass(name)
	return class, nil if class != nil else .Exception
}

@(private = "file", require_results)
method_of :: proc(env: Env, object: Object, name, signature: cstring) -> (method: android.jmethodID, err: Error) {
	if object == nil {
		return nil, .Null
	}
	class := env->GetObjectClass(object)
	method = env->GetMethodID(class, name, signature)
	env->DeleteLocalRef(class)
	return method, nil if method != nil else .Exception
}

// Calls a method that returns an object, which can be null.
@(require_results)
call_object :: proc(
	env: Env,
	object: Object,
	name, signature: cstring,
	args: ..Value,
) -> (
	result: Object,
	err: Error,
) {
	method := method_of(env, object, name, signature) or_return
	result = env->CallObjectMethodA(object, method, arguments(args))
	return result, pending(env)
}

// Calls a method that returns an int.
@(require_results)
call_int :: proc(env: Env, object: Object, name, signature: cstring, args: ..Value) -> (result: i32, err: Error) {
	method := method_of(env, object, name, signature) or_return
	result = env->CallIntMethodA(object, method, arguments(args))
	return result, pending(env)
}

// Calls a method that returns a long.
@(require_results)
call_long :: proc(env: Env, object: Object, name, signature: cstring, args: ..Value) -> (result: i64, err: Error) {
	method := method_of(env, object, name, signature) or_return
	result = env->CallLongMethodA(object, method, arguments(args))
	return result, pending(env)
}

// Calls a method that returns nothing.
@(require_results)
call_void :: proc(env: Env, object: Object, name, signature: cstring, args: ..Value) -> Error {
	method := method_of(env, object, name, signature) or_return
	env->CallVoidMethodA(object, method, arguments(args))
	return pending(env)
}

// Calls a static method of `class`, by its name, that returns an object.
@(require_results)
call_static :: proc(env: Env, class, name, signature: cstring, args: ..Value) -> (result: Object, err: Error) {
	class_ := find_class(env, class) or_return
	defer env->DeleteLocalRef(class_)
	method := env->GetStaticMethodID(class_, name, signature)
	if method == nil {
		return nil, .Exception
	}
	result = env->CallStaticObjectMethodA(class_, method, arguments(args))
	return result, pending(env)
}

// The object in a static field of `class`, by its name.
@(require_results)
static_field :: proc(env: Env, class, name, signature: cstring) -> (value: Object, err: Error) {
	class_ := find_class(env, class) or_return
	defer env->DeleteLocalRef(class_)
	field := env->GetStaticFieldID(class_, name, signature)
	if field == nil {
		return nil, .Exception
	}
	return env->GetStaticObjectField(class_, field), pending(env)
}

// A new object of `class`, by its name, by the constructor with `signature`.
@(require_results)
new_object :: proc(env: Env, class, signature: cstring, args: ..Value) -> (object: Object, err: Error) {
	class_ := find_class(env, class) or_return
	defer env->DeleteLocalRef(class_)
	return new_object_of_class(env, class_, signature, ..args)
}

// A new object of `class` by the constructor with `signature`.
@(require_results)
new_object_of_class :: proc(
	env: Env,
	class: Object,
	signature: cstring,
	args: ..Value,
) -> (
	object: Object,
	err: Error,
) {
	constructor := env->GetMethodID(class, "<init>", signature)
	if constructor == nil {
		return nil, .Exception
	}
	object = env->NewObjectA(class, constructor, arguments(args))
	return object, nil if object != nil else .Exception
}

// Whether `object`, which isn't null, is a `class`, by its name.
@(require_results)
is_instance_of :: proc(env: Env, object: Object, class: cstring) -> (is_instance: bool, err: Error) {
	class_ := find_class(env, class) or_return
	defer env->DeleteLocalRef(class_)
	return env->IsInstanceOf(object, class_) != android.JNI_FALSE, nil
}

// A Java string with the characters of `text`.
@(require_results)
new_string :: proc(env: Env, text: string) -> (object: Object, err: Error) {
	// JNI's own UTF-8 is a modified one, so the text goes as UTF-16. It has at
	// most a unit for each byte.
	units := make([]u16, len(text) + 1, context.temp_allocator)
	length := utf16.encode_string(units, text)
	object = env->NewString(raw_data(units), android.jsize(length))
	return object, nil if object != nil else .Exception
}

// The characters of a Java string; `.Null` for null. Returns memory from
// `allocator`.
@(require_results)
string_text :: proc(env: Env, object: Object, allocator := context.allocator) -> (text: string, err: Error) {
	if object == nil {
		return "", .Null
	}
	units := make([]u16, env->GetStringLength(object) + 1, context.temp_allocator)
	length := android.jsize(len(units) - 1)
	env->GetStringRegion(object, 0, length, raw_data(units))
	pending(env) or_return
	// A UTF-16 unit is at most three bytes of UTF-8.
	bytes := make([]u8, 3 * len(units), context.temp_allocator)
	written := utf16.decode_to_utf8(bytes, units[:length])
	return strings.clone(string(bytes[:written]), allocator), nil
}

// A global reference to `object`, which keeps it alive on every thread. Let go of
// it with `release`.
@(require_results)
retain :: proc(env: Env, object: Object) -> (global: Object, err: Error) {
	if object == nil {
		return nil, .Null
	}
	global = env->NewGlobalRef(object)
	return global, nil if global != nil else .Exception
}

// Ends a global reference, from any thread. Nil is allowed.
release :: proc(global: Object) {
	if global == nil || java_vm() == nil {
		return
	}
	if env := android.jni_env(); env != nil {
		env->DeleteGlobalRef(global)
	}
}

// Clears the pending exception and returns it, or nil without one.
@(require_results)
take_exception :: proc(env: Env) -> Object {
	return android.jni_take_exception(env)
}

// The message of an exception; not ok when it has none. Leaves no exception
// pending. The text is from `allocator`.
@(require_results)
exception_message :: proc(env: Env, exception: Object, allocator := context.allocator) -> (text: string, ok: bool) {
	message, err := call_object(env, exception, "getMessage", "()Ljava/lang/String;")
	if err == nil {
		text, err = string_text(env, message, allocator)
	}
	env->ExceptionClear()
	return text, err == nil
}

// The words for `err`: a Java exception's, which it clears, are its class and its
// message. In temp memory.
@(require_results)
error_text :: proc(env: Env, err: Error) -> string {
	switch err {
	case .None:
		return ""
	case .No_VM:
		return "the process has no Java VM"
	case .Null:
		return "Java gave null for an object"
	case .Exception:
	}
	exception := take_exception(env)
	if exception == nil {
		return "a JNI call failed"
	}
	message, _ := exception_message(env, exception, context.temp_allocator)
	class := env->GetObjectClass(exception)
	name, name_err := call_object(env, class, "getName", "()Ljava/lang/String;")
	class_name: string
	if name_err == nil {
		class_name, name_err = string_text(env, name, context.temp_allocator)
	}
	env->ExceptionClear()
	return strings.concatenate({class_name, ": ", message}, context.temp_allocator)
}
