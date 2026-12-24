#!/usr/bin/env python3
"""Shared XPC packaging for the regular TACTIX Meridian app and disposable test harnesses."""
import hashlib
import json
import os
import plistlib
import re
import shutil
from pathlib import Path
import subprocess as sp
import sys
import uuid

ROOT = Path(__file__).resolve().parents[2]
HERE = ROOT / "script/isolated"
SHIELDS = ROOT / "Rust/atlas-shields"
LISTS = ROOT / "Resources/Shields"
BRIDGE = ROOT / "Sources/ChromiumBridge"
SOURCES = ROOT / "Sources/ChromiumIsolation"
CACHE = ROOT / ".private/isolated-build"
BENCHMARK_ID = "test.local.atlas.benchmark"
DAILY_ID = "com.ziz.native-atlas"
MANIFEST = ROOT / "Resources/Atlas-Info.plist"
FRAMEWORK = "Chromium Embedded Framework.framework"
CIRCUIT_PORT = "AtlasTestCircuitSOCKSPort"
FLAGS = ["-std=c++20", "-fobjc-arc", "-mmacosx-version-min=14.0", "-O2",
         "-I", BRIDGE / "include", "-I", SOURCES]
LINK = [part for name in ("Cocoa", "Metal", "IOSurface", "CoreVideo", "QuartzCore", "Security", "UniformTypeIdentifiers")
        for part in ("-framework", name)]


def run(*args):
    sp.run(args, cwd=ROOT, check=True)


def output(*args):
    return sp.check_output(args, cwd=ROOT, text=True)


def sign(bundle, identity, *, nested=False):
    # Keep developer identity details out of build logs.
    cmd = ["codesign", "--force", "--sign", identity]
    if nested:
        cmd.append("--deep")
    if sp.run([*cmd, bundle], stderr=sp.PIPE, cwd=ROOT).returncode:
        raise SystemExit("Could not sign " + bundle.name)


def version():
    manifest = plistlib.loads(MANIFEST.read_bytes())
    return {key: manifest[key] for key in ("CFBundleVersion", "CFBundleShortVersionString")}


def configure_mac_endpoints(plist):
    # Keep the shared account configuration used by iOS intact. An explicit
    # build origin still takes precedence and selects its own feed by default.
    env = os.environ.copy()
    profile = ROOT / ".private/mac-account-service.json"
    if not env.get("CTOS_ACCOUNT_SERVICE_URL") and profile.is_file():
        settings = json.loads(profile.read_text())
        for key in ("url", "updateFeedURL"):
            if not isinstance(settings.get(key), str) or not settings[key].strip():
                raise ValueError("The Mac account profile requires an origin and signed update feed.")
        env["CTOS_ACCOUNT_SERVICE_URL"] = settings["url"]
        if not env.get("ATLAS_UPDATE_FEED_URL"):
            env["ATLAS_UPDATE_FEED_URL"] = settings["updateFeedURL"]
    # Both packaging tools validate their URLs before the bundle is signed.
    sp.run([sys.executable, ROOT / "script/configure_account_origin.py", plist],
           cwd=ROOT, env=env, check=True)
    sp.run([sys.executable, ROOT / "script/mac_updates.py", "configure", plist],
           cwd=ROOT, env=env, check=True)


def verify_macos_link(binary, minimum):
    # AppKit gates behavior on the linked SDK. Checking the compiler flags or
    # Info.plist alone misses links that silently fell back to the minimum OS.
    sdk = output("xcrun", "--sdk", "macosx", "--show-sdk-version").strip()
    load_commands = output("xcrun", "vtool", "-show-build", binary)
    fields = dict(re.findall(r"^\s*(platform|minos|sdk)\s+(\S+)", load_commands, re.MULTILINE))
    if (fields.get("platform") != "MACOS" or fields.get("minos") != minimum
            or fields.get("sdk") != sdk):
        raise RuntimeError(f"{binary.name} must link macOS SDK {sdk} with minimum {minimum}, got {fields}")


