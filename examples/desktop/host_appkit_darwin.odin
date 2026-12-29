package mln_examples_desktop

// The window and its event loop on macOS, through AppKit, with the classes
// that AppKit calls back implemented in Odin, and what the controls ask of the
// system: the clipboard, a link to open.
//
// Everything here runs on the main thread, except the procs of
// `Event_Loop_Proxy`.
//
// It has no composed text (IME) and no exclusive fullscreen, and the event loop
// only waits for events.

import "base:intrinsics"
import "base:runtime"
import "core:c"
import "core:math"
import "core:strings"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import Foundation "core:sys/darwin/Foundation"
import objc "core:sys/darwin/ObjectiveC"
import "core:unicode/utf16"
import NS "vendor:darwin/AppKit"
import "vendor:darwin/CoreVideo"

import "mln:support"
import "mln:sys/darwin"
import raw_window_handle "mln:third_party/raw_window_handle"

@(private = "file")
LOG_TARGET_EVENT :: "winit::platform_impl::macos::event"
@(private = "file")
LOG_TARGET_EGUI :: "egui_winit"
@(private = "file")
LOG_TARGET_CLIPBOARD :: "egui_winit::clipboard"

// `text` as an NSString, autoreleased.
@(private = "file", require_results)
ns_string :: proc(text: string) -> ^NS.String {
	s := NS.String.alloc()->initWithBytes(raw_data(text), NS.UInteger(len(text)), Foundation.UTF8StringEncoding)
	s->autorelease()
	return s
}

// ---- the event loop

// The application's event loop. Made and used on the main thread.
//
// Free it with `event_loop_destroy`.
@(private)
Event_Loop :: struct {
	app:           ^NS.Application, // Borrowed: valid for the process.
	// The application's delegate, which it holds weakly.
	delegate:      ^Application_Delegate, // Strong (+1).
	// What the proxies send, and `event_loop_run_app` hands the app.
	sender:        support.Sender(User_Event), // Owned.
	receiver:      support.Receiver(User_Event), // Owned.
	window_target: Active_Event_Loop,
}

// Readies the application: its delegate, `application_send_event` and the
// observer of its run loop. Fails off the main thread. The error
// text lives in temp memory.
@(private, require_results)
event_loop_make :: proc() -> (event_loop: Event_Loop, err: Maybe(string)) {
	if darwin.pthread_main_np() == 0 {
		return {}, "on macOS, `EventLoop` must be created on the main thread!"
	}
	app := NS.Application.sharedApplication()
	delegate := application_delegate_create()
	{
		support.autorelease_scope()
		app->setDelegate((^NS.ApplicationDelegate)(delegate))
	}
	override_send_event(app)

	// The last of the loop's observers, so `application_delegate_cleared` comes
	// after what the others do.
	info := CF.RunLoopObserverContext {
		info = delegate,
	}
	observer := CF.RunLoopObserverCreate(
		nil,
		transmute(CF.OptionFlags)CF.RunLoopActivity{.BeforeWaiting, .Exit},
		true,
		max(CF.Index),
		control_flow_end_handler,
		&info,
	)
	CF.RunLoopAddObserver(CF.RunLoopGetMain(), observer, CF.kRunLoopCommonModes)
	application_delegate_state(delegate).observer = observer

	sender, receiver := support.channel_make(User_Event, user_event_destroy, support.process_allocator())
	event_loop = {
		app = app,
		delegate = delegate,
		sender = sender,
		receiver = receiver,
		window_target = {delegate = delegate},
	}
	return event_loop, nil
}

// Lets go of the delegate and closes the channel, after which a proxy's events
// go nowhere.
@(private)
event_loop_destroy :: proc(self: ^Event_Loop) {
	if self.app != nil {
		support.autorelease_scope()
		self.app->setDelegate(nil)
	}
	if self.delegate != nil {
		self.delegate->release()
	}
	support.sender_destroy(&self.sender)
	support.receiver_destroy(&self.receiver)
	self^ = {}
}

// A handle that sends the event loop events from any thread. Free it with
// `event_loop_proxy_destroy`.
@(private, require_results)
event_loop_create_proxy :: proc(self: ^Event_Loop) -> Event_Loop_Proxy {
	return event_loop_proxy_make(support.sender_clone(self.sender))
}

// Runs the application over `app`, which it borrows, until
// `active_event_loop_exit`. The error text lives in temp memory.
@(private)
event_loop_run_app :: proc(self: ^Event_Loop, app: ^Host) -> Maybe(string) {
	state := application_delegate_state(self.delegate)
	state.event_handler = app
	state.receiver = self.receiver
	defer {
		state.event_handler = nil
		state.receiver = {}
	}
	support.autorelease_scope()
	if state.is_launched {
		state.is_running = true
		application_delegate_dispatch_init_events(self.delegate)
	}
	self.app->run()
	state.is_running = false
	return nil
}

// What the app's handler reaches the running event loop through.
@(private)
Active_Event_Loop :: struct {
	delegate: ^Application_Delegate, // Borrowed: valid while the event loop is.
}

// Opens a window. A strong reference from `support.process_allocator()`;
// release it with `support.arc_release`, which closes the window. The error
// text lives in temp memory.
@(private, require_results)
active_event_loop_create_window :: proc(
	self: ^Active_Event_Loop,
	attributes: Window_Attributes,
) -> (
	window: ^Window,
	err: Maybe(string),
) {
	support.autorelease_scope()
	delegate := window_delegate_create(self.delegate, attributes) or_return
	ns_window := window_delegate_state(delegate).window
	ns_window->retain()
	window = support.arc_create(
		Window{window = ns_window, delegate = delegate},
		window_destroy,
		support.process_allocator(),
	)
	return window, nil
}

// Ends `event_loop_run_app` once the event at hand is handled.
@(private)
active_event_loop_exit :: proc(self: ^Active_Event_Loop) {
	application_delegate_state(self.delegate).exit = true
}

// Sends events to the event loop from any thread. Crosses threads.
//
// Free it with `event_loop_proxy_destroy`.
@(private)
Event_Loop_Proxy :: struct {
	sender: support.Sender(User_Event), // Owned.
	// In the main run loop, which it wakes up.
	source: CF.RunLoopSourceRef, // Strong (+1).
}

// Takes ownership of `sender`.
@(private = "file", require_results)
event_loop_proxy_make :: proc(sender: support.Sender(User_Event)) -> Event_Loop_Proxy {
	// A source in the main run loop lets any thread wake the loop up, whose
	// observer then takes the events.
	run_loop := CF.RunLoopGetMain()
	info := CF.RunLoopSourceContext {
		perform = event_loop_proxy_handler,
	}
	source := CF.RunLoopSourceCreate(nil, max(CF.Index) - 1, &info)
	CF.RunLoopAddSource(run_loop, source, CF.kRunLoopCommonModes)
	CF.RunLoopWakeUp(run_loop)
	return {sender = sender, source = source}
}

// The source's callback, which only wakes the run loop up.
@(private = "file")
event_loop_proxy_handler :: proc "c" (_info: rawptr) {}

@(private, require_results)
event_loop_proxy_clone :: proc(self: ^Event_Loop_Proxy) -> Event_Loop_Proxy {
	return event_loop_proxy_make(support.sender_clone(self.sender))
}

@(private)
event_loop_proxy_destroy :: proc(self: ^Event_Loop_Proxy) {
	if self.source != nil {
		CF.Release(self.source)
	}
	support.sender_destroy(&self.sender)
	self^ = {}
}

// Hands `event` to the app on the main thread, after the events sent before
// it. False once the event loop is gone. Takes ownership of `event` on every
// path.
@(private)
event_loop_proxy_send_event :: proc(self: ^Event_Loop_Proxy, event: User_Event) -> (ok: bool) {
	if !support.sender_send(self.sender, event) {
		return false
	}
	// Let the main thread know there's a new event.
	CF.RunLoopSourceSignal(self.source)
	CF.RunLoopWakeUp(CF.RunLoopGetMain())
	return true
}

// Stops `-[NSApplication run]`, which looks for the stop only after an event,
// so this posts one.
@(private = "file")
stop_app_immediately :: proc(app: ^NS.Application) {
	support.autorelease_scope()
	app->stop(nil)
	// https://stackoverflow.com/a/48064752
	event := NS.Event.otherEventWithType(
		.ApplicationDefined,
		{0, 0},
		{},
		0,
		0,
		nil,
		i16(NS.EventSubtype.WindowExposed),
		0,
		0,
	)
	app->postEvent(event, true)
}

// Closes the application's windows.
@(private = "file")
notify_windows_of_exit :: proc(app: ^NS.Application) {
	windows := app->windows()
	for i in 0 ..< windows->count() {
		(^NS.Window)(windows->objectAtIndex(i))->close()
	}
}

// Runs `task` on the main run loop, after what it does now. Only in its default
// mode, so what is queued while the window is resized or a modal runs waits
// until that ends. Takes ownership of `task`.
@(private = "file")
run_loop_queue_closure :: proc(task: support.Job) {
	block := intrinsics.objc_block(task, proc "c" (task: support.Job) {
		context = support.thread_context(support.process_allocator())
		support.autorelease_scope()
		task := task
		support.job_run(&task)
	})
	CF.RunLoopPerformBlock(CF.RunLoopGetMain(), CF.TypeRef(CF.kRunLoopDefaultMode), block)
}

