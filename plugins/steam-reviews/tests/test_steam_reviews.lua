local ACTION = 'steam-reviews.refresh'
local REVIEWS = 'https://api.steampowered.com/IUserReviewsService/GetAppReviews/v1/?input_json=%7B%22appid%22%3A990001%2C'
local BODY = '{"query_summary":{"num_reviews":4,"review_score":9,"review_score_desc":"Extremadamente positivas","total_positive":1940,"total_negative":60,'
    .. '"total_reviews":2000},"reviews":[{"recommendationid":"1","author":{"steamid":"1"},"review":"[b]Great[/b]\\n<i>sea</i> [spoiler]yes[/spoiler]","voted_up":true,"votes_up":12},'
    .. '{"review":"   ","voted_up":true,"votes_up":3},{"review":"No.","voted_up":false,"votes_up":0}],"cursor":"x"}'

local function bought()
    library({ id = 7, name = 'Moonlit Harbor 2', sources = json_array({ { game_id = 7, plugin_id = 'steam-library', store_game_id = '990001' } }) })
    on(REVIEWS, BODY)
end

test('keeps the summary and some reviews', function()
    bought()
    same(press(ACTION).message, 'Steam: 2.000 reseñas, el 97 % buenas')
    same(view('game.badges').payload.badges, json_array({ { label = 'Extremadamente positivas · 97 %' } }))
    same(view('details.review-viewer').payload.items, json_array({
        { title = 'Extremadamente positivas · 97 %', subtitle = '1.940 buenas y 60 malas', meta = '1/1/2026' },
        { title = 'Great sea yes', subtitle = 'Lo recomienda', meta = 'Útil para 12' },
        { title = 'No.', subtitle = 'No lo recomienda' },
    }))
end)

test('also reads the answer inside `response`', function()
    bought()
    web = {}
    on(REVIEWS, '{"response":' .. BODY .. '}')
    same(press(ACTION).ok, true)
end)

test('a game of another store has no button and says why', function()
    library({ id = 7, name = 'Moonlit Harbor 2', sources = json_array({ { game_id = 7, plugin_id = 'epic-library', store_game_id = '990001' } }) })
    same(view('game.context_actions'), nil)
    fails(press(ACTION), 'este juego no es de tu biblioteca de Steam')
    same(#asked, 0)
end)

test('no reviews yet', function()
    bought()
    web = {}
    on(REVIEWS, '{"query_summary":{"num_reviews":0,"total_positive":0,"total_negative":0,"total_reviews":0},"reviews":[]}')
    fails(press(ACTION), 'nadie ha escrito todavía una reseña de este juego en Steam')
    same(view('game.badges'), nil)
end)

test('a long review is cut between letters', function()
    bought()
    web = {}
    on(REVIEWS, '{"query_summary":{"review_score_desc":"Bien","total_positive":1,"total_negative":0},"reviews":[{"review":"a'
        .. string.rep('ñ', 400) .. '","voted_up":true}]}')
    press(ACTION)
    same(view('details.review-viewer').payload.items[2].title, 'a' .. string.rep('ñ', 139) .. '…')
end)

test('what he sees', function()
    bought()
    same(view('game.context_actions').payload.actions[1].label, 'Traer las reseñas de Steam')
    same(view('settings.steam-reviews').payload.rows[1].value, 'Todavía ninguna')
end)

test_pause(ACTION, bought, 'Steam')
test_silence(ACTION, bought, 'Steam')
finish_tests()
