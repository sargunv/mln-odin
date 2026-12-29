#!/bin/sh
# Runs the C ABI suite (the cases and exit programs of upstream/tools/c-abi-test)
# on Metal, Vulkan or OpenGL against one C library: this tree's (ffi/c), which it builds, or a
# built libmaplibre_native_c.dylib or .so, or maplibre_native_c.dll, such as mln-rs's. It configures and builds
# CMakeLists.txt beside this script against it, and runs the suite through the
# runner beside it, whose output is that of mln-rs's runner byte for byte.
#
# usage: run.sh [--android] [--build-dir <dir>] [--record <json>] [--compare <json>]
#               <odin|library> [runner arguments...]
#
#   odin               this tree's library, built with the flags of build.sh's
#                      `build dylib`
#   --android          runs it all on the Android device that build.sh found, whose
#                      c-abi-test sets the variables that this reads
#   --build-dir <dir>  the CMake build (default <MLN_ODIN_OUT>/c-abi-test-
#                      <backend>-<odin|custom>, MLN_ODIN_OUT defaulting to
#                      <repo>/target); this tree's library is built there too
#   --record <json>    writes every case's and exit program's outcome
#   --compare <json>   compares the outcomes with a recorded run's, and exits
#                      non-zero when any differs, whatever the suite's result
#   runner arguments   passed on, such as `--jobs 4`
#
# MLN_RENDER_BACKEND names the backend, metal (macOS alone, and its default), vulkan
# (elsewhere's default) or gl (Linux and Android, OpenGL on EGL), which this tree's
# library is then built with too. ODIN names the compiler of the runner and this tree's
# library (default odin on PATH).
#
# Without --compare, it exits non-zero when any case fails or any exit program
# doesn't pass, as the runner does. Needs CMake 3.25 or later (cmake on PATH,
# else mise's aqua:Kitware/CMake@4.5.1), a C23 and C++23 compiler, and the
# Vulkan headers and loader, which the graphics fixtures include and load
# whatever the backend (`mise bootstrap packages apply` installs them). CMake
# fetches Unity on the first configure of a build directory. On Windows, run it in
# the shell of Git for Windows with the environment of Visual Studio's x64 tools, with
# Ninja on PATH, CC and CXX naming clang-cl and VULKAN_SDK the Vulkan SDK.
set -eu

HERE=$(cd "$(dirname "$0")" && pwd -P)
REPO=$(cd "$HERE/../.." && pwd -P)
ODIN=${ODIN:-odin}
CMAKE_VERSION=4.5.1

die() {
	echo "c_abi_test/run.sh: $*" >&2
	exit 2
}

usage() {
	sed -n '/^# usage:/,/^# Without/p' "$0" | sed -e 's/^# \{0,1\}//' -e '$d'
}

build_dir=""
record=""
compare=""
SYSTEM=$(uname -s)
while [ $# -gt 0 ]; do
	case $1 in
	--android)
		SYSTEM=Android
		shift
		;;
	--build-dir)
		[ $# -ge 2 ] || die "--build-dir needs a directory"
		build_dir=$2
		shift 2
		;;
	--record)
		[ $# -ge 2 ] || die "--record needs a file"
		record=$2
		shift 2
		;;
	--compare)
		[ $# -ge 2 ] || die "--compare needs a file"
		compare=$2
		shift 2
		;;
	-h | --help)
		usage
		exit 0
		;;
	-*) die "unknown option $1" ;;
	*) break ;;
	esac
done
[ $# -ge 1 ] || {
	usage >&2
	exit 2
}
library=$1
shift
EXE=""
case $SYSTEM in
Darwin) backend=${MLN_RENDER_BACKEND:-metal} ;;
Linux | Android) backend=${MLN_RENDER_BACKEND:-vulkan} ;;
MINGW* | MSYS*)
	SYSTEM=Windows
	EXE=.exe
	backend=${MLN_RENDER_BACKEND:-vulkan}
	;;
*) die "the suite runs on macOS, Linux and Windows only" ;;
esac
# A path as this system's own programs take it.
native() {
	if [ "$SYSTEM" = Windows ]; then cygpath -m "$1"; else printf '%s\n' "$1"; fi
}
REPO=$(native "$REPO")
case $backend in
metal)
	[ "$SYSTEM" = Darwin ] || die "only macOS has Metal"
	defines=""
	;;
