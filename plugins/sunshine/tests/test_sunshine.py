import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))
import main as sunshine

USER_APP = {"name": "Arcade", "cmd": "custom", "detached": ["playcaddy://launch/7"], "notes": [2, True]}
GAME = {"id": 7, "name": "Arcade"}


class LiveWorker(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir=ROOT / "tests")
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / "apps.json"
        self.bak = self.path.with_suffix(".json.bak")
        self.doc = {"apps": [USER_APP], "env": {"custom": "keep"}, "other": 123}
        self.original = json.dumps(self.doc).encode()
        self.path.write_bytes(self.original)
        self.proc = subprocess.Popen([sys.executable, "-B", ROOT / "src/main.py"],
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.addCleanup(self.close)

    def close(self):
        with self.proc:
            if self.proc.poll() is None:
                self.assertEqual(self.call("shutdown"), {"ok": True})
                self.assertEqual(self.proc.wait(timeout=3), 0)

    def exchange(self, line):
        print(line, file=self.proc.stdin, flush=True)
        reply = json.loads(self.proc.stdout.readline())
        self.assertEqual(reply["jsonrpc"], "2.0")
        return reply

    def rpc(self, method, **params):
        reply = self.exchange(json.dumps({"jsonrpc": "2.0", "id": 17, "method": method, "params": params}))
        self.assertEqual(reply["id"], 17)
        return reply

    def call(self, method, **params):
        return self.rpc(method, **params)["result"]

    def initialize(self):
        reply = self.call("initialize", protocol=1, settings={"apps_path": str(self.path)})
        self.assertEqual(reply, {"protocol": 1, "runtime": "trusted-worker", "sandboxed": False})

    def action(self):
        ui = self.call("ui.resolve", slot="game.context_actions", game_id=7)
        return ui["payload"]["actions"][0]

    def test_toggle_preserves_user_app_and_backup(self):
        self.initialize()
        self.assertEqual(self.action()["label"], "Export to Sunshine")
        self.call("action.invoke", action=self.action()["id"], game=GAME)
        self.assertEqual(self.bak.read_bytes(), self.original)
        after = self.path.read_bytes()
        doc = json.loads(after)
        self.assertEqual(doc["apps"][0], USER_APP)
        self.assertEqual(doc["apps"][1]["detached"], [r'"$(SystemRoot)\explorer.exe" playcaddy://launch/7'])
        result = self.call("action.invoke", action="sunshine.export", game_id=7, name="Arcade", game=None)
        self.assertFalse(result["changed"])
        self.assertEqual(self.bak.read_bytes(), self.original)
        self.assertEqual(self.action()["label"], "Remove from Sunshine")
        badge = self.call("ui.resolve", slot="game.badges", game=GAME)
        self.assertEqual(badge["payload"]["badges"][0]["label"], "Sunshine")
        self.call("action.invoke", action=self.action()["id"], game=GAME)
        self.assertEqual(json.loads(self.path.read_bytes()), self.doc)
        self.assertEqual(self.bak.read_bytes(), after)
        self.assertIsNone(self.call("ui.resolve", slot="game.badges", game=GAME))

    def test_snapshot_updates_only_owned_and_rejects_partial(self):
        self.initialize()
        self.call("library.sync", games=[GAME, {"id": 8, "name": "Two"}], complete=True)
        before = self.path.read_bytes()
        for games, complete in [([], False), ([GAME, GAME], True), ([GAME, {"id": "9&run", "name": "X"}], True)]:
            self.assertIn("error", self.rpc("job.run", games=games, complete=complete))
        self.assertEqual(self.path.read_bytes(), before)
        self.call("job.run", complete=True, games=[{"id": 7, "name": "日本 $(HOME)"}])
        doc = json.loads(self.path.read_bytes())
        self.assertEqual(len(doc["apps"]), 2)
        self.assertEqual(doc["apps"][1]["name"], "日本 $$(HOME)")
        self.assertEqual(doc["apps"][0], USER_APP)
        self.assertEqual(self.bak.read_bytes(), before)

    def test_local_path_only(self):
        for path in ["apps.json", "//host/share/apps.json", r"\\server\share\apps.json",
                     r"\/host/share/apps.json", r"/\host/share/apps.json",
                     str(self.path) + ":stream", str(self.path.parent / "../apps.json"),
                     str(self.path.with_suffix(".txt"))]:
            self.assertEqual(self.rpc("initialize", settings={"apps_path": path})["error"]["code"], -32602)
        for name in ("CONOUT$", "CONIN$", "NUL", "COM1", "AUX.txt", "prn", "lpt²"):
            with self.subTest(name=name):
                folder = self.path.parent / name
                folder.mkdir()
                candidate = folder / "apps.json"
                candidate.write_bytes(self.original)
                reply = self.rpc("initialize", settings={"apps_path": str(candidate)})
                self.assertEqual(reply["error"]["code"], -32602)
        self.initialize()
        self.assertFalse(self.bak.exists())

    def test_linked_directory_rejected(self):
        link = self.path.parent / "linked"
        link.symlink_to(self.path.parent, target_is_directory=True)
        reply = self.rpc("initialize", settings={"apps_path": str(link / "apps.json")})
        self.assertIn("error", reply)
        self.initialize()

    def test_link_swaps_and_backup_links_rejected(self):
        self.initialize()
        real = self.path.rename(self.path.parent / "real.json")
        self.path.symlink_to(real)
        self.assertIn("error", self.rpc("action.invoke", action="sunshine.export", game=GAME))
        self.path.unlink()
        self.path.write_bytes(self.original)
        self.bak.symlink_to(real)
        self.assertIn("error", self.rpc("action.invoke", action="sunshine.export", game=GAME))
        self.assertTrue(self.bak.is_symlink())
        self.assertEqual(real.read_bytes(), self.original)
        self.assertEqual(self.path.read_bytes(), self.original)

    def test_malformed_config_not_overwritten(self):
        self.initialize()
        for data in [b'{"apps":{}}', b'{"apps":[null]}', b'{"apps":[],"apps":[]}', b'{']:
            self.path.write_bytes(data)
            self.assertIn("error", self.rpc("action.invoke", action="sunshine.export", game=GAME))
            self.assertEqual(self.path.read_bytes(), data)
            self.assertFalse(self.bak.exists())

    def test_replace_failure_preserves_original_and_cleans_temp(self):
        replace = os.replace

        def fail_final(source, target):
            if target == self.path:
                raise PermissionError
            replace(source, target)

        with patch.object(os, "replace", fail_final), self.assertRaises(PermissionError):
            sunshine.save(self.path, self.original, {"apps": []}, None)
        self.assertEqual(self.path.read_bytes(), self.original)
        self.assertEqual(self.bak.read_bytes(), self.original)
        self.assertEqual(set(self.path.parent.iterdir()), {self.path, self.bak})

    def test_invalid_requests_recover(self):
        self.assertEqual(self.rpc("ui.resolve")["error"]["code"], -32000)
        self.assertEqual(self.exchange("x" * 1048577)["error"]["code"], -32700)
        self.assertIn("error", self.rpc("initialize", protocol=2))
        self.initialize()
        self.assertIsNone(self.call("metadata.resolve"))
        self.assertEqual(self.rpc("action.invoke", deadline_ms=1)["error"]["code"], -32002)
        self.assertEqual(self.rpc("shell")["error"]["code"], -32601)
        self.assertEqual(self.call("ui.resolve", slot="settings.sunshine")["component"], "metadata-rows")
