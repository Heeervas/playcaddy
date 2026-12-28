"""Local-first Xbox sync. All network and authentication go through the broker."""

import hashlib
import json

import windows
from catalog import history, one_per_family
from rpc import Connection, Fault, Rejected, check_deadline, decode

PLUGIN = 'xbox-library'
SYNC = 'xbox-library.sync'
SIGN_IN = 'xbox-library.sign-in'
HISTORY = 'https://titlehub.xboxlive.com/users/me/titles/titlehistory/decoration/detail'
BATCH = 50
PAGE = 1500

# What he reads when something fails. The code is for the tests and whoever looks at the job.
SAID = {
    'nothing_found': 'No se encontraron juegos de Xbox instalados en este PC',
    'not_read': 'No se pudo leer qué juegos de Xbox hay instalados en este PC',
    'history_failed': 'Xbox no dio la lista de tus juegos, inténtalo más tarde',
    'library_unavailable': 'No se pudo leer tu biblioteca',
    'not_saved': 'No se pudieron guardar tus juegos de Xbox',
    'sign_in_failed': 'PlayCaddy no pudo abrir el inicio de sesión de Xbox',
    'unknown_action': 'Xbox no conoce esa acción',
}


def failure(code):
    return {'ok': False, 'code': code, 'error': SAID[code]}


def ask(call, method, params):
    """The reply of the app, or None when it refused."""
    try:
        reply = call(method, params)
    except Rejected:
        return None
    if not isinstance(reply, dict) or reply.get('ok') is False:
        return None
    return reply


def library(call):
    """Every Xbox game of the library: its id in the store, in lower case, and whether it is installed."""
    games = {}
    after = 0
    while True:
        page = ask(call, 'games.query', {'after_id': after, 'limit': PAGE, 'include_hidden': True,
                                         'fields': ['sources', 'is_installed']})
        if page is None or not isinstance(page.get('games'), list):
            return None
        for row in page['games']:
            after = row['id']
            if family := source_id(row):
                games[family.lower()] = row.get('is_installed') is True
        if not page.get('has_more') or not page['games']:
            return games


def source_id(game):
    """The id this store gave to the game, from the row the app sends."""
    if not isinstance(game, dict):
        return None
    for source in game.get('sources', []):
        if source.get('plugin_id') == PLUGIN:
            return source.get('store_game_id')
    return None


def played(call):
    """What his account played: the games, or None without an account; ValueError when Xbox did not answer."""
    reply = ask(call, 'auth.request', {'provider': PLUGIN, 'interactive': False})
    if reply is None or not isinstance(reply.get('handle'), str):
        return None
    response = ask(call, 'http.request', {'url': HISTORY, 'auth_handle': reply['handle'],
                                          'timeout_ms': 10000, 'max_response_bytes': 900000})
    if response is None or response.get('status_code') != 200 or not isinstance(response.get('body'), str):
        raise ValueError('No history')
    return history(decode(response['body']))


def propose(call, games, job):
    for start in range(0, len(games), BATCH):
        batch = games[start:start + BATCH]
        raw = json.dumps(batch, sort_keys=True).encode('ascii')
        key = f'{PLUGIN}:{job}:{hashlib.sha256(raw).hexdigest()}'
        if ask(call, 'games.propose', {'games': batch, 'idempotency_key': key}) is None:
            return False
    return True


def day(at):
    if not isinstance(at, str) or len(at) < 10:
        return 'Nunca'
    year, month, date = at[:10].split('-')
    return f'{date}/{month}/{year}'


def settings(call):
    reply = ask(call, 'kv.get', {'key': 'last'})
    last = reply.get('value') if reply else None
    last = last if isinstance(last, dict) else {}
    games = library(call) or {}
    return {'rows': [
        {'label': 'Cuenta de Xbox', 'value': 'Conectada' if last.get('account') else 'Sin conectar'},
        {'label': 'Última sincronización', 'value': day(last.get('at'))},
        {'label': 'Juegos en tu biblioteca, con los ocultos', 'value': str(len(games))},
        {'label': 'De ellos, instalados en este PC', 'value': str(sum(games.values()))},
    ]}


def ui(params, call):
    slot = params.get('slot')
    if slot == 'settings.xbox-library':
        component, payload = 'metadata-rows', settings(call)
    elif not source_id(params.get('game')):
        return None
    elif slot == 'game.badges':
        component, payload = 'badges', {'badges': [{'label': 'Xbox', 'tone': 'muted'}]}
    elif slot == 'game.context_actions':
        component = 'actions'
        payload = {'actions': [{'id': SYNC, 'label': 'Buscar los juegos de Xbox instalados en este PC'}]}
    else:
        return None
    return {'slot': slot, 'component': component, 'payload': payload}


class XboxLibrary:
    def __init__(self, scan=windows.scan):
        self.scan = scan

    def cancel(self, params):
        # No state or background tasks between serial calls.
        pass

    def close(self):
        pass

    def sync(self, params, call, pressed):
        """Everything only adds: what is missing or unreadable never means that a game is not installed."""
        job = params.get('job_id', 0)
        ask(call, 'jobs.progress', {'job_id': job, 'status': 'Buscando tus juegos de Xbox'})
        installed, failures = self.scan()
        check_deadline(params)
        remote, answered = None, True
        try:
            remote = played(call)
        except (ValueError, RecursionError):
            answered = False
        found = one_per_family([*installed, *(remote or [])])
        if found:
            known = library(call)
            if known is None:
                return failure('library_unavailable')
            games = []
            for family, game in found.items():
                if family in known:
                    # The name he already sees stays.
                    game.pop('name', None)
                elif 'name' not in game:
                    continue
                if len(game) > 1:
                    games.append(game)
            if not propose(call, games, job):
                return failure('not_saved')
        if not answered:
            return failure('history_failed')
        if failures and not installed:
            return failure('not_read')
        if pressed and not found:
            return failure('nothing_found')
        ask(call, 'kv.set', {'key': 'last', 'idempotency_key': f'last:{job}',
                             'value': {'at': params.get('generated_at'), 'account': remote is not None}})
        return {'ok': True, 'found': len(found), 'unreadable': failures}

    def handle(self, method, params, call):
        if method == 'ui.resolve':
            return ui(params, call)
        if method == 'metadata.resolve':
            return None
        if method == 'library.sync':
            return self.sync(params, call, False)
        if method == 'action.invoke' and params.get('action_id') == SYNC:
            return self.sync(params, call, True)
        if method == 'action.invoke' and params.get('action_id') == SIGN_IN:
            if ask(call, 'auth.request', {'provider': PLUGIN, 'flow': 'system_browser'}) is None:
                return failure('sign_in_failed')
            return {'ok': True}
        return failure('unknown_action')


if __name__ == '__main__':
    Connection(XboxLibrary()).run()
