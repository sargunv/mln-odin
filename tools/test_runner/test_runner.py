"""Builds and runs the tests of Odin packages: what `build.sh test` runs, which says what its options and
output mean (`build.sh --help`, and the comment of `cmd_test`).

A package's test binary is built once and picks its tests at run time. It runs them all in one process, or each in a
process of its own for the packages of ISOLATED. Each process starts in an empty directory. The run is laid out as Cargo
lays one out: the binary in deps/, the crate's examples as dylibs in examples/, and the programs that the tests start,
which they find through MLN_BIN_EXE_<NAME>. With --ios the binaries are built for iOS and run in a simulator, through
tools/ios_test_host, and with --android they are built for Android and run on a device, through
tools/android_test_host.

What the build must hold is read from the sources. A test that is missing from the binary fails, unless a file-scope
`when` over feature defines leaves it out: that one is gated, and the defines that build it are worked out.
"""

import argparse
import collections
import contextlib
import fnmatch
import functools
import itertools
import json
import os
import platform
import re
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from typing import NamedTuple

# Packages, each with those below it, whose code runs on library threads: a fault there ends the whole test
# binary, so their tests run one per process.
ISOLATED = ("engine", "ffi/runtime", "ffi/c", "ffi/plugin_c/tests", "backends/metal", "builtins", "examples/common")
# Packages whose isolated tests draw so much that they run one at a time.
ONE_AT_A_TIME = ("backends/metal", "gfx", "facade", "tools/render_test", "examples/common")
JOBS = 2  # isolated tests at once

# Time limits, in seconds.
COMPILE_LIMIT = 1800
BINARY_LIMIT = 900
IDLE_LIMIT = 240  # with no test starting or finishing; testkit.begin fails a test long before
TEST_LIMIT = 300  # for a process of one test

# This machine, by the names of Odin's build tags.
SYSTEM = {"Darwin": "darwin", "Linux": "linux", "Windows": "windows"}[platform.system()]
ARCH = "arm64" if platform.machine() in ("arm64", "aarch64") else "amd64"
WINDOWS = SYSTEM == "windows"
EXE = ".exe" if WINDOWS else ""  # what a program's file name ends in
# The stack of a program's threads, elsewhere 8 MiB for the first thread and core:thread's others.
STACK_FLAGS = ["-extra-linker-flags:/STACK:8388608"] if WINDOWS else []

# Metal checks every call, and ends the process at the first bad one. macOS's tests draw with Metal unless
# the environment names another backend; for Linux's, build.sh names Vulkan.
TEST_ENV = {"MTL_DEBUG_LAYER": "1", "MTL_DEBUG_LAYER_ERROR_MODE": "assert"}
if SYSTEM == "darwin":
    TEST_ENV["MLN_RENDER_BACKEND"] = os.environ.get("MLN_RENDER_BACKEND") or "metal"

