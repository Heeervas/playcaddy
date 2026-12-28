"""Run the Steam plugins' Lua tests in Blood's pkg/lua under the real host limits.

    export BLOOD_CC=/path/to/clang
    python3 tasks/wave-7/plugin_lua_tests.py            unit tests and largest cases
    python3 tasks/wave-7/plugin_lua_tests.py --measure  what each case needs, as failed asserts

The largest cases and the plugins' own tests run in core/plugins; steam_host_tests.blood
runs both plugins inside the app (tests/integration). Runs natively: these cases are too large for Blood's own VM engine. Works on a temporary
copy, because pkg/lua is only reachable from core/plugins, and takes the
shared suite lock, so only one `blood` runs at a time.
"""
import fcntl
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[2]
STORES = pathlib.Path.home() / ".cache/playcaddy-test-stores"
UNIT = {"steam-library": "test_steam_library.lua", "steamgriddb": "test_steamgriddb.lua"}
# Case: plugin and stress_prepare arguments.
CASES = {
    "20 installed and 68 owned": ("steam-library", "20, 68"),
    "100 installed and 1000 owned": ("steam-library", "100, 1000"),
    "1670 owned": ("steam-library", "0, 1670"),
    "270 installed": ("steam-library", "270, 0"),
    "three full artwork lists": ("steamgriddb", "1"),
    "batch of 12 games": ("steamgriddb", "12"),
}
# Fixtures and unit tests may spend more than one plugin call; the cases may not.
WIDE = "    h.vm.set_limits(lua.Limits { max_steps: 262_144_000, max_mem_bytes: 262_144_000, max_depth: 64 })\n"
HOST = "    h.vm.set_limits(lua.Limits { max_steps: MAX_CALL_STEPS, max_mem_bytes: 16_777_216, max_depth: 64 })\n"
HELPERS = """namespace playcaddy.plugins
priv fn failure(result: Result<lua.Value, lua.Error>) -> str {
    match result { .Ok(_) => "", .Err(e) => e.message.clone() }
}
priv fn outcome(mut h: Host, name: str) -> str {
    let message = failure(try h.vm.call(name, []))
    h.vm.collect()
    message
}
/// The smallest limit, in thousands, that `name` finishes in.
priv fn need(mut h: Host, name: str, memory: bool) -> u64 {
    let low: u64 = 0
    let high: u64 = 262_144
    while low + 1 < high {
        let middle = (low + high) / 2
        h.vm.set_limits(lua.Limits {
            max_steps: if memory { 262_144_000 } else { middle * 1000 },
            max_mem_bytes: if memory { middle * 1000 } else { 262_144_000 },
            max_depth: 64,
        })
        if outcome(mut h, name) == "" { high = middle } else { low = middle }
    }
    high
}
"""


def lua(text):
    return f'r######"{text}"######'


def test(name, plugin, script, body):
    path = ROOT / "plugins" / plugin
    return f'''test "steam {name}" {{
    let manifest = parse_manifest({lua((path / "plugin.toml").read_text())})?
    let h = open_host(manifest, {lua((path / "src/main.lua").read_text())}, MAX_CALL_STEPS)?
{WIDE}    let loaded = failure(try h.vm.eval({lua((path / "tests" / script).read_text())}))
    assert loaded == ""
{body}}}
'''


def case(name, measure):
    plugin, arguments = CASES[name]
    body = f'''    let _ = h.vm.eval("function prepare() SIZE = tostring(stress_prepare({arguments})) end")?
    assert outcome(mut h, "prepare") == ""
'''
    if measure:
        body += '''    let size = h.vm.get_global("SIZE")?.to_str() ?? ""
    let steps = need(mut h, "stress_run", false)
    let memory = need(mut h, "stress_run", true)
    assert "reply $size bytes, $steps thousand steps, $memory KB" == ""
'''
    else:
        body += HOST + '    assert outcome(mut h, "stress_run") == ""\n'
    return test("limits " + name, plugin, "stress.lua", body)


def host_tests():
    """steam_host_tests.blood with the plugins and the importer's own Steam id filled in."""
    text = pathlib.Path(__file__).with_name("steam_host_tests.blood").read_text()
    importer = (ROOT / "importer/PlayCaddy.Import.Tests/SyntheticPlaynite.cs").read_text()
    text = text.replace("@GUID@", re.search(r'SteamPlugin = Guid.Parse\("([^"]+)"\)', importer).group(1))
    for name, plugin in (("STEAM", "steam-library"), ("SGDB", "steamgriddb")):
        path = ROOT / "plugins" / plugin
        text = text.replace(f"@{name}_MANIFEST@", lua((path / "plugin.toml").read_text()))
        text = text.replace(f"@{name}_SOURCE@", lua((path / "src/main.lua").read_text()))
    return text


def main():
    measure = "--measure" in sys.argv
    tests = [case(name, measure) for name in CASES]
    if not measure:
        tests += [test("unit " + plugin, plugin, script, "") for plugin, script in UNIT.items()]
        tests.append(test("endless script stops", "steam-library", "stress.lua",
                          HOST + '    assert outcome(mut h, "stress_endless") == "script exceeded maximum execution steps"\n'))
    if not os.environ.get("BLOOD_CC"):
        sys.exit("set BLOOD_CC to a clang")
    with tempfile.TemporaryDirectory(prefix="playcaddy-lua-") as copy, open(STORES / "suite.lock", "w") as lock:
        for name in ("core", "ui", "tests"):
            shutil.copytree(ROOT / name, pathlib.Path(copy, name))
        for name in ("workspace.blood", "package.lock"):
            shutil.copy(ROOT / name, copy)
        pathlib.Path(copy, "core/plugins/steam_lua_tests.blood").write_text(HELPERS + "".join(tests))
        packages = ["core/plugins"]
        if not measure:
            pathlib.Path(copy, "tests/integration/steam_host_tests.blood").write_text(host_tests())
            packages.append("tests/integration")
        fcntl.flock(lock, fcntl.LOCK_EX)
        return subprocess.run(
            [os.path.expanduser("~/.local/blood/blood"), "--db", str(STORES / "steam-lua-native"), "test",
             *packages, "-k", "steam ", "--engine", "native", "--timeout", "280"],
            cwd=copy).returncode


sys.exit(main())
