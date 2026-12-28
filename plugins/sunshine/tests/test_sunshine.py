"""The worker as a real child, with an apps.json of its own."""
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

HIS_APP = {"name": "Faro", "cmd": "custom", "detached": ["playcaddy://launch/7"], "notes": [2, True]}
GAME = {"id": 7, "name": "Faro $(HOME)"}
UNTOUCHED = "no se ha podido cambiar apps.json; mira en los ajustes si es el de Sunshine. No se ha tocado nada"


class Worker(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name).resolve() / "apps.json"
        self.bak = self.path.with_name("apps.json.playcaddy.bak")
        self.doc = {"apps": [HIS_APP], "env": {"custom": "keep"}, "other": 123}
        self.original = json.dumps(self.doc).encode()
        self.path.write_bytes(self.original)
        self.start(self.path)

    def start(self, path):
        proc = subprocess.Popen([sys.executable, "-B", ROOT / "src/main.py"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.addCleanup(lambda: (proc.communicate(), self.assertEqual(proc.returncode, 0)))
        self.proc = proc
        self.call("initialize", protocol=1, settings={"apps_path": str(path)} if path else {})

    def call(self, method, **params):
        def send(**msg):
            print(json.dumps({"jsonrpc": "2.0", **msg}), file=self.proc.stdin, flush=True)
        send(id="user", method=method, params=params)
        while True:
            message = json.loads(self.proc.stdout.readline())
            if "method" not in message:
                return message["result"]
            self.assertEqual(message["method"], "jobs.progress")
            send(id=message["id"], result={"ok": True})

    def press(self, action):
        return self.call("action.invoke", action_id="sunshine." + action, game=GAME)

    def label(self):
        shown = self.call("ui.resolve", slot="game.context_actions", game=GAME)
        return shown and shown["payload"]["actions"][0]["label"]

    def card(self):
        return self.call("ui.resolve", slot="settings.sunshine")["payload"]["rows"][0]["value"]

    def test_a_game_goes_in_and_out_and_his_own_apps_stay(self):
        self.assertEqual(self.label(), "Añadir a Sunshine")
        self.assertEqual(self.press("add")["message"], "Faro $(HOME) está en Sunshine; reinicia Sunshine para verlo")
        self.assertEqual(self.bak.read_bytes(), self.original)
        after = self.path.read_bytes()
        self.assertEqual(json.loads(after), {**self.doc, "apps": [HIS_APP, {
            "playcaddy-game-id": "7", "name": "Faro $$(HOME)", "detached": [r'"$(SystemRoot)\explorer.exe" playcaddy://launch/7']}]})
        self.assertEqual(self.card(), "1 en Sunshine")
        rows = self.call("ui.resolve", slot="settings.sunshine")["payload"]["rows"]
        self.assertIn("Activa en Ajustes «Abrir juegos desde fuera»", rows[1]["value"])
        self.press("add")
        self.assertEqual(self.bak.read_bytes(), self.original, "nothing changed, so the copy is not replaced")
        self.assertEqual(self.label(), "Quitar de Sunshine")
        self.press("remove")
        self.assertEqual(json.loads(self.path.read_bytes()), self.doc)
        self.assertEqual(self.bak.read_bytes(), after)

    def test_what_he_added_to_the_entry_stays(self):
        self.press("add")
        doc = json.loads(self.path.read_bytes())
        doc["apps"][1]["image-path"] = "faro.png"
        doc["apps"].append({"name": "Mar"})
        self.path.write_text(json.dumps(doc))
        self.press("add")
        self.assertEqual(json.loads(self.path.read_bytes()), doc)

    def test_a_game_that_is_there_twice_goes_whole(self):
        self.press("add")
        doc = json.loads(self.path.read_bytes())
        doc["apps"].append({**doc["apps"][1], "name": "Faro 2"})
        self.path.write_text(json.dumps(doc))
        self.press("remove")
        self.assertEqual(json.loads(self.path.read_bytes()), self.doc)

    def test_a_file_that_is_not_understood_is_never_written(self):
        for data in [b'{"apps":{}}', b'{"apps":[null]}', b'{"apps":[],"apps":[]}', b"{"]:
            self.path.write_bytes(data)
            self.assertEqual(self.press("add"), {"ok": False, "error": UNTOUCHED})
            self.assertIsNone(self.label())
            self.assertEqual(self.card(), "Ese archivo no es el apps.json de Sunshine")
            self.assertEqual(self.path.read_bytes(), data)
        self.assertFalse(self.bak.exists())

    def test_only_the_local_file_he_chose(self):
        real = self.path.rename(self.path.with_name("real.json"))
        self.path.symlink_to(real)
        self.assertEqual(self.press("add")["error"], UNTOUCHED)
        for path in ("apps.json", r"\\server\share\apps.json", str(real), str(real.parent / "NUL" / "apps.json")):
            self.start(path)
            self.assertEqual(self.press("add")["error"], UNTOUCHED)
        self.assertEqual(real.read_bytes(), self.original)
        self.start(None)
        self.assertIn("falta decir dónde está apps.json", self.press("add")["error"])

    def test_a_backup_that_is_a_link_is_not_followed(self):
        other = self.path.with_name("other")
        other.write_text("suyo")
        self.bak.symlink_to(other)
        self.assertEqual(self.press("add")["error"], UNTOUCHED)
        self.assertEqual((other.read_text(), self.path.read_bytes()), ("suyo", self.original))

    def test_when_windows_refuses_the_file_stays_as_it_was(self):
        replace = os.replace

        def refuse(source, target):
            if target == self.path:
                raise PermissionError
            replace(source, target)

        his = self.path.with_name("apps.json.bak")
        his.write_text("suyo")
        worker = sunshine.Sunshine()
        worker.path = str(self.path)
        with patch.object(os, "replace", refuse):
            answer = worker.action_invoke({"action_id": "sunshine.add", "game": GAME})
        self.assertEqual(answer["error"], "Windows solo deja cambiar apps.json a un administrador; no se ha tocado nada")
        self.assertEqual(self.path.read_bytes(), self.original)
        self.assertEqual((his.read_text(), self.bak.read_bytes()), ("suyo", self.original))
        self.assertEqual(set(self.path.parent.iterdir()), {self.path, self.bak, his})


if __name__ == "__main__":
    unittest.main()