// The main run loop's observer, which calls it before the loop waits.
@(private = "file")
control_flow_end_handler :: proc "c" (_observer: CF.RunLoopObserverRef, activity: CF.RunLoopActivity, info: rawptr) {
	context = support.thread_context(support.process_allocator())
	if .BeforeWaiting in activity {
		support.autorelease_scope()
		application_delegate_cleared((^Application_Delegate)(info))
	}
}

// ---- the application

// NSApplication's own `sendEvent:`, once `override_send_event` replaced it.
// Used only on the main thread.
@(private = "file")
original_send_event: Send_Event

@(private = "file")
Send_Event :: #type proc "c" (app: ^NS.Application, sel: NS.SEL, event: ^NS.Event)

// `sendEvent:` of the application. Holding Cmd and another key never sends the
// window a `keyUp` for that key, unless this does
// (https://stackoverflow.com/a/15294196).
@(private = "file")
application_send_event :: proc "c" (app: ^NS.Application, sel: NS.SEL, event: ^NS.Event) {
	context = support.thread_context(support.process_allocator())
	if event->type() == .KeyUp && .Command in event->modifierFlags() {
		if key_window := app->keyWindow(); key_window != nil {
			key_window->sendEvent(event)
		}
		return
	}
	original := original_send_event
	if original != nil {
		original(app, sel, event)
	}
}

// Puts `application_send_event` in place of the application's `sendEvent:`,
// once.
@(private = "file")
override_send_event :: proc(app: ^NS.Application) {
	method := objc.class_getInstanceMethod(objc.object_getClass(app), intrinsics.objc_find_selector("sendEvent:"))
	overridden := objc.IMP(application_send_event)
	if objc.method_getImplementation(method) == overridden {
		return
	}
	original_send_event = Send_Event(objc.method_setImplementation(method, overridden))
}

// ---- the application's delegate

// The event loop's state, in its application delegate.
@(private = "file")
App_State :: struct {
	// What the events go to. Borrowed: valid while `event_loop_run_app` runs,
	// and nil outside it.
	event_handler: ^Host,
	// The handler is handling an event, so another waits for the run loop:
	// AppKit calls back out of some of the calls the handler makes.
	in_use:        bool,
	receiver:      support.Receiver(User_Event), // Borrowed: valid while `event_loop_run_app` runs.
	// Calls `control_flow_end_handler`.
	observer:      CF.RunLoopObserverRef, // Strong (+1).
	is_launched:   bool,
	is_running:    bool,
	exit:          bool,
}

// The application's delegate, whose instance variables are the `App_State`.
@(private = "file", objc_class = "MlnDesktopApplicationDelegate", objc_superclass = NS.Object, objc_implement, objc_ivar = App_State, objc_context_provider = application_delegate_context_provider)
Application_Delegate :: struct {
	using _: NS.Object,
	using _: NS.ApplicationDelegate,
}

@(private = "file")
application_delegate_context_provider :: proc "c" (self: ^Application_Delegate) -> runtime.Context {
	return support.thread_context(support.process_allocator())
}


// Shows the app in the Dock with a menu, activates it, and tells the handler that
// the event loop runs.
@(private = "file", objc_type = Application_Delegate, objc_name = "applicationDidFinishLaunching", objc_selector = "applicationDidFinishLaunching:", objc_implement)
application_delegate_application_did_finish_launching :: proc(
	self: ^Application_Delegate,
	notification: ^NS.Notification,
) {
	state := application_delegate_state(self)
	state.is_launched = true

	app := NS.Application.sharedApplication()
	// Before the app has launched, setting the activation policy leaves its menu
	// bar unresponsive. A bundle's manifest says how the app activates.
	if NS.RunningApplication.currentApplication()->bundleIdentifier() == nil {
		app->setActivationPolicy(.Regular)
	}
	window_activation_hack(app)
	app->activateIgnoringOtherApps(true)
	menu_initialize(app)

	state.is_running = true
	application_delegate_dispatch_init_events(self)
}

// The menu's Quit: closes the windows before the process ends.
@(private = "file", objc_type = Application_Delegate, objc_name = "applicationWillTerminate", objc_selector = "applicationWillTerminate:", objc_implement)
application_delegate_application_will_terminate :: proc(self: ^Application_Delegate, notification: ^NS.Notification) {
	notify_windows_of_exit(NS.Application.sharedApplication())
	application_delegate_state(self).is_running = false
}

// Releases what the instance variables hold.
@(private = "file", objc_type = Application_Delegate, objc_name = "dealloc", objc_selector = "dealloc", objc_implement)
application_delegate_dealloc :: proc(self: ^Application_Delegate) {
	state := application_delegate_state(self)
	if state.observer != nil {
		CF.RunLoopObserverInvalidate(state.observer)
		CF.Release(state.observer)
	}
	state^ = {}
	intrinsics.objc_super(self)->dealloc()
}

// A delegate, strong (+1): the caller releases it.
@(private = "file", require_results)
application_delegate_create :: proc() -> ^Application_Delegate {
	self := Application_Delegate.alloc()
	application_delegate_state(self)^ = {}
	return self->init()
}

// Borrowed: valid while `self` is.
@(private = "file", require_results)
application_delegate_state :: proc(self: ^Application_Delegate) -> ^App_State {
	return intrinsics.objc_ivar_get(self)
}

// Hands the handler `event`, now or, while it handles another, from the run
// loop. Takes ownership of `event`.
@(private = "file")
application_delegate_maybe_queue_window_event :: proc(self: ^Application_Delegate, event: Window_Event) {
	if !application_delegate_state(self).in_use {
		application_delegate_handle_window_event(self, event)
		return
	}
	Queued :: struct {
		delegate: ^Application_Delegate, // Strong (+1).
		event:    Window_Event, // Owned.
	}
	self->retain()
	run_loop_queue_closure(support.job_make(Queued{delegate = self, event = event}, proc(captured: ^Queued) {
				event := captured.event
				captured.event = {}
				application_delegate_handle_window_event(captured.delegate, event)
			}, proc(captured: ^Queued) {
				captured.delegate->release()
				window_event_destroy(&captured.event)
			}, support.process_allocator()))
}

// Hands the handler `event`, or drops it when there is no handler. Takes
// ownership of `event`.
@(private = "file")
application_delegate_handle_window_event :: proc(self: ^Application_Delegate, event: Window_Event) {
	event := event
	state := application_delegate_state(self)
	if state.event_handler == nil {
		window_event_destroy(&event)
		return
	}
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	state.in_use = true
	defer state.in_use = false
	host_window_event(state.event_handler, event)
}

@(private = "file")
application_delegate_dispatch_init_events :: proc(self: ^Application_Delegate) {
	state := application_delegate_state(self)
	if state.event_handler == nil {
		return
	}
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	state.in_use = true
	defer state.in_use = false
	window_target := Active_Event_Loop {
		delegate = self,
	}
	host_resumed(state.event_handler, &window_target)
}

// The run loop is about to wait: hands the handler the events that the proxies
// sent, then stops the application if it is to exit.
@(private = "file")
application_delegate_cleared :: proc(self: ^Application_Delegate) {
	state := application_delegate_state(self)
	// The loop runs in the handler too, when AppKit runs it there
	// (https://github.com/rust-windowing/winit/issues/1779).
	if state.in_use || state.event_handler == nil || !state.is_running {
		return
	}
	window_target := Active_Event_Loop {
		delegate = self,
	}
	state.in_use = true
	for {
		event, received, _ := support.receiver_try_recv(state.receiver)
		if !received {
			break
		}
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		host_user_event(state.event_handler, &window_target, event)
	}
	state.in_use = false

	if state.exit {
		app := NS.Application.sharedApplication()
		stop_app_immediately(app)
		notify_windows_of_exit(app)
	}
}

// Makes the windows that were ordered in before the application could activate
// key again.
@(private = "file")
window_activation_hack :: proc(app: ^NS.Application) {
	windows := app->windows()
	for i in 0 ..< windows->count() {
		window := (^NS.Window)(windows->objectAtIndex(i))
		if window->isVisible() {
			window->makeKeyAndOrderFront(nil)
		}
	}
}

// The application's menu: About, Services, Hide, Hide Others, Show All and
// Quit.
@(private = "file")
menu_initialize :: proc(app: ^NS.Application) {
	support.autorelease_scope()
	menu_item :: proc(
		title: ^NS.String,
		action: NS.SEL,
		key: ^NS.String,
		masks: NS.EventModifierFlags = {.Command},
	) -> ^NS.MenuItem {
		item := NS.MenuItem.alloc()->initWithTitle(title, action, key)
		item->setKeyEquivalentModifierMask(masks)
		item->autorelease()
		return item
	}

	menubar := NS.Menu.alloc()->init()
	defer menubar->release()
	app_menu_item := NS.MenuItem.alloc()->init()
	defer app_menu_item->release()
	menubar->addItem(app_menu_item)

	app_menu := NS.Menu.alloc()->init()
	defer app_menu->release()
	process_name := Foundation.ProcessInfo.processInfo()->processName()

	about_item := menu_item(
		NS.AT("About ")->stringByAppendingString(process_name),
		intrinsics.objc_find_selector("orderFrontStandardAboutPanel:"),
		NS.AT(""),
	)

	services_menu := NS.Menu.alloc()->init()
	defer services_menu->release()
	services_item := menu_item(NS.AT("Services"), nil, NS.AT(""))
	services_item->setSubmenu(services_menu)

	hide_item := menu_item(
		NS.AT("Hide ")->stringByAppendingString(process_name),
		intrinsics.objc_find_selector("hide:"),
		NS.AT("h"),
	)
	hide_others_item := menu_item(
		NS.AT("Hide Others"),
		intrinsics.objc_find_selector("hideOtherApplications:"),
		NS.AT("h"),
		{.Option, .Command},
	)
	show_all_item := menu_item(NS.AT("Show All"), intrinsics.objc_find_selector("unhideAllApplications:"), NS.AT(""))
	quit_item := menu_item(
		NS.AT("Quit ")->stringByAppendingString(process_name),
		intrinsics.objc_find_selector("terminate:"),
		NS.AT("q"),
	)

	app_menu->addItem(about_item)
	app_menu->addItem(NS.MenuItem.separatorItem())
	app_menu->addItem(services_item)
	app_menu->addItem(hide_item)
	app_menu->addItem(hide_others_item)
	app_menu->addItem(show_all_item)
	app_menu->addItem(NS.MenuItem.separatorItem())
	app_menu->addItem(quit_item)
	app_menu_item->setSubmenu(app_menu)

	app->setServicesMenu(services_menu)
	app->setMainMenu(menubar)
}

