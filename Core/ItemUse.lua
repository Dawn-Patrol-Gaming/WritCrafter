local WC = WritCrafter

-- Using items, one at a time. The game handles one item use at a time, and ignores one made while
-- you talk to someone or use a station, bank or merchant. WritCrafter uses items for opening writ
-- reward boxes (Rewards) and for accepting sealed writs (Rolis, the accept guard), so all of them
-- go through this queue instead of watching for each other:
--   ItemUse.Request(name, Start, timeoutMs): Start(Use) is called once nothing else is being used
--     and no interaction is open. It returns false when there's nothing to do after all, or calls
--     Use(bagId, slotIndex) and returns true; ItemUse.Done(name) then frees the queue once the use
--     is over (the box opened, the quest came or didn't). timeoutMs frees it in any case.
--   ItemUse.WasInterrupted(): whether an interaction began during the current use. The game drops
--     a use then, so it's worth trying again rather than taken as the game refusing the item.
-- A request already waiting under the same name isn't added twice.
local ItemUse = {}
WC.ItemUse = ItemUse

local DEFAULT_TIMEOUT_MS = 6000
local SETTLE_MS          = 300   -- after an interaction ends, before the next use

local queue = {}      -- { name, Start, timeoutMs }, oldest first
local current         -- { name, interrupted } while a use is in progress
local automated = false

local TIMEOUT_NAME = WC.name .. "ItemUseTimeout"

local function Free()
    return current == nil and GetInteractionType() == INTERACTION_NONE
end

local function Use(bagId, slotIndex)
    automated = true
    WC.Util.CallProtected("UseItem", bagId, slotIndex)
    automated = false
end

-- Starts the oldest waiting request whose Start finds something to do.
local function Pump()
    while Free() and #queue > 0 do
        local request = table.remove(queue, 1)
        current = { name = request.name, interrupted = false }
        if request.Start(Use) then
            EVENT_MANAGER:RegisterForUpdate(TIMEOUT_NAME, request.timeoutMs or DEFAULT_TIMEOUT_MS, function()
                WC.Log.Debug("Item use: %s took too long; carrying on", request.name)
                ItemUse.Done(request.name)
            end)
            return
        end
        current = nil
    end
end

function ItemUse.Request(name, Start, timeoutMs)
    for _, request in ipairs(queue) do
        if request.name == name then
            return
        end
    end
    queue[#queue + 1] = { name = name, Start = Start, timeoutMs = timeoutMs }
    Pump()
end

function ItemUse.Done(name)
    if current and current.name == name then
        EVENT_MANAGER:UnregisterForUpdate(TIMEOUT_NAME)
        current = nil
        WC.Util.Later("ItemUseNext", SETTLE_MS, Pump)
    end
end

function ItemUse.WasInterrupted()
    return current ~= nil and current.interrupted
end

-- Whether an item use now comes from WritCrafter (the accept guard checks only yours).
function ItemUse.IsAutomated()
    return automated
end

function ItemUse.Init()
    local namespace = WC.name .. "ItemUse"
    for _, event in ipairs({ EVENT_CHATTER_BEGIN, EVENT_CRAFTING_STATION_INTERACT, EVENT_OPEN_BANK, EVENT_OPEN_STORE }) do
        EVENT_MANAGER:RegisterForEvent(namespace .. "Begin" .. event, event, function()
            if current then
                current.interrupted = true
            end
        end)
    end
    for _, event in ipairs({ EVENT_CHATTER_END, EVENT_END_CRAFTING_STATION_INTERACT, EVENT_CLOSE_BANK, EVENT_CLOSE_STORE }) do
        EVENT_MANAGER:RegisterForEvent(namespace .. "End" .. event, event, function()
            WC.Util.Later("ItemUseNext", SETTLE_MS, Pump)
        end)
    end
end
