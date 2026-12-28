"""Full-access worker: a copy of a game's saves with his own Ludusavi. Only the setting he fills in chooses the program."""

import os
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
BACKUP = "ludusavi.backup"
FIND_SECONDS, BACKUP_SECONDS = 30, 120  # A job has 180.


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


class Ludusavi:
    def initialize(self, p):
        self.cli = p.get("settings", {}).get("cli_path")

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
        if p.get("action_id") != BACKUP or not isinstance(game, dict) or not isinstance(game.get("name"), str):
            raise Said("hace falta un juego; ábrelo y pruébalo desde su menú")
        if not self.cli:
            raise Said("falta decir dónde está Ludusavi; se elige en los ajustes de este plugin")
        try:
            cli = [check_cli_path(self.cli), "--no-interactive", "--no-manifest-update"]
        except RpcError:
            raise Said("el programa elegido en los ajustes no es Ludusavi o ya no está ahí") from None
        title = self.title(cli, game)
        size, count = saved_size(*run_cli([*cli, "backup", "--api", "--force", "--no-cloud-sync", "--", title], BACKUP_SECONDS), title)
        if not count:
            raise Said(f"Ludusavi no ha encontrado partidas guardadas de {game['name']}")
        line = f"Copia de {game['name']} guardada, {megabytes(size)}"
        kept = {"bytes": size, "at": p["now_s"]}
        try:
            host_call("kv.set", key=key_of(game), value=kept, idempotency_key=f"{key_of(game)}:{p['now_s']}")
            host_call("jobs.progress", percent=100, status=line)
        except RpcError:
            pass  # The copy is made; that it cannot be written down must not make it a failure.
        return {"ok": True, "message": line}

    def action_invoke(self, p):
        try:
            return self.backup(p)
        except Said as said:
            return {"ok": False, "error": str(said)}

    def ui_resolve(self, p):
        slot, game = p.get("slot"), p.get("game")
        if slot == "settings.ludusavi":
            value = "Listo; las copias se hacen desde el menú de cada juego" if self.cli else "Falta elegir el programa"
            return shown(slot, "metadata-rows", {"rows": [{"label": "Ludusavi", "value": value}]})
        if not isinstance(game, dict):
            return None
        if slot == "game.context_actions" and self.cli:
            return shown(slot, "actions", {"actions": [{"id": BACKUP, "label": "Guardar copia de la partida"}]})
        if slot == "details.details":
            kept = host_call("kv.get", key=key_of(game)).get("value")
            if kept:
                day = datetime.fromtimestamp(kept["at"], timezone.utc)
                value = f"{megabytes(kept['bytes'])}, del {day.day}/{day.month}/{day.year}"
                return shown(slot, "metadata-rows", {"rows": [{"label": "Copia de la partida", "value": value}]})
        return None


def shown(slot, component, payload):
    return {"slot": slot, "component": component, "payload": payload}


if __name__ == "__main__":
    worker = Ludusavi()
    serve({"initialize": worker.initialize, "action.invoke": worker.action_invoke, "ui.resolve": worker.ui_resolve})
