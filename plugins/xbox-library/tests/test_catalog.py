import json
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import MagicMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'src'))
from catalog import MAX_XML, history, local_game, manifest_games, one_per_family, registry_game
from rpc import Rejected
from windows import scan
from worker import SAID, XboxLibrary

FAMILY = 'Studio.Sky_123456789abcd'
PRODUCT = '9N0123456789'
XML = b'''<Package xmlns="urn:test" xmlns:uap="urn:visual">
<Identity Name="Studio.Sky"/><Properties><DisplayName>Sky</DisplayName></Properties>
<Applications>
<Application Id="Game"><uap:VisualElements DisplayName="ms-resource:name"/></Application>
<Application Id="Helper"><uap:VisualElements AppListEntry="none"/></Application>
</Applications></Package>'''
CONFIG = b'<Game><TitleId>000000FF</TitleId><StoreId>9N0123456789</StoreId></Game>'
WEB = {'titles': [{'name': 'Sky', 'type': 'Game', 'titleId': '255', 'pfn': FAMILY,
                   'devices': ['XboxOne', 'PC'], 'titleHistory': {'lastTimePlayed': '2026-01-03T10:00:00Z'},
                   'installed': False, 'launch': {'program': 'evil.exe'}}]}
REG = {'DisplayName': 'Sky', 'ApplicationUserModelId': FAMILY + '!Game', 'TitleId': 255}


