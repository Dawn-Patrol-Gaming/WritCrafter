local WC = WritCrafter
local Rewards = WC.Rewards

-- Bank and merchant visits: reward items marked Deposit go into the bank (topping up its stacks
-- first), along with the writ pay counted for it; items marked Sell, and what Keep a Stack counts
-- beyond one stack, are sold. One request at a time (WC.Util.QueueMove, QueueSell).
local Storage = {}
Rewards.Storage = Storage

local State, Say = Rewards.State, WC.Util.Say

-- Empty bank slots (the ESO Plus bank's too, when subscribed), listed once: moves land a moment
-- later, so asking for "the first empty slot" per item gives every item the same slot and only
-- the first move goes through.
-- Also lists stacks with room left, by item link (only identical items stack), so a deposit
-- tops up the bank's own stack before taking a new slot.
local function BankSpace()
    local empties, partial = {}, {}
    local bags = { BAG_BANK }
    if IsESOPlusSubscriber() then
        bags[#bags + 1] = BAG_SUBSCRIBER_BANK
    end
    for _, bagId in ipairs(bags) do
        for slotIndex = 0, GetBagSize(bagId) - 1 do
            if GetItemId(bagId, slotIndex) == 0 then
                empties[#empties + 1] = { bagId, slotIndex }
            else
                local count, maxCount = GetSlotStackSize(bagId, slotIndex)
                if maxCount > 1 and count < maxCount then
                    local link = GetItemLink(bagId, slotIndex)
                    partial[link] = partial[link] or {}
                    table.insert(partial[link], { bagId = bagId, slotIndex = slotIndex, room = maxCount - count })
                end
            end
        end
    end
    return empties, partial
end

-- Stack Bank After Depositing: once this visit's deposits have gone through (and the bank is
-- still open), the game's own Stack All, which also tidies stacks split before.
local function StackBankWhenDone(pending)
    if not WC.settings.rewardStackBank or pending > 0 or not IsBankOpen() then
        return
    end
    StackBag(BAG_BANK)
end

-- For a queued bank move or sale: forget the item once the server has done it. Until then it
-- stays on the list, so one cut short by closing the bank or merchant is tried next visit.
local function ForgetWhenDone(todo, uid)
    return function(ok)
        if ok then
            todo[uid] = nil
        end
    end
end

-- Moves the remembered Deposit items into the bank (only what the boxes gave).
local function OnOpenBank(_, bankBag)
    if bankBag ~= BAG_BANK then
        return
    end
    Rewards.Pay.Deposit()
    local todo = State().rewardTodo
    local slots = Rewards.BackpackSlots()

    -- Plan every move first: onto the bank's stacks of the same item while they have room,
    -- then into empty slots.
    local moves = {}   -- { slotIndex, destBag, destSlot, quantity, uid (on an item's last move) }
    local moved, full = 0, false
    local empties, partial, nextEmpty
    for uid, entry in pairs(todo) do
        if entry.action == Rewards.DEPOSIT and not full then
            local slotIndex = slots[uid]
            local quantity = slotIndex and Rewards.Takeable(slotIndex, entry) or 0
            if not slotIndex then
                todo[uid] = nil
            elseif quantity == 0 then
                todo[uid] = nil   -- locked or set aside since: leave it
            else
                if not empties then
                    empties, partial = BankSpace()
                    nextEmpty = 1
                end
                local itemMoves = {}
                for _, stack in ipairs(partial[GetItemLink(BAG_BACKPACK, slotIndex)] or {}) do
                    if quantity == 0 then
                        break
                    end
                    local take = zo_min(stack.room, quantity)
                    if take > 0 then
                        stack.room = stack.room - take
                        quantity = quantity - take
                        itemMoves[#itemMoves + 1] = { slotIndex, stack.bagId, stack.slotIndex, take }
                    end
                end
                if quantity > 0 then
                    local dest = empties[nextEmpty]
                    if dest then
                        nextEmpty = nextEmpty + 1
                        itemMoves[#itemMoves + 1] = { slotIndex, dest[1], dest[2], quantity }
                    else
                        full = true   -- what fitted onto stacks still goes; the rest waits
                    end
                end
                if #itemMoves > 0 then
                    -- Forgotten only once the whole of it is in: a part left behind (no room)
                    -- is tried again next visit.
                    if not full then
                        itemMoves[#itemMoves][5] = uid
                    end
                    for _, move in ipairs(itemMoves) do
                        moves[#moves + 1] = move
                    end
                    moved = moved + 1
                end
            end
        end
    end
    if full then
        Say(WRITCRAFTER_REWARD_BANK_FULL)
    end
    if moved == 0 then
        return
    end
    Say(WRITCRAFTER_REWARD_DEPOSITED, moved)

    -- Sent one at a time (Util.QueueMove); the bank is stacked once the last has gone through.
    local pending = #moves
    for _, move in ipairs(moves) do
        local forget = move[5] and ForgetWhenDone(todo, move[5])
        WC.Util.QueueMove(BAG_BACKPACK, move[1], move[2], move[3], move[4], function(ok)
            if forget then
                forget(ok)
            end
            pending = pending - 1
            StackBankWhenDone(pending)
        end)
    end
end

-- Sells the remembered Sell items (only what the boxes gave).
local function OnOpenStore()
    local todo = State().rewardTodo
    local sold = 0
    local slots = Rewards.BackpackSlots()
    for uid, entry in pairs(todo) do
        if entry.action == Rewards.SELL then
            local slotIndex = slots[uid]
            local quantity = slotIndex and Rewards.Takeable(slotIndex, entry) or 0
            if quantity > 0 then
                Rewards.Pay.Sell(slotIndex, quantity, ForgetWhenDone(todo, uid))
                sold = sold + 1
            else
                todo[uid] = nil
            end
        end
    end
    if sold > 0 then
        Say(WRITCRAFTER_REWARD_SOLD, sold)
    end
    Rewards.SellBeyondStack()
end

-- Keep a Stack, Sell the Rest: only what writ rewards gave is ever sold (counted per item as the
-- boxes are opened), and only the part of it above one full stack in the backpack, smallest
-- stacks first. What you had before is never sold (counting the whole backpack
-- would also sell what you had before). The counts are cleared after each
-- merchant visit: what's left is part of the stack you keep. Locked, FCO ItemSaver-marked,
-- writ, Crown Store, stolen and junk-marked items are left out.
function Rewards.SellBeyondStack()
    local fromRewards = State().rewardStack
    if not next(fromRewards) then
        return
    end
    local byItem = {}   -- [itemId] = { maxStack, slots = { { slotIndex, count } } }
    for slotIndex in WC.Inventory.Slots(BAG_BACKPACK) do
        local itemId = GetItemId(BAG_BACKPACK, slotIndex)
        local link = fromRewards[itemId] and GetItemLink(BAG_BACKPACK, slotIndex)
        local kind = link and Rewards.KindOf(link)
        local crown = IsItemFromCrownStore and IsItemFromCrownStore(BAG_BACKPACK, slotIndex)
        if kind and Rewards.ActionFor(kind) == Rewards.KEEP_STACK and Rewards.MayTouch(BAG_BACKPACK, slotIndex) and not crown
            and not IsItemStolen(BAG_BACKPACK, slotIndex) and not IsItemJunk(BAG_BACKPACK, slotIndex) then
            local count, maxStack = GetSlotStackSize(BAG_BACKPACK, slotIndex)
            local entry = byItem[itemId] or { maxStack = maxStack, slots = {}, total = 0, link = link }
            byItem[itemId] = entry
            entry.slots[#entry.slots + 1] = { slotIndex = slotIndex, count = count }
            entry.total = entry.total + count
        end
    end
    for itemId, entry in pairs(byItem) do
        local excess = zo_min(entry.total - entry.maxStack, fromRewards[itemId].quantity)
        if excess > 0 then
            table.sort(entry.slots, function(a, b) return a.count < b.count end)
            local soldCount = 0
            for _, slot in ipairs(entry.slots) do
                if excess <= 0 then
                    break
                end
                local quantity = zo_min(slot.count, excess)
                Rewards.Pay.Sell(slot.slotIndex, quantity)
                excess = excess - quantity
                soldCount = soldCount + quantity
            end
            Say(WRITCRAFTER_REWARD_SOLD_EXTRA, soldCount, entry.link, entry.maxStack)
        end
    end
    ZO_ClearTable(fromRewards)
end

function Storage.Init()
    local namespace = WC.name .. "RewardStorage"
    EVENT_MANAGER:RegisterForEvent(namespace, EVENT_OPEN_BANK, OnOpenBank)
    EVENT_MANAGER:RegisterForEvent(namespace, EVENT_OPEN_STORE, OnOpenStore)
end
