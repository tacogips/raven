"""Exercise per-checkout output links and safe migration in disposable trees.

Black-box tests of bin/raven (mise run build:cli), with --project. The tests that
inject a fault into one file system call are Odin tests in cli/build_paths_test.odin,
under the same names:

  test_destination_arriving_after_preflight_diagnostic
  test_destination_arrives_during_mkdir
  test_peer_publication_at_each_slot
  test_local_replaced_after_publication_is_rejected
  test_paired_destination_replaced_after_publication_is_rejected
  test_entry_arriving_after_preflight_reports_conflict
  test_cross_volume
  test_second_link_failure_restores_pair
  test_blocked_restoration_reports_retained_original
  test_cross_volume_blocked_restoration
  test_second_directory_publication_failure_restores_pair
  test_occupied_destination_is_not_overwritten
  test_nested_publication_collision_preserves_occupant
  test_destination_creation_collision_preserves_directory
  test_copy_failure_preserves_original
  test_rollback_lookup_error_continues
  test_nested_retained_original_location
  test_staging_cleanup_failure_unwinds_publication
  test_rollback_removes_created_pair_directory
  test_failed_created_directory_removal_retains_parent
  test_preflight_scan_and_parent_obstruction
  test_cross_volume_rollback_removes_copies
"""
import hashlib
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest

RAVEN = Path(__file__).resolve().parents[1] / "bin/raven"


def checkout_dir(project: Path, root: Path) -> Path:
    resolved = project.resolve(strict=True)
    slug = re.sub(r"[^A-Za-z0-9_.-]+", "-", resolved.name).strip(".-") or "checkout"
    return root / f"{slug}-{hashlib.sha256(os.fsencode(resolved)).hexdigest()[:16]}"