class Catalog(unittest.TestCase):
    def package(self, name, xml=XML, config=None):
        tmp = self.enterContext(tempfile.TemporaryDirectory(dir=Path(__file__).parent))
        (Path(tmp) / 'AppxManifest.xml').write_bytes(xml)
        if config is not None:
            (Path(tmp) / 'MicrosoftGame.config').write_bytes(config)
        return SimpleNamespace(installed_path=tmp, display_name=name, id=SimpleNamespace(family_name=FAMILY))

    def test_scanner_combines_namespaced_manifest_and_gaming_services(self):
        package = self.package('Sky', config=CONFIG)
        games, errors = scan(lambda: [REG], lambda: [package])
        self.assertEqual((len(games), errors), (1, 0))
        self.assertEqual(games[0]['title_id'], '255')
        self.assertEqual(games[0]['product_id'], PRODUCT)
        self.assertEqual(games[0]['launch'], {'program': 'explorer.exe',
                                             'args': [f'shell:AppsFolder\\{FAMILY}!Game']})

    def test_title_only_install_folds_into_winrt_before_titlehub_merge(self):
        row = {'TitleId': 255, 'DisplayName': 'Registry Sky', 'StoreId': PRODUCT.lower()}
        package = self.package('', XML.replace(b'>Sky<', b'>  ms-resource:sky<'),
                               b'<Game><TitleId>FF</TitleId></Game>')
        games, errors = scan(lambda: [row], lambda: [package])
        self.assertEqual((len(games), errors), (1, 0))
        self.assertEqual(games[0]['name'], 'Registry Sky')
        self.assertEqual(games[0]['store_id'], FAMILY + '!Game')

    def test_unreadable_subkeys_do_not_hide_later_case_variant_package(self):
        reg = MagicMock()
        reg.QueryInfoKey.return_value = (3, 0, 0)
        bad = MagicMock()
        reg.OpenKey.side_effect = [MagicMock(), PermissionError(), bad, MagicMock()]
        row = {'PackageFamilyName': FAMILY.lower(), 'ApplicationId': 'Game', 'TitleId': 255}

        def query(key, field):
            if key is bad.__enter__.return_value:
                raise OSError
            if field not in row:
                raise FileNotFoundError
            return row[field], reg.REG_DWORD if field == 'TitleId' else reg.REG_SZ

        reg.QueryValueEx.side_effect = query
        package = self.package('WinRT Sky')
        with patch.dict(sys.modules, winreg=reg):
            games, errors = scan(inventory=lambda: [package])
        self.assertEqual((len(games), errors), (1, 2))
        self.assertEqual((games[0]['name'], games[0]['title_id']), ('WinRT Sky', '255'))

    def test_non_game_and_hidden_apps_filtered(self):
        self.assertEqual(manifest_games(XML, FAMILY), [])
        game_xml = XML.replace(b'<Properties>', b'<Properties><Category>Game</Category>')
        games = manifest_games(game_xml, FAMILY)
        self.assertEqual([game['name'] for game in games], ['Sky'])

    def test_manifest_validation_before_launch(self):
        for data in (XML.replace(b'Studio.Sky', b'other'), XML.replace(b'Id="Game"', b'Id="x /q"'),
                     b'<!DOCTYPE x>' + XML, b' ' * (MAX_XML + 1), b'<malformed>'):
            with self.assertRaises(ValueError):
                manifest_games(data, FAMILY, registered=True)
        for family in ('../shell', FAMILY + ' /c', FAMILY + '!X', FAMILY + '\n'):
            with self.assertRaises(ValueError):
                local_game('Sky', family, 'Game')

    def test_registry_only_reconstructs_known_descriptors(self):
        game = registry_game({'TitleId': 255, 'DisplayName': 'Sky', 'Uri': 'file:///evil',
                              'StoreId': PRODUCT.lower()})
        self.assertEqual(game['launch'], {'uri': 'ms-xbl-000000ff://'})
        self.assertEqual(game['product_id'], PRODUCT)
        self.assertNotIn('product_id', registry_game({'TitleId': 1, 'DisplayName': 'Sky', 'StoreId': '!'}))
        for bad in ('1://evil', -1, True, 2**32, '0', None):
            with self.assertRaises(ValueError):
                registry_game({'TitleId': bad, 'DisplayName': 'Sky'})
        with self.assertRaises(ValueError):
            registry_game(REG | {'ApplicationUserModelId': FAMILY + '!App;calc'})

    def test_partial_scan_keeps_valid_rows(self):
        def inaccessible():
            raise PermissionError

        games, failures = scan(lambda: [{}, REG], inaccessible)
        self.assertEqual(failures, 2)
        self.assertEqual(games[0]['store_id'], FAMILY + '!Game')

    def test_history_never_supplies_local_state_or_actions(self):
        data = WEB['titles'] + [None, {'titleId': '1;2', 'name': 'bad', 'pfn': FAMILY}]
        self.assertEqual(history({'titles': data}), [{'store': 'xbox-library', 'store_id': 'title:255',
                                                      'title_id': '255', 'family': FAMILY, 'name': 'Sky',
                                                      'last_activity': '2026-01-03T10:00:00+00:00'}])

    def test_only_pc_games_with_a_valid_family_survive_titlehub_filters(self):
        game = WEB['titles'][0]
        for fields in ({'devices': ['XboxOne']}, {'devices': []}, {'devices': 'PC'}, {'devices': None},
                       {'type': 'App'}, {'type': None}, {'pfn': 'invalid'}):
            with self.subTest(fields=fields):
                self.assertEqual(history({'titles': [game | fields]}), [])

    def test_legacy_history_needs_neither_device_metadata_nor_a_timestamp(self):
        game = {'titleId': 255, 'name': 'Sky', 'pfn': FAMILY}
        for details in (None, {}, {'lastTimePlayed': 'invalid'}):
            rows = history({'titles': [game | {'titleHistory': details}]})
            self.assertEqual(one_per_family(rows)[FAMILY.lower()], {'store_game_id': FAMILY, 'name': 'Sky'})

    def test_every_app_and_source_of_a_family_is_one_game(self):
        two = [local_game('Sky', FAMILY.upper(), app) for app in ('One', 'Two')]
        older = WEB['titles'][0] | {'titleId': '256', 'titleHistory': {'lastTimePlayed': '2026-01-03T11:00:00+02:00'}}
        games = one_per_family([*two, *history(WEB), *history({'titles': [older]})])
        self.assertEqual(list(games.values()), [{'store_game_id': FAMILY.upper(), 'name': 'Sky', 'is_installed': True,
                                                'last_activity': '2026-01-03T10:00:00+00:00'}])
        title_only = registry_game({'TitleId': 255, 'DisplayName': 'Sky'})
        self.assertEqual(one_per_family([title_only]), {})


