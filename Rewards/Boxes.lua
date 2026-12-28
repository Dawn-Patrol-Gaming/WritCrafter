local WC = WritCrafter
local Rewards = WC.Rewards

-- Reward boxes. A container that lands in your backpack within a few seconds of completing a
-- crafting quest is a writ reward box (no box names or descriptions, so it works in any language).
-- It's opened when that's on, you're out of combat and there's backpack room; otherwise it's
-- remembered and opened as soon as it can be (also after a relog). Boxes are opened one at a time
-- through WC.ItemUse. What each box gives is sorted into a reward kind and that kind's action is
-- applied (Rewards.Apply); chat lists what each box gave.
local Boxes = {}
Rewards.Boxes = Boxes

local State, Say, Uid = Rewards.State, WC.Util.Say, WC.Util.UniqueId

local BOX_WINDOW_MS   = 8000    -- a container this soon after a crafting quest completes is its reward
local LOOT_WINDOW_MS  = 2500    -- items arriving this long after a box is opened came from it
local MIN_FREE_SLOTS  = 4       -- room needed before a box is opened
local OPEN_GAP_MS     = 1200    -- between boxes
local RETRY_MS        = 3000    -- after the game didn't open a box
local MAX_ATTEMPTS    = 3       -- tries per box before it's left for you

local opening          -- { uid, until, gave = { lines } } while a box is being opened
local completedAt = 0  -- when a crafting quest last completed

local ACTION_STRING = {
    [Rewards.DEPOSIT] = WRITCRAFTER_REWARD_DID_DEPOSIT,
    [Rewards.JUNK]    = WRITCRAFTER_REWARD_DID_JUNK,
    [Rewards.SELL]    = WRITCRAFTER_REWARD_DID_SELL,
    [Rewards.OPEN]    = WRITCRAFTER_REWARD_DID_OPEN,
    [Rewards.KEEP_STACK] = WRITCRAFTER_REWARD_DID_KEEP_STACK,
    [Rewards.DECONSTRUCT] = WRITCRAFTER_REWARD_DID_DECONSTRUCT,
}

-- Progress through a run of boxes, shown in the top-right corner: "Opening writ rewards: 3 of 12".
local runOpened = 0
local attempts = {}   -- [uid] = times the game didn't open it

-- A box is only crossed off once it's really been opened (it's gone, or its stack is smaller). One
-- the game didn't open is tried again a little later, a few times; not counted as a try when a
-- conversation or a station took the item use (WC.ItemUse.WasInterrupted).
local function FinishOpening()
    if not opening then
        return
    end
    local uid = opening.uid
    local slotIndex = Rewards.FindByUid(uid)
    local left = slotIndex and GetSlotStackSize(BAG_BACKPACK, slotIndex) or 0
    local delay = OPEN_GAP_MS
    if left < opening.stack then
        attempts[uid] = nil
        if left == 0 then
            State().rewardBoxes[uid] = nil   -- a stack stays listed until it's used up
        end
        if WC.settings.rewardSummary and #opening.gave > 0 then
            Say(WRITCRAFTER_REWARD_GAVE, table.concat(opening.gave, ", "))
        end
    else
        runOpened = zo_max(runOpened - 1, 0)
        if not WC.ItemUse.WasInterrupted() then
            attempts[uid] = (attempts[uid] or 0) + 1
            if attempts[uid] >= MAX_ATTEMPTS then
                State().rewardBoxes[uid] = nil   -- left for you to open
                attempts[uid] = nil
            end
        end
        WC.Log.Debug(string.format("Reward box not opened (try %d)", attempts[uid] or MAX_ATTEMPTS))
        delay = RETRY_MS
    end
    opening = nil
    WC.ItemUse.Done("box")
    zo_callLater(Rewards.OpenWaiting, delay)
end

local function Progress(text)
    if WC.settings.craftNotice then
        WC.Notices.Corner(text)
    end
end

-- How many boxes are still waiting (a stack of containers counts each one).
local function WaitingCount(slots)
    local count = 0
    for uid in pairs(State().rewardBoxes) do
        local slotIndex = slots[uid]
        if slotIndex then
            count = count + GetSlotStackSize(BAG_BACKPACK, slotIndex)
        end
    end
    return count
end

