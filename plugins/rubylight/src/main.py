"""Full-access worker for Rubylight apps.json (Level 1)."""

import json
import os
import stat
import tempfile
from dataclasses import dataclass
from pathlib import Path

from protocol import RpcError, host_call, parse, require, serve

DOS_DEVICES = {"con", "prn", "aux", "nul", "conin$", "conout$"} | {
    prefix + digit for prefix in ("com", "lpt") for digit in "0123456789¹²³"
}
MAX_BYTES = 8 * 1024 * 1024
IMAGE_EXTENSIONS = {".png", ".jpg", ".jpeg", ".webp"}

ENTRY_OWNER = "playcaddy-entry"
ENTRY_FULLSCREEN = "fullscreen"
GAME_OWNER = "playcaddy-game-id"

ADD_PLAYCADDY = "rubylight.add_playcaddy"
REMOVE_PLAYCADDY = "rubylight.remove_playcaddy"
ADD_GAME = "rubylight.add"
REMOVE_GAME = "rubylight.remove"

LABELS = {
    ADD_GAME: "Añadir a Rubylight",
    REMOVE_GAME: "Quitar de Rubylight",
    ADD_PLAYCADDY: "Añadir PlayCaddy (Fullscreen)",
    REMOVE_PLAYCADDY: "Quitar PlayCaddy (Fullscreen)",
}
CONTEXT_ADD_PLAYCADDY_LABEL = "Añadir PlayCaddy (Fullscreen) a Rubylight"

RUBYLIGHT_SERVICE_DIR = r"C:\ProgramData\Butterpollo\config"
RUBYLIGHT_WEB_URL = "https://127.0.0.1:47990"

STATUS_TEXT = {
    "ready": "Listo (editable)",
    "readonly": "Solo lectura (servicio Windows — requiere permiso en apps.json o añadir en web UI)",
    "missing": "No encontrado — indica apps.json",
    "invalid": "No encontrado — indica apps.json",
}


class Said(Exception):
    """Ends an action with a clear Spanish message for the user."""


class ConflictError(RpcError):
    """Raised when apps.json changes concurrently between read and replace."""

    def __init__(self, message="Rubylight configuration changed; reload"):
        super().__init__(-32010, message)


@dataclass
class AppsState:
    status: str
    path: Path | None
    doc: dict | None
    has_fullscreen: bool = False
    game_apps: list | None = None


def env_get(env, *names):
    source = os.environ if env is None else env
    for name in names:
        value = source.get(name)
        if isinstance(value, str) and value.strip():
            return value.strip()
    return ""


def escape_name(name):
    return name.strip().replace("$", "$$")


def _check_windows_drive(path):
    if os.name == "nt":
        import ctypes

        require(ctypes.windll.kernel32.GetDriveTypeW(path.anchor) in (2, 3), "Local drive required")


def _check_windows_reparse(component):
    if os.name == "nt":
        import ctypes

        attrs = ctypes.windll.kernel32.GetFileAttributesW(str(component))
        require(attrs != -1 and not (attrs & stat.FILE_ATTRIBUTE_REPARSE_POINT), "Missing path or reparse point")


def check_local(path, *, allow_hardlinks=False):
    _check_windows_drive(path)
    for component in [*reversed(path.parents), path]:
        _check_windows_reparse(component)
        info = component.lstat()
        require(not stat.S_ISLNK(info.st_mode), "Links forbidden")
        if component == path:
            require(stat.S_ISREG(info.st_mode), "Expected a regular file")
            require(allow_hardlinks or info.st_nlink == 1, "Hardlinked config forbidden")


def _check_path_parts(path):
    for part in path.parts[1:]:
        stem = part.split(".", 1)[0].rstrip(" ").lower()
        require(stem not in DOS_DEVICES and not part.endswith((".", " ")) and ":" not in part, "Unsafe path component")


def validate_local_path(raw, *, expected_name=None, allowed_exts=None, allow_hardlinks=False, forbid_quotes=False):
    require(
        isinstance(raw, str) and raw.isprintable() and not raw.startswith(("//", "\\\\", "/\\", "\\/")),
        "Expected absolute local path",
    )
    require(not forbid_quotes or '"' not in raw, "Quotes forbidden in executable path")
    path = Path(raw)
    require(path.is_absolute() and len(path.drive) <= 2, "Expected absolute local path")
    require(os.name == "nt" or "\\" not in raw, "Invalid path separator")
    if expected_name is not None:
        require(path.name.lower() == expected_name, f"Expected {expected_name}")
    if allowed_exts is not None:
        require(path.suffix.lower() in allowed_exts, "Unsupported media extension")
    _check_path_parts(path)
    check_local(path, allow_hardlinks=allow_hardlinks)
    return path


