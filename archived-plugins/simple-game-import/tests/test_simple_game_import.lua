local file, reads, proposals, clicks = nil, 0, nil, 0
local folder -- the lists of his folder by name; without it every path is `file`

METHODS['fs.read'] = function(p)
    assert(p.scope == 'simple-game-import')
    if p.op == 'list_dir' then
        assert(p.path == '')
        local entries = json_array()
        for name in pairs(folder or {}) do
            entries[#entries + 1] = { name = name, is_dir = name == 'viejas.csv', size = 1 }
        end
        return { exists = folder ~= nil, entries = entries }
    end
    assert(p.op == 'read_file')
    reads = reads + 1
    return { content = folder and folder[p.path] or file }
end

METHODS['games.propose'] = function(p)
    proposals[#proposals + 1] = p
    return { ok = true, accepted = true, game_id = #proposals }
end

-- What the plugin keeps about the last list that went through: one record for each list of the folder.
local function kept()
    local name, found = next(kv)
    assert(next(kv, name) == nil, 'nothing else is left')
    return found
end

local function fresh()
    games({})
    proposals, folder = {}, nil
end

local function ask(sent)
    clicks = clicks + 1
    sent.action_id, sent.request_id = 'simple-game-import.import', 'click' .. clicks
    sent.generated_at = '2026-01-01T00:00:00Z'
    proposals = {}
    return json_decode(action_invoke(json_encode(sent)))
end

-- Queues an import and does its jobs. Gives the last answer, what was proposed and how many jobs there were.
local function import(content, format, path)
    local first = ask({ content = content, format = format, path = path })
    if not first.ok then
        return first, proposals, 0
    end
    local last, jobs = run_queue()
    return last, proposals, jobs
end

local MALFORMED_JSON = 'La lista de juegos no es un JSON correcto'
local MALFORMED_CSV = 'La lista de juegos tiene unas comillas sin cerrar o mal puestas'
local BAD_JOB = 'Simple Game Import no entendió lo que se le pidió'
local NOT_ADDED = 'Hay juegos de la lista que no se pudieron añadir'
local OUTSIDE = 'El archivo de la lista tiene que estar en la carpeta de importación'
local TOO_LARGE = 'La lista de juegos es demasiado grande, divídela en varias de 1.000 juegos como mucho'

test('import a quoted CSV with every column', function()
    fresh()
    file = '\239\187\191Title,Platform,Source,Install Dir,Executable,Play URI,Tags,playtime_minutes,Extra\r\n'
        .. '"Quest, ""Deluxe""",PC,Disc,D:\\Games\\Quest\\,bin/quest.exe,steam://rungameid/5,"RPG;Co-op;rpg",90,x\r\n\r\n'
    local result, list = import(nil, nil, 'lists/games.csv')
    local game = list[1]
    same({ result.ok, result.proposed, result.rows, #list }, { true, 1, 1, 1 })
    same({ game.name, game.source_name, game.playtime_baseline_s }, { 'Quest, "Deluxe"', 'Disc', 5400 })
    same({ game.install_directory, game.is_installed, #game.tags }, { 'D:\\Games\\Quest', true, 2 })
    same({ game.actions[1].path, game.actions[2].path }, { 'steam://rungameid/5', '{InstallDir}\\bin\\quest.exe' })
end)

test('import plain titles, JSON lines and JSON arrays', function()
    fresh()
    local result, list = import('Alpha\n\n{"title":"Beta","tags":["a"],"platform":null}\r\nGamma', 'lines')
    same({ result.proposed, list[2].name, list[2].tags[1] }, { 3, 'Beta', 'a' })
    assert(list[1].is_installed == nil and list[1].preserve_local_install_state and list[1].actions == nil)
    result, list = import(' [ {"title":"A","playtime_minutes":5} , {"name":"B"} ] \n', 'json')
    same({ result.ok, list[1].playtime_baseline_s, list[2].name }, { true, 300, 'B' })
    same(import('[]', 'json').ok, true)
end)

-- An imported game is known by this id: another one would add every game again.
test('the id of a game stays the one that it was given before', function()
    fresh()
    local _, list = import('title,platform,source\nPortal™  2,PC,Disc\n', 'csv')
    same(list[1].store_game_id, 'sgi:32753edf066255ee')
end)

test('case, trademarks and spacing do not create duplicates, punctuation and columns do', function()
    fresh()
    local result, list = import('Portal™ 2\nPORTAL  2\nC\nC++', 'lines')
    same({ result.duplicates, #list }, { 1, 3 })
    assert(list[2].store_game_id ~= list[3].store_game_id)
    result = import('title,platform\nDoom,PC\nDoom,Switch\n', 'csv')
    same({ result.proposed, result.duplicates }, { 2, 0 })
    local _, one = import('title,platform,source\na/1:b,c,\n', 'csv')
    local _, other = import('title,platform,source\na,1:b/c,\n', 'csv')
    local _, edited = import('title,platform,source,playtime\na/1:b,c,,5\n', 'csv')
    assert(one[1].store_game_id ~= other[1].store_game_id and one[1].store_game_id == edited[1].store_game_id)
end)

-- Why the only row of a list was refused, or the game that came of it.
local function only_row(row)
    local result, list = import(json_encode(json_array({ row })), 'json')
    return result.notes and result.notes[1] or list[1]
end

test('refuse shells, scripts, reserved device names, traversal, streams and command lines', function()
    fresh()
    for _, path in ipairs({'C:\\Windows\\System32\\cmd.exe', 'C:/x/PowerShell.EXE', 'C:\\x\\cmd .exe', 'C:\\x\\run.bat',
        'C:\\x\\a.lnk', 'C:\\x\\..\\a.exe', '\\\\server\\a.exe', '\\\\?\\C:\\a.exe', 'C:\\a.txt:b.exe', 'C:a.exe',
        'C:\\a.exe -x', 'C:\\a&b.exe', 'C:\\python.exe', 'C:\\a.exe.', 'C:\\a\27.exe', '%x|.exe',
        'C:\\Games\\NUL.exe', 'C:\\Games\\COM1.exe', 'C:\\Games\\LPT9.exe', 'C:\\Games\\CONIN$.exe', 'C:\\Games\\COM¹.exe'}) do
        same(only_row({ title = 'x', executable = path }), 'row 1: unsafe_executable', path)
    end
    same(only_row({ title = 'x', executable = 'a.exe' }), 'row 1: missing_install_dir')
    same(only_row({ title = 'x', install_dir = 'Games' }), 'row 1: unsafe_install_dir')
    same(only_row({ title = 'x', install_dir = 'C:\\CON\\Game' }), 'row 1: unsafe_install_dir')
    same(only_row({ title = 'x', executable = 'C:\\Games\\cmdr.exe' }).actions[1].path, 'C:\\Games\\cmdr.exe')
end)

test('refuse unknown schemes and shell characters in addresses', function()
    fresh()
    for _, uri in ipairs({'file:///C:/a.exe', 'javascript:alert(1)', 'https://example.com', 'playcaddy://auth/x',
        'steam:', 'steam://run/5 -x', 'steam://run/5&calc', 'steam://run/5?a&&b', 'steam://run/5;x', 'C:\\a.exe'}) do
        same(only_row({ title = 'x', play_uri = uri }), 'row 1: unsafe_uri', uri)
    end
    assert(only_row({ title = 'x', play_uri = 'com.epicgames.launcher://apps/a%3Ab?action=launch&silent=true' }).actions)
end)

test('bad rows are counted and explained without stopping the list', function()
    fresh()
    local result, list = import('title,playtime,tags\nGood,1,\n,2,\nBad,1.5,\n"Two\nlines",1,\nOk,3,a,b\nLast,,\n', 'csv')
    same({ result.rejected, #list }, { 4, 2 })
    same({ result.notes[1], result.notes[2], result.notes[4] }, { 'row 2: invalid_title', 'row 3: invalid_playtime', 'row 5: extra_columns' })
    result = import('[{"title":"A"},5,false,null,{"title":7}]', 'json')
    same({ result.proposed, result.rejected, result.rows }, { 1, 4, 5 })
    same(import('[{"title":"A\0B"}]', 'json').notes[1], 'row 1: invalid_title')
end)

test('a list with something broken in it stops there', function()
    fresh()
    local result = import('title\nA\n"B', 'csv')
    fails(result, MALFORMED_CSV)
    same(result.proposed, 1)
    fails(import('title\nGood\nBad"Quote\n', 'csv'), MALFORMED_CSV)
    fails(import('name,title\nA,B\n', 'csv'), 'La lista de juegos tiene una columna repetida')
    fails(import('game\nA\n', 'csv'), 'A la lista de juegos le falta la columna con el título')
    for _, text in ipairs({ '[', '[   ', '[{"title":"A"},', '[{"title":"A"},]', '[{"title":"A"}', '[{"title":"A"}] x', '{}' }) do
        fails(import(text, 'json'), MALFORMED_JSON)
    end
end)

test('a long list goes on from job to job, and one that changes meanwhile stops', function()
    fresh()
    local titles = {}
    for i = 1, 60 do
        titles[i] = 'Game ' .. i
    end
    titles[15] = 'Game K'
    file = table.concat(titles, '\n') .. '\nGAME 1'
    local result, list, jobs = import(nil, nil, 'games.txt')
    same({ jobs, #list, result.duplicates, result.rows }, { 3, 60, 1, 61 })
    same({ kept().proposed, kept().status }, { 60, 'done' })
    ask({ path = 'games.txt' })
    run_job(table.remove(queue, 1))
    file = file:gsub('Game K', 'Game X')
    fails(run_queue(), 'La lista de juegos cambió mientras se importaba, vuelve a empezar')
end)

test('an inline list is stored once for the jobs that follow', function()
    fresh()
    local rows = json_array()
    for i = 1, 160 do
        rows[i] = { title = ('Game "%03d" Edition'):format(i), platform = 'PC' }
    end
    local result, list, jobs = import(json_encode(rows), 'json')
    same({ result.proposed, list[1].name, jobs }, { 160, 'Game "001" Edition', 7 })
    same(next(kv), 'last_import')
end)

test('a job whose next one could not be queued goes on where it was, and counts nothing twice', function()
    fresh()
    local titles = {}
    for i = 1, 51 do
        titles[i] = 'Title ' .. i
    end
    file = table.concat(titles, '\n') .. '\n'
    ask({ path = 'list.txt' })
    local first = queue[1]
    refused['jobs.enqueue'] = 'failed'
    fails(run_job(first), 'La importación se quedó a medias, vuelve a intentarlo')
    same(#proposals, 25)
    refused = {}
    local result = run_queue()
    same({ result.ok, result.proposed, result.duplicates, #proposals }, { true, 51, 0, 51 })
    same(kept().proposed, 51)
end)

test('what the app refuses is said', function()
    fresh()
    refused['games.propose'] = 'failed'
    fails(import('A\nB', 'lines'), NOT_ADDED)
    same(kv.last_import, nil)
    refused['games.propose'] = function(p)
        return p.name == 'A' and 'failed'
    end
    local result = import('A\nB', 'lines')
    same({ result.ok, result.proposed, result.failed }, { false, 1, 1 })
    refused = { ['fs.read'] = 'failed' }
    fails(import(nil, nil, 'games.csv'), 'No se pudo leer la lista de juegos')
    refused = { ['kv.set'] = 'failed' }
    fails(import('A', 'lines'), 'No se pudo guardar por dónde iba la importación')
end)

test('the request and the job both check the path and the rest before anything is read', function()
    fresh()
    reads = 0
    local function job(payload)
        return run_job({ kind = 'Importar una lista de juegos', payload = payload })
    end
    for _, path in ipairs({ '../games.csv', 'sub/../games.csv', 'C:\\games.csv', '\\\\s\\games.csv', '/games.csv', 'NUL.csv', 'COM1.csv',
        'CONIN$.csv', 'COM¹.csv', 'nul .csv', 'games.csv:ads', 'games|x.csv', 'games\1.csv', 'dir/' }) do
        fails(import(nil, nil, path), OUTSIDE)
        fails(job({ request = 'direct1', path = path, format = 'csv' }), OUTSIDE)
    end
    fails(job({ request = 'direct2', content = ('x'):rep(9000), format = 'lines' }), TOO_LARGE)
    fails(job({ request = 'direct3', path = 'games.csv', format = 'csv', offset = 5 }), BAD_JOB)
    fails(json_decode(action_invoke('{"action_id":"simple-game-import.import","content":"A","format":"lines"}')), BAD_JOB)
    fails(import(nil, nil, 'games.exe'), 'La lista de juegos tiene que ser un archivo CSV, de texto o JSON')
    fails(import(('x'):rep(9000), 'lines'), TOO_LARGE)
    same({ reads, #queue }, { 0, 0 })
    file = ('a'):rep(70000)
    fails(import(nil, nil, 'huge.txt'), TOO_LARGE)
    refused['fs.read'] = 'too_large'
    fails(import(nil, nil, 'huge.txt'), TOO_LARGE)
end)

test('blank lines, long runs of spaces and every end of line', function()
    fresh()
    local spaces = (' '):rep(1024)
    local result, list = import(spaces .. '\n' .. spaces .. 'Portal 2' .. spaces .. '\n', 'lines')
    same({ result.proposed, list[1].name }, { 1, 'Portal 2' })
    file = ('\n'):rep(8000) .. 'Half-Life\n'
    local jobs
    result, list, jobs = import(nil, nil, 'blanks.txt')
    same({ result.proposed, list[1].name, jobs }, { 1, 'Half-Life', 1 })
    local lines, ends = {}, { [0] = '\r\n', '\n', '\r' }
    for i = 1, 30 do
        lines[i] = 'Mix ' .. i .. ends[i % 3]
    end
    result, list, jobs = import(table.concat(lines), 'lines')
    same({ result.proposed, jobs }, { 30, 2 })
end)

-- Each press is a request of its own, as in the app.
local function press_import()
    return ask({})
end

local function card()
    return view('settings.simple-game-import')
end

test('the button imports every list of his folder, and the card says how each one went', function()
    fresh()
    fails(press_import(), 'No hay ninguna lista en su carpeta: ábrela desde aquí y pon un archivo CSV, de texto o JSON')
    folder = { ['notas.docx'] = 'x', ['viejas.csv'] = 'x' }
    fails(press_import(), 'No hay ninguna lista en su carpeta: ábrela desde aquí y pon un archivo CSV, de texto o JSON')
    folder['mis juegos.txt'], folder['b.csv'] = 'Faro\nIsla\nfaro', 'game\nA\n'
    same(press_import().queued, 2)
    same(card().payload.rows[2], { label = 'b.csv', value = 'Esperando' })
    run_queue()
    same(#proposals, 2)
    same(card().payload.rows[2].value, 'A la lista de juegos le falta la columna con el título')
    same(card().payload.rows[3], { label = 'mis juegos.txt', value = '2 juegos, 1 repetido' })
    -- Again, before its jobs are done: what the card had is not the result of this one.
    press_import()
    same(card().payload.rows[3].value, 'Esperando')
    run_queue()
    same(card().payload.rows[3].value, '2 juegos, 1 repetido')
end)

test('too many lists, or a folder that cannot be read, are said before anything is queued', function()
    fresh()
    folder = {}
    for i = 1, 11 do
        folder['lista' .. i .. '.txt'] = 'A'
    end
    fails(press_import(), 'Hay más de 10 listas en su carpeta, deja solo las que quieras importar')
    refused['fs.read'] = 'failed'
    fails(press_import(), 'No se pudo mirar en su carpeta')
    same(#queue, 0)
    fails(press('other'), 'Simple Game Import no conoce esa acción')
    same(view('game.context_actions'), nil)
end)

test('of a list that is too long the first thousand games come in', function()
    fresh()
    local titles = {}
    for i = 1, 1001 do
        titles[i] = 'Juego ' .. i
    end
    folder = { ['larga.txt'] = table.concat(titles, '\n') }
    press_import()
    run_queue()
    same(#proposals, 1000)
    same(card().payload.rows[2].value, '1.000 juegos, el resto no cabe: 1.000 como mucho en cada lista')
end)

test('a title that several imported games share is left as it is', function()
    fresh()
    assert(card().payload.text:find('Importar otra vez la misma lista no repite los juegos', 1, true))
    METHODS['games.propose'] = function()
        return { ok = true, accepted = true }
    end
    local result = import('A\nA\nB', 'lines')
    same({ result.ok, result.failed }, { true, 0 })
end)

finish_tests()