-- Opens the next waiting box, once WC.ItemUse has nothing else in progress. Not in combat or
-- without room in the backpack: tried again when that changes (combat ends, a bag changes).
local function StartOpening(Use)
    if opening or not WC.settings.rewardOpenBoxes or IsUnitInCombat("player")
        or GetNumBagFreeSlots(BAG_BACKPACK) < MIN_FREE_SLOTS then
        return false
    end
    local boxes = State().rewardBoxes
    local slots = Rewards.BackpackSlots()
    for uid in pairs(boxes) do
        if not slots[uid] then
            boxes[uid] = nil   -- opened by hand, moved or gone
        end
    end
    local uid = next(boxes)
    if not uid then
        return false
    end
    local slotIndex = slots[uid]
    runOpened = runOpened + 1
    Progress(zo_strformat(WRITCRAFTER_REWARD_PROGRESS, runOpened, runOpened - 1 + WaitingCount(slots)))
    opening = { uid = uid, gave = {}, stack = GetSlotStackSize(BAG_BACKPACK, slotIndex) }
    opening.untilMs = GetFrameTimeMilliseconds() + LOOT_WINDOW_MS
    Use(BAG_BACKPACK, slotIndex)
    zo_callLater(function()
        if opening and opening.uid == uid and GetFrameTimeMilliseconds() >= opening.untilMs then
            FinishOpening()
        end
    end, LOOT_WINDOW_MS + 100)
    return true
end

function Rewards.OpenWaiting()
    if opening or not WC.settings.rewardOpenBoxes then
        return
    end
    if not next(State().rewardBoxes) then
        if runOpened > 0 then
            Progress(zo_strformat(WRITCRAFTER_REWARD_PROGRESS_DONE, runOpened))
            runOpened = 0
        end
        return
    end
    WC.ItemUse.Request("box", StartOpening, LOOT_WINDOW_MS + 2000)
end

-- The game's loot window, when it opens for our box: take everything.
local function OnLootUpdated()
    if opening then
        LootAll()
    end
end

-- Quiet looting: while WritCrafter opens one of its boxes, the loot window isn't drawn at all
-- (otherwise it flashes up for each box). Done the way Dolgubon's does it, by stepping in before
-- the game's loot window updates; any other loot window is left alone. A hook on the game's own
-- window (not an API function), so it's guarded: if that window isn't found, boxes still open,
-- with the window showing briefly.
local lootHooked = false
local function HookLootWindow()
    if lootHooked or not (SYSTEMS and SYSTEMS.GetObject) then
        return
    end
    local lootSystem = SYSTEMS:GetObject("loot")
    if not (lootSystem and lootSystem.UpdateLootWindow) then
        return
    end
    -- Hooked on the class that defines it rather than on the object, so other add-ons' hooks on
    -- that class still run (a hook on the object would hide later class hooks). Game classes are
    -- each other's metatables, so the chain is walked up to the definition; the object itself
    -- only if none is found.
    local target = lootSystem
    if rawget(lootSystem, "UpdateLootWindow") == nil then
        local class, depth = getmetatable(lootSystem), 0
        while type(class) == "table" and rawget(class, "UpdateLootWindow") == nil and depth < 10 do
            class, depth = getmetatable(class), depth + 1
        end
        if type(class) == "table" and rawget(class, "UpdateLootWindow") == nil then
            class = nil
        end
        if type(class) == "table" then
            target = class
        end
    end
    ZO_PreHook(target, "UpdateLootWindow", function()
        if opening then
            LootAll()
            EndLooting()
            return true   -- our box: don't draw the window
        end
        return false
    end)
    lootHooked = true
end

local function OnLootClosed()
    if opening then
        opening.untilMs = GetFrameTimeMilliseconds() + 800   -- last items may still be landing
        local uid = opening.uid
        zo_callLater(function()
            if opening and opening.uid == uid then
                FinishOpening()
            end
        end, 900)
    end
end

