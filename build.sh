#!/bin/sh
# Checks, tests, generates, lints, formats and builds the tree, whose root is the
# Odin collection `mln`. The mise tasks of the same names run it.
#
# usage: build.sh [--root <collection dir>] <command> [arguments]
#
#   gate                           every check of the tree, below, a line per step;
#                                  fails when any step does
#   check [pkg...]                 type-check the packages with their tests and the
#                                  vet flags, then without their tests, then for other
#                                  systems: with their tests for linux_arm64 and
#                                  windows_amd64, without them for linux_amd64, and
#                                  those of the C library, the facade and the plugins,
#                                  with what they import, for Android on arm64,
#                                  iPhones, their simulator and js_wasm64p32. Those
#                                  builds aren't linked or run
#   check-features [--list] [set...]
#                                  the check with their tests and without under each
#                                  feature set (all by default)
#   test [--gated] [--isolated] [--define NAME=VALUE]... [--run-ignored] [--verbose]
#        [--ios | --ios-app | --android] [pkg [test...]]
#                                  run the tests of one package, or of every one:
#                                  PASS or FAIL per package. A test that a feature
#                                  define compiles out is GATED and an `#[ignore]`
#                                  one SKIPPED, neither a failure; --gated runs the
#                                  gated tests, in builds with their defines, and
#                                  --run-ignored runs the ignored ones too
#   parity [--complete] [pkg...]   join the test reports to the Rust baseline: fails
#                                  on a test that is missing, extra or ends
#                                  differently, not on one a feature define compiles
#                                  out, which it counts; --complete fails on those
#                                  too
#   gen [--check]                  run the generators; --check fails on stale files
#   lint [pkg...]                  run tools/lint
#   build dylib|lib|exe <pkg> [--release] [--exports <file>] [--ios | --ios-simulator]
#                                  build the C library or a program, for iPhones or
#                                  their simulator into a directory of its own
#   build dylib|exe <pkg> [--release] [--exports <file>] --android | --android-x86-64
#                                  the same for Android on arm64 or x86-64, where a
#                                  program is a library too
#   wasm [<pkg>] [--release] [--webgl2]
#                                  build a program for browsers, below, and print its
#                                  sizes; without a package, every one of the tree
#   web [--release]                build examples/web, a map in a web page, as a directory
#                                  of static files, below
#   fmt [--check] [pkg...]         format with odinfmt; --check fails on changes
#   render-test [--ios | --ios-app | --android] [--compare <json>] [arguments]
#   expression-test [--android] [--compare <json>] [arguments]
#   c-abi-test [--android] [--build-dir <dir>] [--record <json>]
#              [--compare <json> | --no-compare] [runner arguments]  the suites, below
#   wgsl-test [--filter <part of a program's name>]
#                                  compile the shaders' WGSL in Chrome, below
#   wasm-test [--release]          run the engine as a WebAssembly module, below
#   webgpu-test [--release]        run the WebGPU backend's checks in Chrome, below
#   webgl2-test [--release]        run the GL backend's checks on Chrome's WebGL2, below
#   web-check [--release] [arguments]
#                                  compare the page of `web` with renders, in Chrome, below
#   bench --build [--layout-probe] build tools/bench and print its path
#   bench [--layout-probe] [--compare <ref>] [arguments]
#                                  build it, then run its `run` (or `compare`)
#   packages                       list the packages, lowest layer first
#
# gate runs, whatever fails on the way: check, check-features, gen --check, lint,
# fmt --check, test, test --gated, parity --complete, and expression-test,
# render-test and c-abi-test, each compared test by test with the Rust renderer's
# outcomes, and wgsl-test, which it skips where there is no Chrome, wasm and wasm-test, which
# it skips where there is no Node.js or no wasm-ld, and webgpu-test, webgl2-test and web-check,
# which need all three.
# The outcomes are macOS's, so another system skips parity and the comparisons. Linux
# compares expression-test alike, render-test with Rust's outcomes there, and c-abi-test
# with nothing, as every case is to pass. The gate draws on Metal, and on Linux on Vulkan,
# with Mesa's lavapipe, whose outcomes those are, unless VK_DRIVER_FILES names another
# driver. It builds into <out>/gate, where nothing but another gate writes, with each
# step's output in <out>/gate/logs/<step>.log and the test reports, made anew, in
# <out>/gate/reports. It also fails when a file of the collection changes meanwhile,
# as its steps then checked different trees.
# MLN_ODIN_GATE_LOCK names a file that each step holds locked, one step at a time,
# on a machine that others build on.
#
# MLN_ODIN_BUILD_JOBS is how many compilers run at once, for check, check-features, test,
# wasm and web: by default one for each core, but no more than one for each 8 GB of memory.
#
# The suites, and what each needs. A run in which no test ran fails. With
# --compare, expression-test and render-test instead pass exactly when every test
# has its outcome in a recorded run of Rust's: expression.json, and
# render-macos-metal.json, render-macos-vulkan.json, render-linux-vulkan.json,
# render-android-opengl.json or render-windows-d3d12.json, in <collection>/tools/parity/testdata/rust.
#   expression-test  the style spec's and mln-rs's expression tests through
#       tools/expression_test/main; passes when every failure is in
#       upstream/tools/expression-test/expected_failures.txt. Needs the style
#       spec's data (`mise run deps:style-spec`, which the mise task runs first).
#       Arguments: [--filter <substring>] [--verbose].
#   render-test      the render and query tests on the backend MLN_RENDER_BACKEND
#       names, metal (macOS's default), d3d12 (Windows'), vulkan (elsewhere's), or gl
#       (OpenGL ES, on Linux and Android) or gl-desktop (OpenGL, on Linux), through
#       tools/render_test/main with <system>-<backend>.json of
#       upstream/tools/render-test/manifests unless --manifest names another. Needs
#       the style spec's data, a device of the backend, and `--output <dir>`. Vulkan
#       runs under its validation layer where that is installed, on macOS Homebrew's
#       (vulkan-loader, molten-vk and vulkan-validationlayers), and an error of the
#       layer ends the run (MLN_VULKAN_VALIDATION=log only logs it, and off leaves the
#       layer out). Arguments: the runner's,
#       such as `--filter <regex> --jobs 0`, whose paths are relative to
#       upstream/tools/render-test; `--self-check`, which only compares each
#       expected image with itself, needs no device.
#   c-abi-test       the C and C++ cases and exit programs of
#       upstream/tools/c-abi-test against this tree's dylib on Metal, compared case
#       by case with the Rust library's outcomes, c-abi.json beside those two: a
#       difference fails it, a case both libraries fail does not. On Vulkan, on Linux or
#       with MLN_RENDER_BACKEND=vulkan, and on OpenGL, on Linux or Android with
#       MLN_RENDER_BACKEND=gl, compared with nothing: any failure fails it. Needs CMake
#       3.25, a C23 and C++23 compiler, the Vulkan headers and loader (`mise
#       bootstrap packages apply`), and the network for CMake's first configure,
#       which fetches Unity. For Android the NDK has all but CMake.
#
# With --ios, test and render-test build for the iOS simulator and run there, the render
# suite with ios-metal.json, and with --ios-app they run inside an app in its foreground, as an
# iPhone would have them, one program at a time (tools/ios_test_host/main_darwin.odin); that app has no
# program that a test or the suite could start again, so the suite takes no --jobs. MLN_IOS_SIMULATOR names the simulator, by
# default one called mln-odin, which is made when it is missing and stays booted. The
# reports go to <out>/ios. Building for iOS needs Xcode, which xcode-select or
# DEVELOPER_DIR names, not only its command line tools.
#
# With --android, test, render-test, expression-test and c-abi-test build for Android and run on
# a device in the process of a Java VM, as an app's code does (tools/android_test_host), the render
# suite with android-vulkan.json, or with MLN_RENDER_BACKEND=gl android-opengl.json, and the C
# ABI suite on the same backend. MLN_ANDROID_DEVICE names the device as adb does; by default
# it is an emulator called mln-odin, which is made when it is missing and stays running. The
# files that the tests read are copied to the device, and the reports go to <out>/android.
# Building for Android needs the SDK of ANDROID_HOME, by default Android Studio's, with the
# NDK, and the tests its build-tools and platform-tools and a JDK on PATH.
#
# wgsl-test compiles the WGSL of every program, the engine's, the built-in layers'
# and the plugins', in each variant that a layer draws with, and makes a pipeline
# of it, in the WebGPU of a headless Chrome or Chromium, through
# tools/wgsl_test/main. Any message of the compiler fails it. MLN_CHROME names the
# browser's program; without it, one that is installed or that Playwright
# downloaded is used.
#
# wasm builds <out>/debug/<name>.wasm, or with --release <out>/release/<name>.wasm, for
# js_wasm64p32: one thread, whose event loop runs the engine's queues, and no offline
# database. The program draws with WebGPU, or with --webgl2, which builds
# <name>-webgl2.wasm, with WebGL2. It needs LLVM's wasm-ld, 20 or later: MLN_WASM_LD's, else the one on PATH,
# Homebrew's or that of a Rust toolchain. A release build leaves out assertions and goes
# through Binaryen's wasm-opt, which must be on PATH. sys/web/module.js instantiates a
# module, with the imports of engine/web.js.
#
# web puts what a server of static files needs for that page into <out>/debug/web, or with
# --release <out>/release/web: the modules of `wasm examples/web`, for WebGPU and for
# WebGL2, of which a browser loads one, the page's files, the scripts that the modules need,
# and the catalog of styles.
#
# wasm-test builds tools/wasm_test and runs its checks in Node.js 22 or later (MLN_NODE
# names its program), then in a Web Worker of the headless Chrome that wgsl-test would
# use, which it skips where there is none.
#
# webgpu-test builds tools/webgpu_test and runs its checks in a Web Worker of that
# Chrome, on its WebGPU: the conformance checks that the other backends' tests run, and
# that a backend lets go of every JavaScript value. Then maps draw still images there, into
# a texture and on a canvas, which must match those that this system's own backend draws,
# within the render tests' default tolerance. And views of the style spec's test assets
# must have the same pixels whether the map's thread lays out their tiles or tile workers
# do, in one Web Worker or several, some of which fail. The browser must have JavaScript
# Promise Integration, as Chrome does from version 137, for the checks that wait.
#
# webgl2-test does the same with tools/webgl2_test and the GL backend on that Chrome's
# WebGL2, whose maps also draw after the browser lost their canvas's context and restored it.
#
# web-check builds examples/web and opens it in that Chrome, without a network, on views
# of the render suite, drawing with WebGPU and then with WebGL2. Each frame, read back in
# the page, must match the render of the same view on the backend MLN_RENDER_BACKEND names,
# by the render tests' comparison; <out>/web-check has the frames, and the images of those
# that don't. It needs the style spec's data. Arguments: [--backend webgpu|webgl2]
# [--filter <pattern>] [--gpu] [--verbose], which examples/web/check/check.js describes.
#
# A package is a directory under the collection holding .odin files (dot
# directories, testdata/, target/ and upstream/ are skipped), named by its path
# there (`engine`, `ffi/c`). Packages run in the order of their layer: packages.json's when it
# lists them (MLN_ODIN_PACKAGES_JSON, by default <collection>/packages.json),
# else 1 + the highest layer they import. The collection defaults to this
# script's directory. The generators, tests and suites read files of mln-rs, the
# Rust renderer, from <collection>/upstream. Artifacts and test reports go to
# MLN_ODIN_OUT (default <collection>/target); ODIN names the compiler (default: odin
# on PATH). gen and the tests of tools/unicode_tables read the Unicode Character Database
# from MLN_UCD_DIR (default <collection>/target/ucd, where a missing file is
# downloaded). The test command needs python3, for tools/test_runner
# (MLN_ODIN_TEST_RUNNER names another copy of its test_runner.py). parity reads
# the recorded outcomes from MLN_ODIN_BASELINES (default
# <collection>/tools/parity/testdata/rust/nextest) and the names of the tests from
# MLN_ODIN_NAMES (default <collection>/names.tsv). Tests and render-test draw on
# the backend MLN_RENDER_BACKEND names (default metal, on Linux and Android vulkan and on Windows d3d12). On macOS a
# test that finds no Metal device fails, and render-test and c-abi-test refuse to start;
# MLN_REQUIRE_METAL=0 lets the tests pass unrun and the suites start.
set -eu

SYSTEM=$(uname -s) # Darwin, Linux, Windows
EXE=""             # what a program's file name ends in
STACK_FLAG=""      # the first thread's stack, 8 MiB elsewhere
case $SYSTEM in
MINGW* | MSYS*)
	SYSTEM=Windows
	EXE=.exe
	STACK_FLAG=-extra-linker-flags:/STACK:8388608
	# Every path here is one that the compiler reads too, `C:/a/b`, so the shell must not
	# rewrite the arguments of other systems' programs.
	export MSYS2_ARG_CONV_EXCL='*'
	;;
esac

# The absolute path of a directory.
absolute() {
	if [ "$SYSTEM" = Windows ]; then
		(cd "$1" && pwd -W)
	else
		(cd "$1" && pwd)
	fi
}

