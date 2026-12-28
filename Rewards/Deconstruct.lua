local WC = WritCrafter
local Rewards = WC.Rewards

local Deconstruct = {}
Rewards.Deconstruct = Deconstruct

local State, Say = Rewards.State, WC.Util.Say

-- Items marked Deconstruct are taken apart at the next crafting station that can (the gear's own
-- craft, enchanting for glyphs), or at a deconstruction assistant, which takes everything. All of
-- them at once, in one batch, the way the game's deconstruction screen sends several selected
-- items (Dolgubon's did them one at a time, which usually stopped after one or two). It runs as a
-- job of the crafting engine, after any writ crafting at that station.

local MAX_PER_BATCH = 50      -- the rest go in the next batch
local NO_ANSWER_MS  = 8000    -- longest a batch takes to come apart; then the engine looks again

-- Which station takes an item apart: enchanting for glyphs, the gear's own craft otherwise.
local function DeconstructCraft(bagId, slotIndex)
    if Rewards.GLYPHS[GetItemType(bagId, slotIndex)] then
        return CRAFTING_TYPE_ENCHANTING
    end
    return GetItemLinkCraftingSkillType(GetItemLink(bagId, slotIndex))
end

-- A deconstruction assistant (or any universal deconstruction station) takes every craft's items.
local function AtUniversalDeconstruction()
    return CRAFTING_INTERACTION_MODE_UNIVERSAL_DECONSTRUCTION ~= nil
        and GetCraftingInteractionMode() == CRAFTING_INTERACTION_MODE_UNIVERSAL_DECONSTRUCTION
end

-- Reward items waiting to be taken apart here: { uid, slotIndex, quantity }. Items gone, locked
-- or set aside for a writ since are forgotten.
local function DeconstructItems(skill)
    local todo = State().rewardTodo
    local items, slots = {}, nil
    local universal = AtUniversalDeconstruction()
    for uid, entry in pairs(todo) do
        if entry.action == Rewards.DECONSTRUCT then
            slots = slots or Rewards.BackpackSlots()
            local slotIndex = slots[uid]
            if not slotIndex then
                todo[uid] = nil
            elseif universal or DeconstructCraft(BAG_BACKPACK, slotIndex) == skill then
                local quantity = Rewards.Takeable(slotIndex, entry)
                if quantity > 0 then
                    items[#items + 1] = { uid = uid, slotIndex = slotIndex, quantity = quantity }
                else
                    todo[uid] = nil
                end
            end
        end
    end
    return items
end

local function DeconstructJobs(skill)
    if not next(State().rewardTodo) or #DeconstructItems(skill) == 0 then
        return {}
    end
    return { {
        id       = "rewards:deconstruct",
        source   = "rewards",
        isWritCraft = false,
        noAnswerMs  = NO_ANSWER_MS,
        label    = GetString(WRITCRAFTER_REWARD_DECONSTRUCT_LABEL),
        State    = function() return #DeconstructItems(skill) > 0 and "active" or "done" end,
        Progress = function() return -#DeconstructItems(skill) end,
        Craft    = function()
            local items = DeconstructItems(skill)
            if #items == 0 then
                return false
            end
            PrepareDeconstructMessage()
            local added = 0
            for index, item in ipairs(items) do
                if index > MAX_PER_BATCH then
                    break
                end
                if AddItemToDeconstructMessage(BAG_BACKPACK, item.slotIndex, item.quantity) then
                    added = added + 1
                else
                    State().rewardTodo[item.uid] = nil   -- the game won't take this one apart: forget it
                end
            end
            if added == 0 then
                return false, GetString(WRITCRAFTER_REWARD_DECONSTRUCT_NONE)
            end
            SendDeconstructMessage()
            Say(WRITCRAFTER_REWARD_DECONSTRUCTING, added)
            return true
        end,
    } }
end

function Deconstruct.Init()
    WC.Engine.AddJobSource(DeconstructJobs)
end
