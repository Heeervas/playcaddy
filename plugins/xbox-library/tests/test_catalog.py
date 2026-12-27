import json
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import MagicMock, Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'src'))
from catalog import MAX_XML, history, local_game, manifest_games, merge, registry_game
from rpc import Fault, Rejected
from windows import scan
from worker import XboxLibrary, ui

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
        merged = merge([], games, history(WEB))
        self.assertEqual([g['store_id'] for g in merged], [FAMILY + '!Game'])
        self.assertEqual(merged[0]['product_id'], PRODUCT)
        self.assertEqual(merged[0]['launch']['program'], 'explorer.exe')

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
        data = WEB['titles'] + [None, {'titleId': 1, 'name': 'App', 'type': 'App'},
                                {'titleId': '1;2', 'name': 'bad'}]
        self.assertEqual(history({'titles': data}), [{'store': 'xbox-library', 'store_id': 'title:255',
                                                      'title_id': '255', 'family': FAMILY, 'name': 'Sky'}])

    def test_identity_survives_web_then_local_and_duplicate_history(self):
        web = history(WEB)
        local = registry_game(REG)
        games = merge(web, [local], web * 2)
        self.assertEqual(len(games), 1)
        self.assertEqual(games[0]['store_id'], 'title:255')
        self.assertTrue(games[0]['installed'])
        self.assertEqual(games[0]['launch'], local['launch'])
        self.assertEqual(merge([], [local], web)[0]['store_id'], local['store_id'])

    def test_same_family_multiple_app_ids_do_not_collapse(self):
        a, b = [local_game('Sky', FAMILY, app) for app in ('One', 'Two')]
        self.assertEqual(merge([], [a, b], []), [a, b])
        self.assertEqual(len(merge(history(WEB), [a, b], [])), 2)


class Sync(unittest.TestCase):
    def test_web_only_or_degraded_keeps_previous_install_and_omits_launch(self):
        previous = registry_game(REG)
        for local in (False, True):
            scanner = Mock(return_value=([], 1))
            call = Mock(side_effect=[{'status_code': 200, 'body': list(json.dumps(WEB).encode())},
                                     {'games': [previous]}, {'ok': True}])
            result = XboxLibrary(scanner).sync({'local': local, 'history': 'titlehub'}, call)
            self.assertEqual(result['local_errors'], int(local))
            self.assertEqual(scanner.called, local)
            row = call.call_args.args[1]['games'][0]
            self.assertEqual(row['store_id'], previous['store_id'])
            self.assertTrue(row['installed'])
            self.assertNotIn('launch', row)

    def test_http_failure_preserves_local_and_writes_are_content_keyed(self):
        keys = []
        for response, name, reason in [(Rejected(), 'Sky', 'unavailable'),
                                       ({'status_code': 403}, 'Sky', 'auth_required'),
                                       ({'status_code': 200, 'body': 'bad json'}, 'Other', 'unavailable')]:
            call = Mock(side_effect=[response, {'games': []}, {'ok': True}])
            plugin = XboxLibrary(lambda: ([registry_game(REG | {'DisplayName': name})], 0))
            result = plugin.handle('action.invoke', {'action': 'xbox-library.sync', 'history': 'xbl.io'}, call)
            self.assertEqual(result['history'], reason)
            patch = call.call_args.args[1]
            self.assertTrue(patch['games'][0]['installed'])
            keys.append(patch['idempotency_key'])
        self.assertEqual(keys[0], keys[1])
        self.assertNotEqual(keys[1], keys[2])

    def test_http_status_survives_history_and_catalog_failures(self):
        plugin = XboxLibrary(lambda: ([registry_game(REG)], 0))
        for status, reason in [(429, 'rate_limited'), (503, 'server_error'), (401, 'auth_required'),
                               (403, 'auth_required'), (404, 'http_error'), (None, 'unavailable')]:
            response = {'status_code': status}
            with self.subTest(status=status, method='sync'):
                call = Mock(side_effect=[response, {'games': []}, {'ok': True}, {}])
                report = plugin.sync({'history': 'titlehub', 'job_id': 3}, call)
                self.assertEqual((report['history'], report['proposed']), (reason, 1))
                self.assertEqual(call.call_args.args[1]['status'], 'partial')
            with self.subTest(status=status, method='metadata.resolve'):
                with self.assertRaisesRegex(Fault, reason) as error:
                    plugin.handle('metadata.resolve', {'product_id': PRODUCT}, Mock(return_value=response))
                self.assertEqual(error.exception.code, -32001)

    def test_failed_inventory_never_proposes_empty_replacement(self):
        call = Mock()
        report = XboxLibrary(lambda: ([], 1)).sync({}, call)
        call.assert_not_called()
        self.assertEqual(report['proposed'], 0)
        self.assertEqual(report['local_errors'], 1)

    def test_broker_must_acknowledge_proposal(self):
        call = Mock(side_effect=[{'games': []}, {'ok': False}])
        with self.assertRaisesRegex(Fault, 'not acknowledged'):
            XboxLibrary(lambda: ([registry_game(REG)], 0)).sync({}, call)

    def test_rejects_bad_options_before_broker_or_scan(self):
        scan, call = Mock(), Mock()
        for method, params in [('metadata.resolve', {'product_id': PRODUCT + '&extra=x'}),
                               ('library.sync', {'history': 'http://example.org'}),
                               ('job.run', {'job_id': 2**63}),
                               ('job.run', {'local': 'false'}), ('action.invoke', {'action': 'exec'})]:
            with self.assertRaises(Fault):
                XboxLibrary(scan).handle(method, params, call)
        call.assert_not_called()
        scan.assert_not_called()

    def test_badges_and_actions_scoped_to_store(self):
        for slot, component in [('game.badges', 'badges'), ('game.context_actions', 'actions')]:
            self.assertIsNone(ui({'slot': slot, 'store': 'other'}))
            self.assertEqual(ui({'slot': slot, 'store': 'xbox-library'})['component'], component)
