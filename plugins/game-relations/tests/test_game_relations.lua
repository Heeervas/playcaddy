local SHELF = {{id = 1, series = {'Saga'}}, {id = 2, name = 'Wings', developers = {'D'}}, {id = 3, publishers = {'P'}},
    {id = 4, name = '<Four>', genres = {'adventure'}}, {id = 5, tags = {'space', 'SPACE', 'space'}}, {id = 6, genres = {'Adventure'}},
    {id = 7, developers = {'P'}}, {id = 9, name = 'Nine', series = {'Saga', 'saga'}, developers = {'D'}, publishers = {'P'},
    genres = {'Adventure'}, tags = {'space'}}}

local function rebuild()
    assert(press('game-relations.rebuild').pending)
    return run_queue()
end

-- A value of the result he sees, as it is stored.
local function live(name)
    return kv.live and kv[kv.live.run .. '/' .. name]
end

local function relations(id)
    return live('related:' .. math.floor(id / 16))[tostring(id)]
end

local function all_relations()
    return json_encode({ live('related:0') or 0, live('related:1') or 0, kv.live.summary })
end

test('ranks by weight over every page, without itself, repeated tags or another kind of term', function()
    games(copy(SHELF), 3)
    same(rebuild().ok, true)
    same(kv.live.summary.games, 8)
    same({ relations(9), relations(7), relations(4), relations(5) }, { '1,2,3,4,6', '', '6,9', '9' })
    local left = 0
    for _ in pairs(kv) do
        left = left + 1
    end
    same(left, 2, 'the result and what points to it')
    local before = all_relations()
    page_size = 1000
    rebuild()
    same(all_relations(), before)
end)

test('leaving common terms for last, over several jobs, gives what adding everything up gives', function()
    local all = {}
    for id = 1, 900 do
        all[id] = {id = id, genres = {'g' .. id % 3}, tags = {'all', 't' .. id % 7, 'u' .. id % 40}, developers = {'d' .. id % 60}}
    end
    games(all)
    local _, jobs = rebuild()
    assert(jobs > 4, 'one job was enough to score them')
    local worth = {genres = 2, tags = 1, developers = 8}
    for _, self in ipairs({1, 77, 900}) do
        local scored = {}
        for _, other in ipairs(all) do
            local score = 0
            for field, weight in pairs(worth) do
                for _, mine in ipairs(all[self][field]) do
                    for _, theirs in ipairs(other[field]) do score = score + (mine == theirs and weight or 0) end
                end
            end
            if other.id ~= self then scored[#scored + 1] = {id = other.id, score = score} end
        end
        table.sort(scored, function(a, b) return a.score > b.score or (a.score == b.score and a.id < b.id) end)
        local best = {}
        for i = 1, 5 do best[i] = scored[i].id end
        same(relations(self), table.concat(best, ','))
    end
end)

test('a library too big for the index to be read back stops at once and changes nothing he sees', function()
    games(copy(SHELF))
    rebuild()
    local before = all_relations()
    press('game-relations.rebuild')
    same(run_job(table.remove(queue, 1)).pending, true)
    kv[kv.names.run .. '/refs:1'] = ('000'):rep(100000)
    fails(run_queue(), 'Tu biblioteca tiene demasiados juegos para relacionarlos todos')
    same(all_relations(), before)
end)

test('a cut at any point ends in the same result, and he always sees a whole one', function()
    games(copy(SHELF), 3)
    cut_everywhere('game-relations.rebuild', all_relations, function() shelf[8].series = nil end)
end)

test('the page of a game lists its neighbours by the name they have now', function()
    games(copy(SHELF))
    about(9)
    same(view('details.game-relations'), nil)
    same(view('settings.game-relations').payload.rows[1].value, 'Nunca')
    rebuild()
    same(view('details.game-relations').payload.items, { { title = 'Wings', game_id = 2 }, { title = '(Four)', game_id = 4 } })
    local rows = view('settings.game-relations').payload.rows
    same({ rows[1].value, rows[2].value }, { '1/1/2026', '8' })
    same(view('settings.game-relations').more[1].payload.actions[1].id, 'game-relations.rebuild')
    fails(press('other'), 'Game Relations no conoce esa acción')
end)

finish_tests()