class App:
    """The app with the messages of plugin-v1.md."""

    def __init__(self, games=(), refused=(), web=None):
        self.games = [{'id': i + 1, 'is_installed': installed, 'sources': [
            {'game_id': i + 1, 'plugin_id': plugin, 'store_game_id': store_id}]}
            for i, (plugin, store_id, installed) in enumerate(games)]
        self.refused = refused
        self.web = web
        self.kv = {}
        self.calls = []

    def __call__(self, method, params):
        self.calls.append((method, params))
        if method in self.refused:
            raise Rejected()
        if method == 'games.query':
            rows = [row for row in self.games if row['id'] > params['after_id']]
            return {'games': rows[:1], 'has_more': len(rows) > 1}
        if method == 'auth.request':
            if self.web is None:
                raise Rejected()
            return {'ok': True, 'handle': 'word'}
        if method == 'http.request':
            assert params['auth_handle'] == 'word'
            return self.web
        if method == 'kv.get':
            return {'value': self.kv.get(params['key'])}
        if method == 'kv.set':
            self.kv[params['key']] = params['value']
        return {'ok': True, 'accepted': True}

    def proposed(self):
        return [row for method, params in self.calls if method == 'games.propose' for row in params['games']]


def work(**more):
    return {'job_id': 4, 'request_id': 'job-4', 'now_s': 1798452000, 'generated_at': '2026-12-28T10:00:00Z', **more}


PRESS = work(kind='action.invoke', action_id='xbox-library.sync')


