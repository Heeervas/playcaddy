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
MAX_HASH_FILE_BYTES = 16 * 1024 * 1024
MAX_HASH_TOTAL_BYTES = 64 * 1024 * 1024
HASH_CHUNK_BYTES = 65536

BACKUP = "ludusavi.backup"
RESTORE_PREVIEW = "ludusavi.restore.preview"
RESTORE_CONFIRM = "ludusavi.restore.confirm"
SESSION_ENDED_EVENT = "game.session_ended"
FIND_SECONDS, BACKUP_SECONDS, RESTORE_SECONDS = 30, 120, 120  # A job has 180.
NETWORK_PREFIXES = ("//", "\\\\", "/\\", "\\/")
MAX_KEPT_COPIES = 100


def check_cli_path(raw):
    """The program itself, after following the links with which some installers put it in its place."""
    require(isinstance(raw, str) and raw.isprintable() and not raw.startswith(NETWORK_PREFIXES), "Invalid CLI path")
    path = Path(raw)
    if path.is_absolute():
        path = path.resolve()
    expected = "ludusavi.exe" if os.name == "nt" else "ludusavi"
    require(path.is_absolute() and path.name.lower() == expected and len(path.drive) <= 2, "Invalid CLI path")
    require(os.name == "nt" or "\\" not in raw)
    return check_local_path(path, stat.S_ISREG)


def check_local_path(path, is_kind):
    """A path on a disk of this PC, without links in it, that ends in what it has to be."""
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
            raise RpcError(-32602, "Missing path") from None
        require(not stat.S_ISLNK(info.st_mode), "Links forbidden")
        if component == path:
            require(is_kind(info.st_mode), "Unexpected kind of file")
    return str(path)


def check_backup_path(raw):
    """The folder exactly as he wrote it: one that leads somewhere else through a link or ".." is refused."""
    require(isinstance(raw, str) and raw.isprintable(), "Invalid backup folder")
    text = raw.strip().strip('"')
    require(not text.startswith(NETWORK_PREFIXES) and (os.name == "nt" or "\\" not in text), "Invalid backup folder")
    path = Path(text)
    require(path.is_absolute() and len(path.drive) <= 2 and ".." not in path.parts, "Invalid backup folder")
    return check_local_path(path, stat.S_ISDIR)


def check_limit(raw):
    text = raw.strip() if isinstance(raw, str) else ""
    require(text.isascii() and text.isdecimal() and len(text) <= 3 and 1 <= int(text) <= MAX_KEPT_COPIES, "Invalid limit")
    return str(int(text))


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


def resolve_concrete_backup(cli, folder, title, requested_id):
    """Queries Ludusavi's `backups --api` schema and resolves a concrete backup ID, timestamp, and metadata digest.
    Never keeps `"latest"` unresolved and never fabricates backup IDs from `now_s`."""
    failed = Said("Ludusavi no ha podido listar las copias disponibles para este juego")
    report, well = run_cli([*cli, "backups", "--api", *folder, "--", title], FIND_SECONDS)
    if not well or report is None or any((report.get("errors") or {}).values()):
        raise failed
    game_entry = report["games"].get(title)
    if not isinstance(game_entry, dict):
        raise Said("no se ha encontrado ninguna copia restaurable para este juego")
    raw_backups = game_entry.get("backups")
    if not isinstance(raw_backups, list) or not raw_backups:
        raise Said("no se ha encontrado ninguna copia restaurable para este juego")

    parsed = []
    for idx, entry in enumerate(raw_backups):
        if not isinstance(entry, dict):
            continue
        raw_name = entry.get("name")
        if not isinstance(raw_name, str):
            continue
        try:
            name = safe_snapshot_id(raw_name)
        except Said:
            continue
        if name == "latest":
            continue
        when_raw = entry.get("when")
        when_s = parse_timestamp_s(when_raw)
        if not isinstance(when_s, int) or when_s <= 0:
            continue
        when_iso = datetime.fromtimestamp(when_s, timezone.utc).isoformat().replace("+00:00", "Z")
        parsed.append({
            "index": idx,
            "name": name,
            "when_raw": str(when_raw),
            "when_s": when_s,
            "when_iso": when_iso,
            "os": entry.get("os") if isinstance(entry.get("os"), str) else None,
            "comment": entry.get("comment") if isinstance(entry.get("comment"), str) else None,
            "locked": entry.get("locked") if isinstance(entry.get("locked"), bool) else False,
        })

    if not parsed:
        raise Said("no se ha encontrado ninguna copia restaurable válida para este juego")

    if requested_id == "latest":
        chosen = max(parsed, key=lambda b: (b["when_s"], b["index"]))
    else:
        matches = [b for b in parsed if b["name"] == requested_id]
        if not matches:
            raise Said("no se ha encontrado esa copia en Ludusavi")
        chosen = matches[-1]

    canonical_meta = {
        "name": chosen["name"],
        "when": chosen["when_raw"],
        "os": chosen["os"],
        "comment": chosen["comment"],
        "locked": chosen["locked"],
    }
    backup_digest = hashlib.sha256(
        json.dumps(canonical_meta, separators=(",", ":"), sort_keys=True).encode("utf-8")
    ).hexdigest()
    return {
        "id": chosen["name"],
        "when_s": chosen["when_s"],
        "when_iso": chosen["when_iso"],
        "digest": backup_digest,
    }


