local WC = WritCrafter

-- Writ reward handling (PLAN milestone 6, step 1).
--   Boxes: a container that lands in your backpack within a few seconds of completing a crafting
--   quest is a writ reward box (no box names or descriptions, so it works in any language). It's
--   opened right away when that's on, you're out of combat and there's backpack room; otherwise
--   it's remembered and opened as soon as it can be (also after a relog).
--   What's inside: each item is sorted into a reward kind (materials, surveys, master writs, ...)
--   and that kind's action is applied: Leave in bag, Junk (now), Deposit (the next time you open
--   your bank) or Sell (the next time you open a merchant). Chat lists what each box gave.
--   Never touched: locked or FCO ItemSaver-marked items, and items set aside for writs. Only what
--   the box gave is moved or sold; a stack it merged into keeps the rest.
local Rewards = {}
WC.Rewards = Rewards

Rewards.LEAVE, Rewards.DEPOSIT, Rewards.JUNK, Rewards.SELL = "leave", "deposit", "junk", "sell"
Rewards.OPEN = "open"   -- writ and survey containers only: unpack them
Rewards.DECONSTRUCT = "deconstruct"   -- at the next matching station or deconstruction assistant
Rewards.KEEP_STACK = "keepStack"   -- at merchants, sell what rewards gave beyond one full stack

-- Reward kinds, in settings order, with the actions each allows and the default (Leave in bag
-- when none is given).
local L, D, J, S, O = Rewards.LEAVE, Rewards.DEPOSIT, Rewards.JUNK, Rewards.SELL, Rewards.OPEN
local K, X = Rewards.KEEP_STACK, Rewards.DECONSTRUCT
Rewards.KINDS = {
    -- Containers of sealed master writs or survey reports stay closed unless you choose Open.
    { key = "writContainers",  actions = { L, O, D }, default = D },
    { key = "surveyContainers", actions = { L, O, D }, default = D },
    -- Any other container a box gives ("Shipment of Ingots"): opened by default, like Dolgubon's.
    { key = "containers",       actions = { L, O, D }, default = O },
    { key = "materials",   actions = { L, D, J, S }, default = D },
    { key = "improvement", actions = { L, D, J, S }, default = D },
    { key = "surveys",     actions = { L, D, J, S }, default = D },
    { key = "masterWrits", actions = { L, D }, default = D },
    { key = "repairKits",  actions = { L, D, J, S, K }, default = K },
    { key = "ornate",      actions = { L, D, J, S, X }, default = X },
    { key = "intricate",   actions = { L, D, J, S, X }, default = X },
    -- Purple gear with a trait to research ("Exemplary Swift Ring"); worth banking or selling.
    { key = "researchGear", actions = { L, D, J, S }, default = D },
    { key = "soulGems",    actions = { L, D, K }, default = K },
    { key = "glyphs",      actions = { L, D, J, S, X }, default = X },
    -- Recipes by quality: e.g. sell the green ones, bank the blue and purple ones for a guild trader.
    { key = "recipesFine",     actions = { L, D, J, S }, default = S },   -- white and green
    { key = "recipesSuperior", actions = { L, D, J, S }, default = D },   -- blue
    { key = "recipesEpic",     actions = { L, D, J, S }, default = D },   -- purple and gold
    { key = "psijic",      actions = { L, D }, default = D },
    -- Outfit style pages (charity writ boxes, 2026-12-20). Never opened: that uses one up.
    { key = "stylePages",  actions = { L, D }, default = D },
    -- Not from boxes: what a writ craft makes beyond what the writ needs (potions, poisons, food,
    -- drink; skills make several per craft). They share a stack with the writ's items, so no Junk.
    { key = "extras",      actions = { L, D, S }, default = S },
    -- Not an item: the gold the game pays for turning in a writ (daily or master). Deposit banks
    -- that much at the next bank visit, never gold you had before.
    { key = "gold",        actions = { L, D }, default = D },
    -- The gold WritCrafter's own sales of writ rewards bring in (Sell, Keep a Stack, extras).
    -- Junk you sell yourself isn't counted.
    { key = "saleGold",    actions = { L, D }, default = D },
    -- The writ vouchers master writs pay when turned in (not vouchers you had before).
    { key = "vouchers",    actions = { L, D }, default = D },
}

