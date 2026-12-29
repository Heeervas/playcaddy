"""Normalize source identities. Only local records may supply launch actions."""

from datetime import datetime, timezone
import re
from xml.etree import ElementTree as ET

MAX_XML = 1_048_576
FAMILY = re.compile(r'[A-Za-z0-9][A-Za-z0-9.-]{1,49}_[A-Za-z0-9]{13}')
APP = re.compile(r'[A-Za-z][A-Za-z0-9.-]{0,63}')
PRODUCT = re.compile(r'[A-Za-z0-9]{12}')


def valid(pattern, value):
    return isinstance(value, str) and '..' not in value and pattern.fullmatch(value) is not None


def title_id(value):
    if type(value) not in (int, str) or not re.fullmatch('[0-9]{1,10}', str(value)):
        return None
    if 0 < int(value) < 2**32:
        return str(int(value))
    return None


def label(value):
    if (isinstance(value, str) and value.isprintable() and 0 < len(value) <= 256
            and not value.strip().lower().startswith('ms-resource:')):
        return value.strip()
    return ''


def local_game(name, family, app, title=None, product=None):
    if not valid(FAMILY, family) or not valid(APP, app):
        raise ValueError('Unsafe application identity')
    aumid = f'{family}!{app}'
    game = {'store': 'xbox-library', 'store_id': aumid, 'family': family,
            'name': label(name) or family.split('_')[0], 'installed': True,
            'launch': {'program': 'explorer.exe', 'args': [f'shell:AppsFolder\\{aumid}']}}
    if tid := title_id(title):
        game['title_id'] = tid
    if valid(PRODUCT, product):
        game['product_id'] = product.upper()
    return game


def registry_game(row):
    # Never use an installation path, command line or URI from the registry.
    aumid = row.get('ApplicationUserModelId', row.get('AppUserModelId', ''))
    if not isinstance(aumid, str):
        raise ValueError('Invalid application identity')
    pfn, separator, app_id = aumid.partition('!')
    family = row.get('PackageFamilyName', pfn)
    app = row.get('ApplicationId', row.get('AppId', app_id))
    if aumid and (not separator or not isinstance(family, str)
                  or family.lower() != pfn.lower() or app != app_id):
        raise ValueError('Conflicting application identity')
    title = title_id(row.get('TitleId'))
    if family or app:
        return local_game(row.get('DisplayName'), family, app, title, row.get('StoreId'))
    name = label(row.get('DisplayName'))
    if title and name:
        game = {'store': 'xbox-library', 'store_id': f'title:{title}', 'title_id': title,
                'name': name, 'installed': True, 'launch': {'uri': f'ms-xbl-{int(title):08x}://'}}
        if valid(PRODUCT, row.get('StoreId')):
            game['product_id'] = row['StoreId'].upper()
        return game
    raise ValueError('Incomplete installation')


def xml_root(data):
    if len(data) > MAX_XML:
        raise ValueError('Manifest too large')
    encoding = 'utf-16' if data.startswith((b'\xff\xfe', b'\xfe\xff')) else 'utf-8-sig'
    text = data.decode(encoding)
    if '<!DOCTYPE' in text or '\0' in text:
        raise ValueError('Unsafe XML')
    try:
        return ET.fromstring(text)
    except ET.ParseError as exc:
        raise ValueError('Malformed manifest') from exc


def manifest_games(data, family, display_name='', config=None, registered=False):
    root = xml_root(data)
    identity = root.find('./{*}Identity')
    if (not valid(FAMILY, family) or identity is None
            or identity.get('Name') != family.split('_')[0]):
        raise ValueError('Package mismatch')
    marker = any(node.get('Category', '').lower() in ('windows.gameexplorer', 'windows.game')
                 or node.get('Name', '').lower() == 'xboxlive'
                 or re.fullmatch('ms-xbl-[0-9a-f]{1,10}', node.get('Name', '').lower())
                 for node in root.iter())
    if not (registered or config or marker or root.findtext('./{*}Properties/{*}Category') == 'Game'):
        return []
    title = product = None
    if config:
        game = xml_root(config)
        product = game.findtext('./{*}StoreId')
        raw = game.findtext('./{*}TitleId', '')
        if re.fullmatch('[0-9a-fA-F]{1,8}', raw):
            title = int(raw, 16)  # MicrosoftGame.config uses hexadecimal
    name = label(display_name) or root.findtext('./{*}Properties/{*}DisplayName')
    games = []
    for node in root.findall('./{*}Applications/{*}Application'):
        visual = node.find('./{*}VisualElements')
        if visual is not None and visual.get('AppListEntry') == 'none':
            continue
        caption = label(visual.get('DisplayName')) if visual is not None else ''
        games.append(local_game(caption or name, family, node.get('Id'), title, product))
    return games


def utc_time(value):
    if not isinstance(value, str) or len(value) > 40:
        return None
    try:
        played = datetime.fromisoformat(value)
        if played.tzinfo is None:
            return None
        return played.astimezone(timezone.utc).isoformat()
    except (ValueError, OverflowError):
        return None


def history(body):
    if not isinstance(body, dict) or not isinstance(body.get('titles'), list):
        raise ValueError('Invalid history')
    games = []
    for row in body['titles']:
        if not isinstance(row, dict) or row.get('type', 'Game') != 'Game':
            continue
        devices = row.get('devices')
        if 'devices' in row and (not isinstance(devices, list) or 'PC' not in devices):
            continue
        tid = title_id(row.get('titleId'))
        name = label(row.get('name'))
        if not tid or not name or not valid(FAMILY, row.get('pfn')):
            continue
        game = {'store': 'xbox-library', 'store_id': f'title:{tid}', 'title_id': tid,
                'name': name, 'family': row['pfn']}
        game_pass = row.get('gamePass')
        if isinstance(game_pass, dict) and game_pass.get('isGamePass') is True:
            game['game_pass'] = True
        scid = row.get('serviceConfigId') or row.get('scid')
        if isinstance(scid, str) and re.fullmatch('[a-zA-Z0-9-]{1,64}', scid):
            game['scid'] = scid
        details = row.get('titleHistory')
        if isinstance(details, dict) and (played := utc_time(details.get('lastTimePlayed'))):
            game['last_activity'] = played
        if valid(PRODUCT, row.get('productId')):
            game['product_id'] = row['productId'].upper()
        games.append(game)
    return games


def one_per_family(rows):
    """What the app can keep: its Xbox games carry the package family name, one game for each.

    A registry row that only has a title id is left out: no imported game carries it, so it could only add
    one that is already there.
    """
    games = {}
    for row in rows:
        family = row.get('family')
        if not family:
            continue
        # The registry and Windows may write the same family in different case.
        game = games.setdefault(family.lower(), {'store_game_id': family})
        name = row['name']
        if name != family.split('_')[0]:
            game.setdefault('name', name)
        # History dates are normalized to UTC, even when two titles share a family.
        if row.get('last_activity', '') > game.get('last_activity', ''):
            game['last_activity'] = row['last_activity']
        if row.get('game_pass'):
            game['more_features'] = ['Game Pass']
        if seconds := row.get('playtime_baseline_s'):
            # Two title ids can share a family. Their playtime can overlap.
            game['playtime_baseline_s'] = max(game.get('playtime_baseline_s', 0), seconds)
        if row.get('installed'):
            game['is_installed'] = True
        if row.get('directory'):
            game['install_directory'] = row['directory']
    return games
