"""Local-first Xbox sync. All network and authentication go through the broker."""

import hashlib
import json

import windows
from catalog import history, label, one_per_family, title_id, utc_time
from rpc import Connection, Fault, Rejected, check_deadline, decode

PLUGIN = 'xbox-library'
SYNC = 'xbox-library.sync'
HISTORY = 'https://titlehub.xboxlive.com/users/me/titles/titlehistory/decoration/detail'
STATS = 'https://userstats.xboxlive.com/batch'
ACHIEVEMENTS = 'https://achievements.xboxlive.com/users/me/achievements?titleId={}&maxItems=1000'
BATCH = 50
PAGE = 1500

# What he reads when something fails. The code is for the tests and whoever looks at the job.
SAID = {
    'nothing_found': 'No se encontraron juegos de Xbox instalados en este PC',
    'not_read': 'No se pudo leer qué juegos de Xbox hay instalados en este PC',
    'history_failed': 'Xbox no dio la lista de tus juegos, inténtalo más tarde',
    'library_unavailable': 'No se pudo leer tu biblioteca',
    'not_saved': 'No se pudieron guardar tus juegos de Xbox',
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
    """Map each lower-case Xbox store id to (Core game id, installed)."""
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
                games[family.lower()] = (row['id'], row.get('is_installed') is True)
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
    """Return history and its job-scoped handle; ValueError when Xbox did not answer."""
    reply = ask(call, 'auth.request', {'provider': PLUGIN, 'interactive': False})
    if reply is None or not isinstance(reply.get('handle'), str):
        return None, None
    request = {'auth_handle': reply['handle'], 'timeout_ms': 10000, 'max_response_bytes': 900000}
    response = ask(call, 'http.request', dict(request, url=HISTORY + ',achievement,gamepass,scid'))
    # The larger projection can exceed the broker frame or be unsupported. Don't retry a rate limit.
    if response is None or response.get('status_code') in (400, 404, 413):
        response = ask(call, 'http.request', dict(request, url=HISTORY))
    if response is None or response.get('status_code') != 200 or not isinstance(response.get('body'), str):
        raise ValueError('No history')
    return history(decode(response['body'])), reply['handle']


def optional(call, handle, url, **options):
    reply = ask(call, 'http.request', {'url': url, 'auth_handle': handle, 'timeout_ms': 3000,
                                       'max_response_bytes': 450000, **options})
    if not reply or reply.get('status_code') != 200 or not isinstance(reply.get('body'), str):
        return None
    try:
        body = decode(reply['body'])
    except (ValueError, RecursionError):
        return None
    return body if isinstance(body, dict) else None


def records(items):
    if isinstance(items, list):
        for item in items:
            if isinstance(item, dict):
                yield item


def add_minutes(call, handle, games):
    # At most ten small POSTs. Even a full batch of 64-character scids fits in 8 KiB.
    titles = {game['title_id']: game for game in games}
    ids = list(titles)[:500]
    for start in range(0, len(ids), BATCH):
        batch = ids[start:start + BATCH]
        stats = []
        for tid in batch:
            stat = {'name': 'MinutesPlayed', 'titleid': tid}
            if scid := titles[tid].get('scid'):
                stat['scid'] = scid
            stats.append(stat)
        body = json.dumps({'arrangebyfield': 'xuid', 'xuids': ['me'], 'stats': stats}, separators=(',', ':'))
        data = optional(call, handle, STATS, method='POST', body=body)
        if not data:
            break
        for group in records(data.get('statlistscollection')):
            for stat in records(group.get('stats')):
                tid = title_id(stat.get('titleid'))
                value = stat.get('value')
                if tid not in batch or stat.get('name', 'MinutesPlayed') != 'MinutesPlayed':
                    continue
                if isinstance(value, str) and value.isascii() and value.isdigit() and len(value) <= 8:
                    value = int(value)
                if type(value) is int and 0 < value <= 52560000:
                    titles[tid]['playtime_baseline_s'] = value * 60


def achievement(tid, item):
    key = item.get('id')
    if type(key) not in (str, int) or not label(str(key)) or item.get('isRevoked') is True:
        return None
    unlocked = item.get('progressState') == 'Achieved'
    row = {'key': f'{tid}:{key}', 'unlocked': unlocked}
    if name := label(item.get('name')):
        row['name'] = name
    if type(item.get('isSecret')) is bool:
        row['hidden'] = item['isSecret']
    description = item.get('description') if unlocked else item.get('lockedDescription') or item.get('description')
    if isinstance(description, str) and len(description) <= 2048:
        row['description'] = description
    progress = item.get('progression')
    if unlocked and isinstance(progress, dict):
        stamp = progress.get('timeUnlocked')
        if utc_time(stamp) and stamp.startswith('20'):
            row['unlocked_at'] = stamp
    for asset in records(item.get('mediaAssets')):
        url = asset.get('url')
        if isinstance(url, str) and url.startswith('https://') and len(url) <= 2048:
            row['unlocked_icon'] = url
            break
    return row


def achievements(call, handle, remote, ids, job):
    recent = sorted(remote, key=lambda game: game.get('last_activity', ''), reverse=True)
    asked = set()
    for game in recent:
        tid = game['title_id']
        game_id = ids.get(game['family'].lower())
        if not game_id or tid in asked:
            continue
        if len(asked) >= 15:
            break
        asked.add(tid)
        data = optional(call, handle, ACHIEVEMENTS.format(tid))
        if data is None:
            break
        rows = [row for item in records(data.get('achievements')) if (row := achievement(tid, item))]
        if rows:
            params = {'game_id': game_id, 'provider': 'xbox', 'achievements': rows}
            raw = json.dumps(params, sort_keys=True).encode('ascii')
            if len(raw) < 900000 and len(rows) <= 2000:
                params['idempotency_key'] = f'achievements:{job}:{hashlib.sha256(raw).hexdigest()}'
                ask(call, 'achievements.upsert', params)


def propose(call, games, job, ids):
    for start in range(0, len(games), BATCH):
        batch = games[start:start + BATCH]
        raw = json.dumps(batch, sort_keys=True).encode('ascii')
        key = f'{PLUGIN}:{job}:{hashlib.sha256(raw).hexdigest()}'
        reply = ask(call, 'games.propose', {'games': batch, 'idempotency_key': key})
        if reply is None:
            return False
        # Core drops excluded games from the response, so a shorter list is not positional.
        accepted = reply.get('game_ids', [reply.get('game_id')])
        if isinstance(accepted, list) and len(accepted) == len(batch):
            for game, game_id in zip(batch, accepted):
                if type(game_id) is int and game_id > 0:
                    ids[game['store_game_id'].lower()] = game_id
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
    account = [{'label': 'Cuenta de Xbox', 'value': 'Conectada'}] if last.get('account') else []
    return {'rows': account + [
        {'label': 'Última actualización', 'value': day(last.get('at'))},
        {'label': 'Juegos en tu biblioteca, con los ocultos', 'value': str(len(games))},
        {'label': 'De ellos, instalados en este PC', 'value': str(sum(installed for _, installed in games.values()))},
    ]}


def ui(params, call):
    slot = params.get('slot')
    if slot == 'settings.xbox-library':
        component, payload = 'metadata-rows', settings(call)
    elif not source_id(params.get('game')):
        return None
    elif slot == 'game.badges':
        component, payload = 'badges', {'badges': [{'label': 'Xbox', 'tone': 'muted'}]}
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
        remote, handle, answered = None, None, True
        if params.get('sync_web_api') is not False:
            try:
                remote, handle = played(call)
            except (ValueError, RecursionError):
                answered = False
        if remote:
            add_minutes(call, handle, remote)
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
            ids = {family: game_id for family, (game_id, _) in known.items()}
            if not propose(call, games, job, ids):
                return failure('not_saved')
            if remote:
                achievements(call, handle, remote, ids, job)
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
        return failure('unknown_action')


if __name__ == '__main__':
    Connection(XboxLibrary()).run()
