"""Full-access worker. Only initialization can select the approved CLI executable."""

import hashlib
import json
import os
import stat
import subprocess
import threading
from pathlib import Path

from protocol import RpcError, host_call, parse, remaining, require, serve

DOS_DEVICES = {"con", "prn", "aux", "nul", "conin$", "conout$"} | {
    prefix + digit for prefix in ("com", "lpt") for digit in "0123456789¹²³"
}
MAX_REPORT = 4 * 1024 * 1024
ACTIONS = {
    "ludusavi.backup": "Backup saves with Ludusavi",
    "ludusavi.preview": "Preview save files",
    "ludusavi.restore": "Restore saves with Ludusavi",
}


def check_cli_path(raw):
    require(isinstance(raw, str) and raw.isprintable() and not raw.startswith(("//", "\\\\", "/\\", "\\/")),
            "Invalid CLI path")
    path = Path(raw)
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


def run_cli(argv, timeout):
    flags = subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0
    try:
        child = subprocess.Popen(argv, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                 stderr=subprocess.DEVNULL, shell=False, creationflags=flags)
    except OSError:
        raise RpcError(-32010, "Ludusavi unavailable") from None
    # Bound the read itself, not just wait(). No shell, inherited stdin or console.
    timer = threading.Timer(timeout, child.kill)
    with child:
        timer.start()
        try:
            data = child.stdout.read(MAX_REPORT + 1)
            if len(data) > MAX_REPORT:
                raise RpcError(-32011, "Report exceeds 4 MiB")
            code = child.wait()
        finally:
            timer.cancel()
            if child.poll() is None:
                child.kill()
    if code:
        raise RpcError(-32012, "Ludusavi failed or timed out")
    try:
        return parse(data.decode("utf-8"))
    except (ValueError, RecursionError):
        raise RpcError(-32013, "Invalid Ludusavi JSON") from None


def summarize(report, title):
    invalid = RpcError(-32014, "Incomplete or failed Ludusavi operation")
    if not isinstance(report, dict) or report.get("errors"):
        raise invalid
    games = report.get("games")
    if not isinstance(games, dict) or list(games) != [title]:
        raise invalid
    game = games[title]
    if (not isinstance(game, dict) or game.get("decision") != "Processed"
            or game.get("failed") is not False or not isinstance(game.get("files"), dict)):
        raise invalid
    files = []
    total = 0
    for path, item in game["files"].items():
        if (not isinstance(item, dict) or item.get("failed") is not False or item.get("error")
                or type(item.get("bytes")) is not int or item["bytes"] < 0
                or type(item.get("ignored")) is not bool):
            raise invalid
        if not item["ignored"]:
            total += item["bytes"]
            files.append(path)
    return {"bytes": total, "count": len(files)}, files


def game_data(p):
    game = p.get("game")
    if game is None:
        return {}
    require(isinstance(game, dict))
    return game


def game_id(p):
    game = game_data(p)
    gid = p.get("game_id", game.get("id"))
    require(type(gid) is int and 0 < gid < 2**63 and game.get("id", gid) == gid, "Invalid game")
    return gid


def game_title(p, gid):
    game = game_data(p)
    title = p.get("title", game.get("name", p.get("name")))
    if "name" in game:
        require(title == game["name"], "Conflicting game titles")
    if title is None:
        reply = host_call("games.query", game_id=gid, include_hidden=True, hide_secondary_duplicates=False)
        require(isinstance(reply, dict) and isinstance(reply.get("games"), list))
        title = next((g.get("name") for g in reply["games"] if isinstance(g, dict) and g.get("id") == gid), None)
    require(isinstance(title, str) and 0 < len(title) <= 256 and title.strip() == title
            and title.isprintable(), "Invalid game title")
    return title


def write_key(kind, gid, value):
    digest = hashlib.sha256(json.dumps(value, sort_keys=True).encode()).hexdigest()[:32]
    return f"ludusavi:{kind}:{gid}:{digest}"


def progress(p, gid, percent, status):
    try:
        host_call("jobs.progress", game_id=gid, job_id=p.get("job_id"), percent=percent, status=status)
    except RpcError:
        pass  # Passive reporting never makes a completed restore retryable.