// ---- the window

@(private = "file", objc_class = "MlnDesktopWindow", objc_superclass = NS.Window, objc_implement, objc_context_provider = map_window_context_provider)
Map_Window :: struct {
	using _: NS.Window,
}

@(private = "file")
map_window_context_provider :: proc "c" (self: ^Map_Window) -> runtime.Context {
	return support.thread_context(support.process_allocator())
}

@(private = "file", objc_type = Map_Window, objc_name = "canBecomeMainWindow", objc_selector = "canBecomeMainWindow", objc_implement)
map_window_can_become_main_window :: proc(self: ^Map_Window) -> bool {
	return true
}

@(private = "file", objc_type = Map_Window, objc_name = "canBecomeKeyWindow", objc_selector = "canBecomeKeyWindow", objc_implement)
map_window_can_become_key_window :: proc(self: ^Map_Window) -> bool {
	return true
}

// An open window. Always behind an Arc; the last release, on the main thread,
// closes it.
@(private)
Window :: struct {
	using arc: support.Arc,
	window:    ^Map_Window, // Strong (+1).
	// The window's delegate, which it holds weakly.
	delegate:  ^Window_Delegate, // Strong (+1).
}

// Closes the window and releases it and its delegate.
@(private)
window_destroy :: proc(self: ^Window) {
	if self.window != nil {
		support.autorelease_scope()
		self.window->close()
	}
	if self.window != nil {
		self.window->release()
	}
	if self.delegate != nil {
		self.delegate->release()
	}
}

// The window's NSView. Fails off the main thread.
@(private, require_results)
window_window_handle :: proc(
	self: ^Window,
) -> (
	handle: raw_window_handle.Raw_Window_Handle,
	err: raw_window_handle.Handle_Error,
) {
	if darwin.pthread_main_np() == 0 {
		return {}, .Unavailable
	}
	view := window_delegate_view(self.delegate)
	return raw_window_handle.App_Kit_Window_Handle{ns_view = view}, .None
}

// Physical pixels per logical pixel.
@(private, require_results)
window_scale_factor :: proc(self: ^Window) -> f64 {
	return self.window->backingScaleFactor()
}

// The content's size.
@(private, require_results)
window_inner_size :: proc(self: ^Window) -> Physical_Size {
	content_rect := self.window->contentRectForFrameRect(self.window->frame())
	return logical_size_to_physical({content_rect.size.width, content_rect.size.height}, window_scale_factor(self))
}

// Resizes the content. AppKit reports the new size as an event, so it is never
// ok.
@(private)
window_request_inner_size :: proc(self: ^Window, size: Logical_Size(f64)) -> (applied: Physical_Size, ok: bool) {
	self.window->setContentSize({size.width, size.height})
	return {}, false
}

@(private)
window_set_title :: proc(self: ^Window, title: string) {
	support.autorelease_scope()
	self.window->setTitle(ns_string(title))
}

// Whether the window is the key window.
@(private, require_results)
window_has_focus :: proc(self: ^Window) -> bool {
	return self.window->isKeyWindow()
}

// The cursor over the window's content.
@(private)
window_set_cursor :: proc(self: ^Window, icon: Cursor_Icon) {
	support.autorelease_scope()
	view := window_delegate_view(self.delegate)
	state := map_view_state(view)
	cursor := system_cursor(icon)
	if state.cursor->isEqual(cursor) {
		return
	}
	cursor->retain()
	state.cursor->release()
	state.cursor = cursor
	self.window->invalidateCursorRectsForView(view)
}

// Borrowed: valid for the process.
@(private = "file", require_results)
system_cursor :: proc(icon: Cursor_Icon) -> ^NS.Cursor {
	switch icon {
	case .Default:
		return NS.Cursor.arrowCursor()
	case .Pointing_Hand:
		return NS.Cursor.pointingHandCursor()
	case .Text:
		return NS.Cursor.IBeamCursor()
	}
	return nil
}

foreign import core_video "system:CoreVideo.framework"

// What `vendor:darwin/CoreVideo` lacks of CVDisplayLink.
@(private = "file")
foreign core_video {
	CVDisplayLinkCreateWithCGDisplay :: proc(displayID: CG.DirectDisplayID, displayLinkOut: ^CoreVideo.DisplayLinkRef) -> CoreVideo.Return ---
	CVDisplayLinkGetNominalOutputVideoRefreshPeriod :: proc(displayLink: CoreVideo.DisplayLinkRef) -> CV_Time ---
}

@(private = "file")
CV_Time :: struct {
	timeValue: i64,
	timeScale: i32,
	flags:     bit_set[CV_Time_Flag;i32],
}

@(private = "file")
CV_Time_Flag :: enum i32 {
	Is_Indefinite = 0,
}

// The refresh rate of the display that the window is on, in thousandths of a
// hertz, if the system tells it.
@(private, require_results)
window_refresh_rate_millihertz :: proc(self: ^Window) -> (rate: u32, ok: bool) {
	support.autorelease_scope()
	screen := self.window->screen()
	if screen == nil {
		return 0, false
	}
	screen_number := (^Foundation.Number)(screen->deviceDescription()->objectForKey(NS.AT("NSScreenNumber")))
	display_id := CG.DirectDisplayID(screen_number->unsignedIntValue())

	current_display_mode := CG.DisplayCopyDisplayMode(display_id)
	defer CG.DisplayModeRelease(current_display_mode)
	refresh_rate := CG.DisplayModeGetRefreshRate(current_display_mode)
	if refresh_rate > 0 {
		return support.saturating_cast(u32, math.round(refresh_rate * 1000)), true
	}

	display_link: CoreVideo.DisplayLinkRef
	if CVDisplayLinkCreateWithCGDisplay(display_id, &display_link) != darwin.kCVReturnSuccess {
		return 0, false
	}
	time := CVDisplayLinkGetNominalOutputVideoRefreshPeriod(display_link)
	CoreVideo.DisplayLinkRelease(display_link)

	// This value is indefinite if an invalid display link was specified
	if .Is_Indefinite in time.flags || time.timeValue == 0 {
		return 0, false
	}
	return u32(i64(time.timeScale) / time.timeValue * 1000), true
}

// ---- the window's delegate

// The state of a window, in its delegate.
@(private = "file")
Window_State :: struct {
	app_delegate:             ^Application_Delegate, // Strong (+1).
	window:                   ^Map_Window, // Strong (+1).
	// Keeps a repeated change of the scale factor from being reported.
	previous_scale_factor:    f64,
	resizable:                bool,
	// The window was zoomed when it entered fullscreen.
	maximized:                bool,
	// The window opens fullscreen and hasn't got there yet:
	// `window_delegate_window_did_fail_to_enter_full_screen` tries again.
	initial_fullscreen:       bool,
	fullscreen:               bool,
	// Set between a "will" and a "did" of entering or leaving fullscreen.
	in_fullscreen_transition: bool,
	// The style to restore when the window leaves fullscreen.
	saved_style:              Maybe(NS.WindowStyleMask),
	// The frame before the window was zoomed.
	standard_frame:           Maybe(NS.Rect),
}

// The style that a window needs to zoom or to enter fullscreen.
@(private = "file")
ZOOMABLE_STYLE :: NS.WindowStyleMask{.Titled, .Resizable}

@(private = "file")
DEFAULT_STANDARD_FRAME :: NS.Rect{{50, 50}, {800, 600}}

@(private = "file", objc_class = "MlnDesktopWindowDelegate", objc_superclass = NS.Object, objc_implement, objc_ivar = Window_State, objc_context_provider = window_delegate_context_provider)
Window_Delegate :: struct {
	using _: NS.Object,
	using _: NS.WindowDelegate,
}

@(private = "file")
window_delegate_context_provider :: proc "c" (self: ^Window_Delegate) -> runtime.Context {
	return support.thread_context(support.process_allocator())
}

// Reports the request; the window closes once the app has let go of it.
@(private = "file", objc_type = Window_Delegate, objc_name = "windowShouldClose", objc_selector = "windowShouldClose:", objc_implement)
window_delegate_window_should_close :: proc(self: ^Window_Delegate, sender: ^NS.Window) -> bool {
	window_delegate_queue_event(self, Window_Event_Close_Requested{})
	return false
}

