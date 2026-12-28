"""Package-local Protocol v1 transport: one pending request per direction."""

import json
import sys
import time
from itertools import count

MAX_LINE = 1_048_576
sequence = count(1)


class RpcError(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


def require(condition, reason="Invalid params"):
    if not condition:
        raise RpcError(-32602, reason)


def remaining(deadline):
    if deadline is None:
        return 120
    require(type(deadline) is int and deadline < 2**63, "Invalid deadline")
    ms = deadline - time.time_ns() // 1_000_000
    if ms <= 0:
        raise RpcError(-32002, "Deadline exceeded")
    return min(120, ms / 1000)


def _unique(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError("Duplicate field")
    return obj


def parse(text):
    return json.loads(text, object_pairs_hook=_unique, parse_constant=reject_number)


def reject_number(_):
    raise ValueError("Non-finite number")


def receive():
    stream = sys.stdin.buffer
    line = stream.readline(MAX_LINE + 1)
    if not line:
        raise EOFError
    if not line.endswith(b"\n"):
        while line and not line.endswith(b"\n"):
            line = stream.readline(MAX_LINE + 1)
        raise RpcError(-32700, "Invalid frame")
    try:
        return parse(line.decode("utf-8"))
    except (ValueError, RecursionError):
        raise RpcError(-32700, "Parse error") from None


def send(**fields):
    line = json.dumps({"jsonrpc": "2.0", **fields}, separators=(",", ":"), allow_nan=False)
    if len(line) > MAX_LINE:
        raise RpcError(-32603, "Frame too large")
    sys.stdout.buffer.write(line.encode("ascii") + b"\n")
    sys.stdout.buffer.flush()


def host_call(method, **params):
    token = f"plugin:{next(sequence)}"
    send(id=token, method=method, params=params)
    reply = receive()
    if (not isinstance(reply, dict) or reply.get("jsonrpc") != "2.0"
            or reply.get("id") != token or "result" not in reply or "error" in reply
            or "method" in reply):
        raise RpcError(-32001, "Broker exchange failed")
    result = reply["result"]
    if result is False or isinstance(result, dict) and (result.get("error") or result.get("ok") is False):
        raise RpcError(-32001, "Broker rejected call")
    return result


def serve(handlers):
    initialized = False
    while True:
        token, notify = None, False
        try:
            msg = receive()
            if (not isinstance(msg, dict) or msg.get("jsonrpc") != "2.0"
                    or type(msg.get("method")) is not str or "result" in msg or "error" in msg
                    or type(msg.get("id")) not in (str, int, type(None))
                    or len(str(msg.get("id"))) > 256):
                raise RpcError(-32600, "Invalid request")
            token, notify = msg.get("id"), "id" not in msg
            method = msg["method"]
            params = msg.get("params", {})
            require(isinstance(params, dict) and len(params) <= 64)
            remaining(params.get("deadline_ms"))
            if method == "initialize":
                if initialized:
                    raise RpcError(-32600, "Already initialized")
                version = params.get("protocol", 1)
                require(type(version) is int and version == 1, "Expected protocol 1")
                require(isinstance(params.get("settings", {}), dict))
                handlers[method](params)
                initialized = True
                result = {"protocol": 1, "runtime": "trusted-worker", "sandboxed": False}
            elif method == "shutdown":
                result = {"ok": True}
            elif not initialized:
                raise RpcError(-32000, "Initialize first")
            elif method == "cancel":
                result = None  # Synchronous worker; parent Job Object owns hard cancellation.
            elif method in handlers:
                result = handlers[method](params)
            else:
                raise RpcError(-32601, "Method not found")
            if not notify:
                send(id=token, result=result)
            if method == "shutdown":
                return
        except EOFError:
            return
        except RpcError as exc:
            if not notify:
                send(id=token, error={"code": exc.code, "message": str(exc)})
        except (ValueError, RecursionError, OSError):
            if not notify:
                send(id=token, error={"code": -32603, "message": "Data or I/O error"})
