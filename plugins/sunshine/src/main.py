"""Full-access worker: his games in Sunshine. Its own apps.json, which he chooses in the settings, is the only source of truth."""

import json
import os
import stat
import tempfile
from pathlib import Path

from protocol import RpcError, host_call, parse, require, serve

DOS_DEVICES = {"con", "prn", "aux", "nul", "conin$", "conout$"} | {
    prefix + digit for prefix in ("com", "lpt") for digit in "0123456789¹²³"
}
MAX_BYTES = 8 * 1024 * 1024
OWNER = "playcaddy-game-id"
ADD, REMOVE = "sunshine.add", "sunshine.remove"
LABELS = {ADD: "Añadir a Sunshine", REMOVE: "Quitar de Sunshine"}


def check_local(path):
    if os.name == "nt":
        import ctypes

        require(ctypes.windll.kernel32.GetDriveTypeW(path.anchor) in (2, 3), "Local drive required")
    for component in [*reversed(path.parents), path]:
        # Windows lstat can follow non-name-surrogate reparse points.
        if os.name == "nt":
            attrs = ctypes.windll.kernel32.GetFileAttributesW(str(component))
            require(attrs != -1 and not attrs & stat.FILE_ATTRIBUTE_REPARSE_POINT,
                    "Missing path or reparse point")
        info = component.lstat()
        require(not stat.S_ISLNK(info.st_mode), "Links forbidden")
        if component == path:
            require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1, "Expected a regular file")


def configured_path(raw):
    require(isinstance(raw, str) and raw.isprintable() and not raw.startswith(("//", "\\\\", "/\\", "\\/")),
            "Expected absolute local apps.json path")
    path = Path(raw)
    require(path.is_absolute() and path.name.lower() == "apps.json" and len(path.drive) <= 2)
    require(os.name == "nt" or "\\" not in raw)
    for part in path.parts[1:]:
        stem = part.split(".", 1)[0].rstrip(" ").lower()
        require(stem not in DOS_DEVICES and not part.endswith((".", " ")) and ":" not in part,
                "Unsafe path component")
    check_local(path)
    return path


def read_bytes(path):
    check_local(path)
    with path.open("rb") as stream:
        data = stream.read(MAX_BYTES + 1)
    require(len(data) <= MAX_BYTES, "apps.json exceeds 8 MiB")
    return data


def load(path):
    original = read_bytes(path)
    doc = parse(original.decode("utf-8-sig"))
    require(isinstance(doc, dict) and isinstance(doc.get("apps"), list)
            and all(isinstance(app, dict) for app in doc["apps"]), "Invalid Sunshine apps")
    return original, doc


def replace(path, data, original):
    # Never open an existing backup for writing (it may alias another file).
    stream = tempfile.NamedTemporaryFile(dir=path.parent, delete=False)
    name = Path(stream.name)
    try:
        with stream:
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
        if original is not None:
            if read_bytes(path) != original:
                raise RpcError(-32010, "Sunshine configuration changed; reload")
        elif os.path.lexists(path):
            check_local(path)
        os.replace(name, path)
    finally:
        name.unlink(missing_ok=True)


def save(path, original, doc):
    data = (json.dumps(doc, ensure_ascii=False, allow_nan=False, indent=2) + "\n").encode("utf-8")
    require(len(data) <= MAX_BYTES, "Export exceeds 8 MiB")
    # A name of its own: `apps.json.bak` may be his.
    backup = path.with_name(path.name + ".playcaddy.bak")
    if read_bytes(path) != original:
        raise RpcError(-32010, "Sunshine configuration changed; reload")
    replace(backup, original, None)
    replace(path, data, original)


class Said(Exception):
    """Ends the work with a sentence for him."""


def app_for(game):
    # Sunshine expands $(ENV) even in display names. $$ represents a literal dollar.
    return {OWNER: str(game["id"]), "name": game["name"].strip().replace("$", "$$"),
            "detached": [rf'"$(SystemRoot)\explorer.exe" playcaddy://launch/{game["id"]}']}


def is_ours(app):
    return isinstance(app.get(OWNER), str) and app[OWNER].isdecimal()


def change(path, game, add):
    """Puts the one game in or takes it out. The apps that he made himself, and whatever else the file has, stay."""
    original, doc = load(path)
    mine = str(game["id"])
    places = [i for i, app in enumerate(doc["apps"]) if is_ours(app) and app[OWNER] == mine]
    apps = list(doc["apps"])
    if not add:
        # Also a copy that he made of it in Sunshine: it opens the same game.
        apps = [app for i, app in enumerate(apps) if i not in places]
    elif places:
        apps[places[0]] = {**apps[places[0]], **app_for(game)}
    else:
        apps.append(app_for(game))
    if apps != doc["apps"]:
        doc["apps"] = apps
        save(path, original, doc)


class Sunshine:
    def initialize(self, p):
        self.path = p.get("settings", {}).get("apps_path")

    def apps(self):
        """Those that this plugin put there, or None when the file cannot be read."""
        try:
            return [app for app in load(configured_path(self.path))[1]["apps"] if is_ours(app)] if self.path else None
        except (RpcError, OSError, ValueError, RecursionError):
            return None

    def apply(self, p):
        game, action = p.get("game"), p.get("action_id")
        if action not in LABELS or not isinstance(game, dict) or not isinstance(game.get("name"), str):
            raise Said("hace falta un juego; ábrelo y pruébalo desde su menú")
        if not self.path:
            raise Said("falta decir dónde está apps.json de Sunshine; se elige en los ajustes de este plugin")
        try:
            change(configured_path(self.path), game, action == ADD)
        except PermissionError:
            raise Said("Windows solo deja cambiar apps.json a un administrador; no se ha tocado nada") from None
        except (RpcError, OSError, ValueError, RecursionError):
            raise Said("no se ha podido cambiar apps.json; mira en los ajustes si es el de Sunshine. No se ha tocado nada") from None
        line = f"{game['name']} {'está' if action == ADD else 'ya no está'} en Sunshine; reinicia Sunshine para verlo"
        try:
            host_call("jobs.progress", percent=100, status=line)
        except RpcError:
            pass
        return {"ok": True, "message": line}

    def action_invoke(self, p):
        try:
            return self.apply(p)
        except Said as said:
            return {"ok": False, "error": str(said)}

    def ui_resolve(self, p):
        slot, game, apps = p.get("slot"), p.get("game"), self.apps()
        if slot == "settings.sunshine":
            if apps is None:
                value = "Ese archivo no es el apps.json de Sunshine" if self.path else "Falta elegir el archivo apps.json"
            else:
                value = f"{len(apps)} en Sunshine" if apps else "Ninguno; se añaden desde el menú de cada juego"
            rows = [{"label": "Juegos de PlayCaddy", "value": value},
                    {"label": "Para que arranquen", "value": "Activa en Ajustes «Abrir juegos desde fuera»; al principio está apagado"}]
            return {"slot": slot, "component": "metadata-rows", "payload": {"rows": rows}}
        if slot == "game.context_actions" and apps is not None and isinstance(game, dict):
            action = REMOVE if any(app[OWNER] == str(game["id"]) for app in apps) else ADD
            return {"slot": slot, "component": "actions", "payload": {"actions": [{"id": action, "label": LABELS[action]}]}}
        return None


if __name__ == "__main__":
    worker = Sunshine()
    serve({"initialize": worker.initialize, "action.invoke": worker.action_invoke, "ui.resolve": worker.ui_resolve})