def configured_apps_path(raw):
    return validate_local_path(raw, expected_name="apps.json")


def default_apps_candidates(env=None):
    candidates = []
    program_data = env_get(env, "ProgramData", "PROGRAMDATA")
    if program_data:
        candidates.append(Path(program_data) / "Butterpollo" / "config" / "apps.json")
    local_app_data = env_get(env, "LocalAppData", "LOCALAPPDATA")
    if local_app_data:
        candidates.append(Path(local_app_data) / "ButterpolloRust" / "config" / "apps.json")
        candidates.append(Path(local_app_data) / "Rubylight" / "config" / "apps.json")
    return candidates


def detect_apps_path(env=None):
    for candidate in default_apps_candidates(env):
        try:
            return configured_apps_path(str(candidate))
        except (RpcError, OSError, ValueError):
            continue
    return None


def resolve_playcaddy_exe(configured_exe, env=None):
    if configured_exe:
        try:
            return validate_local_path(configured_exe, allow_hardlinks=True, forbid_quotes=True)
        except (RpcError, OSError, ValueError):
            raise Said("la ruta de PlayCaddy.exe no es válida; revisa el ajuste playcaddy_exe") from None
    local_app_data = env_get(env, "LocalAppData", "LOCALAPPDATA")
    if local_app_data:
        candidate = Path(local_app_data) / "Programs" / "PlayCaddy" / "PlayCaddy.exe"
        try:
            return validate_local_path(str(candidate), allow_hardlinks=True, forbid_quotes=True)
        except (RpcError, OSError, ValueError):
            pass
    raise Said("falta indicar la ruta de PlayCaddy.exe en los ajustes de este plugin (playcaddy_exe)")


def valid_cover_path(raw):
    if not isinstance(raw, str) or not raw.strip():
        return ""
    try:
        return str(validate_local_path(raw.strip(), allowed_exts=IMAGE_EXTENSIONS, allow_hardlinks=True))
    except (RpcError, OSError, ValueError):
        return ""


def is_writable(path):
    try:
        if os.name != "nt":
            file_mode = path.stat().st_mode
            dir_mode = path.parent.stat().st_mode
            if not (file_mode & 0o222) or not (dir_mode & 0o222):
                return False
            if not os.access(path, os.W_OK) or not os.access(path.parent, os.W_OK | os.X_OK):
                return False
        with path.open("r+b"):
            return True
    except OSError:
        return False


def read_bytes(path):
    check_local(path)
    with path.open("rb") as stream:
        data = stream.read(MAX_BYTES + 1)
    require(len(data) <= MAX_BYTES, "apps.json exceeds 8 MiB")
    return data


def load_apps(path):
    original = read_bytes(path)
    doc = parse(original.decode("utf-8-sig"))
    require(
        isinstance(doc, dict)
        and isinstance(doc.get("apps"), list)
        and all(isinstance(app, dict) for app in doc["apps"]),
        "Invalid Rubylight apps",
    )
    return original, doc


def atomic_replace(path, data, original):
    stream = tempfile.NamedTemporaryFile(dir=path.parent, delete=False)
    temp_path = Path(stream.name)
    try:
        with stream:
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
        if original is not None:
            if read_bytes(path) != original:
                raise ConflictError()
        elif os.path.lexists(path):
            check_local(path)
        os.replace(temp_path, path)
    finally:
        temp_path.unlink(missing_ok=True)


def save_apps(path, original, doc):
    data = (json.dumps(doc, ensure_ascii=False, allow_nan=False, indent=2) + "\n").encode("utf-8")
    require(len(data) <= MAX_BYTES, "Export exceeds 8 MiB")
    if not is_writable(path):
        raise PermissionError("apps.json is read-only")
    if read_bytes(path) != original:
        raise ConflictError()
    backup = path.with_name(path.name + ".playcaddy.bak")
    atomic_replace(backup, original, None)
    atomic_replace(path, data, original)


def is_playcaddy_fullscreen(app):
    return app.get(ENTRY_OWNER) == ENTRY_FULLSCREEN


def is_our_game(app):
    return isinstance(app.get(GAME_OWNER), str) and app[GAME_OWNER].isdecimal()