if [ "${1:-}" = --root ]; then
	[ $# -ge 2 ] || { echo "build.sh: --root needs a directory" >&2; exit 2; }
	COLL=$(absolute "$2")
	shift 2
else
	COLL=$(absolute "$(dirname "$0")")
fi
# The files of mln-rs that the tree reads (README.md there).
UPSTREAM=$COLL/upstream
SELF=$(absolute "$(dirname "$0")")/$(basename "$0")
OUT=${MLN_ODIN_OUT:-$COLL/target}
[ "$SYSTEM" != Windows ] || OUT=$(cygpath -m "$OUT")
ODIN=${ODIN:-odin}
COLLFLAG=-collection:mln=$COLL
VET="-vet -strict-style -vet-tabs -warnings-as-errors -vet-atomic-access -vet-nil-deref -vet-uninitialized"
DIAG="-error-pos-style:unix -terse-errors -max-error-count:10000"

# The defines that a package's own Cargo.toml fixes for every build of it:
# tools/render-test turns on mln_engine's `testing` and its Vulkan backend beside
# Metal, tools/bench its `bench`.
# tools/wgsl_test compiles the programs' WGSL and the tests of backends/d3d12 their
# HLSL and of backends/gl their GLSL ES, those of the conformance layer types too, which
# other builds for this system leave out. The tests of the Vulkan modules, those layer
# types' too, read them and the GLSL that they compile from, and tools/spirv compiles
# them, so it doesn't load those that are there.
# Every command that checks, tests or builds the package passes them.
package_defines() {
	apple=""
	if [ "$SYSTEM" = Darwin ] && [ -z "$ANDROID_DEVICE" ]; then apple=1; fi
	case $1 in
	# Their golden files name the Metal source of each program, which other systems
	# leave out, and no other language's.
	plugins/*/*) ;;
	plugins/* | examples/custom_layer)
		[ -n "$apple" ] || echo "MLN_GFX_MSL=true MLN_GFX_SPIRV=false MLN_GFX_HLSL=false MLN_GFX_GLSL_ES=false"
		;;
	engine | builtins) [ -n "$apple" ] || echo "MLN_GFX_MSL=true" ;;
	tools/render_test | tools/render_test/*)
		echo "MLN_TESTING=true MLN_ENGINE_VULKAN=true MLN_GFX_SPIRV=true MLN_ENGINE_MLT_V2=true"
		;;
	# On macOS it draws with Vulkan too, where MLN_RENDER_BACKEND says so.
	tools/bench) echo "MLN_BENCH=true${apple:+ MLN_ENGINE_VULKAN=true MLN_GFX_SPIRV=true}" ;;
	tools/wasm_test) echo "MLN_TESTING=true" ;;
	tools/wgsl_test | tools/wgsl_test/*) echo "MLN_GFX_WGSL=true MLN_BUILTINS_GPU_CONFORMANCE=true" ;;
	tools/webgpu_test | tools/webgl2_test) echo "MLN_TESTING=true MLN_BUILTINS_GPU_CONFORMANCE=true" ;;
	backends/d3d12/tests/unit) echo "MLN_GFX_HLSL=true MLN_BUILTINS_GPU_CONFORMANCE=true" ;;
	backends/gl) echo "MLN_GFX_GLSL_ES=true" ;;
	backends/gl/tests/*) echo "MLN_GFX_GLSL_ES=true MLN_BUILTINS_GPU_CONFORMANCE=true" ;;
	backends/glsl/tests/*) echo "MLN_GFX_GLSL=true MLN_GFX_SPIRV=true" ;;
	backends/vulkan/tests/*) echo "MLN_GFX_GLSL=true MLN_GFX_SPIRV=true MLN_BUILTINS_GPU_CONFORMANCE=true" ;;
	tools/spirv) echo "MLN_GFX_GLSL=true MLN_GFX_GLSL_ES=true MLN_GFX_SPIRV=false MLN_BUILTINS_GPU_CONFORMANCE=true" ;;
	esac
}

# The same as `-define:` flags for a build of the package, whose program may read
# only some of them.
package_define_flags() {
	[ -z "$(package_defines "$1")" ] || printf ' -ignore-unused-defineables'
	for d in $(package_defines "$1"); do printf ' -define:%s' "$d"; done
}

# The Rust renderer's recorded outcomes (README.md there).
RUST_OUTCOMES=$COLL/tools/parity/testdata/rust

T=$(absolute "$(mktemp -d "${TMPDIR:-/tmp}/mln-odin.XXXXXX")")
trap 'rm -rf "$T"' EXIT
trap 'exit 130' INT TERM

die() {
	echo "build.sh: $*" >&2
	exit 1
}

# Exits non-zero, naming the tool that a command needs and does not have yet.
not_available() {
	echo "build.sh $1: not available yet: $2" >&2
	exit 1
}

# Makes a test that finds no Metal device fail on macOS (testkit.require_metal, which
# otherwise lets it pass unrun), unless MLN_REQUIRE_METAL says 0.
require_metal() {
	[ "$SYSTEM" = Darwin ] || return 0
	export MLN_REQUIRE_METAL="${MLN_REQUIRE_METAL:-1}"
	[ "$MLN_REQUIRE_METAL" != 0 ] ||
		echo "$1: note: MLN_REQUIRE_METAL=0: a test that finds no Metal device passes without running" >&2
}

# require_metal, for a suite whose programs are not testkit's: exits where the machine
# has no Metal device, without which every ignored test of the render suite, say, still
# passes.
require_metal_device() {
	require_metal "$1"
	[ "${MLN_REQUIRE_METAL:-0}" != 0 ] || return 0
	command -v python3 >/dev/null 2>&1 || not_available "$1" "no python3, which looks for the Metal device"
	python3 -I -c '
import ctypes, sys
ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
create = ctypes.CDLL("/System/Library/Frameworks/Metal.framework/Metal").MTLCreateSystemDefaultDevice
create.restype = ctypes.c_void_p
sys.exit(0 if create() else 1)' || die "$1: this machine has no Metal device (MLN_REQUIRE_METAL=0 runs it all the same)"
}

need_odin() {
	command -v "$ODIN" >/dev/null 2>&1 || die "no Odin compiler: put odin on PATH (mise install) or set ODIN"
}

# ---------------------------------------------------------------------------
# Packages

# Every package directory, relative to the collection, unordered.
find_packages() {
	find -H "$COLL" -mindepth 1 \( -name '.*' -o -name testdata -o -path "$COLL/target" -o -path "$COLL/upstream" \) -prune -o -type f -name '*.odin' -print |
		sed 's#/[^/]*$##' | sort -u | sed "s#^$COLL/##" | grep -v "^$COLL\$" || true
}

# `J <pkg> <layer>` for each entry of packages.json.
packages_json_layers() {
	json=${MLN_ODIN_PACKAGES_JSON:-$COLL/packages.json}
	[ -f "$json" ] || return 0
	awk '{
		s = $0
		while (1) {
			a = match(s, /"dir"[ \t]*:[ \t]*"[^"]*"/); ra = RSTART; la = RLENGTH
			b = match(s, /"layer"[ \t]*:[ \t]*[0-9]+/); rb = RSTART; lb = RLENGTH
			if (!a && !b) break
			if (a && (!b || ra < rb)) {
				t = substr(s, ra, la); sub(/^"dir"[ \t]*:[ \t]*"/, "", t); sub(/"$/, "", t)
				cur = t; s = substr(s, ra + la)
			} else {
				t = substr(s, rb, lb); sub(/^"layer"[ \t]*:[ \t]*/, "", t)
				if (cur != "") { print "J", cur, t; cur = "" }
				s = substr(s, rb + lb)
			}
		}
	}' "$json"
}

# Every package, one per line, lowest layer first.
all_packages() {
	{
		packages_json_layers
		for p in $(find_packages); do
			echo "P $p"
			grep -ho '"mln:[^"]*"' "$COLL/$p"/*.odin 2>/dev/null | sed 's/^"mln:\(.*\)"$/\1/' |
				sort -u | sed "s#^#E $p #"
		done
	} | awk '
		$1 == "J" { json[$2] = $3; next }
		$1 == "P" { pkg[$2] = 1; order[++n] = $2; next }
		$1 == "E" { edges[$2] = edges[$2] " " $3 }
		function layer(p,    deps, k, i, l, best) {
			if (p in done) return done[p]
			if (p in json) return done[p] = json[p]
			if (p in visiting) return 0
			visiting[p] = 1
			best = 0
			k = split(edges[p], deps, " ")
			for (i = 1; i <= k; i++) {
				if (!(deps[i] in pkg) || deps[i] == p) continue
				l = layer(deps[i]) + 1
				if (l > best) best = l
			}
			return done[p] = best
		}
		END { for (i = 1; i <= n; i++) print layer(order[i]), order[i] }
	' | sort -k1,1n -k2,2 | awk '{ print $2 }'
}

# The package an argument names: `engine`, `./engine/` or a path.
resolve_package() {
	a=${1%/}
	case $a in
	"$COLL"/*) a=${a#"$COLL"/} ;;
	/* | [A-Za-z]:*) die "$1 is not under the collection $COLL" ;;
	esac
	a=${a#./}
	[ -d "$COLL/$a" ] || die "no package $1 under $COLL"
	ls "$COLL/$a"/*.odin >/dev/null 2>&1 || die "$1 has no .odin files"
	echo "$a"
}

# The packages that arguments name, in layer order; every package without arguments.
packages_from_args() {
	if [ $# -eq 0 ]; then
		all_packages
		return
	fi
	want=" "
	for a in "$@"; do
		want="$want$(resolve_package "$a") "
	done
	for p in $(all_packages); do
		case $want in *" $p "*) echo "$p" ;; esac
	done
}

package_clause() {
	sed -n 's/^package[[:space:]]\{1,\}\([A-Za-z0-9_]*\).*/\1/p' "$COLL/$1"/*.odin | head -n 1
}

has_tests() {
	grep -qE '^[[:space:]]*@[(]test[)]' "$COLL/$1"/*.odin 2>/dev/null
}

is_test_package() {
	case /$1/ in */tests/*) return 0 ;; esac
	return 1
}

# ---------------------------------------------------------------------------
# check

# Runs the compiler, and once more if a signal ended it: this compiler now and then crashes in its
# parser threads on sources it accepts the next time.
compiler_once_more() {
	"$@" && return 0
	crashed=$?
	[ "$crashed" -ge 128 ] || return "$crashed"
	echo "build.sh: the compiler ended with signal $((crashed - 128)); running it once more" >&2
	"$@"
}

# A run of the compiler checks a package and all that it imports, in a test build with the
# `#+test` files of each. So the runs are of files that import the packages, as many as one
# program can have.
# There are two kinds of run, which ODIN_TEST tells apart too. LIBRARIES, without the tests,
# finds a name that only a `when ODIN_TEST` block declares, and a branch that only other builds
# take.
TESTS="build -build-mode:test -internal-ignore-llvm-build -ignore-unused-defineables $VET"
LIBRARIES="check -no-entry-point -ignore-unused-defineables"
# An import that only a generic proc uses reads as unused without the tests, so -vet's other
# parts stand in for it.
LIBRARIES_VET=$(echo "$VET" | sed 's/^-vet /-vet-cast -vet-shadowing -vet-unused-variables -vet-using-stmt -vet-when-shadowing /')

runs=0 # how many are queued

# queue_runs <title> <mark> <defines> <flags>: queues the runs that check the packages of
# standard input, `<package> <its name in Odin> <its own defines>...` (package_table), with the
# defines, which prevail over a package's own, and the flags, TESTS or LIBRARIES and more. The
# mark is how the list of failures names a package, `%s@linux_arm64` say.
# The packages that have defines of their own (package_defines) share a run, with all that any
# of them turns on, unless `exactly` is set: then those with the same ones do, and with no other.
exactly=""
queue_runs() {
	mkdir -p "$T/runs"
	runs=$(awk -v title="$1" -v mark="$2" -v defines=" $3" -v flags="$4" -v dir="$T/runs/" -v n="$runs" \
		-v exactly="$exactly" '
		function put(run, what, text) {
			print text >(dir run "." what)
			close(dir run "." what)
		}
		{
			own = ""
			for (i = 3; i <= NF; i++) {
				name = $i; sub(/=.*/, "=", name)
				if (index(defines, " " name) || (!exactly && $i !~ /=true$/)) continue
				own = own " " $i
				if (!exactly && !($i in on)) { on[$i]; every = every " " $i }
			}
			# Its tests import packages of its testdata/ with the names of the tree'\''s own,
			# and a program has one package of a name. This example exports the name that
			# dynamic_test_plugin does.
			alone = $1 == "tools/derive_gen" || $1 == "ffi/plugin_c/examples/vector_sprites"
			key = alone ? $1 : exactly ? own : own != ""
			if (!(key in run)) { run[key] = ++n; given[n] = own }
			r = run[key]
			size[r]++; last[r] = $1
			imports[r] = imports[r] "import _ \"mln:" $1 "\"\n"
			names[r] = names[r] "," $2
		}
		END {
			# A test build has to have a test in the package that it is of.
			if (flags ~ /-build-mode:test/) test = "import \"core:testing\"\n@(test) none :: proc(_: ^testing.T) {}"
			for (r in given) {
				if (!exactly && given[r] != "") given[r] = every
				put(r, "odin", "package check_root\n" imports[r] test)
				all = ""
				k = split(defines given[r], each, " ")
				for (i = 1; i <= k; i++) all = all " -define:" each[i]
				put(r, "flags", flags all " -vet-packages:" substr(names[r], 2))
				put(r, "title", "== " title ": " (size[r] == 1 ? last[r] : size[r] " packages") \
					(given[r] == "" ? "" : " with" given[r]))
				put(r, "mark", mark)
			}
			print n + 0
		}
	')
}

# `<package> <its name in Odin> <its own defines>...` for each package.
package_table() {
	for p in "$@"; do echo "$p $(package_clause "$p") $(package_defines "$p")"; done
}

# check_run <n>: runs a queued one, for its diagnostics in <n>.log and its status in <n>.status.
check_run() {
	run=$T/runs/$1
	# shellcheck disable=SC2046
	set -- $(cat "$run.flags")
	kind=$1
	shift
	[ "$kind" = check ] || set -- "$@" "-out:$run.out"
	rc=0
	# For Android, Odin asks for its SDK and NDK, which a check doesn't read.
	# shellcheck disable=SC2086
	ODIN_ANDROID_SDK=/ ODIN_ANDROID_NDK=/ \
		compiler_once_more "$ODIN" "$kind" "$run.odin" -file "$COLLFLAG" $DIAG "$@" >"$run.log" 2>&1 || rc=$?
	echo "$rc" >"$run.status"
}

# Runs what is queued, prints the diagnostics in the queue's order and adds the packages that
# have an error to `failed`.
check_queued() {
	in_parallel "$(build_jobs)" "$runs" check_run
	n=0
	while [ "$n" -lt "$runs" ]; do
		n=$((n + 1))
		cat "$T/runs/$n.title"
		grep -v 'LLVM object generation has been ignored' "$T/runs/$n.log" || true
		[ "$(cat "$T/runs/$n.status")" != 0 ] || continue
		at=$(sed -n "s#^$COLL/\(.*\)/[^/]*:[0-9]*:[0-9]*: .*#\1#p" "$T/runs/$n.log" | sort -u)
		for p in ${at:-(no-package)}; do
			p=$(sed "s#%s#$p#" "$T/runs/$n.mark")
			case " $failed " in *" $p "*) ;; *) failed="$failed $p" ;; esac
		done
	done
}

# How many compilers run at once (MLN_ODIN_BUILD_JOBS above). One that checks everything takes
# those 8 GB.
build_jobs() {
	if [ -n "${MLN_ODIN_BUILD_JOBS:-}" ]; then
		echo "$MLN_ODIN_BUILD_JOBS"
		return
	fi
	{
		getconf _NPROCESSORS_ONLN
		if [ "$SYSTEM" = Darwin ]; then
			echo $(($(sysctl -n hw.memsize) / 8000000000))
		else
			awk '$1 == "MemTotal:" { print int($2 / 8000000) }' /proc/meminfo
		fi
	} | awk 'NR == 1 || $1 < jobs { jobs = $1 } END { print (jobs < 1 ? 1 : jobs) }'
}

# in_parallel <jobs> <n> <command>...: runs `<command> 1` to `<command> <n>`, so many at a time.
in_parallel() {
	jobs=$1 of=$2
	shift 2
	rm -rf "$T/taken"
	mkdir "$T/taken"
	while [ "$jobs" -gt 0 ]; do
		jobs=$((jobs - 1))
		(
			n=0
			while [ "$n" -lt "$of" ]; do
				n=$((n + 1))
				! mkdir "$T/taken/$n" 2>/dev/null || "$@" "$n"
			done
		) &
	done
	wait
}

