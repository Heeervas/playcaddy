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
        return press('x').ok
    end
    for _, theirs in ipairs({ 'FARO™: Mar', 'Faro - Mar', 'Faro Mar: Game of the Year Edition', 'Faro Mar GOTY', 'Faro Mar - Digital Deluxe Edition',
        'Faro Mar (Standard Edition)', 'Faro Mar Gold Edition', 'Faro Mar Premium Edition', 'Faro Mar Ultimate Edition', 'Faro Mar Complete Edition' }) do
        same(check('Faro Mar', theirs), true, theirs)
        same(check(theirs, 'Faro Mar'), true, theirs)
    end
    for _, theirs in ipairs({ 'Faro', 'Faro Mar 2', 'Faro Mar II', 'Faro Mar Remastered', 'Faro Mar Remake', 'Faro Mar HD', 'Faro Mar Definitive Edition',
        'Faro Mar Enhanced Edition', "Faro Mar Director's Cut", 'Faro Mar Anniversary Edition', 'Faro Mar Redux', 'Faro Mar Deluxe', 'Faro Mar Gold',
        'Faro Mar 2 Gold Edition', 'Gold Edition', '', caddy.null }) do
        same(check('Faro Mar', theirs), false, tostring(theirs))
    end
    same(check('Gold Edition', 'Deluxe Edition'), false)
    same(check('', ''), false)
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

test('what it remembers belongs to a game and not to its number', function()
    library({ id = 7, name = 'Faro', sources = json_array({ { plugin_id = 'steam-library', store_game_id = '1' } }) })
    local seen
    local function look(again)
        work = function(request)
            if not again then
                caddy.remember(request.game, 'note', 'mine')
            end
            seen = caddy.recall(request.game, 'note')
            return { ok = true }
        end
        press('x')
        return seen
    end
    same(look(), 'mine')
    row.name, row.sources[2] = 'Faro 2', { plugin_id = 'gog-library', store_game_id = '9' }
    same(look(true), 'mine', 'another name, and one more store')
    row.sources = json_array({ row.sources[2] })
    same(look(true), nil, 'none of the copies it had')
    row.sources = nil
    same(look(true), nil, 'another name')
    same(look(), 'mine')
    row.release_date = '2021-01-01'
    same(look(true), 'mine', 'the year came later')
    look()
    row.release_date = '1999'
    same(look(true), nil, 'another year')
end)

finish_tests()
