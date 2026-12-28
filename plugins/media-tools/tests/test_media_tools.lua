local REVIEW, KEEP = 'media-tools.review', 'media-tools.lists'
local lists

METHODS['collections.update'] = function(p)
    assert(type(p.key) == 'string' and p.name ~= '' and caddy.is_list(p.game_ids))
    lists[p.key] = #p.game_ids > 0 and { name = p.name, games = p.game_ids } or nil
    return { ok = true, accepted = true }
end

-- A game with files of these kinds.
local function game(id, ...)
    local files = json_array()
    for i, role in ipairs({ ... }) do files[i] = { id = i, role = role } end
    return { id = id, name = 'Game ' .. id, media = files }
end

local function shelve(...)
    games({ ... }, 2)
    lists = {}
end

local function card() return view('settings.media-tools') end

local function counts()
    local out = {}
    for i, row in ipairs(card().payload.rows) do if i > 1 then out[#out + 1] = row.value end end
    return out
end

local function lists_on() return card().more[1].payload.actions[2].on end

local ALL = { 'cover', 'background', 'logo', 'icon', 'trailer' }

test('the card counts what is missing, over the whole library', function()
    shelve(game(1, unpack(ALL)), game(2, 'cover', 'icon'), game(3, 'microtrailer', 'background', 'cover', 'logo'), game(4), { id = 5, name = 'Hidden', is_hidden = true, media = json_array() })
    same(card().component, 'text')
    same(press(REVIEW).ok, true)
    same(run_queue().ok, true)
    same(counts(), { '1 juego', '2 juegos', '2 juegos', '2 juegos', '2 juegos' })
    same(next(lists), nil, 'no list that he did not ask for')
    same(lists_on(), false)
end)

test('the lists are made when he asks, follow each review and go away when he does not want them', function()
    shelve(game(1, 'cover'), game(2, unpack(ALL)), game(3))
    press(REVIEW)
    run_queue()
    press(KEEP)
    same(run_queue().ok, true)
    same(lists.cover, { name = 'Sin portada', games = { 3 } })
    same(lists.video.games, { 1, 3 })
    same(lists_on(), true)
    -- He finds the cover: that list has nothing left to say.
    shelf[3].media = json_array({ { id = 1, role = 'cover' } })
    press(REVIEW)
    run_queue()
    same({ lists.cover == nil, lists.logo.games }, { true, { 1, 3 } })
    press(KEEP)
    run_queue()
    same({ next(lists) == nil, lists_on() }, { true, false })
end)

test('a game that is gone since the review does not leave him without lists', function()
    shelve(game(1), game(2), game(3))
    press(REVIEW)
    run_queue()
    table.remove(shelf, 2)
    press(KEEP)
    same(run_queue().ok, true)
    same(lists.cover.games, { 1, 3 })
end)

test('nothing is missing: no lists to offer', function()
    shelve(game(1, unpack(ALL)))
    press(REVIEW)
    run_queue()
    same(counts(), { 'Ninguno', 'Ninguno', 'Ninguno', 'Ninguno', 'Ninguno' })
    same(#card().more[1].payload.actions, 1)
end)

test('refusals are said, and an unknown button too', function()
    shelve(game(1))
    fails(press('media-tools.rotate'), 'Media Tools no conoce esa acción')
    press(REVIEW)
    run_queue()
    press(KEEP)
    refused['collections.update'] = 'failed'
    fails(run_queue(), 'No se pudieron hacer las listas, vuelve a intentarlo')
end)

finish_tests()
