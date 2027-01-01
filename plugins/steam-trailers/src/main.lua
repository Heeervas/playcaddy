-- Steam publishes no limit; measured at 200 lookups in five minutes.
caddy.service('Steam', 1.5)

local CONFIGURE = 'steam-trailers.configure'
local KIND = 'Traer vídeos de juegos'
local NOTE = 'Configura la ruta de ffmpeg / yt-dlp en Ajustes → Plugins → Steam Trailers para descargar tráilers completos con audio'
local QUALITY = { ['720p'] = '720p', ['1080p'] = '1080p', micro_only = 'Solo vídeo corto' }
local DEFAULT_SUFFIX = 'gameplay showcase no commentary'
local fields

-- The two file controls belong to the host. A cleared field must also clear
-- the plugin's snapshot; the host never executes a path from plugin KV.
function initialize(raw)
    fields = caddy.decode(raw).settings or {}
end

local function options()
    local saved, reason = caddy.load('config')
    if reason then caddy.stop('No se pudieron leer los ajustes de los vídeos', reason) end
    local cfg = type(saved) == 'table' and saved or {}
    if not QUALITY[cfg.quality] then cfg.quality = '720p' end
    if type(cfg.youtube_fallback) ~= 'boolean' then cfg.youtube_fallback = true end
    local paths = fields or cfg
    cfg.ffmpeg_path, cfg.ytdlp_path = paths.ffmpeg_path or '', paths.ytdlp_path or ''
    return cfg
end

local function valid_path(path, name)
    if path == '' then return true end
    if type(path) ~= 'string' or #path > 1024 or path:find('[%c"<>|?*]') then return false end
    local plain = path:lower():gsub('\\', '/')
    local rest = plain:match('^%a:/(.+)$') or plain:match('^/([^/].*)$')
    if not rest or rest:sub(1, 1) == '/' or rest:find(':') or rest:find('//', 1, true) or rest:find('[%. ]/') then return false end
    local leaf = plain:match('([^/]+)$')
    return leaf == name or leaf == name .. '.exe'
end

local function configure(request)
    local cfg = options()
    local choice = request.action_id:match('^steam%-trailers%.configure%.([%w_]+)$')
    if not choice and request.action_id ~= CONFIGURE then caddy.stop('Acción desconocida') end
    if choice == 'youtube' then cfg.youtube_fallback = not cfg.youtube_fallback
    elseif choice then cfg.quality = choice end
    for _, key in ipairs({ 'quality', 'ffmpeg_path', 'ytdlp_path', 'youtube_fallback', 'youtube_query_suffix' }) do
        if request[key] ~= nil then cfg[key] = request[key] end
    end
    if not QUALITY[cfg.quality] or type(cfg.youtube_fallback) ~= 'boolean' then caddy.stop('Elige una calidad y una opción de YouTube válidas') end
    if cfg.youtube_query_suffix ~= nil and type(cfg.youtube_query_suffix) ~= 'string' then caddy.stop('Indica un texto de búsqueda') end
    if not valid_path(cfg.ffmpeg_path, 'ffmpeg') or not valid_path(cfg.ytdlp_path, 'yt-dlp') then
        caddy.stop('Indica la ruta completa de ffmpeg.exe o yt-dlp.exe, o déjala en blanco')
    end
    if fields and (cfg.ffmpeg_path ~= (fields.ffmpeg_path or '') or cfg.ytdlp_path ~= (fields.ytdlp_path or '')) then
        caddy.stop('Guarda primero las rutas en la ficha de Steam Trailers')
    end
    caddy.store('config', cfg)
    return { ok = true, message = 'Ajustes guardados: ' .. QUALITY[cfg.quality] }
end

local function youtube_id(id)
    if type(id) == 'string' and #id == 11 and id:match('^[%w_%-]+$') then return id end
end

local function youtube_link(game)
    for _, link in ipairs(game.links or {}) do
        local url = tostring(link.url or '')
        -- What he copies may say more than the video, as the second or who shared it (&t=30s, ?si=...). A list is no trailer.
        local page, rest = url:match('^https?://([^?#]+)%??([^#]*)')
        local id = page and page:match('^youtu%.be/([%w_%-]+)$')
        if page == 'www.youtube.com/watch' or page == 'youtube.com/watch' then
            id = ('&' .. rest .. '&'):match('&v=([%w_%-]+)&')
        end
        if rest and ('&' .. rest):find('&list=', 1, true) then id = nil end
        if youtube_id(id) then return id end
    end
end