def fingerprint_local_file(path_str, remaining_budget):
    """Returns `(state, size, mtime_ns, content_sha256, bytes_read)` for a live local save file.
    Hashes exact file contents with strict per-file and total byte caps, without following symlinks."""
    try:
        info = os.lstat(path_str)
    except FileNotFoundError:
        return ("missing", 0, 0, "", 0)
    except OSError:
        raise Said("no se pudo inspeccionar una partida local antes de restaurar") from None

    if stat.S_ISLNK(info.st_mode) or not stat.S_ISREG(info.st_mode):
        raise Said("una ruta de partida local no es un archivo regular verificable")
    if info.st_size > MAX_HASH_FILE_BYTES or info.st_size > remaining_budget:
        raise Said("una partida local supera el tamaño máximo verificable para restaurar con seguridad")

    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_BINARY", 0)
    try:
        fd = os.open(path_str, flags)
    except FileNotFoundError:
        return ("missing", 0, 0, "", 0)
    except OSError:
        raise Said("no se pudo abrir una partida local para verificar su contenido") from None

    try:
        finfo = os.fstat(fd)
        if not stat.S_ISREG(finfo.st_mode):
            raise Said("una ruta de partida local cambió a un archivo no verificable")
        if finfo.st_size > MAX_HASH_FILE_BYTES or finfo.st_size > remaining_budget:
            raise Said("una partida local supera el tamaño máximo verificable para restaurar con seguridad")
        hasher = hashlib.sha256()
        read_total = 0
        limit = min(MAX_HASH_FILE_BYTES, remaining_budget)
        while True:
            chunk = os.read(fd, HASH_CHUNK_BYTES)
            if not chunk:
                break
            read_total += len(chunk)
            if read_total > limit:
                raise Said("una partida local creció por encima del límite verificable durante la inspección")
            hasher.update(chunk)
        return ("file", int(finfo.st_size), int(finfo.st_mtime_ns), hasher.hexdigest(), read_total)
    finally:
        os.close(fd)