local BOX_WINDOW_MS   = 8000    -- a container this soon after a crafting quest completes is its reward
local LOOT_WINDOW_MS  = 2500    -- items arriving this long after a box is opened came from it
local MIN_FREE_SLOTS  = 4       -- room needed before a box is opened
local OPEN_GAP_MS     = 1200    -- between boxes
local RETRY_MS        = 3000    -- after the game didn't open a box
local MAX_ATTEMPTS    = 3       -- tries per box before it's left for you

local Say = WC.Util.Say

local Uid = WC.Util.UniqueId

-- Saved per character: boxes waiting to be opened, and items waiting for the bank or a merchant.
local function State()
    local character = WC.character
    character.rewardBoxes = character.rewardBoxes or {}   -- [uid] = true
    character.rewardTodo = character.rewardTodo or {}     -- [uid] = { action, quantity, link }
    character.rewardStack = character.rewardStack or {}   -- [itemId] = { quantity, link }: Keep a Stack
    character.rewardGold = character.rewardGold or 0      -- writ gold still to deposit
    character.rewardVouchers = character.rewardVouchers or 0   -- writ vouchers still to deposit
    return character
end

-- Sorting ---------------------------------------------------------------------------------------

local BOOSTERS = {
    [ITEMTYPE_BLACKSMITHING_BOOSTER] = true, [ITEMTYPE_CLOTHIER_BOOSTER] = true,
    [ITEMTYPE_WOODWORKING_BOOSTER] = true, [ITEMTYPE_JEWELRYCRAFTING_BOOSTER] = true,
}
local GLYPHS = { [ITEMTYPE_GLYPH_ARMOR] = true, [ITEMTYPE_GLYPH_WEAPON] = true, [ITEMTYPE_GLYPH_JEWELRY] = true }
local ORNATE = {
    [ITEM_TRAIT_TYPE_ARMOR_ORNATE] = true, [ITEM_TRAIT_TYPE_WEAPON_ORNATE] = true, [ITEM_TRAIT_TYPE_JEWELRY_ORNATE] = true,
}
local INTRICATE = {
    [ITEM_TRAIT_TYPE_ARMOR_INTRICATE] = true, [ITEM_TRAIT_TYPE_WEAPON_INTRICATE] = true,
    [ITEM_TRAIT_TYPE_JEWELRY_INTRICATE] = true,
}

