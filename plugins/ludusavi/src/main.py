"""Full-access worker: backup and preview-bound safe restore of game saves via the user's Ludusavi."""

import hashlib
import hmac
import json
import os
import secrets
import stat
import subprocess
import threading
from datetime import datetime, timezone
from pathlib import Path

from protocol import RpcError, host_call, parse, require, serve

DOS_DEVICES = {"con", "prn", "aux", "nul", "conin$", "conout$"} | {
    prefix + digit for prefix in ("com", "lpt") for digit in "0123456789¹²³"
}
MAX_REPORT = 4 * 1024 * 1024
MAX_PREVIEW_CHANGES = 4096
PREVIEW_TTL_SECONDS = 120

BACKUP = "ludusavi.backup"
RESTORE_PREVIEW = "ludusavi.restore.preview"
RESTORE_CONFIRM = "ludusavi.restore.confirm"
SESSION_ENDED_EVENT = "game.session_ended"
FIND_SECONDS, BACKUP_SECONDS, RESTORE_SECONDS = 30, 120, 120  # A job has 180.


def check_cli_path(raw):
    """The program itself, after following the links with which some installers put it in its place."""
    require(isinstance(raw, str) and raw.isprintable() and not raw.startswith(("//", "\\\\", "/\\", "\\/")),
            "Invalid CLI path")
    path = Path(raw)
    if path.is_absolute():
        path = path.resolve()
    expected = "ludusavi.exe" if os.name == "nt" else "ludusavi"
    require(path.is_absolute() and path.name.lower() == expected and len(path.drive) <= 2, "Invalid CLI path")
    require(os.name == "nt" or "\\" not in raw)
    for part in path.parts[1:]:
        stem = part.split(".", 1)[0].rstrip(" ").lower()
        require(stem not in DOS_DEVICES and not part.endswith((".", " ")) and ":" not in part,
                "Unsafe path component")

    if os.name == "nt":
        import ctypes

        require(ctypes.windll.kernel32.GetDriveTypeW(path.anchor) in (2, 3), "Local drive required")
    for component in [*reversed(path.parents), path]:
        # Windows lstat can follow non-name-surrogate reparse points.
        if os.name == "nt":
            attrs = ctypes.windll.kernel32.GetFileAttributesW(str(component))
            require(attrs != -1 and not attrs & stat.FILE_ATTRIBUTE_REPARSE_POINT,
                    "Missing path or reparse point")
        try:
            info = component.lstat()
        except OSError:
            raise RpcError(-32602, "Invalid CLI path") from None
        require(not stat.S_ISLNK(info.st_mode), "Links forbidden")
        if component == path:
            require(stat.S_ISREG(info.st_mode), "Expected a regular file")
    return str(path)


class Said(Exception):
    """Ends the work with a sentence for him."""


def run_cli(argv, timeout):
    """What Ludusavi answered, or None when it gave no JSON, and whether it ended well: with an error also when it knows no such game."""
    flags = subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0
    try:
        child = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                 stderr=subprocess.DEVNULL, shell=False, creationflags=flags)
    except OSError:
        raise Said("no se ha podido abrir Ludusavi; mira en los ajustes si el programa es ese") from None
    # Bound the read itself, not just wait(). No shell, inherited stdin or console.
    timer = threading.Timer(timeout, child.kill)
    with child:
        timer.start()
        try:
            data = child.stdout.read(MAX_REPORT + 1)
            if len(data) > MAX_REPORT:
                child.kill()
            child.wait()
        finally:
            timer.cancel()
    well = child.returncode == 0
    if len(data) > MAX_REPORT:
        return None, well
    try:
        report = parse(data.decode("utf-8"))
    except (ValueError, RecursionError):
        return None, well
    return (report if isinstance(report, dict) and isinstance(report.get("games"), dict) else None), well