# `<package> <package it imports>`, from the files that are not tests.
library_imports() {
	for p in $(find_packages); do printf '%s\n' "$COLL/$p"/*.odin; done | xargs awk -v root="$COLL/" '
		FNR == 1 { test = 0; p = substr(FILENAME, length(root) + 1); sub(/\/[^\/]*$/, "", p) }
		/^#\+test/ { test = 1 }
		!test && /^(@\(require\) )?import .*"mln:/ {
			sub(/^.*"mln:/, ""); sub(/".*$/, "")
			if (!((p, $0) in seen)) { seen[p, $0]; print p, $0 }
		}
	'
}

# The packages that a build of the C library, the facade or a plugin has.
product_packages() {
	library_imports | awk '
		{ edges[$1] = edges[$1] " " $2; seen[$1]; seen[$2] }
		function visit(p,    deps, k, i) {
			if (p in done) return
			done[p] = 1
			print p
			k = split(edges[p], deps, " ")
			for (i = 1; i <= k; i++) visit(deps[i])
		}
		END { for (p in seen) if (p ~ /^(facade|ffi\/c|ffi\/plugin_c|plugins\/[^\/]*)$/) visit(p) }
	'
}

# queue_check <prefix> <pkg>...: queues the check of the packages for this machine and for the
# systems that are not its own. The prefix begins each mark.
queue_check() {
	prefix=$1
	shift
	package_table "$@" >"$T/packages"
	exactly=1
	queue_runs "with tests" "$prefix%s" "" "$TESTS" <"$T/packages"
	exactly=""
	queue_runs "without tests" "$prefix%s(library)" "" "$LIBRARIES $LIBRARIES_VET" <"$T/packages"
	queue_runs "linux_arm64, with tests" "$prefix%s@linux_arm64" "" "$TESTS -target:linux_arm64" <"$T/packages"
	# A build for Windows takes the directory of its SDK, which only linking looks into.
	[ "$SYSTEM" = Windows ] ||
		queue_runs "windows_amd64, with tests" "$prefix%s@windows_amd64" "" \
			"$TESTS -target:windows_amd64 -windows-sdk-root:/" <"$T/packages"
	queue_runs linux_amd64 "$prefix%s@linux_amd64" "" "$LIBRARIES -strict-style -target:linux_amd64" <"$T/packages"
	product_packages >"$T/product"
	awk 'NR == FNR { product[$1]; next } $1 in product' "$T/product" "$T/packages" >"$T/products"
	for target in linux_arm64_android darwin_arm64_iphone darwin_arm64_iphonesimulator; do
		queue_runs "$target" "$prefix%s@$target" "" \
			"$LIBRARIES -strict-style -target:${target%_*} -subtarget:${target##*_}" <"$T/products"
	done
	grep '^tools/wasm_test \|^examples/web ' "$T/packages" >>"$T/products" || true
	queue_runs js_wasm64p32 "$prefix%s@js_wasm64p32" "" "$LIBRARIES -strict-style -target:js_wasm64p32" <"$T/products"
	# The browser's builds draw with one of its two backends.
	grep '^examples/web ' "$T/packages" >"$T/products" || true
	queue_runs "js_wasm64p32 with WebGL2" "$prefix%s@js_wasm64p32" "$WEBGL2_DEFINES" \
		"$LIBRARIES -strict-style -target:js_wasm64p32" <"$T/products"
}

cmd_check() {
	need_odin
	pkgs=$(packages_from_args "$@")
	[ -n "$pkgs" ] || die "check: no packages under $COLL"
	failed=""
	# shellcheck disable=SC2086
	queue_check "" $pkgs
	check_queued
	if [ -n "$failed" ]; then
		echo "check failed:$failed" >&2
		return 1
	fi
	echo "check: $(echo "$pkgs" | wc -l | tr -d ' ') packages clean, with their tests and without," \
		"and for Linux, Windows, Android, iOS and js_wasm64p32, in $runs runs of the compiler"
}

# ---------------------------------------------------------------------------
# check-features

# Feature sets: `<name> <NAME=VALUE>...`. The defines are the Cargo features'
# (MLN_<CRATE>_<FEATURE>, read by the crate that declares the
# feature); `default` is the C library's default features.
feature_sets() {
	layers="BACKGROUND CIRCLE COLOR_RELIEF FILL FILL_EXTRUSION HEATMAP HILLSHADE LINE RASTER SYMBOL"
	echo "default"
	# `--no-default-features --features metal`, Rust CI's clippy set.
	printf 'no-default-features MLN_STYLE_LOCALE=false MLN_STYLE_SPATIAL_EXPRESSIONS=false MLN_ENGINE_PMTILES=false MLN_ENGINE_MVT=false MLN_ENGINE_MLT=false MLN_ENGINE_SQLITE_CACHE=false'
	printf ' MLN_ENGINE_FONT_FACE_SHAPER=false MLN_ENGINE_SYSTEM_FONTS=false'
	for l in $layers; do printf ' MLN_BUILTINS_LAYER_%s=false' "$l"; done
	printf ' MLN_BUILTINS_FILL_EXTRUSION_ROOF=false MLN_BUILTINS_VIDEO=false MLN_FFI_C_PLUGINS=false\n'
	echo "no-sqlite-cache MLN_ENGINE_SQLITE_CACHE=false"
	echo "vulkan MLN_ENGINE_VULKAN=true MLN_GFX_SPIRV=true"
	echo "memory-cache MLN_ENGINE_MEMORY_CACHE=true"
	echo "no-locale MLN_STYLE_LOCALE=false"
	echo "no-spatial-expressions MLN_STYLE_SPATIAL_EXPRESSIONS=false"
	echo "no-pmtiles MLN_ENGINE_PMTILES=false"
	# Each vector tile decoder alone: Rust's `--no-default-features --features mvt` and `mlt`.
	echo "no-mvt MLN_ENGINE_MVT=false"
	echo "no-mlt MLN_ENGINE_MLT=false"
	echo "mlt-v2 MLN_ENGINE_MLT_V2=true"
	for l in $layers; do
		echo "no-layer-$(echo "$l" | tr 'A-Z_' 'a-z-') MLN_BUILTINS_LAYER_$l=false"
	done
	echo "no-fill-extrusion-roof MLN_BUILTINS_FILL_EXTRUSION_ROOF=false"
	# With the other defines that are off by default: the benchmarks', the shading
	# languages of the other backends and Type 1 fonts.
	printf 'testing-bench MLN_TESTING=true MLN_BENCH=true MLN_BENCH_FIXED_HASH=true MLN_BENCH_LAYOUT_PROBE=true'
	for l in GLSL GLSL_ES HLSL SPIRV WGSL; do printf ' MLN_GFX_%s=true' "$l"; done
	printf ' MLN_READ_FONTS_TYPE1=true\n'
}

# The defines that no feature set gives, and why nothing is unchecked for it.
# check-features fails on a define of the tree that is neither here nor in a set.
UNCHECKED_DEFINES="
MLN_BUILTINS_GPU_CONFORMANCE on in a test build of every layer, off in one without a layer
MLN_ENGINE_D3D12 on is what Windows builds, and only Windows has it
MLN_ENGINE_GL on is what Linux and the browser with WebGL2 build, and only they have it
MLN_ENGINE_METAL off is what Linux builds, which has no Metal
MLN_ENGINE_STUB_FILE_SOURCE its code is in every test build
MLN_ENGINE_WEBGPU off is what every system builds but a browser with WebGPU
MLN_GFX_MSL off is what Linux builds, but for the packages that package_defines names
MLN_STYLE_DSL its code is in every test build
MLN_BENCH_HARNESS a string that no when reads
MLN_GOLDEN_BITS a setting of a test run
MLN_RUN_IGNORED a setting of a test run that no when reads
MLN_TEST_HANG_SECONDS a setting of a test run that no when reads
MLN_TEST_HOST_MAIN on in the test programs that run on Android, and in nothing else
"

# expect_read <name> <define>...: the defines of that name must be among $T/defines.
expect_read() {
	name=$1
	shift
	for d in "$@"; do
		! grep -qx "${d%%=*}" "$T/defines" || continue
		echo "$name: no package reads $d"
		failed="$failed $name:(unread-defines)"
	done
}

cmd_check_features() {
	need_odin
	if [ "${1:-}" = --list ]; then
		feature_sets
		return 0
	fi
	feature_sets >"$T/sets"
	for s in "$@"; do
		awk -v s="$s" '$1 == s { f = 1 } END { exit !f }' "$T/sets" ||
			die "no feature set $s (check-features --list)"
	done
	pkgs=$(all_packages)
	[ -n "$pkgs" ] || die "check-features: no packages under $COLL"
	# The MLN_* defines that a `#config` of the tree reads, from the sources:
	# `odin -show-defineables` writes into the middle of its own lines when its output goes
	# to a file, which hides a define or glues it to a path.
	for p in $pkgs; do cat "$COLL/$p"/*.odin; done | grep -v '^[[:space:]]*//' |
		grep -o '#config([[:space:]]*MLN_[A-Z0-9_]*' | sed 's/.*[([:space:]]//' | sort -u >"$T/defines"
	failed=""
	while read -r d; do
		! grep -q " $d=" "$T/sets" || continue
		why=$(echo "$UNCHECKED_DEFINES" | sed -n "s/^$d //p")
		echo "in no feature set: $d (${why:-add it to one, or to UNCHECKED_DEFINES with the reason})"
		[ -n "$why" ] || failed="$failed (no-set):$d"
	done <"$T/defines"
	# shellcheck disable=SC2086
	package_table $pkgs >"$T/packages"
	# shellcheck disable=SC2046
	expect_read package_defines $(cut -d ' ' -f 3- "$T/packages")
	n_sets=0
	while read -r name defines; do
		if [ $# -gt 0 ]; then
			case " $* " in *" $name "*) ;; *) continue ;; esac
		fi
		n_sets=$((n_sets + 1))
		if [ "$name" = default ]; then
			# shellcheck disable=SC2086
			queue_check "$name:" $pkgs
			continue
		fi
		# shellcheck disable=SC2086
		expect_read "$name" $defines
		queue_runs "$name, with tests" "$name:%s" "$defines" "$TESTS" <"$T/packages"
		queue_runs "$name, without tests" "$name:%s(library)" "$defines" "$LIBRARIES $LIBRARIES_VET" <"$T/packages"
	done <"$T/sets"
	check_queued
	if [ -n "$failed" ]; then
		echo "check-features failed:$failed" >&2
		return 1
	fi
	echo "check-features: $n_sets feature sets clean, in $runs runs of the compiler"
}

# ---------------------------------------------------------------------------
# test

