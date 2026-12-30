local WC = WritCrafter

local Master = {}
WC.Master = Master

Master.KIND_SMITHING     = "smithing"
Master.KIND_ENCHANTING   = "enchanting"
Master.KIND_ALCHEMY      = "alchemy"
Master.KIND_PROVISIONING = "provisioning"

Master.PROVISIONING_REQUIRED = 8

-- The sealed writ's icon is the most reliable way to tell the seven crafts apart.
local CRAFT_BY_ICON = {
    ["/esoui/art/icons/master_writ_blacksmithing.dds"] = CRAFTING_TYPE_BLACKSMITHING,
    ["/esoui/art/icons/master_writ_clothier.dds"]      = CRAFTING_TYPE_CLOTHIER,
    ["/esoui/art/icons/master_writ_woodworking.dds"]   = CRAFTING_TYPE_WOODWORKING,
    ["/esoui/art/icons/master_writ_jewelry.dds"]       = CRAFTING_TYPE_JEWELRYCRAFTING,
    ["/esoui/art/icons/master_writ_enchanting.dds"]    = CRAFTING_TYPE_ENCHANTING,
    ["/esoui/art/icons/master_writ_alchemy.dds"]       = CRAFTING_TYPE_ALCHEMY,
    ["/esoui/art/icons/master_writ_provisioning.dds"]  = CRAFTING_TYPE_PROVISIONING,
}

local KIND_BY_CRAFT = {
    [CRAFTING_TYPE_BLACKSMITHING]   = Master.KIND_SMITHING,
    [CRAFTING_TYPE_CLOTHIER]        = Master.KIND_SMITHING,
    [CRAFTING_TYPE_WOODWORKING]     = Master.KIND_SMITHING,
    [CRAFTING_TYPE_JEWELRYCRAFTING] = Master.KIND_SMITHING,
    [CRAFTING_TYPE_ENCHANTING]      = Master.KIND_ENCHANTING,
    [CRAFTING_TYPE_ALCHEMY]         = Master.KIND_ALCHEMY,
    [CRAFTING_TYPE_PROVISIONING]    = Master.KIND_PROVISIONING,
}

-- [link] = parsed writ, or false for "not a master writ we understand"
local cache = {}

-- The game's own writ text says how many to make ("Craft 1 Rubedite Axe"). Language
-- independent because only the digits are read.
local function RequiredCount(link, fallback)
    local text = GenerateMasterWritBaseText(link) or ""
    for digits in text:gmatch("%d+") do
        local n = tonumber(digits)
        if n and n > 0 and n <= 100 then
            return n
        end
    end
    return fallback
end

-- Fills in a writ's craft-specific fields. A sealed writ's link and an accepted quest's master
-- writ details carry the same facts, laid out differently; both are read into these names
-- first: itemId (glyph, food or drink), templateId, materialId (enchanting level, alchemy
-- solvent), quality, setId, trait, style, and effects (the three alchemy effects).
local function Fill(writ, fields)
    if writ.kind == Master.KIND_SMITHING then
        writ.templateId = fields.templateId
        writ.template   = WC.Data.Smithing.TEMPLATES[fields.templateId]
        writ.quality    = fields.quality
        writ.setId      = fields.setId
        writ.trait      = fields.trait
        writ.style      = fields.style
    elseif writ.kind == Master.KIND_ENCHANTING then
        writ.glyphId = fields.itemId
        writ.glyph   = WC.Data.Enchanting.GLYPHS[fields.itemId]
        writ.level   = WC.Data.Enchanting.LEVELS[fields.materialId]
        writ.quality = fields.quality
    elseif writ.kind == Master.KIND_ALCHEMY then
        local Alchemy = WC.Data.Alchemy
        writ.solvent = Alchemy.SOLVENTS[fields.materialId]
        writ.effects = {}
        for index, effect in ipairs(fields.effects) do
            writ.effects[index] = Alchemy.Normalize(effect)
        end
    else
        writ.resultId = fields.itemId
    end
    return writ
end