# Defines of every build: leaks and bad frees fail a test, and core:testing's output is plain lines.
RUNNER_DEFINES = ("ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "ODIN_TEST_FANCY=false")
RUN_IGNORED = "MLN_RUN_IGNORED=true"  # support/testkit's define
LEAK = "Memory failure in"  # how core:testing's reason for a leak begins
NOT_BUILT = "not in the test binary"
OTHER_SYSTEM = "for another system"
NOT_HERE = "not on this system: "  # how support/testkit's `require_service` begins what it logs
STATUSES = ("pass", "fail", "gated", "skipped", "not run")  # a test's
STATES = ("PASS", "FAIL", "ERROR", "SKIPPED", "GATED", "NO TESTS", "OTHER OS")  # a package's


def under(name, directories):
    return any(name == d or name.startswith(d + "/") for d in directories)


# ---------------------------------------------------------------------------------------------------------------------
# Processes


class Terminated(BaseException):
    """A signal ended the run: the children are killed and the temporary files removed on the way out."""


live = {}  # pid -> Popen, whose `end` ends what is no child of it
live_lock = threading.Lock()
ending = threading.Event()  # set by a signal, after which nothing starts


def kill_group(process):
    """Ends the process and those that it started."""
    if process.end:
        process.end()
    if WINDOWS:
        # Its id is not another's while `process` holds its handle.
        subprocess.run(["taskkill", "/T", "/F", "/PID", str(process.pid)], stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL, check=False)
        return
    with contextlib.suppress(ProcessLookupError, PermissionError):
        os.killpg(process.pid, signal.SIGKILL)


def on_signal(signum, _):
    ending.set()
    with live_lock:
        processes = list(live.values())
    for p in processes:
        kill_group(p)
    raise Terminated(signum)


def run(argv, cwd, limit, env=None, progress=None, end=None):
    """Runs argv; returns (exit status, negative for a signal or an exception, stdout, stderr, None or why it was
    stopped: "timeout", or "idle" when no line of its stderr matched `progress` for IDLE_LIMIT seconds). A child leads a
    process group, which ends with it. `end` ends what the child has others run."""
    if ending.is_set():
        raise Terminated
    # Below the desktop's priority: compiles take every core.
    if WINDOWS:
        how = {"creationflags": subprocess.BELOW_NORMAL_PRIORITY_CLASS | subprocess.CREATE_NEW_PROCESS_GROUP}
    else:
        argv, how = ["/usr/bin/nice", "-n", "10", *argv], {"start_new_session": True}
    p = subprocess.Popen(argv, cwd=cwd, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, **how)
    p.end = end
    with live_lock:
        live[p.pid] = p
    stopped = None
    try:
        if progress is None:
            try:
                out, err = p.communicate(timeout=limit)
            except subprocess.TimeoutExpired:
                stopped = "timeout"
                kill_group(p)
                out, err = p.communicate()
        else:
            out_lines, err_lines = [], []
            started = last = time.monotonic()

            def read(stream, lines, seen):
                nonlocal last
                for line in stream:
                    lines.append(line)
                    if seen and progress.search(line.decode("utf-8", "replace")):
                        last = time.monotonic()

            readers = [threading.Thread(target=read, args=a, daemon=True)
                       for a in ((p.stdout, out_lines, False), (p.stderr, err_lines, True))]
            for r in readers:
                r.start()
            while not stopped:
                try:
                    p.wait(timeout=0.5)
                    break
                except subprocess.TimeoutExpired:
                    now = time.monotonic()
                    stopped = "timeout" if now - started > limit else "idle" if now - last > IDLE_LIMIT else None
            if stopped:
                kill_group(p)
                p.wait()
            for r in readers:
                r.join(timeout=10)
            out, err = b"".join(out_lines), b"".join(err_lines)
    except BaseException:
        kill_group(p)
        with contextlib.suppress(Exception):
            p.wait(timeout=10)
        raise
    finally:
        with live_lock:
            del live[p.pid]
    if ending.is_set():
        raise Terminated
    status = p.returncode
    if WINDOWS and status >= 0x8000_0000:
        status -= 1 << 32  # an exception's code; negative, as a signal's is
    return status, text(out), text(err), stopped


def text(output):
    return output.decode("utf-8", "replace").replace("\r\n", "\n")


def describe_exit(status):
    if status < 0 and WINDOWS:
        return f"exception {status + (1 << 32):#x}"
    if status < 0:
        with contextlib.suppress(ValueError):
            return f"{signal.Signals(-status).name} (signal {-status})"
        return f"signal {-status}"
    return f"exit {status}"


# ---------------------------------------------------------------------------------------------------------------------
# The iOS simulator


class Simulator:
    """A booted iOS simulator, and tools/ios_test_host in it, which gives a program its directory: a simulator shares
    the machine's files, but starts programs in a directory of its own. The host starts the program as a process of its
    own, or its app loads the program, whose process is then an app's."""

    APP = "mln-odin.test-host"  # Info.plist's

    def __init__(self, device, host, linker, app):
        self.device, self.host, self.app = device, host, app
        self.build_env = {**os.environ, "ODIN_CLANG_PATH": linker, "MLN_IOS_SDK": "iphonesimulator",
                          "MLN_IOS_LIBRARY": "1" if app else ""}

    def command(self, argv, cwd, env):
        """What runs argv in the directory, and its environment: a program in the simulator gets no variable of this
        machine's but those that say how to test."""
        env = {**os.environ, "SIMCTL_CHILD_MLN_IOS_PID_FILE": f"{cwd}.pid",
               **{f"SIMCTL_CHILD_{name}": value for name, value in env.items()
                  if name.startswith(("MLN_", "MTL_")) or os.environ.get(name) != value}}
        if self.app:
            return ["xcrun", "simctl", "launch", "--console", "--terminate-running-process", self.device, self.APP, cwd,
                    *argv], env
        return ["xcrun", "simctl", "spawn", self.device, self.host, "--exec", cwd, *argv], env

    def end(self, argv, cwd):
        """Ends the program that `command` started, which is no child of simctl's."""
        if self.app:
            subprocess.run(["xcrun", "simctl", "terminate", self.device, self.APP], capture_output=True, timeout=30)
            return
        with contextlib.suppress(OSError, ValueError, subprocess.SubprocessError):
            with open(f"{cwd}.pid", encoding="utf-8") as f:
                pid = int(f.read())
            command = subprocess.run(["ps", "-ww", "-o", "command=", "-p", str(pid)], capture_output=True, text=True,
                                     timeout=30).stdout
            if argv[0] in command:
                os.kill(pid, signal.SIGKILL)


# ---------------------------------------------------------------------------------------------------------------------
# Android


class Android:
    """An Android device behind adb, and tools/android_test_host on it. It shares no files with this machine: `install`
    copies what a package's tests start and load, and a program's report comes back in its output. A program for Android
    is a library, which a script beside it, named as the program is elsewhere, has the test host run."""

    REPORT = "--- mln-odin test report ---"  # the line before a program's report
    def __init__(self, device, directory, adb, nm, work):
        self.adb, self.nm = [adb, "-s", device], nm
        self.host = f"{directory}/host"  # build.sh put it there, and the tree's files that tests read into `tree`
        self.root = f"{directory}/run-{os.path.basename(os.path.dirname(work))}"
        self.environment = {"MLN_TEST_REPO_ROOT": f"{directory}/tree", "TMPDIR": self.root}
        self.roots = {}  # {a directory of this machine: its copy}

    def shell(self, script, limit=120):
        return subprocess.run([*self.adb, "shell", script], capture_output=True, text=True, timeout=limit, check=False)

    def script(self, program):
        """Writes the script that has the test host run the library `<program>.so`."""
        with open(program, "w", encoding="utf-8") as f:
            f.write(f'#!/system/bin/sh\nexec {self.host}/launcher.sh "$0.so" "$@"\n')
        os.chmod(program, 0o755)

    def list_tests(self, program, clause, tests):
        """Writes the names of the library's tests, for support/test_host. Returns why it can't, or ""."""
        listed = subprocess.run([self.nm, "-D", "--defined-only", f"{program}.so"], capture_output=True, text=True,
                                check=False)
        # Odin names a procedure that is private to its file `<package>::[<file>]::<name>`.
        symbol = re.compile(rf"(?m) T ({clause}::(?:\[[^\]]*\]::)?({IDENT}))$")
        with open(f"{program}.so.tests", "w", encoding="utf-8") as f:
            f.writelines(f"{clause} {name} {full}\n" for full, name in symbol.findall(listed.stdout) if name in tests)
        return listed.stderr if listed.returncode else ""

    def install(self, root):
        """Copies what was built in the directory to the device. Returns why it can't, or ""."""
        copy = self.roots[root] = f"{self.root}/{os.path.basename(root)}"
        self.shell(f"mkdir -p {copy}")
        built = [f"{root}/{d}" for d in ("deps", "examples", "bin") if os.path.isdir(f"{root}/{d}")]
        pushed = subprocess.run([*self.adb, "push", *built, copy], capture_output=True, text=True, timeout=600,
                                check=False)
        return "adb: " + last_words(pushed.stderr + pushed.stdout) if pushed.returncode else ""

    def remove(self, root):
        if copy := self.roots.pop(root, None):
            self.shell(f"rm -rf {copy}")

    def there(self, text):
        """The text with the paths of the directories that were copied as the device has them."""
        for root, copy in self.roots.items():
            text = text.replace(root, copy)
        return text

    def command(self, argv, cwd, env):
        """What runs argv in the directory's copy, which it makes and removes, and prints the report."""
        env = {name: value for name, value in env.items()
               if name.startswith("MLN_") or os.environ.get(name) != value} | self.environment
        cwd = self.there(cwd)
        line = " ".join(["exec", "env", *(shlex.quote(f"{n}={self.there(v)}") for n, v in env.items()),
                         *(shlex.quote(self.there(a)) for a in argv)])
        script = f"""mkdir -p {cwd} && cd {cwd} && ( sh -c 'echo $PPID' >{cwd}.pid; {line} )
            status=$?; echo; echo '{self.REPORT}'; cat {cwd}/report.json 2>/dev/null; cd /; rm -rf {cwd} {cwd}.pid
            exit $status"""
        return [*self.adb, "shell", script], None

    def ended(self, status, out):
        """(the program's status, its standard output, its report) from the end of `command`."""
        out, _, report = out.partition(f"\n{self.REPORT}\n")
        # The shell's 128 and the signal's number.
        return 128 - status if 128 < status < 128 + 65 else status, out, report

    def end(self, argv, cwd):
        """Ends the program that `command` started, which outlives its adb."""
        cwd, program = self.there(cwd), self.there(argv[0])
        with contextlib.suppress(subprocess.SubprocessError):
            self.shell(f"""pid=$(cat {cwd}.pid) && grep -qF {program} /proc/$pid/cmdline && kill -9 $pid
                rm -rf {cwd} {cwd}.pid""", 30)


# ---------------------------------------------------------------------------------------------------------------------
# Sources

IDENT = r"[A-Za-z_]\w*"
LITERAL = re.compile(r"""//[^\n]*|"(?:\\.|[^"\\\n])*"?|'(?:\\.|[^'\\\n])*'?|`[^`]*`?|/\*""")
NOT_NEWLINE = re.compile(r"[^\n]")
ATTRIBUTE = r"@\((?:[^()]|\([^()]*\))*\)"
ATTRIBUTE_LINE = re.compile(rf"^[ \t]*(?:{ATTRIBUTE}[ \t]*)+$")
PROC = re.compile(rf"^[ \t]*((?:{ATTRIBUTE}[ \t]*)*)({IDENT})[ \t]*::[ \t]*(?:#force_(?:no_)?inline[ \t]+)?proc\b(?!\s*\{{)")
WHEN_LINE = re.compile(r"^[ \t]*(?:\}[ \t]*)?(?:when\b|else\b)")
WHEN = re.compile(r"(\belse\b)?[ \t]*(?:\bwhen\b([^{]*))?\{")
IGNORED = re.compile(r"\brequire_ignored\s*\(")


@functools.cache
def blank(src, strings=True):
    """`src` with its comments, and with `strings` the insides of its string and rune literals, as spaces."""
    out, at = [], 0
    while m := LITERAL.search(src, at):
        a, b = m.span()
        out.append(src[at:a])
        if src[a] == "/":
            if src[a + 1] == "*":
                depth, b = 1, a + 2
                while b < len(src) and depth:
                    if src.startswith("/*", b):
                        depth, b = depth + 1, b + 2
                    elif src.startswith("*/", b):
                        depth, b = depth - 1, b + 2
                    else:
                        b += 1
            out.append(NOT_NEWLINE.sub(" ", src[a:b]))
        elif strings:
            closed = b - a >= 2 and src[b - 1] == src[a]
            out.append(src[a] + NOT_NEWLINE.sub(" ", src[a + 1:b - closed]) + (src[a] if closed else ""))
        else:
            out.append(src[a:b])
        at = b
    return "".join(out) + src[at:]


class Proc(NamedTuple):
    name: str
    attributes: str
    when: tuple  # the conditions of the `when` blocks around it, outermost first
    text: str  # the declaration, to the next one, without comments and strings


@functools.cache
def procs(src):
    """The procs that an Odin file declares at file scope or in file-scope `when` blocks."""
    code = blank(src)
    found = []  # (name, attributes, when, offset)
    blocks = []  # whether each open `{` is a file-scope `when`'s
    arms = []  # the arm of each such `when`: (the conditions of the arms before it, its own)
    closed = ((), "false")  # the arm that ended last, which an `else` follows
    parens = 0
    attributes = ""
    offset = 0
    for line in code.split("\n"):
        at_file_scope = parens == 0 and all(blocks)
        if at_file_scope:
            if ATTRIBUTE_LINE.match(line):
                attributes += line
            elif line.strip():
                if m := PROC.match(line):
                    found.append((m[2], attributes + m[1], tuple(map(condition, arms)), offset))
                attributes = ""
        is_when = at_file_scope and WHEN_LINE.match(line)
        for c in line:
            if c == "{":
                blocks.append(bool(is_when) and all(blocks))
                if blocks[-1]:
                    m = WHEN.search(line)
                    arms.append(((*closed[0], closed[1]) if m[1] else (), (m[2] or "").strip()))
            elif c == "}":
                if blocks and blocks.pop():
                    closed = arms.pop()
            elif c in "([":
                parens += 1
            elif c in ")]":
                parens = max(0, parens - 1)
        offset += len(line) + 1
    ends = [f[3] for f in found[1:]] + [len(code)]
    return [Proc(name, attrs, when, code[start:end]) for (name, attrs, when, start), end in zip(found, ends)]


def condition(arm):
    """One condition for an arm of a `when`: `!(A) && (B)` for the second of `when A {} else when B {}`."""
    earlier, own = arm
    if not earlier:
        return own
    return " && ".join([f"!({c})" for c in earlier] + ([f"({own})"] if own else []))


def is_test(proc):
    return re.search(r"[(,]\s*test\s*[,)]", proc.attributes) is not None


# What holds in the `#+build` lines of this build, of those that the tree uses.
HERE_TAGS = {SYSTEM, f"{SYSTEM}:default", ARCH}
IOS_TAGS = {"darwin", "darwin:ios", "arm64"}
ANDROID_TAGS = {"linux", "linux:android"}


def builds_here(name, src, tags):
    """Whether the compiler takes the file for the target: what its name and its `#+build` lines say."""
    parts = name.removesuffix(".odin").split("_")
    if len(parts) > 1 and parts[-1] in {"darwin", "windows", "linux", "freebsd", "js", "wasi"} - tags:
        return False
    for line in src.splitlines():
        if line.startswith("package "):
            break
        if line.startswith("#+build"):
            alternatives = [a.split() for a in line.removeprefix("#+build").split(",")]
            if not any(a and all((t.lstrip("!") in tags) != t.startswith("!") for t in a)
                       for a in alternatives):
                return False
    return True


class Sources:
    """The files of the collection's packages, read once."""

    def __init__(self, coll, tags):
        self.coll, self.tags = coll, tags
        self.packages = {}

    def files(self, pkg):
        """{file name: text} of a package, which is empty for a directory without Odin files."""
        if pkg not in self.packages:
            directory = os.path.join(self.coll, pkg)
            names = sorted(os.listdir(directory)) if os.path.isdir(directory) else []
            self.packages[pkg] = {}
            for name in names:
                if name.endswith(".odin"):
                    with open(os.path.join(directory, name), encoding="utf-8") as f:
                        self.packages[pkg][name] = f.read()
        return self.packages[pkg]

    def clause(self, pkg):
        return next(m[1] for src in self.files(pkg).values()
                    if (m := re.search(rf"(?m)^package[ \t]+({IDENT})", blank(src))))

    def declares_main(self, pkg):
        return any(p.name == "main" for src in self.files(pkg).values() for p in procs(src))

    def tests(self, pkg):
        """{test: (its file, its Proc)} for the `@(test)` procs of the files that build here."""
        return {p.name: (name, p) for name, src in self.files(pkg).items()
                if "test" in src and builds_here(name, src, self.tags) for p in procs(src) if is_test(p)}

    def is_program(self, pkg):
        """Whether the package runs its tests itself, on the main thread, say: one under tests/ with a `main` and without
        an `@(test)`."""
        return "/tests/" in pkg and self.declares_main(pkg) and not any(
            is_test(p) for src in self.files(pkg).values() for p in procs(src))

    def is_program_elsewhere(self, pkg):
        """Whether the program's tests are for one system only, not this one: under a `when ODIN_OS == .Darwin`, say."""
        systems = {m[1].lower() for src in self.files(pkg).values()
                   for m in re.finditer(r"\bwhen ODIN_OS == \.(\w+)", blank(src))}
        return bool(systems) and not systems & self.tags


# ---------------------------------------------------------------------------------------------------------------------
# Gates


class Unknown(Exception):
    """A `when` condition that Gates can't evaluate."""


TOKEN = re.compile(r'\s*(&&|\|\||==|!=|[!(),]|#config\b|\.?\w+(?:\.\w+)?|"[^"]*")')
CONSTANTS = {"ODIN_TEST": True, "ODIN_OS": f".{SYSTEM.capitalize()}", "ODIN_ARCH": f".{ARCH}", "ODIN_DISABLE_ASSERT": False,
             "ODIN_DEBUG": False, "ODIN_PLATFORM_SUBTARGET": ".Default", "true": True, "false": False}
TARGETS = [{"ODIN_OS": os_, "ODIN_ARCH": arch, "ODIN_PLATFORM_SUBTARGET": subtarget}
           for os_, subtarget in ((".Darwin", ".Default"), (".Linux", ".Default"), (".Windows", ".Default"),
                                  (".Linux", ".Android"))
           for arch in (".arm64", ".amd64")]
ELSEWHERE = "elsewhere"  # the gate of a test that only another system's build has


class Gates:
    """Evaluates a package's file-scope `when` conditions over the `#config` constants that they name, there or in a
    package that it imports, and finds the defines that build what a condition leaves out."""

    def __init__(self, sources, pkg, defines, constants):
        self.sources, self.pkg, self.constants = sources, pkg, constants
        self.given = dict(d.split("=", 1) for d in defines)
        self.declared = {}  # package -> {name: [(a file's text without comments, where its value begins there)]}
        self.read = {}  # boolean define -> its value in this build, for those that the last evaluations read
        self.target = {}  # the constants of another target, while it is asked about

    def package_code(self, pkg):
        return [blank(src, strings=False) for src in self.sources.files(pkg).values()]

    def declarations(self, pkg, name):
        if pkg not in self.declared:
            self.declared[pkg] = names = collections.defaultdict(list)
            for src in self.package_code(pkg):
                for m in re.finditer(rf"(?m)^({IDENT})[ \t]*::[ \t]*", src):
                    names[m[1]].append((src, m.end()))
        return self.declared[pkg].get(name, ())

    def constant(self, pkg, name, over, busy):
        if name in self.target:
            return self.target[name]
        if name in self.constants:
            return self.constants[name]
        if name.startswith("."):
            return name
        if (pkg, name) in busy:
            raise Unknown(name)
        found = set()
        for src, start in self.declarations(pkg, name):
            expression = []
            for line in src[start:].split("\n"):
                expression.append(line.strip())
                if "".join(expression) and not re.search(r"(&&|\|\||[(,!])$", line.strip()):
                    break
            found.add(" ".join(expression).strip())
        if len(found) != 1:
            raise Unknown(f"{name} has {len(found)} declarations")
        return self.evaluate(pkg, found.pop(), over, busy | {(pkg, name)})

    def imported(self, pkg, alias, file):
        """The package that `alias` names in the file, or in any file of the package."""
        own = [blank(self.sources.files(pkg)[file], strings=False)] if file else []
        for src in own + self.package_code(pkg):
            for name, path in re.findall(r'import[ \t]+(\w+)?[ \t]*"mln:([^"]+)"', src):
                if (name or os.path.basename(path)) == alias:
                    return path
        raise Unknown(alias)

    def evaluate(self, pkg, text, over, busy=frozenset(), file=None):
        tokens, at = [], 0
        while text[at:].strip():
            m = TOKEN.match(text, at)
            if not m:
                raise Unknown(text)
            tokens.append(m[1])
            at = m.end()
        tokens.reverse()  # a stack: the next token is the last

        def take(want=None):
            if not tokens or (want and tokens[-1] != want):
                raise Unknown(text)
            return tokens.pop()

        def boolean(v):
            if not isinstance(v, bool):
                raise Unknown(text)
            return v

        # Both sides of && and || are always evaluated, so that `read` holds every define they read.
        def either():
            v = both()
            while tokens and tokens[-1] == "||":
                take()
                v = boolean(both()) | boolean(v)
            return v

        def both():
            v = compare()
            while tokens and tokens[-1] == "&&":
                take()
                v = boolean(compare()) & boolean(v)
            return v

        def compare():
            v = unary()
            if tokens and tokens[-1] in ("==", "!="):
                return (take() == "==") == (v == unary())
            return v

        def unary():
            t = take()
            if t == "!":
                return not boolean(unary())
            if t == "(":
                v = either()
                take(")")
                return v
            if t == "#config":
                take("(")
                name = take()
                take(",")
                v = either()
                take(")")
                if name in self.given:
                    v = {"true": True, "false": False}.get(self.given[name], self.given[name])
                if isinstance(v, bool):
                    self.read.setdefault(name, v)
                    v = over.get(name, v)
                return v
            if t.startswith('"') or t.isdigit():
                return t
            if "." in t[1:]:
                alias, _, name = t.partition(".")
                return self.constant(self.imported(pkg, alias, file), name, over, busy)
            return self.constant(pkg, t, over, busy)

        v = either()
        if tokens:
            raise Unknown(text)
        return v

    def gate(self, file, conditions):
        """None when this build has what the file declares under the conditions. Else the fewest defines
        ("NAME=VALUE") that build it here, ELSEWHERE when only another system's build has it, or () when none do or a
        condition can't be read."""
        self.read = {}

        def holds(over):
            values = [self.evaluate(self.pkg, c, over, file=file) for c in conditions]
            if not all(isinstance(v, bool) for v in values):
                raise Unknown(" && ".join(conditions))
            return all(values)

        def needed():
            if holds({}):
                return ()
            names = sorted(self.read)
            for n in range(1, min(3, len(names)) + 1):
                for flipped in itertools.combinations(names, n):
                    over = {name: not self.read[name] for name in flipped}
                    if holds(over):
                        return tuple(f"{name}={str(v).lower()}" for name, v in over.items())
            return None

        try:
            here = needed()
            if here is not None:
                return here or None
            for self.target in TARGETS:
                if needed() is not None:
                    return ELSEWHERE
        except Unknown:
            pass
        finally:
            self.target = {}
        return ()


# ---------------------------------------------------------------------------------------------------------------------
# Running a package's tests


@dataclass
class Test:
    """What became of a test."""

    status: str  # of STATUSES
    reason: str = ""
    file: str = ""
    defines: tuple = ()  # of the feature defines, those that build it


@dataclass
class Result:
    tests: dict = field(default_factory=dict)  # name -> Test
    unmatched: list = field(default_factory=list)  # the names and globs asked for that name no test
    build_error: str = ""
    not_run: str = ""  # why nothing ran, when that isn't the code's fault
    elsewhere: bool = False  # whether every file with a test is for other systems


class Build(NamedTuple):
    root: str  # its directory
    binary: str
    env: dict = {}  # where its tests find the programs that they start
    error: str = ""  # a Result's build_error
    not_run: str = ""  # and its not_run


class Runner:
    def __init__(self, args):
        self.args = args
        self.simulator = self.android = None
        self.system = SYSTEM
        self.target, self.constants, tags = [], CONSTANTS, HERE_TAGS
        if args.ios:
            self.simulator = Simulator(args.ios, args.ios_host, args.ios_linker, args.ios_app)
            self.target = ["-target:darwin_arm64", "-subtarget:iphonesimulator"]
            self.constants = CONSTANTS | {"ODIN_ARCH": ".arm64", "ODIN_PLATFORM_SUBTARGET": ".iPhoneSimulator"}
            tags = IOS_TAGS
        if args.android:
            self.android = Android(args.android, args.android_directory, args.android_adb, args.android_nm, args.work)
            self.system = "linux"
            self.target = args.android_flags
            arch = next(f for f in args.android_flags if f.startswith("-target:")).rpartition("_")[2]
            self.constants = CONSTANTS | {"ODIN_OS": ".Linux", "ODIN_ARCH": f".{arch}",
                                          "ODIN_PLATFORM_SUBTARGET": ".Android"}
            tags = ANDROID_TAGS | {arch}
        self.sources = Sources(args.coll, tags)
        self.package_defines = {p: ds.split(",")
                                for p, ds in (x.split(":", 1) for x in args.package_defines.split())}
        self.jobs = 1 if args.ios_app else args.jobs or JOBS
        self.builders = ThreadPoolExecutor(max_workers=args.builds)
        self.ahead = {}  # {(package, *the defines given): the future of its Build}
        self.said = []  # lines in which tests say that they left something out ("skipped: no Metal device")
        self.missing = {}  # {test's proc: what it needs that this system has not}

    def defines(self, pkg, more=()):
        """NAME -> VALUE for a build of the package, the later ones first in effect."""
        return dict(d.split("=", 1) for d in [*self.package_defines.get(pkg, []), *more])

    def compile(self, pkg, out, flags, defines):
        """Builds a package. Returns (the compiler's errors, "" when it built; why there is no result, or "")."""
        command, library = "build", "-build-mode:dll" in flags
        if self.android and not library:
            # A program, which is a library there; only `odin test` builds one with the tests.
            command = "test" if "-build-mode:test" in flags else "build"
            flags = [*(f for f in flags if f != "-build-mode:test"), "-build-mode:dll"]
            self.android.script(out)
            out += ".so"
        argv = [self.args.odin, command, os.path.join(self.args.coll, pkg), f"-collection:mln={self.args.coll}",
                *self.target, *flags,
                *(f"-define:{n}={v}" for n, v in defines.items()), "-ignore-unused-defineables",
                "-error-pos-style:unix", "-terse-errors", f"-out:{out}"]
        for attempt in (1, 2, 3):
            status, stdout, stderr, stopped = run(argv, self.args.work, COMPILE_LIMIT,
                                                  self.simulator and self.simulator.build_env)
            if status == 0 and not stopped:
                return "", ""
            lines = [l for l in (stderr + stdout).splitlines() if l.strip()]
            if stopped:
                return "", f"the compiler timed out building {pkg}"
            if status > 0 or any(re.match(r"\S+:\d+:\d+: ", l) for l in lines):
                break
            # A signal ended it. A kill comes from outside, for lack of memory as a rule. The compiler's own crash is
            # a race between its module threads, which another run may not meet, and one module has none.
            killed = not WINDOWS and -status in (signal.SIGKILL, signal.SIGTERM, signal.SIGINT, signal.SIGHUP)
            if killed and attempt == 2:
                return "", f"the compiler was killed twice building {pkg} ({describe_exit(status)}): run it again"
            if attempt == 2:
                argv.append("-use-single-module")
            if attempt < 3:
                print(f"the compiler ended with {describe_exit(status)} building {pkg}; running it once more",
                      file=sys.stderr, flush=True)
        return "\n".join(lines[:30]) or f"the compiler failed ({describe_exit(status)}) without a message", ""

    def build_programs(self, pkg, root):
        """Builds what the package's tests load and start: for a tests/ package the crate's examples/<name> as
        <root>/examples/lib<name>.dylib or .so, or <name>.dll, and the programs named in `testkit.bin_exe("<name>")`. Returns (their
        environment, errors, why there is no result)."""
        crate = pkg.split("/tests/")[0]
        examples = os.path.join(self.args.coll, crate, "examples")
        for name in sorted(os.listdir(examples)) if crate != pkg and os.path.isdir(examples) else []:
            example = f"{crate}/examples/{name}"
            if not self.sources.files(example):
                continue
            os.makedirs(f"{root}/examples", exist_ok=True)
            # Only its `@(export)` procs are visible, as in a Rust cdylib: the runtime's symbols are the host's too.
            exported = [m[1] if (m := re.search(r'link_name\s*=\s*"([^"]+)"', p[0])) else p[1]
                        for src in self.sources.files(example).values()
                        for p in re.findall(rf"(?m)^(@\([^()]*\bexport\b[^()]*\))\s*({IDENT})\s*::\s*proc",
                                            blank(src, strings=False))]
            exports = f"{root}/examples/{name}.exports"
            with open(exports, "w") as f:
                if self.system == "darwin":
                    f.writelines(f"_{symbol}\n" for symbol in exported)
                elif self.system == "windows":
                    f.writelines(f"{line}\n" for line in ["EXPORTS", *exported])
                else:
                    f.write(f"{{ global: {' '.join(f'{symbol};' for symbol in exported)} local: *; }};\n")
            library, flag = {"darwin": (f"lib{name}.dylib", "-Wl,-exported_symbols_list,"),
                             "windows": (f"{name}.dll", "/DEF:")}.get(
                                 self.system, (f"lib{name}.so", "-Wl,--version-script="))
            # On Windows the entry point is DllMain, which starts the library's Odin runtime.
            entry = [] if WINDOWS else ["-no-entry-point"]
            errors, why = self.compile(
                example, f"{root}/examples/{library}",
                ["-build-mode:dll", *entry, f"-extra-linker-flags:{flag}{exports}"],
                self.defines(example))
            if errors or why:
                return {}, f"{example} does not build:\n{errors}" if errors else "", why
        env = {}
        named = re.compile(r'\bbin_exe\(\s*"([^"]+)"')
        programs = {name for src in self.sources.files(pkg).values() if "bin_exe(" in src
                    for name in named.findall(blank(src, strings=False))}
        program = f"{crate}/main" if self.sources.files(f"{crate}/main") else crate
        for name in sorted(programs):
            if not self.sources.declares_main(program):
                return {}, f"its tests start {name!r}, but {crate} has no main package", ""
            os.makedirs(f"{root}/bin", exist_ok=True)
            out = f"{root}/bin/{name}{EXE}"
            errors, why = self.compile(program, out, ["-o:minimal", *STACK_FLAGS], self.defines(program))
            if errors or why:
                return {}, f"{program} does not build:\n{errors}" if errors else "", why
            env["MLN_BIN_EXE_" + re.sub(r"\W", "_", name.upper())] = out
        return env, "", ""

    def run_binary(self, argv, root, limit, env, progress=None):
        """Runs a test binary in an empty directory. Returns (exit status, stderr, stdout, why it was stopped, the
        tests of its report by name or None)."""
        cwd = tempfile.mkdtemp(prefix="run-", dir=root)
        end = None
        if simulator := self.simulator:
            program = argv
            argv, env = simulator.command(program, cwd, env)
            end = lambda: simulator.end(program, cwd)
        elif android := self.android:
            program = argv
            argv, env = android.command(program, cwd, env)
            end = lambda: android.end(program, cwd)
        for _ in range(3):
            status, out, err, stopped = run(argv, cwd, limit, env, progress, end)
            # simctl fails when it launches no app, as it may while the one before still ends, and not when the app does.
            if not self.args.ios_app or status == 0 or stopped:
                break
        written = ""
        if self.android:
            status, out, written = self.android.ended(status, out)
        self.said += [line.strip() for text in (out, err)
                      for line in re.findall(r"(?m)(?:^|\s)(skipp(?:ed:|ing) .*)$", text)]
        self.missing |= re.findall(rf"(?m):(\w+)\(\)\] {NOT_HERE}(.*)$", out + err)
        report = None
        with contextlib.suppress(OSError, ValueError):
            if not self.android:
                with open(f"{cwd}/report.json", encoding="utf-8") as f:
                    written = f.read()
            report = {t["name"]: t for tests in json.loads(written)["packages"].values() for t in tests}
        return status, err, out, stopped, report

    def run_together(self, clause, binary, names, every, root, env):
        """Runs the tests in one process. Returns {name: Test}, without those that it did not finish when it hung or
        died."""
        argv = [binary] if every else [binary, "-tests:" + ",".join(f"{clause}.{n}" for n in names)]
        status, err, _, stopped, report = self.run_binary(
            argv, root, BINARY_LIMIT, env, re.compile(r"changed state to|Test timed out after"))
        states, timed_out = test_states(err)
        # A report without tests that ran is of a child that a test started in the same directory.
        if report is not None and not stopped and status >= 0 and all(n in report for n in names if n in states):
            missing = {n: Test("fail", NOT_BUILT) for n in names if n not in report}
            return missing | {n: reported(t) for n, t in report.items()}
        tests = {}
        for n in names:
            if n in timed_out:
                tests[n] = Test("fail", timed_out[n])
            elif states.get(n) == "Successful":
                tests[n] = Test("pass")
            elif states.get(n) == "Running" and stopped:
                tests[n] = Test("fail", hung(f"after {BINARY_LIMIT}s" if stopped == "timeout"
                                             else f"and no test started or finished for {IDLE_LIMIT}s"))
        why = "hung" if stopped else f"died ({describe_exit(status)}) without a report"
        rest = len(names) - len(tests)
        print(f"{clause}: the test binary {why}" + (f"; running {rest} tests again, one per process" if rest else ""),
              file=sys.stderr, flush=True)
        return tests

    def run_alone(self, clause, binary, name, root, env):
        status, err, _, stopped, report = self.run_binary([binary, f"-tests:{clause}.{name}"], root, TEST_LIMIT, env)
        if stopped:
            return Test("fail", hung(f"after {TEST_LIMIT}s"))
        if status >= 0 and report and name in report:
            return reported(report[name])
        if "No test found" in err:
            return Test("fail", NOT_BUILT)
        return Test("fail", f"crashed with {describe_exit(status)}: {last_words(err)}")

    def run_program(self, binary, patterns, root, env):
        """Runs a program that lists and runs its tests itself, through libtest's `--list`, `--exact` and
        `--format json`, each test in a process of its own. Returns ({name: Test}, the unmatched patterns)."""
        def events(out):
            for line in out.splitlines():
                with contextlib.suppress(ValueError):
                    event = json.loads(line)
                    if isinstance(event, dict) and event.get("type") == "test":
                        yield event.get("name"), event.get("event")

        status, err, out, stopped, _ = self.run_binary([binary, "--list", "--format", "json"], root, TEST_LIMIT, env)
        if status != 0 or stopped:
            return {"--list": Test("fail", f"failed ({describe_exit(status)}): {last_words(err or out)}")}, []
        names, unmatched = select([n for n, event in events(out) if event == "discovered"], patterns)

        def one(name):
            status, err, out, stopped, _ = self.run_binary(
                [binary, "--exact", name, "--format", "json"], root, TEST_LIMIT, env)
            ended = [event for n, event in events(out) if n == name]
            if stopped:
                return Test("fail", hung(f"after {TEST_LIMIT}s"))
            if status == 0 and "ignored" in ended:
                return Test("skipped", "the program ignores it")
            if status == 0 and "ok" in ended:
                return Test("pass")
            return Test("fail", f"failed with {describe_exit(status)}: {last_words(err + out)}")

        with ThreadPoolExecutor(max_workers=self.jobs) as pool:
            return dict(zip(names, pool.map(one, names))), unmatched

    def build(self, pkg, defines):
        """Builds the package's test binary, or its program with a harness of its own, and what the tests start."""
        root = tempfile.mkdtemp(prefix="tests-", dir=self.args.work)
        binary = f"{root}/deps/t{EXE}"
        env, error, not_run = self.build_programs(pkg, root)
        if not error and not not_run:
            os.makedirs(f"{root}/deps")
            flags = ["-o:none", *STACK_FLAGS]
            build_defines = self.defines(pkg, [*RUNNER_DEFINES, *defines])
            if not self.sources.is_program(pkg):
                flags += ["-build-mode:test"]
                if self.android and self.sources.declares_main(pkg):
                    build_defines["MLN_TEST_HOST_MAIN"] = "true"
                # The runner logs each state, so that a binary that hangs or dies tells which tests it finished.
                build_defines |= {"ODIN_TEST_JSON_REPORT": "report.json", "ODIN_TEST_LOG_STATE_CHANGES": "true"}
            error, not_run = self.compile(pkg, binary, flags, build_defines)
        return Build(root, binary, env, error, not_run)

    def build_ahead(self, pkg, patterns, defines):
        """Has the builds that run_package, or run_gated, takes made beside the tests that run meanwhile."""
        if self.args.gated:
            builds = [[*defines, *needed] for needed in sorted(self.gated_builds(pkg, patterns, defines)) if needed]
        else:
            tests, gates = self.sources.tests(pkg), self.gates(pkg, defines)
            builds = [defines] if self.sources.is_program(pkg) or set(select(tests, patterns)[0]) - gates.keys() else []
        for given in builds:
            if (pkg, *given) not in self.ahead:
                self.ahead[pkg, *given] = self.builders.submit(self.build, pkg, given)

    def build_and_run(self, pkg, names, every, patterns, defines, result):
        """Builds the package's test binary and runs the tests `names` (`every`: all that it has) into `result`, or for
        a program with a harness of its own (`names` None) those that match the patterns."""
        program = names is None
        build = self.ahead[pkg, *defines].result() if (pkg, *defines) in self.ahead else self.build(pkg, defines)
        root, binary, env, result.build_error, result.not_run = build
        try:
            if self.android and not (result.build_error or result.not_run):
                result.not_run = (not program and self.android.list_tests(
                    binary, self.sources.clause(pkg), self.sources.tests(pkg))) or self.android.install(root)
            if result.build_error or result.not_run:
                for n in names or []:
                    result.tests[n] = Test("not run", "its build did not finish") if result.not_run \
                        else Test("fail", "test build failed")
                return
            env = {**os.environ, **({} if self.android else TEST_ENV), **env}
            if program:
                result.tests, result.unmatched = self.run_program(binary, patterns, root, env)
                return
            clause = self.sources.clause(pkg)
            if not self.args.isolated and not under(pkg, ISOLATED):
                result.tests |= self.run_together(clause, binary, names, every, root, env)
            rest = [n for n in names if n not in result.tests]
            with ThreadPoolExecutor(max_workers=1 if under(pkg, ONE_AT_A_TIME) else self.jobs) as pool:
                result.tests |= zip(rest, pool.map(lambda n: self.run_alone(clause, binary, n, root, env), rest))
        finally:
            for t in result.tests.values():
                t.reason = t.reason.replace(root + "/", "")
            if self.android:
                self.android.remove(root)
            shutil.rmtree(root, ignore_errors=True)

    def run_package(self, pkg, patterns, defines):
        """Runs the package's tests that match the patterns (every test without any) in a build with the defines."""
        result = Result()
        if self.sources.is_program(pkg):
            self.build_and_run(pkg, None, True, patterns, defines, result)
            files = {p.name: name for name, src in self.sources.files(pkg).items() for p in procs(src)}
            for n, t in result.tests.items():
                t.file = self.shown(pkg, files.get(n))
            result.elsewhere = not (result.tests or patterns or result.build_error or result.not_run) \
                and self.sources.is_program_elsewhere(pkg)
            return result
        tests = self.sources.tests(pkg)
        result.elsewhere = not tests and not patterns
        chosen, result.unmatched = select(tests, patterns)
        gates = self.gates(pkg, defines)
        names = [n for n in chosen if n not in gates]
        if names:
            self.build_and_run(pkg, names, len(names) == len(tests) - len(gates), patterns, defines, result)
        for n in chosen:
            if gates.get(n) == ELSEWHERE:
                result.tests[n] = Test("skipped", OTHER_SYSTEM)
            elif n in gates:
                why = f"needs {' '.join(gates[n])}" if gates[n] else "no feature define builds it on this machine"
                result.tests[n] = Test("gated", f"compiled out by `when {' && '.join(tests[n][1].when)}`: {why}",
                                       defines=gates[n])
        for n, t in result.tests.items():
            file, proc = tests.get(n, (None, None))
            t.file = self.shown(pkg, file)
            if t.status == "pass" and n in self.missing:
                t.status, t.reason = "skipped", NOT_HERE + self.missing[n]
            elif t.status == "pass" and proc and IGNORED.search(proc.text) and RUN_IGNORED not in defines:
                t.status, t.reason = "skipped", "ignored (`#[ignore]`); `build.sh test --run-ignored` runs it"
        return result

    def gates(self, pkg, defines):
        """{test: the defines that build it} for the tests that a build with `defines` leaves out."""
        gates = Gates(self.sources, pkg, [f"{n}={v}" for n, v in
                                          self.defines(pkg, [*RUNNER_DEFINES, *defines]).items()], self.constants)
        found = {n: gates.gate(file, p.when) for n, (file, p) in self.sources.tests(pkg).items() if p.when}
        return {n: need for n, need in found.items() if need is not None}

    def gated_builds(self, pkg, patterns, defines):
        """{the defines that build them: the package's gated tests that match the patterns}."""
        gates, builds = self.gates(pkg, defines), collections.defaultdict(list)
        for n in select(sorted(n for n in gates if gates[n] != ELSEWHERE), patterns)[0]:
            builds[gates[n]].append(n)
        return builds

    def run_gated(self, pkg, patterns, defines):
        """Runs the package's gated tests that match the patterns, in a build for each set of defines that they need.
        Returns None when it has none."""
        builds = self.gated_builds(pkg, patterns, defines)
        if not builds:
            return None
        result = Result()
        for needed, of in sorted(builds.items()):
            if not needed:
                for n in of:
                    file, proc = self.sources.tests(pkg)[n]
                    result.tests[n] = Test("fail", "no define that builds it was found: `when "
                                           f"{' && '.join(proc.when)}`", self.shown(pkg, file))
                continue
            r = self.run_package(pkg, of, [*defines, *needed])
            for what in ("build_error", "not_run"):
                if getattr(r, what) and not getattr(result, what):
                    setattr(result, what, f"with {' '.join(needed)}: {getattr(r, what)}")
            for n in of:
                t = r.tests[n]
                if t.status == "gated":  # another gate, which the conditions don't show
                    t.status, t.reason = "fail", f"{NOT_BUILT} with {' '.join(needed)}"
                t.defines = needed
                result.tests[n] = t
        return result

    def shown(self, pkg, file):
        return f"{pkg}/{file}" if file else ""


def select(names, patterns):
    """The names that equal or match a pattern, every one without patterns, and the patterns that match none."""
    if not patterns:
        return list(names), []
    hits = [[n for n in names if n == p or fnmatch.fnmatchcase(n, p)] for p in patterns]
    return list(dict.fromkeys(itertools.chain(*hits))), [p for p, h in zip(patterns, hits) if not h]


def reported(test):
    if test["success"]:
        return Test("pass")
    return Test("fail", test.get("fail_reason") or "failed")


def hung(how):
    return f"hung: no result {how}, so it is blocked where the runner can't stop it (look for a join, a lock or a wait " \
           "on a thread that never finishes)"


def last_words(err):
    """What a process that died without a report says of its end: the last errors, or the last lines."""
    lines = [l.strip() for l in err.splitlines() if l.strip()]
    crash = [l for l in lines if "A thread started by a test has caught an unrecoverable error" in l][:1]
    errors = [l for l in lines if re.search(r"\[(FATAL|ERROR)|\bpanic\b|assertion", l) and l not in crash]
    return " | ".join(crash + errors[-2:] or lines[-3:])


def test_states(err):
    """({test: its last state}, {test: why it failed}) from the lines that core:testing's runner logs. It doesn't log a
    change for a test that outlives its time limit, and names the other running tests then: the one that it leaves out
    is the one."""
    states, reasons = {}, {}
    lines = err.splitlines()
    for i, line in enumerate(lines):
        if m := re.search(r"Test #\d+ \w+\.(\w+) changed state to (\w+)\.", line):
            states[m[1]] = m[2]
        elif m := re.search(r"(Test timed out after .*?\.)\s*$", line):
            others = set()
            for following in lines[i + 1:]:
                if o := re.match(r"\s+- \w+\.(\w+) - \(has been running", following):
                    others.add(o[1])
                elif following.strip() and not following.strip().startswith("Other tests"):
                    break
            running = [n for n, state in states.items() if state == "Running" and n not in others]
            if len(running) == 1:
                reasons[running[0]] = m[1]
    return states, reasons


# ---------------------------------------------------------------------------------------------------------------------
# Reports, which tools/parity reads: core:testing's shape without timings, each test with its `status` and `file`, and
# with the reason when it did not pass


def report_entry(name, test):
    entry = {"name": name, "success": test.status in ("pass", "skipped"), "status": test.status}
    if test.file:
        entry["file"] = test.file
    if test.defines:
        entry["defines"] = list(test.defines)
    if test.status != "pass":
        entry["skip_reason" if entry["success"] else "fail_reason"] = test.reason or test.status
    return entry


def store_report(path, clause, entries):
    data = {"packages": {clause: entries}, "total": len(entries), "success": sum(e["success"] for e in entries)}
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path + ".tmp", "w", encoding="utf-8") as f:
        json.dump(data, f, indent="\t")
        f.write("\n")
    os.replace(path + ".tmp", path)


