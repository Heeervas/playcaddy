-- Steam Store metadata. The store answers without a key.
-- The store does not publish a limit; people who measured it count 200 requests in five minutes.
caddy.service('Steam', 1.5)

local STORE = 'https://store.steampowered.com/api/'

-- The members that are read from the store's record of an app.
local KEEP = {
    success = true, data = true, steam_appid = true, name = true, type = true, about_the_game = true, short_description = true,
    release_date = true, date = true, coming_soon = true, developers = true, publishers = true, genres = true,
    categories = true, description = true, metacritic = true, score = true, background_raw = true,
}

local function valid_app(app)
    return #app <= 10 and app:match('^[1-9]%d*$') and tonumber(app) <= 4294967295
end

local function details(app, fields)
    if not valid_app(app) then
        caddy.stop('El número del juego en Steam no es válido')
    end
    -- The record comes under the app's own number.
    local keep = { [app] = true }
    for name in pairs(fields or KEEP) do
        keep[name] = true
    end
    local body = caddy.fetch({ url = STORE .. 'appdetails?l=english&cc=US&appids=' .. app }, keep)
    local record = body and body[app]
    if not body or type(record) == 'table' and record.success == false then
        caddy.skip('no_match', 'Steam no tiene ficha de este juego; puede que ya no esté a la venta')
    elseif type(record) ~= 'table' or record.success ~= true or type(record.data) ~= 'table' then
        caddy.stop('Steam ha contestado algo que no se entiende')
    elseif record.data.steam_appid ~= tonumber(app) then
        caddy.stop('Steam ha contestado con otro juego')
    end
    return record.data
end

