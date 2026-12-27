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

    def test_all_methods_and_nested_broker_calls(self):
        product = '9N0123456789'
        catalog = {'Products': [{'ProductId': product, 'LocalizedProperties': [{'ProductTitle': 'Sky'}]}]}
        rows = run(INIT, request('library.sync', 2, local=False),
                   request('metadata.resolve', 3, product_id=product),
                   reply('plugin:1', {'status_code': 200, 'body': json.dumps(catalog)}),
                   request('action.invoke', 4, action='xbox-library.sign-in'),
                   reply('plugin:2', {'ok': True, 'token': 'private'}),
                   request('job.run', 5, local=False, history='titlehub', job_id=33),
                   reply('plugin:3', {'status_code': 200, 'body': {'titles': [{'name': 'Sky', 'titleId': 5}]}}),
                   reply('plugin:4', {'games': []}), reply('plugin:5', {'ok': True}), reply('plugin:6', {}),
                   request('ui.resolve', 6, slot='settings.xbox-library'), STOP)
        self.assertEqual(rows[1]['result']['proposed'], 0)
        self.assertTrue(rows[2]['params']['url'].endswith(product))
        self.assertEqual(rows[3], reply(3, {'product_id': product, 'name': 'Sky'}))
        self.assertEqual(rows[4], request('auth.request', 'plugin:2', provider='xbox-library',
                                          redirect_uri='playcaddy://auth/xbox-library'))
        self.assertEqual(rows[5], reply(4, {'ok': True}))
        self.assertEqual([r['method'] for r in rows[6:10]],
                         ['http.request', 'games.query', 'games.propose', 'jobs.progress'])
        self.assertTrue(rows[6]['params']['url'].startswith('https://titlehub.xboxlive.com/'))
        self.assertEqual(rows[6]['params']['auth_provider'], 'xbox-library')
        self.assertNotIn('installed', rows[8]['params']['games'][0])
        self.assertEqual(rows[10]['result']['proposed'], 1)
        self.assertEqual(rows[11]['result']['component'], 'actions')
        self.assertEqual(rows[12], reply(99, {'ok': True}))

    def test_mismatched_correlation_never_proposes(self):
        rows = run(INIT, request('library.sync', local=False, history='xbl.io'),
                   reply('plugin:9', {}), STOP)
        self.assertTrue(rows[1]['params']['url'].startswith('https://xbl.io/'))
        self.assertNotIn('auth_provider', rows[1]['params'])
        self.assertEqual(rows[1]['params']['api_key_ref'], 'xbl.io')
        self.assertEqual(rows[2]['error']['code'], -32603)
        self.assertEqual(rows[3], reply(99, {'ok': True}))

    def test_in_flight_cancel_drains_reply_before_next_request(self):
        rows = run(INIT, request('library.sync', 7, local=False, history='titlehub'),
                   {'jsonrpc': '2.0', 'method': 'cancel', 'params': {'id': 7}},
                   reply('plugin:1', {'status_code': 200, 'body': {'titles': [{'titleId': 5, 'name': 'Sky'}]}}),
                   STOP)
        self.assertEqual(rows[2]['error']['code'], -32800)
        self.assertEqual(rows[3], reply(99, {'ok': True}))
