-- Tells Addon Test Log what WritCrafter does while you play. What counts as passed is in tests\rules.lua. Never part of
-- a download. It only watches: it never crafts, moves, accepts or turns in anything, and never asks WritCrafter
-- something that would change what WritCrafter remembers.

local ADDON_NAME = "WritCrafterTests"
local WC = WritCrafter
local log = AddonTestLog:New(WC.name, WC.version)

-- Some of these only exist in newer versions; those are simply written down as missing.
local SETTINGS = { "autoCraft", "autoCraftDaily", "bankWithdrawDaily", "bankWithdrawMaster", "dailyAcquireExcluded", "acceptGuard",
    "craftNotice", "leaveStation", "rolisTurnIn", "rolisClose", "rolisAcceptNext", "rolisStopOnSkill", "dailySkillNotice",
    "charityTurnIn", "writStatus", "rewardOpenBoxes", "rewardStackBank", "stationMarkers", "logLevel" }


local function Now() return GetGameTimeMilliseconds() end

local function On(event, name, Run)
    if not event then
        log:Add("probe error", { what = name, text = "this event doesn't exist" })
        return
    end
    EVENT_MANAGER:RegisterForEvent(ADDON_NAME .. name, event, function(_, ...) log:Try(name, Run, ...) end)
end

local function Plain(text)
    text = tostring(text or ""):gsub("|H%d:item:[^|]*|h%[?([^|%]]*)%]?|h", function(name) return name ~= "" and name or "item" end)
    return (text:gsub("|c%x%x%x%x%x%x", ""):gsub("|r", ""))
end

-- "Craft Normal Rubedite Greatsword: 0 / 1" without the count, to find the same task again later.
local function TaskName(text) return (Plain(text):gsub("%s*:?%s*%d+%s*/%s*%d+%s*$", "")) end

local function TalkingTo() return zo_strformat("<<1>>", GetUnitName("interact") or "") end
local function IsAtRolis() return TalkingTo() == GetString(WRITCRAFTER_ROLIS_NAME) end

-- What was said in chat -----------------------------------------------------------------------------------

