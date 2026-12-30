local GAME = '3f2504e0-4f89-11d3-9a0c-0305e82c3301'
local ROOT = 'games/' .. GAME
local folders, listed, imports

METHODS['fs.read'] = function(p)
    assert(p.scope == 'extra-metadata' and p.op == 'list_dir')
    listed[#listed + 1] = p.path
    return folders[p.path] and json_decode(folders[p.path]) or { exists = false }
end

METHODS['media.import'] = function(p)
    assert(p.scope == 'extra-metadata' and p.replace_policy == 'atomic_new_file' and not p.url)
    imports[#imports + 1] = p
    return { ok = true, accepted = true }
end

-- One game with a folder that has everything, among others that have none.
local function on_disk()
    games({ { id = 3 }, { id = 7, legacy_guid = GAME:upper() }, { id = 8, legacy_guid = '4f2504e0-4f89-11d3-9a0c-0305e82c3302' }, { id = 9 }, { id = 12 } }, 2)
    listed, imports = {}, {}
    folders = { games = '{"entries":[{"name":"' .. GAME:upper() .. '","is_dir":true},{"name":"notes","is_dir":true}]}', [ROOT] = [=[{"entries":[
        {"name":"logo.png","size":900,"modified":1},{"name":"VideoTrailer.mp4","size":5000,"modified":1},
        {"name":"VideoMicrotrailer.mp4","size":400,"modified":1},{"name":"Music Files","is_dir":true},
        {"name":"notes.txt","size":3},{"name":"SplashScreen.mp4","size":3}]}]=],
        [ROOT .. '/Music Files'] = '{"entries":[{"name":"b.mp3","size":8,"modified":1},{"name":"a.ogg","size":8,"modified":1}]}' }
    about(7)
end

local function scan()
    return json_decode(metadata_resolve(json_encode({ kind = 'metadata.resolve', job_id = 4, game_id = row.id, game = row })))
end

local function whole_library()
    local first = press('extra-metadata.scan_library')
    if queue[1] then
        return run_queue()
    end
    return first, 0
end

local function settings()
    return view('settings.extra-metadata').payload.rows
end

test('imports every recognised file and only lists the music, which the app cannot keep', function()
    on_disk()
    local result = press('extra-metadata.scan')
    same({ result.ok, result.found, result.imported, result.rejected }, { true, 5, 3, 0 })
    same({ imports[1].role, imports[2].role, imports[3].role, imports[1].path }, { 'logo', 'trailer', 'microtrailer', ROOT .. '/logo.png' })
end)

test('an unchanged folder costs no imports, a changed file is imported again', function()
    on_disk()
    scan()
    same({ scan().unchanged, #imports }, { 3, 3 })
    folders[ROOT] = folders[ROOT]:gsub('"size":900,"modified":1', '"size":900,"modified":2')
    same({ scan().imported, #imports }, { 1, 4 })
    press('extra-metadata.scan')
    same(#imports, 7)
end)

test('a logo refresh leaves unrequested videos available for the next scan', function()
    on_disk()
    local accept = METHODS['media.import']
    METHODS['media.import'] = function(p)
        if p.role == 'trailer' then return { ok = true, kept = true } end
        if p.role == 'microtrailer' then return { ok = true, skipped = true } end
        return accept(p)
    end
    local first = scan()
    METHODS['media.import'] = accept
    same({ first.ok, first.imported, first.failed }, { true, 1, 0 })
    same(kv['index:7'].files[2].imported, false)
    same(kv['index:7'].files[3].imported, false)
    local next_scan = scan()
    same({ next_scan.imported, imports[2].role, imports[3].role }, { 2, 'trailer', 'microtrailer' })
end)

-- What is stored now has to be recognised, or everything would be imported again.
test('the mark of a file stays as it was stored before', function()
    on_disk()
    scan()
    same(kv['index:7'].files[1].stamp, 'extra-metadata/3:900/1:1')
end)

test('badges show what the last scan found and drop deleted files', function()
    on_disk()
    same(view('game.badges'), nil)
    scan()
    local badges = view('game.badges').payload.badges
    same({ #badges, badges[1].label, badges[4].label }, { 4, 'Logotipo', 'Música' })
    folders[ROOT] = '{"entries":["Logo.png"]}'
    scan()
    same(#view('game.badges').payload.badges, 1)
    folders = {}
    same(scan().found, 0)
    same(view('game.badges'), nil)
end)

test('a refused import is said and tried again the next time', function()
    on_disk()
    refused['media.import'] = 'bad_media'
    fails(scan(), 'Los archivos están en la carpeta, pero PlayCaddy no pudo añadirlos')
    for _, file in ipairs(kv['index:7'].files) do
        same(file.imported, file.role == 'soundtrack')
    end
    refused = {}
    same(scan().imported, 3)
    refused['kv.set'] = 'failed'
    fails(press('extra-metadata.scan'), 'No se pudo guardar lo que se encontró')
end)

test('an unreadable or partial folder never erases the index', function()
    on_disk()
    scan()
    folders[ROOT] = '{"entries":[],"truncated":true}'
    fails(scan(), 'Hay demasiados archivos en la carpeta para leerlos de una vez')
    refused['fs.read'] = 'failed'
    fails(scan(), 'PlayCaddy no pudo leer la carpeta de Extra Metadata')
    same(#kv['index:7'].files, 5)
end)

test('links, other shapes, shell characters and reserved names are rejected', function()
    on_disk()
    folders[ROOT] = [=[{"entries":[
        {"name":"Logo.png","size":0},{"name":"VideoTrailer.mp4","size":9,"is_reparse":true},
        {"name":"VideoMicrotrailer.mp4","size":999999999999},{"name":"../Logo.png","size":5},
        {"name":"theme.mp3:x","size":5},null,"theme.exe",
        {"name":"Music Files","is_dir":true,"is_reparse":true}]}]=]
    local result = scan()
    same({ result.found, result.rejected, #imports }, { 0, 4, 0 })
    same(#listed, 1, 'never into a folder that is a link')
    folders[ROOT] = '{"entries":[{"name":"Music Files","is_dir":true,"is_symlink":true}]}'
    same({ scan().rejected, #listed }, { 1, 2 })
    folders[ROOT] = '{"entries":[{"name":"Music Files","is_dir":false}]}'
    same({ scan().found, #listed }, { 0, 3 })
    folders[ROOT] = '{"entries":[{"name":"Music Files","is_dir":true}]}'
    local names = json_array()
    for name in ('aux.mp3|nul.png|CON.mp3|COM1.ogg|LPT9.flac|conin$.mp3|COM¹.ogg|LPT².flac|LPT³.mp3|track&calc.mp3|bad;name.mp3|a`b.mp3|'
        .. 'a^b.wav|a..b.mp3|good.mp3'):gmatch('[^|]+') do
        names[#names + 1] = { name = name, size = 8, modified = 1 }
    end
    folders[ROOT .. '/Music Files'] = json_encode({ entries = names })
    same(scan().found, 1)
    same(kv['index:7'].files[1].path, ROOT .. '/Music Files/good.mp3')
    row = { id = 7, legacy_guid = '../../x' }
    fails(press('extra-metadata.scan'), 'Este juego no viene de Playnite, así que no tiene carpeta propia')
    same(metadata_resolve('{"game_id":9,"game":{"id":9}}'), 'null')
end)

test('a library scan reads only the folders there are, in as few jobs as fit', function()
    on_disk()
    local last, jobs = whole_library()
    same({ last.ok, last.games, last.found, last.imported, jobs }, { true, 1, 5, 3, 3 })
    same({ #listed, listed[1] }, { 3, 'games' })
    local rows = settings()
    same({ rows[1].value, rows[2].value, rows[3].value }, { '1/1/2026', '1', '5' })
    page_size = 1000
    same(select(2, whole_library()), 1)
end)

-- The run on his library read every game, 684 jobs, to end in a failure.
test('when the folder cannot be read it stops at once and says why', function()
    on_disk()
    refused['fs.read'] = 'unsupported'
    local last, jobs = whole_library()
    fails(last, 'PlayCaddy no pudo leer la carpeta de Extra Metadata')
    same({ jobs, settings()[2].value }, { 0, last.error })
end)

test('when no file can be added it does not try the rest of the library', function()
    on_disk()
    refused['media.import'] = 'failed'
    local last, jobs = whole_library()
    fails(last, 'Los archivos están en la carpeta, pero PlayCaddy no pudo añadirlos')
    same({ jobs, #queue }, { 1, 0 })
end)

test('a scan that stops says why, there and in the settings', function()
    for method, sentence in pairs({ ['jobs.enqueue'] = 'El repaso se quedó a medias, vuelve a intentarlo', ['games.query'] = 'No se pudo leer tu biblioteca' }) do
        on_disk()
        refused[method] = 'failed'
        fails(whole_library(), sentence)
        same(settings()[2].value, sentence)
    end
    refused['kv.set'] = 'failed'
    fails(whole_library(), 'No se pudo guardar lo que se encontró')
    fails(press('other'), 'Extra Metadata no conoce esa acción')
end)

test('the button for one game is only offered to a game that can have a folder', function()
    on_disk()
    same(view('game.context_actions').payload.actions[1].id, 'extra-metadata.scan')
    about(3)
    same(view('game.context_actions'), nil)
    same(view('settings.extra-metadata').more[1].payload.actions[1].id, 'extra-metadata.scan_library')
    same(settings()[1].value, 'Nunca')
end)

test('a scan that cannot read how far it was stops and says so', function()
    on_disk()
    press('extra-metadata.scan_library')
    refused['kv.get'] = 'failed'
    fails(run_job(table.remove(queue, 1)), 'El repaso se quedó a medias, vuelve a intentarlo')
end)

finish_tests()
