#!/usr/bin/env python3
"""Check required MsgrCalls/WebRTC embedding, not the complete dylib closure.

Run on a built simulator .app or Products/Applications/Msgr.app in an archive.
Build-products search paths and XCTest's DYLD environment cannot satisfy this check.
"""
import argparse
import plistlib
import re
import subprocess
from pathlib import Path


REQUIRED = {"LC_LOAD_DYLIB", "LC_REEXPORT_DYLIB", "LC_LOAD_UPWARD_DYLIB"}


def load_commands(text):
    """Read otool -l's load commands, excluding dylib identity and weak loads."""
    dependencies, rpaths = [], []
    command = None
    for line in text.splitlines():
        stripped = line.strip()
        if stripped.startswith("Load command "):
            command = None
        elif stripped.startswith("cmd "):
            command = stripped.split()[1]
        elif command and command.endswith("DYLIB") and stripped.startswith("name "):
            dependencies.append((command, stripped[5:].rsplit(" (offset ", 1)[0]))
        elif command == "LC_RPATH" and stripped.startswith("path "):
            rpaths.append(stripped[5:].rsplit(" (offset ", 1)[0])
    return dependencies, rpaths


def contained(path, app):
    resolved = path.resolve()
    if not resolved.is_relative_to(app):
        raise ValueError(f"Runtime path escapes app bundle: {path} -> {resolved}")
    return resolved


def expand(path, loader, executable):
    for token, base in (("@loader_path", loader.parent),
                        ("@executable_path", executable.parent)):
        if path == token or path.startswith(token + "/"):
            return base / path.removeprefix(token).lstrip("/")
    if path.startswith("/"):
        return Path(path)
    raise ValueError(f"Unsupported runtime path: {path}")


def resolve_required(name, loader, executable, rpaths, app):
    if name.startswith("@rpath/"):
        candidates = [expand(base, owner, executable) / name.removeprefix("@rpath/")
                      for owner, base in rpaths]
    else:
        candidates = [expand(name, loader, executable)]
    for candidate in candidates:
        # A file outside the bundle must never supply a successful local check.
        if candidate.is_file():
            return contained(candidate, app)
    raise ValueError(f"Required runtime is absent from app bundle: {loader.name} -> {name}")


def output(*args):
    return subprocess.check_output(args, text=True)


def edge(loader, target, dependencies, paths, executable, app):
    suffix = ("/" + str(target.relative_to(app / "Frameworks"))
              if target.is_relative_to(app / "Frameworks") else "/" + target.name)
    matches = [name for kind, name in dependencies if kind in REQUIRED
               and name.endswith(suffix)]
    if len(matches) != 1:
        raise ValueError(f"Expected exactly one REQUIRED {target.name} load in {loader.name}: {matches}")
    resolved = resolve_required(matches[0], loader, executable, paths, app)
    if resolved != target:
        raise ValueError(f"Required runtime resolves to unexpected image: {resolved} != {target}")


def check(app, inspect=output):
    app = app.resolve(strict=True)
    info = plistlib.loads((app / "Info.plist").read_bytes())
    executable_name = info["CFBundleExecutable"]
    if not isinstance(executable_name, str) or not re.fullmatch(r"[A-Za-z0-9_.-]+", executable_name):
        raise ValueError("Invalid CFBundleExecutable")
    executable = contained(app / executable_name, app)
    calls = contained(app / "Frameworks/MsgrCalls.framework/MsgrCalls", app)
    webrtc = contained(app / "Frameworks/WebRTC.framework/WebRTC", app)
    for binary in (executable, calls, webrtc):
        if not binary.is_file():
            raise ValueError(f"Required embedded binary missing: {binary}")
    archs = set(inspect("lipo", "-archs", str(executable)).split())
    if not archs:
        raise ValueError("No executable architectures found")
    for binary in (calls, webrtc):
        available = set(inspect("lipo", "-archs", str(binary)).split())
        if not archs <= available:
            raise ValueError(f"Missing app architectures {sorted(archs - available)}: {binary}")
    checked = []
    for arch in sorted(archs):
        main_deps, main_rpaths = load_commands(inspect("otool", "-arch", arch, "-l", str(executable)))
        owner, owner_deps = executable, main_deps
        owner_paths = [(executable, p) for p in main_rpaths]
        calls_edges = [name for kind, name in main_deps if kind in REQUIRED
                       and name.endswith("/MsgrCalls.framework/MsgrCalls")]
        debug_edges = [name for kind, name in main_deps if kind in REQUIRED
                       and name.endswith("/" + executable_name + ".debug.dylib")]
        if (len(calls_edges), len(debug_edges)) not in {(1, 0), (0, 1)}:
            raise ValueError("Unsupported mixed or ambiguous Calls/debug runtime edges")
        if debug_edges:
            # Xcode's debug executable can delegate to this one known app-local image.
            debug = contained(app / (executable_name + ".debug.dylib"), app)
            if not debug.is_file():
                raise ValueError("No required MsgrCalls load or supported app debug image")
            edge(executable, debug, main_deps, owner_paths, executable, app)
            if arch not in inspect("lipo", "-archs", str(debug)).split():
                raise ValueError(f"Missing {arch} in app debug image")
            owner_deps, debug_rpaths = load_commands(inspect("otool", "-arch", arch, "-l", str(debug)))
            owner, owner_paths = debug, [(debug, p) for p in debug_rpaths] + owner_paths
            checked.append(f"{arch}: {executable.name} -> {debug.name}")
        calls_deps, calls_rpaths = load_commands(inspect("otool", "-arch", arch, "-l", str(calls)))
        # Parsing the third image proves the embedded slice is readable Mach-O too.
        inspect("otool", "-arch", arch, "-l", str(webrtc))
        for loader, target, dependencies, paths in (
            (owner, calls, owner_deps, owner_paths),
            (calls, webrtc, calls_deps, [(calls, p) for p in calls_rpaths] + owner_paths),
        ):
            edge(loader, target, dependencies, paths, executable, app)
            checked.append(f"{arch}: {loader.relative_to(app)} -> {target.relative_to(app)}")
    return checked


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    args = parser.parse_args()
    try:
        checked = check(args.app)
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"FAIL: {error}\n")
    print("PASS: required call-framework embedding\n" + "\n".join(checked))


if __name__ == "__main__":
    main()