-- A sealed writ link's fields. After the link type: 4 = item ID, 10-15 = the six writ fields
-- (smithing: template, -, quality, set, trait, style; enchanting: glyph, level, quality; alchemy:
-- solvent, three effects; provisioning: the dish), 24 = reward.
local function LinkFields(link, kind)
    local f = { ZO_LinkHandler_ParseLink(link) }
    local n = {}
    for i = 10, 15 do
        n[i] = tonumber(f[i]) or 0
    end
    return {
        itemId = n[10], templateId = n[10], quality = n[12], setId = n[13], trait = n[14], style = n[15],
        materialId = kind == Master.KIND_ALCHEMY and n[10] or n[11],
        effects = { n[11], n[12], n[13] },
    }, tonumber(f[24]) or 0
end

-- New Life charity writs (Deep Winter, Imperial) have icons of their own. Each asks for
-- one furnishing or dish, made from a plan or recipe, at that plan's station with the provisioning
-- call (as their accepted quests show). The item is looked for in the writ fields, the first one
-- that's something a recipe makes; the Debug line shows the link for checking. Anything else
-- (other holiday writs, anything new) is left alone.
Master.CHARITY_REQUIRED = 12

-- The writ's text names the item but no count ("Craft a Rough Bowl, Common"), and the counts
-- differ: Deep Winter items are 12, some Imperial ones fewer. Known counts by item, then what
-- accepted quests have shown (charityCounts, account-wide, learned in FromInfo), else 12.
local CHARITY_COUNTS = {
    [117943] = 3,   -- Rough Bowl, Common (seen in the game)
    [117963] = 3,   -- Rough Bedroll, Basic (UESP)
    [120410] = 3,   -- Rough Cup, Empty (from an accepted quest)
    [118048] = 1,   -- Common Table, Slanted (UESP)
}

local function CharityCount(itemId)
    local learned = WC.sv.charityCounts
    return learned and learned[itemId] or CHARITY_COUNTS[itemId] or Master.CHARITY_REQUIRED
end

-- An accepted charity quest showed how many of an item it asks for: remember it, and correct
-- sealed writs already read (the next re-match uses it).
local function LearnCharityCount(itemId, required)
    if CharityCount(itemId) == required then
        return
    end
    WC.sv.charityCounts = WC.sv.charityCounts or {}
    WC.sv.charityCounts[itemId] = required
    for _, writ in pairs(cache) do
        if writ and writ.charity and writ.resultId == itemId then
            writ.required = required
        end
    end
end

-- Accepted charity quests. Both kinds are called "A Charitable Contribution", and one may ask for a
-- dish, just like a provisioning master writ, so neither the name nor the item tells them apart.
-- Its name and description together do: they're the same for every quest of one kind. When
-- WritCrafter (or you) accepts a sealed charity writ, that pair is remembered with the writ's kind
-- (charityQuests, account-wide), and from then on every quest with it is a charity quest of that
-- kind. The description alone isn't enough: Deep Winter's is empty, and so are master writs'.
function Master.QuestIdentity(questIndex)
    local _, description = GetJournalQuestInfo(questIndex)
    return GetJournalQuestName(questIndex) .. "\n" .. (description or "")
end

-- The charity kind of an accepted quest ("charity:<sealed writ name>"), or nil.
function Master.CharityKind(questIndex)
    local kinds = WC.sv.charityQuests
    return kinds and kinds[Master.QuestIdentity(questIndex)]
end

-- A sealed charity writ's kind: its name (Deep Winter, Imperial), since every request has its own
-- item ID and the game allows one quest of each kind, whatever it asks for.
function Master.CharityKindOf(link)
    return "charity:" .. GetItemLinkName(link)
end

function Master.LearnCharityQuest(questIndex, kind)
    WC.sv.charityQuests = WC.sv.charityQuests or {}
    WC.sv.charityQuests[Master.QuestIdentity(questIndex)] = kind
end

local function Charity(link)
    local f = { ZO_LinkHandler_ParseLink(link) }
    local itemId, listIndex, recipeIndex
    for i = 10, 23 do
        local id = tonumber(f[i]) or 0
        if id > 0 then
            local _, list, recipe = GetRecipeInfoFromItemId(id)
            if list and recipe then
                itemId, listIndex, recipeIndex = id, list, recipe
                break
            end
        end
    end
    local station = listIndex and select(7, GetRecipeInfo(listIndex, recipeIndex))
    local required = itemId and CharityCount(itemId) or Master.CHARITY_REQUIRED
    WC.Log.Debug("Holiday writ %s: item %s, station %s, %d needed; text \"%s\"",
        GetItemLinkName(link), tostring(itemId), tostring(station), required,
        (GenerateMasterWritBaseText(link) or ""):gsub("\n", " / "))
    if not station or station == 0 then
        return nil
    end
    return {
        link     = link,
        craft    = station,
        kind     = Master.KIND_PROVISIONING,
        charity  = true,   -- not accepted at Rolis: it's handed in at a crate or to Selvari Abello
        resultId = itemId,
        vouchers = zo_round((tonumber(f[24]) or 0) / 10000),
        required = required,
    }