@(private = "file", objc_type = Window_Delegate, objc_name = "windowWillClose", objc_selector = "windowWillClose:", objc_implement)
window_delegate_window_will_close :: proc(self: ^Window_Delegate, notification: ^NS.Notification) {
	// The window's delegate must not be called once it has closed.
	support.autorelease_scope()
	window_delegate_state(self).window->setDelegate(nil)
}

// Reports a new scale factor, from the run loop.
@(private = "file", objc_type = Window_Delegate, objc_name = "windowDidChangeBackingProperties", objc_selector = "windowDidChangeBackingProperties:", objc_implement)
window_delegate_window_did_change_backing_properties :: proc(self: ^Window_Delegate, notification: ^NS.Notification) {
	state := window_delegate_state(self)
	scale_factor := state.window->backingScaleFactor()
	if scale_factor == state.previous_scale_factor {
		return
	}
	state.previous_scale_factor = scale_factor
	window_delegate_queue_scale_factor_changed(self, scale_factor)
}

@(private = "file", objc_type = Window_Delegate, objc_name = "windowDidBecomeKey", objc_selector = "windowDidBecomeKey:", objc_implement)
window_delegate_window_did_become_key :: proc(self: ^Window_Delegate, notification: ^NS.Notification) {
	window_delegate_queue_event(self, Window_Event_Focused(true))
}

// Resets the modifiers first: the view isn't told of a key that goes up while
// the window isn't key.
@(private = "file", objc_type = Window_Delegate, objc_name = "windowDidResignKey", objc_selector = "windowDidResignKey:", objc_implement)
window_delegate_window_did_resign_key :: proc(self: ^Window_Delegate, notification: ^NS.Notification) {
	map_view_reset_modifiers(window_delegate_view(self))
	window_delegate_queue_event(self, Window_Event_Focused(false))
}

@(private = "file", objc_type = Window_Delegate, objc_name = "windowWillEnterFullScreen", objc_selector = "windowWillEnterFullScreen:", objc_implement)
window_delegate_window_will_enter_full_screen :: proc(self: ^Window_Delegate, notification: ^NS.Notification) {
	state := window_delegate_state(self)
	state.maximized = window_delegate_is_zoomed(self)
	// The window's own fullscreen button doesn't go through
	// `window_delegate_enter_fullscreen`, which sets it too.
	state.fullscreen = true
	state.in_fullscreen_transition = true
}

@(private = "file", objc_type = Window_Delegate, objc_name = "windowWillExitFullScreen", objc_selector = "windowWillExitFullScreen:", objc_implement)
window_delegate_window_will_exit_full_screen :: proc(self: ^Window_Delegate, notification: ^NS.Notification) {
	window_delegate_state(self).in_fullscreen_transition = true
}

@(private = "file", objc_type = Window_Delegate, objc_name = "windowDidEnterFullScreen", objc_selector = "windowDidEnterFullScreen:", objc_implement)
window_delegate_window_did_enter_full_screen :: proc(self: ^Window_Delegate, notification: ^NS.Notification) {
	state := window_delegate_state(self)
	state.initial_fullscreen = false
	state.in_fullscreen_transition = false
}

@(private = "file", objc_type = Window_Delegate, objc_name = "windowDidExitFullScreen", objc_selector = "windowDidExitFullScreen:", objc_implement)
window_delegate_window_did_exit_full_screen :: proc(self: ^Window_Delegate, notification: ^NS.Notification) {
	window_delegate_restore_state_from_fullscreen(self)
	window_delegate_state(self).in_fullscreen_transition = false
}

// Entering fails while macOS animates another change of spaces, as when the app
// starts from a fullscreen terminal: a window that opens fullscreen tries again
// half a second later.
@(private = "file", objc_type = Window_Delegate, objc_name = "windowDidFailToEnterFullScreen", objc_selector = "windowDidFailToEnterFullScreen:", objc_implement)
window_delegate_window_did_fail_to_enter_full_screen :: proc(self: ^Window_Delegate, window: ^NS.Window) {
	state := window_delegate_state(self)
	state.in_fullscreen_transition = false
	if state.initial_fullscreen {
		state.window->performSelector_withObject_afterDelay(
			intrinsics.objc_find_selector("toggleFullScreen:"),
			nil,
			0.5,
		)
	} else {
		window_delegate_restore_state_from_fullscreen(self)
	}
}

// Releases what the instance variables hold.
@(private = "file", objc_type = Window_Delegate, objc_name = "dealloc", objc_selector = "dealloc", objc_implement)
window_delegate_dealloc :: proc(self: ^Window_Delegate) {
	state := window_delegate_state(self)
	if state.app_delegate != nil {
		state.app_delegate->release()
	}
	if state.window != nil {
		state.window->release()
	}
	state^ = {}
	intrinsics.objc_super(self)->dealloc()
}

// Makes a window, strong (+1), with its view in it; nil if AppKit makes none.
@(private = "file", require_results)
new_window :: proc(app_delegate: ^Application_Delegate, attributes: Window_Attributes) -> ^Map_Window {
	support.autorelease_scope()
	frame := NS.Rect{{0, 0}, {attributes.inner_size.width, attributes.inner_size.height}}
	if attributes.fullscreen {
		if screen := NS.Screen.mainScreen(); screen != nil {
			frame = screen->frame()
		}
	}
	masks := NS.WindowStyleMask{.Closable, .Miniaturizable, .Resizable, .Titled}
	if !attributes.resizable {
		masks -= {.Resizable}
	}
	window := Map_Window.alloc()->initWithContentRect(frame, masks, .Buffered, false)
	if window == nil {
		return nil
	}
	// `close` would release the window once more than what holds it does.
	window->setReleasedWhenClosed(false)

	window->setTitle(ns_string(attributes.title))
	window->setAcceptsMouseMovedEvents(true)
	window->center()

	view := map_view_create(app_delegate, window)
	defer view->release()
	// AppKit makes the view layer-backed as it enters the window, which this
	// does before.
	view->setWantsLayer(true)
	window->setContentView(view)
	window->setInitialFirstResponder(view)
	return window
}

// Opens a window. The delegate is strong (+1): the caller releases it. The
// error text lives in temp memory.
@(private = "file", require_results)
window_delegate_create :: proc(
	app_delegate: ^Application_Delegate,
	attributes: Window_Attributes,
) -> (
	delegate: ^Window_Delegate,
	err: Maybe(string),
) {
	window := new_window(app_delegate, attributes)
	if window == nil {
		return nil, "couldn't create `NSWindow`"
	}
	scale_factor := window->backingScaleFactor()

	delegate = Window_Delegate.alloc()
	app_delegate->retain()
	window_delegate_state(delegate)^ = {
		app_delegate          = app_delegate,
		window                = window,
		previous_scale_factor = scale_factor,
		resizable             = attributes.resizable,
		initial_fullscreen    = attributes.fullscreen,
	}
	delegate = delegate->init()

	if scale_factor != 1 {
		window_delegate_queue_scale_factor_changed(delegate, scale_factor)
	}
	window->setDelegate((^NS.WindowDelegate)(delegate))

	// Right after the delegate, so as not to obscure the real focus events of
	// the start.
	window_delegate_queue_event(delegate, Window_Event_Focused(false))

	if attributes.fullscreen {
		window_delegate_enter_fullscreen(delegate)
	}
	// After it is fullscreen, or it briefly shows at its normal size. See
	// `window_activation_hack` too.
	window->makeKeyAndOrderFront(nil)
	return delegate, nil
}

// Borrowed: valid while `self` is.
@(private = "file", require_results)
window_delegate_state :: proc(self: ^Window_Delegate) -> ^Window_State {
	return intrinsics.objc_ivar_get(self)
}

// The window's content view. Borrowed: valid while the window is.
@(private = "file", require_results)
window_delegate_view :: proc(self: ^Window_Delegate) -> ^Map_View {
	return (^Map_View)(window_delegate_state(self).window->contentView())
}

// Takes ownership of `event`.
@(private = "file")
window_delegate_queue_event :: proc(self: ^Window_Delegate, event: Window_Event) {
	application_delegate_maybe_queue_window_event(window_delegate_state(self).app_delegate, event)
}

// Reports the scale factor, then the content's size in the new physical pixels.
@(private = "file")
window_delegate_handle_scale_factor_changed :: proc(self: ^Window_Delegate, scale_factor: f64) {
	state := window_delegate_state(self)
	content_size := state.window->contentRectForFrameRect(state.window->frame()).size
	physical_size := logical_size_to_physical({content_size.width, content_size.height}, scale_factor)
	application_delegate_handle_window_event(
		state.app_delegate,
		Window_Event_Scale_Factor_Changed{scale_factor = scale_factor},
	)
	application_delegate_handle_window_event(state.app_delegate, Window_Event_Resized(physical_size))
}

// Runs `window_delegate_handle_scale_factor_changed` from the run loop.
@(private = "file")
window_delegate_queue_scale_factor_changed :: proc(self: ^Window_Delegate, scale_factor: f64) {
	Queued :: struct {
		delegate:     ^Window_Delegate, // Strong (+1).
		scale_factor: f64,
	}
	self->retain()
	run_loop_queue_closure(
		support.job_make(Queued{delegate = self, scale_factor = scale_factor}, proc(captured: ^Queued) {
				window_delegate_handle_scale_factor_changed(captured.delegate, captured.scale_factor)
			}, proc(captured: ^Queued) {
				captured.delegate->release()
			}, support.process_allocator()),
	)
}

