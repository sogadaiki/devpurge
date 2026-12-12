"""Exercise the CLI with a private HOME and disposable Gradle and Git fixtures."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "lib"))
import storage_guard as guard


class HeadroomTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name).resolve()
        self.env = dict(HOME=str(self.home), PATH="/usr/bin:/bin:/usr/sbin:/sbin",
                        GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL="/dev/null",
                        DEVPURGE_NO_COLOR="1", TMPDIR=str(self.home))
        self.gradle = self.home / ".gradle"
        self.root = self.gradle / "caches"
        self.inputs = self.root / "modules-2/files-2.1/group/library/1/hash/source.jar"
        self.inputs.parent.mkdir(parents=True)
        self.inputs.write_bytes(b"input")
        (self.root / "CACHEDIR.TAG").write_text("Signature: 8a477f597d28d172789f06886806bc55\n")

    def transforms(self, version):
        tool = self.gradle / f"wrapper/dists/gradle-{version}-bin/id/gradle-{version}/bin/gradle"
        tool.parent.mkdir(parents=True)
        tool.touch(mode=0o755)
        folder = self.root / version / "transforms"
        item = folder / ("a" * 32)
        (item / "transformed").mkdir(parents=True)
        (item / "metadata.bin").touch()
        (item / "results.bin").touch()
        (item / "transformed/class.dex").write_bytes(os.urandom(1100000))
        return folder

    def cli(self, *args, status=0, stdin=None):
        p = subprocess.run(["/bin/bash", str(ROOT / "bin/devpurge"), *args], env=self.env,
                           capture_output=True, text=True, input=stdin, timeout=60)
        self.assertEqual(status, p.returncode, p.stdout + p.stderr)
        return p.stdout

    def shell(self, script):
        setup = """set -euo pipefail
        for file in utils config paths worktree branches scan report quarantine archive cleanup; do
          source "lib/$file.sh"
        done
        """
        p = subprocess.run(["/bin/bash", "-c", setup + script], cwd=ROOT, env=self.env,
                           capture_output=True, text=True, timeout=60)
        self.assertEqual(0, p.returncode, p.stdout + p.stderr)
        return p.stdout

    def test_goal_already_met_skips_scans_and_policy_side_effects(self):
        (self.home / ".devpurgerc").write_text("archive_root=~/archive\narchive_auto=1\n")
        (self.home / "archive").mkdir()
        output = json.loads(self.cli("--free-to", "1", "--json"))
        self.assertGreaterEqual(output["free_bytes"], 10**9)
        self.assertEqual((output["shortfall_bytes"], output["items"]), (0, []))
        self.assertIn("Goal met", self.cli("--free-to", "1", "-y"))
        self.assertFalse((self.home / "Library").exists())

    def test_invalid_goals_and_conflicts(self):
        for args in [(), ("-1",), ("0",), ("08",), ("1.5",), ("99999999",),
                     ("1", "-a"), ("1", "--trash"), ("1", "--free-to", "2")]:
            self.cli("--free-to", *args, status=1)

    def test_goal_does_not_enroll_other_caches_or_archive(self):
        unselected = self.home / ".npm/_cacache"
        unselected.mkdir(parents=True)
        (unselected / "keep").write_bytes(os.urandom(8096))
        (self.home / "archive").mkdir()
        (self.home / ".devpurgerc").write_text("archive_root=~/archive\narchive_auto=1\n")
        self.cli("--free-to", "9999999", "-y", status=2)
        self.assertTrue((unselected / "keep").is_file())
        self.assertFalse((self.home / "Library").exists())

    def test_gradle_layout_protections_and_activity(self):
        directory = self.transforms("8.1")
        inner = directory / ("a" * 32) / "transformed"
        with patch.object(Path, "home", return_value=self.home), \
                patch.object(guard, "app_idle", return_value=True) as idle, \
                patch.object(guard, "in_use", return_value=False) as busy:
            self.assertTrue(guard.gradle_transforms(directory))
            self.assertFalse(guard.gradle_transforms(self.root))
            for name in (".devpurge-keep", "data.sqlite", ".env.local", "test.pck", "original"):
                (inner / name).touch()
                self.assertFalse(guard.gradle_transforms(directory, ["original"]))
                (inner / name).unlink()
            (inner / "link").symlink_to(self.inputs)
            self.assertFalse(guard.gradle_transforms(directory))
            (inner / "link").unlink()
            idle.return_value = False
            self.assertFalse(guard.gradle_transforms(directory))
            idle.return_value = True
            busy.return_value = True
            self.assertFalse(guard.gradle_transforms(directory))
            busy.return_value = False
            self.inputs.unlink()
            self.assertFalse(guard.gradle_transforms(directory))

    def test_recheck_after_preview_and_nested_exclusion(self):
        directory = self.transforms("9.4.1")
        child = directory / ("a" * 32)
        args = ("--free-to", "9999999", "--no-worktrees")
        self.cli(*args, "--exclude", str(child), "-y", status=2)
        self.assertTrue(child.exists())
        (directory / ".devpurge-keep").touch()
        report = json.loads(self.cli(*args, "--json"))
        self.assertEqual(report["total_reclaimable_bytes"], 0)
        self.assertFalse(report["items"][0]["deletable"])
        self.shell('''
            SCAN_RESULTS=("D08|$HOME/.gradle/caches|dev|old root|3M|3000000|"
                          "D08-9|$HOME/.gradle/caches/9.4.1/transforms|dev|old scan|1M|1100000|")
            devpurge_cleanup all
            [[ "$CLEANUP_DELETED" == 0 ]]
        ''')
        self.assertTrue(child.exists())
        self.assertTrue(self.inputs.exists())

    def test_remeasure_between_items_and_keep_dependencies(self):
        first, second = self.transforms("8.1"), self.transforms("9.4.1")
        out = self.shell('''
            OPT_FREE_BYTES=200000000000
            _dp_storage_guard() { [[ "$1" == gradle ]]; }
            _dp_free_bytes() {
              if [[ -d "$HOME/.gradle/caches/8.1/transforms" ]]; then
                echo 199999000000
              else
                echo 200000050000
              fi
            }
            _dp_scan_gradle
            devpurge_cleanup all
            devpurge_cleanup_summary
            [[ "$CLEANUP_DELETED" == 1 ]]
        ''')
        self.assertFalse(first.exists())
        self.assertTrue(second.exists())
        self.assertTrue(self.inputs.exists())
        self.assertIn("Disk free change", out)

    def test_unknown_space_never_triggers_goal_deletion(self):
        entry = self.transforms("8.1")
        data = self.shell('''
            OPT_FREE_BYTES=200000000000
            _dp_storage_guard() { return 0; }
            _dp_free_bytes() { return 1; }
            _dp_scan_gradle
            devpurge_cleanup all >/dev/null
            [[ "$CLEANUP_ERRORS" == 1 && "$CLEANUP_DELETED" == 0 ]]
            devpurge_report_json
        ''')
        self.assertIsNone(json.loads(data)["free_bytes"])
        self.assertTrue(entry.exists())

    def test_nested_file_link_in_build_created_after_scan(self):
        repo = self.home / "repo"
        target = repo / ".claude/worktrees/old"
        self.shell('''
            git init -q -b main "$HOME/repo"
            cd "$HOME/repo"
            dd if=/dev/urandom of=scene.bin bs=1024 count=1200 2>/dev/null
            git add scene.bin
            git -c user.email=test@example.org -c user.name=test commit -qm fixture
            git worktree add -qb old .claude/worktrees/old
        ''')
        self.assertIsNone(guard.reference(repo, target))
        probe = repo / "build/capture/episode/subfolder/scene.link"
        probe.parent.mkdir(parents=True)
        probe.symlink_to(os.path.relpath(target / "scene.bin", probe.parent))
        self.assertEqual(guard.reference(repo, target), probe)
        self.shell('''
            DEVPURGE_WORKTREE_AGE_DAYS=0
            SCAN_RESULTS=("W01|$HOME/repo/.claude/worktrees/old|worktree|old|1M|1100000|remove:$HOME/repo")
            devpurge_cleanup all
            [[ "$CLEANUP_SKIPPED" == 1 ]]
        ''')
        self.assertTrue(probe.exists())

    def test_goal_requires_opt_in_and_merged_unchanged_head(self):
        repo = self.home / "Desktop/repo"
        checkout = self.home / "linked"
        self.shell('''
            mkdir "$HOME/Desktop"
            git init -q -b main "$HOME/Desktop/repo"
            cd "$HOME/Desktop/repo"
            dd if=/dev/urandom of=base.bin bs=1024 count=1200 2>/dev/null
            git add base.bin
            git -c user.email=test@example.org -c user.name=test commit -qm fixture
            git worktree add -qb saved "$HOME/linked"
        ''')
        args = ("--free-to", "9999999")
        config = self.home / ".devpurgerc"
        config.write_text("worktree_age_days=0\n")
        self.assertEqual(json.loads(self.cli(*args, "--json"))["items"], [])
        config.write_text("worktree_age_days=0\nworktree_auto=1\n")
        self.assertEqual(json.loads(self.cli(*args, "--json"))["items"][0]["path"], str(checkout))
        self.cli(*args, "--exclude", str(checkout / "base.bin"), "-y", status=2)
        self.assertTrue(checkout.is_dir())
        self.cli(*args, "-y", status=2)
        self.assertFalse(checkout.exists())
        subprocess.run(["git", "-C", repo, "show-ref", "--verify", "--quiet", "refs/heads/saved"],
                       env=self.env, check=True)

    def test_open_files_and_missing_inventory(self):
        files = b"p7\x00\nfcwd\x00n/tmp/app\x00\nf4\x00n/tmp/demo/active\x00"
        with patch.object(guard, "output", return_value=files):
            self.assertTrue(guard.in_use(Path("/tmp/app")))
            self.assertTrue(guard.in_use(Path("/tmp/demo")))
            self.assertFalse(guard.in_use(Path("/tmp/de")))
        with patch.object(guard, "output", return_value=b""):
            with self.assertRaises(ValueError):
                guard.in_use(Path("/tmp/de"))

    def test_held_updaters_and_live_clients(self):
        self.shell('''
            _dp_storage_guard() { return 1; }
            for path in "$HOME/.npm/_npx" "$HOME/Library/Caches/Google/Chrome" \
                        "$HOME/Library/Caches/app-updater" "$HOME/Library/Caches/app.ShipIt"; do
              _dp_add_result D99 "$path" dev fixture 4096
            done
            [[ "$SCAN_TOTAL_BYTES" == 0 && "${#SCAN_RESULTS[@]}" == 4 ]]
        ''')


if __name__ == "__main__":
    unittest.main()