def fullscreen_entry(exe_path):
    return {
        ENTRY_OWNER: ENTRY_FULLSCREEN,
        "name": escape_name("PlayCaddy (Fullscreen)"),
        "cmd": f'"{exe_path}" --fullscreen',
        "working-dir": str(exe_path.parent),
        "auto-detach": True,
        "wait-all": True,
        "prep-cmd": [],
        "image-path": "",
    }


def game_entry(game):
    gid = str(game["id"])
    return {
        GAME_OWNER: gid,
        "name": escape_name(game["name"]),
        "detached": [rf'"$(SystemRoot)\explorer.exe" playcaddy://launch/{gid}'],
        "auto-detach": True,
        "prep-cmd": [],
        "image-path": valid_cover_path(game.get("cover_path")),
    }


def merge_entry(existing, fresh):
    merged = {**existing, **fresh}
    for key in ("auto-detach", "wait-all"):
        if key in existing:
            merged[key] = existing[key]
    if isinstance(existing.get("prep-cmd"), list) and existing["prep-cmd"]:
        merged["prep-cmd"] = existing["prep-cmd"]
    if not fresh.get("image-path") and isinstance(existing.get("image-path"), str) and existing["image-path"]:
        merged["image-path"] = existing["image-path"]
    return merged


def apply_entry_change(path, predicate, entry, add):
    original, doc = load_apps(path)
    apps = list(doc["apps"])
    places = [i for i, app in enumerate(apps) if predicate(app)]
    if not add:
        apps = [app for i, app in enumerate(apps) if i not in places]
    elif places:
        apps[places[0]] = merge_entry(apps[places[0]], entry)
    else:
        apps.append(entry)
    if apps != doc["apps"]:
        doc["apps"] = apps
        save_apps(path, original, doc)


def readonly_message(entry=None):
    prefix = (
        f"La carpeta del servicio de Rubylight ({RUBYLIGHT_SERVICE_DIR}) solo permite escritura a administradores; "
        f"no se ha tocado apps.json."
    )
    if entry is None:
        return (
            f"{prefix} Quita la entrada manualmente desde la consola web de Rubylight ({RUBYLIGHT_WEB_URL}) "
            f"o concede permiso de escritura en apps.json."
        )
    snippet = json.dumps(entry, ensure_ascii=False, indent=2)
    return (
        f"{prefix} Añade esta entrada desde la consola web de Rubylight ({RUBYLIGHT_WEB_URL}) "
        f"o concede permiso de escritura en apps.json:\n{snippet}"
    )


def valid_game_payload(game):
    if not isinstance(game, dict):
        return False
    gid = game.get("id")
    valid_id = (type(gid) is int and gid >= 0) or (isinstance(gid, str) and gid.isdecimal())
    return valid_id and isinstance(game.get("name"), str) and bool(game["name"].strip())