def saved_size(report, well, title):
    """Bytes and files of a copy that ended well. The registry has no size."""
    failed = Said("Ludusavi no ha podido guardar la copia entera; ábrelo para ver qué ha pasado")
    if not well or report is None or any((report.get("errors") or {}).values()):
        raise failed
    game = report["games"].get(title)
    if game is None:
        return 0, 0
    if not isinstance(game, dict) or game.get("decision") != "Processed" or game.get("failed") is not False:
        raise failed
    total = count = 0
    # It says of each thing whether it failed, and how big each file is.
    for kind in ("files", "registry"):
        for item in game.get(kind, {}).values():
            if not isinstance(item, dict) or item.get("failed") is not False:
                raise failed
            size = item.get("bytes") if kind == "files" else 0
            if type(size) is not int or size < 0:
                raise failed
            if not item.get("ignored"):
                total, count = total + size, count + 1
    return total, count


def store_number(game, plugin):
    for source in game.get("sources", []):
        if source.get("plugin_id") == plugin and str(source.get("store_game_id", "")).isdecimal():
            return str(source["store_game_id"])
    return None


def megabytes(size):
    return "menos de 0,1 MB" if size < 100_000 else f"{size / 1_000_000:.1f} MB".replace(".", ",")


def key_of(game):
    return f"backup:{game['id']}"


def status_key_of(game_id):
    return f"backup_status:{game_id}"


def session_key_of(session_id):
    return f"session:{session_id}"


def preview_key_of(game_id):
    return f"restore_preview:{game_id}"


def safe_snapshot_id(raw):
    if not isinstance(raw, str):
        raise Said("falta elegir qué copia quieres restaurar")
    snap = raw.strip()
    if not snap or len(snap) > 512 or snap.startswith("-") or not snap.isprintable():
        raise Said("el identificador de la copia no es válido")
    if any(ch in snap for ch in ("\x00", "\n", "\r")):
        raise Said("el identificador de la copia no es válido")
    return snap


def parse_timestamp_s(raw):
    if isinstance(raw, (int, float)) and not isinstance(raw, bool):
        return int(raw)
    if not isinstance(raw, str) or not raw.strip():
        return None
    text = raw.strip()
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    try:
        return int(datetime.fromisoformat(text).timestamp())
    except ValueError:
        return None


def format_relative_age(at_s, now_s):
    if not isinstance(at_s, int) or not isinstance(now_s, int):
        return None
    delta = now_s - at_s
    if delta < 0:
        return None
    if delta < 60:
        return "Guardado hace menos de 1 min"
    if delta < 3600:
        return f"Guardado hace {delta // 60} min"
    if delta < 86400:
        return f"Guardado hace {delta // 3600} h"
    return f"Guardado hace {delta // 86400} d"


def format_save_pill(kept, status_row, now_s):
    """Formats the Dossier save-status pill per P1.6 UX psychology."""
    if isinstance(status_row, dict):
        state = status_row.get("status")
        if state == "pending":
            return "Pendiente"
        if state == "failed":
            return "No se pudo respaldar"
    if isinstance(kept, dict) and isinstance(kept.get("at"), int):
        age = format_relative_age(kept["at"], now_s)
        if age:
            return age
        day = datetime.fromtimestamp(kept["at"], timezone.utc)
        return f"Guardado el {day.day}/{day.month}/{day.year}"
    return "Sin copia"


def probe_local_file(path_str):
    """Returns `(exists, size, mtime_ns)` for a local file without following symlinks."""
    try:
        info = os.lstat(path_str)
    except OSError:
        return (False, 0, 0)
    if stat.S_ISLNK(info.st_mode) or not stat.S_ISREG(info.st_mode):
        return (False, 0, 0)
    return (True, int(info.st_size), int(info.st_mtime_ns))


