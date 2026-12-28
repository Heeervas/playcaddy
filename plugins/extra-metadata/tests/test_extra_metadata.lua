-- Run after src/main.lua in the same chunk (no file access in the sandbox).
-- run_test(n) runs one test, so each gets a full step budget like a real call.
local tests, passed, calls, store, folders, denied, custom_reply, library, queue = {}, 0
local GAME = '3f2504e0-4f89-11d3-9a0c-0305e82c3301'
local GAME2 = '4f2504e0-4f89-11d3-9a0c-0305e82c3302'
local ROOT = 'games/' .. GAME

function host_call(method, raw)
    local p = decode(raw)
    calls[method] = calls[method] or {}
    table.insert(calls[method], p)
    if method == denied then error('rejected') end
    if custom_reply then
        local override = custom_reply(method, p)
        if override ~= nil then return override end
    end
    if method == 'kv.get' then return encode({value = store[p.key]}) end
    if method == 'kv.set' then store[p.key] = p.value end
    if method == 'jobs.enqueue' then queue[#queue + 1] = {kind = p.kind, job_id = 9, payload = p.payload} end
    if method == 'games.query' then
        assert(p.fields[1] == 'legacy_guid' and p.include_hidden)
        local rows, more = {}, false
        for _, game in ipairs(library) do
            if game.id > p.after_id and #rows == p.limit then more = true end
            if game.id > p.after_id and #rows < p.limit then rows[#rows + 1] = encode(game) end
        end
        return '{"games":[' .. table.concat(rows, ',') .. '],"has_more":' .. tostring(more) .. ',"total":' .. #library .. '}'
    end
    if method == 'fs.read' then
        assert(p.scope == 'extra-metadata' and p.op == 'list_dir')
        return folders[p.path] or '{"exists":false}'
    end
    return '{"ok":true,"accepted":true}'
end

local function test(name, fn) tests[#tests + 1] = {name, fn} end

function run_test(n)
    if not tests[n] then return nil end
    calls, store, queue, denied, custom_reply, PAGE, PAGE_FILES = {}, {}, {}, nil, nil, 2, 600
    folders = {games = '{"entries":[{"name":"' .. GAME:upper() .. '","is_dir":true},{"name":"notes","is_dir":true}]}', [ROOT] = [=[{"entries":[
        {"name":"logo.png","size":900,"modified":1},{"name":"VideoTrailer.mp4","size":5000,"modified":1},
        {"name":"VideoMicrotrailer.mp4","size":400,"modified":1},{"name":"Music Files","is_dir":true},
        {"name":"notes.txt","size":3},{"name":"SplashScreen.mp4","size":3}]}]=],
        [ROOT .. '/Music Files'] = '{"entries":[{"name":"b.mp3","size":8,"modified":1},{"name":"a.ogg","size":8,"modified":1}]}'}
    library = {{id = 3}, {id = 7, legacy_guid = GAME:upper()}, {id = 8, legacy_guid = GAME2}, {id = 9}, {id = 12}}
    tests[n][2]()
    assert(not calls['http.request'] and not calls['fs.write'] and not calls['launch.request'])
    passed = passed + 1
    print('ok - ' .. tests[n][1])
    return passed
end

local ABOUT = '"job_id":4,"game_id":7,"game":{"id":7,"legacy_guid":"' .. GAME .. '"}}'
local function press() return decode(action_invoke('{"action_id":"extra-metadata.scan",' .. ABOUT)) end
local function scan() return decode(metadata_resolve('{"kind":"metadata.resolve",' .. ABOUT)) end
local function whole_library()
    local last = decode(action_invoke('{"action_id":"extra-metadata.scan_library","job_id":5,"generated_at":"2026-12-28T10:00:00Z"}'))
    local jobs = 1
    while queue[1] do last, jobs = decode(job_run(encode(table.remove(queue, 1)))), jobs + 1 end
    return last, jobs
end
local function settings() return decode(ui_resolve('{"slot":"settings.extra-metadata"}')).payload.rows end
local function imports() return calls['media.import'] or {} end

test('imports every recognised file and only lists the music, which the app cannot keep', function()
    assert(decode(initialize('{}')).protocol == 1 and decode(shutdown('{}')).ok)
    local result = press()
    assert(result.ok and result.found == 5 and result.imported == 3 and result.rejected == 0)
    local roles, keys = {}, {}
    for i, item in ipairs(imports()) do
        roles[i] = item.role
        assert(item.replace_policy == 'atomic_new_file' and item.scope == 'extra-metadata' and not item.url)
        assert(not keys[item.idempotency_key])
        keys[item.idempotency_key] = true
    end
    assert(table.concat(roles, ' ') == 'logo trailer microtrailer' and imports()[1].path == ROOT .. '/logo.png')
end)

test('an unchanged folder costs no imports, a changed file is imported again', function()
    scan()
    assert(scan().unchanged == 3 and #imports() == 3)
    folders[ROOT] = folders[ROOT]:gsub('"size":900,"modified":1', '"size":900,"modified":2')
    assert(scan().imported == 1 and #imports() == 4)
    assert(imports()[1].idempotency_key ~= imports()[4].idempotency_key)
    press()
    assert(#imports() == 7)
end)

test('badges show what the last scan found and drop deleted files', function()
    local request = '{"slot":"game.badges","game_id":7}'
    assert(ui_resolve(request) == 'null')
    scan()
    local badges = decode(ui_resolve(request)).payload.badges
    assert(#badges == 4 and badges[1].label == 'Logotipo' and badges[4].label == 'Música')
    folders[ROOT] = '{"entries":["Logo.png"]}'
    scan()
    assert(#decode(ui_resolve(request)).payload.badges == 1)
    folders = {}
    assert(scan().found == 0 and ui_resolve(request) == 'null')
end)

test('a refused import is said and tried again the next time', function()
    denied = 'media.import'
    local result = scan()
    assert(not result.ok and result.code == 'import_failed')
    for _, f in ipairs(store['index:7'].files) do assert(f.imported == (f.role == 'soundtrack')) end
    denied = nil
    assert(scan().imported == 3)
    denied = 'kv.set'
    assert(press().code == 'not_saved')
end)

test('an unreadable or partial folder never erases the index', function()
    scan()
    folders[ROOT] = '{"entries":[],"truncated":true}'
    assert(scan().code == 'partial_listing')
    denied = 'fs.read'
    assert(scan().code == 'no_folder' and #store['index:7'].files == 5)
end)

test('reparse/symlink Music Files, non-dir Music Files, shell chars and reserved names are rejected', function()
    folders[ROOT] = [=[{"entries":[
        {"name":"Logo.png","size":0},{"name":"VideoTrailer.mp4","size":9,"is_reparse":true},
        {"name":"VideoMicrotrailer.mp4","size":999999999999},{"name":"../Logo.png","size":5},
        {"name":"theme.mp3:x","size":5},null,"theme.exe",
        {"name":"Music Files","is_dir":true,"is_reparse":true}]}]=]
    local result = scan()
    assert(result.found == 0 and result.rejected == 4 and not calls['media.import'])
    -- Must NEVER descend into reparse/symlink Music Files!
    assert(#calls['fs.read'] == 1)
    -- Also reject is_symlink=true and is_dir=false for Music Files.
    calls['fs.read'] = nil
    folders[ROOT] = '{"entries":[{"name":"Music Files","is_dir":true,"is_symlink":true}]}'
    result = scan()
    assert(result.rejected == 1 and #calls['fs.read'] == 1)
    calls['fs.read'] = nil
    folders[ROOT] = '{"entries":[{"name":"Music Files","is_dir":false}]}'
    result = scan()
    assert(result.found == 0 and #calls['fs.read'] == 1)
    -- Reject reserved Windows device names, shell metacharacters, .., and control chars inside Music Files.
    folders[ROOT] = '{"entries":[{"name":"Music Files","is_dir":true}]}'
    folders[ROOT .. '/Music Files'] = [=[{"entries":[
        {"name":"aux.mp3","size":8,"modified":1},{"name":"nul.png","size":8,"modified":1},
        {"name":"CON.mp3","size":8,"modified":1},{"name":"COM1.ogg","size":8,"modified":1},
        {"name":"LPT9.flac","size":8,"modified":1},{"name":"conin$.mp3","size":8,"modified":1},
        {"name":"COM¹.ogg","size":8,"modified":1},{"name":"LPT².flac","size":8,"modified":1},
        {"name":"LPT³.mp3","size":8,"modified":1},
        {"name":"track&calc.mp3","size":8,"modified":1},{"name":"bad;name.mp3","size":8,"modified":1},
        {"name":"a`b.mp3","size":8,"modified":1},{"name":"a^b.wav","size":8,"modified":1},
        {"name":"a..b.mp3","size":8,"modified":1},{"name":"good.mp3","size":8,"modified":1}]}]=]
    result = scan()
    assert(result.ok and result.found == 1 and store['index:7'].files[1].path == ROOT .. '/Music Files/good.mp3')
    assert(decode(action_invoke('{"action_id":"extra-metadata.scan","game_id":7,"game":{"id":7,"legacy_guid":"../../x"}}')).code == 'no_guid')
    assert(metadata_resolve('{"game_id":9,"game":{"id":9}}') == 'null')
end)

test('a library scan reads only the folders there are, in as few jobs as fit', function()
    local last, jobs = whole_library()
    assert(last.ok and last.games == 1 and last.found == 5 and last.imported == 3 and jobs == 4)
    assert(#calls['fs.read'] == 3 and calls['fs.read'][1].path == 'games')
    local rows = settings()
    assert(rows[1].value == '28/12/2026' and rows[2].value == '1' and rows[3].value == '5')
    PAGE = 1000
    assert(select(2, whole_library()) == 2)
end)

-- The run on his library read every game, 684 jobs, to end in `scan_failed`.
test('when the folder cannot be read it stops at once and says why', function()
    denied = 'fs.read'
    local last, jobs = whole_library()
    assert(jobs == 1 and last.code == 'no_folder' and last.error == 'PlayCaddy no pudo leer la carpeta de Extra Metadata')
    assert(settings()[2].value == last.error and not calls['games.query'])
end)

test('when no file can be added it does not try the rest of the library', function()
    denied, PAGE_FILES = 'media.import', 1
    local last, jobs = whole_library()
    assert(last.code == 'import_failed' and jobs == 2 and #queue == 0)
    for method, code in pairs({['jobs.enqueue'] = 'not_queued', ['kv.set'] = 'not_saved', ['games.query'] = 'library_unavailable'}) do
        denied = method
        last = whole_library()
        assert(last.code == code and last.error:find('^%u') and not last.error:find('_'))
    end
end)

test('the button for one game is only offered to a game that can have a folder', function()
    local function ids(raw)
        local out = {}
        for i, action in ipairs(decode(ui_resolve(raw)).payload.actions) do out[i] = action.id end
        return table.concat(out, ' ')
    end
    assert(ids('{"slot":"game.context_actions",' .. ABOUT) == 'extra-metadata.scan extra-metadata.scan_library')
    assert(ids('{"slot":"game.context_actions","game_id":3,"game":{"id":3}}') == 'extra-metadata.scan_library')
    assert(settings()[1].value == 'Nunca')
end)

-- Plain Lua has io and no step budget, so it can run the whole suite at once.
if io then
    for n in ipairs(tests) do run_test(n) end
    print('extra-metadata: ' .. passed .. ' passed')
end
