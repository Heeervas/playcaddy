"""Local-first Xbox sync. All network and authentication go through the broker."""

import hashlib
import json

import windows
from catalog import PRODUCT, history, merge, metadata, valid
from rpc import Connection, Fault, Rejected, check_deadline, decode

PROVIDER = 'xbox-library'
HISTORY = {
    'titlehub': 'https://titlehub.xboxlive.com/users/me/titles/titlehistory/decoration/detail',
    'xbl.io': 'https://xbl.io/api/v2/player/titleHistory',
}
CATALOG = 'https://displaycatalog.mp.microsoft.com/v7.0/products?market=US&languages=en-US&bigIds='


class HttpError(Exception):
    def __init__(self, status_code, reason):
        super().__init__(reason)
        self.status_code = status_code
        self.reason = reason


def get(call, url, **options):
    response = call('http.request', {'url': url, 'method': 'GET', **options})
    status = response.get('status_code') if isinstance(response, dict) else None
    if type(status) is not int or not 100 <= status <= 599:
        raise HttpError(None, 'unavailable')
    if status in (401, 403):
        raise HttpError(status, 'auth_required')
    if status == 429:
        raise HttpError(status, 'rate_limited')
    if status >= 500:
        raise HttpError(status, 'server_error')
    if status != 200:
        raise HttpError(status, 'http_error')
    body = response.get('body')
    if isinstance(body, list):
        if any(type(n) is not int or not 0 <= n <= 255 for n in body):
            raise ValueError('Invalid bytes')
        body = bytes(body).decode('utf-8')
    return decode(body) if isinstance(body, str) else body


def ui(params):
    slot = params.get('slot')
    sync = {'id': 'xbox-library.sync', 'label': 'Refresh Xbox games'}
    if slot == 'settings.xbox-library':
        payload = {'actions': [{'id': 'xbox-library.sign-in', 'label': 'Sign in to Xbox'}, sync]}
        component = 'actions'
    elif slot == 'game.context_actions' and params.get('store') == PROVIDER:
        payload = {'actions': [sync]}
        component = 'actions'
    elif slot == 'game.badges' and params.get('store') == PROVIDER:
        payload = {'badges': ['Xbox']}
        component = 'badges'
    else:
        return None
    return {'slot': slot, 'component': component, 'payload': payload}


def propose(call, games):
    if not games:
        return
    patch = {'store': PROVIDER, 'games': games, 'mode': 'upsert'}
    raw = json.dumps(patch, sort_keys=True, separators=(',', ':')).encode('ascii')
    patch['idempotency_key'] = 'xbox-library:' + hashlib.sha256(raw).hexdigest()
    result = call('games.propose', patch)
    if not isinstance(result, dict) or result.get('ok') is not True:
        raise Fault(-32001, 'Proposal not acknowledged')


class XboxLibrary:
    def __init__(self, scan=windows.scan):
        self.scan = scan

    def cancel(self, params):
        # No state or background tasks between serial calls.
        pass

    def close(self):
        pass

    def sync(self, params, call):
        source = params.get('history', 'off')
        local = params.get('local', True)
        if type(local) is not bool or source not in ('off', *HISTORY):
            raise Fault(-32602, 'Invalid sync options')
        if 'job_id' in params and (type(params['job_id']) is not int or not 0 < params['job_id'] < 2**63):
            raise Fault(-32602, 'Invalid job')
        installed, failures = self.scan() if local else ([], 0)
        check_deadline(params)
        remote = []
        web = 'off'
        if source != 'off':
            try:
                # An Xbox credential must never be attached to a third-party host.
                if source == 'titlehub':
                    body = get(call, HISTORY[source], auth_provider=PROVIDER,
                               headers={'x-xbl-contract-version': '2'})
                else:
                    body = get(call, HISTORY[source], api_key_ref='xbl.io')
                remote = history(body)
                web = 'ok'
            except HttpError as exc:
                web = exc.reason
            except (Rejected, ValueError, RecursionError):
                web = 'unavailable'
        games = []
        if installed or remote:
            reply = call('games.query', {'store': PROVIDER})
            if not isinstance(reply, dict) or not isinstance(reply.get('games'), list):
                raise Fault(-32001, 'Missing Xbox inventory')
            games = merge(reply['games'], installed, remote)
            propose(call, games)
        report = {'proposed': len(games), 'local': local, 'local_errors': failures, 'history': web}
        if 'job_id' in params:
            status = 'partial' if failures or web not in ('off', 'ok') else 'complete'
            try:
                call('jobs.progress', {'job_id': params['job_id'], 'percent': 100, 'status': status})
            except Rejected:
                report['progress_delivered'] = False
        return report

    def handle(self, method, params, call):
        if method == 'ui.resolve':
            return ui(params)
        if method == 'metadata.resolve':
            product = params.get('product_id')
            if not valid(PRODUCT, product):
                raise Fault(-32602, 'Invalid product ID')
            product = product.upper()
            try:
                return metadata(get(call, CATALOG + product), product)
            except HttpError as exc:
                raise Fault(-32001, f'Catalog {exc.reason}') from None
            except (Rejected, ValueError, RecursionError):
                raise Fault(-32001, 'Catalog unavailable') from None
        if method == 'action.invoke':
            if params.get('action') == 'xbox-library.sign-in':
                result = call('auth.request', {'provider': PROVIDER,
                                              'redirect_uri': 'playcaddy://auth/xbox-library'})
                return {'ok': isinstance(result, dict) and result.get('ok') is True}
            if params.get('action') != 'xbox-library.sync':
                raise Fault(-32602, 'Unknown action')
        return self.sync(params, call)


if __name__ == '__main__':
    Connection(XboxLibrary()).run()
