import json
import os
from pathlib import Path
import sys
import unittest
from unittest.mock import Mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'src'))
from rpc import Connection, Fault
from windows import GameProcess, allowed_image
from worker import SAID, PlayState

KEY = {'pid': 12345678, 'game_id': 12, 'session_id': 22}
ROW = {**KEY, 'origin': 'playcaddy', 'launcher_pid': os.getppid(), 'created_100ns': '4294979641',
       'image_path': r'D:\Games\Example.exe'}


class Play(unittest.TestCase):
    def setUp(self):
        self.now = 0
        self.opener = Mock()
        self.process = self.opener.return_value
        self.call = Mock(return_value={'active': ROW})
        self.worker = PlayState(self.opener, lambda: self.now)
        self.addCleanup(self.worker.close)

    def job(self, event='game.started', **params):
        return self.worker.handle('job.run', {**KEY, 'event': event, **params}, self.call)

    def act(self, action, **params):
        return self.worker.handle('action.invoke', {'action_id': 'play-state.' + action, 'game_id': KEY['game_id'], 'job_id': 4,
                                                     'request_id': 'job-4', **params}, self.call)

    def test_rejects_non_game_and_unsafe_ids_before_query(self):
        for pid in (None, True, 3.14, 0, 4, -1, 2**32, '42', os.getpid(), os.getppid()):
            with self.subTest(pid=pid), self.assertRaises(Fault):
                self.job(pid=pid)
        self.call.assert_not_called()
        self.opener.assert_not_called()

    def test_registration_is_broker_owned(self):
        for patch in ({'pid': 99}, {'game_id': 1}, {'session_id': 1}, {'origin': 'other'},
                      {'launcher_pid': -1}, {'created_100ns': ''}, {'image_path': None},
                      {'created_100ns': '１２３４５'}):
            self.call.return_value = {'active': ROW | patch}
            with self.subTest(patch=patch), self.assertRaises(Fault):
                self.job(active=ROW)
        self.opener.assert_not_called()

    def test_without_a_session_nothing_is_offered_and_a_press_says_why(self):
        about = {'game_id': 12, 'now_s': 1}
        for slot in ('game.badges', 'game.context_actions'):
            self.assertIsNone(self.worker.handle('ui.resolve', {'slot': slot, **about}, self.call))
        rows = self.worker.handle('ui.resolve', {'slot': 'settings.play-state'}, self.call)['payload']['rows']
        self.assertEqual(rows, [{'label': 'Ahora mismo', 'value': 'Ningún juego en marcha'}])
        self.assertEqual(self.act('pause'), {'ok': False, 'code': 'no_session', 'error': SAID['no_session']})
        self.assertEqual(self.act('other')['error'], SAID['unknown_action'])
        self.call.assert_not_called()

    def test_rejects_system_launcher_and_wrong_image(self):
        path = ROW['image_path']
        self.assertTrue(allowed_image(path, path.upper(), r'C:\Windows'))
        system = r'C:\Windows\System32\service.exe'
        self.assertFalse(allowed_image(system, system, 'C:/Windows/'))
        for image, expected in [(path, 'wrong.exe'), (r'C:\Windows\System32\service.exe', None),
                                (r'D:\PlayCaddy.EXE', None)]:
            self.assertFalse(allowed_image(image, expected or image, r'C:\Windows'))

    def test_no_rebinding_or_arbitrary_pid_after_start(self):
        self.job()
        with self.assertRaises(Fault):
            self.job(pid=55)
        self.assertEqual(self.act('pause', game_id=5)['error'], SAID['no_session'])
        self.opener.assert_called_once_with(ROW)
        self.process.suspend.assert_not_called()

    def test_pid_reuse_or_revocation_prevents_suspend(self):
        self.job()
        for active in (ROW | {'created_100ns': '99999'}, None):
            self.call.return_value = {'active': active}
            self.assertEqual(self.act('pause')['error'], SAID['no_session'])
        self.process.suspend.assert_not_called()

    def test_fractional_overlapping_pauses_never_enter_ledger(self):
        self.job()
        self.now = 1_600_000_000
        self.act('pause')
        self.now += 3_000_000_000
        self.job('game.afk_changed', afk=True)
        self.now += 3_000_000_000
        self.act('resume')
        self.now += 5_000_000_000
        self.job('game.afk_changed', afk=False)
        self.now += 600_000_000
        final = self.job('game.stopped', job_id=33)
        self.assertEqual((final['active_s'], final['paused_s']), (2, 11))
        self.call.assert_called_with('jobs.progress', {'job_id': 33, 'percent': 100, 'status': 'Terminado'})
        self.process.close.assert_called_once()

    def test_stopped_totals_survive_passive_progress_failure(self):
        for code in (-32001, -32002, -32800):
            with self.subTest(code=code):
                self.call.side_effect = None
                self.job()
                self.now += 2_000_000_000
                self.job('game.afk_changed', afk=True)
                self.now += 3_000_000_000
                self.call.side_effect = Fault(code, 'Progress failed')
                result = self.job('game.stopped', job_id=33)
                self.assertEqual((result['status'], result['active_s'], result['paused_s']), ('Stopped', 2, 3))
                self.assertIs(result['progress_delivered'], False)
                self.assertIsNone(self.worker.session)

    def test_progress_protocol_error_is_not_silenced(self):
        self.job()
        self.call.side_effect = Fault(-32603, 'Invalid broker response')
        with self.assertRaisesRegex(Fault, 'Invalid broker response'):
            self.job('game.stopped', job_id=33)

    def test_boolean_cannot_select_game_one(self):
        self.call.return_value = {'active': ROW | {'game_id': 1}}
        self.job(game_id=1)
        for method in ('metadata.resolve', 'ui.resolve'):
            params = {'game_id': 1, 'slot': 'game.badges'}
            self.assertIsNotNone(self.worker.handle(method, params, self.call))
            self.assertIsNone(self.worker.handle(method, params | {'game_id': True}, self.call))

    def test_focus_and_manual_pause_are_independent(self):
        self.job(pause_on_blur=True)
        self.job('game.focus_changed', focused=False)
        self.act('pause')
        self.job('game.focus_changed', focused=True)
        self.process.resume.assert_not_called()
        self.act('resume')
        self.act('resume')
        self.process.suspend.assert_called_once()
        self.process.resume.assert_called_once()

    def test_hotkey_replay_background_and_ui(self):
        self.job()
        self.job('game.focus_changed', focused=False)
        self.assertFalse(self.act('hotkey', sequence=1)['suspended'])
        self.job('game.focus_changed', focused=True)
        self.act('hotkey', sequence=2)
        self.assertTrue(self.act('hotkey', sequence=2)['suspended'])
        self.assertEqual(self.worker.ui(dict(KEY, slot='game.badges'))['payload']['badges'],
                         [{'label': 'En pausa', 'tone': 'warning'}])
        actions = self.worker.ui(dict(KEY, slot='game.context_actions'))['payload']['actions']
        self.assertEqual(actions, [{'id': 'play-state.resume', 'label': 'Pausar el juego', 'on': True}])
        self.assertEqual([row['value'] for row in self.worker.rows()], ['En pausa', '0 min', '0 min'])
        self.assertIsNone(self.worker.ui({'game_id': 3, 'slot': 'game.badges'}))
        self.assertFalse(self.act('hotkey', sequence=3)['suspended'])
        actions = self.worker.ui(dict(KEY, slot='game.context_actions'))['payload']['actions']
        self.assertIn('"on": false', json.dumps(actions))
        self.assertTrue(self.act('hotkey')['suspended'])

    def test_failed_control_does_not_commit_state_or_lose_handle(self):
        self.job()
        self.process.suspend.side_effect = OSError
        self.assertEqual(self.act('pause')['error'], SAID['not_changed'])
        self.now += 2_000_000_000
        self.process.suspend.side_effect = None
        self.assertEqual(self.act('pause')['active_s'], 2)
        self.process.resume.side_effect = [OSError, None]
        with self.assertRaises(OSError):
            self.job('game.stopped')
        self.process.close.assert_not_called()
        self.assertTrue(self.worker.handle('metadata.resolve', KEY, self.call)['suspended'])
        self.worker.close()
        self.process.close.assert_called_once()

    def test_cancel_matching_session_or_eof_resumes_and_closes(self):
        self.job()
        self.assertTrue(self.act('pause')['ok'])
        self.worker.cancel({'session_id': 3})
        self.process.resume.assert_not_called()
        self.worker.cancel(KEY)
        self.process.resume.assert_called_once()
        self.process.close.assert_called_once()
        self.call.side_effect = None
        self.job()
        self.act('pause')
        conn = Connection(self.worker)
        conn.frame = Mock(side_effect=EOFError)
        conn.run()
        self.assertEqual(self.process.resume.call_count, 2)
        self.assertEqual(self.process.close.call_count, 2)


