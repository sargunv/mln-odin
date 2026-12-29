// Package mln_support_test_host lets Android run a program of this tree, a test or a
// suite's, which imports it.
//
// Odin makes only libraries for Android, so there the program is one. TestHost.java
// (tools/android_test_host) loads it into the process of a Java VM, as Android does
// an app's library, and calls the procedure that this package exports. Other systems
// start the program itself.
package mln_support_test_host