def write_report(path, clause, result):
    if result.build_error or result.not_run:
        # An older report would read as this tree's.
        with contextlib.suppress(FileNotFoundError):
            os.unlink(path)
        return
    store_report(path, clause, [report_entry(n, t) for n, t in result.tests.items()])


def merge_report(path, clause, result):
    """Puts the results of gated tests in the place of the package's gated entries. Returns why it can't, or None."""
    try:
        with open(path, encoding="utf-8") as f:
            entries = json.load(f)["packages"][clause]
    except (OSError, ValueError, KeyError):
        return f"no report {path} to add the results to: run build.sh test without --gated first"
    done = {n: report_entry(n, t) for n, t in result.tests.items() if t.reason != "test build failed"}
    kept = [done.pop(e["name"], e) for e in entries]
    store_report(path, clause, kept + list(done.values()))
    return None


# ---------------------------------------------------------------------------------------------------------------------
# Output


def counts_text(counts, leaks):
    parts = [f"{counts['pass']} pass"]
    if counts["fail"]:
        parts.append(f"{counts['fail']} fail" + (f" ({leaks} leak)" if leaks else ""))
    return ", ".join(parts + [f"{counts[s]} {s}" for s in STATUSES[2:] if counts[s]])


def state_of(result, counts):
    if result.build_error or result.not_run:
        return "ERROR"
    if result.unmatched or counts["fail"]:
        return "FAIL"
    if result.elsewhere:
        return "OTHER OS"
    return next((s.upper() for s in ("pass", "skipped", "gated") if counts[s]), "NO TESTS")


