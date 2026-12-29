#+build darwin:ios
package mln_tools_ios_test_host

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:os"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import "core:sys/posix"
import UI "vendor:darwin/UIKit"

// The app, which Info.plist describes: a window, and the program that the arguments name.

// Runs the app until the program has ended.
@(private)
app_run :: proc() -> ! {
	// UIKit takes no scene delegate without the protocol, which the compiler doesn't give a class.
	ObjC.class_addProtocol(ObjC.objc_getClass("MLNOdinTestHostScene"), ObjC.objc_getProtocol("UIWindowSceneDelegate"))
	argv := c_strings(os.args)
	status := UI.ApplicationMain(i32(len(argv)), raw_data(argv), nil, NS.AT("MLNOdinTestHostApp"))
	os.exit(int(status))
}

@(private = "file", objc_class = "MLNOdinTestHostApp", objc_superclass = UI.Responder, objc_implement, objc_context_provider = app_context_provider)
App :: struct {
	using _: UI.Responder,
}

// The compiler registers no class without methods.
@(private = "file", objc_type = App, objc_name = "launched", objc_selector = "application:didFinishLaunchingWithOptions:", objc_implement)
app_launched :: proc(_self: ^App, _application: ^UI.Application, _options: ^NS.Dictionary) -> bool {
	return true
}

@(private = "file")
app_context_provider :: proc "c" (_self: ^App) -> runtime.Context {
	return runtime.default_context()
}

@(private = "file")
Scene_Ivars :: struct {
	window:  ^UI.Window, // Strong (+1).
	started: bool,
}

// Info.plist names the class. Its methods run on the main thread.
@(private = "file", objc_class = "MLNOdinTestHostScene", objc_superclass = UI.Responder, objc_implement, objc_ivar = Scene_Ivars, objc_context_provider = scene_context_provider)
Scene :: struct {
	using _: UI.Responder,
}

@(private = "file")
scene_context_provider :: proc "c" (_self: ^Scene) -> runtime.Context {
	return runtime.default_context()
}

@(private = "file", objc_type = Scene, objc_name = "connect", objc_selector = "scene:willConnectToSession:options:", objc_implement)
scene_connect :: proc(self: ^Scene, scene: ^UI.WindowScene, _session: ^UI.SceneSession, _options: ^NS.Object) {
	window := UI.Window.alloc()->initWithWindowScene(scene)
	controller := UI.ViewController.alloc()->init()
	defer controller->release()
	(^UI.Window)(window)->setRootViewController((^UI.ViewController)(controller))
	(^UI.Window)(window)->makeKeyAndVisible()
	intrinsics.objc_ivar_get(self).window = (^UI.Window)(window)
}

// The app is in the foreground: starts the program, the first time. The device stays awake while
// it runs.
@(private = "file", objc_type = Scene, objc_name = "activated", objc_selector = "sceneDidBecomeActive:", objc_implement)
scene_activated :: proc(self: ^Scene, _scene: ^UI.Scene) {
	started := &intrinsics.objc_ivar_get(self).started
	if started^ {
		return
	}
	started^ = true
	UI.Application.sharedApplication()->setIdleTimerDisabled(true)
	attributes: posix.pthread_attr_t
	posix.pthread_attr_init(&attributes)
	defer posix.pthread_attr_destroy(&attributes)
	posix.pthread_attr_setstacksize(&attributes, STACK_SIZE)
	posix.pthread_attr_setdetachstate(&attributes, .CREATE_DETACHED)
	thread_: posix.pthread_t
	if err := posix.pthread_create(&thread_, &attributes, run_program, nil); err != nil {
		fmt.eprintfln("ios-test-host: no thread: %s", posix.strerror(err))
		os.exit(NOT_RUN)
	}
}

// What the main thread of a process has, where the program's `main` would run.
@(private = "file")
STACK_SIZE :: 8 * 1024 * 1024

// The thread's body: loads the program, calls its `main` and ends the process.
@(private = "file")
run_program :: proc "c" (_argument: rawptr) -> rawptr {
	context = runtime.default_context()
	bundle := NS.Bundle.mainBundle()
	directory, library := os.args[1], os.args[2]
	if directory[0] != '/' {
		directory = fmt.aprintf("%s/%s", bundle->bundlePath()->odinString(), directory)
	}
	if library[0] != '/' {
		library = fmt.aprintf("%s/%s", bundle->privateFrameworksPath()->odinString(), library)
	}
	change_directory(directory)
	handle := posix.dlopen(fmt.caprint(library), {.NOW})
	if handle == nil {
		fmt.eprintfln("ios-test-host: %s", posix.dlerror())
		os.exit(NOT_RUN)
	}
	program_main := C_Main(posix.dlsym(handle, "main"))
	if program_main == nil {
		fmt.eprintfln("ios-test-host: %s", posix.dlerror())
		os.exit(NOT_RUN)
	}
	argv := c_strings(os.args[2:])
	status := program_main(i32(len(argv)), raw_data(argv))
	os.exit(int(status))
}
