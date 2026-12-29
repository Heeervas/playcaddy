-- The short silent clip that Steam shows when the pointer rests on a game: six seconds in one small file, which is what
-- PlayCaddy moves in fullscreen. The trailers themselves are only given in pieces (HLS and DASH), which the app cannot keep.
-- The store answers without a key and publishes no limit; people who measured it count 200 requests in five minutes.
caddy.service('Steam', 1.5)

local KIND = 'Traer vídeos cortos de Steam'
-- One lookup and up to three downloads per game; leave room in the 180-second job.
local PAGE, TOGETHER = 500, 4
local MOVING = { microtrailer = true, trailer = true, video = true }

-- The number of the game in Steam: his own copy, or the page that its links name when it comes from another store.
local function app_of(game)
    return caddy.store_id(game, 'steam-library') or caddy.linked(game, '^https?://store%.steampowered%.com/app/(%d+)')
end

local UNUSABLE = { not_found = true, bad_media = true, too_large = true }

-- Highlighted movies first, in store order within each group. A missing clip says nothing about the next movie.
local function bring_clip(game_id, app)
    local body = caddy.fetch({ url = 'https://store.steampowered.com/api/appdetails?filters=movies&appids=' .. app }, {
        [app] = true, success = true, data = true, movies = true, id = true, highlight = true,
    })
    local record = body and body[app]
    if not body or type(record) == 'table' and record.success == false then
        return nil, 'not_found', 'Steam no tiene ficha de este juego; puede que ya no esté a la venta', 'no_match'
    elseif type(record) ~= 'table' or record.success ~= true or type(record.data) ~= 'table'
        or record.data.movies ~= nil and not caddy.is_list(record.data.movies) then
        caddy.stop('Steam ha contestado algo que no se entiende')
    end
    local movies = record.data.movies or {}
    local seen, count, reason = {}, 0, nil
    for _, highlighted in ipairs({ true, false }) do
        for _, movie in ipairs(movies) do
            local id = type(movie) == 'table' and movie.id
            if type(id) == 'number' and id > 0 and id <= 4294967295 and id % 1 == 0 and not seen[id]
                and (movie.highlight == true) == highlighted then
                seen[id], count = true, count + 1
                local url = ('https://video.akamai.steamstatic.com/store_trailers/%d/microtrailer.mp4'):format(id)
                local reply
                reply, reason = caddy.write('media.import', { game_id = game_id, role = 'microtrailer', url = url })
                if reply or not UNUSABLE[reason] or count == 3 then return reply, reason end
            end
        end
    end
    if count == 0 then return nil, 'not_found', 'Steam no tiene ningún vídeo de este juego' end
    return nil, reason
end

local function one(request)
    local game = caddy.game(request)
    local app = app_of(game) or caddy.skip('not_applicable', 'no se sabe qué juego de Steam es: no viene de Steam ni tiene un enlace a su página')
    local reply, reason, message, miss = bring_clip(game.id, app)
    if reason == 'not_found' then
        caddy.skip(miss or 'no_asset', message or 'Steam no tiene ningún vídeo corto de este juego')
    elseif not reply then
        caddy.stop(caddy.explain(reason, 'no se ha podido descargar el vídeo de Steam'), reason)
    end
    return caddy.finish(game, reply.kept and 'Se queda el vídeo corto que ya tenía el juego' or 'Steam ha puesto el vídeo corto')
end

-- ---- Every game that has no video at all ----

local function has_video(game)
    for _, file in ipairs(game.media or {}) do
        if MOVING[file.role] then return true end
    end
    return false
end

-- First the whole library is looked at, a page a job; what is found waits as pairs of numbers.
local function look(state)
    local games, after = caddy.page({ after_id = state.after, limit = PAGE, fields = { 'sources', 'links', 'media' } })
    local wanted = caddy.list()
    for _, game in ipairs(games) do
        local app = not has_video(game) and app_of(game)
        if app then wanted[#wanted + 1] = { game.id, app } end
    end
    if wanted[1] then
        state.lists, state.total = state.lists + 1, state.total + #wanted
        caddy.chain.put({ ['list:' .. state.lists] = wanted })
    end
    state.after = after
    if after then return caddy.chain.next(state) end
    state.looked = true
    if state.total == 0 then return caddy.chain.publish({ at = state.at, brought = 0, without = 0 }) end
    return caddy.chain.next(state)
end

local function bring(state, job)
    local wanted = caddy.chain.get('list:' .. state.list)
    local last = math.min(state.place + TOGETHER, #wanted)
    state.processed = state.processed or state.brought + state.without
    for i = state.place + 1, last do
        local reply, reason = bring_clip(wanted[i][1], wanted[i][2])
        if reply then
            if not reply.kept then state.brought = state.brought + 1 end
        elseif UNUSABLE[reason] then
            state.without = state.without + 1
        else
            -- Without the web or a place to keep them the rest would go the same way. This piece is done again.
            caddy.stop(caddy.explain(reason, 'no se han podido descargar los vídeos de Steam'), reason)
        end
    end
    state.processed = state.processed + last - state.place
    caddy.call('jobs.progress', { job_id = job, current = state.processed, total = state.total, status = KIND })
    state.place = last
    if last == #wanted then state.list, state.place = state.list + 1, 0 end
    if state.list > state.lists then
        return caddy.chain.publish({ at = state.at, brought = state.brought, without = state.without })
    end
    return caddy.chain.next(state)
end

local function start(request)
    return caddy.chain.start(KIND, { at = request.generated_at, after = 0, lists = 0, total = 0, list = 1, place = 0, processed = 0, brought = 0, without = 0 })
end

function action_invoke(raw)
    return caddy.answer(raw, function(request)
        if request.action_id == 'steam-trailers.all' then return start(request) end
        return one(request)
    end)
end

function job_run(raw)
    return caddy.answer(raw, function(request)
        return caddy.chain.run(request, function(state)
            if state.looked then return bring(state, request.job_id) end
            return look(state)
        end)
    end)
end

function metadata_resolve(raw) return caddy.answer(raw, one) end

local function settings()
    local kind, button = caddy.button('steam-trailers.all', 'Traer los que faltan')
    local last = caddy.chain.live()
    if not last then
        return 'text', { text = 'En pantalla completa, el juego que eliges se mueve si tiene un vídeo. Steam tiene uno corto de casi todos '
            .. 'los suyos, de unos 2 MB cada uno. El botón los trae para los juegos que no tienen ninguno.' }, kind, button
    end
    return 'metadata-rows', { rows = {
        { label = 'Último repaso', value = last.at and caddy.day(last.at) or 'Sin fecha' },
        { label = 'Vídeos traídos', value = caddy.thousands(last.brought) },
        { label = 'Sin vídeo en Steam', value = caddy.thousands(last.without) },
    } }, kind, button
end

function ui_resolve(raw)
    return caddy.show(raw, {
        ['settings.steam-trailers'] = settings,
        ['game.context_actions'] = function(game)
            if app_of(game) then return caddy.button('steam-trailers.fetch', 'Traer el vídeo corto de Steam') end
        end,
    })
end