// Makes the view the first responder again, which a change of the style undoes.
@(private = "file")
window_delegate_set_style_mask :: proc(self: ^Window_Delegate, mask: NS.WindowStyleMask) {
	window := window_delegate_state(self).window
	window->setStyleMask(mask)
	window->makeFirstResponder(window_delegate_view(self))
}

@(private = "file", require_results)
window_delegate_is_zoomed :: proc(self: ^Window_Delegate) -> bool {
	// `isZoomed` doesn't work for a window without a title bar or one that can't
	// be resized, so the window has both meanwhile.
	window := window_delegate_state(self).window
	curr_mask := window->styleMask()
	needs_temp_mask := !(ZOOMABLE_STYLE <= curr_mask)
	if needs_temp_mask {
		window_delegate_set_style_mask(self, ZOOMABLE_STYLE)
	}
	is_zoomed := window->isZoomed()
	if needs_temp_mask {
		window_delegate_set_style_mask(self, curr_mask)
	}
	return bool(is_zoomed)
}

@(private = "file")
window_delegate_set_maximized :: proc(self: ^Window_Delegate, maximized: bool) {
	state := window_delegate_state(self)
	is_zoomed := window_delegate_is_zoomed(self)
	if is_zoomed == maximized {
		return
	}
	if !is_zoomed {
		state.standard_frame = state.window->frame()
	}
	state.maximized = maximized
	if state.fullscreen {
		// `window_delegate_window_did_exit_full_screen` does it.
		return
	}
	if .Resizable in state.window->styleMask() {
		state.window->zoom(nil)
		return
	}
	// A window that can't be resized doesn't zoom either.
	new_rect := state.standard_frame.? or_else DEFAULT_STANDARD_FRAME
	if maximized {
		screen := NS.Screen.mainScreen()
		if screen == nil {
			return
		}
		new_rect = screen->visibleFrame()
	}
	state.window->setFrame(new_rect, false)
}

// Takes the style to restore.
@(private = "file", require_results)
window_delegate_saved_style :: proc(self: ^Window_Delegate) -> NS.WindowStyleMask {
	state := window_delegate_state(self)
	base_mask := state.saved_style.? or_else state.window->styleMask()
	state.saved_style = nil
	return state.resizable ? base_mask + {.Resizable} : base_mask - {.Resizable}
}

@(private = "file")
window_delegate_restore_state_from_fullscreen :: proc(self: ^Window_Delegate) {
	state := window_delegate_state(self)
	state.fullscreen = false
	maximized := state.maximized
	mask := window_delegate_saved_style(self)
	window_delegate_set_style_mask(self, mask)
	window_delegate_set_maximized(self, maximized)
}

// Has a new window enter fullscreen on the display it is on.
@(private = "file")
window_delegate_enter_fullscreen :: proc(self: ^Window_Delegate) {
	state := window_delegate_state(self)
	if state.in_fullscreen_transition || state.fullscreen || state.window->screen() == nil {
		return
	}
	state.fullscreen = true

	// `toggleFullScreen:` doesn't work without these. Leaving fullscreen
	// restores the style.
	curr_mask := state.window->styleMask()
	if !(ZOOMABLE_STYLE <= curr_mask) {
		window_delegate_set_style_mask(self, ZOOMABLE_STYLE)
		state.saved_style = curr_mask
	}
	state.window->setLevel(NS.NormalWindowLevel)
	state.window->toggleFullScreen(nil)
}

// ---- the window's view

// The modifiers of an NSEvent. `pressed_mods` tells the left key from the right
// one, so a change of which one is held is a change.
@(private = "file")
Event_Modifiers :: struct {
	state:        Modifiers_State,
	pressed_mods: bit_set[Modifiers_Key;u8],
}

@(private = "file")
Modifiers_Key :: enum u8 {
	Lshift,
	Rshift,
	Lcontrol,
	Rcontrol,
	Lalt,
	Ralt,
	Lsuper,
	Rsuper,
}

// A modifier and its two keys.
@(private = "file")
Modifier_Sides :: struct {
	flag:                  Modifiers_State_Flag,
	left, right:           Modifiers_Key,
	left_code, right_code: Key_Code,
}

@(private = "file", rodata)
modifier_sides := [4]Modifier_Sides {
	{.Alt, .Lalt, .Ralt, .Alt_Left, .Alt_Right},
	{.Control, .Lcontrol, .Rcontrol, .Control_Left, .Control_Right},
	{.Super, .Lsuper, .Rsuper, .Super_Left, .Super_Right},
	{.Shift, .Lshift, .Rshift, .Shift_Left, .Shift_Right},
}

// The state of a window's view.
@(private = "file")
View_State :: struct {
	app_delegate:   ^Application_Delegate, // Strong (+1).
	// The window's cursor, which `resetCursorRects` sets.
	cursor:         ^NS.Cursor, // Strong (+1).
	modifiers:      Event_Modifiers,
	// The modifier keys that are down, as `flagsChanged:` reported them.
	phys_modifiers: bit_set[Modifiers_Key;u8],
	// The view's, which reports that the pointer left it.
	tracking_rect:  Maybe(NS.TrackingRectTag),
	// The window, which holds the view. Borrowed: valid while the
	// window is, whose delegate and `Window` outlive the view's events.
	ns_window:      ^Map_Window,
}

// The window's content view.
@(private = "file", objc_class = "MlnDesktopView", objc_superclass = NS.View, objc_implement, objc_ivar = View_State, objc_context_provider = map_view_context_provider)
Map_View :: struct {
	using _: NS.View,
}

@(private = "file")
map_view_context_provider :: proc "c" (self: ^Map_View) -> runtime.Context {
	return support.thread_context(support.process_allocator())
}

// The origin is the top left corner.
@(private = "file", objc_type = Map_View, objc_name = "isFlipped", objc_selector = "isFlipped", objc_implement)
map_view_is_flipped :: proc(self: ^Map_View) -> bool {
	return true
}

@(private = "file", objc_type = Map_View, objc_name = "viewDidMoveToWindow", objc_selector = "viewDidMoveToWindow", objc_implement)
map_view_did_move_to_window :: proc(self: ^Map_View) {
	map_view_track(self)
}

// Reports the new size, rather than from the delegate's `windowDidResize:`,
// which doesn't hear of every change.
@(private = "file", objc_type = Map_View, objc_name = "frameDidChange", objc_selector = "frameDidChange:", objc_implement)
map_view_frame_did_change :: proc(self: ^Map_View, notification: ^NS.Notification) {
	map_view_track(self)
	size := self->frame().size
	window_event := Window_Event_Resized(
		logical_size_to_physical({size.width, size.height}, map_view_scale_factor(self)),
	)
	map_view_queue_event(self, window_event)
}

@(private = "file", objc_type = Map_View, objc_name = "acceptsFirstResponder", objc_selector = "acceptsFirstResponder", objc_implement)
map_view_accepts_first_responder :: proc(self: ^Map_View) -> bool {
	return true
}

@(private = "file", objc_type = Map_View, objc_name = "resetCursorRects", objc_selector = "resetCursorRects", objc_implement)
map_view_reset_cursor_rects :: proc(self: ^Map_View) {
	self->addCursorRect(self->bounds(), map_view_state(self).cursor)
}

@(private = "file", objc_type = Map_View, objc_name = "keyDown", objc_selector = "keyDown:", objc_implement)
map_view_key_down :: proc(self: ^Map_View, event: ^NS.Event) {
	map_view_update_modifiers(self, event, false)
	key_event := create_key_event(event, true, bool(event->isARepeat()))
	map_view_queue_event(self, Window_Event_Keyboard_Input{event = key_event})
}

@(private = "file", objc_type = Map_View, objc_name = "keyUp", objc_selector = "keyUp:", objc_implement)
map_view_key_up :: proc(self: ^Map_View, event: ^NS.Event) {
	map_view_update_modifiers(self, event, false)
	map_view_queue_event(self, Window_Event_Keyboard_Input{event = create_key_event(event, false, false)})
}

@(private = "file", objc_type = Map_View, objc_name = "flagsChanged", objc_selector = "flagsChanged:", objc_implement)
map_view_flags_changed :: proc(self: ^Map_View, event: ^NS.Event) {
	map_view_update_modifiers(self, event, true)
}

// Cmd-., the shortcut for closing a dialog, which comes as no key.
@(private = "file", objc_type = Map_View, objc_name = "cancelOperation", objc_selector = "cancelOperation:", objc_implement)
map_view_cancel_operation :: proc(self: ^Map_View, sender: ^NS.Object) {
	event := NS.Application.sharedApplication()->currentEvent()
	if event == nil {
		return
	}
	map_view_update_modifiers(self, event, false)
	key_event := create_key_event(event, true, bool(event->isARepeat()))
	map_view_queue_event(self, Window_Event_Keyboard_Input{event = key_event})
}

// In the past (?), `mouseMoved:` events were not generated when the
// user hovered over a window from a separate window, and as such the
// application might not know the location of the mouse in the event.
//
// To fix this, `map_view_mouse_motion` runs in the handlers of clicks,
// scrolls and gestures too (https://github.com/rust-windowing/winit/pull/1490).

@(private = "file", objc_type = Map_View, objc_name = "mouseDown", objc_selector = "mouseDown:", objc_implement)
map_view_mouse_down :: proc(self: ^Map_View, event: ^NS.Event) {
	map_view_mouse_motion(self, event)
	map_view_mouse_click(self, event, .Pressed)
}

