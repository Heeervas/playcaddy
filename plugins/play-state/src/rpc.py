"""Protocol v1: one request per direction, including nested broker calls."""

import json
import sys
import time

MAX_LINE = 1_048_576
METHODS = ('library.sync', 'metadata.resolve', 'action.invoke', 'job.run', 'ui.resolve')


class Fault(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


class Rejected(Fault):
    def __init__(self):
        super().__init__(-32001, 'Broker rejected request')


def unique(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError('duplicate key')
    return obj


def invalid_number(_):
    raise ValueError('non-finite number')


def decode(text):
    return json.loads(text, object_pairs_hook=unique, parse_constant=invalid_number)


def read_frame():
    stream = sys.stdin.buffer
    raw = stream.readline(MAX_LINE + 1)
    if not raw:
        raise EOFError
    if not raw.endswith(b'\n'):
        while raw and not raw.endswith(b'\n'):
            raw = stream.readline(MAX_LINE + 1)
        raise Fault(-32700, 'Invalid frame')
    try:
        return decode(raw.decode('utf-8'))
    except (ValueError, RecursionError):
        raise Fault(-32700, 'Parse error') from None


def send(message):
    raw = json.dumps({'jsonrpc': '2.0', **message}, separators=(',', ':'), allow_nan=False)
    if len(raw) > MAX_LINE:
        raise Fault(-32603, 'Message too large')
    sys.stdout.buffer.write(raw.encode('ascii') + b'\n')
    sys.stdout.buffer.flush()


def check_deadline(params):
    if 'deadline_ms' in params:
        due = params['deadline_ms']
        if type(due) is not int or not -(2**63) <= due < 2**63:
            raise Fault(-32602, 'Invalid deadline')
        if due <= time.time_ns() // 1_000_000:
            raise Fault(-32002, 'Deadline exceeded')


class Connection:
    def __init__(self, worker):
        self.worker = worker
        self.ready = self.stopped = False
        self.sequence = 0

    def call(self, method, params):
        check_deadline(self.params)
        self.sequence += 1
        key = f'plugin:{self.sequence}'
        send({'id': key, 'method': method, 'params': params})
        reply = read_frame()
        cancelled = False
        close_error = None
        # A cancellation notification can overtake a pending broker result.
        # Drain that result before returning so it cannot become a new request.
        while (isinstance(reply, dict) and reply.get('jsonrpc') == '2.0'
               and reply.get('method') == 'cancel' and 'id' not in reply):
            target = reply.get('params')
            if isinstance(target, dict):
                if ('id' in target and type(target['id']) is type(self.request_id)
                        and target['id'] == self.request_id):
                    cancelled = True
                if 'session_id' in target:
                    try:
                        if self.worker.cancel(target):
                            cancelled = True  # Never suspend a handle we just closed.
                    except OSError as exc:
                        close_error = exc
            reply = read_frame()
        if (not isinstance(reply, dict) or reply.get('jsonrpc') != '2.0'
                or reply.get('id') != key or 'method' in reply
                or ('result' in reply) == ('error' in reply)):
            raise Fault(-32603, 'Invalid broker response')
        if close_error is not None:
            raise close_error
        if cancelled:
            raise Fault(-32800, 'Cancelled')
        if 'error' in reply:
            raise Rejected()
        check_deadline(self.params)
        return reply['result']

    def dispatch(self, method, params):
        if not isinstance(params, dict) or len(params) > 64:
            raise Fault(-32602, 'Expected named parameters')
        if method == 'shutdown':
            self.worker.close()
            self.stopped = True
            return {'ok': True}
        check_deadline(params)
        self.params = params
        if method == 'initialize':
            if self.ready:
                raise Fault(-32600, 'Already initialized')
            version = params.get('protocol', 1)
            if type(version) is not int or version != 1:
                raise Fault(-32602, 'Expected protocol 1')
            self.ready = True
            return {'protocol': 1, 'runtime': 'trusted-worker', 'sandboxed': False}
        if not self.ready:
            raise Fault(-32000, 'Initialize first')
        if method == 'cancel':
            self.worker.cancel(params)
            return None
        if method not in METHODS:
            raise Fault(-32601, 'Method not found')
        return self.worker.handle(method, params, self.call)

    def frame(self):
        key = None
        notify = False
        try:
            msg = read_frame()
            if (not isinstance(msg, dict) or msg.get('jsonrpc') != '2.0'
                    or not isinstance(msg.get('method'), str) or 'result' in msg or 'error' in msg):
                raise Fault(-32600, 'Invalid request')
            value = msg.get('id')
            if not (value is None or (type(value) is int and -(2**63) <= value < 2**63)
                    or (isinstance(value, str) and len(value.encode('utf-8', 'replace')) <= 256)):
                raise Fault(-32600, 'Invalid id')
            key = self.request_id = value
            notify = 'id' not in msg
            result = self.dispatch(msg['method'], msg.get('params', {}))
            if not notify:
                send({'id': key, 'result': result})
        except Fault as exc:
            if not notify:
                send({'id': key, 'error': {'code': exc.code, 'message': str(exc)}})
        except (ValueError, RecursionError, OSError):
            if not notify:
                send({'id': key, 'error': {'code': -32603, 'message': 'Worker failure'}})

    def run(self):
        try:
            while not self.stopped:
                self.frame()
        except (EOFError, BrokenPipeError):
            pass
        finally:
            self.worker.close()