local listeners = {} -- lists that collect what's said while something is going on: [list] = true
local recent = {}    -- the last few lines, with their time
-- WritCrafter hears of most things first, so what it said a moment ago belongs to it too.
local function Listen()
    local said = {}
    for _, line in ipairs(recent) do if Now() - line.atMs < 200 then said[#said + 1] = line.text end end
    listeners[said] = true
    return said
end
local function StopListening(said) listeners[said] = nil end

local function OnSay(_, format, ...)
    local text = Plain(select("#", ...) > 0 and string.format(format, ...) or format):sub(1, 300)
    log:Count("chat", text, { text = text })
    recent[#recent + 1] = { text = text, atMs = Now() }
    if #recent > 5 then table.remove(recent, 1) end
    for said in pairs(listeners) do
        if #said < 25 then said[#said + 1] = text end
    end
end

-- Bags ----------------------------------------------------------------------------------------------------

local function Slots(bagId)
    local slotIndex = nil
    return function()
        slotIndex = ZO_GetNextBagSlotIndex(bagId, slotIndex)
        return slotIndex
    end
end

-- How many of WritCrafter's remembered reward items wait for an action ("deposit", "sell" or "deconstruct").
local GLYPHS = { [ITEMTYPE_GLYPH_ARMOR] = true, [ITEMTYPE_GLYPH_WEAPON] = true, [ITEMTYPE_GLYPH_JEWELRY] = true }
local function CountTodo(action, craft)
    local count = 0
    for _, entry in pairs(WC.character.rewardTodo or {}) do
        if entry.action == action then
            local isHere = true
            if craft and craft ~= 0 then
                local itsCraft = GLYPHS[GetItemLinkItemType(entry.link)] and CRAFTING_TYPE_ENCHANTING
                    or GetItemLinkCraftingSkillType(entry.link)
                isHere = itsCraft == craft
            end
            if isHere then count = count + 1 end
        end
    end
    return count
end

local function CountSealedWrits()
    local count = 0
    for _, bagId in ipairs({ BAG_BACKPACK, BAG_BANK, BAG_SUBSCRIBER_BANK }) do
        for slotIndex in Slots(bagId) do
            if GetItemType(bagId, slotIndex) == ITEMTYPE_MASTER_WRIT then count = count + GetSlotStackSize(bagId, slotIndex) end
        end
    end
    return count
end

-- Quests --------------------------------------------------------------------------------------------------

-- Unfinished tasks of the daily writs of a craft: [task] = quest.
local function DailyTasks(craft, IsWanted)
    local tasks = {}
    for _, condition in ipairs(WC.Daily.Conditions()) do
        if condition.current < condition.max and (not craft or WC.Dialogs.WritCraft(condition.quest) == craft)
            and (not IsWanted or IsWanted(condition)) then
            tasks[TaskName(condition.text)] = condition.quest
        end
    end
    return tasks
end

-- The names of the tasks in one list that are still in another.
local function StillThere(before, after)
    local left = {}
    for task in pairs(before) do if after[task] then left[#left + 1] = task end end
    table.sort(left)
    return left
end

local function CountOf(list)
    local count = 0
    for _ in pairs(list or {}) do count = count + 1 end
    return count
end

-- Accepted master writs of a craft still to be made: [quest] = true.
local function AcceptedToCraft(craft)
    local quests = {}
    for _, entry in ipairs(WC.Master.Accepted()) do
        if entry.condition and entry.writ.craft == craft and entry.condition.current < entry.condition.max then quests[entry.quest] = true end
    end
    return quests
end

-- For Rolis: New Life charity writs are handed in elsewhere.
local function CountReadyQuests()
    local count = 0
    for _, entry in ipairs(WC.Master.Accepted()) do if entry.condition == nil and not entry.writ.charity then count = count + 1 end end
    return count
end

-- Queued writs of a craft that aren't made yet: [uid] = true.
local function QueuedToCraft(craft)
    local uids = {}
    for _, entry in ipairs(WC.Queue.List()) do
        local status = entry.writ.craft == craft and WC.Reservations.GetWritStatus(entry.uid)
        if status and not status.crafted then uids[entry.uid] = true end
    end
    return uids
end

-- Crafts with a finished writ in the backpack that could be accepted now.
local function CountAcceptable()
    local held, crafts = {}, {}
    for _, entry in ipairs(WC.Master.Accepted()) do if not entry.writ.charity then held[entry.writ.craft] = true end end
    for slotIndex in Slots(BAG_BACKPACK) do
        if GetItemType(BAG_BACKPACK, slotIndex) == ITEMTYPE_MASTER_WRIT and not WC.Inventory.IsProtected(BAG_BACKPACK, slotIndex) then
            local writ = WC.Master.Parse(GetItemLink(BAG_BACKPACK, slotIndex))
            local status = writ and WC.Reservations.GetWritStatus(WC.Util.UniqueId(BAG_BACKPACK, slotIndex))
            -- Of a stack of the same writ, one writ's worth is enough.
            if status and status.crafted and status.inBackpack >= status.required / (status.writs or 1) and not writ.charity
                and not held[writ.craft] then
                crafts[writ.craft] = true
            end
        end
    end
    return CountOf(crafts)
end

-- Crafting stations ---------------------------------------------------------------------------------------

local visit = nil

local function OnStationOpened(craft)
    local this = {
        craft = craft, isGrandMaster = GetCraftingInteractionMode() == CRAFTING_INTERACTION_MODE_CONSOLIDATED_STATION,
        said = Listen(), crafts = {}, completed = 0, failed = 0, openedMs = Now(), craftedMs = nil,
        rewards = CountTodo("deconstruct", craft), unknown = {}, -- [reagent] = traits not discovered before crafting
    }
    visit = this
    -- WritCrafter looks for its work after 300 ms. Only then, a moment after it, can it be asked what's there: asked
    -- earlier it would remember that nothing was found.
    log:Later(300, function()
        log:Later(60, function()
            if visit ~= this then return end
            this.accepted, this.queued = AcceptedToCraft(craft), QueuedToCraft(craft)
            this.daily = {}
            if WC.settings.autoCraftDaily and craft ~= 0 then
                this.daily = DailyTasks(craft, function(condition) return WC.Daily.HasCraftWork(craft, condition.quest) end)
            end
            this.isRead = true
        end)
    end)
end

local function GetRank(craft)
    local skillType, lineIndex = GetCraftingSkillLineIndices(craft)
    if not skillType then return nil end
    local _, rank = GetSkillLineInfo(skillType, lineIndex)
    return rank
end

local function OnStationClosed()
    local this = visit
    visit = nil
    if not this then return end
    local closedMs = Now()
    log:Later(900, function()
        StopListening(this.said)
        if not this.isRead then return end -- only passing by
        local craft = this.craft
        local dailyLeft = StillThere(this.daily, craft ~= 0 and DailyTasks(craft) or {})
        local masterLeft = #StillThere(this.accepted, AcceptedToCraft(craft)) + #StillThere(this.queued, QueuedToCraft(craft))
        local master = CountOf(this.accepted) + CountOf(this.queued)
        local rewardsLeft = CountTodo("deconstruct", craft)
        if CountOf(this.daily) + master + this.rewards + #this.crafts == 0 then
            log:Count("idle station", craft, { craft = craft })
            return
        end
        local tasks = {}
        for task in pairs(this.daily) do tasks[#tasks + 1] = task end
        table.sort(tasks)
        local discoverBefore, discoverAfter = 0, 0
        for itemId, unknown in pairs(this.unknown) do
            discoverBefore, discoverAfter = discoverBefore + unknown, discoverAfter + WC.Data.Alchemy.UndiscoveredTraits(itemId)
        end
        log:Add("station", {
            discoverBefore = discoverBefore, discoverAfter = discoverAfter,
            craft = craft, isGrandMaster = this.isGrandMaster, rank = craft ~= 0 and GetRank(craft) or nil, isPlus = IsESOPlusSubscriber(),
            tasks = tasks, dailyLeft = dailyLeft, master = master, masterLeft = masterLeft, rewards = this.rewards, rewardsLeft = rewardsLeft,
            crafts = this.crafts, completed = this.completed, failed = this.failed, said = this.said, ms = closedMs - this.openedMs,
            msAfterLast = this.craftedMs and closedMs - this.craftedMs or nil, leaves = WC.settings.leaveStation == true,
            isRunning = WC.Engine.IsRunning(), freeSlots = GetNumBagFreeSlots(BAG_BACKPACK),
        })
    end)
end

-- What WritCrafter is about to make, and where its materials are.
local function OnCrafting(count, resultLink, materials, needed)
    if not visit then return end
    local onlyInBank, unknownReagents, reagents = 0, 0, {}
    for _, material in ipairs(materials or {}) do
        if material.itemId then
            local backpack, bank, craftBag = GetItemLinkStacks(WC.Inventory.GetLink(material.itemId))
            if backpack + craftBag < (material.count or 1) and bank > 0 then onlyInBank = onlyInBank + 1 end
            if WC.Data.Alchemy.UndiscoveredTraits(material.itemId) > 0 then unknownReagents = unknownReagents + 1 end
            if WC.Data.Alchemy.REAGENTS[material.itemId] then reagents[#reagents + 1] = material.itemId end
        end
    end
    -- A craft only discovers traits that show in its result. Those are the effects the reagents make (WritCrafter's reagent
    -- table) that the game's prediction leaves out, since it only predicts discovered traits. Only such crafts count for AX2.
    if #reagents >= 2 then
        local predicted = {}
        local link = resultLink ~= "" and resultLink or nil
        for _, effect in ipairs(link and WC.Reservations.PotionEffects(link) or {}) do predicted[effect] = true end
        local discovers = false
        for effect in pairs(WC.Data.Alchemy.Combine(unpack(reagents))) do
            if not predicted[effect] then discovers = true end
        end
        if discovers then
            for _, itemId in ipairs(reagents) do
                visit.unknown[itemId] = visit.unknown[itemId] or WC.Data.Alchemy.UndiscoveredTraits(itemId)
            end
        end
    end
    if #visit.crafts < 30 then
        visit.crafts[#visit.crafts + 1] = {
            item = resultLink and Plain(zo_strformat("<<t:1>>", GetItemLinkName(resultLink))) or "", count = count, needed = needed,
            onlyInBank = onlyInBank, unknownReagents = unknownReagents,
        }
    end
end

local function WatchStations()
    On(EVENT_CRAFTING_STATION_INTERACT, "StationOpened", OnStationOpened)
    On(EVENT_END_CRAFTING_STATION_INTERACT, "StationClosed", OnStationClosed)
    On(EVENT_CRAFT_COMPLETED, "Crafted", function()
        if visit then visit.completed, visit.craftedMs = visit.completed + 1, Now() end
    end)
    On(EVENT_CRAFT_FAILED, "CraftFailed", function() if visit then visit.failed = visit.failed + 1 end end)
    log:Watch(WC.Engine, "SayCrafting", { Before = OnCrafting })
    for name, event in pairs({ recipe = EVENT_RECIPE_LEARNED, recipes = EVENT_MULTIPLE_RECIPES_LEARNED, style = EVENT_STYLE_LEARNED }) do
        On(event, "Learned" .. name, function() log:Add("learned", { what = name }) end)
    end
end

-- What turning in pays, and whether WritCrafter counts it --------------------------------------------------

local counts = { gold = 0, vouchers = 0 } -- what WritCrafter wants to bank, as it was a moment ago
local batch = nil                         -- quests turned in shortly after each other, until all is paid

local function ReadCounts()
    return WC.character.rewardGold or 0, WC.character.rewardVouchers or 0
end

local function FinishBatch(this)
    if batch ~= this then return end
    if Now() - this.lastMs < 3400 then
        log:Later(800, function() FinishBatch(this) end)
        return
    end
    batch = nil
    local gold, vouchers = ReadCounts()
    if not this.isSpoiled and this.crafting + this.other > 0 then
        log:Add("paid", {
            crafting = this.crafting, other = this.other, gold = this.gold, vouchers = this.vouchers,
            countedGold = gold - counts.gold, countedVouchers = vouchers - counts.vouchers,
            goldAction = WC.Rewards.ActionFor("gold"), voucherAction = WC.Rewards.ActionFor("vouchers"),
        })
    end
    counts.gold, counts.vouchers = gold, vouchers
end

local function GetBatch()
    if not batch then
        batch = { crafting = 0, other = 0, gold = 0, vouchers = 0 }
        local this = batch
        log:Later(3500, function() FinishBatch(this) end)
    end
    batch.lastMs = Now()
    return batch
end

local function WatchPay()
    -- The count from before a turn-in is needed, and WritCrafter may hear of it first.
    EVENT_MANAGER:RegisterForUpdate(ADDON_NAME .. "Counts", 1000, function()
        if not batch then counts.gold, counts.vouchers = ReadCounts() end
    end)
    On(EVENT_MONEY_UPDATE, "Money", function(new, old, reason)
        if reason == CURRENCY_CHANGE_REASON_QUESTREWARD and new > old then
            local this = GetBatch()
            this.gold = this.gold + new - old
        end
    end)
    On(EVENT_CURRENCY_UPDATE, "Currency", function(currency, location, new, old, reason)
        if currency == CURT_WRIT_VOUCHERS and location == CURRENCY_LOCATION_CHARACTER and reason == CURRENCY_CHANGE_REASON_QUESTREWARD
            and new > old then
            local this = GetBatch()
            this.vouchers = this.vouchers + new - old
        end
    end)
end

-- Bank, storage and merchant -------------------------------------------------------------------------------

-- Tasks to get a reagent that the backpack and craft bag can't fill but the bank can.
local function CountToFetch()
    local count = 0
    for _, condition in ipairs(WC.Daily.Conditions()) do
        local itemId = condition.current < condition.max and WC.Daily.AcquireItem(condition)
        if itemId and not WC.Policy.BlocksAcquire(itemId) then
            local _, bank = GetItemLinkStacks(WC.Inventory.GetLink(itemId))
            if bank > 0 then count = count + 1 end
        end
    end
    return count
end

local function CountWritItemsInBank()
    local count = 0
    for _, list in ipairs({ WC.Reservations.BankItemsForBackpackWrits(), WC.Reservations.BankItemsForAcceptedWrits() }) do
        for _, item in ipairs(list) do
            if item.bagId == BAG_BANK or item.bagId == BAG_SUBSCRIBER_BANK then count = count + 1 end
        end
    end
    return count
end

local bankVisit = nil

local function OnBankOpened(bankBag)
    if batch then batch.isSpoiled = true end -- counted and banked can't be told apart now
    local this = {
        isHouse = bankBag ~= BAG_BANK, openedMs = Now(), said = Listen(), goldCounted = counts.gold, vouchersCounted = counts.vouchers,
        goldWanted = math.min(counts.gold, GetCurrencyAmount(CURT_MONEY, CURRENCY_LOCATION_CHARACTER)),
        vouchersWanted = math.min(counts.vouchers, GetCurrencyAmount(CURT_WRIT_VOUCHERS, CURRENCY_LOCATION_CHARACTER)),
        gold = 0, vouchers = 0, deposits = CountTodo("deposit"), writItems = CountWritItemsInBank(), fetch = CountToFetch(),
        takes = WC.settings.bankWithdrawMaster == true, isPlus = IsESOPlusSubscriber(), isSure = batch == nil,
    }
    bankVisit = this
end

local function OnBankClosed()
    local this = bankVisit
    bankVisit = nil
    if not this then return end
    this.ms = Now() - this.openedMs
    log:Later(600, function()
        StopListening(this.said)
        this.openedMs = nil
        this.depositsLeft, this.writItemsLeft, this.fetchLeft = CountTodo("deposit"), CountWritItemsInBank(), CountToFetch()
        this.goldLeft, this.vouchersLeft = ReadCounts()
        this.freeSlots, this.freeBankSlots = GetNumBagFreeSlots(BAG_BACKPACK), GetNumBagFreeSlots(BAG_BANK)
        log:Add(this.isHouse and "storage chest" or "bank", this)
    end)
end

local storeVisit = nil

local function WatchBank()
    On(EVENT_OPEN_BANK, "BankOpened", OnBankOpened)
    On(EVENT_CLOSE_BANK, "BankClosed", OnBankClosed)
    -- What WritCrafter banks goes in right away; what you put in by hand comes later.
    local function IsByItself() return bankVisit and Now() - bankVisit.openedMs < 1500 end
    On(EVENT_MONEY_UPDATE, "Banked", function(new, old, reason)
        if IsByItself() and new < old and reason == CURRENCY_CHANGE_REASON_BANK_DEPOSIT then bankVisit.gold = bankVisit.gold + old - new end
    end)
    On(EVENT_CURRENCY_UPDATE, "BankedVouchers", function(currency, location, new, old)
        if IsByItself() and currency == CURT_WRIT_VOUCHERS and location == CURRENCY_LOCATION_CHARACTER and new < old then
            bankVisit.vouchers = bankVisit.vouchers + old - new
        end
    end)
    On(EVENT_OPEN_STORE, "StoreOpened", function() storeVisit = { openedMs = Now(), sales = CountTodo("sell") } end)
    On(EVENT_CLOSE_STORE, "StoreClosed", function()
        local this = storeVisit
        storeVisit = nil
        if not this or this.sales == 0 then return end
        local ms = Now() - this.openedMs
        log:Later(600, function() log:Add("merchant", { sales = this.sales, salesLeft = CountTodo("sell"), ms = ms }) end)
    end)
end

-- Reward boxes ---------------------------------------------------------------------------------------------

local lastTurnIn = { atMs = -100000, quest = nil, boxes = {} } -- the last crafting quest

local function FollowBox(uid, box, since)
    local isThere = false
    for slotIndex in Slots(BAG_BACKPACK) do
        if WC.Util.UniqueId(BAG_BACKPACK, slotIndex) == uid then isThere = true break end
    end
    if GetInteractionType() ~= INTERACTION_NONE then box.wasBusy = true end
    box.isOpened, box.ms = not isThere, Now() - since
    if isThere and box.ms < 90000 then
        log:Later(3000, function() FollowBox(uid, box, since) end)
        return
    end
    box.freeSlots, box.opens = GetNumBagFreeSlots(BAG_BACKPACK), WC.settings.rewardOpenBoxes == true
    log:Add("reward box", box)
end

local function OnNewItem(bagId, slotIndex, isNew, stackChange)
    if bagId ~= BAG_BACKPACK then return end
    local itemType, special = GetItemType(bagId, slotIndex)
    if isNew and itemType == ITEMTYPE_CONTAINER and special ~= SPECIALIZED_ITEMTYPE_CONTAINER_STYLE_PAGE
        and Now() - lastTurnIn.atMs < 8000 then
        local kind = WC.Rewards.KindOf(GetItemLink(bagId, slotIndex))
        if kind ~= "containers" then return end
        local boxes = lastTurnIn.boxes
        local box = { name = zo_strformat("<<t:1>>", GetItemName(bagId, slotIndex)), itemId = GetItemId(bagId, slotIndex),
            quest = lastTurnIn.quest, number = #boxes + 1 }
        boxes[#boxes + 1] = box
        local uid, since = WC.Util.UniqueId(bagId, slotIndex), Now()
        log:Later(3000, function() FollowBox(uid, box, since) end)
    elseif itemType == ITEMTYPE_MASTER_WRIT and (stackChange or 0) < 0 then
        log:Add("writ from a stack", { left = GetSlotStackSize(bagId, slotIndex) })
    end
end

-- Badges ---------------------------------------------------------------------------------------------------

-- One of the two only looks at the control itself, the other at what it's in as well.
local function IsVisible(control) return not control:IsHidden() and not control:IsControlHidden() end

-- Compares the badges on the rows on screen with what WritCrafter says they should be.
local function CheckBadges(menu, wantedUid)
    local list = ZO_PlayerInventoryList
    if not list or not IsVisible(list) or not list.activeControls then return nil end
    local rows, badges, wrong, wanted = 0, 0, {}, nil
    for _, row in ipairs(list.activeControls) do
        local data = row.dataEntry and row.dataEntry.data
        if data and data.bagId and data.slotIndex and IsVisible(row) then
            local isWanted = WC.InventoryIcons.BadgeFor(data.bagId, data.slotIndex) ~= nil
            local isShown = row.wcBadge ~= nil and IsVisible(row.wcBadge)
            rows = rows + 1
            if isWanted then badges = badges + 1 end
            if isWanted ~= isShown and #wrong < 5 then wrong[#wrong + 1] = zo_strformat("<<t:1>>", GetItemName(data.bagId, data.slotIndex)) end
            if wantedUid and WC.Util.UniqueId(data.bagId, data.slotIndex) == wantedUid then wanted = { wanted = isWanted, shown = isShown } end
        end
    end
    if badges > 0 or #wrong > 0 then
        log:Count("badges", menu .. " " .. table.concat(wrong, ", "), { menu = menu, rows = rows, badges = badges, wrong = wrong })
    end
    return wanted
end

local function WatchBadges()
    SCENE_MANAGER:RegisterCallback("SceneStateChanged", function(scene, _, newState)
        if newState ~= SCENE_SHOWN then return end
        local name = scene:GetName()
        log:Later(900, function()
            local current = SCENE_MANAGER:GetCurrentScene()
            if current and current:GetName() == name then CheckBadges(name) end
        end)
    end)
    On(EVENT_INVENTORY_SINGLE_SLOT_UPDATE, "Slot", function(bagId, slotIndex, isNew, _, _, stackChange)
        OnNewItem(bagId, slotIndex, isNew, stackChange)
        if isNew and bagId == BAG_BACKPACK and GetItemType(bagId, slotIndex) == ITEMTYPE_MASTER_WRIT and CountSealedWrits() == 1 then
            local uid = WC.Util.UniqueId(bagId, slotIndex)
            log:Later(1200, function()
                local row = CheckBadges("first writ", uid)
                log:Add("first writ", { isOnScreen = row ~= nil, wanted = row and row.wanted, shown = row and row.shown })
            end)
        end
    end)
    EVENT_MANAGER:AddFilterForEvent(ADDON_NAME .. "Slot", EVENT_INVENTORY_SINGLE_SLOT_UPDATE,
        REGISTER_FILTER_BAG_ID, BAG_BACKPACK, REGISTER_FILTER_INVENTORY_UPDATE_REASON, INVENTORY_UPDATE_REASON_DEFAULT)
end

-- Conversations: writ boards, delivery crates, Rolis ---------------------------------------------------------

-- A crafting quest's master writ details as the game gives them now, from any of its tasks, shown or
-- finished: "craft/item/template/set/trait/quality/style", or nil when no task has any.
local function DetailsOf(journalIndex)
    for step = 1, GetJournalQuestNumSteps(journalIndex) do
        for condition = 1, GetJournalQuestNumConditions(journalIndex, step) do
            local itemId, _, craft, quality, templateId, setId, trait, style = GetQuestConditionMasterWritInfo(journalIndex, step, condition)
            if (itemId or 0) ~= 0 or (craft or 0) ~= 0 then
                return table.concat({ tostring(craft), tostring(itemId), tostring(templateId), tostring(setId), tostring(trait),
                    tostring(quality), tostring(style) }, "/")
            end
        end
    end
end

-- Whether a quest still shows a task to craft: one with master writ details that isn't full yet.
local function IsStillToCraft(journalIndex)
    for step = 1, GetJournalQuestNumSteps(journalIndex) do
        for condition = 1, GetJournalQuestNumConditions(journalIndex, step) do
            local _, current, max, _, _, _, isVisible = GetJournalQuestConditionInfo(journalIndex, step, condition)
            if isVisible and (max or 0) > 0 and (current or 0) < max then
                local itemId, _, craft = GetQuestConditionMasterWritInfo(journalIndex, step, condition)
                if (itemId or 0) ~= 0 or (craft or 0) ~= 0 then return true end
            end
        end
    end
    return false
end

-- Every crafting quest that isn't a daily writ, read from the journal itself (not from WritCrafter):
-- whether its task is crafted, and its details now.
local function MasterQuestDetails()
    local list = {}
    for journalIndex = 1, MAX_JOURNAL_QUESTS do
        if IsValidQuestIndex(journalIndex) and GetJournalQuestType(journalIndex) == QUEST_TYPE_CRAFTING then
            local quest = GetJournalQuestName(journalIndex)
            if not WC.Dialogs.WritCraft(quest) then
                list[#list + 1] = { quest = quest, isCrafted = not IsStillToCraft(journalIndex), details = DetailsOf(journalIndex) or false }
            end
        end
    end
    return list
end

-- Skills on both bars that already are at rank 4.
local function CountFullSkills()
    local count = 0
    for _, bar in ipairs({ HOTBAR_CATEGORY_PRIMARY, HOTBAR_CATEGORY_BACKUP }) do
        for slot = 3, 8 do
            local abilityId = GetSlotBoundId(slot, bar)
            if abilityId and abilityId > 0 then
                local hasProgress, index = GetAbilityProgressionXPInfoFromAbilityId(abilityId)
                if hasProgress and index then
                    local _, _, rank = GetAbilityProgressionInfo(index)
                    if (rank or 0) >= 4 then count = count + 1 end
                end
            end
        end
    end
    return count
end

local talk = nil     -- the conversation going on
local round = nil    -- the last talk with Rolis, until the next writs are accepted

local function FinishRound(this)
    if round ~= this then return end
    round = nil
    StopListening(this.said)
    log:Add("rolis", this)
end

local function OnTalk()
    local optionCount = GetChatterOptionCount() or 0
    -- Until it ends, every page is the same talk. A Rolis talk's end was never seen in the game, so a page
    -- seemed to start a new talk; pages naming someone else are counted (otherPages) to show what it was.
    if talk then
        if TalkingTo() ~= talk.with and round and talk.isRolis then
            round.otherPages = (round.otherPages or 0) + 1
            round.otherName = TalkingTo()
        end
        return
    end
    -- WritCrafter may end the conversation while this page is still being announced: no talk then.
    if GetInteractionType() == INTERACTION_NONE then return end
    talk = { with = TalkingTo(), isRolis = IsAtRolis(), added = 0, done = 0, offered = 0 }
    local turnIns = 0 -- the writs the game says are ready: Rolis offers one "I've finished the ... job" for each
    for i = 1, optionCount do
        local text, optionType = GetChatterOption(i)
        if optionType == CHATTER_START_NEW_QUEST_BESTOWAL then
            local craft = WC.Dialogs.WritCraft(text)
            if craft and WC.settings.dailyAccept[craft] then talk.offered = talk.offered + 1 end
        end
        if optionType == CHATTER_START_ADVANCE_COMPLETABLE_QUEST_CONDITIONS or optionType == CHATTER_START_COMPLETE_QUEST then
            turnIns = turnIns + 1
        end
    end
    if not talk.isRolis then return end
    if round then
        round.isCut = true
        FinishRound(round)
    end
    -- ready: as the game says; readyKnown: as WritCrafter knows them. They differed when WritCrafter took
    -- master writs for charity writs, and the recorder, asking WritCrafter, saw nothing ready.
    round = { ready = turnIns, readyKnown = CountReadyQuests(), details = MasterQuestDetails(), startedMs = Now(), done = 0, said = Listen(), rank4 = 0, accepted = 0, stops = WC.settings.rolisStopOnSkill == true,
        turnsIn = WC.settings.rolisTurnIn == true, acceptsNext = WC.settings.rolisAcceptNext == true }
    log:Try("skills", function() round.fullSkills = CountFullSkills() end)
end

local function OnTalkEnded()
    local this = talk
    talk = nil
    if not this then return end
    if this.isRolis then
        if not round then return end
        local current = round
        current.isOver, current.overMs = true, Now()
        log:Later(300, function() current.acceptable = CountAcceptable() end)
        -- Accepting can wait for reward boxes and refusals.
        log:Later(25000, function() FinishRound(current) end)
    elseif this.offered > 0 then
        log:Later(700, function()
            log:Add("board", { with = this.with, offered = this.offered, accepted = this.added, isJournalFull = GetNumJournalQuests() >= MAX_JOURNAL_QUESTS })
        end)
    end
end

local dialog = nil -- the game asks whether to finish a daily writ

local function OnFinishDialog(journalIndex)
    if GetJournalQuestType(journalIndex) ~= QUEST_TYPE_CRAFTING then return end
    local quest = GetJournalQuestName(journalIndex)
    local craft = WC.Dialogs.WritCraft(quest)
    if not craft or IsAtRolis() then return end
    local this = { quest = quest, craft = craft, isOn = WC.settings.dailyTurnIn[craft] == true, freeSlots = GetNumBagFreeSlots(BAG_BACKPACK),
        said = Listen(), isDone = false }
    dialog = this
    log:Later(2500, function()
        StopListening(this.said)
        if dialog == this then dialog = nil end
        log:Add("turn-in", this)
    end)
end

local odd = {} -- crafting quests that are neither daily nor master writs

local function OnQuestDone(quest, _, _, _, _, questType)
    local isCrafting = questType == QUEST_TYPE_CRAFTING
    local this = GetBatch()
    if isCrafting then this.crafting = this.crafting + 1 else this.other = this.other + 1 end
    if not isCrafting then return end
    local craft = not IsAtRolis() and WC.Dialogs.WritCraft(quest) or nil
    lastTurnIn = { atMs = Now(), quest = quest, isDaily = craft ~= nil, boxes = {} }
    if dialog and dialog.quest == quest then dialog.isDone = true end
    if talk then talk.done = talk.done + 1 end
    if round and (not round.isOver or Now() - round.overMs < 1500) then round.done = round.done + 1 end
    if odd[quest] then
        log:Add("other crafting quest done", { quest = quest })
        odd[quest] = nil
    end
end

local function OnQuestAdded(journalIndex, quest)
    if GetJournalQuestType(journalIndex) ~= QUEST_TYPE_CRAFTING then return end
    local details = DetailsOf(journalIndex) or false
    local acceptedMs = Now()
    if talk then talk.added = talk.added + 1 end
    if round and round.isOver then round.accepted = round.accepted + 1 end
    log:Later(1000, function()
        if WC.Dialogs.WritCraft(quest) then return end
        for _, entry in ipairs(WC.Master.Accepted()) do
            if entry.quest:sub(1, #quest) == quest then
                log:Add("master writ accepted", { quest = quest, details = details, ms = acceptedMs })
                return
            end
        end
        odd[quest] = true
        log:Add("other crafting quest", { quest = quest })
    end)
end

-- A skill got better: what WritCrafter showed about it.
local function OnRankUp(progressionIndex, rank, maxRank, morph)
    local during = talk and talk.isRolis and "rolis" or Now() - lastTurnIn.atMs < 10000 and lastTurnIn.isDaily and "daily"
        or round and "rolis" or "other"
    if (rank or 0) >= 4 and round then round.rank4 = round.rank4 + 1 end
    if (rank or 0) < 4 and during == "other" then return end
    local data = { rank = rank, maxRank = maxRank, morph = morph, during = during, notices = WC.settings.craftNotice == true,
        stops = WC.settings.rolisStopOnSkill, tells = WC.settings.dailySkillNotice, said = Listen() }
    local looks = 0
    local function Look()
        looks = looks + 1
        local banner = _G[WC.name .. "Banner"]
        if banner and not banner:IsHidden() and banner.title then data.banner = Plain(banner.title:GetText()) end
        if looks < 10 and not data.banner then
            log:Later(500, Look)
        else
            log:Later(500, function()
                StopListening(data.said)
                log:Add("rank up", data)
            end)
        end
    end
    log:Later(300, Look)
end

local function WatchTalks()
    On(EVENT_CHATTER_BEGIN, "Talk", OnTalk)
    On(EVENT_CHATTER_END, "TalkEnded", OnTalkEnded)
    On(EVENT_PLAYER_DEACTIVATED, "RoundAtUnload", function()
        talk = nil
        if round then FinishRound(round) end
    end)
    On(EVENT_QUEST_COMPLETE_DIALOG, "FinishDialog", OnFinishDialog)
    On(EVENT_QUEST_COMPLETE, "QuestDone", OnQuestDone)
    On(EVENT_QUEST_ADDED, "QuestAdded", OnQuestAdded)
    On(EVENT_ABILITY_PROGRESSION_RANK_UPDATE, "RankUp", OnRankUp)
end

-- Windows --------------------------------------------------------------------------------------------------

-- Controls that stick out of the window, and labels whose text doesn't fit. Lists are left out: those scroll, and long
-- names in them are cut off on purpose.
local function FindMisplaced(window)
    local outside, cutOff = {}, {}
    local left, top, right, bottom = window:GetLeft() - 2, window:GetTop() - 2, window:GetRight() + 2, window:GetBottom() + 2
    local windowName = window:GetName()
    local function Look(control)
        for i = 1, control:GetNumChildren() do
            local child = control:GetChild(i)
            if child and not child:IsHidden() then
                local name = (child:GetName() or ""):sub(#windowName + 1)
                if name ~= "BG" and name ~= "List" then
                    if child:GetWidth() > 0 and child:GetHeight() > 0 and #outside < 8 and (child:GetLeft() < left or child:GetTop() < top
                        or child:GetRight() > right or child:GetBottom() > bottom) then
                        outside[#outside + 1] = name
                    end
                    if child:GetType() == CT_LABEL and child:WasTruncated() and #cutOff < 8 then cutOff[#cutOff + 1] = name end
                    Look(child)
                end
            end
        end
    end
    Look(window)
    return outside, cutOff
end

local function WatchWindow(module, windowName)
    log:Watch(module, "Open", { After = function()
        log:Later(700, function()
            local window = _G[windowName]
            if window:IsHidden() then return end
            local outside, cutOff = FindMisplaced(window)
            log:Count("layout", table.concat({ windowName, #outside, #cutOff }, " "), { window = windowName, outside = outside, cutOff = cutOff })
        end)
    end })
end

-- Start ----------------------------------------------------------------------------------------------------

-- Names WritCrafter relies on that the game's documentation doesn't list (tests\constants.lua, inGame): written
-- down when one is missing in the game (rule ST1).
local UNDOCUMENTED = {
    "ITEMSTYLE_RACIAL_ARGONIAN", "ITEMSTYLE_RACIAL_BRETON", "ITEMSTYLE_RACIAL_DARK_ELF", "ITEMSTYLE_RACIAL_HIGH_ELF",
    "ITEMSTYLE_RACIAL_IMPERIAL", "ITEMSTYLE_RACIAL_KHAJIIT", "ITEMSTYLE_RACIAL_NORD", "ITEMSTYLE_RACIAL_ORC",
    "ITEMSTYLE_RACIAL_REDGUARD", "ITEMSTYLE_RACIAL_WOOD_ELF", "SCENE_SHOWN", "SI_DIALOG_CANCEL", "UNIT_TYPE_INTERACTFIXTURE",
    "UNIT_TYPE_INTERACTOBJ",
}

local function MissingConstants()
    local missing = {}
    for _, name in ipairs(UNDOCUMENTED) do
        if _G[name] == nil then missing[#missing + 1] = name end
    end
    return missing
end

local function OnStarted()
    local checked, _, mismatches = WC.Inventory.SelfTest()
    local craftBag = 0
    for _ in Slots(BAG_VIRTUAL) do craftBag = craftBag + 1 end
    log:Add("started", {
        character = GetUnitName("player"), isPlus = IsESOPlusSubscriber(), craftBag = craftBag, stockChecked = checked, stockWrong = #mismatches,
        missingConstants = MissingConstants(),

        sealedWrits = CountSealedWrits(), ranks = { GetRank(1), GetRank(2), GetRank(3), GetRank(4), GetRank(5), GetRank(6), GetRank(7) },
    })
end

EVENT_MANAGER:RegisterForEvent(ADDON_NAME, EVENT_ADD_ON_LOADED, function(_, addOnName)
    if addOnName ~= ADDON_NAME then return end
    EVENT_MANAGER:UnregisterForEvent(ADDON_NAME, EVENT_ADD_ON_LOADED)
    EVENT_MANAGER:RegisterForEvent(ADDON_NAME, EVENT_PLAYER_ACTIVATED, function()
        EVENT_MANAGER:UnregisterForEvent(ADDON_NAME, EVENT_PLAYER_ACTIVATED)
        log:Later(5000, OnStarted)
    end)
    log:WatchSettings(WC.settings, SETTINGS)
    log:Watch(WC.Log, "Say", { After = OnSay })
    for name, Start in pairs({ stations = WatchStations, pay = WatchPay, bank = WatchBank, badges = WatchBadges, talks = WatchTalks }) do
        log:Try(name, Start)
    end
    WatchWindow(WC.QueueWindow, "WritCrafterQueueWindow")
    WatchWindow(WC.ExclusionsWindow, "WritCrafterExclusionsWindow")
    log:WatchFrames(200, function() return visit ~= nil or not WritCrafterQueueWindow:IsHidden() end)
end)
