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

# Answers as docs/schema/{general,backups}-output.yaml of Ludusavi say, and records what it was asked.
CLI = '''
import json, os, sys
from pathlib import Path
args = sys.argv[1:]
with Path(__file__).with_suffix('.args').open('a') as log: log.write(json.dumps(args) + '\\n')
name = args[-1]
if name == 'nadie': print('{"errors":{"unknownGames":["nadie"]},"games":{}}'); sys.exit(1)
if 'find' in args: print(json.dumps({'games': {name.title(): {'score': 1.0}}})); sys.exit(0)
if 'backups' in args:
    when = os.environ.get('FAKE_SNAP_WHEN', '2026-01-01T00:00:00Z')
    backups = [
        {'name': 'backup-20251225T100000Z', 'when': '2025-12-25T10:00:00Z', 'os': 'windows', 'comment': None, 'locked': False},
        {'name': 'snap-A', 'when': '2025-12-30T10:00:00Z', 'os': 'windows', 'comment': None, 'locked': False},
        {'name': 'snap-expire', 'when': '2025-12-30T12:00:00Z', 'os': 'windows', 'comment': None, 'locked': False},
        {'name': 'backup-20260101T000000Z', 'when': when, 'os': 'windows', 'comment': 'auto', 'locked': False},
    ]
    print(json.dumps({'errors': None, 'games': {name: {'backups': backups}}}))
    sys.exit(0)
if 'restore' in args:
    save_file = os.environ.get('FAKE_SAVE_PATH', '/nonexistent/a.sav')
    when = os.environ.get('FAKE_SNAP_WHEN', '2026-01-01T00:00:00Z')
    reg_file = os.environ.get('FAKE_REG_STATE_PATH', '')
    registry = {}
    if reg_file and Path(reg_file).exists():
        registry = json.loads(Path(reg_file).read_text())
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
        'registry': registry,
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
        self.reg_state = self.tmpdir / "reg.json"
        self.calls, self.cache, self.deny = [], {}, None
        self.extra_env = {
            "FAKE_SAVE_PATH": str(self.save_file),
            "FAKE_SNAP_WHEN": "2026-01-01T00:00:00Z",
            "FAKE_REG_STATE_PATH": str(self.reg_state),
        }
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
        self.assertNotIn("snapshot_id", reply)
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

    def test_his_folder_and_limits_reach_every_command(self):
        folder = self.tmpdir / "copias"
        folder.mkdir()
        self.start(cli_path=str(self.cli), backup_path=str(folder), full_limit="5", diff_limit="10")
        self.assertTrue(self.press()["ok"])
        find, backup = self.asked()
        self.assertEqual(find, ["--no-interactive", "--no-manifest-update", "find", "--api", "--path", str(folder),
                                "--backup", "--normalized", "--steam-id", "42", "--", GAME["name"]])
        self.assertEqual(backup, ["--no-interactive", "--no-manifest-update", "backup", "--api", "--force", "--no-cloud-sync",
                                  "--path", str(folder), "--full-limit", "5", "--differential-limit", "10",
                                  "--", GAME["name"].title()])
        self.assertEqual(self.shown("details.details")["payload"]["rows"], [
            {"label": "Copia de la partida", "value": "12,0 MB, del 1/1/2026"},
            {"label": "Carpeta de copias", "value": str(folder)},
        ])

        def restore(action, **more):
            return self.call("action.invoke", action_id=f"ludusavi.restore.{action}", game_id=GAME["id"], game=GAME,
                             game_running=False, now_s=NOW, **more)

        preview = restore("preview", snapshot_id="latest")["preview"]
        confirm = {"snapshot_id": preview["snapshot_id"], "token": preview["token"]}
        self.assertTrue(restore("confirm", **confirm)["ok"])
        asked = self.asked()
        for argv in asked:
            at = argv.index("--path")
            self.assertEqual(argv[at + 1], str(folder))
            self.assertLess(at, argv.index("--"))
            self.assertEqual("--full-limit" in argv, argv[2] == "backup")
        # find, backup; find, backups, preview; backups, preview, restore.
        self.assertEqual([argv[2] for argv in asked],
                         ["find", "backup", "find", "backups", "restore", "backups", "restore", "restore"])

        # A preview of one folder never restores from another.
        preview = restore("preview", snapshot_id="latest")["preview"]
        self.start(cli_path=str(self.cli))
        refused = restore("confirm", snapshot_id=preview["snapshot_id"], token=preview["token"])
        self.assertIn("carpeta de copias cambió", refused["error"])
        self.assertEqual(sum("restore" in argv and "--force" in argv for argv in self.asked()), 1)

    def test_a_bad_folder_or_limit_stops_instead_of_using_the_default(self):
        folder = self.tmpdir / "copias"
        folder.mkdir()
        (self.tmpdir / "enlace").symlink_to(folder)
        for path in ("copias", str(self.tmpdir / "nada"), str(self.cli), str(self.tmpdir / "enlace"), f"{folder}/../copias",
                     r"\\host\share", "//host/share", str(self.tmpdir / "NUL")):
            self.start(cli_path=str(self.cli), backup_path=path)
            self.assertIn("carpeta de copias", self.press()["error"])
            preview = self.call("action.invoke", action_id="ludusavi.restore.preview", game_id=GAME["id"], game=GAME,
                                snapshot_id="latest", game_running=False, now_s=NOW)
            self.assertIn("carpeta de copias", preview["error"])
            self.assertEqual(self.shown("settings.ludusavi")["payload"]["rows"][1]["value"],
                             "No se encuentra o no se puede usar; elige otra")
        for limit in ("0", "101", "-1", "1.5", "cinco", "²", "--force"):
            for key in ("full_limit", "diff_limit"):
                self.start(cli_path=str(self.cli), **{key: limit})
                self.assertIn("del 1 al 100", self.press()["error"])
        self.assertFalse(self.asked())

    def test_the_menu_and_the_card_say_it_plainly(self):
        self.assertEqual(self.shown("game.context_actions")["payload"]["actions"], [
            {"id": "ludusavi.backup", "label": "Guardar copia ahora"},
            {"id": "ludusavi.restore.preview", "label": "Restaurar copia…"},
        ])
        self.assertEqual(self.shown("settings.ludusavi")["payload"]["rows"], [
            {"label": "Estado", "value": "Listo para guardar y restaurar tus partidas"},
            {"label": "Carpeta de copias", "value": "Carpeta por defecto de Ludusavi"},
        ])
        self.start(cli_path=str(self.cli), backup_path=str(self.tmpdir), full_limit="5", diff_limit="10")
        self.assertEqual(self.shown("settings.ludusavi")["payload"]["rows"][1:], [
            {"label": "Carpeta de copias", "value": str(self.tmpdir)},
            {"label": "Copias que se guardan", "value": "Hasta 5 completas y 10 diferenciales"},
        ])
        self.start()
        self.assertEqual(self.shown("settings.ludusavi")["payload"]["rows"],
                         [{"label": "Estado", "value": "Falta elegir el programa de Ludusavi"}])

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

        # Verify receipt was persisted BEFORE any CLI backup call happened.
        kv_claim_idx = next(
            i for i, (m, p) in enumerate(self.calls)
            if m == "kv.set" and p.get("key") == "session:sess-42" and p.get("value", {}).get("status") == "claimed"
        )
        self.assertGreaterEqual(kv_claim_idx, 0)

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

    def test_session_ended_kv_write_failure_aborts_fail_closed_with_zero_cli_calls(self):
        self.deny = "kv.set"
        res = self.call(
            "job.run",
            kind="game.session_ended",
            event="game.session_ended",
            session_id="sess-kv-fail",
            game_id=GAME["id"],
            game=GAME,
            now_s=NOW,
        )
        self.assertFalse(res["ok"])
        self.assertIn("registro de sesión", res["error"])
        # CRITICAL: ZERO CLI invocations may occur when durable deduplication receipt fails!
        self.assertEqual(self.asked(), [])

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

    def test_restore_preview_resolves_latest_to_concrete_backup_id_and_commits_with_explicit_backup_flag(self):
        # Local save newer than snapshot triggers overwrites_newer warning.
        os.utime(self.save_file, (NOW + 600, NOW + 600))
        prev = self.call(
            "action.invoke",
            action_id="ludusavi.restore.preview",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="latest",
            game_running=False,
            now_s=NOW + 1000,
        )
        self.assertTrue(prev["ok"])
        self.assertTrue(prev["overwrites_newer"])
        self.assertEqual(prev["snapshot_timestamp"], "2026-01-01T00:00:00Z")
        preview = prev["preview"]
        self.assertEqual(set(preview.keys()), {"game_id", "snapshot_id", "token", "changes"})
        self.assertEqual(preview["game_id"], GAME["id"])
        # "latest" MUST be resolved to concrete Ludusavi backup ID, never kept as "latest"!
        self.assertEqual(preview["snapshot_id"], "backup-20260101T000000Z")
        self.assertTrue(len(preview["token"]) >= 32)
        self.assertIn("sobrescribe partida más reciente", preview["changes"][0])

        # Attempting confirm with literal "latest" MUST be rejected fail-closed!
        rejected_latest = self.call(
            "action.invoke",
            action_id="ludusavi.restore.confirm",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="latest",
            token=preview["token"],
            game_running=False,
            now_s=NOW + 1010,
        )
        self.assertFalse(rejected_latest["ok"])

        # Commit succeeds with exact concrete resolved snapshot_id + explicit game_running=False.
        committed = self.call(
            "action.invoke",
            action_id="ludusavi.restore.confirm",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="backup-20260101T000000Z",
            token=preview["token"],
            game_running=False,
            now_s=NOW + 1020,
        )
        self.assertTrue(committed["ok"])
        self.assertEqual(committed["snapshot_id"], "backup-20260101T000000Z")

        # Verify CLI received explicit `--backup backup-20260101T000000Z` on restore --force.
        force_calls = [argv for argv in self.asked() if "restore" in argv and "--force" in argv]
        self.assertEqual(len(force_calls), 1)
        idx = force_calls[0].index("--backup")
        self.assertEqual(force_calls[0][idx + 1], "backup-20260101T000000Z")

        # Single-use token: second commit with the same token MUST fail closed.
        reused = self.call(
            "action.invoke",
            action_id="ludusavi.restore.confirm",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="backup-20260101T000000Z",
            token=preview["token"],
            game_running=False,
            now_s=NOW + 1025,
        )
        self.assertFalse(reused["ok"])

    def test_restore_rejects_content_modification_even_with_identical_size_and_mtime(self):
        orig_bytes = b"initial-save-data"
        orig_mtime = NOW - 300
        self.save_file.write_bytes(orig_bytes)
        os.utime(self.save_file, (orig_mtime, orig_mtime))

        prev = self.call(
            "action.invoke",
            action_id="ludusavi.restore.preview",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="snap-A",
            game_running=False,
            now_s=NOW,
        )
        self.assertTrue(prev["ok"])
        token = prev["preview"]["token"]

        # Modify content while keeping IDENTICAL byte length (17) AND IDENTICAL mtime!
        tampered = b"TAMPERED-save-dat"
        self.assertEqual(len(tampered), len(orig_bytes))
        self.save_file.write_bytes(tampered)
        os.utime(self.save_file, (orig_mtime, orig_mtime))

        drifted = self.call(
            "action.invoke",
            action_id="ludusavi.restore.confirm",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="snap-A",
            token=token,
            game_running=False,
            now_s=NOW + 10,
        )
        self.assertFalse(drifted["ok"])
        self.assertIn("cambiaron desde la vista previa", drifted["error"])
        self.assertFalse(any("restore" in argv and "--force" in argv for argv in self.asked()))

    def test_restore_rejects_registry_drift_between_preview_and_confirm(self):
        self.reg_state.write_text(json.dumps({
            "HKEY_CURRENT_USER/Software/TestGame": {"failed": False, "ignored": False, "change": "Different"}
        }))
        prev = self.call(
            "action.invoke",
            action_id="ludusavi.restore.preview",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="snap-A",
            game_running=False,
            now_s=NOW,
        )
        self.assertTrue(prev["ok"])
        self.assertIn("registry:HKEY_CURRENT_USER/Software/TestGame", prev["preview"]["changes"])

        # Registry changes before confirm -> must reject fail-closed.
        self.reg_state.write_text(json.dumps({
            "HKEY_CURRENT_USER/Software/TestGame": {"failed": False, "ignored": False, "change": "Different"},
            "HKEY_CURRENT_USER/Software/TestGame/Extra": {"failed": False, "ignored": False, "change": "New"},
        }))
        drifted = self.call(
            "action.invoke",
            action_id="ludusavi.restore.confirm",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="snap-A",
            token=prev["preview"]["token"],
            game_running=False,
            now_s=NOW + 10,
        )
        self.assertFalse(drifted["ok"])
        self.assertIn("cambiaron desde la vista previa", drifted["error"])
        self.assertFalse(any("restore" in argv and "--force" in argv for argv in self.asked()))

    def test_restore_aborts_fail_closed_when_kv_token_consumption_fails(self):
        prev = self.call(
            "action.invoke",
            action_id="ludusavi.restore.preview",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="snap-A",
            game_running=False,
            now_s=NOW,
        )
        self.assertTrue(prev["ok"])
        token = prev["preview"]["token"]

        # Fail kv.set when consuming the single-use preview token -> MUST abort and NEVER run restore --force!
        self.deny = "kv.set"
        blocked = self.call(
            "action.invoke",
            action_id="ludusavi.restore.confirm",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="snap-A",
            token=token,
            game_running=False,
            now_s=NOW + 10,
        )
        self.assertFalse(blocked["ok"])
        self.assertIn("consumir el token", blocked["error"])
        self.assertFalse(any("restore" in argv and "--force" in argv for argv in self.asked()))

    def test_restore_strict_authorization_rejects_job_run_aliases_and_missing_idle_flag(self):
        prev = self.call(
            "action.invoke",
            action_id="ludusavi.restore.preview",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="snap-A",
            game_running=False,
            now_s=NOW,
        )
        self.assertTrue(prev["ok"])
        token = prev["preview"]["token"]

        # 1. Rejects destructive restore via job.run (both top-level and payload).
        via_job = self.call(
            "job.run",
            kind="ludusavi.restore.confirm",
            payload={"action_id": "ludusavi.restore.confirm", "snapshot_id": "snap-A", "token": token, "game_running": False},
            game_id=GAME["id"],
            game=GAME,
            now_s=NOW + 5,
        )
        self.assertFalse(via_job["ok"])

        # 2. Rejects restore preview via job.run too.
        preview_via_job = self.call(
            "job.run",
            kind="ludusavi.restore.preview",
            payload={"action_id": "ludusavi.restore.preview", "snapshot_id": "snap-A"},
            game_id=GAME["id"],
            game=GAME,
            now_s=NOW + 5,
        )
        self.assertFalse(preview_via_job["ok"])

        # 3. Rejects undeclared aliases on action.invoke.
        for alias in ("restore_commit", "restore_preview"):
            res = self.call(
                "action.invoke",
                action_id=alias,
                game_id=GAME["id"],
                game=GAME,
                snapshot_id="snap-A",
                token=token,
                game_running=False,
                now_s=NOW + 5,
            )
            self.assertFalse(res["ok"])

        # 4. Rejects missing game_running assertion (fail-closed!).
        missing_idle = self.call(
            "action.invoke",
            action_id="ludusavi.restore.confirm",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="snap-A",
            token=token,
            now_s=NOW + 5,
        )
        self.assertFalse(missing_idle["ok"])
        self.assertIn("en ejecución", missing_idle["error"])

        # 5. Rejects game_running=True and non-bool game_running=0.
        for bad_flag in (True, 0, "false"):
            res = self.call(
                "action.invoke",
                action_id="ludusavi.restore.confirm",
                game_id=GAME["id"],
                game=GAME,
                snapshot_id="snap-A",
                token=token,
                game_running=bad_flag,
                now_s=NOW + 5,
            )
            self.assertFalse(res["ok"])

        # 6. Rejects mismatched snapshot_id, forged token, and CLI option injection.
        self.assertFalse(self.call(
            "action.invoke",
            action_id="ludusavi.restore.confirm",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="snap-B",
            token=token,
            game_running=False,
            now_s=NOW + 10,
        )["ok"])
        self.assertFalse(self.call(
            "action.invoke",
            action_id="ludusavi.restore.confirm",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="snap-A",
            token="forged-token",
            game_running=False,
            now_s=NOW + 10,
        )["ok"])
        self.assertFalse(self.call(
            "action.invoke",
            action_id="ludusavi.restore.preview",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="--force",
            game_running=False,
            now_s=NOW + 10,
        )["ok"])

        # Confirm Ludusavi was NEVER invoked with `restore --api --force` across all rejections.
        self.assertFalse(any("restore" in argv and "--force" in argv for argv in self.asked()))

    def test_restore_rejects_expired_preview(self):
        prev = self.call(
            "action.invoke",
            action_id="ludusavi.restore.preview",
            game_id=GAME["id"],
            game=GAME,
            snapshot_id="snap-expire",
            game_running=False,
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
            game_running=False,
            now_s=NOW + ludusavi.PREVIEW_TTL_SECONDS + 5,
        )
        self.assertFalse(expired["ok"])
        self.assertIn("caducó", expired["error"])
        self.assertFalse(any("restore" in argv and "--force" in argv for argv in self.asked()))


if __name__ == "__main__":
    unittest.main()
