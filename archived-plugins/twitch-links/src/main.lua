-- A link to the game's page on Twitch, once Twitch says that it has one. The app signs the requests.
-- 800 requests a minute: https://dev.twitch.tv/docs/api/guide/#twitch-rate-limits
caddy.service('Twitch', 0.1)

local DIRECTORY = 'https://www.twitch.tv/directory/category/'

local function has_link(game)
    for _, link in ipairs(type(game.links) == 'table' and game.links or {}) do
        if string.find(tostring(link.url), 'twitch%.tv/directory/') then
            return true
        end
    end
    return false
end

-- Twitch makes the address from the name of the page: "Baldur's Gate 3" is baldurs-gate-3.
local function slug(name)
    return (caddy.unaccent(name):lower():gsub("'", ''):gsub('\226\128\153', '')
        :gsub('[^a-z0-9]+', '-'):gsub('^%-', ''):gsub('%-$', ''))
end

local function add(p)
    local game = caddy.game(p)
    if has_link(game) then
        return caddy.finish(game, 'Este juego ya tiene su enlace a Twitch')
    end
    local body = caddy.fetch({ url = 'https://api.twitch.tv/helix/games?name=' .. caddy.url_encode(game.name), auth_handle = caddy.key('twitch') },
        { data = true, name = true })
    local found = body and type(body.data) == 'table' and body.data[1]
    if not found or caddy.metadata.title_key(found.name) ~= caddy.metadata.title_key(game.name) or slug(found.name) == '' then
        caddy.stop('Twitch no tiene ninguna página que se llame exactamente así')
    end
    local link = { name = 'Twitch', url = DIRECTORY .. slug(found.name) }
    local reply, reason = caddy.write('games.propose', { game_id = game.id, metadata = { links = caddy.list({ link }) } })
    if not reply then
        caddy.stop(caddy.explain(reason, 'PlayCaddy no ha podido guardar el enlace'), reason)
    end
    local after, why = caddy.find_game(game.id)
    if not after then
        caddy.stop('PlayCaddy no ha podido comprobar si el enlace se ha guardado; mira la ficha del juego', why)
    elseif not has_link(after) then
        return caddy.finish(game, 'Los enlaces de este juego los pusiste tú, así que no se han tocado')
    end
    return caddy.finish(game, 'Twitch: enlace añadido')
end

function metadata_resolve(raw)
    return caddy.answer(raw, add)
end
job_run, action_invoke = metadata_resolve, metadata_resolve

function ui_resolve(raw)
    return caddy.show(raw, {
        ['game.context_actions'] = function(game)
            if game.name and not has_link(game) then
                return caddy.button('twitch-links.add', 'Añadir el enlace a Twitch')
            end
        end,
        ['settings.twitch-links'] = caddy.totals,
    })
end
