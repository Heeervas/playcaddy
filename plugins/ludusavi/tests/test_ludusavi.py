"""The worker as a real child, with an executable of its own in the place of Ludusavi."""
import json
import os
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
NOW = 1767225600  # 1 January 2026 00:00:00 UTC

# Answers as docs/schema/general-output.yaml of Ludusavi says, and records what it was asked.
CLI = '''
import json, os, sys
from pathlib import Path
args = sys.argv[1:]
with Path(__file__).with_suffix('.args').open('a') as log: log.write(json.dumps(args) + '\\n')
name = args[-1]
if name == 'nadie': print('{"errors":{"unknownGames":["nadie"]},"games":{}}'); sys.exit(1)
if 'find' in args: print(json.dumps({'games': {name.title(): {'score': 1.0}}})); sys.exit(0)
if 'restore' in args:
    save_file = os.environ.get('FAKE_SAVE_PATH', '/nonexistent/a.sav')
    when = os.environ.get('FAKE_SNAP_WHEN', '2026-01-01T00:00:00Z')
    if name == 'Restorebroken':
        print('{"errors":{"someGamesFailed":true},"games":{}}')
        sys.exit(1)
    if name == 'Restoreempty':
        print(json.dumps({'errors': None, 'games': {name: {'decision': 'Processed', 'failed': False, 'files': {}, 'registry': {}}}}))
        sys.exit(0)
    game = {
        'decision': 'Processed',
        'failed': False,
        'when': when,
        'files': {
            save_file: {'bytes': 4096, 'failed': False, 'ignored': False, 'change': 'Different'},
            'ignored.tmp': {'bytes': 12, 'failed': False, 'ignored': True, 'change': 'Same'},
        },
        'registry': {},
    }
    print(json.dumps({'errors': None, 'games': {name: game}}))
    sys.exit(0)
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
        self.tmpdir = Path(tmp.name).resolve()
        self.cli = self.tmpdir / "ludusavi"
        self.cli.write_text(f"#!{sys.executable}\n" + CLI)
        self.cli.chmod(0o700)
        self.save_file = self.tmpdir / "savegame.sav"
        self.save_file.write_bytes(b"initial-save-data")
        os.utime(self.save_file, (NOW - 300, NOW - 300))
        self.calls, self.cache, self.deny = [], {}, None
        self.extra_env = {"FAKE_SAVE_PATH": str(self.save_file), "FAKE_SNAP_WHEN": "2026-01-01T00:00:00Z"}
        self.start(cli_path=str(self.cli))

    def start(self, **settings):
        env = {**os.environ, **self.extra_env}
        proc = subprocess.Popen(
            [sys.executable, "-B", ROOT / "src/main.py"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            text=True,
            env=env,
        )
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
                if p["value"] is None:
                    self.cache.pop(p["key"], None)
                else:
                    self.cache[p["key"]] = p["value"]
            self.send(id=message["id"], result={"value": self.cache.get(p.get("key"))} if name == "kv.get" else {"ok": True})

    def press(self, **game):
        return self.call("action.invoke", action_id="ludusavi.backup", now_s=NOW, game={**GAME, **game})

    def shown(self, slot, now_s=NOW):
        return self.call("ui.resolve", slot=slot, game=GAME, now_s=now_s)

    def asked(self):
        log = self.cli.with_suffix(".args")
        return [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []

    def test_a_copy_is_made_and_shown(self):
        self.assertIsNone(self.shown("details.details"))
        reply = self.press()
        self.assertTrue(reply["ok"])
        self.assertEqual(reply["message"], f"Copia de {GAME['name']} guardada, 12,0 MB")
        find, backup = self.asked()
        self.assertEqual(find, ["--no-interactive", "--no-manifest-update", "find", "--api", "--backup", "--normalized",
                                "--steam-id", "42", "--", GAME["name"]])
        # The name goes after "--", so that a game cannot be read as an option.
        self.assertEqual(backup, ["--no-interactive", "--no-manifest-update", "backup", "--api", "--force", "--no-cloud-sync",
                                  "--", GAME["name"].title()])
        self.assertEqual(self.shown("details.details")["payload"]["rows"], [{"label": "Copia de la partida", "value": "12,0 MB, del 1/1/2026"}])
        # Two hours later, Dossier pill shows relative age.
        later = self.shown("details.details", now_s=NOW + 7200)
        self.assertEqual(later["payload"]["rows"], [{"label": "Copia de la partida", "value": "Guardado hace 2 h · 12,0 MB"}])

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

    def test_session_ended_dedup_via_job_run_and_action_invoke(self):
        first = self.call(
            "job.run",
            kind="game.session_ended",
            event="game.session_ended",
            session_id="sess-42",
            game_id=GAME["id"],
            game=GAME,
            now_s=NOW,
        )
        self.assertTrue(first["ok"])
        self.assertEqual(len(self.asked()), 2)

        # Replay via action.invoke with the same session_id must skip without calling Ludusavi again.
        replay = self.call(
            "action.invoke",
            action_id="ludusavi.backup",
            event="game.session_ended",
            session_id="sess-42",
            game_id=GAME["id"],
            game=GAME,
            now_s=NOW + 10,
        )
        self.assertTrue(replay["ok"])
        self.assertEqual(replay["status"], "skipped")
        self.assertEqual(len(self.asked()), 2)

    def test_session_ended_failure_records_dossier_error_without_forging_backup(self):
        res = self.call(
            "job.run",
            kind="game.session_ended",
            event="game.session_ended",
            session_id="sess-fail-1",
            game_id=GAME["id"],
            game={**GAME, "name": "partial"},
            now_s=NOW,
        )
        self.assertFalse(res["ok"])
        self.assertNotIn(f"backup:{GAME['id']}", self.cache)
        shown = self.shown("details.details")
        self.assertEqual(shown["payload"]["rows"], [{"label": "Copia de la partida", "value": "No se pudo respaldar"}])

        # Replay of the failed session_id still deduplicates automatically.
        replay = self.call(
            "job.run",
            kind="game.session_ended",
            event="game.session_ended",
            session_id="sess-fail-1",
            game_id=GAME["id"],
            game={**GAME, "name": "partial"},
            now_s=NOW + 5,
        )
        self.assertTrue(replay["ok"])
        self.assertEqual(replay["status"], "skipped")

    def test_dossier_pill_states(self):
        self.assertEqual(ludusavi.format_save_pill(None, None, NOW), "Sin copia")
        self.assertEqual(ludusavi.format_save_pill(None, {"status": "pending"}, NOW), "Pendiente")
        self.assertEqual(ludusavi.format_save_pill(None, {"status": "failed"}, NOW), "No se pudo respaldar")
        self.assertEqual(ludusavi.format_save_pill({"at": NOW - 7200, "bytes": 1000}, None, NOW), "Guardado hace 2 h")

    def test_restore_preview_and_safe_commit_flow(self):
        # Local save newer than snapshot triggers overwrites_newer warning.
        os.utime(self.save_file, (NOW + 600, NOW + 600))
        prev = self.call(
            "action.invoke",
            action_id="ludusavi.restore.preview",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="backup-2026-01-01",
            now_s=NOW + 1000,
        )
        self.assertTrue(prev["ok"])
        self.assertTrue(prev["overwrites_newer"])
        self.assertEqual(prev["snapshot_timestamp"], "2026-01-01T00:00:00Z")
        preview = prev["preview"]
        self.assertEqual(set(preview.keys()), {"game_id", "snapshot_id", "token", "changes"})
        self.assertEqual(preview["game_id"], GAME["id"])
        self.assertEqual(preview["snapshot_id"], "backup-2026-01-01")
        self.assertTrue(len(preview["token"]) >= 32)
        self.assertIn("sobrescribe partida más reciente", preview["changes"][0])

        # Commit succeeds with exact matching snapshot_id + fresh token + unchanged local save.
        committed = self.call(
            "action.invoke",
            action_id="ludusavi.restore.confirm",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="backup-2026-01-01",
            token=preview["token"],
            now_s=NOW + 1020,
        )
        self.assertTrue(committed["ok"])
        self.assertEqual(committed["snapshot_id"], "backup-2026-01-01")

        # Single-use token: second commit with the same token MUST fail closed.
        reused = self.call(
            "action.invoke",
            action_id="ludusavi.restore.confirm",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="backup-2026-01-01",
            token=preview["token"],
            now_s=NOW + 1025,
        )
        self.assertFalse(reused["ok"])

    def test_restore_rejects_stale_token_wrong_snapshot_running_game_and_local_drift(self):
        prev = self.call(
            "job.run",
            kind="ludusavi.restore.preview",
            payload={"action_id": "ludusavi.restore.preview", "snapshot_id": "snap-A"},
            game_id=GAME["id"],
            game=GAME,
            now_s=NOW,
        )
        self.assertTrue(prev["ok"])
        token = prev["preview"]["token"]

        # 1. Rejects when game is running (never runs restore --force).
        running = self.call(
            "action.invoke",
            action_id="ludusavi.restore.confirm",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="snap-A",
            token=token,
            game_running=True,
            now_s=NOW + 10,
        )
        self.assertFalse(running["ok"])
        self.assertIn("en ejecución", running["error"])

        # 2. Rejects mismatched snapshot_id.
        wrong_snap = self.call(
            "action.invoke",
            action_id="ludusavi.restore.confirm",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="snap-B",
            token=token,
            now_s=NOW + 10,
        )
        self.assertFalse(wrong_snap["ok"])

        # 3. Rejects forged/wrong token.
        bad_tok = self.call(
            "action.invoke",
            action_id="ludusavi.restore.confirm",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="snap-A",
            token="forged-token",
            now_s=NOW + 10,
        )
        self.assertFalse(bad_tok["ok"])

        # 4. Rejects CLI option injection in snapshot_id.
        flag_inj = self.call(
            "action.invoke",
            action_id="ludusavi.restore.preview",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="--force",
            now_s=NOW + 10,
        )
        self.assertFalse(flag_inj["ok"])

        # 5. Local save changes after preview -> commit MUST abort before writing!
        self.save_file.write_bytes(b"player-just-saved-newer-progress!")
        os.utime(self.save_file, (NOW + 50, NOW + 50))
        drifted = self.call(
            "action.invoke",
            action_id="ludusavi.restore.confirm",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="snap-A",
            token=token,
            now_s=NOW + 60,
        )
        self.assertFalse(drifted["ok"])
        self.assertIn("cambiaron desde la vista previa", drifted["error"])
        # Confirm Ludusavi was NEVER invoked with `restore --api --force`.
        self.assertFalse(any("restore" in argv and "--force" in argv for argv in self.asked()))

    def test_restore_rejects_expired_preview(self):
        prev = self.call(
            "action.invoke",
            action_id="ludusavi.restore.preview",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="snap-expire",
            now_s=NOW,
        )
        self.assertTrue(prev["ok"])
        expired = self.call(
            "action.invoke",
            action_id="ludusavi.restore.confirm",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="snap-expire",
            token=prev["preview"]["token"],
            now_s=NOW + ludusavi.PREVIEW_TTL_SECONDS + 5,
        )
        self.assertFalse(expired["ok"])
        self.assertIn("caducó", expired["error"])
        self.assertFalse(any("restore" in argv and "--force" in argv for argv in self.asked()))


if __name__ == "__main__":
    unittest.main()
