"""One active launch per worker, with monotonic union-of-pauses accounting."""

import os
import time

from rpc import Connection, Fault
from windows import GameProcess


def require(condition):
    if not condition:
        raise Fault(-32602, 'Invalid session or action')


def positive(value):
    return type(value) is int and 0 < value < 2**63


def identity(params):
    game = params.get('game_id')
    session = params.get('session_id')
    pid = params.get('pid')
    require(positive(game) and positive(session))
    require(type(pid) is int and 4 < pid < 2**32 and pid not in (os.getpid(), os.getppid()))
    return {'game_id': game, 'session_id': session, 'pid': pid}


def registration(key, call):
    reply = call('sessions.query', {'game_id': key['game_id'], 'active_only': True})
    row = reply.get('active') if isinstance(reply, dict) else None
    if not isinstance(row, dict) or identity(row) != key:
        raise Fault(-32003, 'Unregistered process')
    require(row.get('origin') == 'playcaddy' and positive(row.get('launcher_pid'))
            and row['launcher_pid'] == os.getppid())
    require(isinstance(row.get('image_path'), str) and row['image_path'])
    created = row.get('created_100ns')
    require(isinstance(created, str) and created.isascii() and created.isdigit())
    return row


class Session:
    def __init__(self, key, row, process, clock, auto):
        self.key = key
        self.created = row['created_100ns']
        self.process = process
        self.clock = clock
        self.last = clock()
        self.active_ns = self.paused_ns = 0
        self.manual = self.afk = False
        self.focused = True
        self.auto = auto
        self.sequence = 0

    @property
    def suspended(self):
        return self.manual or (self.auto and not self.focused)

    def snapshot(self):
        now = max(self.last, self.clock())
        paused = self.suspended or self.afk
        if paused:
            self.paused_ns += now - self.last
        else:
            self.active_ns += now - self.last
        self.last = now
        return {**self.key, 'active_s': self.active_ns // 10**9, 'paused_s': self.paused_ns // 10**9,
                'status': 'Paused' if paused else 'Active', 'suspended': self.suspended,
                'afk': self.afk, 'focused': self.focused}

    def change(self, event, params, call):
        manual, focused, afk = self.manual, self.focused, self.afk
        sequence = self.sequence
        if event == 'game.focus_changed':
            focused = params.get('focused')
            require(type(focused) is bool)
        elif event == 'game.afk_changed':
            afk = params.get('afk')
            require(type(afk) is bool)
        elif event == 'play-state.hotkey':
            sequence = params.get('sequence')
            require(positive(sequence))
            if sequence <= self.sequence:
                return self.snapshot()
            # Ignore a background key unless it releases our own manual pause.
            if focused or manual:
                manual = not manual
        else:
            require(event in ('play-state.pause', 'play-state.resume'))
            manual = event == 'play-state.pause'
        suspend = manual or (self.auto and not focused)
        if suspend != self.suspended:
            if suspend:
                # Refuse stale sessions even if the original process is still alive.
                row = registration(self.key, call)
                require(row['created_100ns'] == self.created)
                self.process.suspend()
            else:
                self.process.resume()
        self.snapshot()
        self.manual, self.focused, self.afk = manual, focused, afk
        self.sequence = sequence
        return self.snapshot()

    def close(self):
        if self.suspended:
            self.process.resume()
            self.manual = self.auto = False
        self.process.close()


class PlayState:
    def __init__(self, opener=GameProcess, clock=time.monotonic_ns):
        self.opener = opener
        self.clock = clock
        self.session = None

    def close(self):
        if self.session:
            self.session.close()
            self.session = None

    def cancel(self, params):
        if (self.session and positive(params.get('session_id'))
                and params['session_id'] == self.session.key['session_id']):
            self.close()
            return True
        return False

    def matches_game(self, params):
        game = params.get('game_id')
        return positive(game) and self.session is not None and game == self.session.key['game_id']

    def ui(self, params):
        slot = params.get('slot')
        if slot == 'settings.play-state':
            component = 'metadata-rows'
            payload = {'rows': [{'label': 'Global pause shortcut', 'value': 'PlayCaddy hotkeys'},
                                {'label': 'AFK time', 'value': 'Excluded from playtime'}]}
        elif not self.matches_game(params):
            return None
        elif slot == 'game.badges':
            component = 'badges'
            payload = {'badges': [self.session.snapshot()['status']]}
        elif slot == 'game.context_actions':
            component = 'actions'
            verb = 'resume' if self.session.manual else 'pause'
            payload = {'actions': [{'id': f'play-state.{verb}', 'label': f'{verb.title()} game process'}]}
        else:
            return None
        return {'slot': slot, 'component': component, 'payload': payload}

    def handle(self, method, params, call):
        if method == 'ui.resolve':
            return self.ui(params)
        if method == 'library.sync':
            return {'games': []}
        if method == 'metadata.resolve':
            if self.matches_game(params):
                return self.session.snapshot()
            return None
        key = identity(params)
        if 'job_id' in params:
            require(positive(params['job_id']))
        if method == 'action.invoke':
            event = params.get('action')
            require(event in ('play-state.pause', 'play-state.resume', 'play-state.hotkey'))
        else:
            event = params.get('event')
            require(event in ('game.started', 'game.stopped', 'game.focus_changed', 'game.afk_changed'))
        if event == 'game.started':
            auto = params.get('pause_on_blur', False)
            require(type(auto) is bool and not self.session)
            row = registration(key, call)
            self.session = Session(key, row, self.opener(row), self.clock, auto)
            result = self.session.snapshot()
        else:
            require(self.session and self.session.key == key)
            if event == 'game.stopped':
                result = self.session.snapshot()
                self.close()
                result.update(status='Stopped', suspended=False)
            else:
                result = self.session.change(event, params, call)
        if 'job_id' in params:
            try:
                call('jobs.progress', {**result, 'job_id': params['job_id'], 'percent': 100})
            except Fault as exc:
                # The transition is committed. Only a synchronized failure is passive.
                if exc.code not in (-32001, -32002, -32800):
                    raise
                result['progress_delivered'] = False
        return result


if __name__ == '__main__':
    Connection(PlayState()).run()
