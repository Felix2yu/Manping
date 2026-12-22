#!/usr/bin/env python3
"""Verify build/install order, bundle reuse and Release/development isolation."""
import pathlib
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

import install_local_app as installer


class InstallOrderTests(unittest.TestCase):
    def setUp(self):
        self.patches = [
            mock.patch.object(installer, "bundle_fingerprint", return_value="key"),
            mock.patch.object(installer, "cached_bundle", return_value=None),
            mock.patch.object(installer, "verify_app"),
            mock.patch.object(installer, "publish_bundle",
                              side_effect=lambda source, key, config: source),
        ]
        for patch in self.patches:
            patch.start()
            self.addCleanup(patch.stop)

    def test_build_finishes_before_install_starts(self):
        events = []

        def install(*arguments, **keywords):
            events.append("install")
            self.assertTrue(arguments[-1])

        with mock.patch.object(sys, "argv", ["install_local_app.py", "--build", "--replace", "--restart"]), \
             mock.patch.object(installer.subprocess, "check_call",
                               side_effect=lambda *_: events.append("build")), \
             mock.patch.object(installer, "install", side_effect=install):
            self.assertEqual(installer.main(), 0)
        self.assertEqual(events, ["build", "install"])

    def test_explicit_ffmpeg_is_forwarded_to_bundler(self):
        commands = []
        ffmpeg = "/opt/homebrew/Cellar/ffmpeg/9.1/bin/ffmpeg"
        with mock.patch.object(sys, "argv", ["install_local_app.py", "--build", "--ffmpeg", ffmpeg]), \
             mock.patch.object(installer.subprocess, "check_call", side_effect=commands.append), \
             mock.patch.object(installer, "install"):
            self.assertEqual(installer.main(), 0)
        self.assertEqual(commands[0][-2:], ["--ffmpeg", ffmpeg])

    def test_ffmpeg_requires_a_fresh_build(self):
        with mock.patch.object(sys, "argv", ["install_local_app.py", "--ffmpeg", "/tmp/ffmpeg"]), \
             mock.patch.object(installer.subprocess, "check_call") as build, \
             mock.patch.object(installer, "install") as install:
            self.assertEqual(installer.main(), 1)
        build.assert_not_called()
        install.assert_not_called()

    def test_failed_build_does_not_attempt_installation(self):
        with mock.patch.object(sys, "argv", ["install_local_app.py", "--build", "--replace", "--restart"]), \
             mock.patch.object(installer.subprocess, "check_call",
                               side_effect=subprocess.CalledProcessError(1, "bundle.py")), \
             mock.patch.object(installer, "install") as install:
            self.assertEqual(installer.main(), 1)
        install.assert_not_called()

    def test_cached_bundle_skips_build(self):
        with tempfile.TemporaryDirectory() as directory:
            cached = pathlib.Path(directory) / installer.APP_NAME
            cached.mkdir()
            with mock.patch.object(sys, "argv", ["install_local_app.py", "--build"]), \
                 mock.patch.object(installer, "cached_bundle", return_value=cached), \
                 mock.patch.object(installer, "build_bundle") as build, \
                 mock.patch.object(installer, "publish_bundle") as publish, \
                 mock.patch.object(installer, "install") as install:
                self.assertEqual(installer.main(), 0)
            build.assert_not_called()
            publish.assert_not_called()
            self.assertEqual(install.call_args.args[0], cached)

    def test_cache_miss_builds_publishes_and_installs(self):
        with mock.patch.object(sys, "argv", ["install_local_app.py", "--build"]), \
             mock.patch.object(installer, "build_bundle") as build, \
             mock.patch.object(installer, "publish_bundle",
                               side_effect=lambda source, key, config: source / "cached") as publish, \
             mock.patch.object(installer, "install") as install:
            self.assertEqual(installer.main(), 0)
        build.assert_called_once()
        self.assertEqual(build.call_args.kwargs["config"], "release")
        publish.assert_called_once()
        self.assertEqual(publish.call_args.args[1:], ("key", "release"))
        self.assertEqual(install.call_args.args[0].name, "cached")

    def test_no_bundle_cache_skips_fingerprint_and_publish(self):
        with mock.patch.object(sys, "argv", ["install_local_app.py", "--build", "--no-bundle-cache"]), \
             mock.patch.object(installer, "bundle_fingerprint") as fingerprint, \
             mock.patch.object(installer, "build_bundle") as build, \
             mock.patch.object(installer, "publish_bundle") as publish, \
             mock.patch.object(installer, "install"):
            self.assertEqual(installer.main(), 0)
        fingerprint.assert_not_called()
        build.assert_called_once()
        publish.assert_not_called()

    def test_debug_build_uses_separate_scratch_and_explicit_destination(self):
        destination = "/tmp/manping-dev/满屏.app"
        with mock.patch.object(sys, "argv", ["install_local_app.py", "--build", "--debug",
                                             "--destination", destination]), \
             mock.patch.object(installer, "build_bundle") as build, \
             mock.patch.object(installer, "publish_bundle",
                               side_effect=lambda source, key, config: source / "cached"), \
             mock.patch.object(installer, "install") as install:
            self.assertEqual(installer.main(), 0)
        self.assertEqual(build.call_args.kwargs["config"], "debug")
        self.assertEqual(str(install.call_args.args[1]), destination)

    def test_debug_build_rejects_the_release_destination(self):
        with mock.patch.object(sys, "argv", ["install_local_app.py", "--build", "--debug"]), \
             mock.patch.object(installer, "build_bundle") as build, \
             mock.patch.object(installer, "install") as install:
            self.assertEqual(installer.main(), 1)
        build.assert_not_called()
        install.assert_not_called()

    def test_staged_app_is_verified_before_old_process_is_quit(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            source = root / "Source.app"
            destination = root / "Target.app"
            source.mkdir()
            destination.mkdir()
            (source / "marker").write_text("new")
            (destination / "marker").write_text("old")
            events = []

            def verify(app):
                events.append(("verify", app))

            def quit_app(app):
                events.append(("quit", app))

            with mock.patch.object(installer, "verify_app", side_effect=verify), \
                 mock.patch.object(installer, "quit_running", side_effect=quit_app), \
                 mock.patch.object(installer.subprocess, "check_call") as launch:
                installer.install(source, destination, replace=True, dry_run=False,
                                  skip_register=True, restart=True)

            launch.assert_called_once_with(["open", "-n", str(destination)])
            self.assertEqual([event[0] for event in events], ["verify", "verify", "quit"])
            self.assertEqual(events[1][1].parent.parent, destination.parent)
            self.assertEqual((destination / "marker").read_text(), "new")
            self.assertFalse(list(root.glob(".Target.backup-*")))

    def test_replace_can_opt_in_to_keeping_a_backup(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            source = root / "Source.app"
            destination = root / "Target.app"
            source.mkdir()
            destination.mkdir()
            (source / "marker").write_text("new")
            (destination / "marker").write_text("old")
            with mock.patch.object(installer, "verify_app"):
                installer.install(source, destination, replace=True, dry_run=False,
                                  skip_register=True, restart=False, keep_backup=True)
            self.assertEqual((destination / "marker").read_text(), "new")
            backups = list(root.glob(".Target.backup-*"))
            self.assertEqual(len(backups), 1)
            self.assertEqual((backups[0] / "marker").read_text(), "old")

    def test_failed_staged_verification_leaves_old_app_and_bundle_untouched(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            source = root / "Source.app"
            destination = root / "Target.app"
            source.mkdir()
            destination.mkdir()
            (destination / "marker").write_text("old")
            checks = 0

            def verify(app):
                nonlocal checks
                checks += 1
                if checks == 2:
                    raise RuntimeError("invalid staged app")

            with mock.patch.object(installer, "verify_app", side_effect=verify), \
                 mock.patch.object(installer, "quit_running") as quit_app:
                with self.assertRaisesRegex(RuntimeError, "invalid staged app"):
                    installer.install(source, destination, replace=True, dry_run=False,
                                      skip_register=True, restart=True)
            quit_app.assert_not_called()
            self.assertEqual((destination / "marker").read_text(), "old")
            self.assertFalse(list(root.glob(".Target.backup-*")))

    def test_running_app_still_requires_explicit_restart(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            source = root / "Source.app"
            destination = root / "Target.app"
            source.mkdir()
            destination.mkdir()
            with mock.patch.object(installer, "verify_app"), \
                 mock.patch.object(installer, "running_pids", return_value=[42]), \
                 mock.patch.object(installer, "quit_running") as quit_app:
                with self.assertRaisesRegex(RuntimeError, "pass --restart"):
                    installer.install(source, destination, replace=True, dry_run=False,
                                      skip_register=True, restart=False)
            quit_app.assert_not_called()


class BundleFingerprintTests(unittest.TestCase):
    def test_source_changes_and_configs_produce_distinct_keys(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            (root / "Sources").mkdir()
            (root / "Sources" / "Main.swift").write_text("print(1)\n")
            with mock.patch.object(installer, "toolchain_version", return_value="swift-test"):
                release = installer.bundle_fingerprint(root, config="release")
                debug = installer.bundle_fingerprint(root, config="debug")
                (root / "Sources" / "Main.swift").write_text("print(2)\n")
                changed = installer.bundle_fingerprint(root, config="release")
        self.assertNotEqual(release, debug)
        self.assertNotEqual(release, changed)

    def test_stale_cache_record_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            root = pathlib.Path(directory)
            directory = installer.CACHE_ROOT / "release" / "stale-test"
            try:
                directory.mkdir(parents=True, exist_ok=True)
                (directory / installer.APP_NAME).mkdir(exist_ok=True)
                (directory / "Cache.json").write_text('{"key": "other", "config": "release"}')
                with mock.patch.object(installer, "verify_app"):
                    self.assertIsNone(installer.cached_bundle("stale-test", "release"))
            finally:
                import shutil
                shutil.rmtree(directory, ignore_errors=True)
            self.assertTrue(root.is_dir())


if __name__ == "__main__":
    unittest.main()