class Rubylight:
    def __init__(self, env=None):
        self.env = env
        self.apps_path = ""
        self.playcaddy_exe = ""

    def initialize(self, params):
        settings = params.get("settings", {})
        raw_apps = settings.get("apps_path")
        raw_exe = settings.get("playcaddy_exe")
        self.apps_path = raw_apps.strip() if isinstance(raw_apps, str) else ""
        self.playcaddy_exe = raw_exe.strip() if isinstance(raw_exe, str) else ""

    def _resolve_target_path(self):
        if self.apps_path:
            return configured_apps_path(self.apps_path)
        detected = detect_apps_path(self.env)
        if detected is None:
            raise Said("no se ha encontrado apps.json de Rubylight; indícalo en los ajustes de este plugin")
        return detected

    def inspect(self):
        try:
            path = configured_apps_path(self.apps_path) if self.apps_path else detect_apps_path(self.env)
        except (RpcError, OSError, ValueError):
            return AppsState(status="invalid", path=None, doc=None)
        if path is None:
            return AppsState(status="missing", path=None, doc=None)
        try:
            _, doc = load_apps(path)
        except (RpcError, OSError, ValueError, RecursionError):
            return AppsState(status="invalid", path=path, doc=None)
        apps = doc["apps"]
        status = "ready" if is_writable(path) else "readonly"
        return AppsState(
            status=status,
            path=path,
            doc=doc,
            has_fullscreen=any(is_playcaddy_fullscreen(app) for app in apps),
            game_apps=[app for app in apps if is_our_game(app)],
        )

    def _run_mutation(self, path, predicate, entry, success_line):
        add = entry is not None
        try:
            apply_entry_change(path, predicate, entry, add)
        except PermissionError:
            raise Said(readonly_message(entry)) from None
        except ConflictError:
            raise Said("apps.json cambió mientras se guardaba; no se ha tocado nada. Vuelve a intentarlo") from None
        except (RpcError, OSError, ValueError, RecursionError):
            raise Said("no se ha podido cambiar apps.json; revisa en los ajustes si es el de Rubylight. No se ha tocado nada") from None
        try:
            host_call("jobs.progress", percent=100, status=success_line)
        except RpcError:
            pass
        return {"ok": True, "message": success_line}

    def _apply_playcaddy(self, add):
        path = self._resolve_target_path()
        entry = fullscreen_entry(resolve_playcaddy_exe(self.playcaddy_exe, self.env)) if add else None
        verb = "está" if add else "ya no está"
        line = f"PlayCaddy (Fullscreen) {verb} en Rubylight; reinicia Rubylight para verlo"
        return self._run_mutation(path, is_playcaddy_fullscreen, entry, line)

    def _apply_game(self, game, add):
        if not valid_game_payload(game):
            raise Said("hace falta un juego; ábrelo y pruébalo desde su menú")
        path = self._resolve_target_path()
        gid = str(game["id"])
        entry = game_entry(game) if add else None
        verb = "está" if add else "ya no está"
        line = f"{game['name']} {verb} en Rubylight; reinicia Rubylight para verlo"
        return self._run_mutation(
            path,
            lambda app: is_our_game(app) and app[GAME_OWNER] == gid,
            entry,
            line,
        )

    def action_invoke(self, params):
        action = params.get("action_id")
        try:
            if action in (ADD_PLAYCADDY, REMOVE_PLAYCADDY):
                return self._apply_playcaddy(action == ADD_PLAYCADDY)
            if action in (ADD_GAME, REMOVE_GAME):
                return self._apply_game(params.get("game"), action == ADD_GAME)
            raise Said("acción desconocida para Rubylight")
        except Said as said:
            return {"ok": False, "error": str(said)}
        except (RpcError, OSError, ValueError):
            return {
                "ok": False,
                "error": "no se ha podido leer apps.json; revisa en los ajustes si es el de Rubylight. No se ha tocado nada",
            }

    def _settings_view(self, slot, params, state):
        games = state.game_apps or []
        games_text = f"{len(games)} en Rubylight" if games else "0 (añádelos desde el menú de cada juego)"
        rows = [
            {"label": "Estado", "value": STATUS_TEXT[state.status]},
            {"label": "PlayCaddy (Fullscreen)", "value": "Añadido" if state.has_fullscreen else "No añadido"},
            {"label": "Juegos publicados", "value": games_text if state.doc is not None else "0"},
        ]
        if params.get("deep_links_enabled") is not True:
            rows.append({
                "label": "Enlaces externos",
                "value": "Activa en Ajustes «Abrir juegos desde fuera» para lanzar juegos individuales con playcaddy://launch",
            })
        result = {"slot": slot, "component": "metadata-rows", "payload": {"rows": rows}}
        if state.doc is not None:
            action = REMOVE_PLAYCADDY if state.has_fullscreen else ADD_PLAYCADDY
            result["more"] = [{"component": "actions", "payload": {"actions": [{"id": action, "label": LABELS[action]}]}}]
        return result

    def _game_context_view(self, slot, game, state):
        if state.doc is None or not valid_game_payload(game):
            return None
        gid = str(game["id"])
        games = state.game_apps or []
        action = REMOVE_GAME if any(app[GAME_OWNER] == gid for app in games) else ADD_GAME
        actions = [{"id": action, "label": LABELS[action]}]
        if not state.has_fullscreen:
            actions.append({"id": ADD_PLAYCADDY, "label": CONTEXT_ADD_PLAYCADDY_LABEL})
        return {"slot": slot, "component": "actions", "payload": {"actions": actions}}

    def ui_resolve(self, params):
        slot = params.get("slot")
        state = self.inspect()
        if slot == "settings.rubylight":
            return self._settings_view(slot, params, state)
        if slot == "game.context_actions":
            return self._game_context_view(slot, params.get("game"), state)
        return None


if __name__ == "__main__":
    worker = Rubylight()
    serve({"initialize": worker.initialize, "action.invoke": worker.action_invoke, "ui.resolve": worker.ui_resolve})
