local WC = WritCrafter

-- Accept & Turn In (PLAN §2.6.1), like WritWorthy's: the writs you've crafted are accepted with a
-- button (or keybind), you talk to Rolis Hlaalu yourself (the game never lets an addon start a
-- conversation), and the turn-in dialog is then stepped through for you.
--   Accept: uses each crafted sealed writ in the backpack whose items are in the backpack too,
--           and accepts the quest it offers. The game allows only one quest of each kind, and
--           refuses a writ whose quest you already have: no offer comes, so that writ and its
--           craft are skipped for this round.
--   Turn in: at Rolis, picks the turn-in options by their type (not their text), and completes
--           a quest only when it's one of your accepted master writs. Optionally ends the
--           conversation after the last one, and accepts the next batch.
local Rolis = {}
WC.Rolis = Rolis

local OFFER_TIMEOUT_MS = 3000   -- no offer by then: the game refused the writ
local NEXT_WRIT_MS     = 300    -- pause between writs, so the journal settles
local BOX_WAIT_STEP_MS = 500    -- checking again whether reward boxes are done opening
local BOX_WAIT_MAX_MS  = 15000  -- longest a round waits for them

local Say = WC.Util.Say

-- Accepting ------------------------------------------------------------------------------------

local run   -- { accepted, skipped = {uid}, skippedCraft = {craft}, waiting = {uid, craft}, manual, resume }
-- An NPC conversation is open: using a sealed writ then offers no quest (2026-12-19: talking to
-- Rolis again before the next writ was accepted left that round with nothing to hand in), so
-- accepting waits for it to end and then carries on (run.resume).
local inChatter = false
local lastChatterMs = -1   -- when the last conversation began (see OfferTimeout)

-- Which kind each charity quest is: both kinds' quests share one name, but not a description.
-- Learned when WritCrafter accepts one (charityKinds, account-wide: description -> the sealed
-- writ's kind), so a kind you hold isn't tried and refused every round (2026-12-20).
local function DescriptionKey(journalIndex)
    local _, description = GetJournalQuestInfo(journalIndex)
    return description or ""
end

-- Crafted writs in the backpack ready to accept: { bagId, slotIndex, uid, craft }, and how many
-- crafted writs still have their items in the bank (turning in needs them in the backpack).
-- charityOnly: just New Life charity writs (after a charity turn-in). A charity writ's "craft"
-- here is its kind, by the sealed writ's name (Deep Winter, Imperial; each request has its own
-- item ID), since the game allows one quest of each kind, whatever it asks for.
local function Candidates(charityOnly)
    local list, banked = {}, 0
    for slotIndex in WC.Inventory.Slots(BAG_BACKPACK) do
        if GetItemType(BAG_BACKPACK, slotIndex) == ITEMTYPE_MASTER_WRIT
            and not WC.Inventory.IsProtected(BAG_BACKPACK, slotIndex) then
            local link = GetItemLink(BAG_BACKPACK, slotIndex)
            local writ = WC.Master.Parse(link)
            local uid = WC.Util.UniqueId(BAG_BACKPACK, slotIndex)
            local status = writ and (writ.charity or not charityOnly) and WC.Reservations.GetWritStatus(uid)
            if status and status.crafted then
                -- One writ's worth is enough: a stack of identical writs is accepted one at a time.
                if status.inBackpack >= status.required / (status.writs or 1) then
                    list[#list + 1] = { bagId = BAG_BACKPACK, slotIndex = slotIndex, uid = uid,
                        craft = writ.charity and ("charity:" .. GetItemLinkName(link)) or writ.craft,
                        charity = writ.charity }
                else
                    banked = banked + 1
                end
            end
        end
    end
    return list, banked
end