local function OnSlotUpdate(_, bagId, slotIndex, isNewItem, _, _, stackCountChange)
    if bagId ~= BAG_BACKPACK and bagId ~= BAG_VIRTUAL then
        return
    end
    local now = GetFrameTimeMilliseconds()
    local fromBox = opening and now <= opening.untilMs
    -- A box arriving shortly after a crafting quest completed (not something a box just gave:
    -- writ and survey containers inside a reward box are its contents).
    if not fromBox and bagId == BAG_BACKPACK and isNewItem and now - completedAt < BOX_WINDOW_MS then
        local itemType, specialized = GetItemType(bagId, slotIndex)
        local kind = Rewards.KindOf(GetItemLink(bagId, slotIndex))
        if itemType == ITEMTYPE_CONTAINER and specialized ~= SPECIALIZED_ITEMTYPE_CONTAINER_STYLE_PAGE
            and kind ~= "writContainers" and kind ~= "surveyContainers" then
            State().rewardBoxes[Uid(bagId, slotIndex)] = true
            zo_callLater(Rewards.OpenWaiting, 500)
            return
        end
    end
    -- Extra crafted items (not from a box).
    if not fromBox and bagId == BAG_BACKPACK and (stackCountChange or 0) > 0
        and Rewards.TakeExtra(slotIndex, stackCountChange) then
        return
    end
    -- Items from the box being opened.
    if fromBox and (stackCountChange or 0) > 0 then
        local link = GetItemLink(bagId, slotIndex)
        local kind = Rewards.KindOf(link)
        local action = kind and Rewards.Apply(bagId, slotIndex, stackCountChange, link, kind) or Rewards.LEAVE
        if WC.settings.logLevel >= WC.Log.LEVEL_DEBUG then
            local itemType, specialized = GetItemLinkItemType(link)
            WC.Log.Debug(string.format("Reward %s: bag %d, kind %s (type %d/%d), setting %s, done %s", link, bagId,
                tostring(kind), itemType, specialized, kind and Rewards.ActionFor(kind) or "-", tostring(action)))
        end
        local text = zo_strformat("<<1>> x <<2>>", stackCountChange, link)
        if ACTION_STRING[action] then
            text = text .. " " .. GetString(ACTION_STRING[action])
        end
        opening.gave[#opening.gave + 1] = text
    end
end

local function OnQuestComplete(_, _, _, _, _, _, questType)
    if questType == QUEST_TYPE_CRAFTING then
        completedAt = GetFrameTimeMilliseconds()
    end
end

function Boxes.Init()
    local namespace = WC.name .. "RewardBoxes"
    EVENT_MANAGER:RegisterForEvent(namespace, EVENT_QUEST_COMPLETE, OnQuestComplete)
    -- Bag changes in the backpack and craft bag only, ordinary changes only (not gear wearing
    -- down). One filter value per registration, so one registration per bag.
    for _, bagId in ipairs({ BAG_BACKPACK, BAG_VIRTUAL }) do
        local slotNamespace = namespace .. "Slot" .. bagId
        EVENT_MANAGER:RegisterForEvent(slotNamespace, EVENT_INVENTORY_SINGLE_SLOT_UPDATE, OnSlotUpdate)
        EVENT_MANAGER:AddFilterForEvent(slotNamespace, EVENT_INVENTORY_SINGLE_SLOT_UPDATE,
            REGISTER_FILTER_BAG_ID, bagId,
            REGISTER_FILTER_INVENTORY_UPDATE_REASON, INVENTORY_UPDATE_REASON_DEFAULT)
    end
    EVENT_MANAGER:RegisterForEvent(namespace, EVENT_LOOT_UPDATED, OnLootUpdated)
    EVENT_MANAGER:RegisterForEvent(namespace, EVENT_LOOT_CLOSED, OnLootClosed)
    -- Boxes left waiting (no room, combat, a relog): try again when things change.
    EVENT_MANAGER:RegisterForEvent(namespace, EVENT_PLAYER_COMBAT_STATE, function(_, inCombat)
        if not inCombat then
            zo_callLater(Rewards.OpenWaiting, 1000)
        end
    end)
    -- Boxes wait out conversations, stations, the bank and merchants.
    for _, event in ipairs({ EVENT_CHATTER_END, EVENT_END_CRAFTING_STATION_INTERACT, EVENT_CLOSE_BANK,
        EVENT_CLOSE_STORE }) do
        EVENT_MANAGER:RegisterForEvent(namespace .. "Free" .. event, event, function()
            zo_callLater(Rewards.OpenWaiting, 1000)
        end)
    end
    EVENT_MANAGER:RegisterForEvent(namespace, EVENT_PLAYER_ACTIVATED, function()
        HookLootWindow()   -- the loot window may only exist once the UI is up
        zo_callLater(Rewards.OpenWaiting, 3000)
    end)
    HookLootWindow()
    -- Room may have been made: try once bag changes settle.
    WC.Inventory.AddListener(function()
        if opening or not next(State().rewardBoxes) then
            return
        end
        WC.Util.Later("RewardsRetry", 1500, Rewards.OpenWaiting)
    end)
end