@(private = "file", objc_type = Map_View, objc_name = "mouseUp", objc_selector = "mouseUp:", objc_implement)
map_view_mouse_up :: proc(self: ^Map_View, event: ^NS.Event) {
	map_view_mouse_motion(self, event)
	map_view_mouse_click(self, event, .Released)
}

@(private = "file", objc_type = Map_View, objc_name = "rightMouseDown", objc_selector = "rightMouseDown:", objc_implement)
map_view_right_mouse_down :: proc(self: ^Map_View, event: ^NS.Event) {
	map_view_mouse_motion(self, event)
	map_view_mouse_click(self, event, .Pressed)
}

@(private = "file", objc_type = Map_View, objc_name = "rightMouseUp", objc_selector = "rightMouseUp:", objc_implement)
map_view_right_mouse_up :: proc(self: ^Map_View, event: ^NS.Event) {
	map_view_mouse_motion(self, event)
	map_view_mouse_click(self, event, .Released)
}

@(private = "file", objc_type = Map_View, objc_name = "otherMouseDown", objc_selector = "otherMouseDown:", objc_implement)
map_view_other_mouse_down :: proc(self: ^Map_View, event: ^NS.Event) {
	map_view_mouse_motion(self, event)
	map_view_mouse_click(self, event, .Pressed)
}

@(private = "file", objc_type = Map_View, objc_name = "otherMouseUp", objc_selector = "otherMouseUp:", objc_implement)
map_view_other_mouse_up :: proc(self: ^Map_View, event: ^NS.Event) {
	map_view_mouse_motion(self, event)
	map_view_mouse_click(self, event, .Released)
}

@(private = "file", objc_type = Map_View, objc_name = "mouseMoved", objc_selector = "mouseMoved:", objc_implement)
map_view_mouse_moved :: proc(self: ^Map_View, event: ^NS.Event) {
	map_view_mouse_motion(self, event)
}

@(private = "file", objc_type = Map_View, objc_name = "mouseDragged", objc_selector = "mouseDragged:", objc_implement)
map_view_mouse_dragged :: proc(self: ^Map_View, event: ^NS.Event) {
	map_view_mouse_motion(self, event)
}

@(private = "file", objc_type = Map_View, objc_name = "rightMouseDragged", objc_selector = "rightMouseDragged:", objc_implement)
map_view_right_mouse_dragged :: proc(self: ^Map_View, event: ^NS.Event) {
	map_view_mouse_motion(self, event)
}

@(private = "file", objc_type = Map_View, objc_name = "otherMouseDragged", objc_selector = "otherMouseDragged:", objc_implement)
map_view_other_mouse_dragged :: proc(self: ^Map_View, event: ^NS.Event) {
	map_view_mouse_motion(self, event)
}

@(private = "file", objc_type = Map_View, objc_name = "mouseExited", objc_selector = "mouseExited:", objc_implement)
map_view_mouse_exited :: proc(self: ^Map_View, event: ^NS.Event) {
	map_view_queue_event(self, Window_Event_Cursor_Left{})
}

// A wheel's detents come as lines, and a trackpad's or a precise wheel's
// scrolling as pixels. The momentum's phase, if any, comes before the touch's.
@(private = "file", objc_type = Map_View, objc_name = "scrollWheel", objc_selector = "scrollWheel:", objc_implement)
map_view_scroll_wheel :: proc(self: ^Map_View, event: ^NS.Event) {
	map_view_mouse_motion(self, event)

	delta: Mouse_Scroll_Delta
	x, y := event->scrollingDeltaX(), event->scrollingDeltaY()
	if event->hasPreciseScrollingDeltas() {
		scale_factor := map_view_scale_factor(self)
		delta = Mouse_Scroll_Delta_Pixel_Delta{x * scale_factor, y * scale_factor}
	} else {
		delta = Mouse_Scroll_Delta_Line_Delta{f32(x), f32(y)}
	}

	started_or_ended :: proc(phase: NS.EventPhase) -> (touch: Touch_Phase, ok: bool) {
		switch phase {
		case {.MayBegin}, {.Began}:
			return .Started, true
		case {.Ended}, {.Cancelled}:
			return .Ended, true
		}
		return {}, false
	}
	phase := started_or_ended(event->momentumPhase()) or_else (started_or_ended(event->phase()) or_else .Moved)

	map_view_update_modifiers(self, event, false)
	map_view_queue_event(self, Window_Event_Mouse_Wheel{delta = delta, phase = phase})
}

@(private = "file", objc_type = Map_View, objc_name = "magnifyWithEvent", objc_selector = "magnifyWithEvent:", objc_implement)
map_view_magnify_with_event :: proc(self: ^Map_View, event: ^NS.Event) {
	map_view_mouse_motion(self, event)
	if phase, ok := gesture_phase(event->phase()); ok {
		map_view_queue_event(self, Window_Event_Pinch_Gesture{delta = event->magnification(), phase = phase})
	}
}

@(private = "file", objc_type = Map_View, objc_name = "rotateWithEvent", objc_selector = "rotateWithEvent:", objc_implement)
map_view_rotate_with_event :: proc(self: ^Map_View, event: ^NS.Event) {
	map_view_mouse_motion(self, event)
	if phase, ok := gesture_phase(event->phase()); ok {
		map_view_queue_event(self, Window_Event_Rotation_Gesture{delta = event->rotation(), phase = phase})
	}
}

// Lets the view see Ctrl-Tab and Ctrl-Esc.
@(private = "file", objc_type = Map_View, objc_name = "wantsKeyDownForEvent", objc_selector = "_wantsKeyDownForEvent:", objc_implement)
map_view_wants_key_down_for_event :: proc(self: ^Map_View, event: ^NS.Event) -> bool {
	return true
}

// A click that activates the window is a click in it too.
@(private = "file", objc_type = Map_View, objc_name = "acceptsFirstMouse", objc_selector = "acceptsFirstMouse:", objc_implement)
map_view_accepts_first_mouse :: proc(self: ^Map_View, event: ^NS.Event) -> bool {
	return true
}

// Releases what the instance variables hold.
@(private = "file", objc_type = Map_View, objc_name = "dealloc", objc_selector = "dealloc", objc_implement)
map_view_dealloc :: proc(self: ^Map_View) {
	Foundation.NotificationCenter.defaultCenter()->removeObserver(self)
	state := map_view_state(self)
	if state.app_delegate != nil {
		state.app_delegate->release()
	}
	if state.cursor != nil {
		state.cursor->release()
	}
	state^ = {}
	intrinsics.objc_super(self)->dealloc()
}

// A view, strong (+1): the caller releases it.
@(private = "file", require_results)
map_view_create :: proc(app_delegate: ^Application_Delegate, window: ^Map_Window) -> ^Map_View {
	self := Map_View.alloc()
	app_delegate->retain()
	cursor := NS.Cursor.arrowCursor()
	cursor->retain()
	map_view_state(self)^ = {
		app_delegate = app_delegate,
		cursor       = cursor,
		ns_window    = window,
	}
	self = self->init()

	self->setPostsFrameChangedNotifications(true)
	Foundation.NotificationCenter.defaultCenter()->addObserver(
		self,
		intrinsics.objc_find_selector("frameDidChange:"),
		NS.ViewFrameDidChangeNotification,
		self,
	)
	return self
}

// Borrowed: valid while `self` is.
@(private = "file", require_results)
map_view_state :: proc(self: ^Map_View) -> ^View_State {
	return intrinsics.objc_ivar_get(self)
}

// Takes ownership of `event`.
@(private = "file")
map_view_queue_event :: proc(self: ^Map_View, event: Window_Event) {
	application_delegate_maybe_queue_window_event(map_view_state(self).app_delegate, event)
}

@(private = "file", require_results)
map_view_scale_factor :: proc(self: ^Map_View) -> f64 {
	return map_view_state(self).ns_window->backingScaleFactor()
}

// Tracks the pointer over the view's whole frame, instead of the last one.
@(private = "file")
map_view_track :: proc(self: ^Map_View) {
	state := map_view_state(self)
	if tracking_rect, ok := state.tracking_rect.?; ok {
		self->removeTrackingRect(tracking_rect)
	}
	state.tracking_rect = self->addTrackingRect(self->frame(), self, nil, false)
}

// Reports that no modifier is held, unless none was.
@(private = "file")
map_view_reset_modifiers :: proc(self: ^Map_View) {
	state := map_view_state(self)
	if state.modifiers.state != {} {
		state.modifiers = {}
		map_view_queue_event(self, Window_Event_Modifiers_Changed(state.modifiers.state))
	}
}

