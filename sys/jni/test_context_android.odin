#+build linux:android
package mln_sys_jni

when ODIN_TEST {
	// A test runs in a Java VM's process that is no app. In a process of its own
	// (`testkit.child_run`), one can take the part of the device's shell, whose user
	// it runs as.

	// A `Context` of the shell's package: a reference of `env`'s frame.
	@(require_results)
	shell_context :: proc(env: Env) -> (context_: Object, err: Error) {
		looper := find_class(env, "android/os/Looper") or_return
		prepare := env->GetStaticMethodID(looper, "prepareMainLooper", "()V")
		if prepare == nil {
			return nil, .Exception
		}
		env->CallStaticVoidMethodA(looper, prepare, nil)
		activity_thread := new_object(env, "android/app/ActivityThread", "()V") or_return
		system := call_object(env, activity_thread, "getSystemContext", "()Landroid/app/ContextImpl;") or_return
		package_name := new_string(env, "com.android.shell") or_return
		package_context := call_object(
			env,
			system,
			"createPackageContext",
			"(Ljava/lang/String;I)Landroid/content/Context;",
			{l = package_name},
			{i = 0},
		) or_return
		// Its requests are still those of the system, whose user this process isn't.
		field := env->GetFieldID(env->GetObjectClass(package_context), "mPackageInfo", "Landroid/app/LoadedApk;")
		if field == nil {
			return nil, .Exception
		}
		return call_static(
			env,
			"android/app/ContextImpl",
			"createAppContext",
			"(Landroid/app/ActivityThread;Landroid/app/LoadedApk;Ljava/lang/String;)Landroid/app/ContextImpl;",
			{l = activity_thread},
			{l = env->GetObjectField(package_context, field)},
			{l = package_name},
		)
	}
}