# A `harness = false` test target: a package
# under tests/ with no @(test) proc and a `main` proc, which lists and runs
# its tests through libtest's `--list`/`--exact`/`--format json` interface.
is_harness_package() {
	is_test_package "$1" || return 1
	has_tests "$1" && return 1
	grep -qE '^main[[:space:]]*::[[:space:]]*proc' "$COLL/$1"/*.odin 2>/dev/null
}

# `test [options] [pkg [test...]]`: runs each package's tests (every package
# with tests, lowest layer first, or the one named, optionally only the named
# tests or glob patterns) and prints one line per package, PASS, FAIL,
# ERROR (its tests, or a binary or example they need, did not build or
# were not run), SKIPPED or GATED (all of its tests are), OTHER OS (its tests are
# for other systems) or NO TESTS (its own runner lists none), then a total. A FAIL or
# a leak (a test that fails only on ODIN_TEST_FAIL_ON_BAD_MEMORY) is listed under
# its package, and so is each line in which a passing test says that it left
# something out (`skipped: ..`, `skipping ..`); --verbose lists every test. Fails on a
# FAIL, a leak, an ERROR or NO TESTS. A test that did not run to its end is
# counted, never as a pass:
#   GATED    a file-scope `when` over feature defines compiles it out of this
#            build; the summary names the defines that build it, read from the
#            condition, and --gated runs it with them. A test that is missing from
#            the binary for no such reason is a FAIL;
#   SKIPPED  an `#[ignore]` test (`testkit.require_ignored`).
# A whole run of a package (no test names, no --define) writes its report to
# <out>/reports/<clause>.json (removed when it did not build), which `parity`
# reads; --gated puts its results in the report in place of the gated entries.
#   --gated               run only the gated tests, of the packages that have any,
#                         in one build per set of defines they need
#   --isolated            every test in a process of its own (the default for
#                         the packages whose code runs on library threads: a
#                         fault there ends the whole binary)
#   --define NAME=VALUE   a define for the builds
#   --run-ignored         run `#[ignore]` tests too (-define:MLN_RUN_IGNORED=true)
#   --verbose             list every test
# tools/test_runner/test_runner.py does the work. At its top are the time limits,
# the isolated packages and those that run one test at a time; MLN_ODIN_TEST_JOBS
# sets how many isolated tests run at once.
cmd_test() {
	need_odin
	require_metal test
	flags="" DEFINES="" reports=$OUT/reports
	while [ $# -gt 0 ]; do
		case $1 in
		--gated | --isolated | --run-ignored | --verbose) flags="$flags $1" ;;
		--ios | --ios-app)
			ios_simulator test "$1"
			reports=$OUT/ios/reports
			;;
		--android)
			android_device test
			reports=$OUT/android/reports
			;;
		-v) flags="$flags --verbose" ;;
		--define)
			[ $# -ge 2 ] || die "--define needs NAME=VALUE"
			DEFINES="$DEFINES $2"
			shift
			;;
		--define=*) DEFINES="$DEFINES ${1#--define=}" ;;
		--) shift && break ;;
		-*) die "test: unknown option $1" ;;
		*) break ;;
		esac
		shift
	done
	if [ -n "$ANDROID_DEVICE" ]; then
		export MLN_RENDER_BACKEND="${MLN_RENDER_BACKEND:-vulkan}"
	else
		case $SYSTEM in
		Linux) export MLN_RENDER_BACKEND="${MLN_RENDER_BACKEND:-vulkan}" ;;
		Windows) export MLN_RENDER_BACKEND="${MLN_RENDER_BACKEND:-d3d12}" ;;
		esac
		[ "${MLN_RENDER_BACKEND:-}" != vulkan ] || vulkan_env
	fi
	runner=${MLN_ODIN_TEST_RUNNER:-$COLL/tools/test_runner/test_runner.py}
	[ -f "$runner" ] || not_available test "no test runner $runner"
	command -v python3 >/dev/null 2>&1 || not_available test "no python3, which runs $runner"
	if [ $# -gt 0 ]; then
		pkgs=$(resolve_package "$1")
		shift
		has_tests "$pkgs" || is_harness_package "$pkgs" || die "$pkgs has no tests"
	else
		pkgs="" untested=""
		for p in $(all_packages); do
			[ -z "$IOS_DEVICE$ANDROID_DEVICE" ] || is_device_package "$p" || continue
			if has_tests "$p" || is_harness_package "$p"; then
				pkgs="$pkgs $p"
			else
				untested="$untested $p"
			fi
		done
		[ -n "$pkgs" ] || die "test: no package under $COLL has tests"
		[ -z "$untested" ] || echo "packages without tests:$untested"
	fi
	# The compiler's own path: a version manager's shim (mise's) picks the
	# compiler by the working directory, and the runner builds from temporary ones.
	odin_bin=$ODIN
	if root=$(cd "$COLL" && "$ODIN" root 2>/dev/null); then
		root=$(printf '%s' "$root" | tr '\\' /)
		[ ! -x "${root%/}/odin$EXE" ] || odin_bin=${root%/}/odin$EXE
	fi
	case " $pkgs " in
	# Without the files its tests fail, and say what to run.
	*" tools/unicode_tables "*) ! ucd=$(ucd_dir) || export MLN_UCD_DIR="$ucd" ;;
	esac
	table=""
	for p in $(find_packages); do
		d=$(package_defines "$p")
		[ -z "$d" ] || table="$table $p:$(echo "$d" | tr ' ' ',')"
	done
	mkdir -p "$T/test"
	if [ -n "$IOS_DEVICE" ]; then
		set -- --ios-host="$IOS_HOST" --ios-linker="$IOS_LINKER" --ios="$IOS_DEVICE" $IOS_APP -- "$@"
	elif [ -n "$ANDROID_DEVICE" ]; then
		set -- --android="$ANDROID_DEVICE" --android-directory="$ANDROID_DIR" --android-adb="$ADB" \
			--android-nm="$ANDROID_TOOLS/llvm-nm" --android-flags="$(android_flags "$ANDROID_ARCH")" -- "$@"
	else
		set -- -- "$@"
	fi
	# shellcheck disable=SC2086
	python3 -I -X utf8 "$runner" --coll "$COLL" --odin "$odin_bin" --reports "$reports" --work "$T/test" \
		--defines="$DEFINES" --package-defines="$table" --packages="$pkgs" --jobs="${MLN_ODIN_TEST_JOBS:-}" --builds="$(build_jobs)" $flags "$@"
}

# ---------------------------------------------------------------------------
# gen

# Builds a tool package, with its own defines, into $T and prints the binary's path.
build_tool() {
	bin=$T/tool-$(echo "$1" | tr / _)$EXE
	# shellcheck disable=SC2046
	"$ODIN" build "$COLL/$1" "$COLLFLAG" $(package_define_flags "$1") -out:"$bin" >&2 || return 1
	echo "$bin"
}

# The UCD files tools/unicode_tables reads, `<version>/[<subdirectory>/]<name>.txt`
# one per line: those its fetch_ucd.sh downloads, from its `fetch "$1" <version>
# "<subdirectory>" <name>,<name>...` lines.
ucd_files() {
	awk '$1 == "fetch" && $2 == "\"$1\"" {
		sub_ = $4; gsub(/"/, "", sub_)
		n = split($5, names, ",")
		for (i = 1; i <= n; i++) print $3 "/" (sub_ == "" ? "" : sub_ "/") names[i] ".txt"
	}' "$COLL/tools/unicode_tables/fetch_ucd.sh"
}

# The UCD files of ucd_files that <dir> lacks (or holds empty), space-separated.
ucd_missing() {
	missing=""
	for f in $(ucd_files); do
		[ -s "$1/$f" ] || missing="$missing $f"
	done
	echo "${missing# }"
}

# The UCD directory that tools/unicode_tables reads: one directory per Unicode
# version (16.0.0/, 15.0.0/, 17.0.0/, 18.0.0/). MLN_UCD_DIR overrides the default,
# <collection>/target/ucd, which the tool's tests also read, wherever
# MLN_ODIN_OUT puts the artifacts. When the default lacks a file,
# tools/unicode_tables/fetch_ucd.sh fills it; a directory MLN_UCD_DIR names is the
# caller's, so a file it lacks fails with the command that fetches it.
ucd_dir() {
	dir=${MLN_UCD_DIR:-$COLL/target/ucd}
	fetch=$COLL/tools/unicode_tables/fetch_ucd.sh
	[ -f "$fetch" ] || {
		echo "no $fetch, which lists the UCD files" >&2
		return 1
	}
	missing=$(ucd_missing "$dir")
	if [ -n "$missing" ]; then
		if [ -n "${MLN_UCD_DIR:-}" ]; then
			echo "MLN_UCD_DIR $dir lacks $missing; run: sh $fetch $dir" >&2
			return 1
		fi
		echo "fetching the UCD files into $dir (missing: $missing)" >&2
		sh "$fetch" "$dir" >&2 || return 1
		missing=$(ucd_missing "$dir")
		if [ -n "$missing" ]; then
			echo "$dir still lacks $missing after fetch_ucd.sh" >&2
			return 1
		fi
	fi
	echo "$dir"
}

# Runs each generator: c_abi_gen, style_codegen,
# unicode_tables, derive_gen (it reads the others' output) and spirv (it is built with
# what derive_gen writes). A generator that is
# missing or fails does not stop the others: every one runs, and the command fails
# at the end naming each failure.
cmd_gen() {
	need_odin
	check=""
	case ${1:-} in
	--check) check=--check ;;
	"") ;;
	*) die "gen: unknown argument $1" ;;
	esac
	ran=0
	failed=""
	for tool in tools/c_abi_gen tools/style_codegen/main tools/unicode_tables tools/derive_gen tools/spirv; do
		if ! ls "$COLL/$tool"/*.odin >/dev/null 2>&1; then
			echo "build.sh: gen: no $COLL/$tool" >&2
			failed="$failed $tool"
			continue
		fi
		echo "== $tool $check"
		if ! bin=$(build_tool "$tool"); then
			echo "build.sh: gen: $tool does not build" >&2
			failed="$failed $tool"
			continue
		fi
		case $tool in
		tools/c_abi_gen)
			# shellcheck disable=SC2086
			set -- $check --root "$COLL" --ffi-c "$COLL/ffi/c" --plugin-abi "$COLL/ffi/plugin_abi"
			;;
		tools/style_codegen/main)
			# shellcheck disable=SC2086
			set -- --spec "$UPSTREAM/tools/style-codegen/v8.json" --out "$COLL/style" $check
			;;
		tools/unicode_tables)
			if ! ucd=$(ucd_dir); then
				echo "build.sh: gen: $tool has no UCD files to read" >&2
				failed="$failed $tool"
				continue
			fi
			# shellcheck disable=SC2086
			set -- $check --collection "$COLL" --ucd "$ucd"
			;;
		tools/derive_gen)
			# shellcheck disable=SC2086
			set -- $check -r -collection:mln="$COLL" "$COLL"
			;;
		tools/spirv)
			# shellcheck disable=SC2086
			set -- $check --root "$COLL"
			;;
		esac
		ran=$((ran + 1))
		if ! (
			# tools/spirv starts thousands of short processes, and a mise shim loads mise
			# for each: look in the shims last.
			shims=${MISE_DATA_DIR:-$HOME/.local/share/mise}/shims
			PATH=$(echo ":$PATH:" | sed -e "s#:$shims:#:#g" -e 's#^:##')$shims
			export PATH
			cd "$COLL" && "$bin" "$@"
		); then
			echo "build.sh: gen: $tool failed" >&2
			failed="$failed $tool"
		fi
	done
	[ -z "$failed" ] || die "gen: failed:$failed"
	echo "gen: $ran generators ran${check:+ (check)}"
}

# ---------------------------------------------------------------------------
# lint, parity

cmd_lint() {
	need_odin
	ls "$COLL/tools/lint"/*.odin >/dev/null 2>&1 ||
		not_available lint "no tools/lint"
	bin=$(build_tool tools/lint) || die "lint: tools/lint does not build"
	selected=$(packages_from_args "$@")
	[ -n "$selected" ] || die "lint: no packages under $COLL"
	pkgs=""
	for p in $selected; do
		pkgs="$pkgs $COLL/$p"
	done
	# shellcheck disable=SC2086
	said=$("$bin" "$COLL" $pkgs 2>&1) || {
		echo "$said"
		die "lint: failed with $(echo "$said" | grep -c 'Error: lint(' || :) findings"
	}
	echo "$said"
	echo "lint: $(echo "$selected" | wc -l | tr -d ' ') packages have no finding"
}

# `parity [--complete] [pkg...]`: tools/parity over the reports in <out>/reports,
# the outcomes of Rust's tests in RUST_OUTCOMES/nextest (MLN_ODIN_BASELINES) and
# names.tsv (MLN_ODIN_NAMES). Without packages, every package with
# tests and every package the baseline places tests in. The reports are those of
# the last whole `test` run of each package, with the last `test --gated` run's
# results in them; one older than its package's files fails the command, as it is not
# this tree's.
cmd_parity() {
	need_odin
	complete=""
	if [ "${1:-}" = --complete ]; then
		complete=-complete
		shift
	fi
	ls "$COLL/tools/parity"/*.odin >/dev/null 2>&1 || not_available parity "no tools/parity"
	baselines=${MLN_ODIN_BASELINES:-$RUST_OUTCOMES/nextest}
	names=${MLN_ODIN_NAMES:-$COLL/names.tsv}
	[ -d "$baselines" ] || not_available parity "no Rust baseline $baselines"
	[ -f "$names" ] || not_available parity "no names table $names"
	bin=$(build_tool tools/parity) || die "parity: tools/parity does not build"
	if [ $# -gt 0 ]; then
		# parity says that a package which doesn't exist is not in the collection.
		pkgs=""
		for a in "$@"; do
			if [ -d "$COLL/$a" ] || [ -d "$a" ]; then
				a=$(resolve_package "$a")
			else
				a=${a%/}
				a=${a#./}
			fi
			pkgs="$pkgs $a"
		done
		# shellcheck disable=SC2086
		set -- $pkgs
		present=$pkgs
	else
		all=""
		for p in $(all_packages); do
			if has_tests "$p" || is_harness_package "$p"; then
				all="$all $p"
			fi
		done
		# shellcheck disable=SC2086
		set -- -all $all
		present=$all
	fi
	stale=""
	for p in $present; do
		[ -d "$COLL/$p" ] || continue
		report=$OUT/reports/$(package_clause "$p").json
		[ -f "$report" ] || continue
		if [ -n "$(find "$COLL/$p" -maxdepth 1 -name '*.odin' -newer "$report" | head -n 1)" ]; then
			stale="$stale $p"
		fi
	done
	"$bin" $complete -names:"$names" -baselines:"$baselines" -reports:"$OUT/reports" "$COLL" "$@"
	[ -z "$stale" ] || die "parity: reports older than their packages' files, which build.sh test writes anew:$stale"
}

# ---------------------------------------------------------------------------
# build

# The release flags; dev builds use -o:minimal.
# One LLVM module, so that core's small procs and the bounds checks inline into their callers: a release
# artifact then takes minutes and up to 10 GB to build, and runs about a third faster.
RELEASE_FLAGS="-o:speed -use-single-module -disable-assert"
if [ "$SYSTEM" = Darwin ] && [ "$(uname -m)" = arm64 ]; then
	# The CPU Rust's aarch64-apple-darwin target assumes; without it atomics are load-exclusive loops.
	RELEASE_FLAGS="$RELEASE_FLAGS -microarch:apple-m1"
fi

# The names of an export list as this system's object files have them, where the
# generated list has macOS's, with a `_` before each.
exported_names() {
	if [ "$SYSTEM" = Darwin ] && [ -z "$ANDROID_TOOLS" ]; then
		LC_ALL=C sort -u "$1"
	else
		sed 's/^_//' "$1" | LC_ALL=C sort -u
	fi
}

# The names in a DLL's export table, one a line.
dll_exports() {
	command -v python3 >/dev/null 2>&1 || not_available build "no python3, which reads a DLL's exports"
	python3 -I - "$1" <<'PY' | tr -d '\r'
import struct
import sys

data = open(sys.argv[1], "rb").read()


def u16(at):
    return struct.unpack_from("<H", data, at)[0]


def u32(at):
    return struct.unpack_from("<I", data, at)[0]


header = u32(0x3C)  # "PE\0\0", the 20 bytes of the file header, the optional header, the sections
sections = [header + 24 + u16(header + 20) + 40 * i for i in range(u16(header + 6))]


def offset(address):
    """Where the file has what is at the address of the loaded DLL."""
    return next(address - u32(s + 12) + u32(s + 20) for s in sections if 0 <= address - u32(s + 12) < u32(s + 16))


exports = u32(header + 24 + 112)  # the first of a 64-bit image's directories
if exports:
    table = offset(exports)
    names = offset(u32(table + 32))
    for i in range(u32(table + 24)):
        name = offset(u32(names + 4 * i))
        print(data[name:data.index(0, name)].decode())
PY
}

# Fails unless the library's global symbols are exactly the export list's.
check_exports() {
	exported_names "$2" >"$T/exports.expected"
	case $1 in
	*.dll) dll_exports "$1" ;;
	*.so) ${ANDROID_TOOLS:+$ANDROID_TOOLS/llvm-}nm -D --defined-only "$1" 2>/dev/null | awk 'NF == 3 { print $3 }' ;;
	*.dylib) nm -gU "$1" 2>/dev/null | awk 'NF == 3 { print $3 }' ;;
	*) if [ "$SYSTEM" = Darwin ]; then nm -gU "$1"; else nm -g --defined-only "$1"; fi 2>/dev/null | awk 'NF == 3 { print $3 }' ;;
	esac | LC_ALL=C sort -u >"$T/exports.actual"
	if ! cmp -s "$T/exports.expected" "$T/exports.actual"; then
		echo "build.sh build: $1 does not export exactly the symbols of $2:" >&2
		diff "$T/exports.expected" "$T/exports.actual" | sed -n 's/^[<>]/  &/p' | head -n 40 >&2
		return 1
	fi
	echo "$1: exports the $(wc -l <"$T/exports.expected" | tr -d ' ') symbols of $(basename "$2")"
}

# Fails unless an archive of Windows defines every name of the export list.
check_archive() {
	exported_names "$2" >"$T/exports.expected"
	command -v python3 >/dev/null 2>&1 || not_available build "no python3, which reads a library's symbols"
	# Its first member has their number, an offset for each, and the names.
	python3 -I -c '
import struct, sys
data = open(sys.argv[1], "rb").read()
start = 8 + 60
count = struct.unpack_from(">I", data, start)[0]
print("\n".join(n.decode() for n in data[start + 4 + 4 * count:start + int(data[56:66])].split(b"\0")))' "$1" |
		tr -d '\r' | LC_ALL=C sort -u >"$T/symbols"
	missing=$(LC_ALL=C comm -23 "$T/exports.expected" "$T/symbols")
	[ -z "$missing" ] || die "build: $1 lacks:" $missing
	echo "$1: defines the $(wc -l <"$T/exports.expected" | tr -d ' ') symbols of $(basename "$2")"
}

cmd_build() {
	need_odin
	[ $# -ge 1 ] || die "build: dylib, lib or exe <pkg>"
	kind=$1
	shift
	target=""
	if [ "$kind" = exe ]; then
		[ $# -ge 1 ] || die "build exe: name a package, such as examples/desktop"
		target=$1
		shift
	fi
	profile=debug
	opt=-o:minimal
	sdk="" android="" target_flags=""
	exports=$COLL/ffi/c/exports_generated.txt
	while [ $# -gt 0 ]; do
		case $1 in
		--release)
			profile=release
			opt=$RELEASE_FLAGS
			;;
		--exports)
			[ $# -ge 2 ] || die "--exports needs a file"
			exports=$2
			shift
			;;
		--ios) sdk=iphoneos ;;
		--ios-simulator) sdk=iphonesimulator ;;
		--android) android=arm64 ;;
		--android-x86-64) android=amd64 ;;
		*) die "build: unknown argument $1" ;;
		esac
		shift
	done
	dest=$OUT/$profile
	if [ -n "$sdk" ]; then
		need_ios_sdk build $sdk
		target_flags=$(ios_flags $sdk)
		dest=$OUT/ios/$sdk/$profile
		# The iPhones of the oldest iOS have an A12 or later.
		[ $sdk != iphoneos ] || opt=$(echo "$opt" | sed 's/apple-m1/apple-a12/')
		export ODIN_CLANG_PATH="$IOS_LINKER" MLN_IOS_SDK=$sdk
	elif [ -n "$android" ]; then
		[ "$kind" != lib ] || die "build lib: the compiler makes no static library for Android"
		need_android_ndk build
		target_flags=$(android_flags $android)
		dest=$OUT/android/$android/$profile
		opt=$(echo "$opt" | sed 's/ -microarch:[a-z0-9-]*//')
	fi
	mkdir -p "$dest"
	case $kind in
	dylib)
		[ -f "$exports" ] || die "build dylib: no export list $exports (run gen)"
		how=-no-entry-point
		if [ "$SYSTEM" = Darwin ] && [ -z "$android" ]; then
			lib=$dest/libmaplibre_native_c.dylib
			link="-Wl,-exported_symbols_list,$exports -Wl,-install_name,@rpath/libmaplibre_native_c.dylib"
		elif [ "$SYSTEM" = Windows ] && [ -z "$android" ]; then
			lib=$dest/maplibre_native_c.dll
			{ echo EXPORTS && exported_names "$exports"; } >"$T/exports.def"
			link="/DEF:$T/exports.def /IMPLIB:$lib.lib"
			# The library keeps its entry point, DllMain: it starts the Odin runtime, and
			# without it global variables whose values need code stay zero. The compiler's
			# own linker writes an import library that Microsoft's can't use.
			how=-linker:msvc
		else
			lib=$dest/libmaplibre_native_c.so
			{ echo "{ global:" && exported_names "$exports" | sed 's/$/;/' && echo "local: *; };"; } >"$T/exports.map"
			link="-Wl,--version-script=$T/exports.map -Wl,-soname,libmaplibre_native_c.so"
		fi
		# With the compiler's rpath, the library's own directory, dlopen would
		# find a plugin there that the host names without a directory.
		# shellcheck disable=SC2086
		"$ODIN" build "$COLL/ffi/c" -build-mode:dll $how -no-rpath $opt $target_flags "$COLLFLAG" \
			-extra-linker-flags:"$link" -out:"$lib"
		rm -f "$lib.exp"
		check_exports "$lib" "$exports"
		;;
	lib)
		[ -f "$exports" ] || die "build lib: no export list $exports (run gen)"
		if [ "$SYSTEM" = Windows ]; then
			# Its linker can't merge objects, so what the exports call stays visible. Only
			# Microsoft's makes archives; it has the import libraries of the system in
			# them too, which name some symbols twice.
			lib=$dest/maplibre_native_c.lib
			rm -f "$lib"
			# shellcheck disable=SC2086
			"$ODIN" build "$COLL/ffi/c" -build-mode:lib -no-entry-point $opt "$COLLFLAG" -linker:msvc \
				-extra-linker-flags:"/IGNORE:4006" -out:"$lib"
			check_archive "$lib" "$exports"
			return
		fi
		lib=$dest/libmaplibre_native_c.a
		# The compiler adds to an existing archive instead of replacing it.
		rm -f "$T/raw.a" "$lib"
		# shellcheck disable=SC2086
		"$ODIN" build "$COLL/ffi/c" -build-mode:lib -no-entry-point $opt $target_flags "$COLLFLAG" -out:"$T/raw.a"
		# One relocatable object whose only globals are the exports, so the
		# runtime's symbols cannot clash with another Odin library's.
		mkdir "$T/objects"
		(
			cd "$T/objects" && ar x ../raw.a || exit
			if [ "$SYSTEM" = Darwin ]; then
				${sdk:+xcrun --sdk $sdk} ld -r -exported_symbols_list "$exports" ./*.o -o ../merged.o
			else
				exported_names "$exports" >../exports.names
				ld -r ./*.o -o ../merged.o && objcopy --keep-global-symbols=../exports.names ../merged.o
			fi
		) || die "build lib: the objects could not be merged"
		ar rcs "$lib" "$T/merged.o"
		check_exports "$lib" "$exports"
		;;
	exe)
		pkg=$(resolve_package "$target")
		name=$(basename "${pkg%/main}")$EXE
		[ -z "$android" ] || { name=$(basename "${pkg%/main}").so && target_flags="$target_flags -build-mode:dll"; }
		# shellcheck disable=SC2046,SC2086
		"$ODIN" build "$COLL/$pkg" $opt $STACK_FLAG $target_flags $(package_define_flags "$pkg") "$COLLFLAG" -out:"$dest/$name"
		BUILT=$dest/$name
		echo "$BUILT"
		;;
	*) die "build: unknown kind $kind (dylib, lib or exe <pkg>)" ;;
	esac
}

# ---------------------------------------------------------------------------
# iOS

IOS_LINKER=$COLL/tools/ios_test_host/linker
# The oldest iOS that the libraries and programs run on, the compiler's default.
IOS_MINIMUM=17.4

# Fails when Xcode's SDK for iOS that $2 names is missing.
need_ios_sdk() {
	xcrun --sdk "$2" --show-sdk-path >/dev/null 2>&1 ||
		not_available "$1" "no $2 SDK: install Xcode, and name it in DEVELOPER_DIR when xcode-select names other tools"
}

# The flags of a build for the SDK iphoneos or iphonesimulator.
ios_flags() {
	case $1 in
	iphoneos) echo "-target:darwin_arm64 -subtarget:iphone -minimum-os-version:$IOS_MINIMUM" ;;
	*) echo "-target:darwin_arm64 -subtarget:iphonesimulator -minimum-os-version:$IOS_MINIMUM" ;;
	esac
}

# Whether the package's tests run on a device: the libraries' and the suites' runners', and not
# those of the examples and of the tools that run on the machine that builds.
is_device_package() {
	case $1 in
	tools/expression_test | tools/expression_test/* | tools/render_test | tools/render_test/* | tools/image_diff) return 0 ;;
	tools/* | examples/*) return 1 ;;
	# The renderer has no Vulkan on iOS.
	backends/vulkan) [ -z "$IOS_DEVICE" ] || return 1 ;;
	# An app can't load Android's SQLite.
	sys/sqlite3 | third_party/rusqlite) [ -z "$ANDROID_DEVICE" ] || return 1 ;;
	esac
	return 0
}

# Set by ios_simulator: the simulator, tools/ios_test_host built for it, and `--ios-app` or nothing.
IOS_DEVICE="" IOS_HOST="" IOS_APP=""

# ios_simulator <command> --ios|--ios-app: boots the simulator that programs are to run in,
# and builds the test host, with --ios-app into the app, which it installs.
ios_simulator() {
	need_ios_sdk "$1" iphonesimulator
	[ "$2" != --ios-app ] || IOS_APP=$2
	IOS_DEVICE=${MLN_IOS_SIMULATOR:-mln-odin}
	if ! xcrun simctl list devices available | grep -qF -e " $IOS_DEVICE (" -e "($IOS_DEVICE)"; then
		[ -z "${MLN_IOS_SIMULATOR:-}" ] || die "$1: no simulator $IOS_DEVICE (xcrun simctl list devices)"
		IOS_DEVICE=$(xcrun simctl create mln-odin "iPhone 17") || die "$1: no simulator: name one in MLN_IOS_SIMULATOR"
	fi
	xcrun simctl bootstatus "$IOS_DEVICE" -b >"$T/bootstatus" || die "$1: the simulator $IOS_DEVICE doesn't boot"
	mkdir -p "$OUT/ios"
	IOS_HOST=$OUT/ios/MlnOdinTestHost.app/MlnOdinTestHost
	mkdir -p "$(dirname "$IOS_HOST")"
	# shellcheck disable=SC2046
	ODIN_CLANG_PATH=$IOS_LINKER MLN_IOS_SDK=iphonesimulator "$ODIN" build "$COLL/tools/ios_test_host" \
		$(ios_flags iphonesimulator) "$COLLFLAG" -out:"$IOS_HOST" || die "$1: tools/ios_test_host does not build"
	[ -n "$IOS_APP" ] || return 0
	app=$(dirname "$IOS_HOST")
	cp "$COLL/tools/ios_test_host/Info.plist" "$app/Info.plist"
	plutil -replace MinimumOSVersion -string "$IOS_MINIMUM" "$app/Info.plist"
	codesign --force --sign - "$app" 2>"$T/codesign" || die "$1: $(cat "$T/codesign")"
	xcrun simctl install "$IOS_DEVICE" "$app"
}

# ios_run <directory> <program> [arguments]: runs the program there, in the simulator, with this
# shell's MLN_ and MTL_ variables. Fails with the program's status; in the app it succeeds
# whatever the program does, as simctl doesn't tell.
ios_run() {
	dir=$1
	shift
	for variable in $(env | sed -nE 's/^((MLN|MTL)_[A-Z0-9_]*)=.*/\1/p'); do
		eval "export SIMCTL_CHILD_$variable=\"\$$variable\""
	done
	if [ -n "$IOS_APP" ]; then
		xcrun simctl launch --console --terminate-running-process "$IOS_DEVICE" mln-odin.test-host "$dir" "$@"
	else
		xcrun simctl spawn "$IOS_DEVICE" "$IOS_HOST" --exec "$dir" "$@"
	fi
}

