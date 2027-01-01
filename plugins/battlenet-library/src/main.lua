local library, is_object, text = caddy.library, caddy.is_object, caddy.library.text

local battlenet = {
    plugin = 'battlenet-library', store = 'battlenet', name = 'Battle.net', launcher = 'Battle.net', play = 'Jugar en Battle.net',
    files = { 'installed.json' }, -- the app makes it from `product.db` and the registry of Windows
}

local ENDPOINT = 'https://account.battle.net/api/games-and-subs'
-- Never request classic-games or retain account names, numbers, regions or license keys.
local KEEP = { gameAccounts = true, titleId = true, localizedGameName = true,
    gameAccountStatus = true, regionalGameFranchiseIconFilename = true }

-- ApiId -> ProductId and fallback title, checked against PlayniteExtensions 886468f, BattleNetGames.cs.
-- Only these product codes (plus existing Classic installs) are valid launch targets.
local PRODUCTS = {
    [5730135] = { 'WoW', 'World of Warcraft' },
    [17459] = { 'D3', 'Diablo III' },
    [21298] = { 'S2', 'StarCraft II' },
    [21297] = { 'S1', 'StarCraft' },
    [1465140039] = { 'WTCG', 'Hearthstone' },
    [1214607983] = { 'Hero', 'Heroes of the Storm' },
    [5272175] = { 'Pro', 'Overwatch 2' },
    [1447645266] = { 'VIPR', 'Call of Duty: Black Ops 4' },
    [1329875278] = { 'ODIN', 'Call of Duty: Modern Warfare' },
    [22323] = { 'W3', 'Warcraft III: Reforged' },
    [1279351378] = { 'LAZR', 'Call of Duty: Modern Warfare 2 Campaign Remastered' },
    [1514493267] = { 'ZEUS', 'Call of Duty: Black Ops Cold War' },
    [1464615513] = { 'WLBY', 'Crash Bandicoot 4' },
    [5198665] = { 'OSI', 'Diablo II: Resurrected' },
    [1381257807] = { 'RTRO', 'Blizzard Arcade Collection' },
    [1179603525] = { 'FORE', 'Call of Duty: Vanguard' },
    [1095647827] = { 'ANBS', 'Diablo Immortal' },
    [1096108883] = { 'AUKS', 'Call of Duty: Modern Warfare II' },
    [4613486] = { 'Fen', 'Diablo IV' },
    [1146246220] = { 'D1', 'Diablo' },
    [5714258] = { 'W1R', 'Warcraft: Remastered' },
    [5714514] = { 'W2R', 'Warcraft II: Remastered' },
    [1463898673] = { 'W1', 'Warcraft: Orcs & Humans' },
    [1462911566] = { 'W2', 'Warcraft II: Battle.net Edition' },
    [4674137] = { 'GRY', 'Warcraft Rumble' },
    [1095911763] = { 'ARIS', 'Doom: The Dark Ages' },
    [1396920146] = { 'SCOR', 'Sea of Thieves' },
    [4280907] = { 'ARK', 'The Outer Worlds 2' },
    [1279414849] = { 'LBRA', "Tony Hawk's Pro Skater 3 + 4" },
    [1095849281] = { 'AQUA', 'Avowed' },
}
-- Both Modern Warfare games have the same ApiId. Prefer the first mapping unless III is explicit.
local MW3 = { 'PNTA', 'Call of Duty: Modern Warfare III' }
local CODES = { wow_classic = 'WoW_classic', pnta = MW3[1] }
local TITLES = { WoW_classic = 'World of Warcraft Classic', PNTA = MW3[2] }
for _, product in pairs(PRODUCTS) do
    CODES[product[1]:lower()] = product[1]
    TITLES[product[1]] = product[2]
end

-- The id under which Battle.net installs each product -> ProductId, from the same BattleNetGames.cs.
local INSTALLED = {
    wow = 'WoW', wow_classic = 'WoW_classic', diablo3 = 'D3', s2 = 'S2', s1 = 'S1', hs_beta = 'WTCG', heroes = 'Hero',
    prometheus = 'Pro', viper = 'VIPR', odin = 'ODIN', w3 = 'W3', lazarus = 'LAZR', zeus = 'ZEUS', wlby = 'WLBY', osi = 'OSI',
    rtro = 'RTRO', fore = 'FORE', anbs = 'ANBS', auks = 'AUKS', fen = 'Fen', fenris = 'Fen', d1 = 'D1', w1r = 'W1R', w2r = 'W2R',
    w1 = 'W1', w2 = 'W2', gryphon = 'GRY', aris = 'ARIS', scorpio = 'SCOR', arkansas = 'ARK', libra = 'LBRA', pinta = 'PNTA',
    aqua = 'AQUA',
}
-- Some ids end in the language. Any other ending is another product, such as a test version.
local LANGUAGES = {}
for language in ('enus engb dede eses esmx frfr itit jajp kokr plpl ptbr ptpt ruru thth zhcn zhtw'):gmatch('%a+') do
    LANGUAGES[language] = true
end

local function installed_code(uid)
    if type(uid) ~= 'string' then return nil end
    uid = uid:lower()
    local name, language = uid:match('^(.+)_(%a+)$')
    return INSTALLED[uid] or LANGUAGES[language] and INSTALLED[name] or nil
end

function battlenet.id(value)
    if type(value) == 'string' and #value <= 32 and value:match('^[A-Za-z][A-Za-z0-9_]*$') then
        return CODES[value:lower()] or value
    end
end

function battlenet.address(id)
    local code = CODES[id:lower()]
    return code and 'battlenet://' .. code
end

-- What Battle.net installs and has no known code is left out, as it is from the account.
function battlenet.read(file, found)
    local rows = caddy.decode(file.content)
    if not caddy.is_list(rows) then return false end
    for _, row in ipairs(rows) do
        local code = is_object(row) and installed_code(row.id)
        if code and not found[code] then found[code] = library.installed(text(row.name) or TITLES[code], row.path) end
    end
    return true
end

function battlenet.games(handle)
    local page = library.fetch(ENDPOINT, handle, KEEP)
    if not is_object(page) or not caddy.is_list(page.gameAccounts) then return nil end
    local found = {}
    for _, item in ipairs(page.gameAccounts) do
        local product = is_object(item) and PRODUCTS[item.titleId]
        if product then
            local name = text(item.localizedGameName)
            if item.titleId == 1096108883 and name == MW3[2] then product = MW3 end
            local code = product[1]
            if not found[code] then found[code] = { name = name or product[2] } end
        end
    end
    return found
end

library_sync, action_invoke, ui_resolve = library.plugin(battlenet)