-- Stackable containers of sealed master writs or survey reports, by item ID (one per craft;
-- the same IDs Dolgubon's Lazy Writ Crafter uses).
local WRIT_CONTAINERS = {
    [217917] = true, [217918] = true, [217919] = true, [217920] = true,
    [217921] = true, [217922] = true, [217923] = true,
}
local SURVEY_CONTAINERS = {
    [219849] = true, [219850] = true, [219851] = true, [219852] = true, [219853] = true, [219854] = true,
}

-- The reward kind of an item link, or nil (anything else is left alone).
function Rewards.KindOf(link)
    local itemId = GetItemLinkItemId(link)
    if WRIT_CONTAINERS[itemId] then
        return "writContainers"
    elseif SURVEY_CONTAINERS[itemId] then
        return "surveyContainers"
    end
    local itemType, specialized = GetItemLinkItemType(link)
    -- A page that unlocks its style directly is a collectible item (all seen from charity writ
    -- boxes, 2026-12-20); one that holds a choice of pages is a container.
    if specialized == SPECIALIZED_ITEMTYPE_COLLECTIBLE_STYLE_PAGE or specialized == SPECIALIZED_ITEMTYPE_CONTAINER_STYLE_PAGE then
        return "stylePages"
    end
    if (itemType == ITEMTYPE_CONTAINER or itemType == ITEMTYPE_CONTAINER_STACKABLE)
        and specialized ~= SPECIALIZED_ITEMTYPE_CONTAINER_STYLE_PAGE then
        return "containers"
    end
    if itemType == ITEMTYPE_MASTER_WRIT then
        return "masterWrits"
    elseif specialized == SPECIALIZED_ITEMTYPE_TROPHY_SURVEY_REPORT then
        return "surveys"
    elseif specialized == SPECIALIZED_ITEMTYPE_TROPHY_RECIPE_FRAGMENT then
        return "psijic"
    elseif itemType == ITEMTYPE_RECIPE then
        local quality = GetItemLinkFunctionalQuality(link)
        if quality >= ITEM_FUNCTIONAL_QUALITY_ARTIFACT then
            return "recipesEpic"
        elseif quality == ITEM_FUNCTIONAL_QUALITY_ARCANE then
            return "recipesSuperior"
        end
        return "recipesFine"
    elseif itemType == ITEMTYPE_SOUL_GEM then
        return "soulGems"
    elseif GLYPHS[itemType] then
        return "glyphs"
    elseif itemType == ITEMTYPE_TOOL then
        return "repairKits"
    elseif BOOSTERS[itemType] then
        return "improvement"
    elseif itemType == ITEMTYPE_WEAPON or itemType == ITEMTYPE_ARMOR then
        local trait = GetItemLinkTraitInfo(link)
        if ORNATE[trait] then
            return "ornate"
        elseif INTRICATE[trait] then
            return "intricate"
        end
        if trait ~= ITEM_TRAIT_TYPE_NONE and GetItemLinkFunctionalQuality(link) >= ITEM_FUNCTIONAL_QUALITY_ARTIFACT then
            return "researchGear"
        end
        return nil
    elseif CanItemLinkBeVirtual(link) then
        return "materials"   -- anything the craft bag takes: raw and refined materials, runes, ...
    end
end

-- Each kind's default action (Leave in bag unless the kind says otherwise).
function Rewards.DefaultFor(kind)
    for _, entry in ipairs(Rewards.KINDS) do
        if entry.key == kind then
            return entry.default or Rewards.LEAVE
        end
    end
    return Rewards.LEAVE
end

-- Kinds split up later fall back to the old kind's choice (Recipes became three by quality).
local FORMERLY = { recipesFine = "recipes", recipesSuperior = "recipes", recipesEpic = "recipes",
    researchGear = "researchJewelry" }

function Rewards.ActionFor(kind)
    local actions = WC.settings.rewardActions
    return (actions and (actions[kind] or (FORMERLY[kind] and actions[FORMERLY[kind]]))) or Rewards.DefaultFor(kind)
end

-- Items WritCrafter may act on: not locked, not FCO ItemSaver-marked, not set aside for a writ.
local function MayTouch(bagId, slotIndex)
    return not WC.Inventory.IsProtected(bagId, slotIndex)   -- locked or FCO ItemSaver-marked
        and WC.Reservations.GetReserved(bagId, slotIndex) == 0
end

local function Takeable(slotIndex, entry)
    local stack = GetSlotStackSize(BAG_BACKPACK, slotIndex)
    if WC.Inventory.IsProtected(BAG_BACKPACK, slotIndex) then
        return 0
    end
    if entry.extra then
        return zo_max(0, zo_min(entry.quantity, stack - WC.Reservations.GetReserved(BAG_BACKPACK, slotIndex)))
    end
    if WC.Reservations.GetReserved(BAG_BACKPACK, slotIndex) > 0 then
        return 0
    end
    return zo_min(entry.quantity, stack)
end

-- Applies a kind's action to what a box just gave (quantity of the stack at bagId/slotIndex).
-- Returns the action actually taken, for the chat summary.
local function Apply(bagId, slotIndex, quantity, link, kind)
    local action = Rewards.ActionFor(kind)
    if action == Rewards.LEAVE or bagId ~= BAG_BACKPACK then
        return Rewards.LEAVE   -- the craft bag can't be junked, sold or deposited from
    end
    if not MayTouch(bagId, slotIndex) then
        if WC.settings.logLevel >= WC.Log.LEVEL_DEBUG then
            WC.Log.Debug(string.format("Reward %s left alone: protected (locked or FCO marked) %s, set aside for a writ %d",
                link, tostring(WC.Inventory.IsProtected(bagId, slotIndex)), WC.Reservations.GetReserved(bagId, slotIndex)))
        end
        return Rewards.LEAVE
    end
    if action == Rewards.KEEP_STACK then
        -- Counted per item: at the next merchant at most this many are sold, and only what's
        -- above one full stack.
        local itemId = GetItemId(bagId, slotIndex)
        local entry = State().rewardStack[itemId] or { quantity = 0, link = link }
        entry.quantity = entry.quantity + quantity
        State().rewardStack[itemId] = entry
        return Rewards.KEEP_STACK
    end
    if action == Rewards.OPEN then
        State().rewardBoxes[Uid(bagId, slotIndex)] = true   -- opened after this box, one at a time
        return Rewards.OPEN
    end
    if action == Rewards.JUNK then
        -- Junk marks the whole stack, so only when the box made the stack.
        if GetSlotStackSize(bagId, slotIndex) == quantity and CanItemBeMarkedAsJunk(bagId, slotIndex) then
            SetItemIsJunk(bagId, slotIndex, true)
            return Rewards.JUNK
        end
        return Rewards.LEAVE
    end
    -- Deposit and Sell happen at the bank or a merchant; remember what to take.
    local todo = State().rewardTodo
    local uid = Uid(bagId, slotIndex)
    local entry = todo[uid]
    if entry and entry.action == action then
        entry.quantity = entry.quantity + quantity
    else
        todo[uid] = { action = action, quantity = quantity, link = link }
    end
    return action
end

-- Extra crafted items ----------------------------------------------------------------------------

local EXTRA_WINDOW_MS = 15000   -- the crafted items land within this long of the craft starting
local expected = {}             -- { itemId, link, quantity, untilMs }

-- Called by the crafting code: this craft makes `quantity` more of resultLink than the writ needs.
function Rewards.ExpectExtra(resultLink, quantity)
    if Rewards.ActionFor("extras") == Rewards.LEAVE or quantity <= 0 then
        return
    end
    expected[#expected + 1] = { itemId = GetItemLinkItemId(resultLink), link = resultLink, quantity = quantity,
        untilMs = GetFrameTimeMilliseconds() + EXTRA_WINDOW_MS }
end

-- Crafted items landed in the backpack: if extras were expected for them, remember those for the
-- bank or a merchant. Returns true when it was such an item.
local function TakeExtra(slotIndex, stackCountChange)
    local now = GetFrameTimeMilliseconds()
    local itemId = GetItemId(BAG_BACKPACK, slotIndex)
    for index = #expected, 1, -1 do
        local extra = expected[index]
        if now > extra.untilMs then
            table.remove(expected, index)
        elseif extra.itemId == itemId then
            table.remove(expected, index)
            local quantity = zo_min(extra.quantity, stackCountChange)
            local action = Rewards.ActionFor("extras")
            local todo = State().rewardTodo
            local uid = Uid(BAG_BACKPACK, slotIndex)
            local entry = todo[uid]
            if entry and entry.action == action and entry.extra then
                entry.quantity = entry.quantity + quantity
            else
                todo[uid] = { action = action, quantity = quantity, link = extra.link, extra = true }
            end
            if WC.settings.rewardSummary then
                local stringId = action == Rewards.DEPOSIT and WRITCRAFTER_REWARD_DID_DEPOSIT or WRITCRAFTER_REWARD_DID_SELL
                Say(WRITCRAFTER_REWARD_EXTRA, quantity, extra.link, GetString(stringId))
            end
            return true
        end
    end
    return false
end

-- Opening boxes ---------------------------------------------------------------------------------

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

-- Backpack slots by unique ID: [uid] = slotIndex, read in one pass, so looking up every waiting
-- box or remembered item costs one walk over the backpack instead of one walk each.
local function BackpackSlots()
    local slots = {}
    for slotIndex in WC.Inventory.Slots(BAG_BACKPACK) do
        slots[Uid(BAG_BACKPACK, slotIndex)] = slotIndex
    end
    return slots
end

local function FindByUid(uid)
    return BackpackSlots()[uid]
end

-- Progress through a run of boxes, shown in the top-right corner: "Opening writ rewards: 3 of 12".
local runOpened = 0
local attempts = {}   -- [uid] = times the game didn't open it
local lastOpenMs = -1   -- when a box was last used, to open it

-- Writ accepting (Writs/Rolis.lua) uses items too, and the game takes one item use at a time: a
-- sealed writ used while a box opens offers no quest (2026-12-20, after charity turn-ins). Busy:
-- a box is being opened, or one is waiting that would be opened now.
function Rewards.Busy()
    if opening then
        return true
    end
    return WC.settings.rewardOpenBoxes and next(State().rewardBoxes) ~= nil and not IsUnitInCombat("player")
        and GetNumBagFreeSlots(BAG_BACKPACK) >= MIN_FREE_SLOTS and GetInteractionType() == INTERACTION_NONE
end

-- Whether a box was opened at or after this frame time (ms).
function Rewards.OpenedSince(ms)
    return lastOpenMs >= ms
end

-- A box is only crossed off once it's really been opened (it's gone, or its stack is smaller):
-- the game ignores using an item at some moments (seen 2026-11-11: mid-conversation at a
-- delivery crate), and such a box is tried again a little later, a few times.
local function FinishOpening()
    if not opening then
        return
    end
    local uid = opening.uid
    local slotIndex = FindByUid(uid)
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
        attempts[uid] = (attempts[uid] or 0) + 1
        if attempts[uid] >= MAX_ATTEMPTS then
            State().rewardBoxes[uid] = nil   -- left for you to open
            attempts[uid] = nil
        end
        WC.Log.Debug(string.format("Reward box not opened (try %d)", attempts[uid] or MAX_ATTEMPTS))
        delay = RETRY_MS
    end
    opening = nil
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

