local WC = WritCrafter

-- Skill levelling from writs. Turning in a writ gives experience to the skills on your bar. When
-- one reaches rank 4, its last (a base skill that can now morph, or a morph at its highest):
--   at Rolis Hlaalu, his round of turn-ins stops (Writs/Rolis.lua asks Skills.Maxed), so you can
--     morph it or slot another skill before the rest are handed in (setting rolisStopOnSkill);
--   for a daily writ nothing needs stopping, since each crate is its own conversation, so it's
--     only announced (setting dailySkillNotice).
-- Only the rank decides: the rank-up event's maxRank and the game's "at morph" flag report every
-- rank-up as the last one. The event's morph is 0 for the base skill, 1 or 2 for a morph.
local Skills = {}
WC.Skills = Skills

local LAST_RANK = 4
-- Rank-ups and the turned-in quest are separate events, in no promised order, and one turn-in can
-- bring several skills to rank 4: they're collected for a moment, then named together, if a daily
-- writ was turned in around then.
local SETTLE_MS = 500
local DAILY_MS  = 3000   -- a daily writ this long before the rank-up is what brought it

local maxed          -- { name, rank, canMorph }: reached during the current round at Rolis
local reached = {}   -- skills at rank 4 away from Rolis, not looked at yet

-- The large banner with its sound, for a skill that reached its last rank.
function Skills.Banner(canMorph, detail)
    WC.Notices.Banner(GetString(canMorph and WRITCRAFTER_BANNER_SKILL_MORPH or WRITCRAFTER_BANNER_SKILL_MAX), detail)
    if WC.settings.craftNotice then
        PlaySound(SOUNDS.ABILITY_MORPH_AVAILABLE or SOUNDS.GENERAL_ALERT_ERROR)
    end
end

-- The skill that reached rank 4 during this round at Rolis, or nil.
function Skills.Maxed()
    return maxed
end

-- A new round of turn-ins at Rolis (or the old one was stopped): only what it ranks up counts.
function Skills.StartRound()
    maxed = nil
end

local function AnnounceDailySkills()
    local skills = reached
    reached = {}
    if not WC.Dialogs.DailyTurnedInSince(GetFrameTimeMilliseconds() - DAILY_MS - SETTLE_MS) then
        return
    end
    maxed = nil   -- not from Rolis: a round with him isn't stopped for it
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
    Skills.Banner(canMorph, table.concat(lines, "\n"))
end

local function OnAbilityRankUpdate(_, progressionIndex, rank, maxRank, morph)
    local name = zo_strformat("<<1>>", GetAbilityProgressionAbilityInfo(progressionIndex, morph, rank))
    WC.Log.Debug("Skill rank up: %s, rank %s (maxRank %s, morph %s)", name, tostring(rank),
        tostring(maxRank), tostring(morph))
    if (rank or 0) < LAST_RANK then
        return
    end
    local skill = { name = name, rank = rank, canMorph = morph == 0 }
    if WC.settings.rolisStopOnSkill then
        maxed = skill
    end
    if not WC.Rolis.AtRolis() then
        reached[#reached + 1] = skill
        WC.Util.Later("DailySkills", SETTLE_MS, AnnounceDailySkills)
    end
end

function Skills.Init()
    EVENT_MANAGER:RegisterForEvent(WC.name .. "Skills", EVENT_ABILITY_PROGRESSION_RANK_UPDATE, OnAbilityRankUpdate)
end