class BuildPaths(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="build paths ")
        self.addCleanup(tmp.cleanup)
        base = Path(tmp.name).resolve()
        self.base = base
        self.root = base / "external volume"
        self.project = base / "one" / "same"
        self.project.mkdir(parents=True)
        self.local = self.project / ".raven"
        self.target = checkout_dir(self.project, self.root)

    def raven(self, *words, project=None, root=None, **env):
        """One raven command. root is RAVEN_BUILD_ROOT; without it the policy of
        HOME and XDG_CONFIG_HOME applies."""
        full = dict(os.environ, HOME=str(self.base / "home"), XDG_CONFIG_HOME=str(self.base / "no config"),
                    RAVEN_BUILD_ROOT="" if root is None else str(root))
        full.update(env)
        return subprocess.run([str(RAVEN), *words, "--project", str(project or self.project)],
                              env=full, capture_output=True, text=True, timeout=120)

    def succeeds(self, *words, **options):
        result = self.raven(*words, **options)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.removesuffix("\n")

    def refused(self, *words, **options):
        result = self.raven(*words, **options)
        self.assertEqual((result.returncode, result.stdout), (1, ""), result.stderr)
        self.assertIn("Raven output setup failed: ", result.stderr)
        return result.stderr

    def prepare(self, **options):
        self.succeeds("builds", "prepare", **options)

    def migrate(self, **options):
        self.succeeds("builds", "migrate", **options)

    def home(self, **options):
        return Path(self.succeeds("home", **options))

    def destination(self, **options):
        return Path(self.succeeds("builds", "path", **options))

    def test_active_home_is_read_only_and_tracks_actual_storage(self):
        root = self.root
        self.assertEqual(self.home(root=root), self.target)
        self.assertFalse(self.local.exists())
        self.assertFalse(self.target.exists())
        self.local.mkdir()
        self.assertEqual(self.home(root=root), self.local)
        self.assertNotEqual(self.home(root=root), self.destination(root=root))
        self.local.rmdir()
        root.mkdir()
        self.local.symlink_to(os.path.relpath(root, self.project))
        self.assertEqual(self.home(root=root), root)
        root.rmdir()
        self.assertIn("No such file or directory", self.refused("home", root=root))
        self.local.unlink()
        self.local.write_text("not a directory")
        self.refused("home", root=root)

    def test_checkout_identity(self):
        other = self.project.parents[1] / "two" / "same"
        other.mkdir(parents=True)
        alias = other.parent / "alias"
        alias.symlink_to(self.project)
        for project in (alias, other, self.project):
            self.prepare(project=project, root=self.root)
        self.assertEqual(self.local.resolve(), self.target)
        self.assertEqual(self.destination(project=alias, root=self.root), self.target)
        self.assertNotEqual((other / ".raven").resolve(), self.target)
        self.assertEqual((alias / "_apalache-out").resolve(), self.target / "_apalache-out")

    def test_fallback_pin_to_checkout_ancestor_is_rejected(self):
        self.local.symlink_to(self.project.parent)
        error = self.refused("builds", "prepare")
        for detail in (str(self.local), str(self.project.parent), "outside the checkout ancestry", "raven home", "raven builds path"):
            self.assertIn(detail, error)
        self.assertFalse((self.project / "_apalache-out").exists())

    def test_fallback_local_unusable_pair_diagnostic(self):
        self.local.mkdir()
        paired = self.project / "_apalache-out"
        paired.write_text("keep")
        error = self.refused("builds", "prepare")
        for detail in (str(paired), "file", "usable directory", "raven home", "raven builds path"):
            self.assertIn(detail, error)
        self.assertEqual(paired.read_text(), "keep")

    def test_fallback_pin_survives_home_change(self):
        self.prepare()
        pinned = self.local.resolve()
        other = {"HOME": str(self.base / "other"), "XDG_CONFIG_HOME": str(self.base / "other")}
        self.prepare(**other)
        self.assertEqual(self.local.resolve(), pinned)
        self.assertEqual(self.home(**other), pinned)

    def test_recursive_root_identifies_configured_destination_and_slot(self):
        target = self.local / checkout_dir(self.project, self.root).name
        error = self.refused("builds", "prepare", root=self.local)
        for detail in (str(target), str(self.local), "outside", "raven home", "raven builds path"):
            self.assertIn(detail, error)
        self.assertFalse(self.local.exists())

    def test_explicit_symlink_destination_is_rejected_before_publication(self):
        external = self.root / "external"
        external.mkdir(parents=True)
        (external / "sentinel").write_text("keep")
        self.target.symlink_to(external)
        self.local.symlink_to(external)
        error = self.refused("builds", "prepare", root=self.root)
        self.assertIn(f"expected output {self.target}", error)
        self.assertIn("real directory at the destination", error)
        self.assertIn("raven home", error)
        self.assertTrue(self.target.is_symlink())
        self.assertEqual(self.local.resolve(), external)
        self.assertFalse((self.project / "_apalache-out").exists())
        self.assertEqual(list(external.iterdir()), [external / "sentinel"])

    def test_paired_mismatch_reports_destination(self):
        other = self.root / "other"
        other.mkdir(parents=True)
        (self.project / "_apalache-out").symlink_to(other)
        self.assertIn(str(other), self.refused("builds", "prepare", root=self.root))
        self.assertFalse(self.local.exists())
        self.assertFalse(self.target.exists())

    def test_paired_conflict_does_not_create_output(self):
        paired = self.project / "_apalache-out"
        paired.mkdir()
        (paired / "sentinel").write_text("keep")
        self.refused("builds", "prepare", root=self.root)
        self.assertFalse(self.local.exists())
        self.assertFalse(self.target.exists())
        self.assertEqual((paired / "sentinel").read_text(), "keep")

    def test_environment_root_rejects_local_output_without_mutation(self):
        self.local.mkdir()
        (self.local / "sentinel").write_text("keep")
        self.assertIn("conflicts", self.refused("builds", "prepare", root=self.root))
        self.assertEqual((self.local / "sentinel").read_text(), "keep")
        self.assertFalse(self.target.exists())
        self.assertFalse((self.project / "_apalache-out").exists())

    def test_fallback_symlink_loop_is_rejected_without_writes(self):
        self.local.symlink_to(".raven")
        configured = self.destination()
        error = self.refused("builds", "prepare")
        for detail in (str(self.local), "symlink to .raven", str(configured), "raven home", "raven builds path"):
            self.assertIn(detail, error)
        self.assertTrue(self.local.is_symlink())
        self.assertFalse((self.project / "_apalache-out").exists())
        self.assertFalse((self.base / "home").exists())

    def test_move(self):
        for name in (".raven", "_apalache-out"):
            p = self.project / name
            p.mkdir()
            (p / "old").write_text(name)
            (p / "ref").symlink_to("old")
            if hasattr(os, "mkfifo"):
                os.mkfifo(p / "fifo")
        self.refused("builds", "prepare", root=self.root)
        self.assertFalse(self.local.is_symlink())
        self.migrate(root=self.root)
        self.migrate(root=self.root)
        for name in (".raven", "_apalache-out"):
            p = self.project / name
            self.assertTrue(p.is_symlink())
            self.assertTrue((p / "ref").is_symlink())
            self.assertEqual((p / "ref").read_text(), name)
            if hasattr(os, "mkfifo"):
                self.assertTrue((p / "fifo").is_fifo())

    def policy(self, text):
        config = self.base / "config/raven/config.toml"
        config.parent.mkdir(parents=True, exist_ok=True)
        config.write_text(text)
        return {"XDG_CONFIG_HOME": str(config.parent.parent), "HOME": str(self.base)}

    def test_user_build_dir(self):
        env = self.policy('[build]\nbuild-dir = "~/external volume/{workspace-name}-{workspace-path-hash}"\n')
        self.assertEqual(self.destination(**env), self.target)
        other = self.project.parent.parent / "other/same"
        other.mkdir(parents=True)
        self.prepare(project=other, **env)
        self.prepare(**env)
        self.assertEqual(self.local.resolve(), self.target)
        self.assertNotEqual((other / ".raven").resolve(), self.target)
        env = self.policy('[build]\nbuild-dir = "~/another root"\n')
        self.assertEqual(self.destination(project=other, **env), checkout_dir(other, self.base / "another root"))
        self.assertEqual(self.destination(project=other, root=self.root, **env), checkout_dir(other, self.root))

    def test_bad_policy_creates_no_output(self):
        for value in ('"relative"', '""', '"~/builds/{workspace-name}"', 'false',
                      '"~/builds/{unknown}-{workspace-path-hash}"', '"unterminated'):
            with self.subTest(value=value):
                self.refused("builds", "prepare", **self.policy('[build]\nbuild-dir = ' + value))
                self.assertFalse(self.local.is_symlink() or self.local.exists())

    def test_explicit_config_rejects_local_output_without_mutation(self):
        env = self.policy(f'[build]\nbuild-dir = "{self.root}/outputs"\n')
        self.local.mkdir()
        (self.local / "sentinel").write_text("keep")
        target = self.destination(**env)
        self.assertIn("conflicts", self.refused("builds", "prepare", **env))
        self.assertEqual(self.home(**env), self.local)
        self.assertFalse(target.exists())
        self.assertEqual((self.local / "sentinel").read_text(), "keep")

    def test_explicit_live_setup_is_idempotent(self):
        env = self.policy(f'[build]\nbuild-dir = "{self.root}/outputs"\n')
        target = self.destination(**env)
        self.assertEqual(self.home(**env), target)
        self.assertFalse(target.exists())
        self.assertFalse(self.local.exists())
        self.prepare(**env)
        (self.local / "sentinel").write_text("keep")
        (self.project / "_apalache-out" / "sentinel").write_text("paired")
        self.prepare(**env)
        self.assertEqual(self.home(**env), target)
        self.assertEqual((self.local / "sentinel").read_text(), "keep")
        self.assertEqual((self.project / "_apalache-out" / "sentinel").read_text(), "paired")

    def test_migration_rejects_pair_conflict_before_moving_local_output(self):
        self.local.mkdir()
        (self.local / "sentinel").write_text("keep")
        paired = self.project / "_apalache-out"
        paired.write_text("conflict")
        self.refused("builds", "migrate", root=self.root)
        self.assertFalse(self.local.is_symlink())
        self.assertEqual((self.local / "sentinel").read_text(), "keep")
        self.assertEqual(paired.read_text(), "conflict")
        self.assertFalse(self.target.exists())

    def test_migration_rejects_dangling_carried_pair_before_move(self):
        self.local.mkdir()
        (self.local / "sentinel").write_text("keep")
        (self.local / "_apalache-out").symlink_to("missing")
        self.refused("builds", "migrate", root=self.root)
        self.assertFalse(self.local.is_symlink())
        self.assertEqual((self.local / "sentinel").read_text(), "keep")
        self.assertTrue((self.local / "_apalache-out").is_symlink())
        self.assertFalse(self.target.exists())

    def test_nonempty_destination(self):
        self.local.mkdir()
        self.target.mkdir(parents=True)
        for p in (self.local, self.target):
            (p / "old").write_text(str(p))
        self.refused("builds", "migrate", root=self.root)
        for p in (self.local, self.target):
            self.assertEqual((p / "old").read_text(), str(p))

    def test_preflight_rejects_socket(self):
        import socket
        self.local.mkdir()
        sock = socket.socket(socket.AF_UNIX)
        self.addCleanup(sock.close)
        previous = os.getcwd()
        try:
            os.chdir(self.local)
            try:
                sock.bind("socket")
            except PermissionError:
                self.skipTest("sandbox disallows Unix sockets")
        finally:
            os.chdir(previous)
        self.refused("builds", "migrate", root=self.root)
        self.assertFalse(self.target.exists())

    def test_custom_link_and_invalid_inputs(self):
        self.local.write_text("preserve")
        self.refused("builds", "migrate", root=self.root)
        self.assertEqual(self.local.read_text(), "preserve")
        self.local.unlink()
        self.refused("builds", "prepare", root=self.local)
        custom = self.root / "custom"
        self.local.symlink_to(custom)
        self.refused("builds", "prepare", root=self.root)
        custom.mkdir(parents=True)
        (custom / "sentinel").write_text("keep")
        self.refused("builds", "prepare", root=self.root)
        self.assertTrue(self.local.is_symlink())
        self.assertEqual(self.local.resolve(), custom)
        self.assertEqual((custom / "sentinel").read_text(), "keep")
        self.assertFalse(os.path.lexists(self.project / "_apalache-out"))
        self.assertFalse(self.target.exists())
        self.refused("builds", "migrate", root=self.root)
        self.assertEqual(self.local.resolve(), custom)


if __name__ == "__main__":
    unittest.main()