function Rewards.OpenWaiting()
    if opening or not WC.settings.rewardOpenBoxes then
        return
    end
    local boxes = State().rewardBoxes
    local uid = next(boxes)
    if not uid then
        if runOpened > 0 then
            Progress(zo_strformat(WRITCRAFTER_REWARD_PROGRESS_DONE, runOpened))
            runOpened = 0
        end
        return
    end
    -- Not in combat, nor while talking to anyone or using a station, bank or merchant (the game
    -- ignores opening a box then); tried again when that ends, or on the next bag change.
    if IsUnitInCombat("player") or GetNumBagFreeSlots(BAG_BACKPACK) < MIN_FREE_SLOTS
        or GetInteractionType() ~= INTERACTION_NONE then
        return
    end
    local slots = BackpackSlots()
    local slotIndex = slots[uid]
    if not slotIndex then
        boxes[uid] = nil   -- opened by hand, moved or gone
        zo_callLater(Rewards.OpenWaiting, 0)
        return
    end
    local waiting = WaitingCount(slots)   -- this box included
    runOpened = runOpened + 1
    Progress(zo_strformat(WRITCRAFTER_REWARD_PROGRESS, runOpened, runOpened - 1 + waiting))
    opening = { uid = uid, gave = {}, stack = GetSlotStackSize(BAG_BACKPACK, slotIndex) }
    opening.untilMs = GetFrameTimeMilliseconds() + LOOT_WINDOW_MS
    lastOpenMs = GetFrameTimeMilliseconds()
    WC.Util.UseItem(BAG_BACKPACK, slotIndex)
    zo_callLater(function()
        if opening and opening.uid == uid and GetFrameTimeMilliseconds() >= opening.untilMs then
            FinishOpening()
        end
    end, LOOT_WINDOW_MS + 100)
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
    if not fromBox and bagId == BAG_BACKPACK and (stackCountChange or 0) > 0 and #expected > 0
        and TakeExtra(slotIndex, stackCountChange) then
        return
    end
    -- Items from the box being opened.
    if fromBox and (stackCountChange or 0) > 0 then
        local link = GetItemLink(bagId, slotIndex)
        local kind = Rewards.KindOf(link)
        local action = kind and Apply(bagId, slotIndex, stackCountChange, link, kind) or Rewards.LEAVE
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

