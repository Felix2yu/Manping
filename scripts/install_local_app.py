#!/usr/bin/env python3
"""Install a verified Manping app; replace the destination atomically without retaining a backup."""
import argparse
import hashlib
import json
import os
import pathlib
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import uuid

from app_identity import APP_NAME, BUNDLE_ID, EXECUTABLE_NAME
from debug_build_fingerprint import source_manifest

ROOT = pathlib.Path(__file__).resolve().parents[1]
LSREGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
CACHE_ROOT = ROOT / ".build" / "verified-bundles"
DEBUG_SCRATCH = ROOT / ".build" / "dev-bundle-v2"


def verify_app(app: pathlib.Path) -> None:
    if not app.is_dir() or app.suffix != ".app":
        raise RuntimeError(f"Not an app bundle: {app}")
    info_path = app / "Contents/Info.plist"
    executable = app / "Contents/MacOS" / EXECUTABLE_NAME
    if not info_path.is_file() or not executable.is_file():
        raise RuntimeError(f"Incomplete app bundle: {app}")
    if not os.access(executable, os.X_OK):
        raise RuntimeError(f"App executable is not executable: {executable}")
    with info_path.open("rb") as handle:
        identifier = plistlib.load(handle).get("CFBundleIdentifier")
    if identifier != BUNDLE_ID:
        raise RuntimeError(f"Unexpected bundle identifier {identifier!r}; expected {BUNDLE_ID!r}")
    subprocess.check_call(["codesign", "--verify", "--deep", "--strict", str(app)])


def running_pids(app: pathlib.Path) -> list[int]:
    pattern = re.escape(str(app / "Contents/MacOS"))
    result = subprocess.run(["pgrep", "-f", pattern], capture_output=True, text=True)
    if result.returncode == 0:
        return [int(value) for value in result.stdout.split()]
    if result.returncode == 1:
        return []
    raise RuntimeError(result.stderr.strip() or "Could not check whether the app is running")


def quit_running(app: pathlib.Path) -> None:
    pids = running_pids(app)
    if not pids:
        return
    print(f"Build verified; quitting {app.name} (PID {', '.join(map(str, pids))})", flush=True)
    for pid in pids:
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
    deadline = time.monotonic() + 15
    while running_pids(app):
        if time.monotonic() >= deadline:
            raise RuntimeError(f"{app.name} did not quit; it was left running and the installation was not replaced")
        time.sleep(0.1)


def install(source: pathlib.Path, destination: pathlib.Path, replace: bool, dry_run: bool,
            skip_register: bool, restart: bool, keep_backup: bool = False) -> None:
    source = source.resolve()
    destination = destination.expanduser().absolute()
    verify_app(source)
    if source == destination:
        raise RuntimeError("Source and destination are the same app")
    if destination.suffix != ".app":
        raise RuntimeError("Destination must end in .app")
    if not destination.parent.is_dir():
        raise RuntimeError(f"Destination directory does not exist: {destination.parent}")
    if destination.exists() and not replace:
        raise RuntimeError("Destination exists; pass --replace to replace it")
    if dry_run:
        print(f"Verified {source}")
        print(f"Would install to {destination}")
        if restart:
            print(f"Would quit any running {destination.name} and launch the installed app")
        return

    staging_root = pathlib.Path(tempfile.mkdtemp(prefix=f".{destination.stem}.install-", dir=destination.parent))
    staged = staging_root / destination.name
    previous = None
    backup = None
    try:
        shutil.copytree(source, staged, symlinks=True)
        verify_app(staged)
        if restart:
            quit_running(destination)
        elif running_pids(destination):
            raise RuntimeError(f"Quit {destination.name} before installing, or pass --restart to quit it after verification")
        if destination.exists() or destination.is_symlink():
            if keep_backup:
                stamp = time.strftime("%Y%m%d-%H%M%S")
                backup = destination.parent / f".{destination.stem}.backup-{stamp}-{uuid.uuid4().hex[:8]}"
                destination.rename(backup)
            else:
                previous = staging_root / "previous"
                destination.rename(previous)
        try:
            staged.rename(destination)
        except BaseException:
            if previous is not None and previous.exists() and not destination.exists():
                previous.rename(destination)
                previous = None
            if backup is not None and backup.exists() and not destination.exists():
                backup.rename(destination)
                backup = None
            raise
        if previous is not None:
            shutil.rmtree(previous, ignore_errors=True)
            previous = None
        if not skip_register:
            try:
                subprocess.check_call([LSREGISTER, "-f", str(destination)])
            except (OSError, subprocess.CalledProcessError) as error:
                print(f"Installed, but LaunchServices registration failed: {error}", file=sys.stderr)
        print(f"Installed {destination}", flush=True)
        if backup is not None:
            print(f"Backup {backup}", flush=True)
        if restart:
            try:
                subprocess.check_call(["open", "-n", str(destination)])
            except (OSError, subprocess.CalledProcessError) as error:
                raise RuntimeError(f"Installed to {destination}, but launch failed: {error}") from error
    finally:
        shutil.rmtree(staging_root, ignore_errors=True)


