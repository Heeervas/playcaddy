import json
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
GAME = {"id": 7, "name": '--gui & echo "one"'}
# A real child process records argv, not a mock of the command constructor.
CLI = '''
import json, sys, time
from pathlib import Path
args = sys.argv[1:]
Path(__file__).with_suffix('.args').write_text(json.dumps(args))
name = args[-1]
if name == 'slow': time.sleep(10)
if name == 'large': print('x' * 5000000); sys.exit(0)
if name == 'invalid': print('bad'); sys.exit(0)
if name == 'failure': sys.exit(1)
files = {'save.sav': {'bytes': 12000000, 'failed': False, 'ignored': False},
         'skip.cfg': {'bytes': 88, 'failed': False, 'ignored': True}}
print(json.dumps({'games': {name: {'decision': 'Processed', 'files': files, 'failed': name == 'partial'}}}))
'''


class WorkerCase(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir=ROOT / "tests")
        self.addCleanup(tmp.cleanup)
        self.cli = Path(tmp.name) / "bin" / "ludusavi"
        self.cli.parent.mkdir()
        self.cli.write_text(f"#!{sys.executable}\n" + CLI)
        self.cli.chmod(0o700)
        self.proc = subprocess.Popen([sys.executable, "-B", ROOT / "src/main.py"],
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.addCleanup(self.close)
        self.calls, self.cache, self.deny = [], {}, None

    def close(self):
        with self.proc:
            if self.proc.poll() is None:
                self.assertEqual(self.call("shutdown"), {"ok": True})
                self.assertEqual(self.proc.wait(timeout=3), 0)

    def send(self, **msg):
        print(json.dumps({"jsonrpc": "2.0", **msg}), file=self.proc.stdin, flush=True)

    def rpc(self, method, **params):
        self.send(id="user", method=method, params=params)
        while True:
            reply = json.loads(self.proc.stdout.readline())
            self.assertEqual(reply["jsonrpc"], "2.0")
            if "method" not in reply:
                self.assertEqual(reply["id"], "user")
                return reply
            name, p = reply["method"], reply["params"]
            self.calls.append((name, p))
            self.assertIn(name, ("jobs.progress", "jobs.enqueue", "kv.get", "kv.set", "games.query"))
            if name in ("kv.set", "jobs.enqueue"):
                self.assertTrue(p["idempotency_key"])
            if name == self.deny:
                self.send(id=reply["id"], error={"code": -32001, "message": "denied"})
                continue
            result = {"ok": True}
            if name == "games.query":
                result = {"games": [GAME]}
            if name == "kv.set":
                self.cache[p["key"]] = p["value"]
            if name == "kv.get":
                result = {"value": self.cache.get(p["key"])}
            self.send(id=reply["id"], result=result)

    def call(self, method, **params):
        return self.rpc(method, **params)["result"]

    def argv(self):
        return json.loads(self.cli.with_suffix(".args").read_text())


class CliPaths(WorkerCase):
    def test_reject_unsafe_paths_before_initialization(self):
        root = self.cli.parent.parent
        link = root / "link"
        link.symlink_to(self.cli.parent, target_is_directory=True)
        paths = [r"\/host/share/ludusavi", r"/\host/share/ludusavi", str(link / self.cli.name),
                 str(root / "bad\0dir" / self.cli.name)]
        for name in ("CONOUT$", "conin$", "NUL", "com1", "LPT³.txt", "AUX.txt", "bad:", "bad.", "bad "):
            folder = root / name
            folder.mkdir()
            candidate = folder / self.cli.name
            candidate.touch()
            paths.append(str(candidate))
        for path in paths:
            with self.subTest(path=path):
                reply = self.rpc("initialize", settings={"cli_path": path})
                self.assertEqual(reply["error"]["code"], -32602)


class LiveWorker(WorkerCase):
    def setUp(self):
        super().setUp()
        self.assertEqual(self.rpc("initialize", protocol=2)["error"]["code"], -32602)
        init = self.call("initialize", protocol=1, settings={"cli_path": str(self.cli)})
        self.assertEqual(init, {"protocol": 1, "runtime": "trusted-worker", "sandboxed": False})

    def test_parent_swapped_after_initialization(self):
        folder = self.cli.parent
        real = folder.rename(folder.with_name("real"))
        folder.symlink_to(real, target_is_directory=True)
        reply = self.rpc("action.invoke", action="ludusavi.backup", game=GAME)
        self.assertEqual(reply["error"]["code"], -32602)
        self.assertFalse(self.cli.with_suffix(".args").exists())

    def test_auto_backup_and_badge(self):
        for params in ({}, {"game": None}):
            result = self.call("library.sync", event="game.session_ended", game_id=7, session_id=42, **params)
            self.assertTrue(result["scheduled"])
        jobs = [p for name, p in self.calls if name == "jobs.enqueue"]
        self.assertEqual(len(jobs), 2)
        self.assertEqual(jobs[0], jobs[1])
        self.assertFalse(self.cli.with_suffix(".args").exists())
        result = self.call("job.run", job_id=55, **jobs[0])
        self.assertEqual(self.argv(), ["--no-interactive", "--no-manifest-update", "backup", "--api",
                                       "--no-cloud-sync", "--force", "--", GAME["name"]])
        self.assertTrue(result["cached"])
        self.assertEqual(self.cache, {"backup:7": {"bytes": 12000000, "count": 1}})
        progress = [p["percent"] for name, p in self.calls if name == "jobs.progress" and p["job_id"] == 55]
        self.assertEqual(progress, [0, 100])
        ui = self.call("ui.resolve", slot="game.badges", game_id=7)
        self.assertEqual(ui["payload"]["badges"][0]["label"], "Backup OK · 12 MB")

    def test_preview_and_confirmed_restore_do_not_cache(self):
        actions = self.call("ui.resolve", slot="game.context_actions")["payload"]["actions"]
        self.assertIn("ludusavi.restore", [a["id"] for a in actions])
        preview = self.call("action.invoke", action="ludusavi.preview", game=GAME)
        self.assertEqual(preview["files"], ["save.sav"])
        self.assertIn("--preview", self.argv())
        self.assertNotIn("--force", self.argv())
        for method in ("job.run", "action.invoke"):
            self.assertIn("error", self.rpc(method, action="ludusavi.restore", game=GAME))
        conflict = self.rpc("action.invoke", action="ludusavi.restore", game=GAME, title="Other", confirmed=True)
        self.assertIn("error", conflict)
        self.assertIn("--preview", self.argv())
        self.assertTrue(self.call("action.invoke", action="ludusavi.restore", game=GAME, confirmed=True)["ok"])
        self.assertIn("restore", self.argv())
        self.assertIn("--force", self.argv())
        self.assertFalse(self.cache)

    def test_failed_or_excess_reports_never_publish_success(self):
        for title, code in [("partial", -32014), ("failure", -32012), ("invalid", -32013), ("large", -32011)]:
            reply = self.rpc("action.invoke", action="ludusavi.backup", game_id=7, title=title)
            self.assertEqual(reply["error"]["code"], code)
            self.assertEqual(self.calls[-1][1]["status"], "failed")
        self.assertFalse(self.cache)

    def test_cli_deadline(self):
        reply = self.rpc("action.invoke", action="ludusavi.backup", game_id=7, title="slow",
                         deadline_ms=time.time_ns() // 1_000_000 + 400)
        self.assertEqual(reply["error"]["code"], -32012)
        self.assertEqual(self.argv()[-1], "slow")
        self.assertFalse(self.cache)

    def test_broker_failure_distinct_from_cli_failure(self):
        self.deny = "kv.set"
        result = self.call("action.invoke", action="ludusavi.backup", game=GAME)
        self.assertTrue(result["ok"] and not result["cached"])
        self.assertEqual(self.calls[-1][1]["status"], "cache_failed")
        self.deny = "jobs.enqueue"
        self.assertIn("error", self.rpc("library.sync", event="game.session_ended", session_id=2, game=GAME))

    def test_protocol_and_invalid_inputs(self):
        self.send(method="cancel", params={"id": 5})
        self.assertIsNone(self.call("metadata.resolve"))
        self.assertEqual(self.call("ui.resolve", slot="settings.ludusavi")["component"], "metadata-rows")
        self.assertEqual(self.rpc("action.invoke", deadline_ms=1)["error"]["code"], -32002)
        self.assertEqual(self.rpc("tool.run")["error"]["code"], -32601)
        for title in ("", "\n", "bad\0arg"):
            self.assertIn("error", self.rpc("action.invoke", game_id=7, title=title, action="ludusavi.backup"))
        self.assertFalse(self.cli.with_suffix(".args").exists())