def extract_restore_plan(report, well, title, fallback_ts_s=None):
    """Extracts affected files, snapshot timestamp, overwrite risk, and live local fingerprint."""
    failed = Said("Ludusavi no ha podido inspeccionar esa copia; ábrelo para ver qué ha pasado")
    if not well or report is None or any((report.get("errors") or {}).values()):
        raise failed
    game = report["games"].get(title)
    if not isinstance(game, dict) or game.get("failed") is True:
        raise Said("no se ha encontrado una copia restaurable para este juego")
    if game.get("decision") not in ("Processed", None):
        raise Said("Ludusavi no puede restaurar esa copia en este momento")

    snap_ts_s = parse_timestamp_s(game.get("when")) or fallback_ts_s
    snap_ts_iso = (
        datetime.fromtimestamp(snap_ts_s, timezone.utc).isoformat().replace("+00:00", "Z")
        if isinstance(snap_ts_s, int) and snap_ts_s > 0 else ""
    )

    affected_files = []
    changes = []
    overwrites_newer = False
    fp_entries = []

    files_map = game.get("files") or {}
    if not isinstance(files_map, dict):
        raise failed
    for path_str in sorted(files_map.keys()):
        item = files_map[path_str]
        if not isinstance(item, dict) or item.get("failed") is True:
            raise failed
        if item.get("ignored"):
            continue
        size = item.get("bytes", 0)
        if type(size) is not int or size < 0:
            raise failed
        change = item.get("change") if isinstance(item.get("change"), str) else "Different"
        exists, local_size, local_mtime_ns = probe_local_file(path_str)
        local_mtime_s = local_mtime_ns // 1_000_000_000 if exists else 0
        local_newer = bool(exists and isinstance(snap_ts_s, int) and snap_ts_s > 0 and local_mtime_s > snap_ts_s)
        if local_newer:
            overwrites_newer = True
        affected_files.append({
            "path": path_str,
            "bytes": size,
            "change": change,
            "local_newer": local_newer,
        })
        if len(changes) < MAX_PREVIEW_CHANGES:
            tag = " (sobrescribe partida más reciente)" if local_newer else ""
            changes.append(f"{path_str}{tag}")
        fp_entries.append([path_str, change, size, exists, local_size, local_mtime_ns])

    reg_map = game.get("registry") or {}
    if not isinstance(reg_map, dict):
        raise failed
    for reg_key in sorted(reg_map.keys()):
        item = reg_map[reg_key]
        if not isinstance(item, dict) or item.get("failed") is True:
            raise failed
        if item.get("ignored"):
            continue
        change = item.get("change") if isinstance(item.get("change"), str) else "Different"
        if len(changes) < MAX_PREVIEW_CHANGES:
            changes.append(f"registry:{reg_key}")
        fp_entries.append([f"registry:{reg_key}", change, 0, False, 0, 0])

    if not changes:
        raise Said("esa copia no contiene archivos restaurables")

    fp_raw = json.dumps(fp_entries, separators=(",", ":"), sort_keys=True).encode("utf-8")
    local_fingerprint = hashlib.sha256(fp_raw).hexdigest()
    return {
        "changes": changes,
        "affected_files": affected_files,
        "snapshot_timestamp": snap_ts_iso,
        "snapshot_ts_s": snap_ts_s,
        "overwrites_newer": overwrites_newer,
        "local_fingerprint": local_fingerprint,
    }


def verify_restore_commit(report, well, title):
    failed = Said("Ludusavi no ha podido completar la restauración; revisa tus partidas")
    if not well or report is None or any((report.get("errors") or {}).values()):
        raise failed
    game = report["games"].get(title)
    if not isinstance(game, dict) or game.get("decision") != "Processed" or game.get("failed") is not False:
        raise failed
    restored_count = 0
    for kind in ("files", "registry"):
        for item in (game.get(kind) or {}).values():
            if not isinstance(item, dict) or item.get("failed") is not False:
                raise failed
            if not item.get("ignored"):
                restored_count += 1
    if restored_count == 0:
        raise failed
    return restored_count


def merge_job_params(p):
    """Unifies `action.invoke` and `job.run` parameter shapes without dropping top-level context."""
    merged = dict(p)
    nested = p.get("payload")
    if isinstance(nested, dict):
        for k, v in nested.items():
            merged.setdefault(k, v)
    return merged


def safe_kv_get(key):
    try:
        return host_call("kv.get", key=key).get("value")
    except RpcError:
        return None


def safe_kv_set(key, value, idempotency_key):
    try:
        host_call("kv.set", key=key, value=value, idempotency_key=idempotency_key)
        return True
    except RpcError:
        return False


