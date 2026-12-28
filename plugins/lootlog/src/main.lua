-- How he got each game: what Playnite knew about it first, and what he says with a button.
caddy.service('LootLog')

local WAYS = {
    { id = 'bought', button = 'Lo compré', row = 'Comprado', total = 'Comprados' },
    { id = 'gift', button = 'Me lo regalaron', row = 'Regalado', total = 'Regalados' },
    { id = 'free', button = 'Era gratis', row = 'Gratis', total = 'Gratis' },
    { id = 'bundle', button = 'Venía en un pack', row = 'En un pack', total = 'En un pack' },
    { id = 'plan', button = 'Está en una suscripción', row = 'Con una suscripción', total = 'Con una suscripción' },
}

-- { [game] = { way, at } }: one value, so that the card can count it.
local function ledger()
    local kept, reason = caddy.load('ledger')
    if reason then
        caddy.stop(caddy.explain(reason, 'no se ha podido leer lo que habías apuntado; prueba otra vez'), reason)
    end
    return kept or {}
end

local function number(game)
    return string.format('%.0f', game.id)
end

local function way_of(id)
    for _, way in ipairs(WAYS) do
        if way.id == id then
            return way
        end
    end
end

-- Playnite's name for where the game is from tells one thing: that it came with a subscription.
local function from_playnite(game)
    for _, name in ipairs(game.source_names or {}) do
        if name == 'Xbox Game Pass' or name == 'XCloud' then
            return 'Con una suscripción (' .. name .. '), según Playnite'
        end
    end
end

function action_invoke(raw)
    return caddy.answer(raw, function(request)
        local game = caddy.game(request)
        if request.action_id == 'lootlog.open' then
            caddy.store('open', game.id)
            return caddy.finish(nil, 'Elige cómo conseguiste ' .. game.name .. ' al final de su página')
        end
        local choice = request.action_id:match('^lootlog%.record%.(%a+)$')
        local way, kept = way_of(choice), ledger()
        if not way and choice ~= 'none' then
            caddy.stop('LootLog no conoce esa opción')
        end
        kept[number(game)] = way and { way = way.id, at = caddy.now() } or nil
        caddy.store('ledger', kept)
        caddy.store('open', nil)
        return caddy.finish(nil, way and game.name .. ': ' .. way.row:lower() or 'Olvidado cómo conseguiste ' .. game.name)
    end)
end

local function choices(game)
    if caddy.load('open') ~= game.id then
        return nil
    end
    local actions = {}
    for i, way in ipairs(WAYS) do
        actions[i] = { id = 'lootlog.record.' .. way.id, label = way.button }
    end
    if ledger()[number(game)] then
        actions[#actions + 1] = { id = 'lootlog.record.none', label = 'Olvidar lo que apunté' }
    end
    return 'actions', { actions = actions }
end

local function on_page(game)
    local kept = ledger()[number(game)]
    local way = kept and way_of(kept.way)
    local value = way and way.row .. ', apuntado el ' .. caddy.day(kept.at) or from_playnite(game)
    if value then
        return 'metadata-rows', { rows = { { label = 'Cómo lo conseguiste', value = value } } }
    end
end

local function card()
    local counts, rows = {}, {}
    for _, kept in pairs(ledger()) do
        counts[kept.way] = (counts[kept.way] or 0) + 1
    end
    for _, way in ipairs(WAYS) do
        if counts[way.id] then
            rows[#rows + 1] = { label = way.total, value = caddy.thousands(counts[way.id]) }
        end
    end
    if #rows == 0 then
        rows[1] = { label = 'Juegos apuntados', value = 'Ninguno todavía; se apuntan desde el menú de cada juego' }
    end
    return 'metadata-rows', { rows = rows }
end

function ui_resolve(raw)
    return caddy.show(raw, {
        ['game.context_actions'] = function()
            return caddy.button('lootlog.open', 'Apuntar cómo lo conseguí')
        end,
        ['details.details'] = on_page, ['details.notes'] = choices, ['settings.lootlog'] = card,
    })
end
