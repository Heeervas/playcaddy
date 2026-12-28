-- Run after src/main.lua in the same chunk (no file access in the sandbox).
-- run_test(n) runs one test, so each gets a full step budget like a real call.
local tests, passed, calls, store, file, file_json_src, file_json, denied, custom_reply, clicks = {}, 0, nil, nil, nil, nil, nil, nil, nil, 0

function host_call(method, raw)
    local p = decode(raw)
    calls[method] = calls[method] or {}
    table.insert(calls[method], p)
    if denied and denied(method, p) then error('rejected') end
    if custom_reply then
        local override = custom_reply(method, p)
        if override ~= nil then return override end
    end
    if method == 'kv.get' then return encode({value = store[p.key]}) end
    if method == 'kv.set' then store[p.key] = p.value end
    if method == 'fs.read' then
        assert(p.scope == 'simple-game-import' and p.op == 'read_file')
        if file_json_src ~= file then
            file_json_src = file
            file_json = encode({content = file})
        end
        return file_json
    end
    return '{"ok":true}'
end

local function test(name, fn) tests[#tests + 1] = {name, fn} end

function run_test(n)
    if not tests[n] then return nil end
    calls, store, denied, custom_reply = {}, {}, nil, nil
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
    local queued = decode(action_invoke(encode({action_id = 'simple-game-import.import', content = content, format = format,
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
    assert(decode(initialize('{}')).protocol == 1 and decode(library_sync('{}')).ok)
    assert(metadata_resolve('{}') == 'null' and decode(shutdown('{}')).ok)
    file = '\239\187\191Title,Platform,Source,Install Dir,Executable,Play URI,Tags,playtime_minutes,Extra\r\n'
        .. '"Quest, ""Deluxe""",PC,Disc,D:\\Games\\Quest\\,bin/quest.exe,steam://rungameid/5,"RPG;Co-op;rpg",90,x\r\n\r\n'
    local result, list = import(nil, nil, 'lists/games.csv')
    local game = list[1]
    assert(result.ok and result.proposed == 1 and result.rows == 1 and #list == 1)
    assert(game.name == 'Quest, "Deluxe"' and game.source_name == 'Disc' and game.playtime_baseline_s == 5400)
    assert(game.install_directory == 'D:\\Games\\Quest' and game.is_installed and #game.tags == 2)
    assert(game.actions[1].path == 'steam://rungameid/5' and game.actions[2].path == '{InstallDir}\\bin\\quest.exe')
    assert(#game.idempotency_key <= 64 and #game.store_game_id <= 32)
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

test('write keys are stable for retries, compact, new for edits, and never collide', function()
    local _, first = import('title,platform,source\na/1:b,c,\n', 'csv')
    local _, again = import('title,platform,source\na/1:b,c,\n', 'csv')
    local _, other = import('title,platform,source\na,1:b/c,\n', 'csv')
    local _, edited = import('title,platform,source,playtime\na/1:b,c,,5\n', 'csv')
    assert(first[1].idempotency_key == again[1].idempotency_key)
    assert(first[1].store_game_id ~= other[1].store_game_id)
    assert(first[1].store_game_id == edited[1].store_game_id and first[1].idempotency_key ~= edited[1].idempotency_key)
    local long_title = ('LongTitle'):rep(25)
    local _, big = import(long_title, 'lines')
    assert(#big[1].idempotency_key <= 64 and #calls['jobs.enqueue'][1].idempotency_key <= 64)
end)

test('refuse shells, scripts, reserved device names, traversal, streams and command lines', function()
    for _, path in ipairs({'C:\\Windows\\System32\\cmd.exe', 'C:/x/PowerShell.EXE', 'C:\\x\\cmd .exe', 'C:\\x\\run.bat',
        'C:\\x\\a.lnk', 'C:\\x\\..\\a.exe', '\\\\server\\a.exe', '\\\\?\\C:\\a.exe', 'C:\\a.txt:b.exe', 'C:a.exe',
        'C:\\a.exe -x', 'C:\\a&b.exe', 'C:\\python.exe', 'C:\\a.exe.', 'C:\\a\27.exe', '%x|.exe',
        'C:\\Games\\NUL.exe', 'C:\\Games\\CON.exe', 'C:\\Games\\AUX.exe', 'C:\\Games\\PRN.exe',
        'C:\\Games\\COM1.exe', 'C:\\Games\\LPT9.exe', 'C:\\Games\\CONIN$.exe', 'C:\\Games\\CONOUT$.exe',
        'C:\\Games\\COM¹.exe', 'C:\\Games\\LPT².exe', 'C:\\Games\\LPT³.exe'}) do
        local _, reason = normalize({title = 'x', executable = path})
        assert(reason == 'unsafe_executable', path)
    end
    assert(select(2, normalize({title = 'x', executable = 'a.exe'})) == 'missing_install_dir')
    assert(select(2, normalize({title = 'x', install_dir = 'Games'})) == 'unsafe_install_dir')
    assert(select(2, normalize({title = 'x', install_dir = 'C:\\CON\\Game'})) == 'unsafe_install_dir')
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

test('broken CSV rejects unclosed quotes, unescaped inner quotes and bad headers', function()
    local result = import('title\nA\n"B', 'csv')
    assert(result.code == 'malformed_csv' and result.proposed == 1)
    assert(import('title\nA"B\n', 'csv').code == 'malformed_csv')
    assert(import('title\nGood\nBad"Quote\n', 'csv').code == 'malformed_csv')
    assert(import('name,title\nA,B\n', 'csv').code == 'duplicate_column')
    assert(import('game\nA\n', 'csv').code == 'missing_title_column')
end)

test('truncated and malformed JSON arrays fail without accepting trailing EOF', function()
    for _, text in ipairs({'[', '[   ', '[{"title":"A"},', '[{"title":"A"},   ', '[{"title":"A"},]',
        '[{"title":"A"}', '[{"title":"A"}] x', '[{"title":"A","title":"B"}]'}) do
        assert(import(text, 'json').code == 'malformed_json', text)
    end
    assert(import('{}', 'json').code == 'expected_json_array')
end)

test('unescaped raw control bytes and non-RFC JSON whitespace (\\f, \\v) fail', function()
    for _, text in ipairs({'[{"title":"A","extra":"bad\nline"}]', '[{"title":"A","extra":"bad\rline"}]',
        '[{"title":"A\0B"}]', '[{"title":"A","extra":"tab\there"}]',
        '[\12{"title":"A"}]', '[{"title":"A"}\11]', '[{"title":"A"},\12{"title":"B"}]'}) do
        assert(import(text, 'json').code == 'malformed_json', text)
    end
end)

test('long lists continue via coherent KV checkpoint and detect same-length file edits', function()
    local titles = {}
    for i = 1, 24 do titles[i] = 'Game ' .. i end
    titles[15] = 'Game K'
    file = table.concat(titles, '\n') .. '\nGAME 1'
    local result, list, jobs = import(nil, nil, 'games.txt')
    assert(jobs == 3 and #list == 24 and result.duplicates == 1 and result.rows == 25)
    assert(calls['jobs.enqueue'][1].idempotency_key ~= calls['jobs.enqueue'][2].idempotency_key)
    -- Continuation payload must NOT carry seen list; must carry 16-hex content digest.
    local cont = calls['jobs.enqueue'][2].payload
    assert(cont.seen == nil and type(cont.digest) == 'string' and #cont.digest == 16)
    assert(store.last_import.proposed == 24)
    -- Same-length mutation (K -> X) MUST fail with file_changed!
    local same_len = file:gsub('Game K', 'Game X')
    assert(#same_len == #file)
    file = same_len
    assert(decode(job_run(encode(calls['jobs.enqueue'][2]))).code == 'file_changed')
end)

test('retry after failed continuation enqueue resumes from checkpoint without double-counting', function()
    local titles = {}
    for i = 1, 21 do titles[i] = 'Title ' .. i end
    file = table.concat(titles, '\n') .. '\n'
    local initial = decode(action_invoke('{"action_id":"simple-game-import.import","path":"list.txt","request_id":"retry-21"}'))
    assert(initial.ok and #calls['jobs.enqueue'] == 1)
    local job1 = calls['jobs.enqueue'][1]
    -- Fail the continuation enqueue on page 1 after 10 games are proposed + checkpointed.
    local fail_once = true
    custom_reply = function(method)
        if method == 'jobs.enqueue' and fail_once then
            fail_once = false
            return '{"id":false}'
        end
    end
    local r1 = decode(job_run(encode(job1)))
    assert(not r1.ok and r1.code == 'enqueue_failed' and #calls['games.propose'] == 10)
    -- Retry exact same job1, then drain remaining queued continuations: exact proposed=21, duplicates=0!
    custom_reply = nil
    local next_idx = #calls['jobs.enqueue'] + 1
    local res = decode(job_run(encode(job1)))
    while calls['jobs.enqueue'][next_idx] do
        res = decode(job_run(encode(calls['jobs.enqueue'][next_idx])))
        next_idx = next_idx + 1
    end
    assert(res.ok and res.proposed == 21 and res.duplicates == 0 and #calls['games.propose'] == 21)
    assert(store.last_import.proposed == 21 and store.last_import.duplicates == 0)
end)

test('Core refusing or returning null/404/partial failures on games.propose is reported', function()
    denied = function(method) return method == 'games.propose' end
    assert(import('A\nB', 'lines').code == 'proposal_failed' and store.last_import == nil)
    denied = nil
    for _, bad_reply in ipairs({'{"status_code":404}', 'null', '{"id":false}', '{"id":0,"accepted":false,"imported":false}'}) do
        custom_reply = function(method)
            if method == 'games.propose' then return bad_reply end
        end
        assert(import('A\nB', 'lines').code == 'proposal_failed' and store.last_import == nil, bad_reply)
    end
    custom_reply = nil
    denied = function(method, p) return method == 'games.propose' and p.name == 'A' end
    local result = import('A\nB', 'lines')
    assert(not result.ok and result.proposed == 1 and result.failed == 1)
    denied = function(method) return method == 'fs.read' end
    assert(import(nil, nil, 'games.csv').code == 'read_failed')
end)

test('contradictory and wrong-method write replies are rejected; stored=true works on kv.set', function()
    for _, bad_reply in ipairs({'{"ok":true,"accepted":false}', '{"game_id":7,"success":false}',
        '{"ok":true,"stored":false}', '{"media_id":7}'}) do
        custom_reply = function(method)
            if method == 'games.propose' then return bad_reply end
        end
        assert(import('A', 'lines').code == 'proposal_failed' and store.last_import == nil, bad_reply)
    end
    custom_reply = function(method)
        if method == 'kv.set' then return '{"ok":true,"stored":false}' end
    end
    assert(import('A', 'lines').code == 'state_failed')
    custom_reply = function(method, p)
        if method == 'kv.set' then store[p.key] = p.value return '{"stored":true}' end
    end
    assert(import('A', 'lines').ok)
end)

test('action_invoke and job_run both validate paths, reserved names and continuations before fs.read', function()
    assert(decode(action_invoke('{"action_id":"simple-game-import.import","content":"A","format":"lines"}')).code == 'missing_request_id')
    local bad_paths = {'../games.csv', 'sub/../games.csv', 'C:\\games.csv', '\\\\s\\games.csv', '/games.csv',
        'NUL.exe', 'NUL.csv', 'CON.csv', 'AUX.txt', 'PRN.json', 'COM1.csv', 'LPT9.txt', 'CONIN$.csv', 'CONOUT$.csv',
        'COM¹.csv', 'LPT².txt', 'LPT³.json',
        'nul .csv', 'games.csv:ads', 'games|x.csv', 'games\1.csv', 'dir/'}
    for _, path in ipairs(bad_paths) do
        assert(import(nil, nil, path).code == 'invalid_path', 'action ' .. path)
        calls['fs.read'] = nil
        local job_res = decode(job_run(encode({kind = 'simple-game-import.import',
            payload = {request = 'direct1', path = path, format = 'csv'}})))
        assert(job_res.code == 'invalid_path', 'job_run ' .. path)
        assert(not calls['fs.read'], 'fs.read called for ' .. path)
    end
    -- Direct job_run with oversized inline content or malformed continuation fields must fail before reads.
    assert(decode(job_run(encode({kind = 'simple-game-import.import',
        payload = {request = 'direct2', content = ('x'):rep(9000), format = 'lines'}}))).code == 'content_too_large')
    assert(decode(job_run(encode({kind = 'simple-game-import.import',
        payload = {request = 'direct3', path = 'games.csv', format = 'csv', offset = 5}}))).code == 'invalid_job')
    assert(not calls['fs.read'])
    assert(import(nil, nil, 'games.exe').code == 'unknown_format' and import(nil, 'csv').code == 'missing_list')
    assert(import(('x'):rep(9000), 'lines').code == 'content_too_large' and #calls['jobs.enqueue'] == 0)
    assert(decode(ui_resolve('{"slot":"settings.simple-game-import"}')).payload.rows[1].value == 'Nunca')
end)

test('files larger than the 8 KiB limit fail cleanly with file_too_large', function()
    file = ('a'):rep(9000)
    assert(import(nil, nil, 'huge.txt').code == 'file_too_large')
end)

test('1024-space lines stay linear without pattern-too-complex', function()
    local spaces = (' '):rep(1024)
    local result, list = import(spaces .. '\n' .. spaces .. 'Portal 2' .. spaces .. '\n', 'lines')
    assert(result.ok and result.proposed == 1 and list[1].name == 'Portal 2')
end)

test('8000 blank lines and mixed line endings complete cleanly within step bounds', function()
    file = ('\n'):rep(8000) .. 'Half-Life\n'
    file_json_src = file
    file_json = '{"content":"' .. ('\\n'):rep(8000) .. 'Half-Life\\n"}'
    local res, list, jobs = import(nil, nil, 'blanks.txt')
    assert(res.ok and res.proposed == 1 and list[1].name == 'Half-Life' and jobs == 1)
end)

test('mixed CRLF, LF and bare CR line endings import every line without tail rescanning', function()
    local lines = {}
    for i = 1, 30 do
        local sep = (i % 3 == 0) and '\r\n' or ((i % 3 == 1) and '\n' or '\r')
        lines[i] = 'Mix ' .. i .. sep
    end
    local res, list, jobs = import(table.concat(lines), 'lines')
    assert(res.ok and res.proposed == 30 and #list == 30 and jobs == 3)
end)

test('a press on a game says in plain words that it cannot carry the list, and no button offers it', function()
    local reply = decode(action_invoke('{"action_id":"simple-game-import.import","request_id":"job-4","job_id":4,"game_id":7,'
        .. '"kind":"action.invoke","now_s":1766880000,"generated_at":"2026-12-28T00:00:00Z"}'))
    assert(not reply.ok and reply.code == 'missing_list' and reply.error == said.missing_list and not calls['jobs.enqueue'])
    assert(ui_resolve('{"slot":"game.context_actions","game_id":7}') == 'null')
    for code, sentence in pairs(said) do assert(sentence:find('^%u') and not sentence:find('_'), code) end
end)

test('a title that several imported games share is left as it is, and the settings say what happened', function()
    custom_reply = function(method) if method == 'games.propose' then return '{"ok":true,"accepted":true}' end end
    local result = import('A\nA\nB', 'lines')
    assert(result.ok and result.failed == 0)
    store.last_import.at = '2026-12-28T00:00:00Z'
    local rows = decode(ui_resolve('{"slot":"settings.simple-game-import"}')).payload.rows
    assert(rows[1].value == '28/12/2026' and rows[2].value == '2' and rows[3].label == 'Repetidos en la lista' and #rows == 3)
    import('title\nA"B\n', 'csv')
    rows = decode(ui_resolve('{"slot":"settings.simple-game-import"}')).payload.rows
    assert(rows[#rows].value == said.malformed_csv)
end)

test('8 KiB inline JSON with escaped quotes and newlines stays well under step bounds', function()
    local rows = {}
    for i = 1, 160 do
        rows[i] = string.format('{\\"title\\":\\"Game \\\\\\"%03d\\\\\\" Edition\\",\\"platform\\":\\"PC\\"}', i)
    end
    local content_json = '[\\n' .. table.concat(rows, ',\\n') .. '\\n]'
    local job_json = '{"kind":"simple-game-import.import","payload":{"request":"inline-esc-1","format":"json","content":"'
        .. content_json .. '"}}'
    -- Use raw kv.set mock for src: to mirror native Core (zero fake mock re-decode steps).
    local prev_host = host_call
    host_call = function(method, raw)
        if method == 'kv.set' and raw:find('"key":"src:', 1, true) then
            calls['kv.set'] = calls['kv.set'] or {}
            calls['kv.set'][#calls['kv.set'] + 1] = raw
            return '{"stored":true}'
        end
        return prev_host(method, raw)
    end
    local p1 = decode(job_run(job_json))
    host_call = prev_host
    assert(p1.ok and p1.continued and p1.rows == 4 and #calls['games.propose'] == 4)
    assert(calls['games.propose'][1].name == 'Game "001" Edition')
    local cont = calls['jobs.enqueue'][1].payload
    assert(cont.inline == true and cont.content == nil and cont.seen == nil and #cont.digest == 16)
end)

-- Plain Lua has io and no step budget, so it can run the whole suite at once.
if io then
    for n in ipairs(tests) do run_test(n) end
    print('simple-game-import: ' .. passed .. ' passed')
end