// Reports the modifiers of `ns_event` when they changed, after the modifier's own
// key when a `flagsChanged:` names it.
@(private = "file")
map_view_update_modifiers :: proc(self: ^Map_View, ns_event: ^NS.Event, is_flags_changed_event: bool) {
	state := map_view_state(self)
	current_modifiers := event_mods(ns_event)
	prev_modifiers := state.modifiers
	state.modifiers = current_modifiers

	// A key code of zero means that the event carries no key: it only says what
	// changed. AppKit also reports other keys here, such as one pressed while
	// Caps Lock is held (https://github.com/alacritty/alacritty/issues/8268).
	// Only a key's event has a key code: another raises an exception.
	scancode := is_flags_changed_event ? ns_event->keyCode() : 0
	if scancode != 0 {
		physical_key := scancode_to_physicalkey(u32(scancode))
		for modifier in modifier_sides {
			if physical_key != modifier.left_code && physical_key != modifier.right_code {
				continue
			}
			window_events: [2]Maybe(Key_Event)

			// Nothing says whether the key went down or up, only whether the
			// modifier is held, by either of its keys. So this keeps the keys that
			// are down, and guesses.
			if modifier.flag not_in current_modifiers.state {
				if modifier.left in state.phys_modifiers {
					window_events[0] = Key_Event {
						physical_key = modifier.left_code,
						state        = .Released,
					}
				}
				if modifier.right in state.phys_modifiers {
					window_events[1] = Key_Event {
						physical_key = modifier.right_code,
						state        = .Released,
					}
				}
				state.phys_modifiers -= {modifier.left, modifier.right}
			} else {
				side := physical_key == modifier.left_code ? modifier.left : modifier.right
				is_pressed := true
				// If this key alone was down, it went up while the window had no
				// focus, which the view isn't told of, and is down again now.
				if state.phys_modifiers & {modifier.left, modifier.right} != {side} {
					state.phys_modifiers ~= {side}
					is_pressed = side in state.phys_modifiers
				}
				window_events[0] = Key_Event {
					physical_key = physical_key,
					state        = is_pressed ? .Pressed : .Released,
				}
			}
			for window_event in window_events {
				key_event := window_event.? or_continue
				map_view_queue_event(self, Window_Event_Keyboard_Input{event = key_event})
			}
			break
		}
	}

	if prev_modifiers == current_modifiers {
		return
	}
	map_view_queue_event(self, Window_Event_Modifiers_Changed(state.modifiers.state))
}

@(private = "file")
map_view_mouse_click :: proc(self: ^Map_View, event: ^NS.Event, button_state: Element_State) {
	button := mouse_button(event)
	map_view_update_modifiers(self, event, false)
	map_view_queue_event(self, Window_Event_Mouse_Input{state = button_state, button = button})
}

// Reports where the pointer is, unless it is outside the view with no button
// down.
@(private = "file")
map_view_mouse_motion :: proc(self: ^Map_View, event: ^NS.Event) {
	view_point := self->convertPoint_fromView(event->locationInWindow(), nil)
	size := self->frame().size
	above_or_left := math.sign_bit(view_point.x) || math.sign_bit(view_point.y)
	below_or_right := view_point.x > size.width || view_point.y > size.height
	if (above_or_left || below_or_right) && NS.Event.pressedMouseButtons() == 0 {
		return
	}
	map_view_update_modifiers(self, event, false)
	scale_factor := map_view_scale_factor(self)
	position := Physical_Position{view_point.x * scale_factor, view_point.y * scale_factor}
	map_view_queue_event(self, Window_Event_Cursor_Moved{position = position})
}

@(private = "file", require_results)
mouse_button :: proc(event: ^NS.Event) -> Mouse_Button {
	// macOS defines the first three; hardware vendors and applications commonly
	// use the next two so.
	switch event->buttonNumber() {
	case 0:
		return .Left
	case 1:
		return .Right
	case 2:
		return .Middle
	case 3:
		return .Back
	case 4:
		return .Forward
	}
	return .Other
}

// The phase of a magnification or a rotation; not ok for one to ignore.
@(private = "file", require_results)
gesture_phase :: proc(phase: NS.EventPhase) -> (touch: Touch_Phase, ok: bool) {
	switch phase {
	case {.Began}:
		return .Started, true
	case {.Changed}:
		return .Moved, true
	case {.Cancelled}:
		return .Cancelled, true
	case {.Ended}:
		return .Ended, true
	}
	return {}, false
}

// ---- key events

// The key of `ns_event`. Its strings come from `support.process_allocator()`.
@(private = "file", require_results)
create_key_event :: proc(ns_event: ^NS.Event, is_press: bool, is_repeat: bool) -> Key_Event {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	scancode := ns_event->keyCode()
	physical_key := scancode_to_physicalkey(u32(scancode))

	characters := ""
	if s := ns_event->characters(); s != nil {
		characters = s->odinString()
	}
	if physical_key == nil && characters != "" {
		// The key may be one of the funky function keys
		physical_key = extra_function_key_to_code(characters)
	}

	logical_key, text: string
	if code, ok := physical_key.?; ok && code_is_named(code) {
		#partial switch code {
		case .Enter, .Numpad_Enter:
			text = "\r"
		case .Tab:
			text = "\t"
		case .Space:
			text = " "
		case .Backspace:
			text = "\b"
		case .Escape:
			text = "\e"
		}
	} else {
		// The key heeds Shift and Alt, as AppKit's characters do. With Ctrl or
		// Cmd those can be control characters, so it heeds only Shift then.
		if characters != "" && ns_event->modifierFlags() & {.Control, .Command} == {} {
			logical_key = characters
		} else if get_modifierless_char(scancode) != "" {
			// Empty for a dead key.
			if s := ns_event->charactersIgnoringModifiers(); s != nil {
				logical_key = s->odinString()
			}
		}
		text = logical_key
	}

	return {
		physical_key = physical_key,
		logical_key = strings.clone(logical_key, support.process_allocator()),
		text = strings.clone(is_press ? text : "", support.process_allocator()),
		state = is_press ? .Pressed : .Released,
		repeat = is_repeat,
	}
}

// The bits of an event's modifier flags that tell a modifier's left key from its
// right one, which AppKit doesn't name: IOLLEvent.h's `NX_DEVICE*KEYMASK`.
@(private = "file")
Nx_Device_Flag :: enum u64 {
	Lctl   = 0,
	Lshift = 1,
	Rshift = 2,
	Lcmd   = 3,
	Rcmd   = 4,
	Lalt   = 5,
	Ralt   = 6,
	Rctl   = 13,
}

@(private = "file")
Nx_Device_Flags :: bit_set[Nx_Device_Flag;u64]

@(private = "file", require_results)
event_mods :: proc(event: ^NS.Event) -> Event_Modifiers {
	flags := event->modifierFlags()
	device_flags := transmute(Nx_Device_Flags)flags
	modifiers: Event_Modifiers

	if .Shift in flags {
		modifiers.state += {.Shift}
	}
	if .Lshift in device_flags {
		modifiers.pressed_mods += {.Lshift}
	}
	if .Rshift in device_flags {
		modifiers.pressed_mods += {.Rshift}
	}

	if .Control in flags {
		modifiers.state += {.Control}
	}
	if .Lctl in device_flags {
		modifiers.pressed_mods += {.Lcontrol}
	}
	if .Rctl in device_flags {
		modifiers.pressed_mods += {.Rcontrol}
	}

	if .Option in flags {
		modifiers.state += {.Alt}
	}
	if .Lalt in device_flags {
		modifiers.pressed_mods += {.Lalt}
	}
	if .Ralt in device_flags {
		modifiers.pressed_mods += {.Ralt}
	}

	if .Command in flags {
		modifiers.state += {.Super}
	}
	if .Lcmd in device_flags {
		modifiers.pressed_mods += {.Lsuper}
	}
	if .Rcmd in device_flags {
		modifiers.pressed_mods += {.Rsuper}
	}
	return modifiers
}

foreign import carbon "system:Carbon.framework"

// Text Input Sources and `UCKeyTranslate`.
@(private = "file")
foreign carbon {
	kTISPropertyUnicodeKeyLayoutData: CF.StringRef
	TISGetInputSourceProperty :: proc(inputSource: CF.TypeRef, propertyKey: CF.StringRef) -> rawptr ---
	TISCopyCurrentKeyboardLayoutInputSource :: proc() -> CF.TypeRef ---
	LMGetKbdType :: proc() -> u8 ---
	UCKeyTranslate :: proc(keyLayoutPtr: rawptr, virtualKeyCode: u16, keyAction: u16, modifierKeyState: u32, keyboardType: u32, keyTranslateOptions: u32, deadKeyState: ^u32, maxStringLength: c.ulong, actualStringLength: ^c.ulong, unicodeString: [^]u16) -> i32 ---
}

@(private = "file")
kUCKeyActionDisplay :: u16(3)

@(private = "file")
kUCKeyTranslateNoDeadKeysMask :: u32(1)

// What the layout types with the key alone; empty for nothing. In temp memory.
@(private = "file", require_results)
get_modifierless_char :: proc(scancode: u16) -> string {
	input_source := TISCopyCurrentKeyboardLayoutInputSource()
	if input_source == nil {
		support.log_event(.Error, LOG_TARGET_EVENT, "`TISCopyCurrentKeyboardLayoutInputSource` returned null ptr")
		return ""
	}
	defer CF.Release(input_source)
	layout_data := TISGetInputSourceProperty(input_source, kTISPropertyUnicodeKeyLayoutData)
	if layout_data == nil {
		support.log_event(.Error, LOG_TARGET_EVENT, "`TISGetInputSourceProperty` returned null ptr")
		return ""
	}
	layout := CF.DataGetBytePtr((CF.DataRef)(layout_data))

	chars: [16]u16
	result_len: c.ulong
	dead_keys: u32
	translate_result := UCKeyTranslate(
		layout,
		scancode,
		kUCKeyActionDisplay,
		0,
		u32(LMGetKbdType()),
		kUCKeyTranslateNoDeadKeysMask,
		&dead_keys,
		len(chars),
		&result_len,
		raw_data(chars[:]),
	)
	if translate_result != 0 {
		support.log_event(
			.Error,
			LOG_TARGET_EVENT,
			"`UCKeyTranslate` returned with a non-zero value",
			{"status", i64(translate_result)},
		)
		return ""
	}
	// No characters are fine: not all keys have any, such as an `Fn` key that
	// switches the layout.
	text := make([]u8, 3 * len(chars), context.temp_allocator)
	return string(text[:utf16.decode_to_utf8(text, chars[:result_len])])
}