class Ludusavi:
    def initialize(self, p):
        self.cli = p.get("settings", {}).get("cli_path")

    def require_cli(self):
        if not self.cli:
            raise Said("falta decir dónde está Ludusavi; se elige en los ajustes de este plugin")
        try:
            return [check_cli_path(self.cli), "--no-interactive", "--no-manifest-update"]
        except RpcError:
            raise Said("el programa elegido en los ajustes no es Ludusavi o ya no está ahí") from None

    def title(self, cli, game):
        """The game's name in Ludusavi's own list: by the number of its store, or by its title."""
        ids = []
        for flag, plugin in (("--steam-id", "steam-library"), ("--gog-id", "gog-library")):
            number = store_number(game, plugin)
            ids += [flag, number] if number else []
        report, _ = run_cli([*cli, "find", "--api", "--backup", "--normalized", *ids, "--", game["name"]], FIND_SECONDS)
        found = list(report["games"]) if report else []
        if len(found) != 1:
            raise Said(f"Ludusavi no conoce ningún juego que se llame {game['name']}")
        return found[0]

    def backup(self, p):
        game = p.get("game")
        event = p.get("event") or (SESSION_ENDED_EVENT if p.get("kind") == SESSION_ENDED_EVENT else "")
        is_post_session = event == SESSION_ENDED_EVENT
        session_id = p.get("session_id") if isinstance(p.get("session_id"), str) else ""
        now_s = p.get("now_s", 0)

        if not isinstance(game, dict) or not isinstance(game.get("name"), str) or not isinstance(game.get("id"), int):
            raise Said("hace falta un juego; ábrelo y pruébalo desde su menú")
        if not is_post_session and p.get("action_id") != BACKUP:
            raise Said("acción de Ludusavi no reconocida")

        if is_post_session:
            if not session_id or len(session_id) > 256:
                raise Said("falta el identificador de sesión para respaldar automáticamente")
            existing_session = safe_kv_get(session_key_of(session_id))
            if isinstance(existing_session, dict):
                return {"ok": True, "status": "skipped", "message": "Copia de esta sesión ya registrada"}

        try:
            cli = self.require_cli()
            title = self.title(cli, game)
            report, well = run_cli([*cli, "backup", "--api", "--force", "--no-cloud-sync", "--", title], BACKUP_SECONDS)
            size, count = saved_size(report, well, title)
            if not count:
                raise Said(f"Ludusavi no ha encontrado partidas guardadas de {game['name']}")
        except Said as said:
            if is_post_session:
                safe_kv_set(
                    status_key_of(game["id"]),
                    {"status": "failed", "at": now_s, "error": str(said), "session_id": session_id},
                    f"status:{game['id']}:{session_id}:failed",
                )
                safe_kv_set(
                    session_key_of(session_id),
                    {"game_id": game["id"], "at": now_s, "status": "failed"},
                    f"session:{session_id}:failed",
                )
            raise

        line = f"Copia de {game['name']} guardada, {megabytes(size)}"
        snapshot_id = f"backup-{now_s}"
        kept = {"bytes": size, "at": now_s, "files": count, "snapshot_id": snapshot_id}
        if session_id:
            kept["session_id"] = session_id
        try:
            host_call("kv.set", key=key_of(game), value=kept, idempotency_key=f"{key_of(game)}:{now_s}")
            if is_post_session:
                host_call(
                    "kv.set",
                    key=status_key_of(game["id"]),
                    value={"status": "ok", "at": now_s, "session_id": session_id},
                    idempotency_key=f"status:{game['id']}:{session_id}:ok",
                )
                host_call(
                    "kv.set",
                    key=session_key_of(session_id),
                    value={"game_id": game["id"], "at": now_s, "status": "ok"},
                    idempotency_key=f"session:{session_id}:ok",
                )
            host_call("jobs.progress", percent=100, status=line)
        except RpcError:
            pass  # The copy is made; that it cannot be written down must not make it a failure.
        return {"ok": True, "message": line, "snapshot_id": snapshot_id}

    def restore_preview(self, p):
        if p.get("game_running"):
            raise Said("cierra el juego antes de revisar o restaurar una copia")
        game = p.get("game")
        if not isinstance(game, dict) or not isinstance(game.get("name"), str) or not isinstance(game.get("id"), int):
            raise Said("hace falta un juego para revisar la copia")
        game_id = game["id"]
        if isinstance(p.get("game_id"), int) and p["game_id"] != game_id:
            raise Said("el juego indicado no coincide con la copia seleccionada")
        snapshot_id = safe_snapshot_id(p.get("snapshot_id"))
        now_s = p.get("now_s", 0)
        cli = self.require_cli()
        title = self.title(cli, game)

        argv = [*cli, "restore", "--preview", "--api"]
        if snapshot_id != "latest":
            argv += ["--backup", snapshot_id]
        argv += ["--", title]
        report, well = run_cli(argv, RESTORE_SECONDS)
        kept = safe_kv_get(key_of(game))
        fallback_ts = kept.get("at") if isinstance(kept, dict) else None
        plan = extract_restore_plan(report, well, title, fallback_ts_s=fallback_ts)

        nonce = secrets.token_hex(16)
        token_input = f"{nonce}:{game_id}:{snapshot_id}:{title}:{plan['local_fingerprint']}:{now_s}"
        token = hashlib.sha256(token_input.encode("utf-8")).hexdigest()
        preview = {
            "game_id": game_id,
            "snapshot_id": snapshot_id,
            "token": token,
            "changes": plan["changes"],
        }
        stored = {
            "game_id": game_id,
            "snapshot_id": snapshot_id,
            "title": title,
            "token": token,
            "local_fingerprint": plan["local_fingerprint"],
            "issued_at": now_s,
            "snapshot_timestamp": plan["snapshot_timestamp"],
            "overwrites_newer": plan["overwrites_newer"],
        }
        if not safe_kv_set(preview_key_of(game_id), stored, f"preview:{game_id}:{token[:16]}"):
            raise Said("no se pudo registrar la vista previa de restauración")

        if plan["overwrites_newer"]:
            msg = f"Vista previa lista ({len(plan['changes'])} cambios); sobrescribirá partidas más recientes"
        else:
            msg = f"Vista previa lista ({len(plan['changes'])} cambios)"
        return {
            "ok": True,
            "message": msg,
            "preview": preview,
            "snapshot_timestamp": plan["snapshot_timestamp"],
            "overwrites_newer": plan["overwrites_newer"],
            "affected_files": plan["affected_files"],
        }

    def restore_commit(self, p):
        if p.get("game_running"):
            raise Said("no se puede restaurar mientras el juego está en ejecución")
        game = p.get("game")
        if not isinstance(game, dict) or not isinstance(game.get("name"), str) or not isinstance(game.get("id"), int):
            raise Said("hace falta un juego para restaurar la copia")
        game_id = game["id"]
        if isinstance(p.get("game_id"), int) and p["game_id"] != game_id:
            raise Said("el juego indicado no coincide con la vista previa")
        snapshot_id = safe_snapshot_id(p.get("snapshot_id"))
        token = p.get("token")
        if not isinstance(token, str) or not token.strip() or len(token) > 512:
            raise Said("falta confirmar la vista previa antes de restaurar")
        now_s = p.get("now_s", 0)

        stored = safe_kv_get(preview_key_of(game_id))
        if not isinstance(stored, dict):
            raise Said("la vista previa de restauración ya no es válida; vuelve a revisarla")
        stored_token = stored.get("token")
        issued_at = stored.get("issued_at")
        if (stored.get("game_id") != game_id
                or stored.get("snapshot_id") != snapshot_id
                or not isinstance(stored_token, str)
                or not hmac.compare_digest(stored_token, token)):
            raise Said("la vista previa no coincide con esta copia; vuelve a revisarla")
        if (not isinstance(issued_at, int) or not isinstance(now_s, int)
                or now_s < issued_at or (now_s - issued_at) > PREVIEW_TTL_SECONDS):
            safe_kv_set(preview_key_of(game_id), None, f"preview-expire:{game_id}:{now_s}")
            raise Said("la vista previa caducó; vuelve a revisar la copia antes de restaurar")

        cli = self.require_cli()
        title = stored.get("title") or self.title(cli, game)

        # Re-verify live local saves against the previewed fingerprint before writing anything.
        preview_argv = [*cli, "restore", "--preview", "--api"]
        if snapshot_id != "latest":
            preview_argv += ["--backup", snapshot_id]
        preview_argv += ["--", title]
        kept = safe_kv_get(key_of(game))
        fallback_ts = kept.get("at") if isinstance(kept, dict) else None
        live_plan = extract_restore_plan(*run_cli(preview_argv, RESTORE_SECONDS), title, fallback_ts_s=fallback_ts)
        if live_plan["local_fingerprint"] != stored.get("local_fingerprint"):
            safe_kv_set(preview_key_of(game_id), None, f"preview-stale:{game_id}:{now_s}")
            raise Said("las partidas locales cambiaron desde la vista previa; vuelve a revisar antes de restaurar")

        # Consume the single-use preview token before committing the restore.
        safe_kv_set(preview_key_of(game_id), None, f"preview-use:{game_id}:{token[:16]}")

        commit_argv = [*cli, "restore", "--api", "--force"]
        if snapshot_id != "latest":
            commit_argv += ["--backup", snapshot_id]
        commit_argv += ["--", title]
        restored_count = verify_restore_commit(*run_cli(commit_argv, RESTORE_SECONDS), title)
        line = f"Copia de {game['name']} restaurada ({restored_count} elementos)"
        try:
            host_call("jobs.progress", percent=100, status=line)
        except RpcError:
            pass
        return {"ok": True, "message": line, "snapshot_id": snapshot_id, "restored_items": restored_count}

    def dispatch(self, p):
        action_id = p.get("action_id")
        if action_id in (RESTORE_PREVIEW, "restore_preview"):
            return self.restore_preview(p)
        if action_id in (RESTORE_CONFIRM, "restore_commit"):
            return self.restore_commit(p)
        if action_id == BACKUP or p.get("event") == SESSION_ENDED_EVENT or p.get("kind") == SESSION_ENDED_EVENT:
            return self.backup(p)
        raise Said("acción de Ludusavi no reconocida")

    def action_invoke(self, p):
        try:
            return self.dispatch(p)
        except Said as said:
            return {"ok": False, "error": str(said)}

    def job_run(self, p):
        try:
            return self.dispatch(merge_job_params(p))
        except Said as said:
            return {"ok": False, "error": str(said)}

    def ui_resolve(self, p):
        slot, game = p.get("slot"), p.get("game")
        now_s = p.get("now_s", 0)
        if slot == "settings.ludusavi":
            value = "Listo; respaldo automático al salir y restauración con vista previa" if self.cli else "Falta elegir el programa"
            return shown(slot, "metadata-rows", {"rows": [{"label": "Ludusavi", "value": value}]})
        if not isinstance(game, dict):
            return None
        if slot == "game.context_actions" and self.cli:
            actions = [{"id": BACKUP, "label": "Guardar copia de la partida"}]
            return shown(slot, "actions", {"actions": actions})
        if slot == "details.details":
            kept = safe_kv_get(key_of(game))
            status_row = safe_kv_get(status_key_of(game["id"])) if isinstance(game.get("id"), int) else None
            if isinstance(status_row, dict) and status_row.get("status") in ("pending", "failed"):
                return shown(slot, "metadata-rows", {
                    "rows": [{"label": "Copia de la partida", "value": format_save_pill(kept, status_row, now_s)}]
                })
            if isinstance(kept, dict) and isinstance(kept.get("at"), int):
                day = datetime.fromtimestamp(kept["at"], timezone.utc)
                if isinstance(now_s, int) and now_s > kept["at"] and (now_s - kept["at"]) >= 60:
                    pill = format_save_pill(kept, None, now_s)
                    value = f"{pill} · {megabytes(kept['bytes'])}"
                else:
                    value = f"{megabytes(kept['bytes'])}, del {day.day}/{day.month}/{day.year}"
                return shown(slot, "metadata-rows", {"rows": [{"label": "Copia de la partida", "value": value}]})
        return None


def shown(slot, component, payload):
    return {"slot": slot, "component": component, "payload": payload}


if __name__ == "__main__":
    worker = Ludusavi()
    serve({
        "initialize": worker.initialize,
        "action.invoke": worker.action_invoke,
        "job.run": worker.job_run,
        "ui.resolve": worker.ui_resolve,
    })
