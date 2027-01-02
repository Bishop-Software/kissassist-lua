-- healing/med.lua — sitting to med, and healing a tank pet between pulls.

local mq = require('mq')

local Med = {}
local _state, _utils, _cast, _cond, _movement, _comms, Heal

function Med.init(state, utils, cast, cond, movement, comms, heal)
    _state    = state
    _utils    = utils
    _cast     = cast
    _cond     = cond
    _movement = movement
    _comms    = comms
    Heal      = heal
end

-- Port of DoPetMedStuff, the end of Sub DoWeMed (mac:4141-4163). A pullerpettank
-- or hunterpettank whose pet is at or below 50% HP (or any time with
-- PetForceHealOnMed) heals the pet up to MedStop before the next pull. The mac
-- blocks in a loop; here heal.petMedding holds pulls (init.lua Phase 9,
-- findMobToPull, the Pull tab's hold line) and each call casts one |pet heal.
-- The hold ends when the pet is gone, reaches MedStop, or a mob has aggro.
-- Like the mac, the heals are tried from the bottom of the list up and the
-- entry's HP field only has to be non-zero (the pet need not be under it).
local PET_MED_ROLES = { pullerpettank = true, hunterpettank = true }
function Med.doPetMedStuff()
    local h     = _state.heal
    local pet   = mq.TLO.Me.Pet
    local petID = pet.ID() or 0
    if not PET_MED_ROLES[_state.session.role] or petID == 0
            or _state.combat.aggroTargetID ~= '' then
        h.petMedding = false
        return
    end
    local petPct = pet.PctHPs() or 100
    if petPct >= h.medStop then
        if h.petMedding then _utils.debug('heals', 'doPetMedStuff: pet healed up') end
        h.petMedding = false
        return
    end
    if mq.TLO.Me.Invis() then return end  -- mac:4141; a cast would break invis
    if not h.petMedding then
        if petPct > 50 and not _state.pet.forceHealOnMed then return end
        h.petMedding = true
        printf('\ayWaiting on pet to full health before next pull')
    end

    local list    = h.healsArray or {}
    local petDist = pet.Distance() or 9999
    for j = #list, 1, -1 do
        local slot  = list[j]
        local parts = {}
        for p in ((slot.name or '') .. '|'):gmatch('([^|]*)|') do parts[#parts + 1] = p end
        local spell  = parts[1] or ''
        local hp     = tonumber(parts[2]) or 0
        local condNo = slot.condNo or 0
        if (parts[3] or ''):lower() == 'pet' and spell ~= '' and hp ~= 0
                and (condNo == 0 or not _cond or _cond.eval(condNo)) then
            local range = tonumber(mq.TLO.Spell(spell).Range()) or 0
            if range == 0 then range = 100 end  -- as doPetHealStuff
            if petDist < range then
                _utils.debug('heals', string.format('doPetMedStuff: pet %d%% -> %s', petPct, spell))
                _cast.castWhat(spell, petID, 'Med')
                if _state.cast.castReturn == 'CAST_SUCCESS' then
                    _comms.announce(string.format('%s on  >> %s <<', spell, pet.CleanName() or 'pet'), 'o')
                end
                return
            end
        end
    end
end

-- Roles that med their own health back up before pulling (mac:4102).
local HP_MED_ROLES = { puller = true, pullerpettank = true, hunter = true, hunterpettank = true }

local function announce(msg)
    if _comms and _comms.announce then _comms.announce(msg, 't') else printf('%s', msg) end
end

-- Port of Sub DoWeMed (mac:3836), non-blocking: heal.medding holds pulls and
-- each call sits, checks the stat, and ends the med at MedStop.
--   * Mana/endurance med below MedStart (mac:3873).
--   * MeddingInterrupted (mac:3875-3955, state 1): a mob ending a med leaves
--     heal.medInterrupted set, and after the fight the med resumes up to
--     MedStop even above MedStart ("Medding Interrupted ... time to Resume").
--     States 2-5 are the PullPause rest and GroupWatch waits, whose holds in
--     the port already survive a fight (Holds.pullPauseCheck, GroupWatch).
--   * Puller/hunter roles at or below 50% health med their HP up to MedStop
--     (mac:4102-4139, state 6), heal.medHP. Unlike the mac, an interrupted HP
--     med doesn't turn every later check into a mana med (its state 6 sticks).
--   * A bard stops its medley before it sits (mac:3917-3926 CastBardCheck 0 +
--     /twist clear); Bard.doBardStuff leaves the OOC medley off while medding.
--     With a MedMedley set it sings that instead (mac TwistMed, Bard.singMed):
--     one song seated, several standing. Not for an HP med (mac:4102 just sits).
-- Not ported: MedForceOn (MA sitting) and the medding
-- CalledTargetID handling. Called from the main loop (init.lua).
function Med.doWeMed()
    local h = _state.heal
    local isBard = _state.session.iAmABard
    -- One pass of posture: sing the med songs or stop the medley, then sit.
    local function sitOrSing(stopSongs)
        if isBard then
            local bard = require('modules.bard')
            local how  = not h.medHP and bard.singMed() or nil
            if how == 'stand' then return end
            if not how and stopSongs then bard.stopMedley() end
        end
        if not mq.TLO.Me.Mount.ID() and not mq.TLO.Me.Sitting() then mq.cmd('/sit') end
    end
    local function endSongs()
        if isBard then require('modules.bard').endMed() end
    end
    if not h.medOn then
        endSongs()
        -- MedOn turned off mid-med: don't keep holding pulls
        h.medding, h.medHP, h.medInterrupted, h.petMedding = false, false, false, false
        return
    end
    -- Wait out a cast, but not a bard's song: the OOC medley keeps one playing
    -- nearly all the time, so waiting on it would mean a bard never meds.
    local bardSong = isBard and (mq.TLO.Me.BardSongPlaying() or _state.bard.medPlaying)
    if not bardSong and ((mq.TLO.Me.Casting.ID() or 0) ~= 0 or mq.TLO.Window('CastingWindow').Open()) then return end
    -- Only med in combat if medCombat is on (mac:3838). A mob on us ends a med
    -- in progress, as the mac's med loop does (mac:4042-4053); otherwise a stale
    -- medding flag would keep holding pulls (chain pulls) through the fight.
    if not h.medCombat and _state.combat.aggroTargetID ~= '' then
        if h.medding and not h.medHP and not h.medInterrupted then
            h.medInterrupted = true  -- resume after the fight (mac MeddingInterrupted)
            _utils.debug('heals', 'doWeMed: med interrupted by a mob')
        end
        h.medding, h.medHP, h.petMedding = false, false, false
        endSongs()
        return
    end
    if mq.TLO.Me.Moving() then return end
    Heal.doPetMedStuff()

    local stat = h.medStat
    if stat == '' then return end
    local me = mq.TLO.Me
    local pct
    if stat == 'Mana' then pct = me.PctMana() or 100 else pct = me.PctEndurance() or 100 end

    if not h.medding then
        local resume = h.medInterrupted and pct < h.medStop
        if pct < h.medStart or resume then
            h.medding, h.medHP = true, false
            printf('\awMedding until %s %d%% (now %d%%)', stat, h.medStop, pct)
            if pct < h.medStart then
                announce(string.format('My %s is %d%% time to med.', stat, pct))
            else
                announce(string.format('Medding Interrupted. My %s is %d%% time to Resume.', stat, pct))
            end
        elseif h.medInterrupted then
            h.medInterrupted = false  -- already back at MedStop
        elseif HP_MED_ROLES[_state.session.role] and (me.PctHPs() or 100) <= 50 then
            h.medding, h.medHP = true, true
            printf('\awMedding to 100%% health')
            local mv = _state.movement
            if mv.returnToCamp and _movement and (mv.campX ~= 0 or mv.campY ~= 0) then
                local dy, dx = (me.Y() or 0) - mv.campY, (me.X() or 0) - mv.campX
                if math.sqrt(dx * dx + dy * dy) > 15 then _movement.doWeMove(0, 'dowemed') end
            end
        else
            return
        end
        -- mac:3917-3926: a bard stops its songs before it sits to med
        sitOrSing(true)
        return
    end

    local cur = h.medHP and (me.PctHPs() or 100) or pct
    if cur >= h.medStop then
        _utils.debug('heals', string.format('doWeMed: done medding %s at %d%%', h.medHP and 'HP' or stat, cur))
        h.medding, h.medHP, h.medInterrupted = false, false, false
        endSongs()
        -- Stay seated through a PullPause rest (Pull.pullPauseCheck stands us)
        -- or while GroupWatch waits on a member (it stands us when done).
        if me.Sitting() and not _state.pull.pauseHold and (h.gwWatchID or 0) == 0 then
            mq.cmd('/stand')
        end
    else
        -- Stop a song that started mid-med (a queued buff, say) unless it's a
        -- med song, and re-sit if something stood us up
        sitOrSing(bardSong)
    end
end

return Med
