-- Largest libraries under the host's real limits. Evaluate src/main.lua and then
-- this file in one VM, and use Vm.call, so every call gets a fresh budget:
--   stress_prepare(installed, owned)   builds the broker replies
--   stress_run()                       syncs once
local files, reply, stored, total, proposed

local OWNED = '{"appid":%d,"name":"Real Shaped Steam Title %d: \\"Gold\\" Edition","playtime_forever":%d,'
    .. '"img_icon_url":"abcdef0123456789abcdef0123456789abcdef01","has_community_visible_stats":true,'
    .. '"playtime_windows_forever":%d,"playtime_mac_forever":0,"playtime_linux_forever":0,"playtime_deck_forever":0,'
    .. '"rtime_last_played":1701000000,"content_descriptorids":[2,5],"playtime_disconnected":0}'

local MANIFEST = '"AppState"\n{\n\t"appid"\t\t"%d"\n\t"universe"\t\t"1"\n'
    .. '\t"LauncherPath"\t\t"C:\\\\Program Files (x86)\\\\Steam\\\\steam.exe"\n'
    .. '\t"name"\t\t"Installed Title %d"\n\t"StateFlags"\t\t"4"\n\t"installdir"\t\t"Installed Title %d"\n'
    .. '\t"LastUpdated"\t\t"1701000000"\n\t"LastPlayed"\t\t"1701000000"\n\t"SizeOnDisk"\t\t"12345678901"\n'
    .. '\t"StagingSize"\t\t"0"\n\t"buildid"\t\t"1234567"\n\t"LastOwner"\t\t"76561198000000001"\n'
    .. '\t"UpdateResult"\t\t"0"\n\t"BytesToDownload"\t\t"0"\n\t"BytesDownloaded"\t\t"0"\n\t"BytesToStage"\t\t"0"\n'
    .. '\t"BytesStaged"\t\t"0"\n\t"TargetBuildID"\t\t"0"\n\t"AutoUpdateBehavior"\t\t"0"\n'
    .. '\t"AllowOtherDownloadsWhileRunning"\t\t"0"\n\t"ScheduledAutoUpdate"\t\t"0"\n\t"InstalledDepots"\n\t{\n'
    .. string.rep('\t\t"228989"\n\t\t{\n\t\t\t"manifest"\t\t"3514306556860204959"\n\t\t\t"size"\t\t"39590283"\n\t\t}\n', 4)
    .. '\t}\n\t"UserConfig"\n\t{\n\t\t"language"\t\t"english"\n\t}\n\t"MountedConfig"\n\t{\n\t\t"language"\t\t"english"\n\t}\n}\n'

-- Escape the templates once; escaping whole replies would cost more than the sync.
local ESCAPE = { ['\n'] = '\\n', ['\t'] = '\\t', ['"'] = '\\"', ['\\'] = '\\\\' }
OWNED, MANIFEST = OWNED:gsub('[%c"\\]', ESCAPE), MANIFEST:gsub('[%c"\\]', ESCAPE)

function stress_prepare(installed, owned)
    local apps, games, known, names = {}, {}, {}, {}
    files, total = {}, installed + owned
    for i = 1, installed do
        local id = 100000 + i
        apps[i] = '\\"' .. id .. '\\" \\"1\\"'
        files['appmanifest_' .. id] = '{"content":"' .. string.format(MANIFEST, id, id, id) .. '"}'
        names[i] = '"appmanifest_' .. id .. '.acf"'
        known[i] = '"' .. id .. '":"0123456789abcdef"'
    end
    files.libraryfolders = '{"content":"\\"libraryfolders\\" { \\"0\\" { \\"path\\" \\"C:\\\\\\\\Steam\\" \\"apps\\" { '
        .. table.concat(apps, ' ') .. ' } } }"}'
    files.listing = '{"ok":true,"entries":[' .. table.concat(names, ',') .. ']}'
    for i = 1, owned do
        games[i] = string.format(OWNED, 200000 + i, i, i, i)
        known[#known + 1] = '"' .. 200000 + i .. '":"0123456789abcdef"'
    end
    reply = '{"status":200,"body":"{\\"response\\":{\\"game_count\\":' .. owned .. ',\\"games\\":['
        .. table.concat(games, ',') .. ']}}"}'
    -- Every stored fingerprint is stale: read, compared and replaced.
    stored = '{"found":true,"value":{' .. table.concat(known, ',') .. '}}'
    return #reply
end

function host_call(method, params)
    if method == 'http.request' then
        return reply
    elseif method == 'fs.read' then
        return files[params:match('(%w+)%.vdf') or params:match('(appmanifest_%d+)') or 'listing']
    elseif method == 'kv.get' then
        return params:find('"sync_fingerprints"', 1, true) and stored or '{"found":false}'
    elseif method == 'games.propose' then
        proposed = proposed + 1
        return '{"accepted": true, "game_id": ' .. 100000 + proposed .. '}' -- Not the reply that needs no decoding.
    end
    return '{"ok":true}'
end

function stress_run()
    proposed = 0
    local result = library_sync('{"steam_root":"C:\\\\Steam","steam_id":"76561198000000001",'
        .. '"api_key":"0123456789abcdef0123456789abcdef"}')
    assert(proposed == total and result:find('"ok":true', 1, true) and result:find('"local_scan_clean":true', 1, true),
        result:sub(1, 300))
end

function stress_endless()
    while true do
        pcall(function() while true do end end)
    end
end