class Sync(unittest.TestCase):
    def test_the_real_inventory_becomes_what_the_app_reads(self):
        """A row as scan() gives it, without a product, about a game imported from Playnite."""
        tmp = self.enterContext(tempfile.TemporaryDirectory(dir=Path(__file__).parent))
        (Path(tmp) / 'AppxManifest.xml').write_bytes(XML)
        package = SimpleNamespace(installed_path=tmp, display_name='Sky', id=SimpleNamespace(family_name=FAMILY))
        plugin = XboxLibrary(lambda: scan(lambda: [REG], lambda: [package]))
        app = App([('steam-library', '1', True), ('xbox-library', FAMILY.lower(), False)])
        self.assertTrue(plugin.handle('action.invoke', PRESS, app)['ok'])
        self.assertEqual(app.proposed(), [{'store_game_id': FAMILY, 'is_installed': True, 'install_directory': tmp}])
        app = App()
        plugin.handle('library.sync', work(), app)
        self.assertEqual(app.proposed()[0]['name'], 'Sky')

    def test_a_new_game_without_a_real_name_is_not_added(self):
        app = App()
        plugin = XboxLibrary(lambda: ([local_game('', FAMILY, 'Game')], 0))
        self.assertTrue(plugin.handle('library.sync', work(), app)['ok'])
        self.assertEqual(app.proposed(), [])

    def test_the_account_adds_games_and_never_says_not_installed(self):
        app = App(web={'status_code': 200, 'body': json.dumps(WEB)})
        plugin = XboxLibrary(lambda: ([], 0))
        self.assertTrue(plugin.handle('library.sync', work(), app)['ok'])
        self.assertEqual(app.proposed(), [{'store_game_id': FAMILY, 'name': 'Sky',
                                           'last_activity': '2026-01-03T10:00:00+00:00'}])
        self.assertTrue(app.kv['last']['account'])

    def test_stats_and_achievements_use_title_ids_not_batch_positions(self):
        titles = [dict(WEB['titles'][0], titleId=i, pfn=f'Studio.Game{i}_123456789abcd',
                       serviceConfigId='demo', gamePass={'isGamePass': i == 1}) for i in range(1, 106)]
        for status in (200, 401, 503):
            app = App(web={'status_code': 200, 'body': json.dumps({'titles': titles})})
            batches, lookups, saved = [], [], []

            def broker(method, params):
                if method == 'games.propose':
                    app(method, params)
                    ids = [1000 + int(g['store_game_id'].split('_')[0].removeprefix('Studio.Game'))
                           for g in params['games']]
                    return {'ok': True, 'game_ids': ids}
                if method == 'achievements.upsert':
                    saved.append(params)
                if method == 'http.request':
                    self.assertEqual(params['auth_handle'], 'word')
                    url = params['url']
                    if url == 'https://userstats.xboxlive.com/batch':
                        self.assertEqual(params['method'], 'POST')
                        self.assertLessEqual(len(params['body']), 8192)
                        body = json.loads(params['body'])
                        self.assertEqual(body['xuids'], ['me'])
                        batches.append(body['stats'])
                        stats = [{'titleid': '2', 'value': '0'}, {'titleid': '1', 'value': '17'}]
                        return {'status_code': status, 'body': json.dumps({'statlistscollection': [{'stats': stats}]})}
                    if url.startswith('https://achievements.xboxlive.com/'):
                        lookups.append(url)
                        row = {'id': '5', 'name': 'Win', 'progressState': 'Achieved',
                               'progression': {'timeUnlocked': '2025-01-02T03:04:05Z'}}
                        return {'status_code': status, 'body': json.dumps({'achievements': [row]})}
                    self.assertTrue(url.endswith('/decoration/detail,achievement,gamepass,scid'))
                return app(method, params)

            self.assertTrue(XboxLibrary(lambda: ([], 0)).handle('library.sync', work(), broker)['ok'])
            first, second = app.proposed()[:2]
            self.assertEqual(first['more_features'], ['Game Pass'])
            self.assertNotIn('more_features', second)
            self.assertNotIn('playtime_baseline_s', second)
            self.assertNotIn('owned', first)
            if status == 200:
                self.assertEqual(sum(map(len, batches)), 105)
                self.assertGreater(len(batches), 1)
                self.assertEqual(batches[0][0], {'titleid': '1', 'name': 'MinutesPlayed', 'scid': 'demo'})
                self.assertEqual(first['playtime_baseline_s'], 1020)
                self.assertEqual(len(lookups), 15)
                self.assertEqual(lookups[0], 'https://achievements.xboxlive.com/users/me/achievements?titleId=1&maxItems=1000')
                self.assertEqual(saved[0]['game_id'], 1001)
                self.assertTrue(saved[0]['achievements'][0]['unlocked'])
                self.assertEqual(saved[0]['achievements'][0]['unlocked_at'], '2025-01-02T03:04:05Z')
            else:
                self.assertNotIn('playtime_baseline_s', first)
                self.assertEqual(saved, [])

    def test_optional_refusals_and_short_proposal_receipts_never_shift_progress(self):
        titles = [WEB['titles'][0], dict(WEB['titles'][0], titleId=256, pfn='Studio.Other_123456789abcd')]
        for excluded in (True, False):
            app = App(web={'status_code': 200, 'body': json.dumps({'titles': titles})}, refused=['achievements.upsert'])
            looked_up = []

            def broker(method, params):
                if method == 'http.request':
                    if 'userstats.' in params['url']:
                        raise Rejected()
                    if 'achievements.' in params['url']:
                        looked_up.append(params['url'])
                        return {'status_code': 200, 'body': '{"achievements":[{"id":"1","progressState":"Achieved"}]}'}
                reply = app(method, params)
                if method == 'games.propose':
                    return {'ok': True, 'game_id': 9} if excluded else {'ok': True, 'game_ids': [8, 9]}
                return reply

            self.assertTrue(XboxLibrary(lambda: ([], 0)).handle('action.invoke', PRESS, broker)['ok'])
            self.assertEqual(len(app.proposed()), 2)
            self.assertEqual(len(looked_up), 0 if excluded else 2)
            self.assertTrue(all('playtime_baseline_s' not in game for game in app.proposed()))

    def test_oversized_decorations_fall_back_to_plain_history(self):
        app = App(web={'status_code': 200, 'body': json.dumps(WEB)})

        def broker(method, params):
            if method == 'http.request' and not params['url'].endswith('/decoration/detail'):
                raise Rejected()
            return app(method, params)

        plugin = XboxLibrary(lambda: ([], 0))
        self.assertTrue(plugin.handle('library.sync', work(), broker)['ok'])
        self.assertEqual(app.proposed()[0]['store_game_id'], FAMILY)
        local = App(web=app.web)
        self.assertTrue(plugin.handle('library.sync', work(sync_web_api=False), local)['ok'])
        self.assertNotIn('auth.request', [method for method, _ in local.calls])

    def test_failures_are_said_and_keep_what_was_found(self):
        local = [local_game('Sky', FAMILY, 'Game')]
        for scanned, app, code in [
                (([], 1), App(), 'not_read'),
                (([], 0), App(), 'nothing_found'),
                ((local, 0), App(web={'status_code': 429, 'body': ''}), 'history_failed'),
                ((local, 0), App(web={'status_code': 200, 'body': 'bad json'}), 'history_failed'),
                ((local, 0), App(refused=['games.query']), 'library_unavailable'),
                ((local, 0), App(refused=['games.propose']), 'not_saved')]:
            with self.subTest(code=code):
                result = XboxLibrary(lambda: scanned).handle('action.invoke', PRESS, app)
                self.assertEqual((result['ok'], result['error']), (False, SAID[code]))
                if code == 'history_failed':
                    self.assertEqual(len(app.proposed()), 1)

    def test_a_background_sync_with_nothing_to_find_is_no_failure(self):
        self.assertTrue(XboxLibrary(lambda: ([], 0)).handle('library.sync', work(), App())['ok'])

    def test_many_games_go_in_batches_the_app_accepts(self):
        rows = [local_game('Sky', f'Studio.Sky{i}_123456789abcd', 'Game') for i in range(120)]
        app = App()
        XboxLibrary(lambda: (rows, 0)).handle('library.sync', work(), app)
        sizes = [len(params['games']) for method, params in app.calls if method == 'games.propose']
        keys = {params['idempotency_key'] for method, params in app.calls if method == 'games.propose'}
        self.assertEqual((sizes, len(keys)), ([50, 50, 20], 3))

    def test_unknown_actions(self):
        plugin = XboxLibrary(lambda: ([], 0))
        for action in ('exec', 'xbox-library.sign-in'):
            result = plugin.handle('action.invoke', work(action_id=action), App())
            self.assertEqual(result['error'], SAID['unknown_action'])