class WindowsAdapter(unittest.TestCase):
    def setUp(self):
        from unittest.mock import patch

        self.kernel = Mock()
        self.nt = Mock()
        self.kernel.OpenProcess.side_effect = [101, 202]
        self.kernel.WaitForSingleObject.return_value = 258
        self.kernel.GetWindowsDirectoryW.side_effect = self.directory
        self.kernel.GetProcessTimes.side_effect = self.times
        self.nt.NtSuspendProcess.return_value = self.nt.NtResumeProcess.return_value = 0
        self.enterContext(patch('windows.c.WinDLL', side_effect=[self.kernel, self.nt], create=True))
        platform = self.enterContext(patch('windows.os'))
        platform.name = 'nt'
        platform.getppid.return_value = ROW['launcher_pid']
        self.enterContext(patch('windows.image', side_effect=['PlayCaddy.exe', ROW['image_path']]))
        self.sid = self.enterContext(patch('windows.user_sid', return_value=b'user'))

    @staticmethod
    def directory(buf, length):
        buf.value = r'C:\Windows'
        return len(buf.value)

    @staticmethod
    def times(handle, created, *_):
        created._obj.dwHighDateTime = 1
        created._obj.dwLowDateTime = 12345
        return True

    def test_pins_handle_and_does_not_resume_a_reused_pid(self):
        process = GameProcess(ROW)
        process.suspend()
        self.nt.NtSuspendProcess.assert_called_once_with(process.handle)
        self.kernel.WaitForSingleObject.return_value = 0
        process.resume()
        self.nt.NtResumeProcess.assert_not_called()
        process.close()
        self.kernel.CloseHandle.assert_called_with(process.handle)

    def test_wrong_creation_time_closes_without_control(self):
        with self.assertRaises(OSError):
            GameProcess(ROW | {'created_100ns': '1'})
        self.assertEqual(self.kernel.CloseHandle.call_args.args[0].value, 101)
        self.nt.NtSuspendProcess.assert_not_called()

    def test_cross_user_process_rejected(self):
        self.sid.side_effect = [b'other', b'user']
        with self.assertRaises(OSError):
            GameProcess(ROW)
        self.kernel.GetProcessTimes.assert_not_called()
