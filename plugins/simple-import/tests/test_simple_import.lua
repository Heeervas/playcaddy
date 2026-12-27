-- Run after src/main.lua in the same chunk (no file access in the sandbox).
-- run_test(n) runs one test, so each gets a full step budget like a real call.
local tests, passed, calls, store, file, denied, clicks = {}, 0, nil, nil, nil, nil, 0

function host_call(method, raw)
    local p = decode(raw)
    calls[method] = calls[method] or {}
    table.insert(calls[method], p)
    if denied and denied(method, p) then error('rejected') end
    if method == 'kv.get' then return encode({value = store[p.key]}) end
    if method == 'kv.set' then store[p.key] = p.value end
    if method == 'fs.read' then
        assert(p.scope == 'simple-import' and p.op == 'read_file')
        return encode({content = file})
    end
    return '{"ok":true}'
end

local function test(name, fn) tests[#tests + 1] = {name, fn} end

function run_test(n)
    if not tests[n] then return nil end
    calls, store, denied = {}, {}, nil
    tests[n][2]()
    assert(not calls['http.request'] and not calls['launch.request'] and not calls['tool.run'])
    passed = passed + 1
    print('ok - ' .. tests[n][1])
    return passed
end

-- Queue an import, then run its jobs until none is left.
local function import(content, format, path)
    clicks = clicks + 1
    calls['games.propose'], calls['jobs.enqueue'] = {}, {}
    local queued = decode(action_invoke(encode({action = 'simple-import.import', content = content, format = format,
        path = path, request_id = 'click' .. clicks})))
    if not queued.ok then return queued end
    local result, i = nil, 0
    while calls['jobs.enqueue'][i + 1] do
        i = i + 1
        result = decode(job_run(encode(calls['jobs.enqueue'][i])))
    end
    return result, calls['games.propose'], i
end

test('import a quoted CSV with every column', function()
    assert(decode(initialize('{}')).protocol == 1 and library_sync('{}') == 'null')
    assert(metadata_resolve('{}') == 'null' and decode(shutdown('{}')).ok)
    file = '\239\187\191Title,Platform,Source,Install Dir,Executable,Play URI,Tags,playtime_minutes,Extra\r\n'
        .. '"Quest, ""Deluxe""",PC,Disc,D:\\Games\\Quest\\,bin/quest.exe,steam://rungameid/5,"RPG;Co-op;rpg",90,x\r\n\r\n'
    local result, list = import(nil, nil, 'lists/games.csv')
    local game = list[1]
    assert(result.ok and result.proposed == 1 and result.rows == 1 and #list == 1)
    assert(game.name == 'Quest, "Deluxe"' and game.source_name == 'Disc' and game.playtime_baseline_s == 5400)
    assert(game.install_directory == 'D:\\Games\\Quest' and game.is_installed and #game.tags == 2)
    assert(game.actions[1].path == 'steam://rungameid/5' and game.actions[2].path == '{InstallDir}\\bin\\quest.exe')
end)

test('import plain titles, JSON lines and JSON arrays', function()
    local result, list = import('Alpha\n\n{"title":"Beta","tags":["a"],"platform":null}\r\nGamma', 'lines')
    assert(result.proposed == 3 and list[2].name == 'Beta' and list[2].tags[1] == 'a')
    assert(list[1].is_installed == nil and list[1].preserve_local_install_state and list[1].actions == nil)
    result, list = import(' [ {"title":"A","playtime_minutes":5} , {"name":"B"} ] \n', 'json')
    assert(result.ok and list[1].playtime_baseline_s == 300 and list[2].name == 'B')
    assert(import('[]', 'json').ok)
end)

test('case, trademarks and spacing do not create duplicates, punctuation does', function()
    local result, list = import('Portal™ 2\nPORTAL  2\nC\nC++', 'lines')
    assert(result.duplicates == 1 and #list == 3 and list[2].store_game_id ~= list[3].store_game_id)
    result = import('title,platform\nDoom,PC\nDoom,Switch\n', 'csv')
    assert(result.proposed == 2 and result.duplicates == 0)
end)

test('write keys are stable for retries, new for edits, and never collide', function()
    local _, first = import('title,platform,source\na/1:b,c,\n', 'csv')
    local _, again = import('title,platform,source\na/1:b,c,\n', 'csv')
    local _, other = import('title,platform,source\na,1:b/c,\n', 'csv')
    local _, edited = import('title,platform,source,playtime\na/1:b,c,,5\n', 'csv')
    assert(first[1].idempotency_key == again[1].idempotency_key)
    assert(first[1].store_game_id ~= other[1].store_game_id)
    assert(first[1].store_game_id == edited[1].store_game_id and first[1].idempotency_key ~= edited[1].idempotency_key)
end)

test('refuse shells, scripts, traversal, streams and command lines', function()
    for _, path in ipairs({'C:\\Windows\\System32\\cmd.exe', 'C:/x/PowerShell.EXE', 'C:\\x\\cmd .exe', 'C:\\x\\run.bat',
        'C:\\x\\a.lnk', 'C:\\x\\..\\a.exe', '\\\\server\\a.exe', '\\\\?\\C:\\a.exe', 'C:\\a.txt:b.exe', 'C:a.exe',
        'C:\\a.exe -x', 'C:\\a&b.exe', 'C:\\python.exe', 'C:\\a.exe.', 'C:\\a\27.exe', '%x|.exe'}) do
        local _, reason = normalize({title = 'x', executable = path})
        assert(reason == 'unsafe_executable', path)
    end
    assert(select(2, normalize({title = 'x', executable = 'a.exe'})) == 'missing_install_dir')
    assert(select(2, normalize({title = 'x', install_dir = 'Games'})) == 'unsafe_install_dir')
    assert(normalize({title = 'x', executable = 'C:\\Games\\cmdr.exe'}).program == 'C:\\Games\\cmdr.exe')
end)

test('refuse unknown schemes and shell characters in URIs', function()
    for _, uri in ipairs({'file:///C:/a.exe', 'javascript:alert(1)', 'https://example.com', 'playcaddy://auth/x',
        'steam:', 'steam://run/5 -x', 'steam://run/5&calc', 'steam://run/5?a&&b', 'steam://run/5;x', 'C:\\a.exe'}) do
        assert(select(2, normalize({title = 'x', play_uri = uri})) == 'unsafe_uri', uri)
    end
    assert(normalize({title = 'x', play_uri = 'com.epicgames.launcher://apps/a%3Ab?action=launch&silent=true'}))
end)

test('bad rows are counted and explained without stopping the list', function()
    local result, list = import('title,playtime,tags\nGood,1,\n,2,\nBad,1.5,\n"Two\nlines",1,\nOk,3,a,b\nLast,,\n', 'csv')
    assert(result.rejected == 4 and #list == 2 and result.notes[1] == 'row 2: invalid_title')
    assert(result.notes[2] == 'row 3: invalid_playtime' and result.notes[4] == 'row 5: extra_columns')
    result = import('[{"title":"A"},5,false,{"title":7}]', 'json')
    assert(result.proposed == 1 and result.rejected == 3)
end)

test('a broken file stops with an error and keeps what was already accepted', function()
    local result = import('title\nA\n"B', 'csv')
    assert(result.error == 'malformed_csv' and result.proposed == 1)
    for _, text in ipairs({'[{"title":"A"},]', '[{"title":"A"}', '[{"title":"A"}] x', '[{"title":"A","title":"B"}]'}) do
        assert(import(text, 'json').error == 'malformed_json', text)
    end
    assert(import('{}', 'json').error == 'expected_json_array')
    assert(import('name,title\nA,B\n', 'csv').error == 'duplicate_column')
    assert(import('game\nA\n', 'csv').error == 'missing_title_column')
end)

test('long lists continue in new jobs and still find earlier duplicates', function()
    local titles = {}
    for i = 1, 24 do titles[i] = 'Game ' .. i end
    file = table.concat(titles, '\n') .. '\nGAME 1'
    local result, list, jobs = import(nil, nil, 'games.txt')
    assert(jobs == 3 and #list == 24 and result.duplicates == 1 and result.rows == 25)
    assert(calls['jobs.enqueue'][1].idempotency_key ~= calls['jobs.enqueue'][2].idempotency_key)
    assert(store.last_import.proposed == 24)
    file = file .. ' edited'
    assert(decode(job_run(encode(calls['jobs.enqueue'][2]))).error == 'file_changed')
end)

test('Core refusing proposals is reported, never counted as imported', function()
    denied = function(method) return method == 'games.propose' end
    assert(import('A\nB', 'lines').error == 'proposal_failed' and store.last_import == nil)
    denied = function(method, p) return method == 'games.propose' and p.name == 'A' end
    local result = import('A\nB', 'lines')
    assert(not result.ok and result.proposed == 1 and result.failed == 1)
    denied = function(method) return method == 'fs.read' end
    assert(import(nil, nil, 'games.csv').error == 'read_failed')
end)

test('requests need a click id, a safe path and a known format', function()
    assert(decode(action_invoke('{"action":"simple-import.import","content":"A","format":"lines"}')).error == 'missing_request_id')
    for _, path in ipairs({'../games.csv', 'C:\\games.csv', '\\\\s\\games.csv', '/games.csv'}) do
        assert(import(nil, nil, path).error == 'invalid_path', path)
    end
    assert(import(nil, nil, 'games.exe').error == 'unknown_format' and import(nil, 'csv').error == 'missing_list')
    assert(import(('x'):rep(9000), 'lines').error == 'content_too_large' and #calls['jobs.enqueue'] == 0)
    assert(decode(ui_resolve('{"slot":"settings.simple-import"}')).payload.rows[3].value == 'Never')
end)

-- Plain Lua has io and no step budget, so it can run the whole suite at once.
if io then
    for n in ipairs(tests) do run_test(n) end
    print('simple-import: ' .. passed .. ' passed')
end
