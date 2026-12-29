// Package mln_sys_jni calls Java, on Android; on other systems the package is empty.
//
// `begin` gives the calling thread's `Env`, with a frame of local references
// that `end` closes, and the other procedures call a method, read a field or
// make an object by names and signatures as javap prints them. One that fails
// says so with an `Error`, and leaves the Java exception pending: until
// `error_text`, `take_exception` or `end` cleared it, only a few of JNI's
// functions may be called.
package mln_sys_jni
