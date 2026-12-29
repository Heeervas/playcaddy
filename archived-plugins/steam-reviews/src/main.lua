-- What Steam's players say about a game. The answer is public and needs no key.
-- Its terms allow 100,000 requests a day.
caddy.service('Steam', 1)

local KEEP = {
    response = true, query_summary = true, review_score_desc = true, total_positive = true, total_negative = true,
    reviews = true, review = true, votes_up = true, voted_up = true,
}
-- Every language, reviews of any copy, the most helpful first.
local ASK = '{"appid":%s,"languages":["all"],"purchase_type":1,"num_per_page":10,"display_language":"spanish"}'

-- Plain text on one line, without the marks of Steam's own format, cut between letters.
local function excerpt(text)
    text = tostring(text or ''):gsub('%[/?%a+%d?=?[^%]%s]*%]', ' '):gsub('%[%*%]', ' '):gsub('</?%a[^<>]*>', ' ')
        :gsub('[<>%c]', ' '):gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', '')
    if #text <= 280 then
        return text
    end
    local stop_at = 280
    while string.byte(text, stop_at + 1) >= 128 and string.byte(text, stop_at + 1) < 192 do
        stop_at = stop_at - 1
    end
    return string.sub(text, 1, stop_at) .. '…'
end

local function top_reviews(reviews)
    local out = caddy.list()
    for _, review in ipairs(type(reviews) == 'table' and reviews or {}) do
        local text = excerpt(review.review)
        if #out < 3 and text ~= '' then
            out[#out + 1] = { text = text, good = review.voted_up == true, votes = tonumber(review.votes_up) or 0 }
        end
    end
    return out
end

local function app_of(game)
    return caddy.store_id(game, 'steam-library')
end

local function refresh(p)
    local game = caddy.game(p)
    local app = app_of(game) or caddy.stop('este juego no es de tu biblioteca de Steam')
    local body = caddy.fetch({ url = 'https://api.steampowered.com/IUserReviewsService/GetAppReviews/v1/?input_json='
        .. caddy.url_encode(string.format(ASK, app)) }, KEEP)
    body = body and type(body.response) == 'table' and body.response or body
    local totals = body and body.query_summary
    if type(totals) ~= 'table' then
        caddy.stop('Steam no tiene reseñas de este juego')
    end
    local good, bad = tonumber(totals.total_positive) or 0, tonumber(totals.total_negative) or 0
    if good + bad == 0 then
        caddy.stop('nadie ha escrito todavía una reseña de este juego en Steam')
    end
    caddy.store('reviews:' .. app, {
        summary = excerpt(totals.review_score_desc), good = good, bad = bad, at = caddy.now(), top = top_reviews(body.reviews),
    })
    return caddy.finish(game, 'Steam: ' .. caddy.thousands(good + bad) .. ' reseñas, el ' .. math.floor(100 * good / (good + bad) + 0.5) .. ' % positivas')
end

function metadata_resolve(raw)
    return caddy.answer(raw, refresh)
end
job_run, action_invoke = metadata_resolve, metadata_resolve

local function known(game)
    local app = app_of(game)
    local data = app and caddy.load('reviews:' .. app)
    if type(data) ~= 'table' or not data.good or data.good + data.bad == 0 then
        return nil
    end
    local percent = math.floor(100 * data.good / (data.good + data.bad) + 0.5) .. ' %'
    return data, data.summary ~= '' and data.summary .. ' · ' .. percent or percent .. ' positivas'
end

function ui_resolve(raw)
    return caddy.show(raw, {
        ['game.context_actions'] = function(game)
            if app_of(game) then
                return caddy.button('steam-reviews.refresh', 'Traer las reseñas de Steam')
            end
        end,
        ['game.badges'] = function(game)
            local data, label = known(game)
            if data then
                return 'badges', { badges = { { label = label } } }
            end
        end,
        ['details.review-viewer'] = function(game)
            local data, label = known(game)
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
        end,
        ['settings.steam-reviews'] = caddy.totals,
    })
end