local function FinishAccepting()
    local ready, banked = Candidates(run.charityOnly)
    -- Master writs go to Rolis, charity writs to a crate or Selvari Abello: said separately.
    local master = run.accepted - run.charity
    if master > 0 then
        Say(WRITCRAFTER_ROLIS_ACCEPTED, master)
    end
    if run.charity > 0 then
        Say(WRITCRAFTER_ROLIS_ACCEPTED_CHARITY, run.charity)
    end
    if run.accepted == 0 and run.manual then
        Say(WRITCRAFTER_ROLIS_NONE)
    elseif run.accepted == 0 then
        WC.Log.Debug("Accept: nothing accepted (%d crafted writs ready in the backpack, %d with items in the bank)",
            #ready, banked)
    end
    if banked > 0 and (run.manual or run.accepted > 0) then
        Say(WRITCRAFTER_ROLIS_BANKED, banked)
    end
    run = nil
end

local function AcceptNext()
    if not run then
        return
    end
    if inChatter then
        WC.Log.Debug("Accept: waiting for the conversation to end")
        run.resume = true
        return
    end
    -- A reward box is opening (or about to): the game takes one item use at a time, so a writ used
    -- now would offer no quest. Wait for it, up to BOX_WAIT_MAX_MS a round.
    if WC.Rewards.Busy() and (run.boxWaitMs or 0) < BOX_WAIT_MAX_MS then
        if not run.boxWaitMs then
            WC.Log.Debug("Accept: waiting for reward boxes to open")
        end
        run.boxWaitMs = (run.boxWaitMs or 0) + BOX_WAIT_STEP_MS
        WC.Util.Later("RolisBoxWait", BOX_WAIT_STEP_MS, AcceptNext)
        return
    end
    if IsUnitInCombat("player") then
        Say(WRITCRAFTER_ROLIS_COMBAT)
        run = nil
        return
    end
    if GetNumJournalQuests() >= MAX_JOURNAL_QUESTS then
        Say(WRITCRAFTER_ROLIS_JOURNAL_FULL)
        FinishAccepting()
        return
    end
    -- Crafts that already have an accepted master writ quest: the game would refuse another, so
    -- none of their writs is tried (no waiting on refusals through a bag full of writs).
    local active, charityHeld, charityQuests = {}, 0, {}
    for _, entry in ipairs(WC.Master.Accepted()) do
        if entry.writ.charity then   -- charity quests don't take a craft's place, but their kind's
            charityHeld = charityHeld + 1
            charityQuests[entry.quest] = true
        else
            active[entry.writ.craft] = true
        end
    end
    local kinds = WC.sv.charityKinds
    if kinds and charityHeld > 0 then
        for _, quest in ipairs(WC.Daily.Quests()) do
            local kind = charityQuests[quest.quest] and kinds[DescriptionKey(quest.questIndex)]
            if kind then
                active[kind] = true
            end
        end
    end
    local candidates = Candidates(run.charityOnly)
    if WC.settings.logLevel >= WC.Log.LEVEL_DEBUG then
        local crafts = {}
        for craft in pairs(active) do
            crafts[#crafts + 1] = type(craft) == "string" and craft:gsub("^charity:", "") or WC.Util.CraftName(craft)
        end
        WC.Log.Debug("Accept: %d crafted writ(s) ready; quests already held: %s", #candidates,
            #crafts > 0 and table.concat(crafts, ", ") or "none")
    end
    -- Master writs first, then charity writs: which charity kinds you already hold isn't known
    -- (both quests have one name), so a held kind is only found by a refused offer, and that wait
    -- shouldn't hold up the master writs. Holding two charity quests (both kinds), none is tried.
    for pass = 1, 2 do
        local charityPass = pass == 2
        for _, candidate in ipairs(candidates) do
            if (candidate.charity or false) == charityPass and not (charityPass and charityHeld >= 2)
                and not run.skipped[candidate.uid] and not run.skippedCraft[candidate.craft]
                and not active[candidate.craft] then
                run.waiting = { uid = candidate.uid, craft = candidate.craft, charity = candidate.charity,
                    usedMs = GetFrameTimeMilliseconds() }
                WC.Util.UseItem(candidate.bagId, candidate.slotIndex)
                local uid = candidate.uid
                zo_callLater(function() Rolis.OfferTimeout(uid) end, OFFER_TIMEOUT_MS)
                return
            end
        end
    end
    FinishAccepting()
end

-- No offer came for the writ just used: the game refused it (most likely you already have its
-- quest). Skip it, and its craft, for this round.
function Rolis.OfferTimeout(uid)
    if run and run.waiting and run.waiting.uid == uid then
        if inChatter then
            -- A conversation opened meanwhile, so the writ couldn't be offered: not refused.
            WC.Log.Debug("Accept: no quest offered (a conversation opened); trying again when it ends")
            run.waiting = nil
            run.resume = true
            return
        end
        if lastChatterMs >= run.waiting.usedMs - 500 then
            -- A conversation began and ended meanwhile (2026-12-20: a quick word with Rolis): it
            -- took the item use, not a refusal. Try again.
            WC.Log.Debug("Accept: no quest offered (a conversation came and went); trying again")
            run.waiting = nil
            AcceptNext()
            return
        end
        if WC.Rewards.OpenedSince(run.waiting.usedMs - 1000) then
            -- A reward box was opened around then and took the item use: not refused, try again.
            WC.Log.Debug("Accept: no quest offered (a reward box was opening); trying again")
            run.waiting = nil
            AcceptNext()
            return
        end
        WC.Log.Debug("Accept: no quest offered within %d ms for the writ just used; skipped", OFFER_TIMEOUT_MS)
        run.skipped[uid] = true
        run.skippedCraft[run.waiting.craft] = true
        run.waiting = nil
        AcceptNext()
    end
end

-- Accepts the crafted writs in your backpack. manual: from the button or keybind (says so when
-- there's nothing to do); otherwise the next batch after a turn-in.
function Rolis.AcceptCrafted(manual, charityOnly)
    if run then
        -- Already accepting: widen that run instead of dropping this request (2026-12-20: a
        -- Rolis round's accept was dropped while a crate's charity-only run went on, so its
        -- master writs were never accepted). One started by hand also says what it did.
        if run.charityOnly and not charityOnly then
            run.charityOnly = false
            WC.Log.Debug("Accept: already running; now for master writs too")
        else
            WC.Log.Debug("Accept: already running, not started again")
        end
        if manual ~= false then
            run.manual = true
        end
        return
    end
    run = { accepted = 0, charity = 0, skipped = {}, skippedCraft = {}, manual = manual ~= false,
        charityOnly = charityOnly }
    AcceptNext()
end

-- The writ's "Sealed ... Writ" offer: accept it after a moment (as WritWorthy did; the dialog
-- needs to be up), then clear the dialog so it doesn't block the next writ.
local OFFER_ACCEPT_MS = 300
local function OnQuestOffered()
    if run and run.waiting then
        zo_callLater(function()
            if run and run.waiting then
                AcceptOfferedQuest()
                ResetChatter()
            end
        end, OFFER_ACCEPT_MS)
    end
end

local function OnQuestAdded(_, journalIndex)
    if run and run.waiting then
        run.accepted = run.accepted + 1
        if run.waiting.charity then
            run.charity = run.charity + 1
            WC.sv.charityKinds = WC.sv.charityKinds or {}
            WC.sv.charityKinds[DescriptionKey(journalIndex)] = run.waiting.craft
        end
        run.skippedCraft[run.waiting.craft] = true   -- one of each craft per batch
        run.waiting = nil
        zo_callLater(AcceptNext, NEXT_WRIT_MS)
    end
end

-- Turning in -----------------------------------------------------------------------------------

local turnIn = { count = 0, lastAt = 0, acceptAfter = false }
local CONVERSATION_GAP_MS = 15000   -- a turn-in this long ago belongs to an earlier conversation

local function AtRolis()
    local name = zo_strformat("<<1>>", GetUnitName("interact"))
    return name ~= "" and name == GetString(WRITCRAFTER_ROLIS_NAME)
end

-- Your accepted master writ quests, by journal index, and whether any is ready to hand in. By
-- index, not name: two can share a name ("A Masterful Weapon": blacksmithing and woodworking),
-- and WC.Daily then tells them apart with a tag the journal's own name doesn't have.
local function AcceptedQuests()
    local keys, anyReady = {}, false
    for _, entry in ipairs(WC.Master.Accepted()) do
        if not entry.writ.charity then   -- handed in elsewhere, not to Rolis
            keys[entry.quest] = true
            anyReady = anyReady or entry.condition == nil
        end
    end
    local byIndex = {}
    for _, quest in ipairs(WC.Daily.Quests()) do
        if keys[quest.quest] then
            byIndex[quest.questIndex] = true
        end
    end
    return byIndex, anyReady
end

local TURN_IN_OPTIONS = {
    [CHATTER_START_ADVANCE_COMPLETABLE_QUEST_CONDITIONS] = true,   -- "I've finished the ... job."
    [CHATTER_START_COMPLETE_QUEST] = true,                         -- "<Finish the job.>"
}

-- Skill levelling: writ turn-ins give experience to the skills on your bar. When one reaches rank
-- 4, its last (a base skill that can now morph, or a morph at its highest), the turn-ins stop, so
-- you can morph it or slot another before handing in the rest. Only the rank decides: the event's
-- maxRank and GetAbilityProgressionXPInfo's "at morph" flag were tried first (2026-12-19) and
-- stopped on every rank-up. morph is 0 for the base skill, 1 or 2 for a morph.
--   Daily writs give that experience too. There, nothing needs stopping (each crate is its own
-- conversation), so it's only announced; the setting is dailySkillNotice (asked 2026-12-27).
local SKILL_LAST_RANK = 4
local maxedSkill   -- { name, rank, canMorph }: reached since this conversation's turn-ins began

-- The large banner with its sound, for a skill that reached its last rank.
local function SkillBanner(canMorph, detail)
    WC.Notices.Banner(GetString(canMorph and WRITCRAFTER_BANNER_SKILL_MORPH or WRITCRAFTER_BANNER_SKILL_MAX), detail)
    if WC.settings.craftNotice then
        PlaySound(SOUNDS.ABILITY_MORPH_AVAILABLE or SOUNDS.GENERAL_ALERT_ERROR)
    end
end

-- Rank-ups and the turned-in quest are separate events, in no promised order, and one turn-in can
-- bring several skills to rank 4: they're collected for a moment, then named together, if a daily
-- writ was turned in around then.
local SKILL_SETTLE_MS = 500
local DAILY_SKILL_MS  = 3000   -- a daily writ this long before the rank-up is what brought it
local reached = {}             -- skills at rank 4 not looked at yet

local function AnnounceDailySkills()
    local skills = reached
    reached = {}
    if not WC.Dialogs.DailyTurnedInSince(GetFrameTimeMilliseconds() - DAILY_SKILL_MS - SKILL_SETTLE_MS) then
        return
    end
    maxedSkill = nil   -- not from Rolis: a round with him isn't stopped for it
    if not WC.settings.dailySkillNotice then
        return
    end
    local lines, canMorph = {}, false
    for _, skill in ipairs(skills) do
        canMorph = canMorph or skill.canMorph
        lines[#lines + 1] = zo_strformat(skill.canMorph and WRITCRAFTER_DAILY_SKILL_MORPH or WRITCRAFTER_DAILY_SKILL_MAX,
            skill.name, skill.rank)
        WC.Log.Say(lines[#lines])
    end
    SkillBanner(canMorph, table.concat(lines, "\n"))
end

local function OnAbilityRankUpdate(_, progressionIndex, rank, maxRank, morph)
    local name = zo_strformat("<<1>>", GetAbilityProgressionAbilityInfo(progressionIndex, morph, rank))
    WC.Log.Debug("Skill rank up: %s, rank %s (maxRank %s, morph %s)", name, tostring(rank),
        tostring(maxRank), tostring(morph))
    if (rank or 0) < SKILL_LAST_RANK then
        return
    end
    local skill = { name = name, rank = rank, canMorph = morph == 0 }
    if WC.settings.rolisStopOnSkill then
        maxedSkill = skill
    end
    if not AtRolis() then
        reached[#reached + 1] = skill
        WC.Util.Later("DailySkills", SKILL_SETTLE_MS, AnnounceDailySkills)
    end
end

-- Stops this conversation's turn-ins for a maxed skill: what's handed in so far is reported, and
-- the conversation is ended so the skills window can be used. Accepted writs not handed in stay
-- in the journal for the next talk with Rolis.
local function StopForSkill()
    if turnIn.count > 0 then
        Say(WRITCRAFTER_ROLIS_TURNED_IN, turnIn.count)
    end
    Say(maxedSkill.canMorph and WRITCRAFTER_ROLIS_SKILL_MORPH or WRITCRAFTER_ROLIS_SKILL_MAX,
        maxedSkill.name, maxedSkill.rank)
    -- And in the middle of the screen, with a sound, so it isn't missed in chat.
    SkillBanner(maxedSkill.canMorph, zo_strformat(maxedSkill.canMorph and WRITCRAFTER_BANNER_SKILL_MORPH_DETAIL
        or WRITCRAFTER_BANNER_SKILL_MAX_DETAIL, maxedSkill.name))
    maxedSkill = nil
    turnIn.count = 0
    -- The next batch is still accepted (accepting gives no experience), so after changing your
    -- skills, talking to Rolis carries straight on.
    turnIn.acceptAfter = WC.settings.rolisAcceptNext and #(Candidates()) > 0
    EndInteraction(INTERACTION_CONVERSATION)
end

-- Nothing left to hand in this conversation.
local function FinishTurnIn()
    Say(WRITCRAFTER_ROLIS_TURNED_IN, turnIn.count)
    turnIn.count = 0
    local ready = #(Candidates())
    turnIn.acceptAfter = WC.settings.rolisAcceptNext and ready > 0
    WC.Log.Debug("Turn-in round done: %d crafted writ(s) ready, next batch %s", ready,
        turnIn.acceptAfter and "accepted when the conversation ends" or "not accepted")
    if WC.settings.rolisClose then
        EndInteraction(INTERACTION_CONVERSATION)
    end
end

local function OnChatterBegin(_, optionCount)
    inChatter = true
    lastChatterMs = GetFrameTimeMilliseconds()
    if not WC.settings.rolisTurnIn or not AtRolis() then
        return
    end
    if GetFrameTimeMilliseconds() - turnIn.lastAt > CONVERSATION_GAP_MS then
        turnIn.count = 0
    end
    if turnIn.count == 0 then
        maxedSkill = nil   -- a fresh round of turn-ins: only what it ranks up counts
    elseif maxedSkill then
        StopForSkill()
        return
    end
    local _, anyReady = AcceptedQuests()
    if anyReady then
        for optionIndex = 1, optionCount or 0 do
            local _, optionType = GetChatterOption(optionIndex)
            if TURN_IN_OPTIONS[optionType] then
                SelectChatterOption(optionIndex)
                return
            end
        end
    end
    if turnIn.count > 0 then
        FinishTurnIn()
    end
end

-- The game's "complete quest" dialog: only your accepted master writs are completed.
local function OnQuestCompleteDialog(_, journalIndex)
    if not WC.settings.rolisTurnIn or not AtRolis() then
        return
    end
    -- Checked here too: the experience from the last turn-in can arrive after the next one was
    -- picked, and this is the last moment before it's handed in.
    if maxedSkill and turnIn.count > 0 then
        StopForSkill()
        return
    end
    local byIndex = AcceptedQuests()
    if byIndex[journalIndex] then
        CompleteQuest()
        turnIn.count = turnIn.count + 1
        turnIn.lastAt = GetFrameTimeMilliseconds()
    end
end

-- The conversation closed: accept the next batch, if that's on and writs are left.
local function OnChatterEnd()
    inChatter = false
    if turnIn.acceptAfter then
        WC.Log.Debug("Conversation ended: accepting the next batch")
        turnIn.acceptAfter = false
        zo_callLater(function() Rolis.AcceptCrafted(false) end, 500)
    elseif run and run.resume and not run.waiting then
        -- Accepting was waiting for this conversation to end: carry on.
        WC.Log.Debug("Conversation ended: carrying on accepting")
        run.resume = false
        zo_callLater(AcceptNext, 500)
    end
end

function Rolis.Init()
    local namespace = WC.name .. "Rolis"
    EVENT_MANAGER:RegisterForEvent(namespace, EVENT_QUEST_OFFERED, OnQuestOffered)
    EVENT_MANAGER:RegisterForEvent(namespace, EVENT_QUEST_ADDED, OnQuestAdded)
    EVENT_MANAGER:RegisterForEvent(namespace, EVENT_CHATTER_BEGIN, OnChatterBegin)
    EVENT_MANAGER:RegisterForEvent(namespace, EVENT_QUEST_COMPLETE_DIALOG, OnQuestCompleteDialog)
    EVENT_MANAGER:RegisterForEvent(namespace, EVENT_CHATTER_END, OnChatterEnd)
    EVENT_MANAGER:RegisterForEvent(namespace, EVENT_ABILITY_PROGRESSION_RANK_UPDATE, OnAbilityRankUpdate)
end