vulkan) defines="-define:MLN_ENGINE_VULKAN=true -define:MLN_GFX_SPIRV=true" ;;
gl)
	case $SYSTEM in
	Linux | Android) ;;
	*) die "only Linux and Android have OpenGL on EGL" ;;
	esac
	defines="-define:MLN_ENGINE_GL=true -define:MLN_GFX_GLSL_ES=true"
	;;
*) die "MLN_RENDER_BACKEND is $backend, and the suite runs on metal, vulkan and gl" ;;
esac
if [ -n "$compare" ]; then
	[ -f "$compare" ] || die "no recorded run $compare"
	compare=$(cd "$(dirname "$compare")" && pwd -P)/$(basename "$compare")
fi

case $library in
odin) label=$library ;;
*)
	[ -f "$library" ] || die "no library $library"
	label=custom
	library=$(cd "$(dirname "$library")" && pwd -P)/$(basename "$library")
	;;
esac
[ -n "$build_dir" ] || build_dir=${MLN_ODIN_OUT:-$REPO/target}/c-abi-test-$backend-$label
mkdir -p "$build_dir"
build_dir=$(native "$(cd "$build_dir" && pwd -P)")

T=$(native "$(mktemp -d "${TMPDIR:-/tmp}/mln-c-abi-test.XXXXXX")")
trap 'rm -rf "$T"' EXIT
trap 'exit 130' INT TERM

if cmake --version >/dev/null 2>&1; then
	cmake() { command cmake "$@"; }
else
	cmake() { mise x "aqua:Kitware/CMake@$CMAKE_VERSION" -- cmake "$@"; }
fi

# The flags of a build of this tree, and the reader of a library's symbols.
target="" nm=nm
if [ "$SYSTEM" = Android ]; then
	target=$ANDROID_FLAGS nm=$ANDROID_TOOLS/llvm-nm
fi

# The library.
if [ "$label" = odin ]; then
	echo "== odin build ffi/c -build-mode:dll"
	exports=$REPO/ffi/c/exports_generated.txt
	[ -f "$exports" ] || die "no export list $exports (run the generators)"
	mkdir -p "$build_dir/lib"
	how=-no-entry-point
	if [ "$SYSTEM" = Windows ]; then
		library=$build_dir/lib/maplibre_native_c.dll
		# The link fails for a name that the library lacks. The library keeps its entry
		# point and takes Microsoft's linker, as in build.sh.
		{ echo EXPORTS && sed 's/^_//' "$exports"; } >"$T/exports.def"
		link="/DEF:$T/exports.def /IMPLIB:$library.lib"
		how=-linker:msvc
	elif [ "$SYSTEM" = Darwin ]; then
		library=$build_dir/lib/libmaplibre_native_c.dylib
		link="-Wl,-exported_symbols_list,$exports -Wl,-install_name,@rpath/libmaplibre_native_c.dylib"
		LC_ALL=C sort "$exports" >"$T/exports.txt"
	else
		# The list has macOS's names, with a `_` before each.
		library=$build_dir/lib/libmaplibre_native_c.so
		sed 's/^_//' "$exports" | LC_ALL=C sort >"$T/exports.txt"
		{ echo "{ global:" && sed 's/$/;/' "$T/exports.txt" && echo "local: *; };"; } >"$T/exports.map"
		link="-Wl,--version-script=$T/exports.map -Wl,-soname,libmaplibre_native_c.so"
	fi
	# shellcheck disable=SC2086
	"$ODIN" build "$REPO/ffi/c" $defines -build-mode:dll $how -no-rpath $target -o:speed -use-separate-modules \
		-disable-assert "-collection:mln=$REPO" -out:"$library" \
		-extra-linker-flags:"$link"
	# The header functions, no more and no fewer.
	if [ "$SYSTEM" != Windows ]; then
		if [ "$SYSTEM" = Darwin ]; then nm -gU "$library"; else "$nm" -D --defined-only "$library"; fi |
			awk '{print $3}' | LC_ALL=C sort >"$T/exported.txt"
		if ! diff "$T/exports.txt" "$T/exported.txt" >"$T/exports.diff"; then
			cat "$T/exports.diff" >&2
			die "$library does not export exactly $exports"
		fi
	fi
fi
[ -f "$library" ] || die "no library $library"
library=$(native "$library")
configure=""
if [ "$SYSTEM" = Windows ]; then
	# Where the suite and the exit programs find the library. CMake's default
	# generator there writes Visual Studio's projects, which take no other compiler.
	export PATH="$(cygpath -u "$(dirname "$library")"):$PATH" CMAKE_GENERATOR=Ninja
	# The library's C runtime.
	configure="-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreadedDLL"