local function search(name)
    local body = caddy.fetch({ url = STORE .. 'storesearch/?l=english&cc=US&term=' .. caddy.url_encode(name) },
        { items = true, type = true, name = true, id = true })
    local rows = {}
    if body and not caddy.is_list(body.items) then
        caddy.stop('Steam ha contestado algo que no se entiende')
    end
    for _, item in ipairs(body and body.items or {}) do
        if item.type == 'app' and type(item.id) == 'number' and item.id > 0 and item.id <= 4294967295 and item.id % 1 == 0 then
            local id = string.format('%d', item.id)
            rows[#rows + 1] = { name = item.name, id = id, link = 'https://store.steampowered.com/app/' .. id }
        end
    end
    return rows
end

local function names(list)
    local out = {}
    for _, item in ipairs(type(list) == 'table' and list or {}) do
        out[#out + 1] = item.description
    end
    return out
end

local function linked_app(game)
    return caddy.linked(game, '^https?://store%.steampowered%.com/app/(%d+)')
end

local IMAGE_HOSTS = {
    ['store.akamai.steamstatic.com'] = true, ['shared.akamai.steamstatic.com'] = true, ['shared.fastly.steamstatic.com'] = true,
}

local function pictures(app, raw)
    local base = 'https://shared.akamai.steamstatic.com/store_item_assets/steam/apps/' .. app .. '/'
    local hero = base .. 'library_hero.jpg'
    local host = type(raw) == 'string' and raw:match('^https://([%w%.%-]+)/[^/].*$')
    if not IMAGE_HOSTS[host] or raw:find('[%s%c#\\]') then
        raw = hero
    end
    return { cover = base .. 'library_600x900_2x.jpg', background = raw, logo = base .. 'logo.png' }, hero
end

local function lookup(game)
    local app = caddy.store_id(game, 'steam-library')
    local link = not app and linked_app(game)
    if not app and not link and not caddy.metadata.on_pc(game) then
        caddy.skip('not_applicable', 'Steam solo tiene juegos de PC, y este es de otra plataforma')
    end
    local found = not app and not link and caddy.metadata.choose(game, search).id
    local id = app or link or found
    local data = details(id)
    local released = data.release_date or {}
    if not app then
        -- Steam says nothing of consoles, so a link in the copy for one is no mistake.
        caddy.metadata.check_title(game, { name = data.name, dates = { caddy.metadata.date(released.date) } }, found)
        if found and data.type ~= 'game' then
            caddy.skip('not_applicable', 'lo que Steam tiene con ese nombre no es un juego')
        end
    end
    return id, data, released
end

function media_search(raw)
    return caddy.media_search(raw, function(p, wanted, emit)
        if not (wanted.cover or wanted.background or wanted.logo) then return end
        local id, data = lookup(caddy.game(p))
        local art, hero = pictures(id, data.background_raw)
        local function offer(role, url)
            emit({ role = role, url = url, source = 'steam-metadata', style = 'official' })
        end
        offer('cover', art.cover)
        -- Search handles are query-free. Steam appends a cache timestamp to the public path.
        offer('background', art.background:gsub('%?t=%d+$', ''))
        offer('background', hero)
        offer('logo', art.logo)
    end)
end

local function refresh(p)
    -- appdetails has wide capsules and achievement icons, not a square app icon.
    local roles = p.roles or p.fields
    if type(roles) == 'table' and #roles == 1 and roles[1] == 'icon'
        and (not p.roles or not p.fields or #p.fields == 0) then
        caddy.skip('no_asset', 'La tienda de Steam no ofrece el icono del juego')
    end
    local game = caddy.game(p)
    local id, data, released = lookup(game)
    return caddy.metadata.complete(game, {
        description = caddy.list({ data.about_the_game or '', data.short_description }),
        release_date = not released.coming_soon and caddy.metadata.date(released.date) or nil,
        critic_score = type(data.metacritic) == 'table' and data.metacritic.score or nil,
        developers = data.developers, publishers = data.publishers,
        genres = names(data.genres), features = names(data.categories),
        links = { { name = 'Steam', url = 'https://store.steampowered.com/app/' .. id } },
        pictures = pictures(id, data.background_raw),
    })
end

function metadata_resolve(raw)
    return caddy.answer(raw, refresh)
end

local function owned_id(game)
    local id = caddy.store_id(game, 'steam-library')
    if id and valid_app(id) then return id end
end

local function companies(rows)
    local out = {}
    for _, row in ipairs(rows or {}) do out[#out + 1] = row.name end
    return out
end

local function batch(p, helpers)
    -- Only appdetails can prefer about_the_game over the short teaser.
    -- Leave that field unclaimed along with the other v1-only facts.
    local supplement = false
    for _, field in ipairs(p.fields) do
        if field == 'description' or field == 'critic_score' or field == 'genres' or field == 'features' then
            supplement = true
        end
    end
    local ids, apps, linked, found, seen = caddy.list(), {}, {}, {}, {}
    for i, game in ipairs(p.games) do
        local known = game.external_ids or {}
        local link = caddy.linked(game, '^https?://store%.steampowered%.com/app/(%d+)[/?#]')
            or caddy.linked(game, '^https?://store%.steampowered%.com/app/(%d+)$')
        local app = owned_id(game) or link or known.steam or known.steam_appid
        if type(app) == 'string' and valid_app(app) then
            apps[i], linked[i] = app, app == link
            if not seen[app] then
                ids[#ids + 1] = { appid = tonumber(app) }
                seen[app] = true
            end
        end
    end
    if #ids > 0 then
        local request = { ids = ids, context = { language = 'english', country_code = 'US' },
            data_request = { include_basic_info = true, include_release = true } }
        local body = caddy.fetch({ url = 'https://api.steampowered.com/IStoreBrowseService/GetItems/v1/?input_json='
            .. caddy.url_encode(caddy.encode(request)) }, { response = true, store_items = true, appid = true, id = true,
            success = true, name = true, basic_info = true, developers = true, publishers = true,
            release = true, steam_release_date = true, coming_soon = true })
        local items = body and body.response and body.response.store_items
        if not caddy.is_list(items) then caddy.stop('Steam ha contestado algo que no se entiende') end
        for _, item in ipairs(items) do
            if caddy.is_object(item) and (item.success == nil or item.success == 1 or item.success == true) and type(item.appid or item.id) == 'number' then
                found[string.format('%d', item.appid or item.id)] = item
            end
        end
    end
    for i, game in ipairs(p.games) do
        helpers.game(game, function()
            local app = apps[i] or caddy.skip('needs_individual')
            local item = found[app] or caddy.skip('no_match')
            local basic, release = item.basic_info or {}, item.release or {}
            local stamp = tonumber(release.steam_release_date)
            local date
            if stamp and stamp > 0 and not release.coming_soon then
                local d, m, y = caddy.day(stamp):match('^(%d+)/(%d+)/(%d+)$')
                date = string.format('%s-%02d-%02d', y, tonumber(m), tonumber(d))
            end
            if not owned_id(game) and not linked[i] then caddy.metadata.check_title(game, { name = item.name, dates = { date } }) end
            return { release_date = date,
                developers = companies(basic.developers), publishers = companies(basic.publishers),
                links = { { name = 'Steam', url = 'https://store.steampowered.com/app/' .. app } }, pictures = pictures(app) },
                { steam = app }, nil, supplement
        end)
    end
end

function metadata_resolve_batch(raw) return caddy.metadata_batch(raw, batch) end

local REVIEW_FIELDS = {
    response = true, query_summary = true, review_score_desc = true, total_positive = true, total_negative = true,
    reviews = true, review = true, votes_up = true, voted_up = true,
}
-- Every language, reviews of any copy, the most helpful first.
local ASK = '{"appid":%s,"languages":["all"],"purchase_type":1,"num_per_page":10,"display_language":"spanish"}'

local function prefix(text, limit)
    while text:byte(limit + 1) >= 128 and text:byte(limit + 1) < 192 do
        limit = limit - 1
    end
    return text:sub(1, limit)
end

-- Plain text on one line, without the marks of Steam's own format, cut between letters.
local function excerpt(text)
    if type(text) ~= 'string' then return '' end
    -- Bound pattern work before stripping markup, even for very long reviews.
    if #text > 512 then text = prefix(text, 512) end
    text = text:gsub('%[/?%a[^%]%s]*%]', ' '):gsub('%[%*%]', ' '):gsub('</?%a[^<>]*>', ' ')
        :gsub('[<>%c]', ' '):gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', '')
    text = caddy.plain(text)
    if #text <= 280 then
        return text
    end
    return prefix(text, 280) .. '…'
end

local function top_reviews(reviews)
    local out = caddy.list()
    for _, review in ipairs(caddy.is_list(reviews) and reviews or {}) do
        if #out == 3 then break end
        local text = caddy.is_object(review) and excerpt(review.review)
        if text and text ~= '' then
            out[#out + 1] = { text = text, good = review.voted_up == true, votes = tonumber(review.votes_up) or 0 }
        end
    end
    return out
end

local function refresh_reviews(game, app)
    local body = caddy.fetch({ url = 'https://api.steampowered.com/IUserReviewsService/GetAppReviews/v1/?input_json='
        .. caddy.url_encode(string.format(ASK, app)) }, REVIEW_FIELDS)
    body = body and type(body.response) == 'table' and body.response or body
    local totals = body and body.query_summary
    if type(totals) ~= 'table' then
        caddy.stop('Steam no tiene reseñas de este juego')
    end
    local good, bad = tonumber(totals.total_positive or 0), tonumber(totals.total_negative or 0)
    if not good or not bad or good < 0 or bad < 0 or good % 1 ~= 0 or bad % 1 ~= 0 then
        caddy.stop('Steam ha contestado algo que no se entiende')
    end
    if good + bad == 0 then
        caddy.stop('nadie ha escrito todavía una reseña de este juego en Steam')
    end
    caddy.store('reviews:' .. app, {
        summary = excerpt(totals.review_score_desc), good = good, bad = bad, at = caddy.now(), top = top_reviews(body.reviews),
    })
    return caddy.finish(game, 'Steam: ' .. caddy.thousands(good + bad) .. ' reseñas, el ' .. math.floor(100 * good / (good + bad) + 0.5) .. ' % positivas')
end

local function known_reviews(app)
    local data = app and caddy.load('reviews:' .. app)
    if type(data) ~= 'table' or not data.good or data.good + data.bad == 0 then
        return nil
    end
    local percent = math.floor(100 * data.good / (data.good + data.bad) + 0.5) .. ' %'
    return data, data.summary ~= '' and data.summary .. ' · ' .. percent or percent .. ' positivas'
end

local function review_list(game)
    local data, label = known_reviews(owned_id(game))
    if not data then
        return nil
    end
    local items = { { title = label, subtitle = caddy.thousands(data.good) .. ' positivas y ' .. caddy.thousands(data.bad) .. ' negativas',
        meta = caddy.day(data.at) } }
    for _, review in ipairs(type(data.top) == 'table' and data.top or {}) do
        items[#items + 1] = { title = review.text, subtitle = review.good and 'Lo recomienda' or 'No lo recomienda',
            meta = review.votes > 0 and 'Útil para ' .. caddy.thousands(review.votes) or nil }
    end
    return 'list', { items = items }
end

-- Store-specific history: a changed store ID starts a new baseline, not a sale.
local function known_extras(game, id)
    local data, reason = caddy.recall(game, 'extras')
    if reason then return nil, reason end
    if caddy.is_object(data) and data.product == id and caddy.is_list(data.ids) then return data end
end

local function count(n, one, many)
    return caddy.thousands(n) .. ' ' .. (n == 1 and one or many)
end

local function check_dlc(game, id)
    local before, reason = known_extras(game, id)
    if reason then caddy.stop(caddy.explain(reason, 'No se ha podido leer la lista anterior de extras'), reason) end
    local list = details(id, { success = true, data = true, steam_appid = true, dlc = true }).dlc
    if list == nil then list = caddy.list() end
    local invalid = 'La lista de extras ha llegado mal; se queda la que había'
    if not caddy.is_list(list) then caddy.stop(invalid) end
    local ids, seen, fresh = caddy.list(), {}, 0
    if before then
        for _, old in ipairs(before.ids) do seen[old] = true end
    end
    for _, number in ipairs(list) do
        if type(number) ~= 'number' or number <= 0 or number > 4294967295 or number % 1 ~= 0 then
            caddy.stop(invalid)
        end
        local extra = string.format('%d', number)
        ids[#ids + 1] = extra
        if before and not seen[extra] then fresh = fresh + 1 end
    end
    caddy.remember(game, 'extras', { shop = 'Steam', product = id, ids = ids, fresh = fresh, at = caddy.now() })
    if #ids == 0 then return caddy.finish(game, 'Steam no vende extras de este juego') end
    local line = 'Steam vende ' .. count(#ids, 'extra', 'extras')
    if fresh > 0 then line = line .. ', ' .. count(fresh, 'nuevo', 'nuevos') end
    return caddy.finish(game, line)
end

local function dlc_rows(game)
    local id = owned_id(game)
    local data = id and known_extras(game, id)
    if not data then return end
    local rows = { { label = 'Extras en Steam', value = #data.ids > 0 and caddy.thousands(#data.ids) or 'Ninguno' } }
    if data.fresh > 0 then
        rows[#rows + 1] = { label = 'Nuevos desde la vez anterior', value = caddy.thousands(data.fresh) }
    end
    rows[#rows + 1] = { label = 'Última consulta', value = caddy.day(data.at) }
    return 'metadata-rows', { rows = rows }
end

local function invoke(p)
    if p.action_id == 'steam-metadata.refresh' then return refresh(p) end
    local game = caddy.game(p)
    local id = owned_id(game) or caddy.stop('Este juego no es de tu biblioteca de Steam')
    if p.action_id == 'steam-metadata.reviews' then return refresh_reviews(game, id) end
    if p.action_id == 'steam-metadata.dlc' then return check_dlc(game, id) end
    caddy.stop('Acción desconocida')
end

function action_invoke(raw) return caddy.answer(raw, invoke) end
job_run = metadata_resolve

local function actions(game)
    local owned = owned_id(game)
    if not owned and not (game.name and (caddy.metadata.on_pc(game) or linked_app(game))) then return end
    local buttons = { { id = 'steam-metadata.refresh', label = 'Traer los datos de Steam' } }
    if owned then
        buttons[#buttons + 1] = { id = 'steam-metadata.reviews', label = 'Traer las reseñas de Steam' }
        buttons[#buttons + 1] = { id = 'steam-metadata.dlc', label = 'Comprobar qué extras vende Steam' }
    end
    return 'actions', { actions = buttons }
end

local function badges(game)
    local id = owned_id(game)
    if not id then return end
    local out = {}
    local _, label = known_reviews(id)
    if label then out[1] = { label = label } end
    local data = known_extras(game, id)
    if data and data.fresh > 0 then
        local badge = { label = count(data.fresh, 'extra nuevo', 'extras nuevos'), tone = 'accent' }
        out[#out + 1] = badge
    end
    if #out > 0 then return 'badges', { badges = out } end
end

function ui_resolve(raw)
    return caddy.show(raw, {
        ['game.context_actions'] = actions,
        ['game.badges'] = badges,
        ['details.check-dlc'] = dlc_rows,
        ['details.review-viewer'] = review_list,
        ['settings.steam-metadata'] = caddy.totals,
    })
end