-- Preserve UTF-8 boundaries. The host independently validates the final terms.
local function terms(text, limit)
    if type(text) ~= 'string' then return '' end
    if #text > limit then
        while text:byte(limit + 1) >= 128 and text:byte(limit + 1) < 192 do limit = limit - 1 end
        text = text:sub(1, limit)
    end
    return text:gsub('[%c%%"<>|/\\;`$#@%[%]{}^~_=+*]', ' '):gsub('™', ''):gsub('®', '')
        :gsub('%-%-+', ' '):gsub('^[%s%-:]+', ''):gsub('%s+', ' '):gsub(' $', '')
end

local function build_youtube_query(name, suffix)
    local tail = terms(suffix, 120)
    if tail == '' then tail = DEFAULT_SUFFIX end
    local title = terms(name, 159 - #tail)
    if title ~= '' then return title .. ' ' .. tail end
end

-- Decide independently: a library with clips can still be missing every full trailer.
local function wanted(game, cfg)
    local clip, full = true, cfg.quality ~= 'micro_only'
    for _, file in ipairs(game.media or {}) do
        if file.role == 'microtrailer' then clip = false end
        if file.role == 'trailer' or file.role == 'video' then full = false end
    end
    local app = caddy.store_id(game, 'steam-library') or caddy.linked(game, '^https?://store%.steampowered%.com/app/(%d+)')
    local gog = full and (caddy.store_id(game, 'gog-library') or caddy.linked(game, '^https?://www%.gogdb%.org/product/(%d+)'))
    local rawg = full and caddy.linked(game, '^https?://rawg%.io/games/([%w-]+)/?$')
    local yt = full and cfg.youtube_fallback and youtube_link(game)
    local search = full and cfg.youtube_fallback and cfg.ytdlp_path ~= '' and type(game.name) == 'string' and game.name:find('%S')
    if app and (clip or full) or gog or rawg or yt or search then
        return { id = game.id, app = app, clip = clip and app ~= nil, full = full, gog = gog, rawg = rawg, yt = yt, name = search and game.name }
    end
end

local function movies_for(app)
    if not app then return {} end
    local body = caddy.fetch({ url = 'https://store.steampowered.com/api/appdetails?filters=movies&appids=' .. app }, {
        [app] = true, success = true, data = true, movies = true, id = true, highlight = true,
        mp4 = true, max = true, ['480'] = true, hls_h264 = true, youtube_id = true,
    })
    local record = body and body[app]
    if not body or type(record) == 'table' and record.success == false then return {}, true end
    if type(record) ~= 'table' or record.success ~= true or type(record.data) ~= 'table'
        or record.data.movies ~= nil and not caddy.is_list(record.data.movies) then
        caddy.stop('Steam ha contestado algo que no se entiende')
    end
    local ordered = {}
    for _, highlighted in ipairs({ true, false }) do
        for _, movie in ipairs(record.data.movies or {}) do
            if type(movie) == 'table' and (movie.highlight == true) == highlighted then ordered[#ordered + 1] = movie end
        end
    end
    return ordered
end

local UNUSABLE = { not_found = true, bad_media = true, too_large = true }
local function bring_clip(game, movies)
    local seen, count, reason = {}, 0, nil
    for _, movie in ipairs(movies) do
        local id = movie.id
        if type(id) == 'number' and id > 0 and id <= 4294967295 and id % 1 == 0 and not seen[id] then
            seen[id], count = true, count + 1
            local url = ('https://video.akamai.steamstatic.com/store_trailers/%d/microtrailer.mp4'):format(id)
            local reply
            reply, reason = caddy.write('media.import', { game_id = game.id, role = 'microtrailer', url = url })
            if reply or not UNUSABLE[reason] or count == 3 then return reply, reason end
        end
    end
    return nil, reason
end

local CDN = { ['video.akamai.steamstatic.com'] = true, ['video.fastly.steamstatic.com'] = true,
    ['cdn.akamai.steamstatic.com'] = true, ['cdn.cloudflare.steamstatic.com'] = true,
    ['videos.gog-statics.com'] = true, ['media.rawg.io'] = true }

local function video_url(url, suffix)
    if type(url) ~= 'string' or #url > 8192 or url:find('[%s%c"\\#]') then return false end
    local host, path = url:match('^https://([^/]+)/([^?]+)')
    return CDN[host] and path:sub(-#suffix) == suffix
end

local function import(game, cfg, source)
    source.game_id, source.role = game.id, 'trailer'
    if not source.url then
        source.operation, source.quality = 'media.import_trailer', cfg.quality
    end
    local reply, why = caddy.write('media.import', source)
    if why == 'cancelled' or why == 'permission_denied' or why == 'rate_limited' then
        caddy.stop(caddy.explain(why, 'No se pudo traer el tráiler'), why)
    end
    return reply
end

-- Optional catalogue probes: no title matching, no sharing another plugin's credentials.
local function catalogue(url, handle)
    local reply = caddy.call('http.request', { url = url, auth_handle = handle, timeout_ms = 10000, max_response_bytes = 131072 })
    if reply and reply.status_code == 200 and type(reply.body) == 'string' then
        local body = caddy.decode(reply.body)
        if type(body) == 'table' then return body end
    end
    return {}
end

local function other_stores(game, cfg)
    if game.gog then
        local product = catalogue('https://api.gog.com/products/' .. game.gog .. '?expand=videos')
        if tonumber(product.id) == tonumber(game.gog) and caddy.is_list(product.videos) then
            for i = 1, math.min(3, #product.videos) do
                local item = product.videos[i]
                if type(item) == 'table' then
                    if item.provider == 'youtube' then game.yt = game.yt or youtube_id(item.video_id) end
                    local url = item.mp4 or item.url
                    if video_url(url, '.mp4') then
                        local reply = import(game, cfg, { url = url })
                        if reply then return reply end
                    end
                end
            end
        end
    end
    if game.rawg then
        local auth = caddy.call('auth.request', { provider = 'rawg', interactive = false })
        if not auth or not auth.ok or not auth.handle then return end
        local body = catalogue('https://api.rawg.io/api/games/' .. game.rawg .. '/movies', auth.handle)
        for _, item in ipairs(caddy.is_list(body.results) and body.results or {}) do
            local data = type(item) == 'table' and item.data
            local url = type(data) == 'table' and data.max
            if video_url(url, '.mp4') then return import(game, cfg, { url = url }) end
        end
    end
end

local function bring_full(game, cfg, movies)
    local hls, tried = nil, 0
    for _, movie in ipairs(movies) do
        game.yt = game.yt or youtube_id(movie.youtube_id)
        if not hls and video_url(movie.hls_h264, '.m3u8') then hls = movie.hls_h264 end
        if type(movie.mp4) == 'table' then
            for _, key in ipairs({ 'max', '480' }) do
                local url = movie.mp4[key]
                if tried < 3 and video_url(url, '.mp4') then
                    tried = tried + 1
                    local reply = import(game, cfg, { url = url })
                    if reply then return reply end
                end
            end
        end
    end
    if hls then
        local reply = import(game, cfg, { hls_url = hls })
        if reply then return reply end
    end
    local reply = other_stores(game, cfg)
    if reply then return reply end
    if not cfg.youtube_fallback then return end
    if game.yt then
        reply = import(game, cfg, { youtube_id = game.yt })
        if reply then return reply end
    end
    if game.name then
        local query = build_youtube_query(game.name, fields and fields.youtube_query_suffix or cfg.youtube_query_suffix)
        if query then return import(game, cfg, { youtube_search = query }) end
    end
end

local function bring_game(game, cfg)
    local movies, missing = movies_for(game.app)
    local clip, why
    if game.clip then clip, why = bring_clip(game, movies) end
    if why and not UNUSABLE[why] then caddy.stop(caddy.explain(why, 'no se ha podido descargar el vídeo de Steam'), why) end
    local full = game.full and bring_full(game, cfg, movies)
    if full and not full.kept then return true, 'Tráiler completo guardado' end
    if clip then return not clip.kept, clip.kept and 'Se queda el vídeo corto que ya tenía el juego' or 'Steam ha puesto el vídeo corto' end
    if full then return false, 'Se conserva el tráiler que ya tenía el juego' end
    if missing then return nil, 'Steam no tiene ficha de este juego; puede que ya no esté a la venta', 'no_match' end
    if not game.clip then return nil, NOTE end
    if why and why ~= 'not_found' then return nil, caddy.explain(why, 'no se ha podido descargar el vídeo de Steam'), why end
    return nil, why and 'Steam no tiene ningún vídeo corto de este juego' or 'Steam no tiene ningún vídeo de este juego'
end

local function one(request)
    local game, cfg = caddy.game(request), options()
    local item = wanted(game, cfg) or caddy.skip('not_applicable', 'No hay una fuente de vídeo pendiente para este juego')
    local brought, line, why = bring_game(item, cfg)
    if brought == nil then
        if UNUSABLE[why] then caddy.stop(line, why) end
        caddy.skip(why or 'no_asset', line)
    end
    return caddy.finish(game, line)
end

-- Save only IDs. Re-read sources, media and preferences before each long job.
local function look(state, cfg)
    local games, after = caddy.page({ after_id = state.after, limit = 100, fields = { 'name', 'sources', 'links', 'media' } })
    local ids = caddy.list()
    for _, game in ipairs(games) do
        if wanted(game, cfg) then ids[#ids + 1] = game.id end
    end
    if ids[1] then
        state.lists, state.total = state.lists + 1, state.total + #ids
        caddy.chain.put({ ['list:' .. state.lists] = ids })
    end
    state.after = after
    if not after then state.looked = true end
    if state.looked and state.total == 0 then return caddy.chain.publish({ at = state.at, brought = 0, without = 0 }) end
    return caddy.chain.next(state)
end

local function bring(state, job, cfg)
    local ids = caddy.chain.get('list:' .. state.list)
    local last = math.min(state.place + (cfg.quality == 'micro_only' and 4 or 1), #ids)
    for i = state.place + 1, last do
        local id = type(ids[i]) == 'table' and ids[i][1] or ids[i] -- jobs queued by v1.0
        local game, reason = caddy.find_game(id, { 'id', 'name', 'sources', 'links', 'media' })
        if reason and reason ~= 'not_found' then caddy.stop('No se pudo leer la biblioteca', reason) end
        local item = game and wanted(game, cfg)
        if item then
            local changed = bring_game(item, cfg)
            if changed then state.brought = state.brought + 1
            elseif changed == nil then state.without = state.without + 1 end
        end
    end
    state.processed = state.processed + last - state.place
    caddy.call('jobs.progress', { job_id = job, current = state.processed, total = state.total, status = KIND })
    state.place = last
    if last == #ids then state.list, state.place = state.list + 1, 0 end
    if state.list > state.lists then return caddy.chain.publish({ at = state.at, brought = state.brought, without = state.without }) end
    return caddy.chain.next(state)
end

function action_invoke(raw)
    return caddy.answer(raw, function(request)
        if request.action_id == 'steam-trailers.all' then
            return caddy.chain.start(KIND, { at = request.generated_at, after = 0, lists = 0, total = 0, list = 1, place = 0, processed = 0, brought = 0, without = 0 })
        end
        if request.action_id == 'steam-trailers.fetch' then return one(request) end
        return configure(request)
    end)
end

function job_run(raw)
    return caddy.answer(raw, function(request)
        return caddy.chain.run(request, function(state)
            if state.looked then return bring(state, request.job_id, options()) end
            return look(state, options())
        end)
    end)
end

function metadata_resolve(raw) return caddy.answer(raw, one) end

local function settings()
    local cfg, last = options(), caddy.chain.live()
    local rows = {
        { label = 'Calidad', value = QUALITY[cfg.quality] },
        { label = 'Juegos con vídeos nuevos', value = last and caddy.thousands(last.brought) or 'Sin repasar' },
        { label = 'Sin descarga disponible', value = last and caddy.thousands(last.without) or 'Sin repasar' },
    }
    local actions = {}
    for _, key in ipairs({ '720p', '1080p', 'micro_only' }) do
        actions[#actions + 1] = { id = CONFIGURE .. '.' .. key, label = QUALITY[key], on = cfg.quality == key }
    end
    actions[#actions + 1] = { id = CONFIGURE .. '.youtube', label = 'Usar YouTube si está disponible', on = cfg.youtube_fallback }
    actions[#actions + 1] = { id = CONFIGURE, label = 'Guardar ajustes' }
    actions[#actions + 1] = { id = 'steam-trailers.all', label = 'Traer los que faltan' }
    local note = 'Vídeo corto: 6 s sin sonido (2 MB). Tráiler: 720p (15–25 MB) o 1080p (45–80 MB).'
    if cfg.quality ~= 'micro_only' and (cfg.ffmpeg_path == '' or cfg.youtube_fallback and cfg.ytdlp_path == '') then
        note = note .. ' ' .. NOTE
    end
    return 'metadata-rows', { rows = rows }, 'text', { text = note }, 'actions', { actions = actions }
end

function ui_resolve(raw)
    return caddy.show(raw, {
        ['settings.steam-trailers'] = settings,
        ['game.context_actions'] = function(game)
            local cfg = options()
            if wanted(game, cfg) then
                return caddy.button('steam-trailers.fetch', cfg.quality == 'micro_only' and 'Traer el vídeo corto de Steam' or 'Traer vídeos y tráiler')
            end
        end,
    })
end
