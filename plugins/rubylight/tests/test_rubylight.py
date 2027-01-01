"""Integration and unit tests for the Rubylight Level 1 trusted worker."""

import hashlib
import json
import os
import stat
import subprocess
import sys
import tempfile
import tomllib
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))
import main as rubylight  # noqa: E402

RUBYLIGHT_EXISTING_APP = {
    "name": "Desktop",
    "uuid": "11111111-2222-3333-4444-555555555555",
    "virtual-display-mode": "per-client",
    "virtual-display-layout": "exclusive",
    "config-overrides": {"encoder": "nvenc", "hevc_mode": 2},
    "auto-detach": True,
    "wait-all": True,
    "prep-cmd": [{"do": "display-switch.exe", "undo": "display-restore.exe"}],
    "playnite-fullscreen": True,
    "image-path": "desktop.png",
}

RUBYLIGHT_DOC = {
    "sync-owner-version": 4,
    "env": {"PATH": "$(PATH)", "CUSTOM_VAR": "keep"},
    "apps": [RUBYLIGHT_EXISTING_APP],
}


def sha256_of(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


class WorkerHarness:
    def __init__(self, test_case, settings=None, env_overrides=None):
        self.test_case = test_case
        env = os.environ.copy()
        for key in ("ProgramData", "PROGRAMDATA", "LocalAppData", "LOCALAPPDATA"):
            env.pop(key, None)
        if env_overrides:
            env.update(env_overrides)
        self.proc = subprocess.Popen(
            [sys.executable, "-B", str(ROOT / "src" / "main.py")],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            text=True,
            env=env,
        )
        test_case.addCleanup(self.close)
        if settings is not None:
            reply = self.call("initialize", protocol=1, settings=settings)
            test_case.assertEqual(reply["protocol"], 1)
            test_case.assertEqual(reply["runtime"], "trusted-worker")

    def close(self):
        if self.proc.poll() is None:
            self.proc.communicate()
        self.test_case.assertEqual(self.proc.returncode, 0)

    def send_raw(self, text):
        self.proc.stdin.write(text + "\n")
        self.proc.stdin.flush()
        return json.loads(self.proc.stdout.readline())

    def call_raw(self, method, req_id="req-1", **params):
        msg = {"jsonrpc": "2.0", "id": req_id, "method": method, "params": params}
        return self.send_raw(json.dumps(msg))

    def call(self, method, **params):
        self.proc.stdin.write(json.dumps({"jsonrpc": "2.0", "id": "user", "method": method, "params": params}) + "\n")
        self.proc.stdin.flush()
        while True:
            message = json.loads(self.proc.stdout.readline())
            if "method" not in message:
                self.test_case.assertIn("result", message, msg=f"Unexpected RPC error: {message}")
                return message["result"]
            self.test_case.assertEqual(message["method"], "jobs.progress")
            reply = {"jsonrpc": "2.0", "id": message["id"], "result": {"ok": True}}
            self.proc.stdin.write(json.dumps(reply) + "\n")
            self.proc.stdin.flush()


class RubylightWorkerTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.apps_path = self.root / "apps.json"
        self.bak_path = self.root / "apps.json.playcaddy.bak"
        self.exe_path = self.root / "PlayCaddy.exe"
        self.exe_path.write_bytes(b"stub-exe")
        self.cover_path = self.root / "cover.png"
        self.cover_bytes = b"\x89PNG\r\n\x1a\ncover-data"
        self.cover_path.write_bytes(self.cover_bytes)
        self.original = json.dumps(RUBYLIGHT_DOC, indent=2).encode("utf-8")
        self.apps_path.write_bytes(self.original)

    def spawn(self, settings=None, env_overrides=None):
        cfg = {"apps_path": str(self.apps_path), "playcaddy_exe": str(self.exe_path)} if settings is None else settings
        return WorkerHarness(self, settings=cfg, env_overrides=env_overrides)

    def test_lossless_playcaddy_fullscreen_add_idempotent_and_remove(self):
        worker = self.spawn()
        res = worker.call("action.invoke", action_id="rubylight.add_playcaddy")
        self.assertTrue(res["ok"])
        self.assertEqual(self.bak_path.read_bytes(), self.original)

        doc = json.loads(self.apps_path.read_bytes())
        self.assertEqual(doc["sync-owner-version"], 4)
        self.assertEqual(doc["env"], RUBYLIGHT_DOC["env"])
        self.assertEqual(doc["apps"][0], RUBYLIGHT_EXISTING_APP)
        self.assertEqual(doc["apps"][1], {
            "playcaddy-entry": "fullscreen",
            "name": "PlayCaddy (Fullscreen)",
            "cmd": f'"{self.exe_path}" --fullscreen',
            "working-dir": str(self.exe_path.parent),
            "auto-detach": True,
            "wait-all": True,
            "prep-cmd": [],
            "image-path": "",
        })

        # User adds Rubylight-only metadata to our entry; re-add is lossless & idempotent.
        doc["apps"][1]["uuid"] = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
        doc["apps"][1]["virtual-display-mode"] = "auto"
        doc["apps"][1]["config-overrides"] = {"fps": 144}
        enriched = (json.dumps(doc, indent=2) + "\n").encode("utf-8")
        self.apps_path.write_bytes(enriched)

        res2 = worker.call("action.invoke", action_id="rubylight.add_playcaddy")
        self.assertTrue(res2["ok"])
        self.assertEqual(self.apps_path.read_bytes(), enriched)
        self.assertEqual(self.bak_path.read_bytes(), self.original, "No-op re-add must not overwrite backup")

        # Duplicate fullscreen entry is also removed cleanly without touching existing Rubylight apps.
        doc["apps"].append({**doc["apps"][1], "name": "PlayCaddy Copy"})
        before_remove = (json.dumps(doc, indent=2) + "\n").encode("utf-8")
        self.apps_path.write_bytes(before_remove)

        res3 = self.spawn(settings={"apps_path": str(self.apps_path)}).call("action.invoke", action_id="rubylight.remove_playcaddy")
        self.assertTrue(res3["ok"])
        self.assertEqual(self.bak_path.read_bytes(), before_remove)
        self.assertEqual(json.loads(self.apps_path.read_bytes()), RUBYLIGHT_DOC)

    def test_add_and_remove_game_with_cover_and_hardlinked_media(self):
        linked_cover = self.root / "linked_cover.webp"
        os.link(self.cover_path, linked_cover)
        cover_hash = sha256_of(self.cover_path)
        game = {"id": 42, "name": "Faro $(HOME)", "cover_path": str(linked_cover)}

        worker = self.spawn()
        res = worker.call("action.invoke", action_id="rubylight.add", game=game)
        self.assertTrue(res["ok"])
        self.assertEqual(sha256_of(self.cover_path), cover_hash, "Cover media must never be mutated")

        doc = json.loads(self.apps_path.read_bytes())
        self.assertEqual(doc["sync-owner-version"], 4)
        self.assertEqual(doc["apps"][0], RUBYLIGHT_EXISTING_APP)
        self.assertEqual(doc["apps"][1], {
            "playcaddy-game-id": "42",
            "name": "Faro $$(HOME)",
            "detached": [r'"$(SystemRoot)\explorer.exe" playcaddy://launch/42'],
            "auto-detach": True,
            "prep-cmd": [],
            "image-path": str(linked_cover),
        })

        # Invalid cover paths are ignored safely.
        bad_game = {"id": 99, "name": "Nube", "cover_path": str(self.exe_path)}
        self.assertTrue(worker.call("action.invoke", action_id="rubylight.add", game=bad_game)["ok"])
        doc2 = json.loads(self.apps_path.read_bytes())
        self.assertEqual(doc2["apps"][2]["image-path"], "")

        # Remove game 42 leaves existing Rubylight app and game 99 intact.
        self.assertTrue(worker.call("action.invoke", action_id="rubylight.remove", game=game)["ok"])
        doc3 = json.loads(self.apps_path.read_bytes())
        self.assertEqual(len(doc3["apps"]), 2)
        self.assertEqual(doc3["apps"][0], RUBYLIGHT_EXISTING_APP)
        self.assertEqual(doc3["apps"][1]["playcaddy-game-id"], "99")

    def test_auto_detection_order_and_playcaddy_exe_fallback(self):
        pd = self.root / "programdata"
        lad = self.root / "localappdata"
        p1 = pd / "Butterpollo" / "config" / "apps.json"
        p2 = lad / "ButterpolloRust" / "config" / "apps.json"
        p3 = lad / "Rubylight" / "config" / "apps.json"
        exe = lad / "Programs" / "PlayCaddy" / "PlayCaddy.exe"
        for target in (p1, p2, p3):
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(self.original)
        exe.parent.mkdir(parents=True, exist_ok=True)
        exe.write_bytes(b"exe")
        env = {"ProgramData": str(pd), "LocalAppData": str(lad)}

        # Order 1: ProgramData\Butterpollo wins.
        w1 = self.spawn(settings={}, env_overrides=env)
        self.assertTrue(w1.call("action.invoke", action_id="rubylight.add_playcaddy")["ok"])
        self.assertEqual(len(json.loads(p1.read_bytes())["apps"]), 2)
        self.assertEqual(len(json.loads(p2.read_bytes())["apps"]), 1)

        # Order 2: ButterpolloRust wins when ProgramData absent.
        p1.unlink()
        w2 = self.spawn(settings={}, env_overrides=env)
        self.assertTrue(w2.call("action.invoke", action_id="rubylight.add_playcaddy")["ok"])
        self.assertEqual(len(json.loads(p2.read_bytes())["apps"]), 2)
        self.assertEqual(len(json.loads(p3.read_bytes())["apps"]), 1)

        # Order 3: Rubylight fallback wins when first two absent.
        p2.unlink()
        w3 = self.spawn(settings={}, env_overrides=env)
        self.assertTrue(w3.call("action.invoke", action_id="rubylight.add_playcaddy")["ok"])
        self.assertEqual(len(json.loads(p3.read_bytes())["apps"]), 2)

        # Missing playcaddy_exe returns clear Spanish guidance.
        exe.unlink()
        w4 = self.spawn(settings={"apps_path": str(self.apps_path)}, env_overrides=env)
        err = w4.call("action.invoke", action_id="rubylight.add_playcaddy")
        self.assertFalse(err["ok"])
        self.assertIn("playcaddy_exe", err["error"])

    def test_ui_contributions_settings_and_context_actions(self):
        game = {"id": 7, "name": "Hades"}
        worker = self.spawn()

        # Before adding anything: editable, PlayCaddy not added, 0 games, neutral deep-link note.
        card = worker.call("ui.resolve", slot="settings.rubylight")
        rows = {row["label"]: row["value"] for row in card["payload"]["rows"]}
        self.assertEqual(rows["Estado"], "Listo (editable)")
        self.assertEqual(rows["PlayCaddy (Fullscreen)"], "No añadido")
        self.assertTrue(rows["Juegos publicados"].startswith("0"))
        self.assertIn("playcaddy://launch", rows["Enlaces externos"])
        self.assertEqual(card["more"][0]["payload"]["actions"][0]["id"], "rubylight.add_playcaddy")

        ctx = worker.call("ui.resolve", slot="game.context_actions", game=game)
        self.assertEqual(
            [(a["id"], a["label"]) for a in ctx["payload"]["actions"]],
            [("rubylight.add", "Añadir a Rubylight")],
        )

        # After adding PlayCaddy (Fullscreen) and the game:
        self.assertTrue(worker.call("action.invoke", action_id="rubylight.add_playcaddy")["ok"])
        self.assertTrue(worker.call("action.invoke", action_id="rubylight.add", game=game)["ok"])

        card2 = worker.call("ui.resolve", slot="settings.rubylight")
        rows2 = {row["label"]: row["value"] for row in card2["payload"]["rows"]}
        self.assertEqual(rows2["PlayCaddy (Fullscreen)"], "Añadido")
        self.assertEqual(rows2["Juegos publicados"], "1 en Rubylight")
        self.assertIn("playcaddy://launch", rows2["Enlaces externos"])
        self.assertEqual(card2["more"][0]["payload"]["actions"][0]["id"], "rubylight.remove_playcaddy")

        ctx2 = worker.call("ui.resolve", slot="game.context_actions", game=game)
        self.assertEqual(
            [(a["id"], a["label"]) for a in ctx2["payload"]["actions"]],
            [("rubylight.remove", "Quitar de Rubylight")],
        )

        # When apps.json is missing: clear Spanish status and no context actions.
        missing = self.spawn(settings={})
        m_rows = {row["label"]: row["value"] for row in missing.call("ui.resolve", slot="settings.rubylight")["payload"]["rows"]}
        self.assertEqual(m_rows["Estado"], "No encontrado — indica apps.json")
        self.assertIsNone(missing.call("ui.resolve", slot="game.context_actions", game=game))

    def test_readonly_apps_json_honesty_and_copy_ready_snippet(self):
        before_hash = sha256_of(self.apps_path)
        self.apps_path.chmod(stat.S_IRUSR | stat.S_IRGRP | stat.S_IROTH)
        self.addCleanup(lambda: self.apps_path.chmod(stat.S_IRUSR | stat.S_IWUSR))

        worker = self.spawn()
        rows = {row["label"]: row["value"] for row in worker.call("ui.resolve", slot="settings.rubylight")["payload"]["rows"]}
        self.assertIn("Solo lectura", rows["Estado"])
        self.assertIn("https://127.0.0.1:47990", rows["Consola web Rubylight"])
        self.assertIn(f'"{self.exe_path}" --fullscreen', rows["Consola web Rubylight"])

        res = worker.call("action.invoke", action_id="rubylight.add_playcaddy")
        self.assertFalse(res["ok"])
        self.assertLessEqual(len(res["error"].encode("utf-8")), 180)
        self.assertIn(str(self.apps_path.parent), res["error"])
        self.assertIn("https://127.0.0.1:47990", res["error"])
        self.assertEqual(self.apps_path.read_bytes(), self.original)
        self.assertEqual(sha256_of(self.apps_path), before_hash)
        self.assertFalse(self.bak_path.exists())

        # Relative cover_path from Core (library/<guid>/c.png) degrades cleanly to empty image-path.
        self.apps_path.chmod(stat.S_IRUSR | stat.S_IWUSR)
        rel_res = worker.call("action.invoke", action_id="rubylight.add", game={"id": 99, "name": "Hades", "cover_path": "library/abc/cover.png"})
        self.assertTrue(rel_res["ok"])
        rel_doc = json.loads(self.apps_path.read_bytes())
        hades = next(a for a in rel_doc["apps"] if a.get("playcaddy-game-id") == "99")
        self.assertEqual(hades["image-path"], "")
        self.apps_path.write_bytes(self.original)
        self.bak_path.unlink(missing_ok=True)

        # Also test PermissionError thrown during os.replace directly.
        real_replace = os.replace

        def deny_target(src, dst):
            if Path(dst) == self.apps_path:
                raise PermissionError("Access denied")
            real_replace(src, dst)

        direct = rubylight.Rubylight()
        direct.apps_path = str(self.apps_path)
        direct.playcaddy_exe = str(self.exe_path)
        with patch.object(os, "replace", deny_target):
            res_game = direct.action_invoke({"action_id": "rubylight.add", "game": {"id": 5, "name": "Celeste"}})
        self.assertFalse(res_game["ok"])
        self.assertLessEqual(len(res_game["error"].encode("utf-8")), 180)
        self.assertIn(str(self.apps_path.parent), res_game["error"])
        self.assertIn("https://127.0.0.1:47990", res_game["error"])
        self.assertEqual(self.apps_path.read_bytes(), self.original)
        self.assertEqual(sha256_of(self.apps_path), before_hash)

    def test_oversized_apps_json_rejected_without_touching_file(self):
        big = b'{"apps":[],"pad":"' + (b"x" * (rubylight.MAX_BYTES + 16)) + b'"}'
        self.apps_path.write_bytes(big)
        before_hash = sha256_of(self.apps_path)
        worker = self.spawn()
        res = worker.call("action.invoke", action_id="rubylight.add_playcaddy")
        self.assertFalse(res["ok"])
        self.assertEqual(sha256_of(self.apps_path), before_hash)
        self.assertFalse(self.bak_path.exists())

    def test_readonly_remove_leaves_file_untouched(self):
        worker = self.spawn()
        self.assertTrue(worker.call("action.invoke", action_id="rubylight.add_playcaddy")["ok"])
        before_bytes = self.apps_path.read_bytes()
        before_hash = sha256_of(self.apps_path)
        self.apps_path.chmod(stat.S_IRUSR | stat.S_IRGRP | stat.S_IROTH)
        self.addCleanup(lambda: self.apps_path.chmod(stat.S_IRUSR | stat.S_IWUSR))

        res = worker.call("action.invoke", action_id="rubylight.remove_playcaddy")
        self.assertFalse(res["ok"])
        self.assertLessEqual(len(res["error"].encode("utf-8")), 180)
        self.assertIn(str(self.apps_path.parent), res["error"])
        self.assertIn("https://127.0.0.1:47990", res["error"])
        self.assertEqual(self.apps_path.read_bytes(), before_bytes)
        self.assertEqual(sha256_of(self.apps_path), before_hash)

    def test_concurrent_modification_conflict_aborts_without_clobber(self):
        external_doc = {**RUBYLIGHT_DOC, "apps": [*RUBYLIGHT_DOC["apps"], {"name": "ExternalEdit"}]}
        external_bytes = (json.dumps(external_doc, indent=2) + "\n").encode("utf-8")
        real_load = rubylight.load_apps

        def load_then_modify(path):
            loaded = real_load(path)
            path.write_bytes(external_bytes)
            return loaded

        direct = rubylight.Rubylight()
        direct.apps_path = str(self.apps_path)
        direct.playcaddy_exe = str(self.exe_path)
        with patch.object(rubylight, "load_apps", load_then_modify):
            res = direct.action_invoke({"action_id": "rubylight.add_playcaddy"})
        self.assertFalse(res["ok"])
        self.assertIn("cambió mientras se guardaba", res["error"])
        self.assertEqual(self.apps_path.read_bytes(), external_bytes)

    def test_unsafe_paths_symlinks_and_corrupt_json_rejected(self):
        # Symlink backup must never be followed.
        victim = self.root / "victim.txt"
        victim.write_text("intact", encoding="utf-8")
        self.bak_path.symlink_to(victim)
        worker = self.spawn()
        self.assertFalse(worker.call("action.invoke", action_id="rubylight.add_playcaddy")["ok"])
        self.assertEqual((victim.read_text(encoding="utf-8"), self.apps_path.read_bytes()), ("intact", self.original))
        self.bak_path.unlink()

        # Corrupt / duplicate-key JSON is never overwritten.
        for bad in (b'{"apps":{}}', b'{"apps":[null]}', b'{"apps":[],"apps":[]}', b"{"):
            self.apps_path.write_bytes(bad)
            self.assertFalse(worker.call("action.invoke", action_id="rubylight.add_playcaddy")["ok"])
            self.assertEqual(self.apps_path.read_bytes(), bad)
        self.apps_path.write_bytes(self.original)

        # Symlink apps.json, relative path, UNC, wrong filename, DOS device all rejected.
        real = self.apps_path.rename(self.root / "real.json")
        self.apps_path.symlink_to(real)
        self.assertFalse(worker.call("action.invoke", action_id="rubylight.add_playcaddy")["ok"])
        for bad_path in ("apps.json", r"\\server\share\apps.json", str(real), str(self.root / "NUL" / "apps.json")):
            w = self.spawn(settings={"apps_path": bad_path, "playcaddy_exe": str(self.exe_path)})
            self.assertFalse(w.call("action.invoke", action_id="rubylight.add_playcaddy")["ok"])
        self.assertEqual(real.read_bytes(), self.original)

    def test_protocol_validation_and_shutdown(self):
        worker = WorkerHarness(self, settings=None)
        uninit = worker.call_raw("ui.resolve", slot="settings.rubylight")
        self.assertEqual(uninit["error"]["code"], -32000)

        bad_ver = worker.call_raw("initialize", protocol=2, settings={})
        self.assertEqual(bad_ver["error"]["code"], -32602)

        ok_init = worker.call_raw("initialize", protocol=1, settings={})
        self.assertEqual(ok_init["result"]["protocol"], 1)

        dup_init = worker.call_raw("initialize", protocol=1, settings={})
        self.assertEqual(dup_init["error"]["code"], -32600)

        unknown = worker.call_raw("does.not.exist")
        self.assertEqual(unknown["error"]["code"], -32601)

        expired = worker.call_raw("ui.resolve", slot="settings.rubylight", deadline_ms=1)
        self.assertEqual(expired["error"]["code"], -32002)

        dup_key = worker.send_raw('{"jsonrpc":"2.0","id":1,"method":"cancel","method":"cancel"}')
        self.assertEqual(dup_key["error"]["code"], -32700)

        nan_msg = worker.send_raw('{"jsonrpc":"2.0","id":1,"method":"cancel","params":{"x":NaN}}')
        self.assertEqual(nan_msg["error"]["code"], -32700)

        bye = worker.call_raw("shutdown")
        self.assertEqual(bye["result"], {"ok": True})

    def test_manifest_matches_protocol_v1_schema(self):
        data = tomllib.loads((ROOT / "plugin.toml").read_text(encoding="utf-8"))
        plug = data["plugin"]
        self.assertEqual(plug["id"], "rubylight")
        self.assertEqual(plug["name"], "Rubylight")
        self.assertEqual(plug["version"], "1.0.0")
        self.assertEqual(plug["protocol"], 1)
        self.assertEqual(plug["runtime"], "trusted-worker")
        self.assertEqual(plug["entry"], "dist/rubylight-worker.exe")
        self.assertEqual(data["permissions"]["capabilities"], ["games.read", "jobs.schedule", "ui.contribute"])
        self.assertEqual(data["permissions"]["network"], [])
        self.assertEqual(data["activation"]["events"], [])
        self.assertEqual(
            data["activation"]["actions"],
            ["rubylight.add_playcaddy", "rubylight.remove_playcaddy", "rubylight.add", "rubylight.remove"],
        )
        ui_pairs = {(u["slot"], u["component"]) for u in data["ui"]}
        self.assertIn(("game.context_actions", "actions"), ui_pairs)
        self.assertIn(("settings.rubylight", "metadata-rows"), ui_pairs)
        self.assertEqual([s["key"] for s in data["settings"]], ["apps_path", "playcaddy_exe"])


if __name__ == "__main__":
    unittest.main()
