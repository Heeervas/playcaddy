import json
import os
from pathlib import Path
import subprocess
import sys
import unittest

ENTRY = Path(__file__).resolve().parents[1] / 'src/worker.py'


def request(method, key=1, **params):
    return {'jsonrpc': '2.0', 'id': key, 'method': method, 'params': params}


def reply(key, result):
    return {'jsonrpc': '2.0', 'id': key, 'result': result}


def run(*messages, command=(ENTRY,)):
    frames = [msg if isinstance(msg, bytes) else json.dumps(msg).encode() + b'\n' for msg in messages]
    proc = subprocess.run([sys.executable, '-B', *command], cwd=ENTRY.parent, input=b''.join(frames),
                          capture_output=True, check=True, timeout=10)
    if proc.stderr:
        raise AssertionError(proc.stderr)
    return [json.loads(line) for line in proc.stdout.splitlines()]


INIT = request('initialize', 'init', protocol=1)
STOP = request('shutdown', 99)
KEY = {'game_id': 9, 'pid': 23456789, 'session_id': 7}
ACTIVE = {'active': dict(KEY, origin='playcaddy', launcher_pid=os.getpid(),
                         created_100ns='1234', image_path='Game.exe')}
PAUSE = (INIT, request('job.run', 2, event='game.started', **KEY), reply('plugin:1', ACTIVE),
         request('action.invoke', 3, action_id='play-state.pause', game_id=9, job_id=4))
HARNESS = '''
from unittest.mock import Mock
from worker import Connection, PlayState
process = Mock()
Connection(PlayState(lambda row: process)).run()
process.close.assert_called_once()
'''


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

    def test_all_methods_and_broker_rejection(self):
        key = {'game_id': 9, 'pid': 23456789, 'session_id': 7}
        rows = run(INIT, request('library.sync', 2), request('metadata.resolve', 3),
                   request('action.invoke', 4, action_id='play-state.pause', game_id=9, job_id=4),
                   request('job.run', 5, event='game.started', **key),
                   reply('plugin:1', {'active': None}),
                   request('ui.resolve', 6, slot='settings.play-state'), STOP)
        self.assertEqual(rows[1:3], [reply(2, {'ok': True}), reply(3, None)])
        self.assertEqual(rows[3]['result']['code'], 'no_session')
        self.assertEqual(rows[4], request('sessions.query', 'plugin:1', game_id=9, active_only=True))
        self.assertEqual(rows[5]['error']['code'], -32003)
        self.assertEqual(rows[6]['result']['component'], 'metadata-rows')
        self.assertEqual(rows[7], reply(99, {'ok': True}))

    def test_registered_session_on_live_pipes_with_fake_process(self):
        rows = run(*PAUSE, reply('plugin:2', ACTIVE),
                   request('action.invoke', 4, action_id='play-state.resume', game_id=9, job_id=5),
                   request('job.run', 5, event='game.stopped', job_id=33, **KEY),
                   {'jsonrpc': '2.0', 'method': 'cancel', 'params': {'id': 5}},
                   reply('plugin:3', {}), STOP, command=('-c', HARNESS + '''
process.suspend.assert_called_once()
process.resume.assert_called_once()
'''))
        self.assertEqual(rows[4]['result']['status'], 'Paused')
        self.assertEqual(rows[5]['result']['status'], 'Active')
        self.assertEqual(rows[6]['method'], 'jobs.progress')
        self.assertEqual(rows[7]['result']['status'], 'Stopped')
        self.assertIs(rows[7]['result']['progress_delivered'], False)
        self.assertEqual(rows[8], reply(99, {'ok': True}))

    def test_session_cancel_during_recheck_drains_reply_without_suspending(self):
        rows = run(*PAUSE, {'jsonrpc': '2.0', 'method': 'cancel', 'params': {'session_id': 7}},
                   reply('plugin:2', ACTIVE), request('metadata.resolve', 4, game_id=9), STOP,
                   command=('-c', HARNESS + 'process.suspend.assert_not_called()'))
        self.assertEqual(rows[4]['error']['code'], -32800)
        self.assertEqual(rows[5:], [reply(4, None), reply(99, {'ok': True})])

    def test_wrong_broker_id_and_invalid_pid(self):
        key = {'event': 'game.started', 'game_id': 9, 'session_id': 7}
        rows = run(INIT, request('job.run', pid=4, **key), request('job.run', pid=55555, **key),
                   reply('plugin:2', {}), STOP)
        self.assertEqual(rows[1]['error']['code'], -32602)
        self.assertEqual(rows[3]['error']['code'], -32603)