class Ludusavi:
    def initialize(self, p):
        settings = p.get("settings", {})
        path = settings.get("cli_path")
        auto = settings.get("auto_backup", True)
        require(type(auto) is bool)
        if path is not None:
            check_cli_path(path)
        self.cli, self.auto = path, auto

    def library_sync(self, p):
        if p.get("event") != "game.session_ended" or not self.auto:
            return None
        gid = game_id(p)
        session = p.get("session_id") or p.get("idempotency_key") or p.get("ended_at")
        require(type(session) in (str, int) and 0 < len(str(session).strip()) <= 256, "Missing session key")
        body = {"game_id": gid, "title": game_title(p, gid), "session_id": session}
        key = write_key("session", gid, session)
        host_call("jobs.enqueue", kind="ludusavi.backup", payload=body, idempotency_key=key)
        return {"ok": True, "scheduled": True}

    def job_run(self, p):
        if "event" in p:
            return self.library_sync(p)
        require(p.get("kind", "ludusavi.backup") == "ludusavi.backup" and self.auto)
        body = p.get("payload", p)
        require(isinstance(body, dict) and body.get("action", "ludusavi.backup") == "ludusavi.backup")
        return self.execute(body, p, "ludusavi.backup")

    def action_invoke(self, p):
        action = p.get("action", p.get("action_id"))
        require(isinstance(action, str) and action in ACTIONS, "Unknown action")
        if action == "ludusavi.restore":
            require(p.get("confirmed") is True, "Explicit restore confirmation required")
        return self.execute(p, p, action)

    def execute(self, body, p, action):
        require(self.cli, "Configure Ludusavi first")
        gid = game_id(body)
        title = game_title(body, gid)
        mode = "restore" if action == "ludusavi.restore" else "backup"
        flag = "--preview" if action == "ludusavi.preview" else "--force"
        argv = [self.cli, "--no-interactive", "--no-manifest-update", mode, "--api",
                "--no-cloud-sync", flag, "--", title]
        progress(p, gid, 0, action)
        try:
            check_cli_path(self.cli)
            report = run_cli(argv, remaining(p.get("deadline_ms")))
            summary, files = summarize(report, title)
        except RpcError:
            progress(p, gid, 100, "failed")
            raise
        result = {"ok": True, **summary}
        if action == "ludusavi.preview":
            result.update(files=[path[:512] for path in files[:64]],
                          truncated=len(files) > 64 or any(len(path) > 512 for path in files))
        elif action == "ludusavi.backup":
            try:
                host_call("kv.set", key=f"backup:{gid}", value=summary,
                          idempotency_key=write_key("summary", gid, [body.get("session_id"), summary]))
                result["cached"] = True
            except RpcError:
                result["cached"] = False
        progress(p, gid, 100, "cache_failed" if result.get("cached") is False else "complete")
        return result

    def ui_resolve(self, p):
        slot = p.get("slot")
        if slot == "game.context_actions":
            component = "actions"
            payload = {"actions": [{"id": k, "label": v} for k, v in ACTIONS.items()]}
        elif slot == "settings.ludusavi":
            component = "metadata-rows"
            payload = {"rows": [{"label": "Ludusavi", "value": "Configured" if self.cli else "Set CLI path"},
                                {"label": "Post-session backup", "value": "On" if self.auto else "Off"}]}
        elif slot == "game.badges":
            reply = host_call("kv.get", key=f"backup:{game_id(p)}")
            value = reply.get("value") if isinstance(reply, dict) else None
            if not isinstance(value, dict) or not all(type(value.get(k)) is int and 0 <= value[k] < 2**63
                                                      for k in ("bytes", "count")):
                return None
            component = "badges"
            label = f"Backup OK · {value['bytes'] / 1_000_000:.3g} MB"
            payload = {"badges": [{"label": label, "count": value["count"]}]}
        else:
            return None
        return {"slot": slot, "component": component, "payload": payload}


if __name__ == "__main__":
    worker = Ludusavi()
    serve({"initialize": worker.initialize, "metadata.resolve": lambda _: None,
           "library.sync": worker.library_sync, "action.invoke": worker.action_invoke,
           "job.run": worker.job_run, "ui.resolve": worker.ui_resolve})