def prepare(swift):
    os.umask(0o077)
    CACHE.mkdir(parents=True, exist_ok=True)
    run(ROOT / "script/setup_chromium.sh")
    if swift and not (ROOT / ".build/release/Sparkle.framework").is_dir():
        run(ROOT / "script/atlas_swift.sh", "build", "-c", "release", "--product", "Atlas")


def compile_host(work, mode, *, circuit=False):
    definitions = {"daily": [], "test": ["-DATLAS_ISOLATION_TEST=1"]}
    if circuit:
        if mode != "test":
            raise ValueError("Circuit probes require a disposable host")
        definitions["test"].append("-DATLAS_CIRCUIT_PROBE=1")
    print("Building Chromium XPC service", flush=True)
    cargo = shutil.which("cargo") or Path.home() / ".cargo/bin/cargo"
    sp.run([cargo, "build", "--locked", "--offline", "--release", "--target-dir", SHIELDS / "target"],
           cwd=SHIELDS, env=dict(os.environ, MACOSX_DEPLOYMENT_TARGET="14.0"), check=True)
    run("xcrun", "clang++", *FLAGS, *definitions[mode], "-DATLAS_CHROMIUM_HOST=1", "-I", ROOT / ".cef/current",
        "-I", SHIELDS / "include", BRIDGE / "ChromiumBridge.mm", SOURCES / "Host.mm", SOURCES / "HostSurface.mm",
        ROOT / ".cef/build/libcef_dll_wrapper/libcef_dll_wrapper.a",
        SHIELDS / "target/release/libatlas_shields.a", "-liconv", *LINK, "-o", work / "AtlasHost")


def compile_tests(work, swift, *, circuit=False):
    flags = FLAGS + ["-DATLAS_ISOLATION_TEST=1"]
    if circuit:
        if swift:
            raise ValueError("The circuit probe is headless")
        flags.append("-DATLAS_CIRCUIT_PROBE=1")
    compile_host(work, "test", circuit=circuit)
    print("Building native XPC client", flush=True)
    objects = []
    for part in ("Client", "Session", "Presentation", "Prompts"):
        obj = work / (part + ".o")
        run("xcrun", "clang++", *flags, "-c", SOURCES / (part + ".mm"), "-o", obj)
        objects.append(obj)
    run("xcrun", "clang++", *flags, HERE / "Smoke.mm", *objects, *LINK, "-o", work / "Probe")
    if swift:
        run(HERE / "compile_swift.sh", work / "Atlas", work)


def validate_circuit_port(port):
    if type(port) is not int or not 1024 <= port <= 65535:
        raise ValueError("Expected an unprivileged loopback SOCKS port")


def verify_lists(directory):
    expected = (LISTS / "SHA256SUMS").read_text()
    actual = ""
    for name in ("easylist.txt", "easyprivacy.txt"):
        data = (directory / name).read_bytes()
        if not data.startswith(b"[Adblock Plus ") or data.count(b"\n") < 20000:
            raise ValueError(f"Invalid filter list {name}")
        actual += f"{hashlib.sha256(data).hexdigest()}  {name}\n"
    if actual != expected or not (directory / "NOTICE").is_file():
        raise ValueError("Expected the pinned Meridian filter lists and attribution")