# ---------------------------------------------------------------------------
# Android

# The oldest Android that the libraries and programs run on: Odin's thread-local variables need
# its linker.
ANDROID_MINIMUM=29
# The NDK that mln-rs builds with, which ANDROID_NDK_HOME can name another in place of.
ANDROID_NDK_VERSION=29.0.14206865
# Android's version on the emulator that is made.
ANDROID_EMULATOR_API=36

# Set by need_android_ndk: the directory of the NDK's programs.
ANDROID_TOOLS=""

# Finds the SDK and its NDK, and names them to the compiler. Fails when one is missing.
need_android_ndk() {
	case $SYSTEM in
	Darwin) sdk_home=$HOME/Library/Android/sdk host=darwin-x86_64 ;;
	Linux) sdk_home=$HOME/Android/Sdk host=linux-x86_64 ;;
	*) not_available "$1" "no Android builds on $SYSTEM" ;;
	esac
	export ANDROID_HOME="${ANDROID_HOME:-$sdk_home}"
	[ -d "$ANDROID_HOME" ] || not_available "$1" "no Android SDK in $ANDROID_HOME: name it in ANDROID_HOME"
	ndk=${ANDROID_NDK_HOME:-$ANDROID_HOME/ndk/$ANDROID_NDK_VERSION}
	ANDROID_TOOLS=$ndk/toolchains/llvm/prebuilt/$host/bin
	[ -x "$ANDROID_TOOLS/clang" ] ||
		not_available "$1" "no Android NDK in $ndk: install \`ndk;$ANDROID_NDK_VERSION\` with sdkmanager, or name another in ANDROID_NDK_HOME"
	export ODIN_ANDROID_SDK="$ANDROID_HOME" ODIN_ANDROID_NDK="$ndk"
}

# The flags of a build for the architecture arm64 or amd64.
android_flags() {
	echo "-target:linux_$1 -subtarget:android -minimum-os-version:$ANDROID_MINIMUM"
}

# The option of `build` for the device that android_device found.
android_build_flag() {
	if [ "$ANDROID_ARCH" = arm64 ]; then echo --android; else echo --android-x86-64; fi
}

# Set by android_device: the device by adb's name, its architecture as Odin has it, adb, and the
# directory on the device that is this tree's. Its `host` has the test host, and its `tree` the
# files that tests read.
ANDROID_DEVICE="" ANDROID_ARCH="" ADB="" ANDROID_DIR=""

# android_device <command>: finds or starts the device that programs are to run on, and copies
# what they need there.
android_device() {
	need_android_ndk "$1"
	ADB=$ANDROID_HOME/platform-tools/adb
	[ -x "$ADB" ] || not_available "$1" "no platform-tools in $ANDROID_HOME (sdkmanager)"
	mkdir -p "$OUT/android"
	ANDROID_DEVICE=${MLN_ANDROID_DEVICE:-}
	[ -n "$ANDROID_DEVICE" ] || android_emulator "$1"
	abi=$(on_android getprop ro.product.cpu.abi) || die "$1: no device $ANDROID_DEVICE (adb devices)"
	case $abi in
	arm64-v8a) ANDROID_ARCH=arm64 ;;
	x86_64) ANDROID_ARCH=amd64 ;;
	*) die "$1: the device $ANDROID_DEVICE runs $abi, which the compiler doesn't build for" ;;
	esac
	ANDROID_DIR=/data/local/tmp/mln-odin/$(printf %s "$COLL" | cksum | cut -d ' ' -f 1)

	host=$COLL/tools/android_test_host
	jar=$OUT/android/test-host.jar
	if [ ! -f "$jar" ] || [ "$host/mlnodin/TestHost.java" -nt "$jar" ]; then
		if ! command -v javac || ! command -v java; then
			not_available "$1" "no JDK, which compiles tools/android_test_host: put javac and java on PATH"
		fi >/dev/null
		d8=$(find "$ANDROID_HOME/build-tools" -name d8.jar 2>/dev/null | sort | tail -n 1)
		[ -n "$d8" ] || not_available "$1" "no build-tools in $ANDROID_HOME (sdkmanager)"
		mkdir -p "$T/classes"
		javac --release 17 -d "$T/classes" "$host/mlnodin/TestHost.java" &&
			java -cp "$d8" com.android.tools.r8.D8 --min-api $ANDROID_MINIMUM --output "$T/test-host.jar" \
				"$T/classes/mlnodin/TestHost.class" && mv "$T/test-host.jar" "$jar" ||
			die "$1: tools/android_test_host does not build"
	fi
	on_android mkdir -p "$ANDROID_DIR/host"
	"$ADB" -s "$ANDROID_DEVICE" push -q "$jar" "$host/launcher.sh" "$ANDROID_DIR/host/" ||
		die "$1: the test host could not be copied to $ANDROID_DEVICE"

	# The files that tests read, copied again when one has changed.
	copied=$OUT/android/tree-$ANDROID_DEVICE
	(cd "$COLL" && find -H . -mindepth 1 \( -name '.*' -o -path ./target \) -prune -o \
		\( -path ./upstream -o -type d -name testdata \) -prune -print) >"$T/tree"
	if [ ! -f "$copied" ] || [ "$(on_android cat "$ANDROID_DIR/tree/.copied" 2>/dev/null)" != "$(cat "$copied")" ] ||
		[ -n "$(cd "$COLL" && xargs -I '{}' find -L '{}' -newer "$copied" <"$T/tree" | head -n 1)" ]; then
		echo "$1: copying the files that tests read to $ANDROID_DEVICE"
		date +%s-$$ >"$T/copied"
		# Links of the tree lead out of it, so the files go in their place.
		on_android "rm -rf $ANDROID_DIR/tree && mkdir $ANDROID_DIR/tree"
		# GNU's tar would link a file to its other copies, which a device's shell may not do either. Nor
		# may it give a file the owner that it has here.
		case $(tar --version) in *GNU*) whole=--hard-dereference ;; *) whole="" ;; esac
		# shellcheck disable=SC2086
		(cd "$COLL" && COPYFILE_DISABLE=1 tar $whole -chf - -T "$T/tree") | on_android "tar -xof - -C $ANDROID_DIR/tree" &&
			on_android "echo $(cat "$T/copied") >$ANDROID_DIR/tree/.copied" ||
			die "$1: the tree's files could not be copied to $ANDROID_DEVICE"
		mv "$T/copied" "$copied"
	fi
}

# Runs a command of the device's shell, with this one's standard input.
on_android() {
	"$ADB" -s "$ANDROID_DEVICE" shell "$@"
}