end

local function Build(link)
    if GetItemLinkItemType(link) ~= ITEMTYPE_MASTER_WRIT then
        return nil
    end
    local craft = CRAFT_BY_ICON[GetItemLinkInfo(link)]
    if not craft then
        return Charity(link)
    end
    local kind = KIND_BY_CRAFT[craft]
    local fields, reward = LinkFields(link, kind)
    -- How many: the writ's own text, else the usual count. A provisioning writ's sealed text
    -- ("Craft a Longfin Pasty…") gives no number, but the quest asks for 8, two batches of four
    -- with the provisioning quantity passives (as WritWorthy and Dolgubon's craft it).
    local fallback = 1
    if kind == Master.KIND_ALCHEMY then
        fallback = WC.Data.Alchemy.MASTER_REQUIRED
    elseif kind == Master.KIND_PROVISIONING then
        fallback = Master.PROVISIONING_REQUIRED
    end
    return Fill({
        link     = link,
        craft    = craft,
        kind     = kind,
        vouchers = zo_round(reward / 10000),
        required = RequiredCount(link, fallback),
    }, fields)
end

-- Returns the parsed writ for a sealed master writ link, or nil.
function Master.Parse(link)
    if not link or link == "" then
        return nil
    end
    local hit = cache[link]
    if hit == nil then
        hit = Build(link) or false
        cache[link] = hit
    end
    return hit or nil
end

-- The writ for an accepted master writ quest's condition (the sealed writ is used up when it's
-- accepted), built from the quest's own details, or nil. GetQuestConditionMasterWritInfo returns
-- the sealed writ's fields: item ID (glyph, food or potion; 0 for gear), material (enchanting level,
-- alchemy solvent), craft, quality, item template, set, trait, style, and the alchemy effects
-- packed one per byte. required is the quest's own count.
function Master.ReadInfo(questIndex, stepIndex, conditionIndex)
    local itemId, materialId, craft, quality, templateId, setId, trait, style, encodedEffects =
        GetQuestConditionMasterWritInfo(questIndex, stepIndex, conditionIndex)
    return {
        itemId = itemId or 0, materialId = materialId or 0, craft = craft or 0, quality = quality or 0,
        templateId = templateId or 0, setId = setId or 0, trait = trait or 0, style = style or 0,
        effects = encodedEffects or 0,
    }
end

-- Whether the game gave master writ details for a condition at all (a craft, or an item). Also
-- true for writs WritCrafter can't craft (e.g. holiday writs), whose tasks aren't daily ones.
function Master.IsWritInfo(info)
    return info.itemId ~= 0 or info.craft ~= 0
end

local function FromInfo(info, required)
    local kind = KIND_BY_CRAFT[info.craft]
    if not kind then
        return nil
    end
    -- Smithing writs name a template and no item; the others name the item.
    if kind == Master.KIND_SMITHING then
        if (info.templateId or 0) == 0 then
            return nil
        end
    elseif (info.itemId or 0) == 0 then
        return nil
    end
    -- The quest packs the three alchemy effects into one number, one per byte.
    local packed = info.effects or 0
    local fields = {
        itemId = info.itemId, templateId = info.templateId, materialId = info.materialId,
        quality = info.quality, setId = info.setId, trait = info.trait, style = info.style,
        effects = { zo_floor(packed / 65536) % 64, zo_floor(packed / 256) % 64, packed % 64 },
    }
    -- New Life charity writs come through as provisioning writs, some naming a
    -- furnishing. Its plan is crafted with the same provisioning call, but at the plan's own
    -- station (woodworking, blacksmithing, clothing...), so the writ belongs to that station.
    local craft, charity = info.craft, nil
    if kind == Master.KIND_PROVISIONING then
        local _, listIndex, recipeIndex = GetRecipeInfoFromItemId(info.itemId)
        if listIndex and recipeIndex then
            local station = select(7, GetRecipeInfo(listIndex, recipeIndex))
            if station and station ~= 0 then
                craft = station
            end
            -- A furnishing: only charity writs ask for one. Its count teaches sealed writs.
            if craft ~= CRAFTING_TYPE_PROVISIONING then
                charity = true
                LearnCharityCount(info.itemId, required)
            end
        end
    end
    return Fill({ craft = craft, kind = kind, required = required, vouchers = 0, charity = charity }, fields)