def sha256(path: pathlib.Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def toolchain_version() -> str:
    try:
        return subprocess.check_output(["swift", "--version"], text=True,
                                       stderr=subprocess.STDOUT).strip()
    except (OSError, subprocess.CalledProcessError) as error:
        return f"unavailable: {error}"


def bundle_fingerprint(root: pathlib.Path = ROOT, *, config: str = "release",
                       ffmpeg: str | None = None, scratch: str | None = None,
                       identity: str | None = None, developer_dir: str | None = None) -> str:
    """Hash every input that can change the signed bundle, including the toolchain."""
    root = pathlib.Path(root).resolve()
    inputs = {"sourceManifest": source_manifest(root)["fingerprint"]}
    named = (
        "scripts/app_identity.py", "scripts/build_mpv.py", "scripts/bundle.py",
        "scripts/debug_build_fingerprint.py", "scripts/install_local_app.py",
        "scripts/resource_bundles.py", "Dependencies.lock.json", "LICENSE",
    )
    for relative in named:
        path = root / relative
        if path.is_file():
            inputs[relative] = sha256(path)
    for directory in ("patches", "ThirdPartyNotices"):
        for path in sorted((root / directory).rglob("*")):
            if path.is_file() and path.name != ".DS_Store":
                inputs[str(path.relative_to(root))] = sha256(path)

    mpv = root / ".build" / "mpv-build" / "libmpv.2.dylib"
    if mpv.is_file():
        inputs["bundledMpv"] = sha256(mpv)
    metadata = mpv.parent / "MpvBuild.json"
    if metadata.is_file():
        inputs["mpvMetadata"] = sha256(metadata)

    lock_path = root / "Dependencies.lock.json"
    locked_ffmpeg = ffmpeg
    if locked_ffmpeg is None and lock_path.is_file():
        locked_ffmpeg = json.loads(lock_path.read_text()).get("ffmpegExecutable", {}).get("source")
    if locked_ffmpeg:
        ffmpeg_path = pathlib.Path(locked_ffmpeg).expanduser()
        if ffmpeg_path.is_file():
            inputs["ffmpeg"] = f"{ffmpeg_path.resolve()}:{sha256(ffmpeg_path)}"
        else:
            inputs["ffmpeg"] = f"missing:{ffmpeg_path}"

    inputs.update(config=config, scratch=scratch or "bundle.py-default",
                  signingIdentity=identity or "default", developerDir=developer_dir or "default",
                  toolchain=toolchain_version())
    return hashlib.sha256(json.dumps(inputs, sort_keys=True).encode()).hexdigest()


def cache_paths(key: str, config: str) -> tuple[pathlib.Path, pathlib.Path]:
    directory = CACHE_ROOT / config / key
    return directory / APP_NAME, directory


def cached_bundle(key: str, config: str) -> pathlib.Path | None:
    app, directory = cache_paths(key, config)
    if not app.is_dir():
        return None
    try:
        record = json.loads((directory / "Cache.json").read_text())
    except (OSError, ValueError):
        return None
    if record.get("key") != key or record.get("config") != config:
        return None
    try:
        verify_app(app)
    except (OSError, RuntimeError, plistlib.InvalidFileException, subprocess.CalledProcessError):
        return None
    return app


def publish_bundle(source: pathlib.Path, key: str, config: str) -> pathlib.Path:
    """Publish a verified bundle atomically so a partial cache is never reused."""
    app, directory = cache_paths(key, config)
    directory.parent.mkdir(parents=True, exist_ok=True)
    staging = directory.parent / f".{directory.name}.staging-{uuid.uuid4().hex[:8]}"
    try:
        staging.mkdir()
        staged_app = staging / APP_NAME
        shutil.copytree(source, staged_app, symlinks=True)
        manifest = source.parent / "BundleManifest.json"
        if manifest.is_file():
            shutil.copy2(manifest, staging / "BundleManifest.json")
        verify_app(staged_app)
        (staging / "Cache.json").write_text(json.dumps(
            {"key": key, "config": config, "createdAt": time.strftime("%Y-%m-%dT%H:%M:%S")},
            indent=2, sort_keys=True) + "\n")
        if directory.exists():
            stale = directory.with_name(directory.name + f".old-{uuid.uuid4().hex[:8]}")
            directory.rename(stale)
            shutil.rmtree(stale, ignore_errors=True)
        staging.rename(directory)
    finally:
        shutil.rmtree(staging, ignore_errors=True)
    return app


def build_bundle(source: pathlib.Path, *, config: str, ffmpeg: str | None) -> None:
    command = [sys.executable, str(ROOT / "scripts/bundle.py"), "--output", str(source)]
    if config == "debug":
        command += ["--debug", "--scratch-path", str(DEBUG_SCRATCH)]
    if ffmpeg:
        command += ["--ffmpeg", ffmpeg]
    label = "development" if config == "debug" else "Release"
    print(f"Building and signing {label} {source}; the running app will not be interrupted", flush=True)
    subprocess.check_call(command)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", nargs="?", type=pathlib.Path, default=ROOT / "dist/release" / APP_NAME)
    parser.add_argument("--destination", type=pathlib.Path, default=pathlib.Path("/Applications") / APP_NAME)
    parser.add_argument("--replace", action="store_true", help="Replace an existing app without retaining a backup")
    parser.add_argument("--keep-backup", action="store_true", help="With --replace, keep the previous app next to the destination")
    parser.add_argument("--dry-run", action="store_true", help="Verify without changing the destination")
    parser.add_argument("--skip-register", action="store_true", help="Do not update LaunchServices")
    parser.add_argument("--build", action="store_true", help="Build and sign a fresh bundle before installing")
    parser.add_argument("--ffmpeg", help="Explicit FFmpeg input matching Dependencies.lock.json")
    parser.add_argument("--restart", action="store_true", help="Quit the old app only after verification, then launch the installed app")
    parser.add_argument("--debug", action="store_true", help="Build a development bundle with a separate scratch directory and cache")
    parser.add_argument("--no-bundle-cache", action="store_true", help="Always rebuild instead of reusing a verified bundle")
    args = parser.parse_args()
    build = None
    try:
        if args.build and args.dry_run:
            raise RuntimeError("--build cannot be combined with --dry-run")
        if args.ffmpeg and not args.build:
            raise RuntimeError("--ffmpeg requires --build")
        if args.debug and not args.build:
            raise RuntimeError("--debug requires --build")
        if args.no_bundle_cache and not args.build:
            raise RuntimeError("--no-bundle-cache requires --build")
        if args.debug and args.destination == pathlib.Path("/Applications") / APP_NAME:
            raise RuntimeError("--debug requires an explicit --destination; a development bundle must not replace the Release app")
        source = args.source
        if args.build:
            config = "debug" if args.debug else "release"
            key = None
            should_build = True
            if not args.no_bundle_cache:
                key = bundle_fingerprint(
                    config=config, ffmpeg=args.ffmpeg,
                    scratch=str(DEBUG_SCRATCH) if args.debug else None,
                    identity=os.environ.get("MANPING_SIGN_IDENTITY"),
                    developer_dir=os.environ.get("DEVELOPER_DIR"))
                cached = cached_bundle(key, config)
                if cached is not None:
                    print(f"Reusing verified {config} bundle {cached}", flush=True)
                    source = cached
                    should_build = False
            if should_build:
                build_root = ROOT / ".build"
                build_root.mkdir(exist_ok=True)
                build = tempfile.TemporaryDirectory(prefix="local-install-", dir=build_root)
                fresh = pathlib.Path(build.name) / APP_NAME
                build_bundle(fresh, config=config, ffmpeg=args.ffmpeg)
                verify_app(fresh)
                if key is not None:
                    source = publish_bundle(fresh, key, config)
                    print(f"Cached verified {config} bundle {source}", flush=True)
                else:
                    source = fresh
        install(source, args.destination, args.replace, args.dry_run, args.skip_register, args.restart,
                keep_backup=args.keep_backup)
    except (OSError, RuntimeError, plistlib.InvalidFileException, subprocess.CalledProcessError) as error:
        print(f"Install failed: {error}", file=sys.stderr)
        return 1
    finally:
        if build is not None:
            build.cleanup()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