def stage_dot(contents, identity):
    # Textual requires macOS 15. Load this optional library from the signed
    # bundle only on compatible hosts, keeping Atlas itself deployable to 14.
    renderer = ROOT / "Modules/AtlasTextual"
    run(ROOT / "script/macos_swift.sh", "build", "--package-path", renderer, "--product", "AtlasTextual",
        "--disable-automatic-resolution", "-c", "release", "-j", "3")
    lib = "libAtlasTextual.dylib"
    product = renderer / ".build/release"
    library = contents / "Frameworks" / lib
    shutil.copy2(product / lib, library)
    verify_macos_link(library, "15.0")
    sign(library, identity)
    resources = contents / "Resources"
    for name in ("textual_Textual.bundle", "swiftui-math_SwiftUIMath.bundle"):
        shutil.copytree(product / name, resources / name, symlinks=True)
    (resources / "Dot").mkdir()
    shutil.copyfile(ROOT / "Resources/Dot/recall.py", resources / "Dot/recall.py")
    licenses = resources / "Licenses"
    shutil.copyfile(ROOT / "Rust/atlas-core/LICENSE.rig", licenses / "Rig.txt")
    for package, dependencies in [
        (ROOT, ("swift-sdk", "swift-log", "swift-system", "eventsource")),
        (renderer, ("textual", "swift-concurrency-extras", "swiftui-math")),
    ]:
        for name in dependencies:
            source = package / ".build/checkouts" / name
            files = list(source.glob("LICENSE*"))
            if not files:
                raise RuntimeError("Missing license for " + name)
            for file in files:
                shutil.copyfile(file, licenses / (name + "-" + file.name))


