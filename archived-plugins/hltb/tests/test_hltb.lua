test('shows the times that the library has', function()
    library({ id = 7, name = 'Moonlit Harbor 2', hltb_main_s = 28800, hltb_completionist_s = 72000 })
    same(view('details.hltb').payload, { entries = json_array({ { label = 'Historia', seconds = 28800 }, { label = 'Completarlo todo', seconds = 72000 } }) })
    row.hltb_main_s, row.hltb_completionist_s = nil, nil
    same(view('details.hltb'), nil)
end)

test('asks nothing of a site that refuses programs, and says so', function()
    library({ id = 7, name = 'Moonlit Harbor 2' })
    fails(press('hltb.refresh'), 'HowLongToBeat ya no deja que otros programas le pregunten')
    same(#asked, 0)
    same(view('game.context_actions'), nil, 'no button that can only fail')
end)

finish_tests()
