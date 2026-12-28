local WC = WritCrafter

-- Writ reward handling (PLAN milestone 6). Each kind of reward (materials, surveys, master writs,
-- gold, ...) gets the action you choose for it: Leave in bag, Junk (now), Deposit (the next time
-- you open your bank), Sell (the next time you open a merchant), Open, Keep a Stack or Deconstruct.
-- Never touched: locked or FCO ItemSaver-marked items, and items set aside for writs. Only what
-- the reward gave is moved or sold; a stack it merged into keeps the rest.
--   Rewards.lua      the kinds, their actions, the saved to-do lists, and extra crafted items
--   Boxes.lua        opening reward boxes and sorting what they give
--   Pay.lua          the gold and writ vouchers writs pay, and the gold reward sales bring in
--   Storage.lua      the bank and merchant visits that carry out Deposit, Sell and Keep a Stack
--   Deconstruct.lua  taking rewards apart at a station or deconstruction assistant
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
    -- Outfit style pages (from charity writ boxes). Never opened: that uses one up.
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

local Say = WC.Util.Say

local Uid = WC.Util.UniqueId

-- Saved per character: boxes waiting to be opened, and items waiting for the bank or a merchant.
function Rewards.State()
    local character = WC.character
    character.rewardBoxes = character.rewardBoxes or {}   -- [uid] = true
    character.rewardTodo = character.rewardTodo or {}     -- [uid] = { action, quantity, link }
    character.rewardStack = character.rewardStack or {}   -- [itemId] = { quantity, link }: Keep a Stack
    character.rewardGold = character.rewardGold or 0      -- writ gold still to deposit
    character.rewardVouchers = character.rewardVouchers or 0   -- writ vouchers still to deposit
    return character
end
local State = Rewards.State

-- Sorting ---------------------------------------------------------------------------------------

local BOOSTERS = {
    [ITEMTYPE_BLACKSMITHING_BOOSTER] = true, [ITEMTYPE_CLOTHIER_BOOSTER] = true,
    [ITEMTYPE_WOODWORKING_BOOSTER] = true, [ITEMTYPE_JEWELRYCRAFTING_BOOSTER] = true,
}
Rewards.GLYPHS = { [ITEMTYPE_GLYPH_ARMOR] = true, [ITEMTYPE_GLYPH_WEAPON] = true, [ITEMTYPE_GLYPH_JEWELRY] = true }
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
    -- A page that unlocks its style directly is a collectible item (as charity writ
    -- boxes give them); one that holds a choice of pages is a container.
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
    elseif Rewards.GLYPHS[itemType] then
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
function Rewards.MayTouch(bagId, slotIndex)
    return not WC.Inventory.IsProtected(bagId, slotIndex)   -- locked or FCO ItemSaver-marked
        and WC.Reservations.GetReserved(bagId, slotIndex) == 0
end

function Rewards.Takeable(slotIndex, entry)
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
    if not Rewards.MayTouch(bagId, slotIndex) then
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
Rewards.Apply = Apply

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
function Rewards.TakeExtra(slotIndex, stackCountChange)
    if #expected == 0 then
        return false
    end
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

-- Backpack slots by unique ID: [uid] = slotIndex, read in one pass, so looking up every waiting
-- box or remembered item costs one walk over the backpack instead of one walk each.
function Rewards.BackpackSlots()
    local slots = {}
    for slotIndex in WC.Inventory.Slots(BAG_BACKPACK) do
        slots[Uid(BAG_BACKPACK, slotIndex)] = slotIndex
    end
    return slots
end

function Rewards.FindByUid(uid)
    return Rewards.BackpackSlots()[uid]
end

function Rewards.Init()
    Rewards.Boxes.Init()
    Rewards.Pay.Init()
    Rewards.Storage.Init()
    Rewards.Deconstruct.Init()
end