def extract_restore_plan(report, well, title, snapshot_ts_s):
    """Extracts affected files, snapshot timestamp, overwrite risk, and live SHA-256 content fingerprint."""
    failed = Said("Ludusavi no ha podido inspeccionar esa copia; ábrelo para ver qué ha pasado")
    if not well or report is None or any((report.get("errors") or {}).values()):
        raise failed
    game = report["games"].get(title)
    if not isinstance(game, dict) or game.get("failed") is True:
        raise Said("no se ha encontrado una copia restaurable para este juego")
    if game.get("decision") not in ("Processed", None):
        raise Said("Ludusavi no puede restaurar esa copia en este momento")

    snap_ts_s = snapshot_ts_s if isinstance(snapshot_ts_s, int) and snapshot_ts_s > 0 else parse_timestamp_s(game.get("when"))
    snap_ts_iso = (
        datetime.fromtimestamp(snap_ts_s, timezone.utc).isoformat().replace("+00:00", "Z")
        if isinstance(snap_ts_s, int) and snap_ts_s > 0 else ""
    )

    affected_files = []
    changes = []
    overwrites_newer = False
    file_fingerprints = []
    remaining_budget = MAX_HASH_TOTAL_BYTES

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
        state, local_size, local_mtime_ns, content_sha256, bytes_read = fingerprint_local_file(path_str, remaining_budget)
        remaining_budget -= bytes_read
        exists = state == "file"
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
        file_fingerprints.append([path_str, change, size, state, local_size, local_mtime_ns, content_sha256])

    reg_map = game.get("registry") or {}
    if not isinstance(reg_map, dict):
        raise failed
    registry_fingerprints = []
    for reg_key in sorted(reg_map.keys()):
        item = reg_map[reg_key]
        if not isinstance(item, dict) or item.get("failed") is True:
            raise failed
        if item.get("ignored"):
            continue
        change = item.get("change") if isinstance(item.get("change"), str) else "Different"
        sub_values = []
        raw_values = item.get("values")
        if isinstance(raw_values, dict):
            for val_name in sorted(raw_values.keys()):
                val_entry = raw_values[val_name]
                val_change = val_entry.get("change") if isinstance(val_entry, dict) and isinstance(val_entry.get("change"), str) else ""
                sub_values.append([val_name, val_change])
        if len(changes) < MAX_PREVIEW_CHANGES:
            changes.append(f"registry:{reg_key}")
        registry_fingerprints.append([reg_key, change, sub_values])

    if not changes:
        raise Said("esa copia no contiene archivos restaurables")

    fp_payload = {
        "files": file_fingerprints,
        "registry_change_count": len(registry_fingerprints),
        "registry": registry_fingerprints,
    }
    fp_raw = json.dumps(fp_payload, separators=(",", ":"), sort_keys=True).encode("utf-8")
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
    """Unifies `job.run` parameter shapes without dropping top-level context."""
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
        settings = p.get("settings", {})
        self.cli = settings.get("cli_path")
        self.backup_path = settings.get("backup_path") or ""
        self.full_limit = settings.get("full_limit") or ""
        self.diff_limit = settings.get("diff_limit") or ""

    def require_cli(self):
        if not self.cli:
            raise Said("falta decir dónde está Ludusavi; se elige en los ajustes de este plugin")
        try:
            return [check_cli_path(self.cli), "--no-interactive", "--no-manifest-update"]
        except RpcError:
            raise Said("el programa elegido en los ajustes no es Ludusavi o ya no está ahí") from None

    def folder_args(self):
        """His folder for copies, or nothing so that Ludusavi uses its own. A bad one is never replaced by the default."""
        if not self.backup_path:
            return []
        try:
            return ["--path", check_backup_path(self.backup_path)]
        except RpcError:
            raise Said("la carpeta de copias elegida no existe o no se puede usar; cámbiala en los ajustes de este plugin") from None

    def limit_args(self):
        args = []
        for flag, limit in (("--full-limit", self.full_limit), ("--differential-limit", self.diff_limit)):
            if not limit:
                continue
            try:
                args += [flag, check_limit(limit)]
            except RpcError:
                raise Said(f"el límite de copias tiene que ser un número del 1 al {MAX_KEPT_COPIES}; "
                           "cámbialo en los ajustes de este plugin") from None
        return args

    def title(self, cli, folder, game):
        """The game's name in Ludusavi's own list: by the number of its store, or by its title."""
        ids = []
        for flag, plugin in (("--steam-id", "steam-library"), ("--gog-id", "gog-library")):
            number = store_number(game, plugin)
            ids += [flag, number] if number else []
        report, _ = run_cli([*cli, "find", "--api", *folder, "--backup", "--normalized", *ids, "--", game["name"]],
                            FIND_SECONDS)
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
            # Fail-closed deduplication: check, persist, and verify durable KV receipt BEFORE invoking CLI.
            try:
                existing_session = host_call("kv.get", key=session_key_of(session_id)).get("value")
            except RpcError:
                raise Said("no se pudo comprobar el registro de esta sesión antes de respaldar") from None
            if isinstance(existing_session, dict):
                return {"ok": True, "status": "skipped", "message": "Copia de esta sesión ya registrada"}

            claim_record = {"game_id": game["id"], "at": now_s, "status": "claimed"}
            try:
                host_call(
                    "kv.set",
                    key=session_key_of(session_id),
                    value=claim_record,
                    idempotency_key=f"session:{session_id}:claim",
                )
                verified = host_call("kv.get", key=session_key_of(session_id)).get("value")
            except RpcError:
                raise Said("no se pudo guardar el registro de sesión antes de ejecutar Ludusavi") from None
            if (not isinstance(verified, dict)
                    or verified.get("game_id") != game["id"]
                    or verified.get("status") != "claimed"):
                raise Said("no se pudo verificar el registro de sesión antes de ejecutar Ludusavi")

            safe_kv_set(
                status_key_of(game["id"]),
                {"status": "pending", "at": now_s, "session_id": session_id},
                f"status:{game['id']}:{session_id}:pending",
            )

        try:
            cli = self.require_cli()
            folder, limits = self.folder_args(), self.limit_args()
            title = self.title(cli, folder, game)
            report, well = run_cli([*cli, "backup", "--api", "--force", "--no-cloud-sync", *folder, *limits, "--", title],
                                   BACKUP_SECONDS)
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
        kept = {"bytes": size, "at": now_s, "files": count}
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
        return {"ok": True, "message": line}

    def restore_preview(self, p):
        if p.get("game_running") is True:
            raise Said("cierra el juego antes de revisar o restaurar una copia")
        game = p.get("game")
        if not isinstance(game, dict) or not isinstance(game.get("name"), str) or not isinstance(game.get("id"), int):
            raise Said("hace falta un juego para revisar la copia")
        game_id = game["id"]
        if isinstance(p.get("game_id"), int) and p["game_id"] != game_id:
            raise Said("el juego indicado no coincide con la copia seleccionada")
        requested_snapshot_id = safe_snapshot_id(p.get("snapshot_id"))
        now_s = p.get("now_s", 0)
        if type(now_s) is not int:
            raise Said("marca de tiempo no válida para la vista previa")

        cli = self.require_cli()
        folder = self.folder_args()
        title = self.title(cli, folder, game)
        resolved = resolve_concrete_backup(cli, folder, title, requested_snapshot_id)
        resolved_id = resolved["id"]

        argv = [*cli, "restore", "--preview", "--api", *folder, "--backup", resolved_id, "--", title]
        report, well = run_cli(argv, RESTORE_SECONDS)
        plan = extract_restore_plan(report, well, title, snapshot_ts_s=resolved["when_s"])

        nonce = secrets.token_hex(16)
        token_input = f"{nonce}:{game_id}:{resolved_id}:{resolved['digest']}:{title}:{plan['local_fingerprint']}:{now_s}"
        token = hashlib.sha256(token_input.encode("utf-8")).hexdigest()
        preview = {
            "game_id": game_id,
            "snapshot_id": resolved_id,
            "token": token,
            "changes": plan["changes"],
        }
        stored = {
            "game_id": game_id,
            "snapshot_id": resolved_id,
            "backup_digest": resolved["digest"],
            "backup_path": self.backup_path,
            "title": title,
            "token": token,
            "local_fingerprint": plan["local_fingerprint"],
            "issued_at": now_s,
            "snapshot_timestamp": resolved["when_iso"],
            "overwrites_newer": plan["overwrites_newer"],
        }
        try:
            host_call("kv.set", key=preview_key_of(game_id), value=stored,
                      idempotency_key=f"preview:{game_id}:{token[:16]}")
        except RpcError:
            raise Said("no se pudo registrar la vista previa de restauración") from None

        if plan["overwrites_newer"]:
            msg = f"Vista previa lista ({len(plan['changes'])} cambios); sobrescribirá partidas más recientes"
        else:
            msg = f"Vista previa lista ({len(plan['changes'])} cambios)"
        return {
            "ok": True,
            "message": msg,
            "preview": preview,
            "snapshot_timestamp": resolved["when_iso"],
            "overwrites_newer": plan["overwrites_newer"],
            "affected_files": plan["affected_files"],
        }

    def restore_commit(self, p):
        # Fail closed unless host explicitly asserts `game_running: false`.
        game_running = p.get("game_running")
        if game_running is True:
            raise Said("no se puede restaurar mientras el juego está en ejecución")
        if game_running is not False:
            raise Said("falta confirmación del host de que el juego no está en ejecución")

        game = p.get("game")
        if not isinstance(game, dict) or not isinstance(game.get("name"), str) or not isinstance(game.get("id"), int):
            raise Said("hace falta un juego para restaurar la copia")
        game_id = game["id"]
        if isinstance(p.get("game_id"), int) and p["game_id"] != game_id:
            raise Said("el juego indicado no coincide con la vista previa")
        snapshot_id = safe_snapshot_id(p.get("snapshot_id"))
        if snapshot_id == "latest":
            raise Said("no se puede restaurar 'latest' sin resolver primero el identificador concreto de la copia")
        token = p.get("token")
        if not isinstance(token, str) or not token.strip() or len(token) > 512:
            raise Said("falta confirmar la vista previa antes de restaurar")
        now_s = p.get("now_s")
        if type(now_s) is not int:
            raise Said("marca de tiempo no válida para confirmar la restauración")

        try:
            stored = host_call("kv.get", key=preview_key_of(game_id)).get("value")
        except RpcError:
            raise Said("no se pudo verificar la vista previa de restauración") from None
        if not isinstance(stored, dict):
            raise Said("la vista previa de restauración ya no es válida; vuelve a revisarla")
        stored_token = stored.get("token")
        stored_digest = stored.get("backup_digest")
        issued_at = stored.get("issued_at")
        if (stored.get("game_id") != game_id
                or stored.get("snapshot_id") != snapshot_id
                or not isinstance(stored_digest, str)
                or not stored_digest
                or not isinstance(stored_token, str)
                or not hmac.compare_digest(stored_token, token)):
            raise Said("la vista previa no coincide con esta copia; vuelve a revisarla")
        if (type(issued_at) is not int
                or now_s < issued_at or (now_s - issued_at) > PREVIEW_TTL_SECONDS):
            safe_kv_set(preview_key_of(game_id), None, f"preview-expire:{game_id}:{now_s}")
            raise Said("la vista previa caducó; vuelve a revisar la copia antes de restaurar")

        # The same name in another folder is another copy.
        if stored.get("backup_path", "") != self.backup_path:
            safe_kv_set(preview_key_of(game_id), None, f"preview-folder:{game_id}:{now_s}")
            raise Said("la carpeta de copias cambió desde la vista previa; vuelve a revisar antes de restaurar")

        cli = self.require_cli()
        folder = self.folder_args()
        title = stored.get("title") or self.title(cli, folder, game)

        # Re-verify concrete backup existence and metadata digest immediately before restoring.
        live_backup = resolve_concrete_backup(cli, folder, title, snapshot_id)
        if live_backup["id"] != snapshot_id or not hmac.compare_digest(live_backup["digest"], stored_digest):
            safe_kv_set(preview_key_of(game_id), None, f"preview-backup-drift:{game_id}:{now_s}")
            raise Said("la copia en Ludusavi cambió desde la vista previa; vuelve a revisar antes de restaurar")

        # Re-verify live local save content SHA-256 fingerprint immediately before restoring.
        preview_argv = [*cli, "restore", "--preview", "--api", *folder, "--backup", snapshot_id, "--", title]
        live_plan = extract_restore_plan(*run_cli(preview_argv, RESTORE_SECONDS), title, snapshot_ts_s=live_backup["when_s"])
        if live_plan["local_fingerprint"] != stored.get("local_fingerprint"):
            safe_kv_set(preview_key_of(game_id), None, f"preview-stale:{game_id}:{now_s}")
            raise Said("las partidas locales cambiaron desde la vista previa; vuelve a revisar antes de restaurar")

        # Fail-closed single-use consumption BEFORE running the destructive restore CLI.
        try:
            host_call(
                "kv.set",
                key=preview_key_of(game_id),
                value=None,
                idempotency_key=f"preview-use:{game_id}:{token[:16]}",
            )
            remaining = host_call("kv.get", key=preview_key_of(game_id)).get("value")
        except RpcError:
            raise Said("no se pudo consumir el token de vista previa; restauración cancelada") from None
        if remaining is not None:
            raise Said("el token de vista previa no se pudo invalidar; restauración cancelada")

        commit_argv = [*cli, "restore", "--api", "--force", *folder, "--backup", snapshot_id, "--", title]
        restored_count = verify_restore_commit(*run_cli(commit_argv, RESTORE_SECONDS), title)
        line = f"Copia de {game['name']} restaurada ({restored_count} elementos)"
        try:
            host_call("jobs.progress", percent=100, status=line)
        except RpcError:
            pass
        return {"ok": True, "message": line, "snapshot_id": snapshot_id, "restored_items": restored_count}

    def action_invoke(self, p):
        try:
            action_id = p.get("action_id")
            if action_id == RESTORE_PREVIEW:
                return self.restore_preview(p)
            if action_id == RESTORE_CONFIRM:
                return self.restore_commit(p)
            if action_id == BACKUP:
                return self.backup(p)
            raise Said("acción de Ludusavi no reconocida")
        except Said as said:
            return {"ok": False, "error": str(said)}

    def job_run(self, p):
        try:
            merged = merge_job_params(p)
            # Destructive restore confirmation and restore preview are strictly forbidden over job.run.
            if merged.get("event") == SESSION_ENDED_EVENT or merged.get("kind") == SESSION_ENDED_EVENT:
                return self.backup(merged)
            raise Said("acción de Ludusavi no permitida por job.run")
        except Said as said:
            return {"ok": False, "error": str(said)}

    def settings_rows(self):
        if not self.cli:
            return [{"label": "Estado", "value": "Falta elegir el programa de Ludusavi"}]
        rows = [{"label": "Estado", "value": "Listo para guardar y restaurar tus partidas"}]
        folder = self.backup_path or "Carpeta por defecto de Ludusavi"
        try:
            self.folder_args()
        except Said:
            folder = "No se encuentra o no se puede usar; elige otra"
        rows.append({"label": "Carpeta de copias", "value": folder})
        try:
            self.limit_args()
            kept = " y ".join(f"{int(limit)} {kind}" for limit, kind in (
                (self.full_limit, "completas"), (self.diff_limit, "diferenciales")) if limit)
            kept = f"Hasta {kept}" if kept else ""
        except Said:
            kept = f"Límite no válido; escribe un número del 1 al {MAX_KEPT_COPIES}"
        if kept:
            rows.append({"label": "Copias que se guardan", "value": kept})
        return rows

    def details_rows(self, value):
        """The first row is the state of the copy, which the app also reads; the folder only when he chose one."""
        rows = [{"label": "Copia de la partida", "value": value}]
        if self.backup_path:
            rows.append({"label": "Carpeta de copias", "value": self.backup_path})
        return {"rows": rows}

    def ui_resolve(self, p):
        slot, game = p.get("slot"), p.get("game")
        now_s = p.get("now_s", 0)
        if slot == "settings.ludusavi":
            return shown(slot, "metadata-rows", {"rows": self.settings_rows()})
        if not isinstance(game, dict):
            return None
        if slot == "game.context_actions" and self.cli:
            actions = [{"id": BACKUP, "label": "Guardar copia ahora"}, {"id": RESTORE_PREVIEW, "label": "Restaurar copia…"}]
            return shown(slot, "actions", {"actions": actions})
        if slot == "details.details":
            kept = safe_kv_get(key_of(game))
            status_row = safe_kv_get(status_key_of(game["id"])) if isinstance(game.get("id"), int) else None
            if isinstance(status_row, dict) and status_row.get("status") in ("pending", "failed"):
                return shown(slot, "metadata-rows", self.details_rows(format_save_pill(kept, status_row, now_s)))
            if isinstance(kept, dict) and isinstance(kept.get("at"), int):
                day = datetime.fromtimestamp(kept["at"], timezone.utc)
                if isinstance(now_s, int) and now_s > kept["at"] and (now_s - kept["at"]) >= 60:
                    pill = format_save_pill(kept, None, now_s)
                    value = f"{pill} · {megabytes(kept['bytes'])}"
                else:
                    value = f"{megabytes(kept['bytes'])}, del {day.day}/{day.month}/{day.year}"
                return shown(slot, "metadata-rows", self.details_rows(value))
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