class Ui(unittest.TestCase):
    def ask(self, slot, app=None, **about):
        return XboxLibrary().handle('ui.resolve', {'slot': slot, 'now_s': 1, **about}, app or App())

    def test_only_games_of_this_store_get_a_badge_and_none_a_button(self):
        def about(plugin):
            source = {'game_id': 7, 'plugin_id': plugin, 'store_game_id': FAMILY}
            return {'game_id': 7, 'game': {'id': 7, 'sources': [source]}}

        self.assertEqual(self.ask('game.badges', **about('xbox-library'))['payload'],
                         {'badges': [{'label': 'Xbox', 'tone': 'muted'}]})
        self.assertIsNone(self.ask('game.context_actions', **about('xbox-library')))
        self.assertIsNone(self.ask('game.badges', **about('steam-library')))
        self.assertIsNone(self.ask('game.badges', game_id=7))

    def test_settings_say_account_last_sync_and_how_many(self):
        app = App([('xbox-library', FAMILY, True), ('xbox-library', 'Other_123456789abcd', False), ('steam-library', '1', True)])
        for account, first in [(False, []), (True, ['Conectada'])]:
            app.kv['last'] = {'at': '2026-12-28T10:00:00Z', 'account': account}
            values = [row['value'] for row in self.ask('settings.xbox-library', app)['payload']['rows']]
            self.assertEqual(values, first + ['28/12/2026', '2', '1'])
