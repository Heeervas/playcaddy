"""Read-only current-user WinRT package inventory and Gaming Services records."""

from pathlib import Path

from catalog import MAX_XML, manifest_games, registry_game

ROOT = r'SOFTWARE\Microsoft\GamingServices\PackageRepository\Root'
FIELDS = ('PackageFamilyName', 'ApplicationId', 'AppId', 'ApplicationUserModelId',
          'AppUserModelId', 'TitleId', 'StoreId', 'DisplayName')


def read_installation(winreg, key):
    row = {}
    for field in FIELDS:
        try:
            value, kind = winreg.QueryValueEx(key, field)
        except FileNotFoundError:
            continue
        if kind in (winreg.REG_SZ, winreg.REG_DWORD):
            row[field] = value
    return row


def installations():
    import winreg

    access = winreg.KEY_READ | winreg.KEY_WOW64_64KEY
    with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, ROOT, 0, access) as root:
        for i in range(winreg.QueryInfoKey(root)[0]):
            try:
                with winreg.OpenKey(root, winreg.EnumKey(root, i), 0, access) as key:
                    row = read_installation(winreg, key)
            except OSError:
                # Count the unreadable installation, never a partially read row.
                row = None
            yield row


def packages():
    from winrt.runtime import ApartmentType, init_apartment, uninit_apartment
    from winrt.windows.management.deployment import PackageManager

    init_apartment(ApartmentType.MULTI_THREADED)
    try:
        manager = PackageManager()
        for package in manager.find_packages_by_user_security_id(''):
            if not package.is_framework and not package.is_resource_package:
                yield package
    finally:
        uninit_apartment()


def read_xml(path):
    with path.open('rb') as stream:
        return stream.read(MAX_XML + 1)


def local_key(game):
    family, separator, app = game['store_id'].partition('!')
    return family.lower() + separator + app


def add_manifest(games, game):
    key = local_key(game)
    existing = games.get(key, {})
    if tid := game.get('title_id'):
        # Fold the weaker identity before history counts local aliases.
        existing = games.pop(f'title:{tid}', {}) | existing
    if 'name' in existing and game['name'] == game['family'].split('_')[0]:
        game['name'] = existing['name']
    games[key] = existing | game


def scan(registry=installations, inventory=packages):
    games = {}
    registered = set()
    failures = 0
    try:
        for row in registry():
            if row is None:
                failures += 1
                continue
            if isinstance(row.get('PackageFamilyName'), str):
                registered.add(row['PackageFamilyName'].lower())
            try:
                game = registry_game(row)
                games[local_key(game)] = game
                if 'family' in game:
                    registered.add(game['family'].lower())
            except ValueError:
                failures += 1
    except (ImportError, OSError):
        failures += 1
    try:
        for package in inventory():
            try:
                family = package.id.family_name
                path = Path(package.installed_path)
                if not isinstance(family, str) or not path.is_absolute():
                    raise ValueError('Invalid package family or install location')
                try:
                    config = read_xml(path / 'MicrosoftGame.config')
                except FileNotFoundError:
                    config = None
                for game in manifest_games(read_xml(path / 'AppxManifest.xml'), family,
                                           package.display_name, config, family.lower() in registered):
                    add_manifest(games, game | {'directory': str(path)})
            except (OSError, ValueError, RuntimeError):
                failures += 1
    except (ImportError, OSError, RuntimeError):
        failures += 1
    return list(games.values()), failures
