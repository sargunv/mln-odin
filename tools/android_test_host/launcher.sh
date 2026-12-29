#!/system/bin/sh
# shellcheck shell=sh
# Runs a program built for Android on the device, in a Java VM's process
# (mlnodin/TestHost.java, which build.sh compiles into test-host.jar beside this file).
#
# usage: launcher.sh <library> [arguments]
CLASSPATH=${0%/*}/test-host.jar exec app_process /system/bin mlnodin.TestHost "$@"
