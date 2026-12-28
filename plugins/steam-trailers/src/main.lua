-- The trailer that Steam shows for a game. The store answers without a key.
-- The store does not publish a limit; people who measured it count 200 requests in five minutes.
caddy.service('Steam', 1.5)

local HOSTS = {
    ['video.akamai.steamstatic.com'] = true, ['video.fastly.steamstatic.com'] = true,
    ['cdn.akamai.steamstatic.com'] = true, ['shared.akamai.steamstatic.com'] = true,
}

local function app_of(game)
    return caddy.store_id(game, 'steam-library')
end

-- One whole file that the app can keep. Steam now lists its trailers only in pieces (HLS and DASH), which it cannot.
local function whole_file(movies)
    for _, movie in ipairs(movies) do
        for _, kind in ipairs({ 'mp4', 'webm' }) do
            local files = type(movie[kind]) == 'table' and movie[kind] or {}
            local url = tostring(files.max or files['480'] or ''):gsub('^http://', 'https://')
            if HOSTS[string.match(url, '^https://([^/]+)/') or ''] then
                return url
            end
        end
    end
    return nil
end

local function refresh(p)
    local game = caddy.game(p)
    local app = app_of(game) or caddy.stop('este juego no es de tu biblioteca de Steam')
    local body = caddy.fetch({ url = 'https://store.steampowered.com/api/appdetails?l=english&cc=US&appids=' .. app }, {
        [app] = true, success = true, data = true, steam_appid = true, movies = true, mp4 = true, webm = true, max = true, ['480'] = true,
        hls_h264 = true,
    })
    local record = body and body[app]
    if type(record) ~= 'table' or record.success ~= true or type(record.data) ~= 'table' then
        caddy.stop('Steam no tiene ficha de este juego; puede que ya no esté a la venta')
    elseif record.data.steam_appid ~= tonumber(app) then
        caddy.stop('Steam ha contestado con otro juego')
    end
    local movies = type(record.data.movies) == 'table' and record.data.movies or {}
    if #movies == 0 then
        caddy.stop('Steam no tiene ningún tráiler de este juego')
    end
    local url = whole_file(movies) or caddy.stop('Steam solo ofrece este tráiler por trozos, y PlayCaddy todavía no sabe juntarlos')
    local reply, reason = caddy.write('media.import', { game_id = game.id, role = 'trailer', url = url })
    if not reply then
        caddy.stop(caddy.explain(reason, 'no se ha podido descargar el tráiler de Steam'), reason)
    end
    return caddy.finish(game, reply.kept and 'Se queda el tráiler que ya tenía el juego' or 'Steam ha puesto el tráiler')
end

function metadata_resolve(raw)
    return caddy.answer(raw, refresh)
end
job_run, action_invoke = metadata_resolve, metadata_resolve

-- No button while Steam has only pieces: it could not do anything.
function ui_resolve(raw)
    return caddy.show(raw, {
        ['settings.steam-trailers'] = function()
            if caddy.load('totals') then
                return caddy.totals()
            end
        end,
    })
end
