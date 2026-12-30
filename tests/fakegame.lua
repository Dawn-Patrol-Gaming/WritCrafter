-- A made-up game, just big enough to run WritCrafter's own code outside of the real one: bags, a journal, a writ board,
-- a delivery crate, Rolis, the bank, a merchant and a provisioning station. Time only passes with Game.Wait.
-- Used by test_tests.lua. Only what's needed is there; anything else stops with "attempt to call global".

local Game = { clock = 1000, items = {}, bags = {}, quests = {}, recipes = {}, chat = {}, currency = {}, missing = {} }

-- Constants: every name in capitals that wasn't given a value gets its own. Names that aren't in
-- tests\constants.lua (checked against the game's documentation) are noted in Game.unknownConstants, and
-- test_tests.lua fails on them: a misspelled constant would otherwise pass here and be nil in the game.
local nextValue = 5000
local NOT_THERE = { FCOIS = true, SYSTEMS = true, EHT = true }
local KNOWN = {}
for _, list in pairs(require("constants")) do
    for _, name in ipairs(list) do KNOWN[name] = true end
end
Game.unknownConstants = {}
setmetatable(_G, { __index = function(_, name)
    if type(name) == "string" and name:match("^[A-Z][A-Z0-9_]+$") and not NOT_THERE[name] then
        if not KNOWN[name] then Game.unknownConstants[name] = true end
        nextValue = nextValue + 1
        rawset(_G, name, nextValue)
        return nextValue
    end
end })
BAG_WORN, BAG_BACKPACK, BAG_BANK, BAG_VIRTUAL, BAG_SUBSCRIBER_BANK, BAG_HOUSE_BANK_ONE, BAG_HOUSE_BANK_TEN = 0, 1, 2, 5, 6, 7, 16
CRAFTING_TYPE_INVALID, CRAFTING_TYPE_BLACKSMITHING, CRAFTING_TYPE_CLOTHIER, CRAFTING_TYPE_ENCHANTING = 0, 1, 2, 3
CRAFTING_TYPE_ALCHEMY, CRAFTING_TYPE_PROVISIONING, CRAFTING_TYPE_WOODWORKING, CRAFTING_TYPE_JEWELRYCRAFTING = 4, 5, 6, 7
MAX_JOURNAL_QUESTS, INTERACTION_NONE = 25, 0
ITEM_FUNCTIONAL_QUALITY_NORMAL, ITEM_FUNCTIONAL_QUALITY_MAGIC, ITEM_FUNCTIONAL_QUALITY_ARCANE = 1, 2, 3
ITEM_FUNCTIONAL_QUALITY_ARTIFACT, ITEM_FUNCTIONAL_QUALITY_LEGENDARY = 4, 5
ITEM_TRAIT_TYPE_NONE = 0
SLASH_COMMANDS, ESO_Dialogs = {}, {}
SOUNDS = setmetatable({}, { __index = function() return "sound" end })
local BAG_SIZES = { [BAG_BACKPACK] = 40, [BAG_BANK] = 60, [BAG_SUBSCRIBER_BANK] = 60 }

-- Time and events -------------------------------------------------------------------------------------------

local timers, updates, handlers = {}, {}, {}
function GetGameTimeMilliseconds() return Game.clock end
GetFrameTimeMilliseconds = GetGameTimeMilliseconds
function GetFrameDeltaTimeMilliseconds() return 16 end
function GetTimeStamp() return 1700000000 + math.floor(Game.clock / 1000) end
function zo_callLater(Run, ms) timers[#timers + 1] = { at = Game.clock + (ms or 0), Run = Run } end

EVENT_MANAGER = {}
function EVENT_MANAGER:RegisterForEvent(name, event, Run)
    assert(event, "no event for " .. name)
    for _, handler in ipairs(handlers) do if handler.name == name and handler.event == event then return false end end
    handlers[#handlers + 1] = { name = name, event = event, Run = Run, filters = {} }
end
function EVENT_MANAGER:UnregisterForEvent(name, event)
    for i = #handlers, 1, -1 do if handlers[i].name == name and handlers[i].event == event then table.remove(handlers, i) end end
end
function EVENT_MANAGER:AddFilterForEvent(name, event, ...)
    for _, handler in ipairs(handlers) do
        if handler.name == name and handler.event == event then
            for i = 1, select("#", ...), 2 do handler.filters[select(i, ...)] = select(i + 1, ...) end
        end
    end
end
function EVENT_MANAGER:RegisterForUpdate(name, ms, Run) updates[name] = { every = math.max(ms, 50), at = Game.clock + ms, Run = Run } end
function EVENT_MANAGER:UnregisterForUpdate(name) updates[name] = nil end

function Game.Fire(event, ...)
    local all = {}
    for i, handler in ipairs(handlers) do all[i] = handler end
    for _, handler in ipairs(all) do
        if handler.event == event then
            local bag = handler.filters[REGISTER_FILTER_BAG_ID]
            if not bag or bag == ... then handler.Run(event, ...) end
        end
    end
end

function Game.Wait(seconds)
    local stop = Game.clock + seconds * 1000
    while Game.clock < stop do
        Game.clock = Game.clock + 50
        local due = {}
        for i = #timers, 1, -1 do
            if timers[i].at <= Game.clock then table.insert(due, 1, table.remove(timers, i)) end
        end
        table.sort(due, function(a, b) return a.at < b.at end)
        for _, timer in ipairs(due) do timer.Run() end
        local names = {}
        for name in pairs(updates) do names[#names + 1] = name end
        table.sort(names)
        for _, name in ipairs(names) do
            local update = updates[name]
            if update and update.at <= Game.clock then
                update.at = Game.clock + update.every
                update.Run()
            end
        end
    end
end

-- Texts -------------------------------------------------------------------------------------------------------

local strings = {}
function ZO_CreateStringId(name, text)
    strings[#strings + 1] = text
    rawset(_G, name, 100000 + #strings)
end
function GetString(id, index)
    if type(id) == "string" then return id .. tostring(index) end
    return strings[id - 100000] or ""
end
function zo_strformat(format, ...)
    if type(format) == "number" then format = GetString(format) end
    local values = { ... }
    return (format:gsub("<<[%a]*:?(%d)>>", function(i)
        local value = tostring(values[tonumber(i)] or "")
        return (value:gsub("%^%a+", ""))
    end))
end
zo_min, zo_max, zo_floor, zo_ceil = math.min, math.max, math.floor, math.ceil
function zo_round(value) return math.floor(value + 0.5) end
function ZO_CommaDelimitNumber(value) return tostring(value) end
function ZO_ClearTable(list) for key in pairs(list) do list[key] = nil end end
function ZO_DeepTableCopy(from)
    local copy = {}
    for key, value in pairs(from) do copy[key] = type(value) == "table" and ZO_DeepTableCopy(value) or value end
    return copy
end
-- Hooks on global functions run, as in the game (the accept guard watches writ use through them); hooks on objects don't.
-- Each login starts from the unhooked functions.
local unhooked = {}   -- [name] = the function before any hook, or false
local function Unhooked(name)
    if unhooked[name] == nil then unhooked[name] = _G[name] or false end
    return _G[name] or function() end
end
function ZO_PreHook(name, hook)
    if type(name) ~= "string" then return end
    local original = Unhooked(name)
    _G[name] = function(...) if hook(...) then return end return original(...) end
end
function SecurePostHook(name, hook)
    if type(name) ~= "string" then return end
    local original = Unhooked(name)
    _G[name] = function(...)
        local results = { original(...) }
        hook(...)
        return unpack(results)
    end
end
function PlaySound() end
ZO_QueuedSoundPlayer = { New = function() return setmetatable({}, { __index = function() return function() end end }) end }
function GetCVar() return "en" end
function GetAPIVersion() return 101051 end
function GetWorldName() return "NA Megaserver" end
function GetCurrentCharacterId() return "1" end
CHAT_ROUTER = { AddSystemMessage = function(_, text) Game.chat[#Game.chat + 1] = text end }
ZO_SavedVars = { NewAccountWide = function(_, name, _, _, defaults, profile)
    local all = rawget(_G, name) or {}
    rawset(_G, name, all)
    all[profile] = all[profile] or { ["@me"] = { ["$AccountWide"] = defaults } }
    return all[profile]["@me"]["$AccountWide"]
end }

-- Controls: enough for WritCrafter's own notices and for looking at a window.
local Control = {}
Control.__index = Control
function Game.NewControl(name, controlType, rect)
    local control = setmetatable({ name = name, controlType = controlType, rect = rect or { 0, 0, 100, 20 }, children = {} }, Control)
    if name then rawset(_G, name, control) end
    return control
end
for _, name in ipairs({ "SetDrawTier", "SetDrawLayer", "SetMouseEnabled", "SetDimensions", "SetAnchor", "SetFont", "SetColor",
    "SetHorizontalAlignment", "SetDimensionConstraints", "SetMovable", "SetClampedToScreen", "ClearAnchors", "SetHandler",
    "SetAnchorFill", "SetAlpha", "SetTexture" }) do Control[name] = function() end end
function Control:GetName() return self.name end
function Control:SetHidden(hidden) self.hidden = hidden end
function Control:IsHidden() return self.hidden == true end
Control.IsControlHidden = Control.IsHidden
function Control:SetText(text) self.text = text end
function Control:GetText() return self.text end
function Control:GetType() return self.controlType end
function Control:WasTruncated() return self.isCut == true end
function Control:GetNumChildren() return #self.children end
function Control:GetChild(i) return self.children[i] end
function Control:GetLeft() return self.rect[1] end
function Control:GetTop() return self.rect[2] end
function Control:GetRight() return self.rect[3] end
function Control:GetBottom() return self.rect[4] end
function Control:GetWidth() return self.rect[3] - self.rect[1] end
function Control:GetHeight() return self.rect[4] - self.rect[2] end
WINDOW_MANAGER = {
    CreateTopLevelWindow = function(_, name) return Game.NewControl(name) end,
    CreateControl = function(_, name, _, controlType) return Game.NewControl(name, controlType) end,
    CreateControlFromVirtual = function(_, name) return Game.NewControl(name) end,
}
ZO_SimpleSceneFragment = { New = function() return {} end }
HUD_SCENE = { AddFragment = function() end }
HUD_UI_SCENE = HUD_SCENE
GuiRoot = Game.NewControl(nil, nil, { 0, 0, 1920, 1080 })

-- Items and bags ---------------------------------------------------------------------------------------------

function Game.Link(itemId, field)
    return string.format("|H1:item:%d:0:0:0:0:0:%s:0:0:0:0:0:0:0:0:0:0:0:0:0:0|h|h", itemId, tostring(field or 0))
end
local function IdOf(link) return tonumber((link or ""):match("item:(%d+)")) or 0 end
local function ItemOf(link) return Game.items[IdOf(link)] or {} end
GetItemLinkItemId = IdOf
function ZO_LinkHandler_ParseLink(link)
    local fields = {}
    for field in link:match("|H%d:(.-)|h"):gmatch("[^:]+") do fields[#fields + 1] = field end
    return "", "1", unpack(fields)
end
function GetItemLinkName(link) return ItemOf(link).name or "" end
function GetItemLinkItemType(link) return ItemOf(link).type or 0, ItemOf(link).special or 0 end
function GetItemLinkInfo(link) return ItemOf(link).icon or "" end
function GetItemLinkFunctionalQuality(link) return ItemOf(link).quality or 1 end
function GetItemLinkTraitInfo(link) return ItemOf(link).trait or 0 end
function GetItemLinkCraftingSkillType(link) return ItemOf(link).craft or 0 end
function GetItemLinkRequiredChampionPoints() return 150 end
function GetItemLinkReagentTraitInfo(link, i) return i > (ItemOf(link).unknown or 0) end
function GetMaxTraits() return 4 end
function IsItemLinkCrafted() return true end
function GetItemLinkEquipType() return 0 end
function GetItemLinkArmorType() return 0 end
function GetItemLinkWeaponType() return 0 end
function GetItemLinkItemStyle() return 0 end
function CanItemLinkBeVirtual(link) return ItemOf(link).isMaterial == true end
function GenerateMasterWritBaseText(link) return ItemOf(link).text or "" end
function GetItemLinkSetInfo() return false end

for _, bagId in ipairs({ BAG_BACKPACK, BAG_BANK, BAG_SUBSCRIBER_BANK, BAG_VIRTUAL }) do Game.bags[bagId] = {} end
local function Slot(bagId, slotIndex) return Game.bags[bagId] and Game.bags[bagId][slotIndex] end
function GetBagSize(bagId) return BAG_SIZES[bagId] or 0 end
function ZO_GetNextBagSlotIndex(bagId, slotIndex)
    local nextIndex = nil
    for index in pairs(Game.bags[bagId] or {}) do
        if index > (slotIndex or -1) and (not nextIndex or index < nextIndex) then nextIndex = index end
    end
    return nextIndex
end
function GetItemId(bagId, slotIndex) local slot = Slot(bagId, slotIndex) return slot and IdOf(slot.link) or 0 end
function GetItemLink(bagId, slotIndex) local slot = Slot(bagId, slotIndex) return slot and slot.link or "" end
function GetItemName(bagId, slotIndex) return GetItemLinkName(GetItemLink(bagId, slotIndex)) end
function GetItemType(bagId, slotIndex) return GetItemLinkItemType(GetItemLink(bagId, slotIndex)) end
function GetItemTrait(bagId, slotIndex) return GetItemLinkTraitInfo(GetItemLink(bagId, slotIndex)) end
function GetItemInfo() return "", 1, 10 end
function GetSlotStackSize(bagId, slotIndex) local slot = Slot(bagId, slotIndex) return slot and slot.count or 0, 200 end
function GetItemUniqueId(bagId, slotIndex) local slot = Slot(bagId, slotIndex) return slot and slot.uid or 0 end
function Id64ToString(id) return tostring(id) end
function IsItemPlayerLocked() return false end
function IsItemStolen() return false end
function IsItemJunk() return false end
function CanItemBeMarkedAsJunk() return true end
function SetItemIsJunk() end
function IsESOPlusSubscriber() return Game.isPlus end
function GetNumBagFreeSlots(bagId)
    local used = 0
    for _ in pairs(Game.bags[bagId]) do used = used + 1 end
    return GetBagSize(bagId) - used
end
function GetItemLinkStacks(link)
    local function Count(bagId)
        local count = 0
        for _, slot in pairs(Game.bags[bagId]) do if IdOf(slot.link) == IdOf(link) then count = count + slot.count end end
        return count
    end
    return Count(BAG_BACKPACK), Count(BAG_BANK) + Count(BAG_SUBSCRIBER_BANK), Count(BAG_VIRTUAL)
end

local nextUid = 0
local function Changed(bagId, slotIndex, isNew, change)
    Game.Fire(EVENT_INVENTORY_SINGLE_SLOT_UPDATE, bagId, slotIndex, isNew, 0, 0, change)
end
function Game.Put(bagId, itemId, count, field, slotWanted)
    for index, slot in pairs(Game.bags[bagId]) do
        if not slotWanted and not field and IdOf(slot.link) == itemId and slot.count + count <= 200 then
            slot.count = slot.count + count
            Changed(bagId, index, true, count)
            return index
        end
    end
    local index = slotWanted or 0
    while Game.bags[bagId][index] do index = index + 1 end
    nextUid = nextUid + 1
    Game.bags[bagId][index] = { link = Game.Link(itemId, field), count = count, uid = nextUid }
    Changed(bagId, index, true, count)
    return index
end
function Game.Take(bagId, slotIndex, count)
    local slot = Slot(bagId, slotIndex)
    slot.count = slot.count - count
    if slot.count <= 0 then Game.bags[bagId][slotIndex] = nil end
    Changed(bagId, slotIndex, false, -count)
end
function Game.TakeItem(itemId, count)
    for _, bagId in ipairs({ BAG_VIRTUAL, BAG_BACKPACK, BAG_BANK, BAG_SUBSCRIBER_BANK }) do
        for index = 0, 80 do
            local slot = Slot(bagId, index)
            if slot and IdOf(slot.link) == itemId and count > 0 then
                local part = math.min(slot.count, count)
                count = count - part
                Game.Take(bagId, index, part)
            end
        end
    end
end
function IsProtectedFunction(name) return name == "UseItem" end
function CallSecureProtected(name, ...) return _G[name](...) end
function RequestMoveItem(fromBag, fromSlot, toBag, toSlot, count)
    zo_callLater(function()
        local slot = Slot(fromBag, fromSlot)
        if not slot or Game.isBankStuck then return end
        local uid, itemId = slot.uid, IdOf(slot.link)
        Game.Take(fromBag, fromSlot, count)
        if Slot(toBag, toSlot) then
            Slot(toBag, toSlot).count = Slot(toBag, toSlot).count + count
        else
            Game.bags[toBag][toSlot] = { link = slot.link, count = count, uid = uid, itemId = itemId }
        end
        Changed(toBag, toSlot, true, count)
        Game.UpdateTasks()
    end, 100)
end

-- Money ---------------------------------------------------------------------------------------------------------

Game.currency = { [CURT_MONEY] = 5000, [CURT_WRIT_VOUCHERS] = 40 }
function GetCurrentMoney() return Game.currency[CURT_MONEY] end
function GetCurrencyAmount(currency) return Game.currency[currency] end
function Game.Pay(currency, amount, reason)
    local old = Game.currency[currency]
    Game.currency[currency] = old + amount
    if currency == CURT_MONEY then
        Game.Fire(EVENT_MONEY_UPDATE, old + amount, old, reason)
    end
    Game.Fire(EVENT_CURRENCY_UPDATE, currency, CURRENCY_LOCATION_CHARACTER, old + amount, old, reason)
end
function TransferCurrency(currency, amount)
    zo_callLater(function() Game.Pay(currency, -amount, CURRENCY_CHANGE_REASON_BANK_DEPOSIT) end, 100)
end
function StackBag() end

-- The journal ---------------------------------------------------------------------------------------------------

-- quest: { name, type, tasks = { { text, itemId, max, acquire } }, master = resultId, gold, vouchers, box, description, step,
-- charity }. A task counts what's in the backpack; when all are done only the delivery is left, as in the game. A charity
-- writ (New Life) reads like a provisioning master writ, but is handed in at a crate or to Selvari Abello, not to Rolis.
local function CountInBackpack(itemId) return (GetItemLinkStacks(Game.Link(itemId))) end
function Game.UpdateTasks()
    for index, quest in pairs(Game.quests) do
        local isReady = true
        for _, task in ipairs(quest.tasks) do
            local count = CountInBackpack(task.itemId)
            if task.acquire then count = count + select(3, GetItemLinkStacks(Game.Link(task.itemId))) end
            task.current = math.min(count, task.max)
            if task.current < task.max then isReady = false end
        end
        -- The game sends no EVENT_QUEST_ADVANCED when a daily writ's last item is made (seen in the game 2026-11-10 and
        -- 2026-12-30: no such event while the step changes to the delivery); only the counters change.
        quest.isReady = isReady
        Game.Fire(EVENT_QUEST_CONDITION_COUNTER_CHANGED, index, quest.name)
    end
end
function GetJournalQuestIsComplete() return false end   -- (its delivery is still a task)
function IsValidQuestIndex(index) return Game.quests[index] ~= nil end
function GetNumJournalQuests() local count = 0 for _ in pairs(Game.quests) do count = count + 1 end return count end
function GetJournalQuestType(index) return Game.quests[index] and Game.quests[index].type end
function GetJournalQuestName(index) return Game.quests[index] and Game.quests[index].name or "" end
function GetJournalQuestInfo(index)
    local quest = Game.quests[index] or {}
    return GetJournalQuestName(index), quest.description or "", quest.step or ""
end
function GetJournalQuestNumSteps() return 1 end
function GetJournalQuestNumConditions(index) return Game.quests[index].isReady and 1 or #Game.quests[index].tasks end
function GetJournalQuestConditionInfo(index, _, i)
    local quest = Game.quests[index]
    -- The delivery's condition type isn't known (to be read with /wc quests); anything but a craft or collect type does.
    if quest.isReady then return "Deliver Goods", 0, 1, false, false, false, true, QUEST_CONDITION_TYPE_INTERACT_OBJECT end
    local task = quest.tasks[i]
    return string.format("%s: %d / %d", task.text, task.current or 0, task.max), task.current or 0, task.max, false, false, false, true,
        task.acquire and QUEST_CONDITION_TYPE_HAS_ITEM or QUEST_CONDITION_TYPE_CRAFT_ITEM
end
function GetQuestConditionMasterWritInfo(index)
    local quest = Game.quests[index]
    if quest.master and not quest.isReady then return quest.master, 0, CRAFTING_TYPE_PROVISIONING, 0, 0, 0, 0, 0, 0 end
end
function DoesItemLinkFulfillJournalQuestCondition(link, index, _, i)
    local quest = Game.quests[index]
    return quest ~= nil and not quest.isReady and quest.tasks[i] ~= nil and quest.tasks[i].itemId == IdOf(link)
end
function DoesItemFulfillJournalQuestCondition(bagId, slotIndex, ...)
    return DoesItemLinkFulfillJournalQuestCondition(GetItemLink(bagId, slotIndex), ...)
end
function Game.AddQuest(quest)
    local index = 1
    while Game.quests[index] do index = index + 1 end
    Game.quests[index] = quest
    Game.Fire(EVENT_QUEST_ADDED, index, quest.name, "")
    Game.UpdateTasks()
    return index
end
function Game.FinishQuest(index)
    local quest = Game.quests[index]
    Game.quests[index] = nil
    -- rankUps: skills that get better from it, { { skill, rank, morph } }; the game promises no order.
    local function RankUps()
        for _, up in ipairs(quest.rankUps or {}) do Game.Fire(EVENT_ABILITY_PROGRESSION_RANK_UPDATE, up[1], up[2], 4, up[3]) end
    end
    if quest.isRankFirst then RankUps() end
    Game.Fire(EVENT_QUEST_COMPLETE, quest.name, 50, 0, 0, 0, quest.type)
    if not quest.isRankFirst then RankUps() end
    for _, task in ipairs(quest.tasks) do Game.TakeItem(task.itemId, task.max) end
    if quest.gold then Game.Pay(CURT_MONEY, quest.gold, CURRENCY_CHANGE_REASON_QUESTREWARD) end
    if quest.vouchers then Game.Pay(CURT_WRIT_VOUCHERS, quest.vouchers, CURRENCY_CHANGE_REASON_QUESTREWARD) end
    for _, boxId in ipairs(quest.boxes or {}) do Game.Put(BAG_BACKPACK, boxId, 1, "box") end
    Game.Fire(EVENT_QUEST_REMOVED, true, index, quest.name)
end

-- Talking ---------------------------------------------------------------------------------------------------------

-- unit: { name, isObject, offers = { quests } }: a writ board, a crate or Rolis.
local unit, options, offered, finishing = nil, {}, nil, nil
local offeredBy   -- { bagId, slotIndex } of the sealed writ whose quest is on offer: used up only once it's accepted
Game.interaction = INTERACTION_NONE
function GetInteractionType() return Game.interaction end
function GetUnitName(who) if who == "player" then return "Tester" end return unit and unit.name or "" end
function GetUnitType() return unit and (unit.isObject and UNIT_TYPE_INTERACTOBJ or UNIT_TYPE_MONSTER) end
function IsUnitInCombat() return false end
function GetChatterOptionCount() return #options end
function GetChatterOption(i) local option = options[i] return option.text, option.type, 0 end
local function ShowPage()
    options = {}
    for _, quest in ipairs(unit.offers or {}) do
        options[#options + 1] = { text = "<Examine the " .. quest.name .. ".>", type = CHATTER_START_NEW_QUEST_BESTOWAL, quest = quest }
    end
    for index, quest in pairs(Game.quests) do
        local forRolis = quest.master ~= nil and not quest.charity
        if quest.isReady and quest.type == QUEST_TYPE_CRAFTING and forRolis == (unit.name == "Rolis Hlaalu") and not unit.offers then
            options[#options + 1] = { text = "Finish " .. quest.name, type = CHATTER_START_COMPLETE_QUEST, finish = index }
        end
    end
    options[#options + 1] = { text = "Goodbye.", type = CHATTER_GOODBYE }
    Game.Fire(EVENT_CHATTER_BEGIN, #options)
end
function Game.Talk(to)
    unit, Game.interaction = to, INTERACTION_CONVERSATION
    ShowPage()
end
-- A page of the same conversation that names someone else (or no one), as seen at Rolis in the game.
function Game.OtherPage(name)
    local was = unit.name
    unit.name = name
    Game.Fire(EVENT_CHATTER_BEGIN, #options)
    unit.name = was
end
function EndInteraction()
    if not unit then return end
    unit, options, Game.interaction = nil, {}, INTERACTION_NONE
    Game.Fire(EVENT_CHATTER_END)
end
Game.Leave = EndInteraction
function SelectChatterOption(i)
    local option = options[i]
    zo_callLater(function()
        if not unit then return end
        if option.quest then
            offered = option.quest
            Game.Fire(EVENT_QUEST_OFFERED)
        elseif option.finish then
            finishing = option.finish
            Game.Fire(EVENT_QUEST_COMPLETE_DIALOG, option.finish)
        end
    end, 100)
end
function ResetChatter() end
function AcceptOfferedQuest()
    local quest, writ = offered, offeredBy
    offered, offeredBy = nil, nil
    zo_callLater(function()
        if writ then Game.Take(writ[1], writ[2], 1) end
        for i, other in ipairs(unit and unit.offers or {}) do if other == quest then table.remove(unit.offers, i) break end end
        Game.AddQuest(quest)
        if unit then ShowPage() end
    end, 100)
end
function CompleteQuest()
    local index = finishing
    zo_callLater(function()
        Game.FinishQuest(index)
        if unit then ShowPage() end
    end, 100)
end

-- Using writs and boxes ---------------------------------------------------------------------------------------------

function UseItem(bagId, slotIndex)
    local item = ItemOf(GetItemLink(bagId, slotIndex))
    zo_callLater(function()
        if item.contents then
            Game.Take(bagId, slotIndex, 1)
            Game.loot = item.contents
            Game.Fire(EVENT_LOOT_UPDATED)
        elseif item.gives then
            for _, quest in pairs(Game.quests) do if quest.name == item.gives.name then return end end -- one of each at a time
            offered = ZO_DeepTableCopy(item.gives)
            offeredBy = { bagId, slotIndex }
            Game.Fire(EVENT_QUEST_OFFERED)
        end
    end, 100)
end
function LootAll()
    local loot = Game.loot
    Game.loot = nil
    for _, itemId in ipairs(loot or {}) do Game.Put(BAG_BACKPACK, itemId, 1) end
    if loot then Game.Fire(EVENT_LOOT_CLOSED) end
end
function EndLooting() end

-- The provisioning station --------------------------------------------------------------------------------------------

-- recipes: { result, count, ingredients = { itemId, ... }, isKnown, station }. A furnishing plan names the station it's made
-- at (woodworking, ...); it's crafted there with the same provisioning call.
local isCrafting = false
local station = 0
function GetCraftingInteractionType() return station end
function GetCraftingInteractionMode() return 0 end
function ZO_CraftingUtils_IsPerformingCraftProcess() return isCrafting end
function GetCraftingSkillName(craft) return "Craft" .. craft end
function GetCraftingSkillLineIndices(craft) return 8, craft end
function GetSkillLineInfo() return "", Game.rank or 50 end
function Game.OpenStation(craft)
    station, Game.interaction = craft, INTERACTION_CRAFT
    Game.Fire(EVENT_CRAFTING_STATION_INTERACT, craft, false)
end
function Game.CloseStation()
    if station == 0 then return end
    local craft = station
    station, Game.interaction = 0, INTERACTION_NONE
    Game.Fire(EVENT_END_CRAFTING_STATION_INTERACT, craft)
end
function GetNumRecipeLists() return 1 end
function GetRecipeListInfo() return "", #Game.recipes end
function GetRecipeInfo(_, i)
    local recipe = Game.recipes[i]
    return recipe.isKnown, "", #recipe.ingredients, 0, 0, 0, recipe.station or CRAFTING_TYPE_PROVISIONING
end
function GetRecipeInfoFromItemId(itemId)
    for i, recipe in ipairs(Game.recipes) do if recipe.result == itemId then return CRAFTING_TYPE_PROVISIONING, 1, i end end
end
function GetRecipeResultItemLink(_, i) return Game.Link(Game.recipes[i].result) end
function GetRecipeResultQuantity(_, i) return Game.recipes[i].count end
function GetRecipeIngredientItemInfo() return "", "", 1 end
function GetRecipeIngredientItemLink(_, i, n) return Game.Link(Game.recipes[i].ingredients[n]) end
function GetMaxIterationsPossibleForRecipe(_, i)
    local most = 100
    for _, itemId in ipairs(Game.recipes[i].ingredients) do
        local backpack, bank, craftBag = GetItemLinkStacks(Game.Link(itemId))
        most = math.min(most, backpack + bank + craftBag)
    end
    return most, most == 0 and 7 or 0
end
function CraftProvisionerItem(_, i, times)
    isCrafting = true
    zo_callLater(function()
        isCrafting = false
        local recipe = Game.recipes[i]
        for _, itemId in ipairs(recipe.ingredients) do Game.TakeItem(itemId, times) end
        Game.Put(BAG_BACKPACK, recipe.result, recipe.count * times)
        Game.UpdateTasks()
        Game.Fire(EVENT_CRAFT_COMPLETED, station)
    end, 1000)
end
-- Enchanting: three runes make a glyph (Game.glyphs["potency:essence:aspect"] = glyph). Like the game, it
-- predicts the glyph only once all three runes are known; crafting with a rune translates it.
Game.glyphs, Game.knownRunes = {}, {}
local function RuneIds(pB, pS, eB, eS, aB, aS) return GetItemId(pB, pS), GetItemId(eB, eS), GetItemId(aB, aS) end
function IsRuneKnown(itemId) return Game.knownRunes[itemId] == true end
function AreAllEnchantingRunesKnown(...)
    local p, e, a = RuneIds(...)
    return IsRuneKnown(p) and IsRuneKnown(e) and IsRuneKnown(a)
end
function GetEnchantingResultingItemLink(...)
    local p, e, a = RuneIds(...)
    local glyph = Game.glyphs[p .. ":" .. e .. ":" .. a]
    return (AreAllEnchantingRunesKnown(...) and glyph) and Game.Link(glyph) or ""
end
function GetMaxIterationsPossibleForEnchantingItem(pB, pS, eB, eS, aB, aS)
    local most = math.min(GetSlotStackSize(pB, pS), GetSlotStackSize(eB, eS), GetSlotStackSize(aB, aS))
    return most, most == 0 and 7 or 0
end
function GetRunestoneSoundInfo() return "", 0 end
function CraftEnchantingItem(pB, pS, eB, eS, aB, aS, times)
    local p, e, a = RuneIds(pB, pS, eB, eS, aB, aS)
    isCrafting = true
    zo_callLater(function()
        isCrafting = false
        for _, itemId in ipairs({ p, e, a }) do
            Game.TakeItem(itemId, times)
            Game.knownRunes[itemId] = true
        end
        local glyph = Game.glyphs[p .. ":" .. e .. ":" .. a]
        if glyph then Game.Put(BAG_BACKPACK, glyph, times) end
        Game.UpdateTasks()
        Game.Fire(EVENT_CRAFT_COMPLETED, station)
    end, 1000)
end
local toDeconstruct = {}
function PrepareDeconstructMessage() toDeconstruct = {} end
function AddItemToDeconstructMessage(bagId, slotIndex, count) toDeconstruct[#toDeconstruct + 1] = { bagId, slotIndex, count } return true end
function SendDeconstructMessage()
    if Game.isDeconstructStuck then return end -- the game doesn't answer
    local list = toDeconstruct
    zo_callLater(function()
        for _, item in ipairs(list) do Game.Take(unpack(item)) end
        Game.Fire(EVENT_CRAFT_COMPLETED, station)
    end, 500)
end

-- Bank, storage and merchant ---------------------------------------------------------------------------------------------

local openBag = nil
function IsBankOpen() return openBag ~= nil end
function Game.OpenBank(bagId)
    openBag, Game.interaction = bagId or BAG_BANK, INTERACTION_BANK
    Game.Fire(EVENT_OPEN_BANK, openBag)
end
function Game.CloseBank()
    openBag, Game.interaction = nil, INTERACTION_NONE
    Game.Fire(EVENT_CLOSE_BANK)
end
function Game.OpenStore()
    Game.interaction = INTERACTION_VENDOR
    Game.Fire(EVENT_OPEN_STORE)
end
function Game.CloseStore()
    Game.interaction = INTERACTION_NONE
    Game.Fire(EVENT_CLOSE_STORE)
end
function SellInventoryItem(bagId, slotIndex, count)
    zo_callLater(function()
        Game.Take(bagId, slotIndex, count)
        Game.Pay(CURT_MONEY, 10 * count, CURRENCY_CHANGE_REASON_VENDOR)
    end, 100)
end

-- Skills and menus ---------------------------------------------------------------------------------------------------------

function GetSlotBoundId(slot) return slot == 3 and 77 or 0 end
function GetAbilityProgressionXPInfoFromAbilityId() return true, 5 end
function GetAbilityProgressionInfo() return "Annulment", 0, Game.skillRank or 1 end
function GetAbilityProgressionAbilityInfo(index) return "Skill" .. index end
local onScene
local scene = { GetName = function() return Game.menu or "hud" end }
SCENE_MANAGER = {
    RegisterCallback = function(_, _, Run)
        local Before = onScene
        onScene = function(...) if Before then Before(...) end Run(...) end
    end,
    GetCurrentScene = function() return scene end,
    ShowBaseScene = function() Game.CloseStation() end,
}
function Game.ShowMenu(name)
    Game.menu = name
    if onScene then onScene(scene, nil, SCENE_SHOWN) end
end

-- WritCrafter itself, without its windows -------------------------------------------------------------------------------------

function Game.Login(settings)
    for name, original in pairs(unhooked) do _G[name] = original or nil end
    for i = #handlers, 1, -1 do handlers[i] = nil end
    for i = #timers, 1, -1 do timers[i] = nil end
    for name in pairs(updates) do updates[name] = nil end
    local badge = {}
    local listed = {}
    for line in io.lines("WritCrafter.txt") do
        local path = line:match("^([%w/]+%.lua)%s*$")
        if path then listed[#listed + 1] = path end
    end
    for _, path in ipairs(listed) do
        if path == "UI/Settings.lua" then
            -- The windows are left out; what the rest asks of them is this.
            WritCrafter.InventoryIcons = { OnWritItemsChanged = function() end, Refresh = function() end, BadgeFor = function(bagId, slotIndex)
                return badge[GetItemId(bagId, slotIndex)]
            end }
        end
        if not path:match("^UI/") or path == "UI/Notices.lua" or path == "UI/WritStatus.lua" then
            if not (path == "Core/Slash.lua" or path == "Main.lua" or path == "Core/Perf.lua" or path == "Core/CheckData.lua"
                or path == "Core/Replaced.lua") then
                assert(loadfile(path))()
            end
        end
    end
    local WC = WritCrafter
    WC.QueueWindow = { OnQueueChanged = function() end, OnPolicyChanged = function() end, Open = function() end }
    WC.ExclusionsWindow = { OnPolicyChanged = function() end, Open = function() end }
    WC.Markers = { RefreshSoon = function() end, Refresh = function() end }
    Game.badge = badge
    for _, name in ipairs({ "SavedVars", "Log", "ItemUse", "Inventory", "Price", "Rules", "Master", "Reservations", "Queue", "Engine", "Daily", "DailyItems",
        "Bank", "Rolis", "Skills", "AcceptGuard", "Dialogs", "WritStatus", "Rewards" }) do WC[name].Init() end
    WC.Policy.ApplyShippedListOnce()   -- as Main.lua does after SavedVars.Init
    for name, value in pairs(settings or {}) do WC.settings[name] = value end
    return WC
end

return Game