-- Writ gold and vouchers: what a crafting quest pays when it's turned in. The game reports the
-- quest and each payment as separate events, in no promised order, so each is held briefly until
-- the other arrives: a crafting quest still waiting for its payment, or a quest payment still
-- waiting for its quest. Several writs handed in at once (Rolis) pair up in order; a daily writ,
-- which pays no vouchers, leaves a voucher wait that simply runs out. Only counted while that
-- kind is set to Deposit, the same as reward items, whose action is decided as they arrive.
local PAY_WINDOW_MS = 3000
local QUEST_REWARD_REASON = CURRENCY_CHANGE_REASON_QUEST_REWARD   -- if ever missing, any gain counts

local function DropStale(list, now, timeOf)
    while list[1] and now - timeOf(list[1]) > PAY_WINDOW_MS do
        table.remove(list, 1)
    end
end

local function EntryTime(entry) return entry.at end
local function QuestTime(at) return at end

-- Pairs crafting quests with one kind of quest payment; onPaid(amount) counts it.
local function NewPairing(onPaid)
    local pairing = { unpaid = {}, unclaimed = {} }   -- quest completion times; { amount, at }
    function pairing.Paid(amount)
        local now = GetFrameTimeMilliseconds()
        DropStale(pairing.unpaid, now, QuestTime)
        if pairing.unpaid[1] then
            table.remove(pairing.unpaid, 1)
            onPaid(amount)
        else
            pairing.unclaimed[#pairing.unclaimed + 1] = { amount = amount, at = now }
        end
    end
    function pairing.QuestDone(crafting)
        local now = GetFrameTimeMilliseconds()
        DropStale(pairing.unclaimed, now, EntryTime)
        if not crafting then
            pairing.unclaimed = {}   -- that payment was this quest's
        elseif pairing.unclaimed[1] then
            onPaid(table.remove(pairing.unclaimed, 1).amount)
        else
            pairing.unpaid[#pairing.unpaid + 1] = now
        end
    end
    return pairing
end

-- Adds to what the next bank visit deposits, when that kind is set to Deposit: "gold" (turning in
-- writs), "saleGold" (WritCrafter selling writ rewards) or "vouchers" (turning in master writs).
local LOG_NAMES = { gold = "Writ turn-in", saleGold = "Reward sale", vouchers = "Writ vouchers" }

local function AddToDeposit(kind, amount)
    if amount <= 0 or Rewards.ActionFor(kind) ~= Rewards.DEPOSIT then
        return
    end
    local character = State()
    if kind == "vouchers" then
        character.rewardVouchers = character.rewardVouchers + amount
        WC.Log.Debug("%s: %d, %d to deposit at the next bank visit", LOG_NAMES[kind], amount,
            character.rewardVouchers)
    else
        character.rewardGold = character.rewardGold + amount
        WC.Log.Debug("%s: %d gold, %d to deposit at the next bank visit", LOG_NAMES[kind], amount,
            character.rewardGold)
    end
end

local goldPairing = NewPairing(function(amount) AddToDeposit("gold", amount) end)
local voucherPairing = NewPairing(function(amount) AddToDeposit("vouchers", amount) end)

-- Sells a reward at the open merchant and, once the server has taken it, counts what it paid
-- (the merchant price the game shows for the stack, read before the sale).
local function SellReward(slotIndex, quantity, onDone)
    local _, _, unitPrice = GetItemInfo(BAG_BACKPACK, slotIndex)
    local gold = (unitPrice or 0) * quantity
    WC.Util.QueueSell(slotIndex, quantity, function(ok)
        if ok then
            AddToDeposit("saleGold", gold)
        end
        if onDone then
            onDone(ok)
        end
    end)
end

local function IsQuestPayment(amount, reason)
    return amount > 0 and (not QUEST_REWARD_REASON or reason == QUEST_REWARD_REASON)
end

local function OnMoneyUpdate(_, newMoney, oldMoney, reason)
    if IsQuestPayment(newMoney - oldMoney, reason) then
        goldPairing.Paid(newMoney - oldMoney)
    end
end

local function OnCurrencyUpdate(_, currencyType, currencyLocation, newAmount, oldAmount, reason)
    if currencyType == CURT_WRIT_VOUCHERS and currencyLocation == CURRENCY_LOCATION_CHARACTER
        and IsQuestPayment(newAmount - oldAmount, reason) then
        voucherPairing.Paid(newAmount - oldAmount)
    end
end

local function OnQuestComplete(_, _, _, _, _, _, questType)
    local crafting = questType == QUEST_TYPE_CRAFTING
    if crafting then
        completedAt = GetFrameTimeMilliseconds()
    end
    goldPairing.QuestDone(crafting)
    voucherPairing.QuestDone(crafting)
end

-- Banks the gold and vouchers counted since the last visit: no more than you carry now (anything
-- spent since was spent), and the counts start again from zero. What you had before stays with you.
local function DepositWritCurrency()
    local character = State()
    local gold = zo_min(character.rewardGold, GetCurrentMoney())
    local vouchers = zo_min(character.rewardVouchers,
        GetCurrencyAmount(CURT_WRIT_VOUCHERS, CURRENCY_LOCATION_CHARACTER))
    character.rewardGold, character.rewardVouchers = 0, 0
    if gold > 0 then
        TransferCurrency(CURT_MONEY, gold, CURRENCY_LOCATION_CHARACTER, CURRENCY_LOCATION_BANK)
        Say(WRITCRAFTER_REWARD_GOLD_DEPOSITED, ZO_CommaDelimitNumber(gold))
    end
    if vouchers > 0 then
        TransferCurrency(CURT_WRIT_VOUCHERS, vouchers, CURRENCY_LOCATION_CHARACTER, CURRENCY_LOCATION_BANK)
        Say(WRITCRAFTER_REWARD_VOUCHERS_DEPOSITED, ZO_CommaDelimitNumber(vouchers))
    end
end

-- Bank and merchant ------------------------------------------------------------------------------

-- Empty bank slots (the ESO Plus bank's too, when subscribed), listed once: moves land a moment
-- later, so asking for "the first empty slot" per item gives every item the same slot and only
-- the first move goes through (seen 2026-11-11).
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
    DepositWritCurrency()
    local todo = State().rewardTodo
    local slots = BackpackSlots()

    -- Plan every move first: onto the bank's stacks of the same item while they have room,
    -- then into empty slots.
    local moves = {}   -- { slotIndex, destBag, destSlot, quantity, uid (on an item's last move) }
    local moved, full = 0, false
    local empties, partial, nextEmpty
    for uid, entry in pairs(todo) do
        if entry.action == Rewards.DEPOSIT and not full then
            local slotIndex = slots[uid]
            local quantity = slotIndex and Takeable(slotIndex, entry) or 0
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
    local slots = BackpackSlots()
    for uid, entry in pairs(todo) do
        if entry.action == Rewards.SELL then
            local slotIndex = slots[uid]
            local quantity = slotIndex and Takeable(slotIndex, entry) or 0
            if quantity > 0 then
                SellReward(slotIndex, quantity, ForgetWhenDone(todo, uid))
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
-- stacks first. What you had before is never sold (seen 2026-11-11: counting the whole backpack
-- sold hundreds of soul gems that weren't from rewards). The counts are cleared after each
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
        if kind and Rewards.ActionFor(kind) == Rewards.KEEP_STACK and MayTouch(BAG_BACKPACK, slotIndex) and not crown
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
                SellReward(slot.slotIndex, quantity)
                excess = excess - quantity
                soldCount = soldCount + quantity
            end
            Say(WRITCRAFTER_REWARD_SOLD_EXTRA, soldCount, entry.link, entry.maxStack)
        end
    end
    ZO_ClearTable(fromRewards)
end

-- Deconstruction --------------------------------------------------------------------------------
-- Items marked Deconstruct are taken apart at the next crafting station that can (the gear's own
-- craft, enchanting for glyphs), or at a deconstruction assistant, which takes everything. All of
-- them at once, in one batch, the way the game's deconstruction screen sends several selected
-- items (Dolgubon's did them one at a time, which usually stopped after one or two). It runs as a
-- job of the crafting engine, after any writ crafting at that station.

local MAX_PER_BATCH = 50   -- the rest go in the next batch

-- Which station takes an item apart: enchanting for glyphs, the gear's own craft otherwise.
local function DeconstructCraft(bagId, slotIndex)
    if GLYPHS[GetItemType(bagId, slotIndex)] then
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
            slots = slots or BackpackSlots()
            local slotIndex = slots[uid]
            if not slotIndex then
                todo[uid] = nil
            elseif universal or DeconstructCraft(BAG_BACKPACK, slotIndex) == skill then
                local quantity = Takeable(slotIndex, entry)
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

function Rewards.Init()
    WC.Engine.AddJobSource(DeconstructJobs)
    local namespace = WC.name .. "Rewards"
    EVENT_MANAGER:RegisterForEvent(namespace, EVENT_QUEST_COMPLETE, OnQuestComplete)
    EVENT_MANAGER:RegisterForEvent(namespace, EVENT_MONEY_UPDATE, OnMoneyUpdate)
    EVENT_MANAGER:RegisterForEvent(namespace, EVENT_CURRENCY_UPDATE, OnCurrencyUpdate)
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
    EVENT_MANAGER:RegisterForEvent(namespace, EVENT_OPEN_BANK, OnOpenBank)
    EVENT_MANAGER:RegisterForEvent(namespace, EVENT_OPEN_STORE, OnOpenStore)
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