def main():
    ap = argparse.ArgumentParser()
    for name in ("--coll", "--odin", "--reports", "--work", "--packages"):
        ap.add_argument(name, required=True)
    ap.add_argument("--defines", type=shlex.split, default=[])  # NAME=VALUE ...
    ap.add_argument("--package-defines", default="")  # <package>:NAME=VALUE,... ...
    ap.add_argument("--jobs", type=lambda n: int(n or 0), default=0)
    ap.add_argument("--builds", type=int, default=1)  # how many packages build at once
    ap.add_argument("--ios")  # the simulator to run in, with the test host for it and the linker of its programs
    ap.add_argument("--ios-host")
    ap.add_argument("--ios-linker")
    ap.add_argument("--android")  # the device to run on, with where its files are, the tools for it and the target
    for name in ("--android-directory", "--android-adb", "--android-nm"):
        ap.add_argument(name)
    ap.add_argument("--android-flags", type=shlex.split, default=[])
    for name in ("--ios-app", "--isolated", "--gated", "--run-ignored", "--verbose"):
        ap.add_argument(name, action="store_true")
    ap.add_argument("patterns", nargs="*")
    args = ap.parse_args()
    runner = Runner(args)
    defines = args.defines + ([RUN_IGNORED] if args.run_ignored else [])

    total, states, gates = collections.Counter(), collections.Counter(), collections.Counter()
    missing = collections.Counter()
    leaks = said = 0
    packages = args.packages.split()
    upcoming = iter(packages)
    for pkg in itertools.islice(upcoming, 2 * args.builds):
        runner.build_ahead(pkg, args.patterns, defines)
    for pkg in packages:
        if following := next(upcoming, None):
            runner.build_ahead(following, args.patterns, defines)
        runner.said.clear()
        runner.missing.clear()
        clause = runner.sources.clause(pkg)
        report = os.path.join(args.reports, f"{clause}.json")
        if args.gated:
            result = runner.run_gated(pkg, args.patterns, defines)
            if result is None:
                continue
        else:
            result = runner.run_package(pkg, args.patterns, defines)
        counts, needed, absent = collections.Counter(), collections.Counter(), collections.Counter()
        lines, leaked = [], 0
        for name, t in sorted(result.tests.items()):
            if result.build_error and t.reason == "test build failed":
                continue
            counts[t.status] += 1
            leaked += t.status == "fail" and t.reason.startswith(LEAK)
            if t.status == "gated":
                needed[" ".join(t.defines) or "no define"] += 1
            if t.status == "skipped" and t.reason.startswith((NOT_HERE, OTHER_SYSTEM)):
                absent[t.reason] += 1
            if t.status == "fail" or args.verbose:
                line = f"    {t.status.upper():<14} {name}"
                if t.defines and t.status != "gated":
                    line += f"  [{' '.join(t.defines)}]"
                if t.status != "pass" and t.reason:
                    line += f"  -- {t.reason.splitlines()[0][:300]}"
                lines.append(line)
        lines += [f"    {n} gated by {defines_}" for defines_, n in needed.most_common()]
        lines += [f"    {n} skipped, {reason}" for reason, n in absent.most_common()]
        lines += [f"    no test matches {p!r}" for p in result.unmatched]
        said += len(runner.said)
        lines += [f"    {n} x {line[:300]}" for line, n in collections.Counter(runner.said).most_common()]
        if result.build_error:
            lines.append("    build failed:\n      " + result.build_error.replace("\n", "\n      "))
        if result.not_run:
            lines.append(f"    not run: {result.not_run}")
        # Only a whole run in the default build is the package's report.
        if args.gated and not args.defines:
            if why := merge_report(report, clause, result):
                lines.append(f"    note: {why}")
        elif not args.gated and not args.patterns and not args.defines:
            write_report(report, clause, result)
        state = state_of(result, counts)
        states[state] += 1
        total += counts
        gates += needed
        missing += absent
        leaks += leaked
        summary = f"{counts.total()} tests: {counts_text(counts, leaked)}"
        if state == "ERROR":
            summary = ("build failed" if result.build_error else "not run") + (f"; {summary}" if counts else "")
        for line in [f"{state:<9} {pkg:<36} {summary}", *lines]:
            print(line.replace(args.coll + "/", ""), flush=True)

    if args.gated and not states:
        print("no gated tests" + (" match" if args.patterns else ""))
        return 1 if args.patterns else 0
    by_state = ", ".join(f"{states[s]} {s}" for s in STATES if states[s])
    what = "packages with gated tests" if args.gated else "packages"
    print(f"total: {states.total()} {what} ({by_state}); {total.total()} tests: {counts_text(total, leaks)}")
    if gates:
        print(f"{gates.total()} gated tests were not run; `build.sh test --gated` runs them: "
              + ", ".join(f"{defines_} {n}" for defines_, n in gates.most_common()))
    if missing:
        print(f"{missing.total()} tests were skipped, as they can't run here: "
              + ", ".join(f"{reason} {n}" for reason, n in missing.most_common()))
    if ignored := total["skipped"] - missing.total():
        print(f"{ignored} ignored tests were skipped; `build.sh test --run-ignored` runs them")
    if said:
        print(f"passing tests said {said} times that they left something out; the lines are under their packages")
    if states["OTHER OS"]:
        print(f"{states['OTHER OS']} packages have tests for other systems only")
    return 1 if states["FAIL"] or states["ERROR"] or states["NO TESTS"] else 0


if __name__ == "__main__":
    for signum in (signal.SIGTERM, signal.SIGINT, *([] if WINDOWS else [signal.SIGHUP])):
        signal.signal(signum, on_signal)
    if WINDOWS:
        sys.stdout.reconfigure(newline="\n")
    try:
        sys.exit(main())
    except Terminated as e:
        sys.exit(128 + e.args[0])
