-- tests/unit/test_chase.lua
-- #505: Movement.doWeChase (mac DoWeChase 3663): when to follow, how, and when to stop.
-- The walking is a small simulation on a line; dist is how far the followed character is.
local M = {}

local CLEAR = { 'modules.movement', 'modules.movement.avoid', 'modules.combat.util', 'modules.core.config' }
local LEADER, MASTER = 50, 60

function M.run(TH, MockMQ)
    TH.setSuite('test_chase')
    local eq, yes, no = TH.assert_eq, TH.assert_true, TH.assert_false
    local realClock, realPrintf = os.clock, printf
    local realMock = { delay = MockMQ.delay, doevents = MockMQ.doevents, cmd = MockMQ.cmd, cmdf = MockMQ.cmdf }
    local function val(v) return function() return v end end

    for _, m in ipairs(CLEAR) do package.loaded[m] = nil end
    local s, w, now, said, steps
    local start = 1000  -- the clock at the start of a chase; each one is 100 seconds later
    package.loaded['modules.core.config'] = { get = function(_, _, d) return d end }
    package.loaded['modules.combat.util'] = {}
    package.loaded['modules.movement.avoid'] = { noMove = function() return w.noMove or false end }
    local Movement = require('modules.movement')

    local function act(c)
        if c:find('/nav id', 1, true) then w.nav, w.stop = true, tonumber(c:match('dist=(%d+)'))
        elseif c:find('/moveto id', 1, true) then w.walk, w.stop = true, tonumber(c:match('mdist (%d+)'))
        elseif c:find('/nav stop', 1, true) then w.nav = false
        elseif c:find('/moveto off', 1, true) then w.walk = false
        elseif c:find('/stick off', 1, true) then w.stick = false
        elseif c:find('/stick %d') then w.stick = true
        elseif c:find('/target id', 1, true) then w.target = tonumber(c:match('%d+'))
        end
    end
    local function step(dt)
        steps = steps + 1
        if steps > 20000 then error('the chase never ends', 0) end
        now = now + dt
        w.dist = w.dist + (w.runs or 0) * dt
        w.moving = false
        if (w.nav or w.walk) and not w.held then
            if w.dist > w.stop then w.dist, w.moving = w.dist - 50 * dt, true else w.nav, w.walk = false, false end
        end
        if w.tick then w.tick(now - start) end
    end

    local function setup(change)
        MockMQ.reset()
        start = start + 100
        now, said, steps = start, {}, 0
        w = { dist = 100, distZ = 0, los = true, mesh = true, path = true, id = LEADER, haters = 0, type = 'PC', pet = 0 }
        s = {
            session  = { chaseAssist = true, role = 'assist' },
            movement = { whoToChase = 'Tank', chaseDistance = 25, campRadius = 30, campRadiusExceed = 400, chaseOnValue = 1 },
            pull = { moveUse = 'nav' }, timers = { justZoned = 0 }, combat = {},
        }
        if change then change() end
        local leader = {
            ID = function() return w.id end, Distance = function() return w.id ~= 0 and w.dist or nil end,
            DistanceZ = function() return w.distZ end, LineOfSight = function() return w.los end,
            Moving = function() return (w.runs or 0) ~= 0 end, Type = function() return w.type end,
            Master = val('Boss'), Owner = val('Boss'),
        }
        MockMQ.set('TLO.Spawn', function(q)
            return q == '=Tank' and leader or { ID = val(q == '=Boss' and not w.noBoss and MASTER or 0) }
        end)
        MockMQ.set('TLO.SpawnCount', function() return val(w.haters) end)
        MockMQ.set('TLO.Me.Moving', function() return w.moving end)
        MockMQ.set('TLO.Me.Hovering', function() return w.hovering end)
        MockMQ.set('TLO.Me.Sitting', function() return w.sitting end)
        MockMQ.set('TLO.Me.Mount.ID', function() return w.mount end)
        MockMQ.set('TLO.Me.FeetWet', function() return w.wet end)
        MockMQ.set('TLO.Me.Pet.ID', function() return w.pet end)
        MockMQ.set('TLO.Me.Pet.Stance', function() return w.stance or 'FOLLOW' end)
        MockMQ.set('TLO.Navigation.MeshLoaded', function() return w.mesh end)
        MockMQ.set('TLO.Navigation.Active', function() return w.nav end)
        MockMQ.set('TLO.Navigation.PathExists', function() return val(w.path) end)
        MockMQ.set('TLO.Stick.Active', function() return w.stick end)
        MockMQ.set('TLO.Target.ID', function() return w.target end)
        Movement.init(s)
        s.session.chaseAssist, s.movement.whoToChase = not w.off, 'Tank'
        s.movement.chaseDistance, s.movement.campRadius = 25, 30
        s.movement.campRadiusExceed, s.movement.chaseOnValue = w.leash or 400, w.on or 1
    end

    rawset(os, 'clock', function() return now end)
    rawset(_G, 'printf', function(f, ...) said[#said + 1] = f:format(...) end)
    MockMQ.doevents = function() step(0.01) end
    MockMQ.delay = function(ms) for _ = 1, ms / 50 do step(0.05) end end
    MockMQ.cmd  = function(c) realMock.cmd(c); if w then act(c) end end
    MockMQ.cmdf = function(f, ...) MockMQ.cmd(f:format(...)) end

    local first  -- commands sent by Movement.init, left out of what a chase sent
    local function chase(change)
        setup(change)
        first = #MockMQ.calls()
        Movement.doWeChase()
        return table.concat(MockMQ.calls(), '; ', first + 1)
    end
    local function took() return now - start end
    local function near(a, b, slack, msg) yes(math.abs(a - b) <= slack, msg .. ' (got ' .. tostring(a) .. ')') end
    local NAV    = '/squelch /nav id 50 dist=25 log=off'
    local MOVETO = '/squelch /moveto id 50 uw mdist 25'
    local STICK  = '/squelch /stick 25 id 50 loose'
    local function los() s.pull.moveUse = 'los' end

    local ok, err = pcall(function()
        -- ── When not to ────────────────────────────────────────────────────────
        for what, f in pairs({
            ['chase off']           = function() w.off = true end,
            ['paused']              = function() s.session.paused = true end,
            ['holding']             = function() s.session.hold = true end,
            ['running from a mob']  = function() w.noMove = true end,
            ['dead']                = function() w.hovering = true end,
            ['nobody to follow']    = function() w.id = 0 end,
            ['close enough']        = function() w.dist = 25 end,
        }) do
            eq(chase(f), '', what .. ': no step'); yes(took() < 0.1, what .. ': and no time spent')
        end
        eq(chase(function() s.session.paused, s.session.moveWhilePaused = true, true end), NAV, 'MoveWhilePaused: follows while paused')

        -- ── With a mesh ────────────────────────────────────────────────────────
        eq(chase(), NAV, 'nav: walks up')
        yes(w.dist <= 25 and w.dist > 20, 'until it is close enough')
        yes(took() < 3, 'and no longer')
        eq(chase(function() w.path = false end), MOVETO, 'no path but in sight: straight there')
        eq(chase(function() w.dist, w.distZ = 900, 300 end), NAV, 'no leash with a mesh')
        chase(function() w.sitting = true end);             yes(MockMQ.cmdCalled('/stand'), 'stands up to walk')
        chase(function() w.sitting, w.mount = true, 5 end); no(MockMQ.cmdCalled('/stand'), 'not on a mount')
        chase(function() w.sitting, w.dist = true, 10 end); no(MockMQ.cmdCalled('/stand'), 'nor when it is close already')
        chase(function() w.runs = 30 end)
        yes(w.dist <= 25, 'a running leader is caught')
        eq(chase(function() w.los, w.path, w.tick = false, false, nil end), '', 'no path and out of sight: no step')
        yes(table.concat(said):find('no nav path to Tank', 1, true), 'and it says so')
        yes(took() < 1, 'at once')
        yes(s.session.chaseAssist, 'chasing stays on')
        said, w.los = {}, false
        for _ = 1, 20 do now = now + 1; Movement.doWeChase() end
        eq(#said, 0, 'said once, not on every pass')
        for _ = 1, 20 do now = now + 1; Movement.doWeChase() end
        eq(#said, 1, 'and again after half a minute')
        w.los, now = true, now + 1
        Movement.doWeChase()
        yes(w.dist <= 25, 'in sight again: it follows')
        chase(function() w.los, w.path, w.runs = false, false, 30 end)
        yes(took() < 1, 'also when the leader is running')

        -- Something in the way for a moment: starts again by itself
        chase(function() w.runs = 30; w.tick = function(t) w.held = t > 0.5 and t < 1.5 end end)
        yes(w.dist <= 25, 'held up on the way: goes on and catches up')

        -- Rooted: the rest of the script gets its turn
        for _, how in ipairs({ 'nav', 'los' }) do for _, runs in ipairs({ 0, 20 }) do
            chase(function() s.pull.moveUse, w.held, w.runs = how, true, runs end)
            near(took(), 5, 0.5, how .. ': rooted, leader at ' .. runs .. ': stops trying')
            yes(s.session.chaseAssist, how .. ': chasing stays on')
        end end
        chase(function() w.held, w.los, w.runs = true, false, 20 end); near(took(), 5, 0.5, 'nav: rooted and out of sight')
        chase(function() w.dist, w.runs = 600, 25; w.tick = function(t) w.held = t > 8 and t < 9 end end)
        yes(took() > 10 and w.dist <= 25, 'a long walk is not cut short')

        -- ── Without ────────────────────────────────────────────────────────────
        eq(chase(los), MOVETO, 'los: walks up')
        yes(w.dist <= 25, 'los: until it is close')
        eq(chase(function() w.mesh = false end), MOVETO, 'nav wanted, no mesh in this zone: the same')
        eq(chase(function() los(); w.los = false end), '', 'los: out of sight: no step')
        yes(table.concat(said):find('not in LOS', 1, true), 'los: and it says so')
        yes(s.session.chaseAssist, 'los: chasing stays on')
        eq(chase(function() los(); w.dist = 10 end), STICK, 'los: close already: sticks loosely')
        eq(chase(function() los(); w.dist, w.stick = 10, true end), '', 'los: once')
        eq(chase(function() los(); w.dist, w.wet = 10, true end), STICK .. ' uw', 'los: also in water')

        chase(function() los(); w.dist = 10; w.tick = function(t) w.moving = t < 1 end end)
        near(took(), 1, 0.2, 'los: waits while the stick walks')
        chase(function() los(); w.dist = 10; w.tick = function(t) w.moving = true; if t > 1 then s.session.hold = true end end end)
        near(took(), 1, 0.2, 'los: but not while holding')

        -- Leash
        eq(chase(function() los(); w.dist = 401 end), '', 'too far away: no step')
        no(s.session.chaseAssist, 'chasing goes off')
        yes(table.concat(said):find('distance exceeded', 1, true), 'and it says so')
        eq(chase(function() los(); w.dist = 400 end), MOVETO, 'at the limit it still goes')
        chase(function() los(); w.distZ = 101 end); no(s.session.chaseAssist, 'too far up or down: the same')
        chase(function() los(); w.distZ = 100 end); yes(s.session.chaseAssist, '100 is fine')
        eq(chase(function() los(); w.dist, w.leash = 900, 0 end), MOVETO, 'no limit set: no leash')
        eq(chase(function() los(); w.dist, s.timers.justZoned = 900, now + 5 end), MOVETO, 'just zoned: no leash yet')

        -- Following a pet or a mercenary sticks to the one it belongs to
        for _, t in ipairs({ 'Pet', 'Mercenary' }) do
            local got = chase(function() los(); w.dist, w.type = 10, t end)
            eq(got, '/squelch /stick 25 id 60 loose', t .. ': sticks to its owner, whatever is targeted')
            eq(chase(function() los(); w.dist, w.type, w.noBoss = 10, t, true end), STICK, t .. ': owner not here, sticks to itself')
        end

        -- ── Mobs about ─────────────────────────────────────────────────────────
        local function fight() w.haters, w.dist, w.stick, w.nav, w.stop = 1, 29, true, true, 0 end
        local STOPPED = '/squelch /stick off; /squelch /moveto off; /squelch /nav stop'
        eq(chase(fight), STOPPED, 'mobs on us and the leader near: stays put')
        eq(chase(function() fight(); w.stick = false end), '/squelch /nav stop', 'not sticking: only nav')
        eq(chase(function() fight(); w.nav = false end), '/squelch /stick off; /squelch /moveto off', 'not walking: only the stick')
        eq(chase(function() fight(); los() end), '/squelch /stick off; /squelch /moveto off', 'los: nav is not touched')
        for what, f in pairs({
            ['ChaseAssist 2']         = function() w.on = 2 end,
            ['the main assist']       = function() s.session.iAmMA = true end,
            ['a puller']              = function() s.session.role = 'puller' end,
            ['a leader far away']     = function() w.dist = 30 end,
        }) do eq(chase(function() fight(); w.nav, w.stick = false, false; f() end), NAV, what .. ': goes on following') end

        -- ── Stopped on the way ─────────────────────────────────────────────────
        for _, how in ipairs({ 'nav', 'los' }) do
            chase(function() s.pull.moveUse = how; w.tick = function(t) if t > 0.5 then s.session.paused = true end end end)
            yes(took() < 0.8, how .. ': paused on the way: stops waiting')
            chase(function() s.pull.moveUse = how; w.tick = function(t) if t > 0.5 then w.id = 0 end end; w.held = true end)
            yes(took() < 1, how .. ': the leader is gone: stops')
        end

        -- ── The pet ────────────────────────────────────────────────────────────
        yes(chase(function() w.pet, w.stance = 9, 'GUARD' end):find('^/pet follow; '), 'a guarding pet comes along')
        eq(chase(function() w.pet = 9 end), NAV, 'one that follows is left alone')
        eq(chase(function() w.stance = 'GUARD' end), NAV, 'and no pet, no command')
    end)

    for k, v in pairs(realMock) do MockMQ[k] = v end
    rawset(os, 'clock', realClock); rawset(_G, 'printf', realPrintf)
    for _, m in ipairs(CLEAR) do package.loaded[m] = nil end
    if not ok then error(err, 0) end
end

return M