# Sets ANDROID_DEVICE to the emulator called mln-odin, which it makes and starts when it must.
android_emulator() {
	emulator=$ANDROID_HOME/emulator/emulator
	find_android_emulator && return
	[ -x "$emulator" ] || not_available "$1" "no emulator in $ANDROID_HOME (sdkmanager), and no device in MLN_ANDROID_DEVICE"
	if ! "$emulator" -list-avds | grep -qx mln-odin; then
		case $(uname -m) in arm64 | aarch64) abi=arm64-v8a ;; *) abi=x86_64 ;; esac
		image="system-images;android-$ANDROID_EMULATOR_API;default;$abi"
		[ -d "$ANDROID_HOME/$(echo "$image" | tr ';' /)" ] ||
			not_available "$1" "no \`$image\` in $ANDROID_HOME, which sdkmanager installs"
		echo no | "$ANDROID_HOME/cmdline-tools/latest/bin/avdmanager" create avd -n mln-odin -k "$image" >"$T/avd" 2>&1 ||
			die "$1: no emulator: $(tail -n 3 "$T/avd")"
	fi
	echo "$1: starting the emulator mln-odin"
	nohup "$emulator" -avd mln-odin -no-window -no-audio -no-boot-anim -no-snapshot -no-metrics \
		>"$OUT/android/emulator.log" 2>&1 </dev/null &
	started=$! waited=0
	until find_android_emulator && [ "$(on_android getprop sys.boot_completed 2>/dev/null)" = 1 ]; do
		kill -0 $started 2>/dev/null && [ $waited -lt 600 ] ||
			die "$1: the emulator mln-odin doesn't start ($OUT/android/emulator.log)"
		sleep 2
		waited=$((waited + 2))
	done
}

find_android_emulator() {
	for ANDROID_DEVICE in $("$ADB" devices | awk '/^emulator-/ && $2 == "device" { print $1 }'); do
		[ "$(on_android getprop ro.boot.qemu.avd_name </dev/null)" != mln-odin ] || return 0
	done
	ANDROID_DEVICE=""
	return 1
}

# android_run <directory> <program> [arguments]: runs the program on the device, in the
# directory's copy there, with this shell's MLN_ variables. The directory that --output names is
# the device's until the program has ended, and then copied here.
android_run() {
	dir=$ANDROID_DIR/tree/${1#"$COLL"/}
	program=$2
	shift 2
	at=$ANDROID_DIR/suite-$$
	line="MLN_TEST_REPO_ROOT='$ANDROID_DIR/tree' TMPDIR=$at"
	for variable in $(env | sed -nE 's/^(MLN_[A-Z0-9_]*)=.*/\1/p'); do
		line="$line $variable='$(printenv "$variable")'"
	done
	# The script beside the library, which the program runs too to have itself started
	# once more (support/test_host).
	script=$(basename "$program" .so)
	mkdir -p "$T/android"
	printf '#!/system/bin/sh\nexec %s/host/launcher.sh "$0.so" "$@"\n' "$ANDROID_DIR" >"$T/android/$script"
	chmod 755 "$T/android/$script"
	line="$line $at/$script"
	output="" previous=""
	for a in "$@"; do
		case $previous$a in
		--output=*) output=${a#*=} a=--output=$at/output ;;
		--output*) [ -z "$previous" ] || output=$a a=$at/output ;;
		esac
		previous=""
		[ "$a" != --output ] || previous=--output
		line="$line '$(printf %s "$a" | sed "s/'/'\\\\''/g")'"
	done
	on_android mkdir -p "$at"
	"$ADB" -s "$ANDROID_DEVICE" push -q "$program" "$T/android/$script" "$at/" || return
	ended=0
	on_android "cd $dir && $line" </dev/null || ended=$?
	if [ -n "$output" ]; then
		case $output in /*) ;; *) output=$UPSTREAM/tools/render-test/$output ;; esac
		mkdir -p "$output"
		"$ADB" -s "$ANDROID_DEVICE" pull -q "$at/output/." "$output" || ended=1
	fi
	on_android rm -rf "$at"
	return $ended
}

# ---------------------------------------------------------------------------
# wasm

# Prints the path of a wasm-ld, the linker that the compiler looks for on PATH:
# MLN_WASM_LD, else the one on PATH, Homebrew's, or that of an installed Rust
# toolchain, which works only in its own directory. Fails without one.
find_wasm_ld() {
	if [ -n "${MLN_WASM_LD:-}" ]; then
		[ -x "$MLN_WASM_LD" ] && [ "$(basename "$MLN_WASM_LD")" = wasm-ld ] ||
			die "MLN_WASM_LD names no program wasm-ld: $MLN_WASM_LD"
		echo "$MLN_WASM_LD"
		return
	fi
	! command -v wasm-ld || return 0
	newest=""
	for bin in "${RUSTUP_HOME:-$HOME/.rustup}/toolchains"/stable-*/lib/rustlib/*/bin/gcc-ld/wasm-ld \
		/usr/local/opt/lld/bin/wasm-ld /opt/homebrew/opt/lld/bin/wasm-ld; do
		[ ! -x "$bin" ] || newest=$bin
	done
	[ -n "$newest" ] || return 1
	echo "$newest"
}

NO_WASM_LD="no wasm-ld found: put LLVM's on PATH (mise install) or name it in MLN_WASM_LD"

# What every build for a browser passes. The engine's queues need the atomics that
# core:sync has on Wasm only with that feature; the memory is not a shared one. Every
# browser with the JavaScript that the engine's scripts use has 128-bit SIMD. The stack
# is below the module's data, so that an overflow traps; 8 MiB is a main thread's on other
# systems.
WASM_FLAGS="-target:js_wasm64p32 -target-features:atomics,bulk-memory,simd128 -define:MLN_ENGINE_SQLITE_CACHE=false"
WASM_STACK=8388608
# What a build for WebGL2 passes too: a module draws with one of the two.
WEBGL2_DEFINES="MLN_ENGINE_WEBGPU=false MLN_GFX_WGSL=false MLN_ENGINE_GL=true MLN_GFX_GLSL_ES=true"

# `wasm <pkg> [--release] [--webgl2]` (the head of this file says more). Sets BUILT to the
# module's path. A debug build optimizes for size too: without it, a function of
# third_party/fastpfor has more locals than browsers accept.
cmd_wasm() {
	need_odin
	case ${1:-} in
	"" | --release)
		[ $# -le 1 ] || die "wasm: unknown argument $2"
		build_modules "${1:-}" tools/wasm_test tools/webgpu_test "tools/webgl2_test --webgl2" \
			examples/web "examples/web --webgl2"
		return
		;;
	esac
	pkg=$(resolve_package "$1")
	shift
	profile=debug
	opt=-o:size
	backend=""
	backend_flags=""
	while [ $# -gt 0 ]; do
		case $1 in
		--webgl2)
			backend=-webgl2
			for d in $WEBGL2_DEFINES; do backend_flags="$backend_flags -define:$d"; done
			;;
		--release)
			profile=release
			opt="-o:size -disable-assert -source-code-locations:none"
			;;
		*) die "wasm: unknown argument $1" ;;
		esac
		shift
	done
	if ! wasm_ld=$(find_wasm_ld); then
		[ -z "${MLN_WASM_LD:-}" ] || exit 1
		not_available wasm "$NO_WASM_LD"
	fi
	[ $profile = debug ] || command -v wasm-opt >/dev/null 2>&1 ||
		not_available "wasm --release" "no wasm-opt on PATH (mise install installs Binaryen, which has it)"
	mkdir -p "$OUT/$profile"
	BUILT=$OUT/$profile/$(basename "$pkg")$backend.wasm
	# Set by the gate, whose first step for browsers built them all.
	if [ -n "${MLN_ODIN_WASM_BUILT:-}" ] && [ -f "$BUILT" ]; then
		echo "$BUILT"
		return
	fi
	built=$BUILT
	[ $profile = debug ] || built=$T/linked-$(basename "$BUILT")
	rm -f "$BUILT"
	# shellcheck disable=SC2046,SC2086
	PATH=$(dirname "$wasm_ld"):$PATH compiler_once_more "$ODIN" build "$COLL/$pkg" $WASM_FLAGS $opt \
		$(package_define_flags "$pkg") $backend_flags "$COLLFLAG" -extra-linker-flags:"-z stack-size=$WASM_STACK" -out:"$built"
	[ -f "$built" ] || die "wasm: the compiler wrote no module"
	echo "$BUILT"
	echo "linked: $(wasm_sizes "$built")"
	[ $profile = release ] || return 0
	# Merging similar functions makes some that take a SIMD vector and call through a pointer
	# while they hold it. Safari's compiler for ARM64 loses the upper half of such a vector.
	wasm-opt "$built" -Oz --converge --one-caller-inline-max-function-size=20 \
		--skip-pass=merge-similar-functions --zero-filled-memory \
		--low-memory-unused --reorder-functions-by-name --strip-producers --strip-target-features --strip-debug \
		-o "$BUILT" || die "wasm: wasm-opt failed"
	echo "after wasm-opt: $(wasm_sizes "$BUILT")"
}

# build_modules <--release, or ""> <arguments of cmd_wasm>...: builds the modules several at a
# time, as the compiler takes one core for each, and prints what cmd_wasm says of them in order.
build_modules() {
	release=$1
	shift
	printf '%s\n' "$@" >"$T/modules"
	in_parallel "$(build_jobs)" $# build_module "$release"
	n=0
	while [ "$n" -lt $# ]; do
		n=$((n + 1))
		cat "$T/module.$n.log"
		[ -f "$T/module.$n.built" ] || die "wasm: $(sed -n "${n}p" "$T/modules") does not build"
	done
}

# build_module <--release, or ""> <n>: line n of $T/modules.
build_module() {
	# shellcheck disable=SC2046
	(cmd_wasm $(sed -n "$2p" "$T/modules") $1) >"$T/module.$2.log" 2>&1 && : >"$T/module.$2.built" || :
}

wasm_sizes() {
	echo "$(wc -c <"$1" | tr -d ' ') bytes, $(gzip -9 -c "$1" | wc -c | tr -d ' ') with gzip -9"
}

# `web [--release]` (the head of this file says more).
cmd_web() {
	[ $# -le 1 ] || die "web: unknown argument $2"
	build_modules "${1:-}" examples/web "examples/web --webgl2"
	built=$OUT/debug
	[ $# -eq 0 ] || built=$OUT/release
	page=$built/web
	rm -rf "$page"
	mkdir -p "$page"
	cp "$COLL/examples/web/page/"* "$page"
	cp "$UPSTREAM/examples/styles.json" "$page"
	mv "$built/web.wasm" "$page/map.wasm"
	mv "$built/web-webgl2.wasm" "$page/map-webgl2.wasm"
	# By their paths in the collection, as they import each other by those.
	for script in backends/gl/webgl2.js backends/webgpu/webgpu.js engine/web.js engine/web_services.js \
		engine/web_tile_workers.js style/web.js sys/web/module.js; do
		mkdir -p "$page/mln/$(dirname "$script")"
		cp "$COLL/$script" "$page/mln/$script"
	done
	echo "$page"
}

NO_NODE="no Node.js found: put node on PATH (mise install) or name it in MLN_NODE"

# `wasm-test [--release]` (the head of this file says more).
cmd_wasm_test() {
	node=${MLN_NODE:-node}
	command -v "$node" >/dev/null 2>&1 || not_available wasm-test "$NO_NODE"
	cmd_wasm tools/wasm_test "$@"
	"$node" "$COLL/tools/wasm_test/node.js" "$BUILT"
	if chrome=$(find_chrome); then
		"$node" "$COLL/tools/wasm_test/chrome.js" "$chrome" "$BUILT"
	else
		[ -z "${MLN_CHROME:-}" ] || exit 1
		echo "wasm-test: passed in Node.js; not run in a browser: $NO_CHROME"
	fi
}

# `webgpu-test [--release]` and `webgl2-test [--release]` (the head of this file says more).
cmd_webgpu_test() {
	browser_backend_test webgpu "" "$@"
}

cmd_webgl2_test() {
	browser_backend_test webgl2 --webgl2 "$@"
}

# browser_backend_test <webgpu or webgl2> <cmd_wasm's flag for it> [--release]
browser_backend_test() {
	api=$1
	flag=$2
	shift 2
	node=${MLN_NODE:-node}
	command -v "$node" >/dev/null 2>&1 || not_available "$api-test" "$NO_NODE"
	if ! chrome=$(find_chrome); then
		[ -z "${MLN_CHROME:-}" ] || exit 1
		not_available "$api-test" "$NO_CHROME"
	fi
	# shellcheck disable=SC2086
	cmd_wasm "tools/${api}_test" $flag "$@"
	module=$BUILT
	cmd_build exe tools/webgpu_test/compare
	"$node" "$COLL/tools/webgpu_test/chrome.js" "$api" "$chrome" "$module" "$BUILT"
}

# `web-check [--release] [arguments]` (the head of this file says more).
cmd_web_check() {
	release=""
	if [ "${1:-}" = --release ]; then
		release=--release
		shift
	fi
	node=${MLN_NODE:-node}
	command -v "$node" >/dev/null 2>&1 || not_available web-check "$NO_NODE"
	if ! chrome=$(find_chrome); then
		[ -z "${MLN_CHROME:-}" ] || exit 1
		not_available web-check "$NO_CHROME"
	fi
	need_style_spec web-check tools/render-test
	# shellcheck disable=SC2086
	cmd_web $release
	cmd_build exe tools/render_test/main
	render_env
	[ "$MLN_RENDER_BACKEND" != metal ] || require_metal_device web-check
	"$node" "$COLL/examples/web/check/check.js" --chrome "$chrome" --page "$page" --runner "$BUILT" \
		--output "$OUT/web-check" "$@"
}

# ---------------------------------------------------------------------------
# fmt

# Formats the hand-written files (generated ones stay as their generator writes
# them) with odinfmt and the collection's odinfmt.json, in a copy, then copies
# back the files that changed, or with --check lists them and fails.
cmd_fmt() {
	check=0
	if [ "${1:-}" = --check ]; then
		check=1
		shift
	fi
	command -v odinfmt >/dev/null 2>&1 || die "fmt: no odinfmt on PATH (mise install installs ols, which has it)"
	mkdir "$T/fmt"
	selected=$(packages_from_args "$@")
	[ -n "$selected" ] || die "fmt: no packages under $COLL"
	for p in $selected; do
		mkdir -p "$T/fmt/$p"
		cp "$COLL/$p"/*.odin "$T/fmt/$p/"
	done
	find "$T/fmt" \( -name '*_generated.odin' -o -name '*_derived.odin' \) -exec rm {} +
	cp -R "$T/fmt" "$T/fmt.was"
	config=""
	[ -f "$COLL/odinfmt.json" ] && config=-config:$COLL/odinfmt.json
	# shellcheck disable=SC2086
	odinfmt $config -w "$T/fmt" >"$T/fmt.log" 2>&1 || {
		grep -v '^Formatted\|^Peak memory\|^/.*\.odin$' "$T/fmt.log" | sed "s#$T/fmt/##g" >&2
		die "fmt: odinfmt failed (nothing was changed)"
	}
	changed=0
	for f in $(diff -rq "$T/fmt.was" "$T/fmt" | sed "s#^Files $T/fmt.was/\(.*\.odin\) and .*#\1#" | sort); do
		changed=$((changed + 1))
		if [ $check = 1 ]; then
			echo "not formatted: $f"
		else
			cp "$T/fmt/$f" "$COLL/$f"
			echo "formatted: $f"
		fi
	done
	if [ $check = 1 ] && [ $changed -gt 0 ]; then
		echo "fmt: $changed files need \`mise run fmt\`" >&2
		return 1
	fi
	[ $check = 0 ] || echo "fmt: $(find "$T/fmt" -type f | wc -l | tr -d ' ') files are formatted"
}

# ---------------------------------------------------------------------------
# Suites

# Rust's render runs use this environment (mln-rs's .config/mise/tasks/ci/test): on
# macOS the Metal backend, under Metal's API validation, on Windows Direct3D 12, and
# elsewhere or on request Vulkan, under its validation layer. Metal's and Vulkan's
# checks abort on an error.
render_env() {
	if [ -n "$ANDROID_DEVICE" ]; then
		export MLN_RENDER_BACKEND="${MLN_RENDER_BACKEND:-vulkan}"
		return
	fi
	case $SYSTEM in
	Darwin) export MLN_RENDER_BACKEND="${MLN_RENDER_BACKEND:-metal}" ;;
	Windows) export MLN_RENDER_BACKEND="${MLN_RENDER_BACKEND:-d3d12}" ;;
	*) export MLN_RENDER_BACKEND="${MLN_RENDER_BACKEND:-vulkan}" ;;
	esac
	export MTL_DEBUG_LAYER="${MTL_DEBUG_LAYER:-1}" MTL_DEBUG_LAYER_ERROR_MODE="${MTL_DEBUG_LAYER_ERROR_MODE:-assert}"
	[ "$MLN_RENDER_BACKEND" != vulkan ] || vulkan_env
}

# The driver and the validation layer of the runs on Vulkan, unless the environment
# names others. Homebrew's loader doesn't find its MoltenVK, and its layer's manifest
# names a library in no directory that macOS looks in, so the loader reads a copy that
# names it by its path.
vulkan_env() {
	layer=/usr/share/vulkan/explicit_layer.d/VkLayer_khronos_validation.json
	if [ "$(uname -s)" = Darwin ]; then
		brew=/opt/homebrew
		driver=$brew/opt/molten-vk/etc/vulkan/icd.d/MoltenVK_icd.json
		[ -n "${VK_DRIVER_FILES:-}" ] || [ ! -f "$driver" ] || export VK_DRIVER_FILES="$driver"
		layer=$brew/share/vulkan/explicit_layer.d/VkLayer_khronos_validation.json
		if [ -z "${VK_LAYER_PATH:-}" ] && [ -f "$layer" ]; then
			mkdir -p "$T/vulkan-layers"
			sed "s#\"libVkLayer#\"$brew/lib/libVkLayer#" "$layer" >"$T/vulkan-layers/validation.json"
			export VK_LAYER_PATH="$T/vulkan-layers"
		fi
	fi
	if [ -n "${VK_LAYER_PATH:-}${VK_ADD_LAYER_PATH:-}" ] || [ -f "$layer" ]; then
		export MLN_VULKAN_VALIDATION="${MLN_VULKAN_VALIDATION:-abort}"
	else
		echo "note: no Vulkan validation layer, so nothing checks the calls" >&2
	fi
}

# run_suite <suite> <directory> <program> <arguments>...: runs a suite's program there,
# with its output in $T/suite.log too. Both programs succeed when their filter or their
# suites hold no test; this fails then.
run_suite() {
	suite=$1 dir=$2
	shift 2
	{
		rc=0
		if [ -n "$IOS_DEVICE" ]; then
			ios_run "$dir" "$@" || rc=$?
		elif [ -n "$ANDROID_DEVICE" ]; then
			android_run "$dir" "$@" || rc=$?
		else
			(cd "$dir" && "$@") || rc=$?
		fi
		echo "$rc" >"$T/suite.status"
	} | tee "$T/suite.log"
	rc=$(cat "$T/suite.status")
	[ "$rc" = 0 ] || return "$rc"
	case " $* " in *" --help "* | *" -h "*) return 0 ;; esac
	grep -qE '^[0-9]+ (passed|failed|errored|ignored)' "$T/suite.log" || die "$suite: no test ran"
	# An app's status isn't known.
	[ -z "$IOS_APP" ] || ! grep -qE '^[0-9]+ (failed|errored)' "$T/suite.log"
}

# compare_outcomes <suite> <recorded json> <this run's> [<json>]: passes when the same
# tests have the same outcomes in both, else names each that differs. This run's file
# is the render suite's or the C ABI suite's report, or the expression suite's
# --verbose output. The fourth file is the render suite's render-varying.json, the
# tests whose images vary from run to run: another test whose image differs from the
# expected one by another amount than Rust's, within its allowance, is named but no
# failure.
compare_outcomes() {
	command -v python3 >/dev/null 2>&1 || not_available "$1" "no python3, which compares the outcomes"
	python3 -I - "$@" <<'PY'
import collections
import json
import re
import sys

suite, recorded, ran = sys.argv[1:4]
varying = set(json.load(open(sys.argv[4]))) if sys.argv[4:] else set()


def outcomes(path):
    if suite == "expression-test" and not path.endswith(".json"):
        return dict((i, s) for s, i in re.findall(r"(?m)^\* (\w+) (\S.*)$", open(path).read()))
    data = json.load(open(path))
    if suite == "render-test":
        return {t["id"]: t["status"] + (" (ignored)" if t.get("ignored") is not None else "") for t in data}
    if suite == "expression-test":
        return {t["id"]: t["status"] for t in data["cases"]}
    return {i: t["outcome"] for part in ("cases", "exit_programs") for i, t in data[part].items()}


rust, here = outcomes(recorded), outcomes(ran)
if not rust:
    sys.exit(f"{suite}: {recorded} records no test")
different = [i for i in sorted(rust.keys() | here.keys()) if rust.get(i) != here.get(i)]
for i in different:
    print(f"differs: {i}: Rust {rust.get(i, 'has no such test')}, here {here.get(i, 'missing')}")
drift = []
if suite == "render-test":
    drawn = [{t["id"]: t["difference"] for t in json.load(open(p))} for p in (recorded, ran)]
    drift = [i for i in sorted(rust.keys() & here.keys()) if i not in different and i not in varying
             and drawn[0][i] != drawn[1][i]]
    for i in drift:
        print(f"draws differently: {i}: {drawn[0][i]} from its expected image in Rust, {drawn[1][i]} here")
counts = ", ".join(f"{n} {k}" for k, n in sorted(collections.Counter(here.values()).items()))
more = f"; {len(drift)} draw differently within their allowance" if drift else ""
if different:
    print(f"{suite}: {len(different)} of {len(rust.keys() | here.keys())} outcomes differ from Rust's{more}")
    sys.exit(1)
print(f"{suite}: all {len(here)} outcomes equal Rust's ({counts}){more}")
PY
}

# Takes `--compare <json>` off a suite's arguments: the file's absolute path, or
# nothing.
compare_argument() {
	[ "${1:-}" = --compare ] || return 0
	[ $# -ge 2 ] || die "--compare needs a recorded run"
	[ -f "$2" ] || die "no recorded run $2"
	echo "$(absolute "$(dirname "$2")")/$(basename "$2")"
}

# `render-test [--compare <json>] [arguments]` (--help says what it needs).
cmd_render_test() {
	need_odin
	case ${1:-} in
	--ios | --ios-app)
		ios_simulator render-test "$1"
		shift
		;;
	--android)
		android_device render-test
		shift
		;;
	esac
	compare=$(compare_argument "$@")
	[ -z "$compare" ] || shift 2
	ls "$COLL/tools/render_test/main"/*.odin >/dev/null 2>&1 ||
		not_available render-test "no tools/render_test"
	need_style_spec render-test tools/render-test
	if [ -n "$IOS_APP" ]; then
		# An app that starts itself again as a worker waits for it without end.
		previous=""
		for a in "$@"; do
			case $previous$a in
			--jobs1 | --jobs=1) ;;
			--jobs?* | --jobs=*) die "render-test: --ios-app runs the suite in one process: leave out --jobs" ;;
			esac
			previous=""
			[ "$a" != --jobs ] || previous=$a
		done
	fi
	if [ -n "$IOS_DEVICE" ]; then
		[ -z "$IOS_APP" ] || export MLN_IOS_LIBRARY=1
		cmd_build exe tools/render_test/main --ios-simulator
	elif [ -n "$ANDROID_DEVICE" ]; then
		cmd_build exe tools/render_test/main "$(android_build_flag)"
	else
		cmd_build exe tools/render_test/main
	fi
	bin=$BUILT
	render_env
	case " $* " in
	*" --manifest "* | *" --manifest="*) ;;
	*)
		system=$(echo "$SYSTEM" | tr 'A-Z' 'a-z')
		[ "$system" != darwin ] || system=macos
		[ -z "$IOS_DEVICE" ] || system=ios
		[ -z "$ANDROID_DEVICE" ] || system=android
		case $MLN_RENDER_BACKEND in
		gl | gl-desktop) set -- --manifest "manifests/$system-opengl.json" "$@" ;;
		*) set -- --manifest "manifests/$system-$MLN_RENDER_BACKEND.json" "$@" ;;
		esac
		;;
	esac
	case " $* " in
	*" --self-check "* | *" --help "* | *" -h "*) ;;
	*) [ "$MLN_RENDER_BACKEND" != metal ] || require_metal_device render-test ;;
	esac
	if [ -z "$compare" ]; then
		run_suite render-test "$UPSTREAM/tools/render-test" "$bin" "$@"
		return
	fi
	# The report of <manifest>.json is <output>/<manifest>.json.
	output="" manifest="" previous=""
	for a in "$@"; do
		case $previous in --output) output=$a ;; --manifest) manifest=$a ;; esac
		case $a in --output=*) output=${a#*=} ;; --manifest=*) manifest=${a#*=} ;; esac
		previous=$a
	done
	[ -n "$output" ] || die "render-test: --compare needs --output <dir>"
	case $output in /* | [A-Za-z]:*) ;; *) output=$UPSTREAM/tools/render-test/$output ;; esac
	report=$output/$(basename "$manifest")
	rm -f "$report"
	run_suite render-test "$UPSTREAM/tools/render-test" "$bin" "$@" || echo "render-test: the runner failed ($?)"
	[ -f "$report" ] || die "render-test: the runner wrote no $report"
	compare_outcomes render-test "$compare" "$report" "$RUST_OUTCOMES/render-varying.json"
}

# Fails when the style spec's test data, which `mise run deps:style-spec`
# installs, is missing.
need_style_spec() {
	[ -d "$UPSTREAM/$2/testdata/style-spec" ] ||
		not_available "$1" "no upstream/$2/testdata/style-spec: run \`mise run deps:style-spec\`"
}

# `expression-test [--compare <json>] [arguments]` (--help says what it needs).
cmd_expression_test() {
	need_odin
	flag=""
	if [ "${1:-}" = --android ]; then
		android_device expression-test
		flag=$(android_build_flag)
		shift
	fi
	compare=$(compare_argument "$@")
	[ -z "$compare" ] || shift 2
	ls "$COLL/tools/expression_test/main"/*.odin >/dev/null 2>&1 ||
		not_available expression-test "no tools/expression_test"
	need_style_spec expression-test tools/expression-test
	# shellcheck disable=SC2086
	cmd_build exe tools/expression_test/main $flag
	bin=$BUILT
	if [ -z "$compare" ]; then
		run_suite expression-test "$UPSTREAM/tools/expression-test" "$bin" "$@"
		return
	fi
	run_suite expression-test "$UPSTREAM/tools/expression-test" "$bin" --verbose "$@" ||
		echo "expression-test: the runner failed ($?)"
	compare_outcomes expression-test "$compare" "$T/suite.log"
}

# Prints the path of a Chrome or Chromium: MLN_CHROME's, else an installed one,
# else the newest that Playwright keeps. Fails without one.
find_chrome() {
	if [ -n "${MLN_CHROME:-}" ]; then
		[ -x "$MLN_CHROME" ] || die "MLN_CHROME names no program: $MLN_CHROME"
		echo "$MLN_CHROME"
		return
	fi
	for app in "Google Chrome" "Google Chrome Beta" "Google Chrome Dev" "Google Chrome Canary" \
		"Google Chrome for Testing" Chromium; do
		for bin in "/Applications/$app.app/Contents/MacOS/$app" "$HOME/Applications/$app.app/Contents/MacOS/$app"; do
			[ ! -x "$bin" ] || {
				echo "$bin"
				return
			}
		done
	done
	for name in google-chrome-stable google-chrome chromium chromium-browser; do
		! command -v "$name" || return 0
	done
	newest=""
	for bin in "$HOME/Library/Caches/ms-playwright"/chromium-*/chrome-mac*/*.app/Contents/MacOS/* \
		"$HOME/.cache/ms-playwright"/chromium-*/chrome-linux*/chrome; do
		[ ! -x "$bin" ] || newest=$bin
	done
	[ -n "$newest" ] || return 1
	echo "$newest"
}

