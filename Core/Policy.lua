local WC = WritCrafter

local Policy = {}
WC.Policy = Policy

Policy.MIMIC_NEVER  = "never"
Policy.MIMIC_NEEDED = "needed"   -- when the style material is too expensive or you have none
Policy.MIMIC_STONE_ID = 71668    -- Crown Mimic Stone
Policy.MIMIC_ALWAYS = "always"

-- With Re-Check Against Live Prices on: the material's live price and its category's ceiling, or nil
-- when that check doesn't apply (off, no category, no price).
local function LivePrice(link)
    if not WC.settings.liveCeilings then
        return nil
    end
    local category = WC.Data.PriceDefaults.Category(link)
    local gold = category and WC.Price.Get(link)
    if gold then
        return gold, WC.settings.ceilings[category]
    end
end

-- The shipped list (Data.PriceDefaults.EXPENSIVE): applied on a new install and by Reset, and
-- never read while deciding whether a material may be used.
local function OnShippedList(itemId)
    return WC.Data.PriceDefaults.EXPENSIVE[itemId] == true
end

-- Excluded by the rules alone, with no mark of yours: reagents unless they're overland plants;
-- style materials unless an NPC sells them, whatever the price; and (with Re-Check Against Live
-- Prices on) anything whose live price is over its category's ceiling.
local function ExcludedByRule(itemId)
    local reagent = WC.Data.Alchemy.REAGENTS[itemId]
    if reagent and reagent.source ~= WC.Data.Alchemy.SOURCE_PLANT then
        return true
    end
    local link = WC.Inventory.GetLink(itemId)
    if GetItemLinkItemType(link) == ITEMTYPE_STYLE_MATERIAL then
        return not WC.Data.PriceDefaults.IsVendorStyleMaterial(itemId)
    end
    local gold, ceiling = LivePrice(link)
    return gold ~= nil and gold > ceiling
end

-- "Excluded from writs", the one switch the exclusions window and right-click menu show for every
-- material: your mark (settings.excluded) if you made one, else the rules.
function Policy.IsExcluded(itemId)
    local mark = WC.settings.excluded[itemId]
    if mark ~= nil then
        return mark
    end
    return ExcludedByRule(itemId)
end

-- A mark is stored only when it differs from the rules, so later rule changes still reach items
-- you never touched.
function Policy.SetExcluded(itemId, value)
    if value == ExcludedByRule(itemId) then
        WC.settings.excluded[itemId] = nil
    else
        WC.settings.excluded[itemId] = value
    end
end

-- Why a material is excluded, for what a writ says: "price" with its price and the ceiling when
-- its live price over the ceiling is what excludes it (no mark of yours, Re-Check Against Live
-- Prices on); otherwise "excluded" (your mark, or the rules). nil: not excluded.
function Policy.ExclusionReason(itemId)
    if not Policy.IsExcluded(itemId) then
        return nil
    end
    if WC.settings.excluded[itemId] == nil then
        local link = WC.Inventory.GetLink(itemId)
        local gold, ceiling = LivePrice(link)
        if gold and gold > ceiling and GetItemLinkItemType(link) ~= ITEMTYPE_STYLE_MATERIAL then
            return "price", gold, ceiling
        end
    end
    return "excluded"
end

-- Whether a daily writ's "acquire" task may not hand this reagent or solvent over: it's excluded,
-- and Hand Over Excluded Reagents is off. With that setting on, exclusions still decide what's
-- crafted with, but an acquire task gets its item (taken out of the craft bag or bank, and
-- turned in at the crate).
function Policy.BlocksAcquire(itemId)
    return Policy.IsExcluded(itemId) and not WC.settings.dailyAcquireExcluded
end

-- What Reset puts a material back to: the rules, plus the shipped list.
function Policy.IsExcludedByDefault(itemId)
    return OnShippedList(itemId) or ExcludedByRule(itemId)
end

-- New install: the shipped list's items start excluded (marks are only added where none exist).
function Policy.ApplyShippedListOnce()
    local settings = WC.settings
    if settings.shippedListApplied then
        return
    end
    for itemId in pairs(WC.Data.PriceDefaults.EXPENSIVE) do
        if settings.excluded[itemId] == nil then
            settings.excluded[itemId] = true
        end
    end
    settings.shippedListApplied = true
end

-- Anything that changes a verdict: clear cached verdicts, re-match items, redraw icons.
function Policy.Changed()
    WC.Price.ClearCache()
    WC.Rules.ClearCache()
    WC.Reservations.Invalidate()
    WC.InventoryIcons.Refresh()
    WC.ExclusionsWindow.OnPolicyChanged()
    WC.QueueWindow.OnPolicyChanged()
    WC.Markers.RefreshSoon()
end

-- Per-writ mimic choice from the queue window, per character, keyed by the sealed writ's link
-- (identical writs share it). nil = follow the Mimic stones setting.
local function MimicChoices()
    WC.character.mimic = WC.character.mimic or {}
    return WC.character.mimic
end

function Policy.MimicChoice(writLink)
    return writLink and MimicChoices()[writLink]
end

function Policy.SetMimicChoice(writLink, value)
    MimicChoices()[writLink] = value
    Policy.Changed()
end

-- Forgets choices for writs no longer in this character's bags or the bank.
function Policy.PruneMimicChoices(presentLinks)
    local choices = MimicChoices()
    for link in pairs(choices) do
        if not presentLinks[link] then
            choices[link] = nil
        end
    end
end

-- Whether a writ uses a mimic stone: its own choice if it has one, else the setting.
function Policy.UseMimicFor(writLink, styleMaterialId, ignoreStock)
    local choice = Policy.MimicChoice(writLink)
    if choice ~= nil then
        return choice
    end
    return Policy.UseMimic(styleMaterialId, ignoreStock)
end

function Policy.IsGoldExcluded(craft)
    return WC.settings.excludeGold[craft] == true
end

-- Whether a mimic stone replaces the style material for this writ. A mimic stone only stands
-- in for the material of a style you already know, so an unknown motif can't be crafted
-- whatever this says; the caller checks that first.
-- ignoreStock (badges): the "none in stock" case never changes a writ's status, so skip it.
function Policy.UseMimic(styleMaterialId, ignoreStock)
    local mode = WC.settings.mimic
    if mode == Policy.MIMIC_ALWAYS then
        return true
    elseif mode == Policy.MIMIC_NEEDED then
        return Policy.IsExcluded(styleMaterialId)
            or (not ignoreStock and WC.Inventory.Usable(styleMaterialId) == 0)
    end
    return false
end