// The key with the virtual key code `scancode`; nil for an unknown one.
@(private = "file", require_results)
scancode_to_physicalkey :: proc(scancode: u32) -> Maybe(Key_Code) {
	switch scancode {
	case 0x00:
		return .Key_A
	case 0x01:
		return .Key_S
	case 0x02:
		return .Key_D
	case 0x03:
		return .Key_F
	case 0x04:
		return .Key_H
	case 0x05:
		return .Key_G
	case 0x06:
		return .Key_Z
	case 0x07:
		return .Key_X
	case 0x08:
		return .Key_C
	case 0x09:
		return .Key_V
	case 0x0b:
		return .Key_B
	case 0x0c:
		return .Key_Q
	case 0x0d:
		return .Key_W
	case 0x0e:
		return .Key_E
	case 0x0f:
		return .Key_R
	case 0x10:
		return .Key_Y
	case 0x11:
		return .Key_T
	case 0x12:
		return .Digit1
	case 0x13:
		return .Digit2
	case 0x14:
		return .Digit3
	case 0x15:
		return .Digit4
	case 0x16:
		return .Digit6
	case 0x17:
		return .Digit5
	case 0x18:
		return .Equal
	case 0x19:
		return .Digit9
	case 0x1a:
		return .Digit7
	case 0x1b:
		return .Minus
	case 0x1c:
		return .Digit8
	case 0x1d:
		return .Digit0
	case 0x1e:
		return .Bracket_Right
	case 0x1f:
		return .Key_O
	case 0x20:
		return .Key_U
	case 0x21:
		return .Bracket_Left
	case 0x22:
		return .Key_I
	case 0x23:
		return .Key_P
	case 0x24:
		return .Enter
	case 0x25:
		return .Key_L
	case 0x26:
		return .Key_J
	case 0x27:
		return .Quote
	case 0x28:
		return .Key_K
	case 0x29:
		return .Semicolon
	case 0x2a:
		return .Backslash
	case 0x2b:
		return .Comma
	case 0x2c:
		return .Slash
	case 0x2d:
		return .Key_N
	case 0x2e:
		return .Key_M
	case 0x2f:
		return .Period
	case 0x30:
		return .Tab
	case 0x31:
		return .Space
	case 0x32:
		return .Backquote
	case 0x33:
		return .Backspace
	case 0x35:
		return .Escape
	case 0x36:
		return .Super_Right
	case 0x37:
		return .Super_Left
	case 0x38:
		return .Shift_Left
	case 0x39:
		return .Caps_Lock
	case 0x3a:
		return .Alt_Left
	case 0x3b:
		return .Control_Left
	case 0x3c:
		return .Shift_Right
	case 0x3d:
		return .Alt_Right
	case 0x3e:
		return .Control_Right
	case 0x3f:
		return .Fn
	case 0x40:
		return .F17
	case 0x41:
		return .Numpad_Decimal
	case 0x43:
		return .Numpad_Multiply
	case 0x45:
		return .Numpad_Add
	case 0x47:
		return .Num_Lock
	case 0x49:
		return .Audio_Volume_Up
	case 0x4a:
		return .Audio_Volume_Down
	case 0x4b:
		return .Numpad_Divide
	case 0x4c:
		return .Numpad_Enter
	case 0x4e:
		return .Numpad_Subtract
	case 0x4f:
		return .F18
	case 0x50:
		return .F19
	case 0x51:
		return .Numpad_Equal
	case 0x52:
		return .Numpad0
	case 0x53:
		return .Numpad1
	case 0x54:
		return .Numpad2
	case 0x55:
		return .Numpad3
	case 0x56:
		return .Numpad4
	case 0x57:
		return .Numpad5
	case 0x58:
		return .Numpad6
	case 0x59:
		return .Numpad7
	case 0x5a:
		return .F20
	case 0x5b:
		return .Numpad8
	case 0x5c:
		return .Numpad9
	case 0x5d:
		return .Intl_Yen
	case 0x60:
		return .F5
	case 0x61:
		return .F6
	case 0x62:
		return .F7
	case 0x63:
		return .F3
	case 0x64:
		return .F8
	case 0x65:
		return .F9
	case 0x67:
		return .F11
	case 0x69:
		return .F13
	case 0x6a:
		return .F16
	case 0x6b:
		return .F14
	case 0x6d:
		return .F10
	case 0x6f:
		return .F12
	case 0x71:
		return .F15
	case 0x72:
		return .Insert
	case 0x73:
		return .Home
	case 0x74:
		return .Page_Up
	case 0x75:
		return .Delete
	case 0x76:
		return .F4
	case 0x77:
		return .End
	case 0x78:
		return .F2
	case 0x79:
		return .Page_Down
	case 0x7a:
		return .F1
	case 0x7b:
		return .Arrow_Left
	case 0x7c:
		return .Arrow_Right
	case 0x7d:
		return .Arrow_Down
	case 0x7e:
		return .Arrow_Up
	}
	return nil
}

// F21 to F24, which have no virtual key code, by the character AppKit sends for
// them.
@(private = "file", require_results)
extra_function_key_to_code :: proc(characters: string) -> Maybe(Key_Code) {
	for chr in characters {
		switch chr {
		case 0xf718:
			return .F21
		case 0xf719:
			return .F22
		case 0xf71a:
			return .F23
		case 0xf71b:
			return .F24
		}
		break
	}
	return nil
}

// Whether the key has a name, rather than a character that the layout types.
@(private = "file", require_results)
code_is_named :: proc(code: Key_Code) -> bool {
	#partial switch code {
	case .Enter, .Tab, .Space, .Backspace, .Escape:
		return true
	case .Super_Right, .Super_Left, .Shift_Left, .Alt_Left, .Control_Left, .Shift_Right, .Alt_Right, .Control_Right:
		return true
	case .Num_Lock, .Audio_Volume_Up, .Audio_Volume_Down:
		return true
	case .Numpad_Enter:
		// The other keys of the numpad type text.
		return true
	case .F1 ..= .F20:
		return true
	case .Insert, .Home, .Page_Up, .Delete, .End, .Page_Down, .Arrow_Left, .Arrow_Right, .Arrow_Down, .Arrow_Up:
		return true
	}
	return false
}

// ---- what else the app asks of the system

// A Force Touch trackpad's alignment tick, as AppKit plays when a dragged item
// snaps into place.
@(private)
perform_notch :: proc() {
	support.autorelease_scope()
	NS.HapticFeedbackManager.defaultPerformer()->performFeedbackPattern(.Alignment, .Now)
}

// The clipboard's text, from `allocator`; not ok when it holds none.
@(private, require_results)
clipboard_text :: proc(allocator: runtime.Allocator) -> (contents: string, ok: bool) {
	support.autorelease_scope()
	items := NS.Pasteboard.generalPasteboard()->pasteboardItems()
	if items == nil {
		support.log_event(
			.Error,
			LOG_TARGET_CLIPBOARD,
			"arboard paste error",
			{"error", string("NSPasteboard#pasteboardItems errored")},
		)
		return "", false
	}
	// The first item's, where `stringForType:` of the pasteboard would join
	// every item's.
	for i in 0 ..< items->count() {
		text := (^NS.PasteboardItem)(items->objectAtIndex(i))->stringForType(NS.PasteboardTypeString)
		if text != nil {
			return strings.clone(text->odinString(), allocator), true
		}
	}
	return "", false
}

// Puts `text` on the clipboard.
@(private)
clipboard_set_text :: proc(text: string) {
	support.autorelease_scope()
	pasteboard := NS.Pasteboard.generalPasteboard()
	pasteboard->clearContents()
	if !pasteboard->writeObjects(NS.Array.arrayWithObject(ns_string(text))) {
		support.log_event(
			.Error,
			LOG_TARGET_CLIPBOARD,
			"arboard copy/cut error",
			{"error", string("NSPasteboard#writeObjects: returned false")},
		)
	}
}

// Opens `url` in the default browser.
@(private)
open_url_in_browser :: proc(url: string) {
	support.autorelease_scope()
	open :: proc(url: string) -> (err: Maybe(string)) {
		workspace := NS.Workspace.sharedWorkspace()
		app_url := workspace->URLForApplicationToOpenURL(NS.URL.URLWithString(NS.AT("https://")))
		if app_url == nil {
			app_url = workspace->URLForApplicationWithBundleIdentifier(NS.AT("com.apple.Safari"))
		}
		if app_url == nil {
			return "browser not found"
		}
		target_url := NS.URL.URLWithString(ns_string(url))
		if target_url == nil {
			return "failed to create target NSURL"
		}
		// The synchronous call tells of a failure at once.
		error: ^NS.Error
		running_app := workspace->openURLs_withApplicationAtURL_options_configuration_error(
			NS.Array.arrayWithObject(target_url),
			app_url,
			{.Default},
			NS.Dictionary.dictionary(),
			&error,
		)
		if running_app == nil {
			return error != nil ? error->localizedDescription()->odinString() : "unknown error"
		}
		return nil
	}
	if err, failed := open(url).?; failed {
		support.log_event(.Warn, LOG_TARGET_EGUI, "Failed to open url", {"error", err})
	}
}