def stage(work, app, mode, identity="-", profile_args=None, *, circuit_port=None, shields_test=False):
    if mode not in {"daily", "probe", "full-test", "benchmark"}:
        raise ValueError("Invalid bundle type")
    daily = mode == "daily"
    swift = mode != "probe"
    if not daily and (identity != "-" or profile_args):
        raise ValueError("Fixtures must use ad-hoc signatures")
    executable = "Atlas" if swift else "Probe"
    info = plistlib.loads(MANIFEST.read_bytes())
    if info["CFBundleIdentifier"] != DAILY_ID or info["CFBundleExecutable"] != "Atlas":
        raise ValueError("The daily Meridian identity changed")
    if CIRCUIT_PORT in info or "AtlasTestShields" in info:
        raise ValueError("The release manifest cannot specify test network settings")
    if shields_test:
        if mode != "probe" or circuit_port is not None:
            raise ValueError("Shields fixtures require a disposable non-circuit probe")
        info["AtlasTestShields"] = True
    if circuit_port is not None:
        if mode != "probe":
            raise ValueError("Only a disposable circuit probe can specify a SOCKS port")
        validate_circuit_port(circuit_port)
        info[CIRCUIT_PORT] = circuit_port
    for artifact in (work / executable, work / "AtlasHost", ROOT / ".cef/ctOS Helper"):
        verify_macos_link(artifact, info["LSMinimumSystemVersion"])
    if not daily:
        benchmark = mode == "benchmark"
        name = "TACTIX Meridian Benchmark" if benchmark else "Meridian Isolation Fixture"
        identifier = BENCHMARK_ID if benchmark else "test.local.atlas.isolated." + str(uuid.uuid4())
        info.update(CFBundleName=name, CFBundleDisplayName=name, CFBundleExecutable=executable,
                    CFBundleIdentifier=identifier, AtlasTestRun=str(uuid.uuid4()), NSQuitAlwaysKeepsWindows=False)
        # The benchmark explicitly targets its fixture by path. No disposable
        # app should advertise itself to Launch Services as a user's browser.
        del info["CFBundleURLTypes"], info["CFBundleDocumentTypes"]
        if mode == "probe":
            info["LSUIElement"] = True
    identifier = info["CFBundleIdentifier"]
    info["AtlasBrowserProcess"] = "XPC"
    contents = app / "Contents"
    service = contents / "XPCServices/AtlasHost.xpc"
    host = service / "Contents"
    for path in (contents, host):
        (path / "MacOS").mkdir(parents=True)
        (path / "Frameworks").mkdir()
    run("install", "-m", "755", work / executable, contents / "MacOS" / executable)
    run("install", "-m", "755", work / "AtlasHost", host / "MacOS/AtlasHost")
    props = {key: value for key, value in info.items() if key.startswith("NS") or key in ("AtlasTestRun", CIRCUIT_PORT, "AtlasTestShields")}
    props.update(version(), CFBundleIdentifier=identifier + ".host", CFBundleName="Meridian Web Content", CFBundleDisplayName="Meridian Web Content",
                 CFBundlePackageType="XPC!", CFBundleExecutable="AtlasHost",
                 XPCService=dict(ServiceType="Application", RunLoopType="NSRunLoop", JoinExistingSession=True,
                                 ProcessType="Interactive"))
    (contents / "Info.plist").write_bytes(plistlib.dumps(info))
    (host / "Info.plist").write_bytes(plistlib.dumps(props))
    if daily:
        # Pairing material stays outside the signed bundle.
        helpers = contents / "Helpers"
        helpers.mkdir()
        for name in ("atlas-men", "atlas-zero"):
            run("install", "-m", "755", work / name, helpers / name)
            sign(helpers / name, identity)
        configure_mac_endpoints(contents / "Info.plist")
    # The CEF sandbox computes its permitted framework paths relative to the
    # service. Sparkle and the reply renderer belong in the UI's Frameworks directory.
    run(ROOT / "script/stage_chromium.sh", service)
    verify_lists(LISTS)
    filters = host / "Resources/Shields"
    filters.mkdir()
    for name in ("easylist.txt", "easyprivacy.txt", "SHA256SUMS", "NOTICE"):
        shutil.copyfile(LISTS / name, filters / name)
    licenses = host / "Resources/Licenses"
    shutil.copyfile(LISTS / "NOTICE", licenses / "EasyList.txt")
    for name in ("NOTICE", "THIRD_PARTY.txt", "LICENSE.adblock"):
        shutil.copyfile(SHIELDS / name, licenses / ("atlas-shields-" + name))
    if swift:
        resources = contents / "Resources"
        resources.mkdir()
        shutil.copy2(ROOT / "Assets/Brand/Meridian.icns", resources / "Meridian.icns")
        shutil.copyfile(ROOT / "Assets/Brand/TACTIX-Engineering.png", resources / "TACTIX-Engineering.png")
        shutil.copy2(ROOT / "iOS/Resources/Assets.xcassets/AtlasMark.imageset/AtlasMark.png", resources / "AtlasMark.png")
        run("ditto", ROOT / "Resources/AvatarDecorations", resources / "AvatarDecorations")
        run(sys.executable, ROOT / "script/mac_updates.py", "stage-framework", app)
        run("ditto", host / "Resources/Licenses", resources / "Licenses")
        stage_dot(contents, identity)
        if daily:
            for notice in ("LICENSE", "NOTICE"):
                shutil.copyfile(ROOT / "Rust/atlas-zero" / notice, resources / "Licenses" / ("zerolang-" + notice))
    if daily and profile_args:
        run(sys.executable, ROOT / "script/mac_website_passkey_signing.py", *profile_args, "--app", app)
    elif daily:
        # Sign the same nested code as the existing Mac release in one invocation.
        sign(app, identity, nested=True)
    else:
        for helper in (host / "Frameworks").glob("Meridian Helper*.app"):
            sign(helper, identity)
        sign(host / "Frameworks" / FRAMEWORK, identity, nested=True)
        sign(service, identity)
        sign(app, identity)
    verify(app)
    return plistlib.loads((contents / "Info.plist").read_bytes())


