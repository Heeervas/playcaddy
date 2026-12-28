-- The times to finish a game that the library already has. HowLongToBeat answers other programs with a test for
-- browsers instead of its data, so this plugin does not ask it for new ones.
caddy.service('HowLongToBeat')

function metadata_resolve(raw)
    return caddy.answer(raw, function()
        caddy.stop('HowLongToBeat ya no deja que otros programas le pregunten')
    end)
end
job_run, action_invoke = metadata_resolve, metadata_resolve

function ui_resolve(raw)
    return caddy.show(raw, {
        ['details.hltb'] = function(game)
            local entries = {}
            for _, line in ipairs({ { 'Historia', game.hltb_main_s }, { 'Historia y extras', game.hltb_extra_s },
                { 'Completarlo todo', game.hltb_completionist_s } }) do
                if (tonumber(line[2]) or 0) > 0 then
                    entries[#entries + 1] = { label = line[1], seconds = line[2] }
                end
            end
            if #entries > 0 then
                return 'duration-summary', { entries = entries }
            end
        end,
    })
end
