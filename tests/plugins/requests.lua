-- What the kit does with the answers of a provider and with what a plugin remembers, against the stand-in in app.lua.
caddy.service('Faro', 1.5)

local PAGE = 'https://faro.test/a'
local work

function action_invoke(raw)
    return caddy.answer(raw, work)
end

local function ask(times)
    work = function()
        for _ = 1, times or 1 do
            caddy.fetch({ url = PAGE }, { id = true })
        end
        return { ok = true }
    end
end

test('the next request waits for the ones before it', function()
    library({ id = 7, name = 'Moonlit Harbor' })
    on(PAGE, '{"id":1}')
    ask(3)
    same(press('x').ok, true, 'one job asks what it needs')
    same(#asked, 3)
    local reply = press('x', 2)
    same(reply, { ok = false, error = 'Faro no deja preguntar tan seguido; prueba dentro de un minuto', retry_after_s = 3 })
    same(#asked, 3, 'nothing leaves while it waits')
    same(press('x', 3).ok, true)
    clock = clock - 200000
    same(press('x').ok, true, 'a clock that was moved back does not stop it for ever')
end)

test('waits as long as the provider asks', function()
    for _, case in ipairs({ { 429, 600000, 600, '10 minutos' }, { 429, 3000, 3, 'un minuto' }, { 429, nil, 60, 'un minuto' },
        { 503, 7200000, 7200, '2 horas' }, { 430, nil, 3600, '60 minutos' }, { 429, 9e12, 86400, '24 horas' } }) do
        library({ id = 7, name = 'Moonlit Harbor' })
        on(PAGE, 'busy', case[1], { retry_after_ms = case[2] })
        ask()
        local wanted = { ok = false, error = 'Faro ha pedido una pausa; prueba dentro de ' .. case[4], retry_after_s = case[3] }
        same(press('x'), wanted)
        same(press('x', 0), wanted)
        same(#asked, 1, 'no request while it waits')
        web = {}
        on(PAGE, '{"id":1}')
        same(press('x', case[3]).ok, true)
    end
end)

test('asks nothing when it cannot know or say that it is its turn', function()
    for _, method in ipairs({ 'kv.get', 'kv.set' }) do
        library({ id = 7, name = 'Moonlit Harbor' })
        on(PAGE, '{"id":1}')
        refused[method] = 'failed'
        ask()
        same(press('x').ok, false)
        same(#asked, 0)
    end
end)

test('says why there is no answer', function()
    for _, case in ipairs({
        { nil, nil, 'el servidor no contesta; mira si tienes conexión a internet y prueba otra vez' },
        { '{}', 500, 'Faro tiene un problema en este momento (respuesta 500); prueba más tarde' },
        { '{}', 503, 'Faro tiene un problema en este momento (respuesta 503); prueba más tarde' },
        { '{}', 403, 'Faro no deja que PlayCaddy le pregunte en este momento' },
        { '<!DOCTYPE html>', 200, 'Faro ha contestado algo que no se entiende' }, { '{"id":', 200, 'Faro ha contestado algo que no se entiende' },
        { '<!DOCTYPE html>', 502, 'Faro tiene un problema en este momento (respuesta 502); prueba más tarde' },
    }) do
        library({ id = 7, name = 'Moonlit Harbor' })
        if case[1] then
            on(PAGE, case[1], case[2])
        end
        ask()
        fails(press('x'), case[3])
    end
    library({ id = 7 })
    on(PAGE, 'nothing', 404)
    work = function()
        return { ok = caddy.fetch({ url = PAGE }, { id = true }) == nil }
    end
    same(press('x').ok, true, 'not found is an answer')
end)

test('the same game has the same title, but for the name of an edition', function()
    local function check(ours, theirs)
        library({ id = 7, name = ours })
        work = function(request)
            caddy.metadata.check_title(request.game, theirs)
            return { ok = true }
        end
        local reply = press('x')
        same(reply.ok, true)
        return reply.status ~= 'skipped'
    end
    for _, theirs in ipairs({ 'FARO™: Mar', 'Faro - Mar', 'Faro Mar: Game of the Year Edition', 'Faro Mar GOTY', 'Faro Mar - Digital Deluxe Edition',
        "Faro Mar Collector's Edition", "Faro Mar Digital Collector’s Edition", 'Faro Mar - Day One Edition', 'Faro Mar Limited Edition',
        'Faro Mar Digital Premium Edition', 'Faro Mar Digital Ultimate Edition', 'Faro Mar (Standard Edition)', 'Faro Mar Gold Edition', 'Faro Mar Premium Edition', 'Faro Mar Ultimate Edition', 'Faro Mar Complete Edition' }) do
        same(check('Faro Mar', theirs), true, theirs)
        same(check(theirs, 'Faro Mar'), true, theirs)
    end
    for _, theirs in ipairs({ 'Faro', 'Faro Mar 2', 'Faro Mar II', 'Faro Mar Remastered', 'Faro Mar Remake', 'Faro Mar HD', 'Faro Mar Definitive Edition',
        'Faro Mar Enhanced Edition', "Faro Mar Director's Cut", 'Faro Mar Anniversary Edition', 'Faro Mar Redux', 'Faro Mar Deluxe', 'Faro Mar Gold',
        'Faro Mar 2 Gold Edition', 'Faro Mar Special Edition', 'Faro Mar Legendary Edition', 'Gold Edition', '', caddy.null }) do
        same(check('Faro Mar', theirs), false, tostring(theirs))
    end
    same(check('Gold Edition', 'Deluxe Edition'), false)
    same(check('', ''), false)
end)

test('search and detail pages must agree on initials and every sequel number', function()
    local function expect(ours, theirs, matches)
        library({ id = 7, name = ours })
        for _, search in ipairs({ true, false }) do
            work = function(request)
                if search then
                    return { ok = caddy.metadata.choose(request.game, { { name = theirs } }).name == theirs }
                end
                caddy.metadata.check_title(request.game, theirs)
                return { ok = true }
            end
            local reply = press('x')
            if not matches then
                same({ reply.ok, reply.status, reply.reason }, { true, 'skipped', 'no_match' }, ours .. ' / ' .. theirs)
            else
                same(reply, { ok = true }, ours .. ' / ' .. theirs)
            end
        end
    end
    for _, title in ipairs({ 'Grand Theft Auto VI', 'Grand Theft Auto 6', 'GTA6' }) do
        expect('GTA VI', title, true)
        expect(title, 'GTA VI', true)
    end
    for _, title in ipairs({ 'Grand Theft Auto V', 'Grand Theft Auto IV', 'Grand Theft Auto III', 'Grand Theft Auto',
        'GTA V Mod', 'GTA VI Mod', 'Grand Theft Auto VI Remastered', 'GTA 16', 'GTA VI 2', 'GTA V I' }) do
        expect('GTA VI', title, false)
    end
    for short, title in pairs({ BG3 = "Baldur's Gate 3", RDR2 = 'Red Dead Redemption 2', TLOU = 'The Last of Us',
        FF7 = 'Final Fantasy VII', RE7 = 'Resident Evil VII', ['DMC V'] = 'Devil May Cry 5', ['GTA6'] = 'Grand Theft Auto VI',
        ['MGS 3'] = 'Metal Gear Solid III', ['LOU'] = 'The Last of Us', ['GW'] = 'God of War', ['ABC II'] = 'Alpha Bravo Charlie 2',
        ['COD 4'] = 'Call of Duty IV', ['TES V'] = 'The Elder Scrolls 5', ['Final Fantasy VII'] = 'Final Fantasy 7' }) do
        expect(short, title, true)
    end
    for i, roman in ipairs({ 'I','II','III','IV','V','VI','VII','VIII','IX','X','XI','XII','XIII','XIV','XV','XVI','XVII','XVIII','XIX','XX' }) do
        expect('Faro ' .. i, 'Faro ' .. roman, true)
    end
    local base = { name = 'Grand Theft Auto 6' }
    local edition = { name = 'Grand Theft Auto VI Deluxe Edition' }
    same(caddy.metadata.choose({ name = 'GTA VI' }, { edition, base }).name, base.name)
    same(caddy.metadata.choose({ name = 'BG3' }, { { name = "Baldur's Gate 3" }, { name = "Baldur's Gate III" } }, true), nil)
    expect('Faro 21', 'Faro XXI', false)
    expect('Grand Theft Auto', 'GTA VI', false)
end)

test('expanded searches keep the original spelling first and preserve the suffix', function()
    for short, title in pairs({ ['gta VI'] = 'Grand Theft Auto VI', RDR2 = 'Red Dead Redemption 2', BG3 = "Baldur's Gate 3",
        RE7 = 'Resident Evil 7', DMC = 'Devil May Cry', FF7 = 'Final Fantasy 7', COD = 'Call of Duty', TES = 'The Elder Scrolls',
        MGS = 'Metal Gear Solid', TLOU = 'The Last of Us', GOW = 'God of War', AC = "Assassin's Creed" }) do
        same(caddy.metadata.search_names({ name = short }), { short, title })
    end
    same(caddy.metadata.search_names({ name = 'MHW' }), { 'MHW' })
    same(caddy.metadata.search_names({ name = 'Returnal' }), { 'Returnal' })
end)

test('only a link that he saved may have another title', function()
    library({ id = 7, name = 'Skyrim' })
    local searched
    work = function(request)
        caddy.metadata.check_title(request.game, 'The Elder Scrolls V: Skyrim Special Edition', searched)
        return { ok = true }
    end
    skips(press('x'), 'no_match', 'Faro ha contestado con otro juego que se llama «The Elder Scrolls V: Skyrim Special Edition»')
    searched = true
    same(press('x').reason, 'no_match')
    searched = false
    same(press('x'), { ok = true })
end)

test('the marks of a dump are not part of the title, and nothing else in brackets is lost', function()
    for name, title in pairs({
        ['Super Mario World (USA)'] = 'Super Mario World', ['Faro (Europe) (En,Fr,De)'] = 'Faro', ['Faro (USA, Europe) (Rev 1) [!]'] = 'Faro',
        ['Faro (Japan) (v1.1) [b1]'] = 'Faro', ['Faro (World) (Rev A)'] = 'Faro', ['Faro (Europe) (En-GB,Pt-BR)'] = 'Faro', ['Faro (U) [!]'] = 'Faro',
    }) do
        same(caddy.metadata.search_names({ name = name }), { title }, name)
        same(caddy.metadata.choose({ name = name }, { { name = title } }, true).name, title, name)
    end
    for _, name in ipairs({ 'Faro (2017)', 'Faro (Classic)', 'Faro (USA) Tour', 'Faro (Disc 1)', 'Faro (Part 2, USA)', '(USA)', 'Faro [Remix]', 'Faro ()' }) do
        same(caddy.metadata.search_names({ name = name }), { name }, name)
    end
    same(caddy.metadata.search_names({ name = 'GTA 2 (USA)' }), { 'GTA 2', 'Grand Theft Auto 2' })
    same(caddy.metadata.choose({ name = 'Faro 2 (USA)' }, { { name = 'Faro' }, { name = 'Faro Mar (USA)' } }, true), nil)
end)

test('an artwork search says why it found nothing and what came close, and a refresh stays as it was', function()
    library({ id = 7, name = 'The Elder Scrolls V', release_date = '2011', links = json_array({ { url = 'https://faro.test/game/9' } }) })
    local rows, seen = {}, nil
    function media_search(raw)
        return caddy.media_search(raw, function(p)
            seen = p.game
            caddy.metadata.choose(p.game, rows)
        end)
    end
    local function found(name, id, date)
        return { name = name, dates = { date }, link = id and 'https://faro.test/game/' .. id }
    end
    rows = { found('The Elder Scrolls V: Skyrim Special Edition', 1, '2016-10-28'), found('No page'), found('<b>Morrowind</b>', 2), found('Again', 1),
        found('A', 3), found('B', 4), found('C', 5), found('D', 6) }
    same(search_art({ 'cover' }), { ok = true, candidates = json_array(), reason = 'no_match',
        message = 'Faro no tiene ningún juego que se llame exactamente así', suggestions = {
            { name = 'The Elder Scrolls V: Skyrim Special Edition', url = 'https://faro.test/game/1', year = 2016 },
            { name = '(b)Morrowind(/b)', url = 'https://faro.test/game/2' }, { name = 'A', url = 'https://faro.test/game/3' },
            { name = 'B', url = 'https://faro.test/game/4' }, { name = 'C', url = 'https://faro.test/game/5' } } })
    work = function(request)
        return { ok = true, id = caddy.metadata.choose(request.game, rows).link }
    end
    skips(press('x'), 'no_match', 'Faro no tiene ningún juego que se llame exactamente así')
    -- Of two with his title only those two are offered.
    row.name, row.release_date = 'Prey', nil
    rows = { found('Prey', 1, '2006-07-11'), found('Prey', 2, '2017-05-05'), found('Prey for the Gods', 3) }
    local reply = search_art({ 'cover' })
    same(reply.reason, 'ambiguous')
    same(#reply.suggestions, 2)
    same(reply.suggestions[2].year, 2017)
    rows = {}
    same(search_art({ 'cover' }).suggestions, nil, 'nothing came close, and nothing is left of the last search')
    -- What he types takes the place of the title, and of the link and the year that belong to it.
    local function typed(query)
        return json_decode(media_search(json_encode({ game_id = 7, game = row, roles = json_array({ 'cover' }), query = query })))
    end
    rows = { found('Skyrim', 1) }
    same(typed('Skyrim'), { ok = true, candidates = json_array() })
    same(seen, { id = 7, name = 'Skyrim' })
    for _, bad in ipairs({ '', ' ', 'a\nb', string.rep('a', 257), 5 }) do
        same(typed(bad).ok, false)
    end
end)

test('between an edition and the game itself it takes the one with his title', function()
    library({ id = 7, name = 'Faro Mar' })
    work = function(request)
        return { ok = true, id = caddy.metadata.choose(request.game, { { id = 1, name = 'Faro Mar Gold Edition' }, { id = 2, name = 'Faro: Mar' } }).id }
    end
    same(press('x').id, 2)
    row.name = 'Faro Mar GOTY'
    same(press('x').id, nil, 'two that could be are not clear')
end)

test('a sign that tells two games apart counts, and no other', function()
    local key = caddy.metadata.title_key
    for _, names in ipairs({
        { 'N', 'N+', 'N++', 'N++ 2' }, { 'Cave Story', 'Cave Story+' }, { 'Toki Tori 2', 'Toki Tori 2+' },
        { "Tony Hawk's Pro Skater 1 + 2", "Tony Hawk's Pro Skater 12", "Tony Hawk's Pro Skater 1", "Tony Hawk's Pro Skater 2" },
        { 'KINGDOM HEARTS HD 1.5 + 2.5 ReMIX', 'KINGDOM HEARTS HD 15 + 25 ReMIX', 'KINGDOM HEARTS HD 1.5 ReMIX' },
        { 'Tron 2.0', 'Tron 20' }, { 'Kingdom Hearts 358/2 Days', 'Kingdom Hearts 3582 Days' }, { 'Faro 1–2', 'Faro 12' },
        { 'DOOM + DOOM II', 'DOOM II' },
    }) do
        for a = 1, #names do
            for b = a + 1, #names do
                same(key(names[a]) ~= key(names[b]), true, names[a] .. ' and ' .. names[b])
                library({ id = 7, name = names[a] .. ' Deluxe Edition' })
                work = function(request)
                    return { ok = caddy.metadata.check_title(request.game, names[b]) == nil }
                end
                same(press('x').reason, 'no_match', names[a] .. ' and ' .. names[b])
            end
        end
    end
    for ours, theirs in pairs({
        ['KINGDOM HEARTS HD 1.5 +2.5 ReMIX'] = 'Kingdom Hearts HD 1.5 + 2.5 Remix', ['Warhammer 40,000: Darktide'] = 'Warhammer 40000 Darktide',
        ['Watch_Dogs 2'] = 'Watch Dogs2', ['Split/Second'] = 'Split Second', ['STEINS;GATE'] = 'Steins Gate', ['Orcs Must Die!'] = 'Orcs Must Die',
        ['FINAL FANTASY X/X-2 HD Remaster'] = 'Final Fantasy X | X-2 HD Remaster', ['Ratchet & Clank'] = 'Ratchet and Clank',
        ['Assassin’s Creed Chronicles – Russia'] = "Assassin's Creed Chronicles: Russia", ['N +'] = 'N+', ['DiRT Rally® 2.0'] = 'Dirt Rally 2.0',
    }) do
        same(key(ours), key(theirs))
    end
end)

test('searched details and search results use the same release checks', function()
    local function check(game, theirs)
        library({ id = 7, name = 'Prey', release_date = game.year, platforms = game.platforms })
        work = function(request)
            caddy.metadata.check_title(request.game, theirs, true)
            return { ok = true }
        end
        local reply = press('x')
        same(reply.ok, true)
        local chosen = caddy.metadata.choose(row, { theirs }, true)
        same(reply.status ~= 'skipped', chosen == theirs)
        return chosen == theirs
    end
    local old, new = { name = 'Prey', dates = { '2006-07-11' } }, { name = 'Prey', dates = { '2017-05-05' }, platforms = { 'PC' } }
    same(check({ year = '2006' }, old), true)
    same(check({ year = '2006' }, new), false, 'another year')
    same(check({ year = '2016-12' }, new), true, 'a year apart is still one release')
    same(check({}, new), true, 'he does not say the year')
    same(check({ year = '2006' }, { name = 'Prey' }), true, 'they do not say it')
    same(check({ platforms = json_array({ 'Microsoft Xbox 360' }) }, new), false, 'another machine')
    same(check({ year = '2017', platforms = json_array({ 'Microsoft Xbox 360', 'PC (Windows)' }) }, new), true)
end)

test('platform aliases select the right release without guessing when the platform is missing', function()
    local rows = { { name = 'Faro', platforms = { 'PlayStation 5' } }, { name = 'Faro', platforms = { 'PC (Windows)' } } }
    library({ id = 7, name = 'Faro' })
    work = function(request)
        local chosen = caddy.metadata.choose(request.game, rows)
        return { ok = true, platform = chosen.platforms[1] }
    end
    skips(press('x'), 'ambiguous', 'Faro tiene 2 juegos con ese nombre y no está claro cuál es el tuyo')
    row.platforms = json_array({ 'PS5' })
    same(press('x').platform, 'PlayStation 5')
    row.platforms = json_array({ 'Windows' })
    same(press('x').platform, 'PC (Windows)')
end)

test('of two pauses the longer one stays', function()
    caddy.service('Faro', 10)
    library({ id = 7, name = 'Moonlit Harbor' })
    on(PAGE, 'busy', 429, { retry_after_ms = 1000 })
    ask()
    same(press('x').retry_after_s, 10, 'its own pace is longer than what it was told')
    same(press('x', 1).retry_after_s, 9)
    same(#asked, 1)
    web[1].extra.retry_after_ms = 30000
    same(press('x', 9).retry_after_s, 30)
end)

test('a pause that cannot be kept ends with the reason of the app', function()
    library({ id = 7, name = 'Moonlit Harbor' })
    on(PAGE, 'busy', 429, { retry_after_ms = 40000 })
    refused['kv.set'] = function(p)
        return p.value.asked and 'cancelled'
    end
    ask()
    local reply = press('x')
    same({ reply.ok, reply.detail or '', reply.retry_after_s or '' }, { false, 'cancelled', '' })
end)

test('it remembers something of each game', function()
    library({ id = 7, name = 'Faro' })
    local seen
    work = function(request)
        caddy.remember(request.game, 'note', 'mine')
        seen = { caddy.recall(request.game, 'note'), caddy.recall({ id = 8, name = 'Faro' }, 'note') }
        return { ok = true }
    end
    press('x')
    same(seen, { 'mine' })
    row.name, row.sources = 'Faro 2', json_array({ { plugin_id = 'gog-library', store_game_id = '9' } })
    work = function(request)
        return { ok = caddy.recall(request.game, 'note') == 'mine' }
    end
    same(press('x').ok, true, 'whatever changes in it')
end)

finish_tests()