elif [ "$SYSTEM" = Android ]; then
	configure="-DCMAKE_TOOLCHAIN_FILE=$ODIN_ANDROID_NDK/build/cmake/android.toolchain.cmake
		-DANDROID_ABI=$ANDROID_ABI -DANDROID_PLATFORM=android-$ANDROID_MINIMUM"
fi

# CMakeLists.txt's name of the backend.
suite_backend=$backend
[ "$backend" != gl ] || suite_backend=opengl

echo "== cmake: the suite against $library"
# shellcheck disable=SC2086
cmake -S "$REPO/tools/c_abi_test" -B "$build_dir" $configure -DMLN_C_LIBRARY="$library" -DMLN_C_TEST_BACKEND="$suite_backend" >"$T/configure.log" 2>&1 || {
	cat "$T/configure.log" >&2
	die "configuring $build_dir failed"
}
cmake --build "$build_dir" --parallel >"$T/build.log" 2>&1 || {
	cat "$T/build.log" >&2
	die "building $build_dir failed"
}
suite=$build_dir/mln_native_abi_tests$EXE
exit_programs=$build_dir/exit

# android_program <library>: puts a program beside the C library for run_android, with the
# script that starts it, which has its name without the `.so`.
android_program() {
	cp "$1" "$T/device/$2"
	chmod 644 "$T/device/$2/$(basename "$1")"
	printf '#!/system/bin/sh\nLD_LIBRARY_PATH=%s exec %s/host/launcher.sh "$0.so" "$@"\n' "$at" "$ANDROID_DIR" \
		>"$T/device/$2/$(basename "$1" .so)"
	chmod 755 "$T/device/$2/$(basename "$1" .so)"
}

# run_android <program> [arguments]: runs one of the device's programs in its directory
# there. ADB, ANDROID_DEVICE and ANDROID_DIR name adb, the device and the directory with
# the copies of the test host and of the tree's files.
run_android() {
	line="cd $at && MLN_TEST_REPO_ROOT=$ANDROID_DIR/tree TMPDIR=$at"
	for argument in "$@"; do
		line="$line '$(printf %s "$argument" | sed "s/'/'\\\\''/g")'"
	done
	"$ADB" -s "$ANDROID_DEVICE" shell "$line" </dev/null
}

echo "== odin build tools/c_abi_test (the runner)"
runner=$build_dir/c-abi-test$EXE
[ "$SYSTEM" != Android ] || runner=$runner.so target="$target -build-mode:dll"
# shellcheck disable=SC2086
"$ODIN" build "$REPO/tools/c_abi_test" $target "-collection:mln=$REPO" -out:"$runner"