# Why nothing runs in a browser here.
NO_CHROME="no Chrome or Chromium found (MLN_CHROME names one)"

# `wgsl-test [arguments]`: compiles the programs' WGSL in a headless Chrome's WebGPU,
# through tools/wgsl_test/main (the head of this file says more).
cmd_wgsl_test() {
	need_odin
	if ! chrome=$(find_chrome); then
		[ -z "${MLN_CHROME:-}" ] || exit 1
		not_available wgsl-test "$NO_CHROME"
	fi
	cmd_build exe tools/wgsl_test/main
	"$BUILT" --chrome "$chrome" "$@"
}

# The C ABI suite (upstream/tools/c-abi-test's cases and exit programs) under the
# CMake build of Metal, or of the backend that MLN_RENDER_BACKEND names, against this
# tree's library: tools/c_abi_test/run.sh, which builds the library, the suite and its
# runner, compared by default with the Rust
# library's recorded outcomes on Metal, RUST_OUTCOMES/c-abi.json.
# Its build directory is <out>/c-abi-test-<backend>-odin.
cmd_c_abi_test() {
	need_odin
	android=""
	if [ "${1:-}" = --android ]; then
		android_device c-abi-test
		android=--android
		ANDROID_FLAGS=$(android_flags "$ANDROID_ARCH") ANDROID_ABI=$abi MLN_RENDER_BACKEND=${MLN_RENDER_BACKEND:-vulkan}
		export ADB ANDROID_DEVICE ANDROID_DIR ANDROID_TOOLS ANDROID_MINIMUM ANDROID_FLAGS ANDROID_ABI MLN_RENDER_BACKEND
		shift
	fi
	[ "$SYSTEM" != Darwin ] || [ -n "$android" ] || require_metal_device c-abi-test
	run=$COLL/tools/c_abi_test/run.sh
	[ -f "$run" ] || not_available c-abi-test "no tools/c_abi_test/run.sh"
	ls "$COLL/ffi/c"/*.odin >/dev/null 2>&1 || not_available c-abi-test "no ffi/c"
	build_dir="" record="" compare=$RUST_OUTCOMES/c-abi.json
	# Linux has no Metal.
	[ "$SYSTEM" = Darwin ] || export MLN_RENDER_BACKEND="${MLN_RENDER_BACKEND:-vulkan}"
	case ${MLN_RENDER_BACKEND:-} in
	vulkan)
		compare=""
		[ -n "$android" ] || vulkan_env
		;;
	gl) compare="" ;;
	esac
	while [ $# -gt 0 ]; do
		case $1 in
		--build-dir | --record | --compare)
			[ $# -ge 2 ] || die "c-abi-test: $1 needs a path"
			case $1 in
			--build-dir) build_dir=$2 ;;
			--record) record=$2 ;;
			--compare) compare=$2 ;;
			esac
			shift 2
			;;
		--no-compare)
			compare=""
			shift
			;;
		--)
			shift
			break
			;;
		*) break ;;
		esac
	done
	[ -z "$compare" ] || [ -f "$compare" ] ||
		not_available c-abi-test "no recorded outcomes $compare to compare with (or pass --no-compare)"
	outcomes=${record:-$T/c-abi.json}
	rm -f "$outcomes"
	ODIN=$ODIN MLN_ODIN_OUT=$OUT${android:+/android/$ANDROID_ARCH} sh "$run" $android ${build_dir:+--build-dir "$build_dir"} --record "$outcomes" \
		${compare:+--compare "$compare"} odin "$@" || return
	[ -z "$compare" ] || compare_outcomes c-abi-test "$compare" "$outcomes"
}

# FNV-1a 64 (hex) of the files and text a manifest lists, one entry a line:
# `F<tab><name><tab><path>` adds the name, a 0 byte, the file's bytes and a 0
# byte, as tools/bench's build.rs does; `R<tab><path>` adds the file's bytes.
fnv_manifest() {
	if [ ! -x "$T/fnv$EXE" ]; then
		mkdir -p "$T/fnv-src"
		cat >"$T/fnv-src/fnv.odin" <<'ODIN'
package fnv

import "core:fmt"
import "core:os"
import "core:strings"

write :: proc(h: ^u64, bytes: []byte) {
	for b in bytes {
		h^ = (h^ ~ u64(b)) * 0x100000001b3
	}
}

main :: proc() {
	manifest, err := os.read_entire_file(os.args[1], context.allocator)
	if err != nil {
		fmt.eprintln("fnv: cannot read the manifest")
		os.exit(1)
	}
	h: u64 = 0xcbf29ce484222325
	text := string(manifest)
	for line in strings.split_lines_iterator(&text) {
		if line == "" {
			continue
		}
		fields := strings.split(line, "\t")
		path := fields[len(fields) - 1]
		data, rerr := os.read_entire_file(path, context.allocator)
		if rerr != nil {
			fmt.eprintfln("fnv: cannot read %s", path)
			os.exit(1)
		}
		if fields[0] == "F" {
			write(&h, transmute([]byte)fields[1])
			write(&h, {0})
			write(&h, data)
			write(&h, {0})
		} else {
			write(&h, data)
		}
	}
	fmt.printf("%016x\n", h)
}
ODIN
		"$ODIN" build "$T/fnv-src" -out:"$T/fnv$EXE" >&2 || return 1
	fi
	"$T/fnv$EXE" "$1"
}

# The bench harness id (computed as tools/bench's build.rs computes
# Rust's): FNV-1a over every file under tools/bench (by its path there; dot
# entries and `target` skipped), then mln-rs's tools/bench/fixtures.json,
# which bench/workload embeds, then every library `bench` module file
# (`bench.odin`, `bench_<N>.odin`, `bench_darwin.odin`, `bench_stub.odin`,
# `bench_test.odin`, by its path under the collection; dot directories,
# testdata, target, upstream and tools/bench skipped), then `odin version`.
bench_harness_id() {
	m=$T/harness.manifest
	: >"$m"
	(cd "$COLL/tools/bench" && find . \( -name '.*' -o -name target \) ! -name . -prune -o -type f -print) |
		sed 's#^\./##' | LC_ALL=C sort | while read -r f; do
		printf 'F\t%s\t%s\n' "$f" "$COLL/tools/bench/$f"
	done >>"$m"
	printf 'F\t%s\t%s\n' fixtures.json "$UPSTREAM/tools/bench/fixtures.json" >>"$m"
	(cd "$COLL" && find . \( -name '.*' -o -name testdata -o -path ./tools/bench -o -path ./target -o -path ./upstream \) ! -name . -prune -o -type f \
		\( -name bench.odin -o -name 'bench_[0-9]*.odin' -o -name bench_darwin.odin -o -name bench_stub.odin \
		-o -name bench_test.odin \) -print) | sed 's#^\./##' | LC_ALL=C sort | while read -r f; do
		printf 'F\t%s\t%s\n' "$f" "$COLL/$f"
	done >>"$m"
	"$ODIN" version >"$T/odin-version" 2>&1 || return 1
	printf 'R\t%s\n' "$T/odin-version" >>"$m"
	fnv_manifest "$m"
}

# Builds tools/bench (with the release flags, MLN_BENCH, the
# harness id, and MLN_BENCH_FIXED_HASH, tools/bench/profile.toml's `--cfg
# mln_bench_fixed_hash`, without which the harness refuses to run;
# MLN_BENCH_LAYOUT_PROBE with --layout-probe) into
# <out>/release/bench (bench-layout-probe with the probe) and sets BUILT to its
# path. The compiler's output goes to stderr.
build_bench() {
	probe=$1
	harness=$(bench_harness_id) || die "bench: cannot compute the harness id"
	mkdir -p "$OUT/release"
	bin=$OUT/release/bench$EXE
	defines="$(package_define_flags tools/bench) -define:MLN_BENCH_FIXED_HASH=true -define:MLN_BENCH_HARNESS=$harness"
	if [ "$probe" = 1 ]; then
		bin=$OUT/release/bench-layout-probe$EXE
		defines="$defines -define:MLN_BENCH_LAYOUT_PROBE=true"
	fi
	# shellcheck disable=SC2086
	"$ODIN" build "$COLL/tools/bench" $RELEASE_FLAGS $defines "$COLLFLAG" -out:"$bin" >&2 ||
		die "bench: tools/bench does not build"
	BUILT=$bin
}

# `bench --build [--layout-probe]` builds the harness and prints its path (what
# `compare` runs in the base worktree in place of cargo); `bench
# [--layout-probe] [--compare <ref>] [arguments]` builds it, then runs its
# `run`, or its `compare` against <ref>.
cmd_bench() {
	need_odin
	ls "$COLL/tools/bench"/*.odin >/dev/null 2>&1 || not_available bench "no tools/bench"
	build_only=0 probe=0 ref=""
	while [ $# -gt 0 ]; do
		case $1 in
		--build) build_only=1 ;;
		--layout-probe) probe=1 ;;
		--compare)
			[ $# -ge 2 ] || die "bench: --compare needs a ref"
			ref=$2
			shift
			;;
		--)
			shift
			break
			;;
		*) break ;;
		esac
		shift
	done
	build_bench "$probe"
	if [ $build_only = 1 ]; then
		[ $# -eq 0 ] && [ -z "$ref" ] || die "bench --build takes no other arguments"
		echo "$BUILT"
		return 0
	fi
	if [ -n "$ref" ]; then
		cd "$COLL" && "$BUILT" compare "$ref" "$@"
	else
		cd "$COLL" && "$BUILT" run "$@"
	fi
}

# ---------------------------------------------------------------------------
# gate

# `<hash>  <path>` for each file of the collection outside its dot directories and target.
tree_files() {
	(
		cd "$COLL"
		sum=shasum
		command -v shasum >/dev/null 2>&1 || sum=sha1sum
		find . \( -name '.?*' -o -path ./target \) -prune -o -type f -print0 | LC_ALL=C sort -z | xargs -0 $sum
	)
}

# gate_step <name> <command> [arguments]: runs a command of this script in a process of
# its own, with its output in the step's log, and prints the step's line: the outcome,
# the time and the last line of the log.
gate_step() {
	name=$1
	shift
	log=$gate/logs/$(echo "$name" | tr ' ' '_').log
	rc=0
	date +%s >"$T/begun"
	if [ -n "${MLN_ODIN_GATE_LOCK:-}" ]; then
		# The wait for the lock is not the step's time.
		lock="lockf -k"
		command -v lockf >/dev/null 2>&1 || lock=flock
		# shellcheck disable=SC2016,SC2086
		$lock "$MLN_ODIN_GATE_LOCK" sh -c 'date +%s >"$1"; shift; exec sh "$@"' step "$T/begun" \
			"$SCRIPT" --root "$COLL" "$@" >"$log" 2>&1 || rc=$?
	else
		sh "$SCRIPT" --root "$COLL" "$@" >"$log" 2>&1 || rc=$?
	fi
	outcome=ok
	if [ "$rc" != 0 ]; then
		outcome=FAIL
		gate_failed="$gate_failed, $name"
	fi
	# test and parity say more after their total.
	said=$(grep '^total: ' "$log" | tail -n 1)
	[ -n "$said" ] || said=$(grep -v '^[[:space:]]*$' "$log" | tail -n 1)
	printf '%-4s  %-18s %5ss  %s\n' "$outcome" "$name" "$(($(date +%s) - $(cat "$T/begun")))" "$(echo "$said" | cut -c1-240)"
}

# gate_skip <name> <reason>: prints the line of a step that this system can't run.
gate_skip() {
	printf '%-4s  %-18s %6s  %s\n' skip "$1" "" "$2"
}

# `gate` (the head of this file says what it does). Every step runs, whatever fails
# before it.
cmd_gate() {
	[ $# -eq 0 ] || die "gate takes no arguments"
	need_odin
	gate=$OUT/gate
	mkdir -p "$gate"
	if ! mkdir "$gate/running" 2>/dev/null; then
		other=$(cat "$gate/running/pid" 2>/dev/null || true)
		[ -z "$other" ] || ! kill -0 "$other" 2>/dev/null || die "gate: process $other runs one in $gate"
	fi
	echo $$ >"$gate/running/pid"
	trap 'rm -rf "$T" "$gate/running"' EXIT
	# What an earlier gate left must not read as this one's.
	rm -rf "$gate/logs" "$gate/reports" "$gate/render"
	mkdir -p "$gate/logs"
	# The steps read this script as it was at the start, and nothing of the caller's
	# environment that would have them test something else; each sets Metal's
	# validation as its Rust outcomes were recorded.
	SCRIPT=$T/build.sh
	cp "$SELF" "$SCRIPT"
	export ODIN MLN_ODIN_OUT="$gate"
	case $SYSTEM in
	Linux)
		export MLN_RENDER_BACKEND=vulkan
		for driver in /usr/share/vulkan/icd.d/lvp_icd*.json; do
			[ ! -f "$driver" ] || export VK_DRIVER_FILES="${VK_DRIVER_FILES:-$driver}"
		done
		;;
	*) export MLN_RENDER_BACKEND=metal ;;
	esac
	unset MTL_DEBUG_LAYER MTL_DEBUG_LAYER_ERROR_MODE MLN_TEST_TIMEOUT_SCALE MLN_ODIN_WASM_BUILT
	unset MLN_ODIN_BASELINES MLN_ODIN_NAMES MLN_ODIN_PACKAGES_JSON MLN_ODIN_TEST_RUNNER
	require_metal gate

	echo "gate: $COLL with $("$ODIN" version), logs in $gate/logs"
	tree_files >"$T/tree.before"
	gate_failed=""
	started=$(date +%s)
	gate_step "check" check
	# The default set is what check has just checked.
	# shellcheck disable=SC2046
	gate_step "check-features" check-features $(feature_sets | awk '$1 != "default" { print $1 }')
	gate_step "gen --check" gen --check
	gate_step "lint" lint
	gate_step "fmt --check" fmt --check
	gate_step "test" test
	gate_step "test --gated" test --gated
	if [ "$SYSTEM" = Darwin ]; then
		gate_step "parity" parity --complete
		gate_step "expression-test" expression-test --compare "$RUST_OUTCOMES/expression.json"
		gate_step "render-test" render-test --compare "$RUST_OUTCOMES/render-macos-metal.json" --jobs 4 --output "$gate/render"
		gate_step "c-abi-test" c-abi-test
	else
		recorded="what it is compared with was recorded on macOS"
		gate_skip parity "$recorded"
		if [ "$SYSTEM" = Linux ]; then
			# With the system's ICU each outcome is the recorded one.
			gate_step "expression-test" expression-test --compare "$RUST_OUTCOMES/expression.json"
			gate_step "render-test" render-test --compare "$RUST_OUTCOMES/render-linux-vulkan.json" --jobs 4 --output "$gate/render"
			gate_step "c-abi-test" c-abi-test
		else
			gate_skip expression-test "$recorded"
			gate_skip render-test "$recorded"
			gate_skip c-abi-test "$recorded"
		fi
	fi
	if [ -n "${MLN_CHROME:-}" ] || find_chrome >/dev/null; then
		gate_step "wgsl-test" wgsl-test
	else
		gate_skip wgsl-test "$NO_CHROME"
	fi
	if ! command -v "${MLN_NODE:-node}" >/dev/null 2>&1; then
		gate_skip wasm "$NO_NODE"
		gate_skip wasm-test "$NO_NODE"
		gate_skip webgpu-test "$NO_NODE"
		gate_skip webgl2-test "$NO_NODE"
		gate_skip web-check "$NO_NODE"
	elif [ -z "${MLN_WASM_LD:-}" ] && ! find_wasm_ld >/dev/null; then
		gate_skip wasm "$NO_WASM_LD"
		gate_skip wasm-test "$NO_WASM_LD"
		gate_skip webgpu-test "$NO_WASM_LD"
		gate_skip webgl2-test "$NO_WASM_LD"
		gate_skip web-check "$NO_WASM_LD"
	else
		# The modules of the steps below, which then find them built.
		gate_step "wasm" wasm
		export MLN_ODIN_WASM_BUILT=1
		gate_step "wasm-test" wasm-test
		if [ -n "${MLN_CHROME:-}" ] || find_chrome >/dev/null; then
			gate_step "webgpu-test" webgpu-test
			gate_step "webgl2-test" webgl2-test
			gate_step "web-check" web-check
		else
			gate_skip webgpu-test "$NO_CHROME"
			gate_skip webgl2-test "$NO_CHROME"
			gate_skip web-check "$NO_CHROME"
		fi
	fi
	tree_files >"$T/tree.after"
	if ! diff "$T/tree.before" "$T/tree.after" >"$gate/logs/tree.log"; then
		gate_failed="$gate_failed, tree"
		changed=$(sed -n 's/^[<>] [0-9a-f]*  //p' "$gate/logs/tree.log" | sort -u)
		printf '%-4s  %-18s %6s  %s\n' FAIL tree "" "$(echo "$changed" | wc -l | tr -d ' ') files changed during the gate, so its steps saw different ones: $(echo "$changed" | head -n 3 | tr '\n' ' ')"
	fi
	if [ -n "$gate_failed" ]; then
		echo "gate: FAILED in $(($(date +%s) - started))s: ${gate_failed#, }"
		return 1
	fi
	echo "gate: every step passed in $(($(date +%s) - started))s ($(wc -l <"$T/tree.before" | tr -d ' ') files)"
}

# ---------------------------------------------------------------------------

[ $# -ge 1 ] || {
	sed -n '2,/^set -eu/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//' >&2
	exit 2
}
command=$1
shift
case $command in
gate) cmd_gate "$@" ;;
check) cmd_check "$@" ;;
check-features) cmd_check_features "$@" ;;
test) cmd_test "$@" ;;
parity) cmd_parity "$@" ;;
gen) cmd_gen "$@" ;;
lint) cmd_lint "$@" ;;
build) cmd_build "$@" ;;
fmt) cmd_fmt "$@" ;;
render-test) cmd_render_test "$@" ;;
expression-test) cmd_expression_test "$@" ;;
c-abi-test) cmd_c_abi_test "$@" ;;
wgsl-test) cmd_wgsl_test "$@" ;;
wasm) cmd_wasm "$@" ;;
web) cmd_web "$@" ;;
wasm-test) cmd_wasm_test "$@" ;;
webgpu-test) cmd_webgpu_test "$@" ;;
webgl2-test) cmd_webgl2_test "$@" ;;
web-check) cmd_web_check "$@" ;;
bench) cmd_bench "$@" ;;
packages) all_packages ;;
__bench-harness) need_odin && bench_harness_id ;;
-h | --help | help) sed -n '2,/^set -eu/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//' ;;
*) die "unknown command $command (build.sh --help)" ;;
esac