end

Master.FromInfo = FromInfo

-- Accepted master writ quests in the journal: { quest, questIndex, writ, condition }, where condition is the
-- craft task while it's still to do (as in WC.Daily.Conditions) and nil once the quest has moved
-- on to delivery. That task leaves the journal when it's done, so each writ's details are
-- remembered per character (by quest name: only one master writ of each kind can be accepted)
-- and its items keep their badge until it's turned in. Worked out once per journal read.
local acceptedList, acceptedGeneration
local searched = {}   -- [quest] = true: no remembered details, and its hidden tasks had none

function Master.Accepted()
    local generation = WC.Daily.Generation()
    if acceptedList and acceptedGeneration == generation then
        return acceptedList
    end
    local saved = WC.character.acceptedWrits
    local craftTasks = {}
    for _, condition in ipairs(WC.Daily.Conditions(true)) do
        if condition.writ then
            craftTasks[condition.quest] = condition
        end
    end
    local list = {}
    for _, entry in ipairs(WC.Daily.Quests()) do
        local quest, questIndex = entry.quest, entry.questIndex
        local condition = craftTasks[quest]
        if condition then
            saved[quest] = { info = condition.info, required = condition.max }
        elseif not saved[quest] and not searched[quest] then
            -- Accepted before WritCrafter remembered it: a finished task may still carry the
            -- details even though it's no longer shown. Looked for once per quest.
            searched[quest] = true
            for stepIndex = 1, GetJournalQuestNumSteps(questIndex) do
                for conditionIndex = 1, GetJournalQuestNumConditions(questIndex, stepIndex) do
                    if not saved[quest] then
                        local info = Master.ReadInfo(questIndex, stepIndex, conditionIndex)
                        local _, _, max = GetJournalQuestConditionInfo(questIndex, stepIndex, conditionIndex)
                        local required = (max and max > 0) and max or 1
                        if FromInfo(info, required) then
                            saved[quest] = { info = info, required = required }
                        end
                    end
                end
            end
        end
        local record = saved[quest]
        local writ = condition and condition.writ or (record and FromInfo(record.info, record.required))
        if writ then
            -- FromInfo can only tell a charity quest by a furnishing; the description knows it.
            writ.charity = writ.charity or Master.CharityKind(questIndex) ~= nil or nil
            list[#list + 1] = { quest = quest, questIndex = questIndex, writ = writ, condition = condition }
        end
    end
    acceptedList, acceptedGeneration = list, generation
    return list
end

-- Whether a crafting quest (by the name WC.Daily knows it by) is an accepted master writ, a charity
-- quest included. Everything that tells daily writs from master writs asks this.
function Master.IsAcceptedQuest(quest)
    Master.Accepted()
    return WC.character.acceptedWrits[quest] ~= nil
end

-- Turned in or abandoned: forget it. A new quest may be looked for again.
local function OnJournalChanged(event, ...)
    if event == EVENT_QUEST_REMOVED then
        -- Quests sharing this name were known by tagged names ("Name #1a2b", see WC.Daily): forget
        -- those too. One still in the journal is looked for again under the name it has now.
        local questName = select(3, ...)
        local prefix = questName .. " #"
        for _, list in ipairs({ WC.character.acceptedWrits, searched }) do
            for key in pairs(list) do
                if key == questName or key:sub(1, #prefix) == prefix then
                    list[key] = nil
                end
            end
        end
    elseif event == EVENT_QUEST_ADDED then
        ZO_ClearTable(searched)
    end
end

function Master.Init()
    WC.character.acceptedWrits = WC.character.acceptedWrits or {}
    WC.Daily.OnJournalChanged(OnJournalChanged)
end