run=""
if [ "$SYSTEM" = Android ]; then
	at=$ANDROID_DIR/c-abi-$$
	trap 'rm -rf "$T"; "$ADB" -s "$ANDROID_DEVICE" shell rm -rf "$at" </dev/null' EXIT
	mkdir -p "$T/device/exit"
	cp "$library" "$T/device/libmaplibre_native_c.so"
	for program in "$suite.so" "$runner"; do android_program "$program" .; done
	for program in "$exit_programs"/*.so; do android_program "$program" exit; done
	"$ADB" -s "$ANDROID_DEVICE" push -q "$T/device" "$at" || die "copying the suite to $ANDROID_DEVICE failed"
	run=run_android runner=$at/c-abi-test suite=$at/mln_native_abi_tests exit_programs=$T/device/exit
fi

echo "== the suite"
status=0
$run "$runner" "$suite" --exit-programs "${at:-$build_dir}/exit" "$@" >"$T/run.log" 2>&1 || status=$?
cat "$T/run.log"
if [ -z "$record" ] && [ -z "$compare" ]; then
	exit "$status"
fi

# The outcomes, from the suite's listing, the exit programs, and the runner's
# FAILED lines; a case or exit program it doesn't name passed. Unity's timing
# suffix ` (N ms)` is dropped from failure messages so that runs compare.
summary=$(grep -E '^[0-9]+ cases in [0-9]+ files: ' "$T/run.log" | tail -n 1) ||
	die "the runner reported no summary (status $status)"
$run "$suite" -l | tr -d '\r' | sed -n 's#^tests/native/\([^:]*:..*\)$#\1#p' | LC_ALL=C sort -u >"$T/cases.txt"
for program in "$exit_programs"/*; do
	[ -f "$program" ] && [ -x "$program" ] || continue
	# The linker writes others beside a program of Windows'.
	[ "$SYSTEM" != Windows ] || [ "${program%.exe}" != "$program" ] || continue
	echo "exit/$(basename "$program" "$EXE").c"
done | LC_ALL=C sort >"$T/exit.txt"
listed=$(wc -l <"$T/cases.txt" | tr -d ' ')
reported=${summary%% cases in *}
[ "$listed" = "$reported" ] || die "the suite lists $listed cases and the runner reported $reported"
ignored=$(echo "$summary" | sed -n 's/.* \([0-9][0-9]*\) ignored$/\1/p')
[ "${ignored:-0}" = 0 ] || die "the runner ignored $ignored cases, which it does not name"

awk -v cases="$T/cases.txt" -v exits="$T/exit.txt" -v library="$label" -v backend="$backend" '
function escape(s) {
	gsub(/\\/, "\\\\", s)
	gsub(/"/, "\\\"", s)
	gsub(/\t/, "\\t", s)
	gsub(/\r/, "\\r", s)
	return s
}
function entry(key, last) {
	line = "    \"" escape(key) "\": "
	if (key in failed) {
		line = line "{\"outcome\": \"fail\", \"message\": \"" escape(failed[key]) "\"}"
	} else {
		line = line "{\"outcome\": \"pass\"}"
	}
	print line (last ? "" : ",")
}
/^FAILED: / {
	rest = substr($0, 9)
	if (match(rest, /^abi\/[^:]+:[A-Za-z0-9_]+: /) || match(rest, /^exit\/[^:]+\.c: /)) {
		key = substr(rest, 1, RLENGTH - 2)
		message = substr(rest, RLENGTH + 1)
	} else if (match(rest, /^(abi\/[^:]+:[A-Za-z0-9_]+|exit\/[^:]+\.c):?$/)) {
		key = rest
		sub(/:$/, "", key)
		message = ""
	} else {
		next
	}
	sub(/ \([0-9]+ ms\)$/, "", message)
	failed[key] = message
}
END {
	n = 0
	while ((getline key < cases) > 0) all[++n] = key
	m = 0
	while ((getline key < exits) > 0) programs[++m] = key
	case_failures = 0
	for (i = 1; i <= n; i++) if (all[i] in failed) case_failures++
	exit_failures = 0
	for (i = 1; i <= m; i++) if (programs[i] in failed) exit_failures++
	print "{"
	print "  \"suite\": \"tools/c-abi-test\","
	print "  \"backend\": \"" backend "\","
	print "  \"library\": \"" library "\","
	print "  \"cases_total\": " n ","
	print "  \"cases_passed\": " (n - case_failures) ","
	print "  \"cases_failed\": " case_failures ","
	print "  \"exit_programs_total\": " m ","
	print "  \"exit_programs_passed\": " (m - exit_failures) ","
	print "  \"exit_programs_failed\": " exit_failures ","
	print "  \"cases\": {"
	for (i = 1; i <= n; i++) entry(all[i], i == n)
	print "  },"
	print "  \"exit_programs\": {"
	for (i = 1; i <= m; i++) entry(programs[i], i == m)
	print "  }"
	print "}"
}' "$T/run.log" >"$T/outcomes.json"

if [ -n "$record" ]; then
	mkdir -p "$(dirname "$record")"
	cp "$T/outcomes.json" "$record"
	echo "recorded $record"
fi
if [ -z "$compare" ]; then
	exit "$status"
fi

# `<key> <outcome>` for each case and exit program of a recorded run.
outcomes() {
	sed -n 's/^    "\(.*\)": {"outcome": "\([a-z]*\)".*$/\1 \2/p' "$1" | LC_ALL=C sort
}
outcomes "$compare" >"$T/expected.txt"
outcomes "$T/outcomes.json" >"$T/actual.txt"
if LC_ALL=C join -a 1 -a 2 -e missing -o 0,1.2,2.2 "$T/expected.txt" "$T/actual.txt" |
	awk '$2 != $3 {print "differs: " $1 ": expected " $2 ", got " $3; found = 1} END {exit !found}'; then
	echo "the outcomes differ from $compare"
	exit 1
fi
echo "every outcome equals $compare"
