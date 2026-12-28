"""The worker as a real child, with an executable of its own in the place of Ludusavi."""
import json
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "src"))
import main as ludusavi

GAME = {"id": 7, "name": '--gui & echo "one"', "sources": [{"plugin_id": "steam-library", "store_game_id": "42"}]}
NOW = 1767225600  # 1 January 2026
# Answers as docs/schema/general-output.yaml of Ludusavi says, and records what it was asked.
CLI = '''
import json, sys
from pathlib import Path
args = sys.argv[1:]
with Path(__file__).with_suffix('.args').open('a') as log: log.write(json.dumps(args) + '\\n')
name = args[-1]
if name == 'nadie': print('{"errors":{"unknownGames":["nadie"]},"games":{}}'); sys.exit(1)
if 'find' in args: print(json.dumps({'games': {name.title(): {'score': 1.0}}})); sys.exit(0)
if name == 'Large': print('x' * 5000000); sys.exit(0)
if name == 'Invalid': print('bad'); sys.exit(0)
if name == 'Empty': print('{"errors":{"someGamesFailed":null},"overall":{"totalGames":0},"games":{}}'); sys.exit(0)
item = {'failed': name == 'Partial', 'ignored': False}
game = {'decision': 'Processed', 'failed': name == 'Partial', 'registry': {'HKEY': item},
        'files': {'a.sav': {**item, 'bytes': 12000000}, 'b.cfg': {'bytes': 88, 'failed': False, 'ignored': True}}}
if name == 'Blank': game['files']['a.sav'] = {}
print(json.dumps({'errors': {'someGamesFailed': True} if name == 'Partial' else None, 'games': {name: game}}))
if name == 'Broken': sys.exit(1)
'''


class Worker(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.cli = Path(tmp.name).resolve() / "ludusavi"
        self.cli.write_text(f"#!{sys.executable}\n" + CLI)
        self.cli.chmod(0o700)
        self.calls, self.cache, self.deny = [], {}, None
        self.start(cli_path=str(self.cli))

    def start(self, **settings):
        proc = subprocess.Popen([sys.executable, "-B", ROOT / "src/main.py"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        self.addCleanup(lambda: (proc.communicate(), self.assertEqual(proc.returncode, 0)))
        self.proc = proc
        self.call("initialize", protocol=1, settings=settings)

    def send(self, **msg):
        print(json.dumps({"jsonrpc": "2.0", **msg}), file=self.proc.stdin, flush=True)

    def call(self, method, **params):
        self.send(id="user", method=method, params=params)
        while True:
            message = json.loads(self.proc.stdout.readline())
            if "method" not in message:
                return message["result"]
            name, p = message["method"], message["params"]
            self.calls.append((name, p))
            if name == self.deny:
                self.send(id=message["id"], error={"code": -32001, "message": "failed"})
                continue
            if name == "kv.set":
                self.assertTrue(p["idempotency_key"])
                self.cache[p["key"]] = p["value"]
            self.send(id=message["id"], result={"value": self.cache.get(p.get("key"))} if name == "kv.get" else {"ok": True})

    def press(self, **game):
        return self.call("action.invoke", action_id="ludusavi.backup", now_s=NOW, game={**GAME, **game})

    def shown(self, slot):
        return self.call("ui.resolve", slot=slot, game=GAME, now_s=NOW)

    def asked(self):
        log = self.cli.with_suffix(".args")
        return [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []

    def test_a_copy_is_made_and_shown(self):
        self.assertIsNone(self.shown("details.details"))
        self.assertEqual(self.press(), {"ok": True, "message": f"Copia de {GAME['name']} guardada, 12,0 MB"})
        find, backup = self.asked()
        self.assertEqual(find, ["--no-interactive", "--no-manifest-update", "find", "--api", "--backup", "--normalized",
                                "--steam-id", "42", "--", GAME["name"]])
        # The name goes after "--", so that a game cannot be read as an option.
        self.assertEqual(backup, ["--no-interactive", "--no-manifest-update", "backup", "--api", "--force", "--no-cloud-sync",
                                  "--", GAME["name"].title()])
        self.assertEqual(self.shown("details.details")["payload"]["rows"], [{"label": "Copia de la partida", "value": "12,0 MB, del 1/1/2026"}])

    def test_what_did_not_end_well_is_never_a_copy(self):
        failed = "Ludusavi no ha podido guardar la copia entera; ábrelo para ver qué ha pasado"
        for name, sentence in {"nadie": "Ludusavi no conoce ningún juego que se llame nadie", "partial": failed, "invalid": failed,
                               "large": failed, "broken": failed, "blank": failed, "empty": "Ludusavi no ha encontrado partidas guardadas de empty"}.items():
            self.assertEqual(self.press(name=name), {"ok": False, "error": sentence})
        self.assertFalse(self.cache)

    def test_a_program_that_never_ends_is_ended(self):
        started = time.monotonic()
        self.assertEqual(ludusavi.run_cli([sys.executable, "-c", "import time; time.sleep(30)"], 0.3), (None, False))
        self.assertLess(time.monotonic() - started, 10)

    def test_a_copy_that_cannot_be_written_down_is_still_a_copy(self):
        self.deny = "kv.set"
        self.assertTrue(self.press()["ok"])

    def test_the_program_is_the_one_he_chose(self):
        self.start()
        self.assertIsNone(self.shown("game.context_actions"))
        self.assertIn("falta decir dónde está Ludusavi", self.press()["error"])
        other = self.cli.with_name("otro")
        other.write_text("")
        for path in (str(other), "ludusavi", r"\\host\share\ludusavi", str(self.cli.parent / "NUL" / "ludusavi")):
            self.start(cli_path=path)
            self.assertIn("no es Ludusavi", self.press()["error"])
        self.assertFalse(self.asked())
        link = self.cli.parent / "Links"
        link.mkdir()
        (link / "ludusavi").symlink_to(self.cli)
        self.start(cli_path=str(link / "ludusavi"))
        self.assertTrue(self.press()["ok"])


if __name__ == "__main__":
    unittest.main()
