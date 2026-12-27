"""Full-access worker. Sunshine's existing apps.json is the only source of truth."""

import json
import os
import re
import stat
import tempfile
from pathlib import Path

from protocol import RpcError, parse, remaining, require, serve

DOS_DEVICES = {"con", "prn", "aux", "nul", "conin$", "conout$"} | {
    prefix + digit for prefix in ("com", "lpt") for digit in "0123456789¹²³"
}
MAX_BYTES = 8 * 1024 * 1024
OWNER = "playcaddy-game-id"
SAFE_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9_-]{0,127}")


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


def replace(path, data, original, deadline):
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
        remaining(deadline)
        os.replace(name, path)
    finally:
        name.unlink(missing_ok=True)


def save(path, original, doc, deadline):
    data = (json.dumps(doc, ensure_ascii=False, allow_nan=False, indent=2) + "\n").encode("utf-8")
    require(len(data) <= MAX_BYTES, "Export exceeds 8 MiB")
    backup = path.with_name(path.name + ".bak")
    if read_bytes(path) != original:
        raise RpcError(-32010, "Sunshine configuration changed; reload")
    replace(backup, original, None, deadline)
    replace(path, data, original, deadline)


def identifier(value):
    if type(value) is int:
        require(0 < value < 2**63)
        return str(value)
    require(isinstance(value, str) and SAFE_ID.fullmatch(value),
            "Invalid game ID")
    return value


def game_data(p):
    game = p.get("game")
    if game is None:
        return p
    require(isinstance(game, dict))
    return game


def game_id(p):
    game = game_data(p)
    gid = identifier(p.get("game_id", game.get("id")))
    require(identifier(game.get("id", gid)) == gid, "Conflicting game IDs")
    return gid


def app_for(p):
    gid = game_id(p)
    title = game_data(p).get("name") or p.get("title")
    require(isinstance(title, str) and title.isprintable() and 0 < len(title.strip()) <= 256,
            "Invalid game name")
    # Sunshine expands $(ENV) even in display names. $$ represents a literal dollar.
    return {OWNER: gid, "name": title.strip().replace("$", "$$"),
            "detached": [rf'"$(SystemRoot)\explorer.exe" playcaddy://launch/{gid}']}


def updates(p, action):
    if action == "sunshine.remove":
        return {game_id(p): None}
    if action == "sunshine.export":
        app = app_for(p)
        return {app[OWNER]: app}
    require(action == "sunshine.sync", "Unknown action")
    games = p.get("games")
    require(isinstance(games, list) and p.get("complete") is True, "Complete snapshot required")
    result = {}
    for game in games:
        require(isinstance(game, dict))
        app = app_for(game)
        require(app[OWNER] not in result, "Duplicate game ID")
        result[app[OWNER]] = app
    return result


def merge(apps, desired, full):
    result = []
    targeted = set(desired)
    for app in apps:
        gid = app.get(OWNER)
        if not isinstance(gid, str) or not SAFE_ID.fullmatch(gid):
            result.append(app)
        elif gid in targeted:
            replacement = desired.pop(gid, None)
            if replacement:
                result.append({**app, **replacement})
        elif not full:
            result.append(app)
    result.extend(app for app in desired.values() if app)
    return result


class Sunshine:
    def initialize(self, p):
        raw = p.get("settings", {}).get("apps_path")
        self.path = configured_path(raw) if raw is not None else None

    def apply(self, p, action):
        require(self.path, "Configure apps.json first")
        desired = updates(p, action)
        original, doc = load(self.path)
        apps = merge(doc["apps"], desired, action == "sunshine.sync")
        changed = apps != doc["apps"]
        if changed:
            doc["apps"] = apps
            save(self.path, original, doc, p.get("deadline_ms"))
        return {"ok": True, "changed": changed, "count": len(apps)}

    def library_sync(self, p):
        if "games" in p:
            return self.apply(p, "sunshine.sync")
        return None

    def action_invoke(self, p):
        return self.apply(p, p.get("action", p.get("action_id")))

    def ui_resolve(self, p):
        slot = p.get("slot")
        if slot == "settings.sunshine":
            component = "metadata-rows"
            payload = {"rows": [{"label": "Sunshine apps.json", "value": "Configured" if self.path else "Not set"},
                                {"label": "Recovery", "value": "apps.json.bak"}]}
        elif self.path and slot in ("game.context_actions", "game.badges"):
            gid = game_id(p)
            _, doc = load(self.path)
            active = any(app.get(OWNER) == gid for app in doc["apps"])
            if slot == "game.badges":
                if not active:
                    return None
                component = "badges"
                payload = {"badges": [{"label": "Sunshine"}]}
            else:
                component = "actions"
                action = "sunshine.remove" if active else "sunshine.export"
                label = "Remove from Sunshine" if active else "Export to Sunshine"
                payload = {"actions": [{"id": action, "label": label}]}
        else:
            return None
        return {"slot": slot, "component": component, "payload": payload}


if __name__ == "__main__":
    worker = Sunshine()
    serve({"initialize": worker.initialize, "metadata.resolve": lambda _: None,
           "library.sync": worker.library_sync, "action.invoke": worker.action_invoke,
           "job.run": worker.library_sync, "ui.resolve": worker.ui_resolve})