def verify(app):
    contents = app / "Contents"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    binary = contents / "MacOS" / info["CFBundleExecutable"]
    host = contents / "XPCServices/AtlasHost.xpc/Contents"
    run("codesign", "--verify", "--strict", "--deep", app)
    retired_helper = contents / "Helpers/AtlasCircuit"
    if retired_helper.is_symlink() or retired_helper.exists():
        raise RuntimeError("Retired local relay helper found in the app bundle")
    for artifact in (binary, host / "MacOS/AtlasHost"):
        if not artifact.is_file():
            raise RuntimeError("Missing " + artifact.name)
    if ((contents / "Frameworks" / FRAMEWORK).exists() or not (host / "Frameworks" / FRAMEWORK).exists()
            or "Chromium Embedded Framework" in output("otool", "-L", binary)
            or re.search(r"Cef(Initialize|DoMessageLoopWork|Shutdown|BrowserHost)", output("nm", binary))):
        raise RuntimeError("CEF must be exclusive to the XPC service")
    host_info = plistlib.loads((host / "Info.plist").read_bytes())
    if host_info["CFBundleIdentifier"] != info["CFBundleIdentifier"] + ".host" or info.get("AtlasBrowserProcess") != "XPC":
        raise RuntimeError("Meridian and its browser service have mismatched identities")
    verify_lists(host / "Resources/Shields")
    if "AtlasTestShields" in info or "AtlasTestShields" in host_info:
        if (info.get("CFBundleExecutable") != "Probe" or not info.get("AtlasTestRun")
                or info.get("AtlasTestShields") is not True or host_info.get("AtlasTestShields") is not True
                or CIRCUIT_PORT in info or info["CFBundleIdentifier"] == DAILY_ID):
            raise RuntimeError("Invalid test filter override")
    if CIRCUIT_PORT in info or CIRCUIT_PORT in host_info:
        validate_circuit_port(info.get(CIRCUIT_PORT))
        validate_circuit_port(host_info.get(CIRCUIT_PORT))
        if (not info["CFBundleIdentifier"].startswith("test.local.atlas.isolated.")
                or info["CFBundleExecutable"] != "Probe"
                or info[CIRCUIT_PORT] != host_info[CIRCUIT_PORT]
                or info.get("AtlasTestRun") != host_info.get("AtlasTestRun")
                or any(CIRCUIT_PORT.encode() not in f.read_bytes() for f in (binary, host / "MacOS/AtlasHost"))):
            raise RuntimeError("Circuit probe and test host must have the same signed route")
    elif any(CIRCUIT_PORT.encode() in f.read_bytes() for f in (binary, host / "MacOS/AtlasHost")):
        raise RuntimeError("A circuit probe cannot be packaged as a regular browser")
    if info["CFBundleIdentifier"] == DAILY_ID:
        manifest = plistlib.loads(MANIFEST.read_bytes())
        if (info.get("CFBundleName") != "TACTIX Meridian" or info.get("CFBundleDisplayName") != "TACTIX Meridian"
                or "TACTIX Engineering" not in info.get("NSHumanReadableCopyright", "")
                or info.get("CFBundleIconFile") != "Meridian"
                or not (contents / "Resources/Meridian.icns").is_file()
                or not (contents / "Resources/TACTIX-Engineering.png").is_file()):
            raise RuntimeError("Missing Meridian product metadata, app icon or publisher wordmark")
        if ("AtlasIsolatedBuild" in info or "AtlasTestRun" in host_info or
                any(info.get(key) != manifest[key] for key in ("CFBundleURLTypes", "CFBundleDocumentTypes"))
                or not info.get("SURequireSignedFeed") or not info.get("SUVerifyUpdateBeforeExtraction")
                or not info.get("SUFeedURL") or not info.get("SUPublicEDKey")):
            raise RuntimeError("Meridian must retain web link and document handling and signed updates")
        if (b"Atlas Isolated Safe Storage" in (host / "MacOS/AtlasHost").read_bytes() or
                b"com.ziz.native-atlas.isolated.encrypted-vault" in binary.read_bytes()):
            raise RuntimeError("The main app cannot use preview storage")
    elif ("SUFeedURL" in info or "CTOSAccountServiceURL" in info or not info.get("AtlasTestRun") or
          "CFBundleURLTypes" in info or "CFBundleDocumentTypes" in info):
        raise RuntimeError("Test fixtures cannot use daily accounts, URL registrations or updates")
    if info["CFBundleIdentifier"] == DAILY_ID and ("AtlasTestRun" in info or
            re.search(r"ATTestPresent|ATFixtureChoice|testHostPID",output("nm", binary)) or
            b"use-mock-keychain" in (host / "MacOS/AtlasHost").read_bytes()):
        raise RuntimeError("Fixture logic leaked into a browser build")
