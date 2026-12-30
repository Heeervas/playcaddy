-- Which games of his library lack a picture or a video, how many they are and, if he wants, a list of each.
caddy.service('Media Tools')

local KIND, LISTS = 'Revisar las imágenes', 'Hacer las listas de imágenes'
local PAGE = 500

-- In the order of the card. Each is there when the game has a file of one of these kinds.
local PLACES = {
    { key = 'cover', name = 'Sin portada', roles = { cover = true } },
    { key = 'background', name = 'Sin fondo', roles = { background = true } },
    { key = 'logo', name = 'Sin logotipo', roles = { logo = true } },
    { key = 'icon', name = 'Sin icono', roles = { icon = true } },
    { key = 'video', name = 'Sin ningún vídeo', roles = { microtrailer = true, trailer = true, video = true } },
}

local function has(game, roles)
    for _, file in ipairs(game.media or {}) do
        if roles[file.role] then return true end
    end
    return false
end

-- He asked for lists: they follow the last review.
local function queue_lists()
    if not caddy.write('jobs.enqueue', { kind = LISTS, priority = 'background', payload = { asked = caddy.now() } }) then
        caddy.stop('No se pudieron hacer las listas, vuelve a intentarlo')
    end
end

local function look(state)
    local games, after = caddy.page({ after_id = state.after, limit = PAGE, fields = { 'media' } })
    local found = {}
    state.pages, state.games = state.pages + 1, state.games + #games
    for _, place in ipairs(PLACES) do
        local lacking = caddy.list()
        for _, game in ipairs(games) do
            if not has(game, place.roles) then lacking[#lacking + 1] = game.id end
        end
        state.counts[place.key] = (state.counts[place.key] or 0) + #lacking
        found[place.key .. ':' .. state.pages] = lacking
    end
    caddy.chain.put(found, true)
    state.after = after
    if after then return caddy.chain.next(state) end
    local done = caddy.chain.publish({ at = state.at, games = state.games, pages = state.pages, counts = state.counts })
    if caddy.load('lists') then queue_lists() end
    return done
end

-- All of them each time, so that one that is complete goes away.
local function make_lists()
    local summary, get = caddy.chain.live()
    local wanted = caddy.load('lists')
    for _, place in ipairs(PLACES) do
        local ids = caddy.list()
        for page = 1, wanted and summary and summary.pages or 0 do
            for _, id in ipairs(get(place.key .. ':' .. page) or {}) do ids[#ids + 1] = id end
        end
        -- A game that he has deleted since is no reason to do without the list.
        if ids[1] then
            local there = caddy.list()
            for first = 1, #ids, PAGE do
                local some = caddy.list()
                for i = first, math.min(first + PAGE - 1, #ids) do some[#some + 1] = ids[i] end
                local known = caddy.games(some, { fields = { 'name' } })
                for _, id in ipairs(some) do
                    if known[id] then there[#there + 1] = id end
                end
            end
            ids = there
        end
        local done, why = caddy.write('collections.update', { key = place.key, name = place.name, game_ids = ids })
        if not done then caddy.stop('No se pudieron hacer las listas, vuelve a intentarlo', why) end
    end
    return { ok = true }
end

local function press(request)
    if request.action_id == 'media-tools.review' then
        return caddy.chain.start(KIND, { at = request.generated_at, after = 0, pages = 0, games = 0, counts = {} })
    elseif request.action_id == 'media-tools.lists' then
        caddy.store('lists', not caddy.load('lists') or nil)
        queue_lists()
        return { ok = true }
    end
    caddy.stop('Media Tools no conoce esa acción')
end

function action_invoke(raw) return caddy.answer(raw, press) end

function job_run(raw)
    return caddy.answer(raw, function(request)
        if request.kind == LISTS then return make_lists() end
        return caddy.chain.run(request, look)
    end)
end

local function settings()
    local last = caddy.chain.live()
    if not last then
        return 'text', { text = 'Busca los juegos a los que les falta la portada, el fondo, el logotipo, el icono o un vídeo.' },
            caddy.button('media-tools.review', 'Revisar las imágenes')
    end
    local rows = { { label = 'Última revisión', value = last.at and caddy.day(last.at) or 'Sin fecha' } }
    local lacking = false
    for _, place in ipairs(PLACES) do
        local count = last.counts[place.key] or 0
        lacking = lacking or count > 0
        rows[#rows + 1] = { label = place.name, value = count == 0 and 'Ninguno' or count == 1 and '1 juego' or caddy.thousands(count) .. ' juegos' }
    end
    local actions = { { id = 'media-tools.review', label = 'Revisar otra vez' } }
    local on = caddy.load('lists') and true or false
    if lacking or on then actions[2] = { id = 'media-tools.lists', label = 'Mostrarlos en el filtro «Lista»', on = on } end
    return 'metadata-rows', { rows = rows }, 'actions', { actions = actions }
end

function ui_resolve(raw)
    return caddy.show(raw, { ['settings.media-tools'] = settings })
end
