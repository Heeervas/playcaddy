-- The short silent clip that Steam shows when the pointer rests on a game: six seconds in one small file, which is what
-- PlayCaddy moves in fullscreen. The trailers themselves are only given in pieces (HLS and DASH), which the app cannot keep.
-- The store answers without a key and publishes no limit; people who measured it count 200 requests in five minutes.
caddy.service('Steam', 1.5)

local KIND = 'Traer vídeos cortos de Steam'
-- Each game is one small question and one file; a job has 180 seconds.
local PAGE, TOGETHER = 500, 8
local MOVING = { microtrailer = true, trailer = true, video = true }

-- The number of the game in Steam: his own copy, or the page that its links name when it comes from another store.
local function app_of(game)
    return caddy.store_id(game, 'steam-library') or caddy.linked(game, '^https?://store%.steampowered%.com/app/(%d+)')
end

-- The address of the clip, or nothing and why.
local function clip_of(app)
    local body = caddy.fetch({ url = 'https://store.steampowered.com/api/appdetails?filters=movies&appids=' .. app }, {
        [app] = true, success = true, data = true, movies = true, id = true, highlight = true,
    })
    local record = body and body[app]
    if type(record) ~= 'table' or record.success ~= true then
        return nil, 'Steam no tiene ficha de este juego; puede que ya no esté a la venta'
    end
    local movies = type(record.data) == 'table' and type(record.data.movies) == 'table' and record.data.movies or {}
    local chosen
    for _, movie in ipairs(movies) do
        local id = type(movie) == 'table' and movie.id
        if type(id) == 'number' and id > 0 and id % 1 == 0 and (not chosen or movie.highlight == true and not chosen.highlight) then
            chosen = movie
        end
    end
    if not chosen then return nil, 'Steam no tiene ningún vídeo de este juego' end
    return ('https://video.akamai.steamstatic.com/store_trailers/%d/microtrailer.mp4'):format(chosen.id)
end

local function keep(id, url)
    return caddy.write('media.import', { game_id = id, role = 'microtrailer', url = url })
end

local function one(request)
    local game = caddy.game(request)
    local url, why = clip_of(app_of(game) or caddy.stop('no se sabe qué juego de Steam es: no viene de Steam ni tiene un enlace a su página'))
    if not url then caddy.stop(why) end
    local reply, reason = keep(game.id, url)
    if not reply then
        caddy.stop(reason == 'not_found' and 'Steam no tiene ningún vídeo corto de este juego'
            or caddy.explain(reason, 'no se ha podido descargar el vídeo de Steam'), reason)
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
    for i = state.place + 1, last do
        local url = clip_of(wanted[i][2])
        local reply, reason
        if url then reply, reason = keep(wanted[i][1], url) end
        if reply then
            state.brought = state.brought + 1
        elseif not url or reason == 'not_found' or reason == 'bad_media' or reason == 'too_large' then
            state.without = state.without + 1
        else
            -- Without the web or a place to keep them the rest would go the same way. This piece is done again.
            caddy.stop(caddy.explain(reason, 'no se han podido descargar los vídeos de Steam'), reason)
        end
    end
    caddy.call('jobs.progress', { job_id = job, current = state.brought + state.without, total = state.total, status = KIND })
    state.place = last
    if last == #wanted then state.list, state.place = state.list + 1, 0 end
    if state.list > state.lists then
        return caddy.chain.publish({ at = state.at, brought = state.brought, without = state.without })
    end
    return caddy.chain.next(state)
end

local function start(request)
    return caddy.chain.start(KIND, { at = request.generated_at, after = 0, lists = 0, total = 0, list = 1, place = 0, brought = 0, without = 0 })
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
