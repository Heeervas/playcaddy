import json
from pathlib import Path
import subprocess
import sys
import unittest

ENTRY = Path(__file__).resolve().parents[1] / 'src/worker.py'


def request(method, key=1, **params):
    return {'jsonrpc': '2.0', 'id': key, 'method': method, 'params': params}


def reply(key, result):
    return {'jsonrpc': '2.0', 'id': key, 'result': result}


def run(*messages):
    frames = [msg if isinstance(msg, bytes) else json.dumps(msg).encode() + b'\n' for msg in messages]
    proc = subprocess.run([sys.executable, '-B', ENTRY], input=b''.join(frames),
                          capture_output=True, check=True, timeout=10)
    if proc.stderr:
        raise AssertionError(proc.stderr)
    return [json.loads(line) for line in proc.stdout.splitlines()]


INIT = request('initialize', 'init', protocol=1)
STOP = request('shutdown', 99)


class Protocol(unittest.TestCase):
    def test_negotiation_deadline_notifications_and_shutdown(self):
        rows = run(request('job.run'), request('initialize', protocol=True), INIT, INIT,
                   request('library_sync'), request('job.run', deadline_ms=1),
                   request('job.run', deadline_ms='never'), request('job.run') | {'params': []},
                   {'jsonrpc': '2.0', 'method': 'cancel'}, request('cancel'), STOP, INIT)
        self.assertEqual(rows[2], reply('init', {'protocol': 1, 'runtime': 'trusted-worker',
                                                 'sandboxed': False}))
        self.assertEqual([r['error']['code'] for r in rows if 'error' in r],
                         [-32000, -32602, -32600, -32601, -32002, -32602, -32602])
        self.assertEqual(rows[-2:], [reply(1, None), reply(99, {'ok': True})])

    def test_frame_limits_and_resynchronization(self):
        at_limit = json.dumps(INIT).encode().ljust(1_048_576)
        rows = run(at_limit + b' \n', b'\xff\n', b'{"id":1,"id":2}\n', b'{}\n',
                   at_limit + b'\n', request('job.run', 'x' * 257),
                   request('job.run', **{str(i): i for i in range(65)}), b'{}')
        self.assertEqual(rows[4]['id'], 'init')
        self.assertEqual([r['error']['code'] for r in rows if 'error' in r],
                         [-32700, -32700, -32700, -32600, -32600, -32602, -32700])

    def test_every_method_answers_with_the_messages_of_the_app(self):
        rows = run(INIT, request('metadata.resolve', 3, game_id=1),
                   request('action.invoke', 4, action_id='xbox-library.sign-in'),
                   reply('plugin:1', {'ok': True}),
                   request('ui.resolve', 5, slot='settings.xbox-library'),
                   reply('plugin:2', {'value': None}), reply('plugin:3', {'games': [], 'has_more': False}),
                   request('job.run', 6, kind='other', payload={}), STOP)
        self.assertEqual(rows[1], reply(3, None))
        self.assertEqual(rows[2], request('auth.request', 'plugin:1', provider='xbox-library', flow='system_browser'))
        self.assertEqual(rows[3], reply(4, {'ok': True}))
        self.assertEqual([row['method'] for row in rows[4:6]], ['kv.get', 'games.query'])
        self.assertEqual(rows[6]['result']['component'], 'metadata-rows')
        self.assertEqual(rows[7]['result']['code'], 'unknown_action')
        self.assertEqual(rows[8], reply(99, {'ok': True}))

    def test_mismatched_correlation_stops_the_sync(self):
        rows = run(INIT, request('library.sync', job_id=4), reply('plugin:9', {}), STOP)
        self.assertEqual(rows[1]['method'], 'jobs.progress')
        self.assertEqual(rows[2]['error']['code'], -32603)
        self.assertEqual(rows[3], reply(99, {'ok': True}))

    def test_in_flight_cancel_drains_reply_before_next_request(self):
        rows = run(INIT, request('library.sync', 7, job_id=4),
                   {'jsonrpc': '2.0', 'method': 'cancel', 'params': {'id': 7}}, reply('plugin:1', {'ok': True}), STOP)
        self.assertEqual(rows[2]['error']['code'], -32800)
        self.assertEqual(rows[3], reply(99, {'ok': True}))
