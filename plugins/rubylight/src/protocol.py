"""Package-local Protocol v1 JSON-RPC 2.0 transport over stdio NDJSON."""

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


def _unique_pairs(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError("Duplicate field")
    return obj


def _reject_constant(_):
    raise ValueError("Non-finite number")


def parse(text):
    return json.loads(text, object_pairs_hook=_unique_pairs, parse_constant=_reject_constant)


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


def _valid_reply(reply, token):
    if not isinstance(reply, dict) or reply.get("jsonrpc") != "2.0" or reply.get("id") != token:
        return False
    return "result" in reply and "error" not in reply and "method" not in reply


def host_call(method, **params):
    token = f"plugin:{next(sequence)}"
    send(id=token, method=method, params=params)
    reply = receive()
    if not _valid_reply(reply, token):
        raise RpcError(-32001, "Broker exchange failed")
    result = reply["result"]
    rejected = result is False or (isinstance(result, dict) and (result.get("error") or result.get("ok") is False))
    if rejected:
        raise RpcError(-32001, "Broker rejected call")
    return result


def _validate_request(msg):
    valid = (
        isinstance(msg, dict)
        and msg.get("jsonrpc") == "2.0"
        and type(msg.get("method")) is str
        and "result" not in msg
        and "error" not in msg
        and type(msg.get("id")) in (str, int, type(None))
        and len(str(msg.get("id"))) <= 256
    )
    if not valid:
        raise RpcError(-32600, "Invalid request")
    params = msg.get("params", {})
    require(isinstance(params, dict) and len(params) <= 64)
    remaining(params.get("deadline_ms"))
    return msg.get("id"), "id" not in msg, msg["method"], params


def _dispatch(method, params, handlers, initialized):
    if method == "initialize":
        if initialized:
            raise RpcError(-32600, "Already initialized")
        version = params.get("protocol", 1)
        require(type(version) is int and version == 1, "Expected protocol 1")
        require(isinstance(params.get("settings", {}), dict))
        handlers[method](params)
        return {"protocol": 1, "runtime": "trusted-worker", "sandboxed": False}, True
    if method == "shutdown":
        return {"ok": True}, initialized
    if not initialized:
        raise RpcError(-32000, "Initialize first")
    if method == "cancel":
        return None, initialized
    if method not in handlers:
        raise RpcError(-32601, "Method not found")
    return handlers[method](params), initialized


def serve(handlers):
    initialized = False
    while True:
        token, notify = None, False
        try:
            token, notify, method, params = _validate_request(receive())
            result, initialized = _dispatch(method, params, handlers, initialized)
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
